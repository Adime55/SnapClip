import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class PinWindowManager {
    static let shared = PinWindowManager()

    private var controllers: [UUID: PinWindowController] = [:]

    private init() {}

    func pin(cgImage: CGImage, initialScreenRect: NSRect?) {
        let controller = PinWindowController(cgImage: cgImage, initialScreenRect: initialScreenRect) { [weak self] id in
            self?.controllers.removeValue(forKey: id)
        }
        controllers[controller.id] = controller
        controller.show()
    }

    func closeAll() {
        let all = Array(controllers.values)
        controllers.removeAll()
        all.forEach { $0.close() }
    }
}

@objc(SnapClipPinFloatingPanel)
private final class PinFloatingPanel: NSPanel {
    var onCopyKey: (() -> Void)?
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscapeKey?()
            return
        }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.keyCode == 8 && mods == .command {
            onCopyKey?()
            return
        }
        super.keyDown(with: event)
    }
}

final class PinWindowController: NSObject {
    let id = UUID()
    private let cgImage: CGImage
    private let panel: PinFloatingPanel
    private let pinView: PinContentView
    private let onClosed: (UUID) -> Void
    private let basePointSize: NSSize
    private var zoomScale: CGFloat = 1.0
    private var windowOpacity: CGFloat = 1.0

    /// 可单元测试的贴图窗口拖拽原点纯计算（避免依赖脆弱的 NSImageView isMovableByWindowBackground）
    static func computeDraggedWindowOrigin(
        initialOrigin: NSPoint,
        dragStartMouse: NSPoint,
        currentMouse: NSPoint
    ) -> NSPoint {
        NSPoint(
            x: (initialOrigin.x + (currentMouse.x - dragStartMouse.x)).rounded(),
            y: (initialOrigin.y + (currentMouse.y - dragStartMouse.y)).rounded()
        )
    }

    init(cgImage: CGImage, initialScreenRect: NSRect?, onClosed: @escaping (UUID) -> Void) {
        self.cgImage = cgImage
        self.onClosed = onClosed

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let naturalSize = NSSize(
            width: max(80, CGFloat(cgImage.width) / scale),
            height: max(60, CGFloat(cgImage.height) / scale)
        )
        let targetRect: NSRect
        if let initialScreenRect, initialScreenRect.width >= 40, initialScreenRect.height >= 40 {
            self.basePointSize = initialScreenRect.size
            targetRect = initialScreenRect
        } else {
            self.basePointSize = naturalSize
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
            targetRect = NSRect(
                x: visible.midX - naturalSize.width / 2,
                y: visible.midY - naturalSize.height / 2,
                width: naturalSize.width,
                height: naturalSize.height
            )
        }

        let p = PinFloatingPanel(
            contentRect: targetRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.sharingType = .readOnly
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        self.panel = p

        let image = NSImage(cgImage: cgImage, size: basePointSize)
        self.pinView = PinContentView(image: image, cgImage: cgImage)
        super.init()

        p.onCopyKey = { [weak self] in self?.handleCopyShortcut() }
        p.onEscapeKey = { [weak self] in
            guard let self else { return }
            if self.pinView.isLiveTextActive {
                self.pinView.disableInPlaceOCR()
                self.panel.isMovableByWindowBackground = true
                self.pinView.showToastHUD("已退出原地识字")
            } else {
                self.close()
            }
        }

        pinView.onDoubleClick = { [weak self] in self?.close() }
        pinView.onScrollZoom = { [weak self] deltaY, optionHeld in
            if optionHeld {
                self?.applyOpacity(deltaY: deltaY)
            } else {
                self?.applyZoom(deltaY: deltaY)
            }
        }
        pinView.onCopy = { [weak self] in self?.handleCopyShortcut() }
        pinView.onToggleOCR = { [weak self] in self?.toggleInPlaceOCR() }
        pinView.onSave = { [weak self] in self?.savePNG() }
        pinView.onToggleOpacity = { [weak self] in self?.toggleHalfOpacity() }
        pinView.onResetZoom = { [weak self] in self?.resetZoom() }
        pinView.onClose = { [weak self] in self?.close() }
        pinView.onCloseAll = { PinWindowManager.shared.closeAll() }

        panel.contentView = pinView
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        pinView.disableInPlaceOCR()
        panel.orderOut(nil)
        panel.close()
        onClosed(id)
    }

    private func applyZoom(deltaY: CGFloat) {
        let factor: CGFloat = deltaY > 0 ? 1.08 : 0.92
        let nextScale = min(4.0, max(0.2, zoomScale * factor))
        guard abs(nextScale - zoomScale) > 0.001 else { return }
        zoomScale = nextScale

        let newSize = NSSize(
            width: max(60, (basePointSize.width * zoomScale).rounded()),
            height: max(45, (basePointSize.height * zoomScale).rounded())
        )
        let current = panel.frame
        let newOrigin = NSPoint(
            x: current.midX - newSize.width / 2,
            y: current.midY - newSize.height / 2
        )
        panel.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        pinView.showZoomHUD(percent: Int((zoomScale * 100).rounded()))
    }

    private func applyOpacity(deltaY: CGFloat) {
        let step: CGFloat = deltaY > 0 ? 0.06 : -0.06
        let next = min(1.0, max(0.25, windowOpacity + step))
        guard abs(next - windowOpacity) > 0.001 else { return }
        windowOpacity = next
        panel.alphaValue = windowOpacity
        pinView.showToastHUD("透明度 \(Int((windowOpacity * 100).rounded()))%")
    }

    private func toggleHalfOpacity() {
        windowOpacity = windowOpacity > 0.7 ? 0.5 : 1.0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = windowOpacity
        }
        pinView.showToastHUD("透明度 \(Int((windowOpacity * 100).rounded()))%")
    }

