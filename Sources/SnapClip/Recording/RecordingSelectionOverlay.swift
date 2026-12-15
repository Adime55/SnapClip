import AppKit
import QuartzCore
import SwiftUI

/// 录屏选区悬浮控制栏共享状态（仅保留 Dock 真正消费的属性，避免 120Hz 框选拖拽触发无效 SwiftUI 重排）
final class RecordingSelectionDockState: ObservableObject {
    @Published var isFullScreenSelected: Bool = true
    @Published var quality: RecordingQuality = AppSettings.shared.recordingQuality
    @Published var captureSystemAudio: Bool = AppSettings.shared.recordingCaptureSystemAudio
    @Published var showCursor: Bool = AppSettings.shared.recordingShowCursor
}

/// 全屏选区覆盖窗口（去掉 .nonactivatingPanel，确保 Enter / Esc 100% 灵敏不丢键）
@objc(SnapClipRecordingOverlayWindow)
final class RecordingOverlayWindow: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEvent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let esc = NSEvent.keyEvent(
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
        ) {
            _ = onKeyEvent?(esc)
        }
    }
}

/// 纯 GPU CAShapeLayer 实时自动识窗 & 区域框选透明画布（60/120Hz 零卡顿，不冻结底层动态画面）
final class RecordingSelectionCanvasView: NSView {
    private enum RegionHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum DragMode {
        case none
        case creating(origin: CGPoint)
        case moving(startPoint: CGPoint, initialRect: CGRect)
        case resizing(handle: RegionHandle, initialRect: CGRect)
    }

    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let backingScale: CGFloat
    private let windows: [WindowRectInfo]

    var onActivated: (() -> Void)?
    var onTargetChanged: ((RecordingTarget, Bool) -> Void)?
    var onRequestCancel: (() -> Void)?
    var dockExclusionRectProvider: (() -> CGRect?)?

    private(set) var hoveredWindow: WindowRectInfo?
    private(set) var lockedWindow: WindowRectInfo?
    private(set) var customRegion: CGRect?
    private(set) var forceFullScreen: Bool = false

    private var dragMode: DragMode = .none
    private var trackingArea: NSTrackingArea?

