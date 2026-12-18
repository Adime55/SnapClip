import AppKit
import SwiftUI
import UniformTypeIdentifiers

@objc(SnapClipScreenshotOverlayWindow)
private final class ScreenshotOverlayWindow: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if NonactivatingFloatingPanel.dispatchStandardEditShortcut(event, in: self) {
            return true
        }
        if onKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        let esc = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 53
        )
        if let esc, onKeyEvent?(esc) == true { return }
    }
}

final class ScreenshotCoordinator {
    static let shared = ScreenshotCoordinator()

    private final class OverlayEntry {
        let displayID: CGDirectDisplayID
        let screen: NSScreen
        let window: ScreenshotOverlayWindow
        let canvas: AnnotationCanvasView
        var toolbarHost: NSHostingView<ScreenshotToolbarView>?

        init(displayID: CGDirectDisplayID, screen: NSScreen, window: ScreenshotOverlayWindow, canvas: AnnotationCanvasView) {
            self.displayID = displayID
            self.screen = screen
            self.window = window
            self.canvas = canvas
        }
    }

    private var entries: [OverlayEntry] = []
    private var activeDisplayID: CGDirectDisplayID?
    private let toolbarState = ScreenshotToolbarState()
    private var isCapturing = false
    private var captureKeyMonitor: Any?
    private var captureGlobalEscMonitor: Any?
    private var delayedCaptureWork: DispatchWorkItem?

    var isActive: Bool { isCapturing }