    private func resetZoom() {
        zoomScale = 1.0
        windowOpacity = 1.0
        panel.alphaValue = 1.0
        let current = panel.frame
        let newOrigin = NSPoint(
            x: current.midX - basePointSize.width / 2,
            y: current.midY - basePointSize.height / 2
        )
        panel.setFrame(NSRect(origin: newOrigin, size: basePointSize), display: true)
        pinView.showZoomHUD(percent: 100)
    }

    private func handleCopyShortcut() {
        if let selected = pinView.selectedLiveText, !selected.isEmpty {
            FocusPasteEngine.shared.copyText(selected, transient: false)
            SoundEffectPlayer.shared.play(.copy)
            pinView.showToastHUD("已复制文字")
            return
        }
        ClipboardMonitor.shared.recordCapturedScreenshot(cgImage)
        SoundEffectPlayer.shared.play(.copy)
        pinView.showToastHUD("已复制图片")
    }

    /// 贴图原地开启/关闭 Live Text 划词复制（绝不弹割裂新窗）
    private func toggleInPlaceOCR() {
        if pinView.isLiveTextActive {
            pinView.disableInPlaceOCR()
            panel.isMovableByWindowBackground = true
            pinView.showToastHUD("已恢复拖动模式")
            return
        }
        panel.isMovableByWindowBackground = false
        panel.makeKey()
        Task { @MainActor in
            pinView.enableInPlaceOCR { [weak self] success in
                guard let self else { return }
                if !success {
                    self.panel.isMovableByWindowBackground = true
                }
            }
        }
    }

    private static let saveFilenameFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        return df
    }()

    private func savePNG() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SnapClip_\(Self.saveFilenameFormatter.string(from: Date())).png"
        panel.directoryURL = URL(fileURLWithPath: AppSettings.shared.screenshotSaveDirectory)

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url, options: .atomic)
                SoundEffectPlayer.shared.play(.saveOrOCR)
                pinView.showToastHUD("已保存")
            }
        }
    }
}

private final class PinToolbarState: ObservableObject {
    @Published var ocrActive: Bool = false
}

