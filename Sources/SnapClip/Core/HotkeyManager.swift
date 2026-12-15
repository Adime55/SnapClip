import AppKit
import Carbon
import Combine

enum HotkeyKind: String, CaseIterable, Identifiable {
    case screenshot
    case screenRecording
    case clipboard
    case phraseAlt
    case phraseDoubleTap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshot: return "区域截图"
        case .screenRecording: return "录制屏幕"
        case .clipboard: return "打开剪贴板"
        case .phraseAlt: return "打开快捷短语（组合键）"
        case .phraseDoubleTap: return "打开快捷短语（双击修饰键）"
        }
    }
}

enum HotkeyStatus: Equatable {
    case registered
    case conflict(OSStatus)
    case disabled

    var isHealthy: Bool {
        switch self {
        case .registered, .disabled: return true
        case .conflict: return false
        }
    }

    var badgeText: String {
        switch self {
        case .registered: return "正常"
        case .conflict: return "被占用"
        case .disabled: return "已关闭"
        }
    }
}

final class HotkeyManager: ObservableObject {
    static let shared = HotkeyManager()

    @Published private(set) var statuses: [HotkeyKind: HotkeyStatus] = [:]
    @Published private(set) var phraseShortcutStatuses: [String: HotkeyStatus] = [:]

    var onTrigger: ((HotkeyKind) -> Void)?
    var onPhraseShortcutTrigger: ((String) -> Void)?

    private let signature: OSType = 0x53434C50 // 'SCLP'
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var phraseIdByHotKeyID: [UInt32: String] = [:]
    private(set) var isSuspended = false

    private var globalMonitor: Any?
    private var localMonitor: Any?

    // Double-tap modifier detector state
    private var isTargetModifierDown = false
    private var wasDirtyDuringPress = false
    private var tapDownTime: TimeInterval = 0
    private var lastTapReleaseTime: TimeInterval = 0

    private init() {}

    deinit {
        unregisterAll()
    }

    func start() {
        installCarbonHandlerIfNeeded()
        reloadFromSettings()
        installDoubleTapMonitorsIfNeeded()

        AppSettings.shared.onHotkeysChanged = { [weak self] in
            self?.reloadFromSettings()
        }
        PhraseStore.shared.onShortcutsDidChange = { [weak self] in
            self?.reloadFromSettings()
        }
    }

    func suspend() {
        isSuspended = true
        unregisterCarbonHotKeys()
    }

    func resume() {
        isSuspended = false
        reloadFromSettings()
    }

    static func conflictsWithGlobalShortcut(
        _ spec: ShortcutSpec,
        screenshot: ShortcutSpec,
        recording: ShortcutSpec? = nil,
        clipboard: ShortcutSpec,
        phraseAlt: ShortcutSpec?
    ) -> HotkeyKind? {
        if spec == screenshot { return .screenshot }
        if let recording, spec == recording { return .screenRecording }
        if spec == clipboard { return .clipboard }
        if let phraseAlt, spec == phraseAlt { return .phraseAlt }
        return nil
    }

    func globalConflictKind(for spec: ShortcutSpec) -> HotkeyKind? {
        let s = AppSettings.shared
        return Self.conflictsWithGlobalShortcut(
            spec,
            screenshot: s.screenshotShortcut,
            recording: s.recordingShortcut,
            clipboard: s.clipboardShortcut,
            phraseAlt: s.phraseAltShortcut
        )
    }

    /// 保护 macOS 全局基础编辑与退出键（尤其 ⌘V 否则会与自动粘贴 SendCommandV 形成递归自触发）
    static func isReservedSystemShortcut(_ spec: ShortcutSpec) -> Bool {
        let mods = NSEvent.ModifierFlags(rawValue: spec.modifiers).intersection([.command, .option, .control, .shift])
        guard mods == .command else { return false }
        let reservedKeyCodes: Set<UInt32> = [
            9,  // V (Paste - 会导致直填自触发递归)
            8,  // C (Copy)
            7,  // X (Cut)
            0,  // A (Select All)
            6,  // Z (Undo)
            12, // Q (Quit)
            13, // W (Close Window)
            4,  // H (Hide App)
            46, // M (Minimize)
        ]
        return reservedKeyCodes.contains(spec.keyCode)
    }

