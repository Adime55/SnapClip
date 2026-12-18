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

enum HotkeyAction: Equatable {
    case global(HotkeyKind)
    case phrase(String)
}

struct HotkeyBinding: Equatable {
    let spec: ShortcutSpec
    let action: HotkeyAction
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
    private var activeBindings: [HotkeyBinding] = []
    private var bindingLookup: [UInt64: HotkeyAction] = [:]
    private var keyEventTap: CFMachPort?
    private var keyEventTapSource: CFRunLoopSource?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastTriggeredAction: HotkeyAction?
    private var lastTriggeredTimestamp: TimeInterval = 0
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
        installWakeObserversIfNeeded()
        reloadFromSettings()
        installDoubleTapMonitorsIfNeeded()

        AppSettings.shared.onHotkeysChanged = { [weak self] in
            self?.reloadFromSettings()
        }
        PhraseStore.shared.onShortcutsDidChange = { [weak self] in
            self?.reloadFromSettings()
        }
    }

    func ensureEventTapIfPermitted() {
        guard !isSuspended else { return }
        if Thread.isMainThread {
            installKeyEventTapIfPermitted()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.installKeyEventTapIfPermitted()
            }
        }
    }

    func suspend() {
        isSuspended = true
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        unregisterCarbonHotKeys()
    }

    func resume() {
        isSuspended = false
        reloadFromSettings()
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    /// 规范化修饰键掩码（严格只保留 ⌘/⌥/⌃/⇧，忽略 CapsLock/Fn/小键盘等干扰标志）
    static func normalizedModifierMask(_ flags: NSEvent.ModifierFlags) -> UInt {
        flags.intersection([.command, .option, .control, .shift]).rawValue
    }

    private static func lookupKey(keyCode: UInt32, modifierMask: UInt) -> UInt64 {
        (UInt64(keyCode) << 32) | UInt64(modifierMask)
    }

    /// 可单元测试的快捷键匹配逻辑（忽略 CapsLock / Fn / 小键盘修饰位）
    static func matchKeyEvent(
        keyCode: UInt32,
        modifiers: NSEvent.ModifierFlags,
        bindings: [HotkeyBinding]
    ) -> HotkeyAction? {
        let normMods = normalizedModifierMask(modifiers)
        let relevantMask = normalizedModifierMask([.command, .option, .control, .shift])
        return bindings.first {
            $0.spec.keyCode == keyCode && ($0.spec.modifiers & relevantMask) == normMods
        }?.action
    }

    /// 双引擎（CGEventTap + Carbon）防双触发去重窗口
    static func shouldSuppressDuplicateTrigger(
        lastAction: HotkeyAction?,
        lastTimestamp: TimeInterval,
        nextAction: HotkeyAction,
        now: TimeInterval,
        window: TimeInterval = 0.15
    ) -> Bool {
        guard let lastAction, lastAction == nextAction else { return false }
        let delta = now - lastTimestamp
        return delta >= 0 && delta < window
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
        var nextBindings: [HotkeyBinding] = []

        nextStatuses[.screenshot] = registerCarbonHotKey(id: 1, spec: settings.screenshotShortcut)
        nextBindings.append(HotkeyBinding(spec: settings.screenshotShortcut, action: .global(.screenshot)))

        nextStatuses[.clipboard] = registerCarbonHotKey(id: 2, spec: settings.clipboardShortcut)
        nextBindings.append(HotkeyBinding(spec: settings.clipboardShortcut, action: .global(.clipboard)))

        if let alt = settings.phraseAltShortcut {
            nextStatuses[.phraseAlt] = registerCarbonHotKey(id: 3, spec: alt)
            nextBindings.append(HotkeyBinding(spec: alt, action: .global(.phraseAlt)))
        } else {
            nextStatuses[.phraseAlt] = .disabled
        }

        nextStatuses[.screenRecording] = registerCarbonHotKey(id: 4, spec: settings.recordingShortcut)
        nextBindings.append(HotkeyBinding(spec: settings.recordingShortcut, action: .global(.screenRecording)))

        nextStatuses[.phraseDoubleTap] = settings.phraseDoubleTap == .disabled ? .disabled : .registered

        // 注册每条绑定了专属快捷键的快捷短语（ID 从 1000 起，优先级低于核心全局热键，绝不抢占截图/剪贴板）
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
                nextBindings.append(HotkeyBinding(spec: spec, action: .phrase(phrase.id)))
            }
            nextPhraseHotKeyId += 1
        }

        activeBindings = nextBindings
        var lookup: [UInt64: HotkeyAction] = [:]
        lookup.reserveCapacity(nextBindings.count)
        let relevantMask = Self.normalizedModifierMask([.command, .option, .control, .shift])
        for binding in nextBindings {
            let k = Self.lookupKey(keyCode: binding.spec.keyCode, modifierMask: binding.spec.modifiers & relevantMask)
            if lookup[k] == nil {
                lookup[k] = binding.action
            }
        }
        bindingLookup = lookup

        // 优先启用头部 CGEventTap（排在第三方输入法/鼠标工具的 EventTap 之前，彻底根治 ⌥1 被吞键）
        installKeyEventTapIfPermitted()
        if keyEventTap != nil {
            for kind in [HotkeyKind.screenshot, .screenRecording, .clipboard] {
                if case .conflict = nextStatuses[kind] {
                    nextStatuses[kind] = .registered
                }
            }
            if settings.phraseAltShortcut != nil, case .conflict = nextStatuses[.phraseAlt] {
                nextStatuses[.phraseAlt] = .registered
            }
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
        removeKeyEventTap()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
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

    // MARK: - Head-Insert CGEventTap (Primary Engine when Accessibility is Granted)

    private func installWakeObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.isSuspended else { return }
                self.removeKeyEventTap()
                self.reloadFromSettings()
            }
            workspaceObservers.append(obs)
        }
    }

    private func installKeyEventTapIfPermitted() {
        if let existing = keyEventTap {
            if CFMachPortIsValid(existing) {
                CGEvent.tapEnable(tap: existing, enable: !isSuspended)
                return
            }
            removeKeyEventTap()
        }
        guard AXIsProcessTrusted() else { return }

        // 严格只监听 .keyDown，不碰鼠标事件（零光标开销），并挂载到会话头防止被输入法/后台工具吞掉 ⌥1
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
                return manager.handleGlobalCGEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: !isSuspended)
        self.keyEventTap = tap
        self.keyEventTapSource = source
    }

    private func removeKeyEventTap() {
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = keyEventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
            keyEventTap = nil
            keyEventTapSource = nil
        }
    }

    private func handleGlobalCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = keyEventTap, !isSuspended {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard !isSuspended, type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = ShortcutRecorderSession.modifierFlags(from: event.flags)
        let normMods = Self.normalizedModifierMask(mods)
        guard normMods != 0 || (keyCode >= 64 && keyCode <= 122) else {
            return Unmanaged.passUnretained(event)
        }

        let key = Self.lookupKey(keyCode: keyCode, modifierMask: normMods)
        guard let action = bindingLookup[key] else {
            return Unmanaged.passUnretained(event)
        }

        // 长按重复直接吞掉防打出乱码（如 ¡），但不重复触发
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if isRepeat {
            return nil
        }

        resetDoubleTapState()
        dispatchAction(action)
        return nil
    }

    private func dispatchAction(_ action: HotkeyAction) {
        let now = CFAbsoluteTimeGetCurrent()
        if Self.shouldSuppressDuplicateTrigger(
            lastAction: lastTriggeredAction,
            lastTimestamp: lastTriggeredTimestamp,
            nextAction: action,
            now: now
        ) {
            return
        }
        lastTriggeredAction = action
        lastTriggeredTimestamp = now

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isSuspended else { return }
            switch action {
            case .global(let kind):
                self.onTrigger?(kind)
            case .phrase(let phraseId):
                self.onPhraseShortcutTrigger?(phraseId)
            }
        }
    }

    private func handleCarbonHotKey(id: UInt32) {
        guard !isSuspended else { return }
        // Carbon 热键会吞掉主键 keyDown，触发任意组合快捷键时必须立即清空双击修饰键状态（防 Option+X 误触 ⌥⌥）
        resetDoubleTapState()
        if id >= 1000, let phraseId = phraseIdByHotKeyID[id] {
            dispatchAction(.phrase(phraseId))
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
        dispatchAction(.global(kind))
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