    // GPU 图层
    private let dimMaskLayer = CAShapeLayer()
    private let glowBorderLayer = CAShapeLayer()
    private let crispBorderLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let badgeContainerLayer = CALayer()
    private let badgeTextLayer = CATextLayer()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(displayID: CGDirectDisplayID, screen: NSScreen, windows: [WindowRectInfo]) {
        self.displayID = displayID
        self.screen = screen
        self.backingScale = max(1.0, screen.backingScaleFactor)
        self.windows = windows
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        setupGPULayers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupGPULayers() {
        guard let root = layer else { return }
        root.backgroundColor = NSColor.clear.cgColor

        dimMaskLayer.fillRule = .evenOdd
        dimMaskLayer.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
        root.addSublayer(dimMaskLayer)

        glowBorderLayer.fillColor = NSColor.clear.cgColor
        glowBorderLayer.strokeColor = NSColor(srgbRed: 0.45, green: 0.42, blue: 1.0, alpha: 0.45).cgColor
        glowBorderLayer.lineWidth = 4.5
        glowBorderLayer.shadowColor = NSColor(srgbRed: 0.42, green: 0.36, blue: 1.0, alpha: 0.9).cgColor
        glowBorderLayer.shadowRadius = 10
        glowBorderLayer.shadowOpacity = 0.75
        glowBorderLayer.shadowOffset = .zero
        root.addSublayer(glowBorderLayer)

        crispBorderLayer.fillColor = NSColor.clear.cgColor
        crispBorderLayer.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        crispBorderLayer.lineWidth = 1.6
        root.addSublayer(crispBorderLayer)

        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.strokeColor = NSColor(srgbRed: 0.39, green: 0.34, blue: 0.96, alpha: 1.0).cgColor
        handlesLayer.lineWidth = 1.6
        handlesLayer.shadowColor = NSColor.black.cgColor
        handlesLayer.shadowRadius = 3
        handlesLayer.shadowOpacity = 0.25
        handlesLayer.shadowOffset = CGSize(width: 0, height: 1)
        root.addSublayer(handlesLayer)

        badgeContainerLayer.backgroundColor = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.16, alpha: 0.86).cgColor
        badgeContainerLayer.cornerRadius = 9
        badgeContainerLayer.borderWidth = 0.8
        badgeContainerLayer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        badgeContainerLayer.shadowColor = NSColor.black.cgColor
        badgeContainerLayer.shadowRadius = 8
        badgeContainerLayer.shadowOpacity = 0.28
        badgeContainerLayer.shadowOffset = CGSize(width: 0, height: 2)

        badgeTextLayer.contentsScale = backingScale
        badgeTextLayer.fontSize = 12
        badgeTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        badgeTextLayer.foregroundColor = NSColor.white.cgColor
        badgeTextLayer.alignmentMode = .center
        badgeTextLayer.truncationMode = .end
        badgeContainerLayer.addSublayer(badgeTextLayer)
        root.addSublayer(badgeContainerLayer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func layout() {
        super.layout()
        syncGPULayers()
    }

    /// 首次打开时立即按当前鼠标位置探测目标窗口或全屏，无需先挪动鼠标
    func updateInitialHover(globalMousePoint: NSPoint) {
        if screen.frame.contains(globalMousePoint) {
            let local = CGPoint(
                x: globalMousePoint.x - screen.frame.origin.x,
                y: screen.frame.maxY - globalMousePoint.y
            )
            hoveredWindow = hitTestWindow(at: local)
        } else {
            hoveredWindow = nil
        }
        syncGPULayers()
        notifyTargetChanged()
    }

    func setForceFullScreen(_ enabled: Bool) {
        forceFullScreen = enabled
        if enabled {
            customRegion = nil
            lockedWindow = nil
        }
        syncGPULayers()
        notifyTargetChanged()
    }

    func clearCustomSelection() {
        customRegion = nil
        lockedWindow = nil
        forceFullScreen = false
        syncGPULayers()
        notifyTargetChanged()
    }

    func currentTarget() -> RecordingTarget {
        RecordingGeometry.resolveStartTarget(
            displayID: displayID,
            screenFrame: screen.frame,
            backingScale: backingScale,
            customRegion: customRegion,
            lockedWindow: lockedWindow,
            hoveredWindow: hoveredWindow,
            forceFullScreen: forceFullScreen
        )
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        if let rect = customRegion {
            let moved = CGRect(
                x: min(max(0, rect.origin.x + dx), max(0, bounds.width - rect.width)),
                y: min(max(0, rect.origin.y + dy), max(0, bounds.height - rect.height)),
                width: rect.width,
                height: rect.height
            )
            customRegion = moved
            syncGPULayers()
            notifyTargetChanged()
        } else if let win = lockedWindow {
            let r = win.frameInView
            let moved = CGRect(
                x: min(max(0, r.origin.x + dx), max(0, bounds.width - r.width)),
                y: min(max(0, r.origin.y + dy), max(0, bounds.height - r.height)),
                width: r.width,
                height: r.height
            )
            lockedWindow = nil
            customRegion = moved
            syncGPULayers()
            notifyTargetChanged()
        }
    }

    // MARK: - Mouse Interactions

    override func mouseMoved(with event: NSEvent) {
        onActivated?()
        let pt = convert(event.locationInWindow, from: nil)

        // 当鼠标移到下方液态玻璃控制栏操作画质/开始按钮时，冻结已探测到的窗口候选，防止意外丢失目标窗口！
        if let dockRect = dockExclusionRectProvider?(), dockRect.insetBy(dx: -8, dy: -8).contains(pt) {
            NSCursor.arrow.set()
            return
        }

        if let rect = activeEditableRect {
            if let handle = hitTestHandle(at: pt, in: rect) {
                cursor(for: handle).set()
            } else if rect.contains(pt) {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
            return
        }

        NSCursor.crosshair.set()
        guard !forceFullScreen else { return }
        let nextHover = hitTestWindow(at: pt)
        if nextHover?.windowID != hoveredWindow?.windowID {
            hoveredWindow = nextHover
            syncGPULayers()
            notifyTargetChanged()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onActivated?()
        let pt = convert(event.locationInWindow, from: nil)
        if let dockRect = dockExclusionRectProvider?(), dockRect.contains(pt) {
            return
        }

        if let rect = activeEditableRect {
            if let handle = hitTestHandle(at: pt, in: rect) {
                lockedWindow = nil
                customRegion = rect
                dragMode = .resizing(handle: handle, initialRect: rect)
                return
            }
            if rect.contains(pt) {
                lockedWindow = nil
                customRegion = rect
                dragMode = .moving(startPoint: pt, initialRect: rect)
                NSCursor.closedHand.set()
                return
            }
        }

        forceFullScreen = false
        dragMode = .creating(origin: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        switch dragMode {
        case .none:
            return
        case .creating(let origin):
            let dx = abs(pt.x - origin.x)
            let dy = abs(pt.y - origin.y)
            if dx >= 6 || dy >= 6 {
                lockedWindow = nil
                customRegion = CGRect(
                    x: min(origin.x, pt.x),
                    y: min(origin.y, pt.y),
                    width: max(16, dx),
                    height: max(16, dy)
                )
                syncGPULayers()
                notifyTargetChanged()
            }
        case .moving(let startPoint, let initialRect):
            let rawX = initialRect.origin.x + (pt.x - startPoint.x)
            let rawY = initialRect.origin.y + (pt.y - startPoint.y)
            customRegion = CGRect(
                x: min(max(0, rawX), max(0, bounds.width - initialRect.width)),
                y: min(max(0, rawY), max(0, bounds.height - initialRect.height)),
                width: initialRect.width,
                height: initialRect.height
            )
            syncGPULayers()
            notifyTargetChanged()
        case .resizing(let handle, let initialRect):
            customRegion = resizedRect(initialRect: initialRect, handle: handle, point: pt)
            syncGPULayers()
            notifyTargetChanged()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        defer {
            dragMode = .none
            NSCursor.arrow.set()
        }

        if case .creating(let origin) = dragMode {
            let movedDist = hypot(pt.x - origin.x, pt.y - origin.y)
            if movedDist < 6 {
                // 单击某个窗口：锁定该窗口（可微调边框，或直接按回车/点按钮开录）；单击空白桌面：切换到全屏录制目标
                if let win = hitTestWindow(at: pt) {
                    customRegion = nil
                    forceFullScreen = false
                    lockedWindow = win
                } else {
                    customRegion = nil
                    lockedWindow = nil
                    hoveredWindow = nil
                    forceFullScreen = true
                }
                syncGPULayers()
                notifyTargetChanged()
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if customRegion != nil || lockedWindow != nil || forceFullScreen {
            clearCustomSelection()
        } else {
            onRequestCancel?()
        }
    }

    // MARK: - Helpers & GPU Rendering

    private var activeEditableRect: CGRect? {
        if let customRegion { return customRegion }
        if let lockedWindow { return lockedWindow.frameInView }
        return nil
    }

    private func hitTestWindow(at point: CGPoint) -> WindowRectInfo? {
        windows.first { $0.frameInView.contains(point) }
    }

    private func clampedPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(0, pt.x), bounds.width),
            y: min(max(0, pt.y), bounds.height)
        )
    }

    private func notifyTargetChanged() {
        let target = currentTarget()
        let hasLocked = (customRegion != nil || lockedWindow != nil)
        onTargetChanged?(target, hasLocked)
    }

    private func syncGPULayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let target = currentTarget()
        let activeRect: CGRect
        let isFull = target.isFullScreen

        if isFull {
            activeRect = bounds.insetBy(dx: 2, dy: 2)
        } else {
            activeRect = target.localCaptureRect
        }

        // 暗色遮罩挖空（全屏模式极轻边框不遮暗画面，窗口/框选模式柔和压暗外部）
        if isFull {
            dimMaskLayer.path = nil
        } else {
            let maskPath = CGMutablePath()
            maskPath.addRect(bounds)
            maskPath.addRect(activeRect)
            dimMaskLayer.path = maskPath
        }

        let borderPath = CGPath(roundedRect: activeRect, cornerWidth: isFull ? 6 : 4, cornerHeight: isFull ? 6 : 4, transform: nil)
        glowBorderLayer.path = borderPath
        crispBorderLayer.path = borderPath

        // 选区 8 个液态玻璃缩放圆点（仅锁定窗口或手绘区域时显示）
        if let editRect = activeEditableRect {
            let hPath = CGMutablePath()
            for handle in RegionHandle.allCases {
                let c = handleCenter(handle, in: editRect)
                hPath.addEllipse(in: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
            }
            handlesLayer.path = hPath
        } else {
            handlesLayer.path = nil
        }

        // 顶部状态胶囊（清晰提示当前是全屏/窗口/区域以及可直接按回车录制）
        let label: String
        switch target {
        case .fullScreen:
            label = "\(target.badgeText) · 按 ⏎ 录制整个屏幕"
        case .window:
            let suffix = lockedWindow != nil ? "已锁定 · 按 ⏎ 开录" : "按 ⏎ 录此窗口"
            label = "\(target.badgeText) · \(suffix)"
        case .region:
            label = "\(target.badgeText) · 按 ⏎ 开始录制"
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let textW = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        let pillW = min(bounds.width - 28, textW + 24)
        let pillH: CGFloat = 26

        let pillX: CGFloat
        let pillY: CGFloat
        if isFull {
            pillX = ((bounds.width - pillW) / 2).rounded()
            pillY = 44
        } else {
            pillX = min(max(12, activeRect.minX), max(12, bounds.width - pillW - 12)).rounded()
            let aboveY = activeRect.minY - pillH - 10
            pillY = (aboveY >= 12 ? aboveY : min(bounds.height - pillH - 96, activeRect.minY + 10)).rounded()
        }

        badgeContainerLayer.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
        badgeTextLayer.string = label
        badgeTextLayer.frame = CGRect(x: 10, y: 5, width: pillW - 20, height: 18)
    }

    private func handleCenter(_ handle: RegionHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func hitTestHandle(at point: CGPoint, in rect: CGRect) -> RegionHandle? {
        for handle in RegionHandle.allCases {
            let c = handleCenter(handle, in: rect)
            if hypot(point.x - c.x, point.y - c.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(initialRect: CGRect, handle: RegionHandle, point: CGPoint) -> CGRect {
        var minX = initialRect.minX
        var maxX = initialRect.maxX
        var minY = initialRect.minY
        var maxY = initialRect.maxY
        let minSide: CGFloat = 48

        switch handle {
        case .topLeft:
            minX = min(point.x, maxX - minSide); minY = min(point.y, maxY - minSide)
        case .top:
            minY = min(point.y, maxY - minSide)
        case .topRight:
            maxX = max(point.x, minX + minSide); minY = min(point.y, maxY - minSide)
        case .right:
            maxX = max(point.x, minX + minSide)
        case .bottomRight:
            maxX = max(point.x, minX + minSide); maxY = max(point.y, minY + minSide)
        case .bottom:
            maxY = max(point.y, minY + minSide)
        case .bottomLeft:
            minX = min(point.x, maxX - minSide); maxY = max(point.y, minY + minSide)
        case .left:
            minX = min(point.x, maxX - minSide)
        }
        return CGRect(x: max(0, minX), y: max(0, minY), width: max(minSide, maxX - minX), height: max(minSide, maxY - minY))
    }

    private func cursor(for handle: RegionHandle) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }
}

/// 录屏开始前的 Apple Liquid Glass 底部控制条（选全屏 / 选画质 / 录系统声 / 录鼠标 / 一键开录 / 取消）
struct RecordingSelectionDockView: View {
    @ObservedObject var state: RecordingSelectionDockState
    let onToggleFullScreen: () -> Void
    let onSelectQuality: (RecordingQuality) -> Void
    let onToggleAudio: () -> Void
    let onToggleShowCursor: () -> Void
    let onStartRecording: () -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 7) {
            // 全屏一键切换胶囊
            Button(action: onToggleFullScreen) {
                HStack(spacing: 4.5) {
                    Image(systemName: state.isFullScreenSelected ? "rectangle.inset.filled" : "macwindow")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(state.isFullScreenSelected ? "整个屏幕" : "切回全屏")
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize()
                }
                .foregroundStyle(state.isFullScreenSelected ? Color.white : LiquidGlass.inkPrimary(colorScheme))
                .frame(minWidth: 78)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background {
                    if state.isFullScreenSelected {
                        LiquidGlassActiveCapsule(glowRadius: 6)
                    } else {
                        Capsule().fill(LiquidGlass.inputFieldFill(colorScheme))
                    }
                }
                .overlay {
                    if !state.isFullScreenSelected {
                        Capsule().stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.7)
                    }
                }
            }
            .buttonStyle(.plain)
            .glassTooltip("切换录制整个屏幕或当前选定窗口", shortcut: "F")

            divider

            // 画质选择器（超清 60fps / 高清 30fps / 轻量分享）
            LiquidGlassSegmentedControl(
                options: RecordingQuality.allCases,
                selection: Binding(
                    get: { state.quality },
                    set: { onSelectQuality($0) }
                ),
                label: \.shortTitle,
                compact: true
            )
            .glassTooltip("选择录制清晰度与帧率（超清 60fps / 高清 30fps / 轻量分享）")

            divider

            // 录系统声音 + 录鼠标指针双开关（底部直观常驻，一目了然）
            HStack(spacing: 5) {
                dockTogglePill(
                    isOn: state.captureSystemAudio,
                    activeIcon: "speaker.wave.2.fill",
                    inactiveIcon: "speaker.slash",
                    activeTitle: "系统音",
                    inactiveTitle: "静音",
                    tooltip: state.captureSystemAudio ? "已开启录制电脑系统声音，点击切换为静音" : "当前静音录制，点击开启电脑系统声音",
                    action: onToggleAudio
                )

                dockTogglePill(
                    isOn: state.showCursor,
                    activeIcon: "cursorarrow",
                    inactiveIcon: "cursorarrow.slash",
                    activeTitle: "录鼠标",
                    inactiveTitle: "藏鼠标",
                    tooltip: state.showCursor ? "录屏画面中显示鼠标指针，点击隐藏鼠标" : "已隐藏鼠标指针，点击重新录制鼠标",
                    action: onToggleShowCursor
                )
            }

            divider

            // 醒目开始录制主按钮
            Button(action: onStartRecording) {
                HStack(spacing: 5.5) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7.5, height: 7.5)
                    Text("开始录制")
                        .font(.system(size: 12.5, weight: .semibold))
                        .fixedSize()
                    Text("⏎")
                        .font(.system(size: 10.5, weight: .bold))
                        .opacity(0.86)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(
                    LiquidGlassActiveCapsule(
                        tintTop: Color(red: 0.98, green: 0.36, blue: 0.38),
                        tintBottom: Color(red: 0.88, green: 0.19, blue: 0.28),
                        glowColor: Color(red: 0.96, green: 0.28, blue: 0.34),
                        glowRadius: 9
                    )
                )
            }
            .buttonStyle(.plain)
            .glassTooltip("立刻开始录制当前选中的窗口、区域或整个屏幕", shortcut: "⏎")

            AppleGlassIconButton(systemImage: "xmark", help: "取消并退出录屏选区 (Esc)", size: 28, action: onCancel)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.panelTint(colorScheme)
            }
            .clipShape(Capsule())
        }
        .overlay(
            Capsule()
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.18), radius: 20, y: 8)
        .fixedSize()
    }

    private func dockTogglePill(
        isOn: Bool,
        activeIcon: String,
        inactiveIcon: String,
        activeTitle: String,
        inactiveTitle: String,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOn ? activeIcon : inactiveIcon)
                    .font(.system(size: 11, weight: .semibold))
                Text(isOn ? activeTitle : inactiveTitle)
                    .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                    .fixedSize()
            }
            .foregroundStyle(isOn ? LiquidGlass.accentBottom : LiquidGlass.inkSecondary(colorScheme))
            .padding(.horizontal, 9.5)
            .frame(height: 28)
            .background(
                isOn
                    ? LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.12)
                    : LiquidGlass.inputFieldFill(colorScheme),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(
                    isOn ? LiquidGlass.accentGlow.opacity(0.38) : LiquidGlass.hairline(colorScheme),
                    lineWidth: 0.75
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassTooltip(tooltip)
    }

    private var divider: some View {
        Rectangle()
            .fill(LiquidGlass.hairline(colorScheme))
            .frame(width: 0.75, height: 18)
    }
}