    func reloadFromSettings() {
        guard !isSuspended else { return }
        unregisterCarbonHotKeys()
        phraseIdByHotKeyID.removeAll()

        let settings = AppSettings.shared
        var nextStatuses: [HotkeyKind: HotkeyStatus] = [:]

        nextStatuses[.screenshot] = registerCarbonHotKey(id: 1, spec: settings.screenshotShortcut)
        nextStatuses[.clipboard] = registerCarbonHotKey(id: 2, spec: settings.clipboardShortcut)
        if let alt = settings.phraseAltShortcut {
            nextStatuses[.phraseAlt] = registerCarbonHotKey(id: 3, spec: alt)
        } else {
            nextStatuses[.phraseAlt] = .disabled
        }
        nextStatuses[.screenRecording] = registerCarbonHotKey(id: 4, spec: settings.recordingShortcut)
        nextStatuses[.phraseDoubleTap] = settings.phraseDoubleTap == .disabled ? .disabled : .registered

        // 注册每条绑定了专属快捷键的快捷短语（ID 从 1000 起，优先级低于 3 个核心全局热键，绝不抢占截图/剪贴板）
        var nextPhraseStatuses: [String: HotkeyStatus] = [:]
        var nextPhraseHotKeyId: UInt32 = 1000
        for phrase in PhraseStore.shared.items {
            guard let spec = phrase.shortcut else { continue }
            if Self.isReservedSystemShortcut(spec) || globalConflictKind(for: spec) != nil {
                nextPhraseStatuses[phrase.id] = .conflict(-9878)
                continue
            }
            let status = registerCarbonHotKey(id: nextPhraseHotKeyId, spec: spec)
            nextPhraseStatuses[phrase.id] = status
            if status == .registered {
                phraseIdByHotKeyID[nextPhraseHotKeyId] = phrase.id
            }
            nextPhraseHotKeyId += 1
        }

        resetDoubleTapState()

        DispatchQueue.main.async {
            self.statuses = nextStatuses
            self.phraseShortcutStatuses = nextPhraseStatuses
        }
    }

    var hasAnyConflict: Bool {
        statuses.values.contains { !$0.isHealthy } || phraseShortcutStatuses.values.contains { !$0.isHealthy }
    }

    private func installCarbonHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                manager.handleCarbonHotKey(id: hotKeyID.id)
                return noErr
            },
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }

    private func registerCarbonHotKey(id: UInt32, spec: ShortcutSpec) -> HotkeyStatus {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[id] = ref
            return .registered
        } else {
            NSLog("[SnapClip] RegisterEventHotKey id=%u (%@) failed: %d", id, spec.displayString, status)
            return .conflict(status)
        }
    }

    private func unregisterCarbonHotKeys() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func unregisterAll() {
        unregisterCarbonHotKeys()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func handleCarbonHotKey(id: UInt32) {
        guard !isSuspended else { return }
        // Carbon 热键会吞掉主键 keyDown，触发任意组合快捷键时必须立即清空双击修饰键状态（防 Option+X 误触 ⌥⌥）
        resetDoubleTapState()
        if id >= 1000, let phraseId = phraseIdByHotKeyID[id] {
            DispatchQueue.main.async { [weak self] in
                self?.onPhraseShortcutTrigger?(phraseId)
            }
            return
        }
        let kind: HotkeyKind?
        switch id {
        case 1: kind = .screenshot
        case 2: kind = .clipboard
        case 3: kind = .phraseAlt
        case 4: kind = .screenRecording
        default: kind = nil
        }
        guard let kind else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onTrigger?(kind)
        }
    }

    private func installDoubleTapMonitorsIfNeeded() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                self?.processDoubleTapEvent(event)
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                self?.processDoubleTapEvent(event)
                return event
            }
        }
    }

    func resetDoubleTapState() {
        isTargetModifierDown = false
        wasDirtyDuringPress = false
        tapDownTime = 0
        lastTapReleaseTime = 0
    }

    /// 可单元测试的双击状态机纯推进逻辑
    @discardableResult
    func feedDoubleTapSignal(
        isInterruptingInput: Bool,
        activeModifiers: NSEvent.ModifierFlags,
        targetFlag: NSEvent.ModifierFlags,
        timestamp: TimeInterval
    ) -> Bool {
        if isInterruptingInput {
            lastTapReleaseTime = 0
            if isTargetModifierDown {
                wasDirtyDuringPress = true
            }
            return false
        }

        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let active = activeModifiers.intersection(relevant)

        if active == targetFlag {
            if !isTargetModifierDown {
                isTargetModifierDown = true
                wasDirtyDuringPress = false
                tapDownTime = timestamp
            }
            return false
        } else if active.isEmpty {
            if isTargetModifierDown {
                isTargetModifierDown = false
                let pressDuration = timestamp - tapDownTime
                if !wasDirtyDuringPress && pressDuration < 0.35 {
                    if lastTapReleaseTime > 0 && (timestamp - lastTapReleaseTime) < 0.42 {
                        lastTapReleaseTime = 0
                        return true
                    } else {
                        lastTapReleaseTime = timestamp
                    }
                } else {
                    lastTapReleaseTime = 0
                }
            }
            return false
        } else {
            wasDirtyDuringPress = true
            lastTapReleaseTime = 0
            return false
        }
    }

    private func processDoubleTapEvent(_ event: NSEvent) {
        guard !isSuspended else { return }
        guard let targetFlag = AppSettings.shared.phraseDoubleTap.flag else { return }

        let isInterrupt = (event.type == .keyDown || event.type == .leftMouseDown || event.type == .rightMouseDown)
        guard isInterrupt || event.type == .flagsChanged else { return }

        let triggered = feedDoubleTapSignal(
            isInterruptingInput: isInterrupt,
            activeModifiers: event.modifierFlags,
            targetFlag: targetFlag,
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        if triggered {
            DispatchQueue.main.async { [weak self] in
                self?.onTrigger?(.phraseDoubleTap)
            }
        }
    }
}
