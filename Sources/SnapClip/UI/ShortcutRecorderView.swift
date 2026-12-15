import AppKit
import CoreGraphics
import SwiftUI

extension Notification.Name {
    static let snapClipStopShortcutRecording = Notification.Name("local.adime.SnapClip.stopShortcutRecording")
}

/// 快捷键录制按键判定纯结果（便于属性测试覆盖）
enum ShortcutCaptureOutcome: Equatable {
    case ignore
    case cancel
    case needsModifier
    case captured(ShortcutSpec)
}

/// 辅助原生 NSView：既提供真实宿主 NSWindow 引用，也在录制期间接管 FirstResponder（绕开中文输入法与非激活浮窗丢键）
final class ShortcutKeyCaptureNSView: NSView {
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if ShortcutRecorderSession.shared.handleAppKitKeyEvent(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ShortcutRecorderSession.shared.handleAppKitKeyEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        ShortcutRecorderSession.shared.updateLiveModifiers(event.modifierFlags)
        super.flagsChanged(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok && ShortcutRecorderSession.shared.isRecording {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 仅当焦点真实移入文本输入框且已过启动稳定期时自动退出录制，避免 SwiftUI 焦点抖动误杀录制态
                if ShortcutRecorderSession.shared.canAutoStopOnFocusShift,
                   let fr = self.window?.firstResponder,
                   (fr is NSText || fr is NSTextField) {
                    ShortcutRecorderSession.shared.stop()
                }
            }
        }
        return ok
    }
}

private struct ShortcutKeyCaptureBridge: NSViewRepresentable {
    let onViewReady: (ShortcutKeyCaptureNSView) -> Void

    func makeNSView(context: Context) -> ShortcutKeyCaptureNSView {
        let view = ShortcutKeyCaptureNSView(frame: .zero)
        DispatchQueue.main.async {
            onViewReady(view)
        }
        return view
    }

    func updateNSView(_ nsView: ShortcutKeyCaptureNSView, context: Context) {
        DispatchQueue.main.async {
            onViewReady(nsView)
        }
    }
}

/// 全局唯一快捷键录制控制器：
/// 1. 彻底消除 SwiftUI @State 与 NotificationCenter 竞态自杀；
/// 2. 强制把宿主窗口（含 .nonactivatingPanel 浮窗）提为 KeyWindow 并让 ShortcutKeyCaptureNSView 成为 FirstResponder；
/// 3. 优先在会话事件头挂载临时 CGEventTap（直接拦截并吞掉 ⌥2 等热键，无视第三方输入法/浮窗失焦），退出立刻销毁；
/// 4. 无辅助功能权限时自动回退 localMonitor + globalMonitor + NSView keyDown，确保永不漏键。
final class ShortcutRecorderSession: ObservableObject {
    static let shared = ShortcutRecorderSession()

    @Published private(set) var activeId: UUID? = nil
    @Published private(set) var liveModifiers: NSEvent.ModifierFlags = []
    @Published private(set) var rejectedHint: String? = nil

    var isRecording: Bool { activeId != nil }
    var canAutoStopOnFocusShift: Bool {
        isRecording && (CFAbsoluteTimeGetCurrent() - recordingStartedAt) > 0.25
    }