/// 贴图窗口悬停微型 Liquid Glass 胶囊操作栏
private struct PinHoverToolbarView: View {
    @ObservedObject var state: PinToolbarState
    let onCopy: () -> Void
    let onToggleOCR: () -> Void
    let onToggleOpacity: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            AppleGlassIconButton(systemImage: "doc.on.doc", help: "复制图片 / 选中文字 (⌘C)", size: 24, action: onCopy)
            AppleGlassIconButton(
                systemImage: "doc.text.viewfinder",
                help: state.ocrActive ? "退出原地识字" : "原地识字划词",
                isActive: state.ocrActive,
                size: 24,
                action: onToggleOCR
            )
            AppleGlassIconButton(systemImage: "circle.lefthalf.filled", help: "切换半透明 (⌥+滚轮微调)", size: 24, action: onToggleOpacity)
            AppleGlassIconButton(systemImage: "square.and.arrow.down", help: "保存 PNG", size: 24, action: onSave)
            AppleGlassIconButton(systemImage: "xmark", help: "关闭贴图 (双击 / Esc)", size: 24, action: onClose)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .withinWindow)
                LiquidGlass.toolbarTint(colorScheme)
            }
            .clipShape(Capsule())
        )
        .overlay(
            Capsule()
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(0.24), radius: 10, y: 3)
        .fixedSize()
    }
}

/// 不拦截鼠标事件的贴图画布：让点击与拖拽 100% 穿透给 PinContentView，彻底解决 NSImageView 吞事件导致贴图无法拖动的问题
private final class NonInteractivePinImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PinContentView: NSView {
    private let image: NSImage
    private let cgImage: CGImage
    private let imageView = NonInteractivePinImageView()
    private let hudLabel = NSTextField(labelWithString: "")
    private let toolbarState = PinToolbarState()
    private var hoverBarHost: NSHostingView<PinHoverToolbarView>?
    private var liveTextView: InPlaceLiveTextOverlayView?
    private var ocrTask: Task<Void, Never>?
    private var hudHideWork: DispatchWorkItem?
    private var trackingAreaRef: NSTrackingArea?
    private var isDraggingWindow = false
    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero

    var onDoubleClick: (() -> Void)?
    var onScrollZoom: ((CGFloat, Bool) -> Void)?
    var onCopy: (() -> Void)?
    var onToggleOCR: (() -> Void)?
    var onSave: (() -> Void)?
    var onToggleOpacity: (() -> Void)?
    var onResetZoom: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?

    var isLiveTextActive: Bool { liveTextView != nil }
    var selectedLiveText: String? {
        guard let lt = liveTextView, lt.hasActiveSelection else { return nil }
        return lt.selectedText
    }

    init(image: NSImage, cgImage: CGImage) {
        self.image = image
        self.cgImage = cgImage
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor

        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        hudLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        hudLabel.textColor = .white
        hudLabel.alignment = .center
        hudLabel.wantsLayer = true
        hudLabel.layer?.backgroundColor = LiquidGlass.accentNSColor.withAlphaComponent(0.90).cgColor
        hudLabel.layer?.cornerRadius = 12
        hudLabel.layer?.cornerCurve = .continuous
        hudLabel.layer?.borderWidth = 0.8
        hudLabel.layer?.borderColor = NSColor.white.withAlphaComponent(0.5).cgColor
        hudLabel.isHidden = true
        hudLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hudLabel)

        let hoverBar = PinHoverToolbarView(
            state: toolbarState,
            onCopy: { [weak self] in self?.onCopy?() },
            onToggleOCR: { [weak self] in self?.onToggleOCR?() },
            onToggleOpacity: { [weak self] in self?.onToggleOpacity?() },
            onSave: { [weak self] in self?.onSave?() },
            onClose: { [weak self] in self?.onClose?() }
        )
        let host = NSHostingView(rootView: hoverBar)
        host.alphaValue = 0
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        self.hoverBarHost = host

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            host.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            host.centerXAnchor.constraint(equalTo: centerXAnchor),

            hudLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hudLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            hudLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            hudLabel.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { !isLiveTextActive }