    private static let saveFilenameFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        return df
    }()

    /// 可单元测试的截图贴图单键判定（仅裸按 P 触发）
    static func shouldTriggerPinShortcut(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection([.command, .shift, .option, .control])
        return keyCode == 35 && relevant.isEmpty
    }

    private init() {}

    /// 延迟 N 秒截图（专用于截取右键菜单、悬停气泡等按热键即消失的界面）
    func beginDelayedCapture(seconds: Int = 3) {
        guard !isCapturing else { return }
        delayedCaptureWork?.cancel()
        let clamped = max(1, min(10, seconds))
        runCountdownStep(remaining: clamped)
    }

    private func runCountdownStep(remaining: Int) {
        if remaining <= 0 {
            delayedCaptureWork = nil
            beginCapture()
            return
        }
        ScreenToastHUD.shared.show("\(remaining) 秒后开始截图…", systemImage: "timer", duration: 0.9)
        let work = DispatchWorkItem { [weak self] in
            self?.runCountdownStep(remaining: remaining - 1)
        }
        delayedCaptureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func beginCapture() {
        delayedCaptureWork?.cancel()
        delayedCaptureWork = nil
        guard !isCapturing else { return }
        isCapturing = true

        // 选区态互斥：若正处于录屏选区遮罩，先自动退出录屏选区避免两层全屏窗叠加抢键（正式录屏中照常放行以便录教程）
        Task { @MainActor in
            if RecordingCoordinator.shared.phase == .selecting {
                RecordingCoordinator.shared.cancelSelection()
            }
        }

        FocusPasteEngine.shared.capturePreviousApp()
        // 若用户未固定主浮窗则截图前先收起；若主动点了图钉固定（例如截教程演示图），则保留浮窗入画
        let shouldHidePanel = FloatingPanelController.shared.isVisible && !FloatingPanelController.shared.viewModel.isPinned
        if shouldHidePanel {
            FloatingPanelController.shared.hideIfVisible()
        }

        Task { @MainActor in
            if shouldHidePanel {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            do {
                let snapshots = try await ScreenCaptureService.captureAllDisplays()
                self.presentOverlays(for: snapshots)
            } catch {
                self.isCapturing = false
                self.showCaptureError(error)
            }
        }
    }

    private func presentOverlays(for snapshots: [CaptureDisplaySnapshot]) {
        dismissOverlays()
        toolbarState.selectedTool = .select
        // 记忆上次标注颜色与线宽，连续标图无需重复切换
        let savedColorId = AppSettings.shared.lastAnnotationColorId
        toolbarState.selectedColor = AnnotationColor.palette.first(where: { $0.id == savedColorId }) ?? .defaultColor
        let savedWidth = CGFloat(AppSettings.shared.lastAnnotationStrokeWidth)
        toolbarState.strokeWidth = StrokeWidthOption.allCases.min(by: { abs($0.rawValue - savedWidth) < abs($1.rawValue - savedWidth) }) ?? .medium
        toolbarState.canUndo = false
        toolbarState.canRedo = false
        toolbarState.ocrPhase = .inactive

        var created: [OverlayEntry] = []

        for snapshot in snapshots {
            let screenFrame = snapshot.screen.frame
            // 去掉 .nonactivatingPanel，确保全屏截图浮层稳定成为真正活跃的 Key 窗口，按下 Esc / 1-7 / C 零失灵
            let window = ScreenshotOverlayWindow(
                contentRect: screenFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            // 层级设为 popUpMenu + 1 (102)：盖过菜单栏与普通应用，且低于 screenSaver (1000) 避免被第三方录屏软件过滤
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.hidesOnDeactivate = false
            window.sharingType = .readOnly
            window.backgroundColor = .clear
            window.isOpaque = true
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.setFrame(screenFrame, display: true)

            let canvas = AnnotationCanvasView(snapshot: snapshot, toolbarState: toolbarState)
            canvas.frame = NSRect(origin: .zero, size: screenFrame.size)
            canvas.autoresizingMask = [.width, .height]

            let displayID = snapshot.displayID
            canvas.onCanvasBecameActive = { [weak self] in
                self?.switchActiveDisplay(to: displayID)
            }
            canvas.onSelectionStateChanged = { [weak self] rect, isDragging in
                self?.updateToolbarPosition(displayID: displayID, selectionRect: rect, isDragging: isDragging)
            }
            canvas.onDoubleClickConfirm = { [weak self] in
                self?.finishWithCopy()
            }
            canvas.onRightClickCancel = { [weak self] in
                self?.cancelCapture()
            }

            window.contentView = canvas
            window.onKeyEvent = { [weak self] event in
                self?.handleKeyEvent(event) ?? false
            }

            created.append(OverlayEntry(
                displayID: displayID,
                screen: snapshot.screen,
                window: window,
                canvas: canvas
            ))
        }

        entries = created
        NSApp.activate(ignoringOtherApps: true)

        let mouseLocation = NSEvent.mouseLocation
        let initialEntry = entries.first(where: { $0.screen.frame.contains(mouseLocation) }) ?? entries.first
        for entry in entries {
            entry.window.orderFrontRegardless()
        }
        if let initialEntry {
            activeDisplayID = initialEntry.displayID
            initialEntry.window.makeKeyAndOrderFront(nil)
            initialEntry.window.makeFirstResponder(initialEntry.canvas)
            // 异步再补一次焦点确认，防止从全屏应用/热键切换瞬间 WindowServer 尚未完成激活导致漏收 Esc
            DispatchQueue.main.async { [weak initialEntry] in
                guard let initialEntry, self.isCapturing else { return }
                NSApp.activate(ignoringOtherApps: true)
                initialEntry.window.makeKeyAndOrderFront(nil)
                if !initialEntry.canvas.isEditingText && !initialEntry.canvas.isInOCRMode {
                    initialEntry.window.makeFirstResponder(initialEntry.canvas)
                }
            }
        }

        installCaptureKeyMonitor()
    }

    private func installCaptureKeyMonitor() {
        removeCaptureKeyMonitors()
        // 1. 本地按键监听：不依赖脆弱的 event.window 严格匹配，截图期间 100% 稳定接管 Esc / 1-7 / C / O / 回车
        captureKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCapturing else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
        // 2. 全局 Esc 兜底监听：即便系统在特殊全屏空间或安全输入框瞬间未切焦点，按 Esc 也必然立刻退出截图
        captureGlobalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCapturing else { return }
            if event.keyCode == 53 {
                DispatchQueue.main.async {
                    guard self.isCapturing, self.activeEntry?.canvas.isEditingText != true else { return }
                    self.cancelCapture()
                }
            }
        }
    }

    private func removeCaptureKeyMonitors() {
        if let captureKeyMonitor {
            NSEvent.removeMonitor(captureKeyMonitor)
            self.captureKeyMonitor = nil
        }
        if let captureGlobalEscMonitor {
            NSEvent.removeMonitor(captureGlobalEscMonitor)
            self.captureGlobalEscMonitor = nil
        }
    }

    private func ensureToolbarHost(for entry: OverlayEntry) -> NSHostingView<ScreenshotToolbarView> {
        if let existing = entry.toolbarHost {
            return existing
        }
        let toolbarView = ScreenshotToolbarView(
            state: toolbarState,
            onSelectTool: { [weak self] _ in
                self?.activeEntry?.canvas.refreshCursorForCurrentMouse()
                self?.repositionToolbarForActiveEntry()
            },
            onUndo: { [weak self] in self?.activeEntry?.canvas.undo() },
            onRedo: { [weak self] in self?.activeEntry?.canvas.redo() },
            onOCR: { [weak self] in self?.startInPlaceOCR() },
            onTranslate: { [weak self] in self?.startBilingualTranslation() },
            onOCRCopy: { [weak self] in self?.copyInPlaceOCRText(closeAfter: true) },
            onOCRPaste: { [weak self] in self?.pasteInPlaceOCRText() },
            onOCRSaveAsPhrase: { [weak self] in self?.saveInPlaceOCRAsPhrase() },
            onOCRExit: { [weak self] in self?.exitInPlaceOCR() },
            onPin: { [weak self] in self?.finishWithPin() },
            onSave: { [weak self] in self?.finishWithSave() },
            onCancel: { [weak self] in self?.cancelCapture() },
            onCopyDone: { [weak self] in self?.finishWithCopy() }
        )
        let host = NSHostingView(rootView: toolbarView)
        host.isHidden = true
        entry.canvas.addSubview(host)
        entry.toolbarHost = host
        return host
    }

    private var activeEntry: OverlayEntry? {
        if let id = activeDisplayID, let found = entries.first(where: { $0.displayID == id }) {
            return found
        }
        return entries.first
    }

    private func switchActiveDisplay(to displayID: CGDirectDisplayID) {
        if activeDisplayID != displayID {
            for entry in entries where entry.displayID != displayID {
                entry.canvas.clearSelectionFromExternalSwitch()
                entry.toolbarHost?.isHidden = true
            }
            toolbarState.ocrPhase = .inactive
            activeDisplayID = displayID
            if let entry = entries.first(where: { $0.displayID == displayID }) {
                entry.window.makeKeyAndOrderFront(nil)
                entry.window.makeFirstResponder(entry.canvas)
            }
        }
    }

    private func repositionToolbarForActiveEntry() {
        guard let entry = activeEntry else { return }
        DispatchQueue.main.async {
            self.updateToolbarPosition(displayID: entry.displayID, selectionRect: entry.canvas.selectionRect, isDragging: false)
        }
    }

    private func updateToolbarPosition(displayID: CGDirectDisplayID, selectionRect: CGRect?, isDragging: Bool) {
        guard let entry = entries.first(where: { $0.displayID == displayID }) else { return }
        guard !isDragging, let sel = selectionRect, sel.width >= 8, sel.height >= 8 else {
            entry.toolbarHost?.isHidden = true
            entry.toolbarHost?.alphaValue = 0
            return
        }

        let toolbarHost = ensureToolbarHost(for: entry)
        toolbarHost.layoutSubtreeIfNeeded()
        let barSize = toolbarHost.fittingSize
        let canvasBounds = entry.canvas.bounds
        let margin: CGFloat = 10

        var x = sel.maxX - barSize.width
        x = min(max(margin, x), canvasBounds.width - barSize.width - margin)

        // 优先放选区下方，不够空间则放选区上方，再不够则贴选区底部内侧
        var y = sel.maxY + 8
        if y + barSize.height > canvasBounds.height - margin {
            if sel.minY - barSize.height - 8 >= margin {
                y = sel.minY - barSize.height - 8
            } else {
                y = max(margin, sel.maxY - barSize.height - 8)
            }
        }

        let wasHidden = toolbarHost.isHidden
        toolbarHost.frame = NSRect(origin: CGPoint(x: x, y: y), size: barSize)
        if wasHidden {
            toolbarHost.wantsLayer = true
            toolbarHost.alphaValue = 1
            toolbarHost.isHidden = false
            // 用纯 GPU CABasicAnimation 替代泛型 NSHostingView.animator()，避免 230ms Swift 运行时反射扫描
            if let layer = toolbarHost.layer {
                layer.removeAnimation(forKey: "toolbarFadeIn")
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = 0.0
                anim.toValue = 1.0
                anim.duration = 0.10
                anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.opacity = 1.0
                layer.add(anim, forKey: "toolbarFadeIn")
            }
        }
    }

    /// 供单元测试和实时拦截共用的纯键盘工具映射（1矩形 2椭圆 3画笔 4箭头 5马赛克 6文字 7序号，主键盘与小键盘均支持）
    static func annotationTool(forKeyCode keyCode: UInt16) -> AnnotationTool? {
        switch keyCode {
        case 18, 83: return .rect     // 1
        case 19, 84: return .ellipse  // 2
        case 20, 85: return .brush    // 3
        case 21, 86: return .arrow    // 4
        case 23, 87: return .mosaic   // 5
        case 22, 88: return .text     // 6
        case 26, 89: return .number   // 7
        default: return nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        if let entry = activeEntry, entry.canvas.isEditingText {
            return false
        }

        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        // MARK: 原地 OCR 激活期专属流畅热键
        if toolbarState.ocrPhase.isActive {
            switch event.keyCode {
            case 53: // Esc 结束
                cancelCapture()
                return true
            case 0 where flags == .command: // Cmd+A 交给系统 Live Text 全选选区内全部文字
                return false
            case 8 where flags == .command: // Cmd+C：有划选文字时局部复制且保留原地界面继续划词；无划选时复制全文并结束
                let hasPartial = activeEntry?.canvas.ocrHasActiveSelection ?? false
                copyInPlaceOCRText(closeAfter: !hasPartial)
                return true
            case 8 where flags.isEmpty, 36 where flags.isEmpty, 76 where flags.isEmpty: // C / 回车：复制（选中或全文）并收工
                copyInPlaceOCRText(closeAfter: true)
                return true
            case 36 where flags == .command, 76 where flags == .command: // ⌘⏎：直接填入目标输入框
                pasteInPlaceOCRText()
                return true
            case 17 where flags.isEmpty: // T：一键对照翻译已选或全部识别文字
                startBilingualTranslation()
                return true
            default:
                return true
            }
        }

        // 1-7 快速切换标注工具（有选区时一步到位切换）
        if flags.isEmpty, let tool = Self.annotationTool(forKeyCode: event.keyCode) {
            if activeEntry?.canvas.selectionRect != nil {
                return toggleAnnotationTool(tool)
            }
            return false
        }

        switch event.keyCode {
        case 53: // Esc
            cancelCapture()
            return true
        case 31 where flags.isEmpty: // O 原地文字识别
            if activeEntry?.canvas.selectionRect != nil {
                startInPlaceOCR()
                return true
            }
            return false
        case 17 where flags.isEmpty: // T 识别并一键对照翻译
            if activeEntry?.canvas.selectionRect != nil {
                startBilingualTranslation()
                return true
            }
            return false
        case 35 where Self.shouldTriggerPinShortcut(keyCode: event.keyCode, flags: flags): // P 一键贴图置顶到桌面
            if activeEntry?.canvas.selectionRect != nil {
                finishWithPin()
                return true
            }
            return false
        case 36, 76: // Return / Enter -> 确认复制截图
            if activeEntry?.canvas.selectionRect != nil {
                finishWithCopy()
                return true
            }
            return false
        case 8 where flags == .command: // Cmd+C -> 确认复制截图
            if activeEntry?.canvas.selectionRect != nil {
                finishWithCopy()
                return true
            }
            return false
        case 8 where flags.isEmpty: // 裸按 C：有选区时直接复制截图一步到位；无选区时复制放大镜色值
            if activeEntry?.canvas.selectionRect != nil {
                finishWithCopy()
                return true
            }
            if let hex = activeEntry?.canvas.copyHoveredPixelHex() {
                FocusPasteEngine.shared.copyText(hex, transient: false)
                cancelCapture()
                SoundEffectPlayer.shared.play(.copy)
                ScreenToastHUD.shared.show("已复制色值 \(hex)", systemImage: "eyedropper")
                return true
            }
            return false
        case 6 where flags == .command: // Cmd+Z
            activeEntry?.canvas.undo()
            return true
        case 6 where flags == [.command, .shift]: // Cmd+Shift+Z
            activeEntry?.canvas.redo()
            return true
        case 1 where flags == .command: // Cmd+S
            if activeEntry?.canvas.selectionRect != nil {
                finishWithSave()
                return true
            }
            return false

        // 方向键 1px / Shift+10px 微调选区位置
        case 123 where flags.isEmpty || flags == .shift:
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            return activeEntry?.canvas.nudgeSelection(dx: -step, dy: 0) ?? false
        case 124 where flags.isEmpty || flags == .shift:
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            return activeEntry?.canvas.nudgeSelection(dx: step, dy: 0) ?? false
        case 126 where flags.isEmpty || flags == .shift:
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            return activeEntry?.canvas.nudgeSelection(dx: 0, dy: -step) ?? false
        case 125 where flags.isEmpty || flags == .shift:
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            return activeEntry?.canvas.nudgeSelection(dx: 0, dy: step) ?? false

        default:
            return false
        }
    }

    private func toggleAnnotationTool(_ tool: AnnotationTool) -> Bool {
        toolbarState.selectedTool = (toolbarState.selectedTool == tool) ? .select : tool
        activeEntry?.canvas.refreshCursorForCurrentMouse()
        repositionToolbarForActiveEntry()
        return true
    }

    // MARK: - In-Place Live OCR Actions (Zero Popup Window!)

    private func startInPlaceOCR() {
        guard let entry = activeEntry, entry.canvas.selectionRect != nil else { return }
        Task { @MainActor in
            entry.canvas.enterInPlaceOCR { [weak self] phase in
                guard let self else { return }
                let wasAnalyzing = (self.toolbarState.ocrPhase == .analyzing)
                self.toolbarState.ocrPhase = phase
                self.repositionToolbarForActiveEntry()
                if wasAnalyzing, case .ready = phase {
                    SoundEffectPlayer.shared.play(.saveOrOCR)
                }
            }
        }
    }

    private func exitInPlaceOCR() {
        activeEntry?.canvas.exitInPlaceOCR()
        toolbarState.ocrPhase = .inactive
        repositionToolbarForActiveEntry()
    }

    private func copyInPlaceOCRText(closeAfter: Bool) {
        guard let canvas = activeEntry?.canvas else { return }
        let text = canvas.ocrEffectiveText
        guard !text.isEmpty else { return }
        let isPartial = canvas.ocrHasActiveSelection

        FocusPasteEngine.shared.copyText(text, transient: false)
        SoundEffectPlayer.shared.play(.copy)

        if closeAfter {
            dismissOverlays()
            isCapturing = false
            ScreenToastHUD.shared.show(isPartial ? "已复制选中文字" : "已复制识别文字", systemImage: "doc.on.doc.fill")
        } else {
            ScreenToastHUD.shared.show("已复制选中文字（可继续划词或按 Esc 结束）", systemImage: "doc.on.doc.fill", duration: 1.5)
        }
    }

    private func pasteInPlaceOCRText() {
        guard let canvas = activeEntry?.canvas else { return }
        let text = canvas.ocrEffectiveText
        guard !text.isEmpty else { return }

        FocusPasteEngine.shared.pasteText(text, restoreAfter: false) { [weak self] in
            self?.dismissOverlays()
            self?.isCapturing = false
        }
    }

    private func saveInPlaceOCRAsPhrase() {
        guard let canvas = activeEntry?.canvas else { return }
        let text = canvas.ocrEffectiveText
        guard !text.isEmpty else { return }

        dismissOverlays()
        isCapturing = false
        FloatingPanelController.shared.showNewPhraseEditor(prefillContent: text)
    }

    private func startBilingualTranslation() {
        guard let entry = activeEntry, let sel = entry.canvas.selectionRect else { return }
        let screenFrame = entry.screen.frame
        let appKitRect = NSRect(
            x: screenFrame.origin.x + sel.origin.x,
            y: screenFrame.maxY - sel.maxY,
            width: sel.width,
            height: sel.height
        )

        if toolbarState.ocrPhase.isActive {
            let existingText = entry.canvas.ocrEffectiveText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !existingText.isEmpty {
                dismissOverlays()
                isCapturing = false
                Task { @MainActor in
                    BilingualTranslationWindowController.shared.show(sourceText: existingText, anchorScreenRect: appKitRect)
                }
                return
            }
        }

        guard let cropped = entry.canvas.renderCroppedImage() else { return }
        dismissOverlays()
        isCapturing = false
        Task { @MainActor in
            BilingualTranslationWindowController.shared.show(cgImage: cropped, anchorScreenRect: appKitRect)
        }
    }

    // MARK: - Screenshot Finish Actions

    private func finishWithCopy() {
        guard let image = activeEntry?.canvas.renderCroppedImage() else {
            cancelCapture()
            return
        }
        dismissOverlays()
        isCapturing = false
        ClipboardMonitor.shared.recordCapturedScreenshot(image)
        SoundEffectPlayer.shared.play(.screenshotCopy)
        ScreenToastHUD.shared.show("已复制截图到剪贴板", systemImage: "checkmark.circle.fill")
    }

    private func finishWithPin() {
        guard let entry = activeEntry,
              let sel = entry.canvas.selectionRect,
              let image = entry.canvas.renderCroppedImage() else {
            cancelCapture()
            return
        }

        let screenFrame = entry.screen.frame
        let appKitRect = NSRect(
            x: screenFrame.origin.x + sel.origin.x,
            y: screenFrame.maxY - sel.maxY,
            width: sel.width,
            height: sel.height
        )

        dismissOverlays()
        isCapturing = false
        SoundEffectPlayer.shared.play(.pin)
        PinWindowManager.shared.pin(cgImage: image, initialScreenRect: appKitRect)
    }

    private func finishWithSave() {
        guard let image = activeEntry?.canvas.renderCroppedImage() else {
            cancelCapture()
            return
        }
        dismissOverlays()
        ClipboardMonitor.shared.recordCapturedScreenshot(image)
        isCapturing = false

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SnapClip_\(Self.saveFilenameFormatter.string(from: Date())).png"
        panel.directoryURL = URL(fileURLWithPath: AppSettings.shared.screenshotSaveDirectory)

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url, options: .atomic)
                SoundEffectPlayer.shared.play(.saveOrOCR)
                ScreenToastHUD.shared.show("已保存 \(url.lastPathComponent)", systemImage: "square.and.arrow.down")
            }
        }
    }

    func cancelCapture() {
        dismissOverlays()
        isCapturing = false
    }

    private func dismissOverlays() {
        LiquidGlassTooltipController.shared.hideImmediately()
        removeCaptureKeyMonitors()
        for entry in entries {
            entry.canvas.exitInPlaceOCR()
            entry.window.orderOut(nil)
            entry.window.close()
        }
        entries.removeAll()
        activeDisplayID = nil
        toolbarState.ocrPhase = .inactive
        NSCursor.arrow.set()
    }

    private func showCaptureError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法开始截图"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            PermissionsService.shared.openScreenRecordingSettings()
        }
    }
}