    private var onCapture: ((ShortcutSpec) -> Void)?
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var hintClearWork: DispatchWorkItem?
    private var isFinishingCapture = false
    private var recordingStartedAt: CFAbsoluteTime = 0
    private var observers: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: .snapClipSettingsWindowWillClose, object: nil, queue: .main) { [weak self] _ in
                self?.stop()
            }
        )
        observers.append(
            nc.addObserver(forName: .snapClipStopShortcutRecording, object: nil, queue: .main) { [weak self] _ in
                self?.stop()
            }
        )
    }

    deinit {
        stop()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func start(
        id: UUID,
        captureView: ShortcutKeyCaptureNSView?,
        onCapture: @escaping (ShortcutSpec) -> Void
    ) {
        stop()

        activeId = id
        isFinishingCapture = false
        recordingStartedAt = CFAbsoluteTimeGetCurrent()
        self.onCapture = onCapture
        liveModifiers = []
        rejectedHint = nil

        HotkeyManager.shared.suspend()

        // 强制唤醒应用与宿主窗口（修复 .nonactivatingPanel 右键菜单关闭或点按钮后丢 KeyWindow 导致 localMonitor 收不到键的问题）
        NSApp.activate()
        if let window = captureView?.window {
            window.makeKeyAndOrderFront(nil)
            if let captureView {
                window.makeFirstResponder(captureView)
            }
        }

        let installedTap = installCGEventTap()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isRecording else { return event }
            if event.type == .flagsChanged {
                self.updateLiveModifiers(event.modifierFlags)
                return event
            }
            return self.handleAppKitKeyEvent(event) ? nil : event
        }

        // 若当前尚未授予辅助功能导致无法建 CGEventTap，再加一层 globalMonitor 兜底
        if !installedTap {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self, self.isRecording else { return }
                if event.type == .flagsChanged {
                    self.updateLiveModifiers(event.modifierFlags)
                    return
                }
                _ = self.handleAppKitKeyEvent(event)
            }
        }
    }

    func stop(onlyIfId: UUID? = nil) {
        if let onlyIfId, activeId != onlyIfId {
            return
        }

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = eventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
            eventTap = nil
            eventTapSource = nil
        }

        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }

        hintClearWork?.cancel()
        hintClearWork = nil

        let wasActive = (activeId != nil)
        isFinishingCapture = false
        activeId = nil
        onCapture = nil
        liveModifiers = []
        rejectedHint = nil

        if wasActive {
            HotkeyManager.shared.resume()
        }
    }

    func updateLiveModifiers(_ flags: NSEvent.ModifierFlags) {
        guard isRecording else { return }
        let relevant = flags.intersection([.command, .option, .control, .shift])
        if Thread.isMainThread {
            if liveModifiers != relevant {
                liveModifiers = relevant
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRecording else { return }
                if self.liveModifiers != relevant {
                    self.liveModifiers = relevant
                }
            }
        }
    }

    @discardableResult
    func handleAppKitKeyEvent(_ event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return false }
        return processKeyDown(
            keyCode: UInt32(event.keyCode),
            modifiers: event.modifierFlags,
            isRepeat: event.isARepeat
        )
    }

    private func installCGEventTap() -> Bool {
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let session = Unmanaged<ShortcutRecorderSession>.fromOpaque(userInfo).takeUnretainedValue()
                return session.handleCGEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.eventTapSource = source
        return true
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, isRecording {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard isRecording else {
            return Unmanaged.passUnretained(event)
        }

        let mods = Self.modifierFlags(from: event.flags)
        if type == .flagsChanged {
            updateLiveModifiers(mods)
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        guard !isFinishingCapture else { return nil }

        let outcome = Self.evaluateKeyEvent(keyCode: keyCode, modifiers: mods, isRepeat: isRepeat)
        switch outcome {
        case .ignore:
            return nil
        case .cancel:
            isFinishingCapture = true
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
            DispatchQueue.main.async { [weak self] in
                self?.stop()
            }
            return nil
        case .needsModifier:
            DispatchQueue.main.async { [weak self] in
                NSSound.beep()
                self?.showRejectedHint("请搭配 ⌥ / ⌃ / ⌘")
            }
            return nil
        case .captured(let spec):
            isFinishingCapture = true
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let callback = self.onCapture
                self.stop()
                SoundEffectPlayer.shared.play(.copy)
                callback?(spec)
            }
            return nil
        }
    }

    @discardableResult
    private func processKeyDown(
        keyCode: UInt32,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool
    ) -> Bool {
        guard isRecording, !isFinishingCapture else { return false }

        let outcome = Self.evaluateKeyEvent(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat)
        switch outcome {
        case .ignore:
            return true
        case .cancel:
            isFinishingCapture = true
            stop()
            return true
        case .needsModifier:
            NSSound.beep()
            showRejectedHint("请搭配 ⌥ / ⌃ / ⌘")
            return true
        case .captured(let spec):
            isFinishingCapture = true
            let callback = onCapture
            stop()
            SoundEffectPlayer.shared.play(.copy)
            callback?(spec)
            return true
        }
    }

    private func showRejectedHint(_ text: String) {
        hintClearWork?.cancel()
        rejectedHint = text
        let work = DispatchWorkItem { [weak self] in
            self?.rejectedHint = nil
        }
        hintClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    static func modifierFlags(from cgFlags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if cgFlags.contains(.maskCommand) { result.insert(.command) }
        if cgFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgFlags.contains(.maskControl) { result.insert(.control) }
        if cgFlags.contains(.maskShift) { result.insert(.shift) }
        return result
    }

    static func modifierPreviewString(_ flags: NSEvent.ModifierFlags) -> String {
        var parts = ""
        if flags.contains(.control) { parts += "⌃" }
        if flags.contains(.option) { parts += "⌥" }
        if flags.contains(.shift) { parts += "⇧" }
        if flags.contains(.command) { parts += "⌘" }
        return parts
    }

    /// 可单元测试的按键评估纯逻辑：
    /// - 忽略纯修饰键与按键长按重复
    /// - 单按 Esc 取消录制
    /// - 支持任意 ⌘/⌥/⌃ 组合键（如 ⌥2 / ⌃1 / ⌘⇧K）及独立功能键 F1~F20
    /// - 拒绝裸字符键/裸 Shift+字符键，避免吞掉日常打字
    static func evaluateKeyEvent(
        keyCode: UInt32,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool
    ) -> ShortcutCaptureOutcome {
        // 纯修饰键 keyCode（Command / Shift / CapsLock / Option / Control / Fn）
        let modifierOnlyKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        if isRepeat || modifierOnlyKeyCodes.contains(keyCode) {
            return .ignore
        }

        let mods = modifiers.intersection([.command, .option, .control, .shift])
        if keyCode == 53 && mods.isEmpty {
            return .cancel
        }

        let functionKeyCodes: Set<UInt32> = [
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1..F12
            105, 107, 113, 106, 64, 79, 80, 90                       // F13..F20
        ]
        let hasPrimaryMod = mods.contains(.command) || mods.contains(.option) || mods.contains(.control)
        guard hasPrimaryMod || functionKeyCodes.contains(keyCode) else {
            return .needsModifier
        }

        return .captured(ShortcutSpec(keyCode: keyCode, modifiers: mods.rawValue))
    }
}

struct ShortcutRecorderView: View {
    let shortcut: ShortcutSpec?
    let allowClear: Bool
    var compact: Bool = false
    var emptyLabel: String = "未设置"
    let onChange: (ShortcutSpec?) -> Void

    @ObservedObject private var session = ShortcutRecorderSession.shared
    @State private var recorderId = UUID()
    @State private var isHovered = false
    @State private var captureView: ShortcutKeyCaptureNSView? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var isRecording: Bool {
        session.activeId == recorderId
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    session.stop(onlyIfId: recorderId)
                } else {
                    session.start(id: recorderId, captureView: captureView) { spec in
                        onChange(spec)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if isRecording {
                        Circle()
                            .fill(session.rejectedHint != nil ? Color.orange : Color.white)
                            .frame(width: 6, height: 6)
                    }
                    Text(labelText)
                        .font(.system(size: compact ? 11.5 : 12, weight: .semibold, design: .rounded))
                        .fixedSize()
                }
                .foregroundStyle(isRecording ? Color.white : (shortcut == nil ? LiquidGlass.inkSecondary(colorScheme) : LiquidGlass.inkPrimary(colorScheme)))
                .frame(minWidth: compact ? 92 : 96)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(height: compact ? 26 : 28)
                .background {
                    if isRecording {
                        LiquidGlassActiveCapsule(glowRadius: 8)
                    } else {
                        Capsule()
                            .fill(isHovered ? LiquidGlass.elevatedRowFill(colorScheme) : LiquidGlass.inputFieldFill(colorScheme))
                    }
                }
                .overlay {
                    if !isRecording {
                        Capsule()
                            .stroke(
                                isHovered
                                    ? LiquidGlass.accentGlow.opacity(0.38)
                                    : LiquidGlass.hairline(colorScheme),
                                lineWidth: 0.85
                            )
                    }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .background(
                ShortcutKeyCaptureBridge { view in
                    if captureView !== view {
                        captureView = view
                    }
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            )

            if allowClear && shortcut != nil && !isRecording {
                Button {
                    onChange(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help("清除此快捷键")
            }
        }
        .onDisappear {
            session.stop(onlyIfId: recorderId)
        }
    }

    private var labelText: String {
        if isRecording {
            if let hint = session.rejectedHint {
                return hint
            }
            let live = ShortcutRecorderSession.modifierPreviewString(session.liveModifiers)
            if !live.isEmpty {
                return "\(live) …"
            }
            return "按下快捷键…"
        }
        if let shortcut { return shortcut.displayString }
        return emptyLabel
    }
}