    @MainActor
    func enableInPlaceOCR(completion: @escaping (Bool) -> Void) {
        disableInPlaceOCR()
        let overlay = InPlaceLiveTextOverlayView(frame: bounds, cgImage: cgImage)
        overlay.autoresizingMask = [.width, .height]
        if let hoverBarHost {
            addSubview(overlay, positioned: .below, relativeTo: hoverBarHost)
        } else {
            addSubview(overlay)
        }
        self.liveTextView = overlay
        toolbarState.ocrActive = true
        showToastHUD("原地识别中…")

        ocrTask = Task { @MainActor [weak self, weak overlay] in
            guard let self, let overlay else { return }
            do {
                let analysis = try await LiveTextAnalyzerService.shared.analyze(cgImage: self.cgImage)
                guard !Task.isCancelled, self.liveTextView === overlay else { return }
                if analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.disableInPlaceOCR()
                    self.showToastHUD("未识别到文字")
                    completion(false)
                    return
                }
                overlay.applyAnalysis(analysis)
                SoundEffectPlayer.shared.play(.saveOrOCR)
                self.showToastHUD("已识别 · 可直接划词 ⌘C 复制")
                completion(true)
            } catch {
                guard !Task.isCancelled else { return }
                self.disableInPlaceOCR()
                self.showToastHUD("识别失败")
                completion(false)
            }
        }
    }

    func disableInPlaceOCR() {
        ocrTask?.cancel()
        ocrTask = nil
        liveTextView?.removeFromSuperview()
        liveTextView = nil
        toolbarState.ocrActive = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        if !isLiveTextActive && !isDraggingWindow {
            NSCursor.openHand.set()
        }
        if let host = hoverBarHost {
            host.wantsLayer = true
            host.alphaValue = 1.0
            if let layer = host.layer {
                let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = fromOpacity
                anim.toValue = Float(1.0)
                anim.duration = 0.14
                layer.opacity = 1.0
                layer.add(anim, forKey: "pinHoverFade")
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if !isDraggingWindow {
            NSCursor.arrow.set()
        }
        if let host = hoverBarHost {
            host.wantsLayer = true
            if let layer = host.layer {
                let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = fromOpacity
                anim.toValue = Float(0.0)
                anim.duration = 0.16
                layer.opacity = 0.0
                layer.add(anim, forKey: "pinHoverFade")
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if isLiveTextActive {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            isDraggingWindow = false
            onDoubleClick?()
            return
        }
        // 原生 120Hz 窗口原点拖拽：不依赖易失效的 NSImageView/NSPanel 背景拖动，跨屏零延迟且不干扰双击关闭
        if let window {
            isDraggingWindow = true
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = window.frame.origin
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingWindow, !isLiveTextActive, let window else {
            super.mouseDragged(with: event)
            return
        }
        let nextOrigin = PinWindowController.computeDraggedWindowOrigin(
            initialOrigin: dragStartOrigin,
            dragStartMouse: dragStartMouse,
            currentMouse: NSEvent.mouseLocation
        )
        window.setFrameOrigin(nextOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingWindow {
            isDraggingWindow = false
            let pt = convert(event.locationInWindow, from: nil)
            if bounds.contains(pt) && !isLiveTextActive {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }
        super.mouseUp(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > 0.1 {
            onScrollZoom?(event.scrollingDeltaY, event.modifierFlags.contains(.option))
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "复制图片 (⌘C)", action: #selector(handleCopy), keyEquivalent: "").target = self
        menu.addItem(withTitle: isLiveTextActive ? "退出原地识字" : "原地识别文字（划词复制）", action: #selector(handleOCR), keyEquivalent: "").target = self
        menu.addItem(withTitle: "另存为 PNG…", action: #selector(handleSave), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "切换半透明（⌥+滚轮微调）", action: #selector(handleToggleOpacity), keyEquivalent: "").target = self
        menu.addItem(withTitle: "还原 100% 大小与不透明", action: #selector(handleResetZoom), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "关闭贴图（双击）", action: #selector(handleCloseButton), keyEquivalent: "").target = self
        menu.addItem(withTitle: "关闭全部贴图", action: #selector(handleCloseAll), keyEquivalent: "").target = self
        return menu
    }

    func showZoomHUD(percent: Int) {
        showToastHUD("\(percent)%")
    }

    func showToastHUD(_ message: String) {
        hudHideWork?.cancel()
        hudLabel.stringValue = "  \(message)  "
        hudLabel.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            self?.hudLabel.isHidden = true
        }
        hudHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleOCR() { onToggleOCR?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleToggleOpacity() { onToggleOpacity?() }
    @objc private func handleResetZoom() { onResetZoom?() }
    @objc private func handleCloseButton() { onClose?() }
    @objc private func handleCloseAll() { onCloseAll?() }
}
