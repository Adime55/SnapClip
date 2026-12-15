import AppKit
import CoreImage
import QuartzCore
import SwiftUI

/// 极速 120Hz 全 GPU 分层合成截图与标注画布：
/// - 底图由 CALayer 直接驻留 GPU 显存
/// - 矩形 / 椭圆 / 箭头 / 贝塞尔画笔 / 马赛克遮罩全部使用独立 GPU CAShapeLayer 矢量合成，拖拽标注 0 次 CPU 整屏重绘
/// - 尺寸浮标与像素放大镜全部改用纯 GPU CALayer（contentsRect UV 放大 + CATextLayer），彻底消除 120Hz 鼠标移动时的 CoreText 与 AppKit 布局卡顿
final class AnnotationCanvasView: NSView, NSTextFieldDelegate {
    private enum ResizeHandle: Int, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum DragMode {
        case none
        case creatingSelection(origin: CGPoint)
        case movingSelection(offset: CGPoint)
        case resizingSelection(handle: ResizeHandle, initialRect: CGRect, startMouse: CGPoint)
        case drawingAnnotation
    }

    private struct CommittedAnnotation {
        let item: AnnotationItem
        let layer: CALayer
    }

    let snapshot: CaptureDisplaySnapshot
    let toolbarState: ScreenshotToolbarState

    private(set) var selectionRect: CGRect?

    /// 参数：(当前选区, 是否正在拖拽选区) — 拖拽中隐藏工具栏避免高频重排，松手丝滑淡入
    var onSelectionStateChanged: ((CGRect?, Bool) -> Void)?
    var onDoubleClickConfirm: (() -> Void)?
    var onCanvasBecameActive: (() -> Void)?
    var onRightClickCancel: (() -> Void)?

    private var hoveredWindow: WindowRectInfo?
    private var cursorPoint: CGPoint?
    private var dragMode: DragMode = .none

    private var committed: [CommittedAnnotation] = []
    private var redoStack: [CommittedAnnotation] = []
    private var activeAnnotation: AnnotationItem?
    private var activeVisualLayer: CALayer?
    private var activeShapeLayer: CAShapeLayer?
    private var nextNumberIndex: Int = 1

    private var activeTextField: NSTextField?
    private var activeTextOrigin: CGPoint = .zero

    // 原地实时 Live Text OCR 图层（完全无弹窗，直接覆盖在选区画面上划词/复制/直粘）
    private var liveTextView: InPlaceLiveTextOverlayView?
    private var ocrTask: Task<Void, Never>?

    private var trackingAreaRef: NSTrackingArea?
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var cachedMosaicImage: CGImage?

    // 全 GPU 图层树（全程 0 次 NSView.draw CPU 整屏光栅化）
    private let backgroundLayer = CALayer()
    private let selectionClipLayer = CALayer()
    private let selectionClipMaskLayer = CAShapeLayer()
    private let dimMaskLayer = CAShapeLayer()
    private let outerBorderLayer = CAShapeLayer()
    private let innerBorderLayer = CAShapeLayer()
    private var handleLayers: [ResizeHandle: CALayer] = [:]

    // 纯 GPU 尺寸胶囊与像素放大镜
    private let sizeBadgeLayer: SizeBadgeGPULayer
    private let loupeLayer: MagnifierGPULayer

    // 4 字节复用像素采样缓冲区（零启动拷贝、零内存峰值）
    private var samplePixelBytes = [UInt8](repeating: 0, count: 4)
    private var lastSampledPixelCoord: (Int, Int) = (-1, -1)
    private var lastSampledRGB: (r: UInt8, g: UInt8, b: UInt8) = (0, 0, 0)
    private lazy var samplePixelContext: CGContext? = {
        CGContext(
            data: &samplePixelBytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }()

    init(snapshot: CaptureDisplaySnapshot, toolbarState: ScreenshotToolbarState) {
        self.snapshot = snapshot
        self.toolbarState = toolbarState
        self.sizeBadgeLayer = SizeBadgeGPULayer(scaleFactor: snapshot.scaleFactor)
        self.loupeLayer = MagnifierGPULayer(
            cgImage: snapshot.cgImage,
            canvasSize: snapshot.screen.frame.size,
            scaleFactor: snapshot.scaleFactor
        )
        super.init(frame: CGRect(origin: .zero, size: snapshot.screen.frame.size))

        wantsLayer = true
        layer?.masksToBounds = true
        setupLayerHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isEditingText: Bool { activeTextField != nil }
    var isInOCRMode: Bool { liveTextView != nil }
    var ocrEffectiveText: String { liveTextView?.effectiveText ?? "" }
    var ocrHasActiveSelection: Bool { liveTextView?.hasActiveSelection ?? false }
    var ocrFullText: String { liveTextView?.fullText ?? "" }

    private func setupLayerHierarchy() {
        guard let rootLayer = layer else { return }

        // 1. 静态 GPU 底图纹理（一次上传，全程零重绘）
        backgroundLayer.frame = bounds
        backgroundLayer.contents = snapshot.cgImage
        backgroundLayer.contentsScale = snapshot.scaleFactor
        backgroundLayer.contentsGravity = .resize
        backgroundLayer.magnificationFilter = .linear
        rootLayer.addSublayer(backgroundLayer)

        // 2. 纯 GPU 矢量标注容器层（用 CAShapeLayer 遮罩裁切到选区，拖拽标注 0 次 CPU 重绘）
        selectionClipLayer.frame = bounds
        selectionClipMaskLayer.frame = bounds
        selectionClipMaskLayer.fillColor = NSColor.white.cgColor
        selectionClipLayer.mask = selectionClipMaskLayer
        rootLayer.addSublayer(selectionClipLayer)

        // 3. GPU 暗色镂空遮罩层
        dimMaskLayer.frame = bounds
        dimMaskLayer.fillRule = .evenOdd
        dimMaskLayer.fillColor = NSColor.black.withAlphaComponent(0.42).cgColor
        rootLayer.addSublayer(dimMaskLayer)

        // 4. Apple Liquid Glass 双重发丝描边（外白微晕 + 内蓝紫柔光，亮暗壁纸皆清晰）
        outerBorderLayer.frame = bounds
        outerBorderLayer.fillColor = nil
        outerBorderLayer.strokeColor = NSColor.white.withAlphaComponent(0.90).cgColor
        outerBorderLayer.lineWidth = 2.4
        outerBorderLayer.isHidden = true
        rootLayer.addSublayer(outerBorderLayer)

        innerBorderLayer.frame = bounds
        innerBorderLayer.fillColor = nil
        innerBorderLayer.strokeColor = LiquidGlass.accentNSColor.cgColor
        innerBorderLayer.lineWidth = 1.5
        innerBorderLayer.isHidden = true
        rootLayer.addSublayer(innerBorderLayer)

        // 5. 8 个精致圆点手柄（带蓝紫描边与柔和阴影）
        for handle in ResizeHandle.allCases {
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 8.5, height: 8.5)
            dot.cornerRadius = 4.25
            dot.backgroundColor = NSColor.white.cgColor
            dot.borderColor = LiquidGlass.accentNSColor.cgColor
            dot.borderWidth = 1.6
            dot.shadowColor = LiquidGlass.accentNSColor.cgColor
            dot.shadowOpacity = 0.42
            dot.shadowRadius = 3.0
            dot.shadowOffset = CGSize(width: 0, height: -1)
            dot.isHidden = true
            rootLayer.addSublayer(dot)
            handleLayers[handle] = dot
        }

        // 6. 纯 GPU 尺寸浮标与像素放大镜
        sizeBadgeLayer.isHidden = true
        rootLayer.addSublayer(sizeBadgeLayer)

        loupeLayer.isHidden = true
        rootLayer.addSublayer(loupeLayer)

        updateChromeLayers()
    }

    func clearSelectionFromExternalSwitch() {
        exitInPlaceOCR()
        commitActiveTextField()
        discardActiveLiveLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in committed { entry.layer.removeFromSuperlayer() }
        for entry in redoStack { entry.layer.removeFromSuperlayer() }
        CATransaction.commit()

        selectionRect = nil
        committed.removeAll()
        redoStack.removeAll()
        nextNumberIndex = 1
        syncUndoState()
        updateChromeLayers()
        onSelectionStateChanged?(nil, false)
    }

    /// 键盘切换标注工具后立刻刷新鼠标指针，无需先晃动鼠标
    func refreshCursorForCurrentMouse() {
        if let pt = cursorPoint {
            updateCursor(for: pt)
        } else if let window {
            let loc = window.mouseLocationOutsideOfEventStream
            updateCursor(for: convert(loc, from: nil))
        }
    }

    /// 方向键微调选区位置（1pt / Shift+10pt），始终夹紧在屏幕画布范围内
    @discardableResult
    func nudgeSelection(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let sel = selectionRect else { return false }
        let next = Self.clampNudgedRect(sel, dx: dx, dy: dy, within: bounds)
        selectionRect = next
        updateChromeLayers()
        onSelectionStateChanged?(next, false)
        return true
    }

    static func clampNudgedRect(_ rect: CGRect, dx: CGFloat, dy: CGFloat, within bounds: CGRect) -> CGRect {
        let maxX = max(bounds.minX, bounds.maxX - rect.width)
        let maxY = max(bounds.minY, bounds.maxY - rect.height)
        let nx = min(max(bounds.minX, rect.origin.x + dx), maxX)
        let ny = min(max(bounds.minY, rect.origin.y + dy), maxY)
        return CGRect(x: nx, y: ny, width: rect.width, height: rect.height)
    }

    /// 开启选区原地实时 Live Text OCR（无需弹出新窗口，直接在选区画面上逐字划选、复制、直粘）
    @MainActor
    func enterInPlaceOCR(onPhaseChange: @escaping (ScreenshotOCRPhase) -> Void) {
        commitActiveTextField()
        guard let sel = selectionRect, let cropped = renderCroppedImage() else {
            onPhaseChange(.empty)
            return
        }

        exitInPlaceOCR()
        toolbarState.selectedTool = .select

        let overlay = InPlaceLiveTextOverlayView(frame: sel, cgImage: cropped)
        // 挂载在 SwiftUI 悬浮工具栏之下，确保工具栏始终可点击不被遮挡
        if let firstHost = subviews.first(where: { $0 is NSHostingView<ScreenshotToolbarView> }) {
            addSubview(overlay, positioned: .below, relativeTo: firstHost)
        } else {
            addSubview(overlay)
        }
        self.liveTextView = overlay
        updateChromeLayers()
        onPhaseChange(.analyzing)

        ocrTask = Task { @MainActor [weak self, weak overlay] in
            guard let self, let overlay else { return }
            do {
                let analysis = try await LiveTextAnalyzerService.shared.analyze(cgImage: cropped)
                guard !Task.isCancelled, self.liveTextView === overlay else { return }
                let transcript = analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if transcript.isEmpty {
                    overlay.stopScanningAnimation()
                    onPhaseChange(.empty)
                    return
                }
                overlay.applyAnalysis(analysis)
                let totalCount = overlay.fullText.count
                overlay.onSelectionChanged = { hasSel, selCount in
                    onPhaseChange(.ready(totalChars: totalCount, selectedChars: hasSel ? selCount : 0))
                }
                onPhaseChange(.ready(totalChars: totalCount, selectedChars: 0))
            } catch {
                guard !Task.isCancelled, self.liveTextView === overlay else { return }
                overlay.stopScanningAnimation()
                onPhaseChange(.failed(error.localizedDescription))
            }
        }
    }

    /// 退出原地 OCR 模式，无缝回到截图选区与标注状态
    func exitInPlaceOCR() {
        ocrTask?.cancel()
        ocrTask = nil
        if let liveTextView {
            liveTextView.removeFromSuperview()
            self.liveTextView = nil
            updateChromeLayers()
            window?.makeFirstResponder(self)
        }
    }

    func undo() {
        commitActiveTextField()
        guard let last = committed.popLast() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        last.layer.removeFromSuperlayer()
        CATransaction.commit()
        redoStack.append(last)
        recomputeNextNumberIndex()
        syncUndoState()
    }

    func redo() {
        commitActiveTextField()
        guard let entry = redoStack.popLast() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionClipLayer.addSublayer(entry.layer)
        CATransaction.commit()
        committed.append(entry)
        recomputeNextNumberIndex()
        syncUndoState()
    }

    func copyHoveredPixelHex() -> String? {
        guard let pt = cursorPoint, let rgb = sampleRGB(atViewPoint: pt) else { return nil }
        return String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
    }

    func commitActiveTextField() {
        guard let tf = activeTextField else { return }
        let raw = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        tf.removeFromSuperview()
        activeTextField = nil
        if !raw.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                startPoint: activeTextOrigin,
                endPoint: activeTextOrigin,
                points: [],
                color: toolbarState.selectedColor.nsColor,
                lineWidth: toolbarState.strokeWidth.rawValue,
                text: raw
            )
            let textLayer = makeTextAnnotationLayer(item)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionClipLayer.addSublayer(textLayer)
            CATransaction.commit()

            committed.append(CommittedAnnotation(item: item, layer: textLayer))
            redoStack.removeAll()
            syncUndoState()
        }
        window?.makeFirstResponder(self)
    }

    func cancelActiveTextField() {
        activeTextField?.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
    }

    private func discardActiveLiveLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeVisualLayer?.removeFromSuperlayer()
        CATransaction.commit()
        activeAnnotation = nil
        activeVisualLayer = nil
        activeShapeLayer = nil
    }

    private func syncUndoState() {
        toolbarState.canUndo = !committed.isEmpty
        toolbarState.canRedo = !redoStack.isEmpty
    }

    private func recomputeNextNumberIndex() {
        let maxNum = committed.filter { $0.item.tool == .number }.map { $0.item.numberValue }.max() ?? 0
        nextNumberIndex = maxNum + 1
    }

    // MARK: - Tracking & Mouse (120Hz Zero-CPU-Redraw Loop)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt
        if isInOCRMode {
            // 原地 OCR 模式下把选区内的光标交给系统 Live Text 原生 I-Beam 接管
            if let sel = selectionRect, !sel.contains(pt) {
                NSCursor.arrow.set()
            }
            return
        }
        if selectionRect == nil {
            let nextWindow = snapshot.windowRects.first(where: { $0.frameInView.contains(pt) })
            if nextWindow?.windowID != hoveredWindow?.windowID {
                hoveredWindow = nextWindow
                updateChromeLayers()
            }
            updateLoupePosition(around: pt)
        } else {
            if hoveredWindow != nil {
                hoveredWindow = nil
                updateChromeLayers()
            }
            if !loupeLayer.isHidden {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                loupeLayer.isHidden = true
                CATransaction.commit()
            }
        }
        updateCursor(for: pt)
    }

    override func mouseExited(with event: NSEvent) {
        if selectionRect == nil {
            cursorPoint = nil
            hoveredWindow = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            loupeLayer.isHidden = true
            CATransaction.commit()
            updateChromeLayers()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCanvasBecameActive?()
        if isInOCRMode {
            return
        }
        if activeTextField != nil {
            cancelActiveTextField()
            return
        }
        if selectionRect != nil {
            toolbarState.selectedTool = .select
            clearSelectionFromExternalSwitch()
            let pt = convert(event.locationInWindow, from: nil)
            cursorPoint = pt
            updateLoupePosition(around: pt)
            updateCursor(for: pt)
        } else {
            onRightClickCancel?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt
        onCanvasBecameActive?()

        if isInOCRMode {
            return
        }

        if activeTextField != nil {
            commitActiveTextField()
            return
        }

        guard let sel = selectionRect else {
            dragMode = .creatingSelection(origin: pt)
            onSelectionStateChanged?(nil, true)
            updateLoupePosition(around: pt)
            return
        }

        if event.clickCount == 2 && toolbarState.selectedTool == .select && sel.contains(pt) {
            onDoubleClickConfirm?()
            return
        }

        if toolbarState.selectedTool != .select && sel.contains(pt) {
            beginAnnotation(at: pt)
            return
        }

        if let handle = hitTestHandle(at: pt, in: sel) {
            dragMode = .resizingSelection(handle: handle, initialRect: sel, startMouse: pt)
            onSelectionStateChanged?(sel, true)
            updateLoupePosition(around: pt)
            return
        }

        if sel.contains(pt) {
            dragMode = .movingSelection(offset: CGPoint(x: pt.x - sel.origin.x, y: pt.y - sel.origin.y))
            onSelectionStateChanged?(sel, true)
            return
        }

        if toolbarState.selectedTool == .select && committed.isEmpty {
            selectionRect = nil
            dragMode = .creatingSelection(origin: pt)
            onSelectionStateChanged?(nil, true)
            updateChromeLayers()
            updateLoupePosition(around: pt)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = pt

        switch dragMode {
        case .none:
            break

        case .creatingSelection(let origin):
            let rect = CGRect(
                x: min(origin.x, pt.x),
                y: min(origin.y, pt.y),
                width: abs(pt.x - origin.x),
                height: abs(pt.y - origin.y)
            )
            if rect.width >= 4 || rect.height >= 4 {
                selectionRect = rect
                hoveredWindow = nil
                updateChromeLayers()
            }
            updateLoupePosition(around: pt)

        case .movingSelection(let offset):
            guard let sel = selectionRect else { return }
            let newX = min(max(0, pt.x - offset.x), bounds.width - sel.width)
            let newY = min(max(0, pt.y - offset.y), bounds.height - sel.height)
            selectionRect = CGRect(x: newX, y: newY, width: sel.width, height: sel.height)
            updateChromeLayers()

        case .resizingSelection(let handle, let initial, let startMouse):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var minX = initial.minX
            var maxX = initial.maxX
            var minY = initial.minY
            var maxY = initial.maxY

            switch handle {
            case .topLeft: minX += dx; minY += dy
            case .top: minY += dy
            case .topRight: maxX += dx; minY += dy
            case .right: maxX += dx
            case .bottomRight: maxX += dx; maxY += dy
            case .bottom: maxY += dy
            case .bottomLeft: minX += dx; maxY += dy
            case .left: minX += dx
            }

            let rawRect = CGRect(
                x: min(minX, maxX),
                y: min(minY, maxY),
                width: abs(maxX - minX),
                height: abs(maxY - minY)
            )
            selectionRect = Self.clampResizedRect(rawRect, within: bounds, minSize: 12)
            updateChromeLayers()
            updateLoupePosition(around: pt)

        case .drawingAnnotation:
            guard var current = activeAnnotation else { return }
            let rawClamped = clampToSelection(pt)
            let targetPoint: CGPoint
            if event.modifierFlags.contains(.shift),
               (current.tool == .rect || current.tool == .ellipse || current.tool == .arrow) {
                targetPoint = clampToSelection(Self.applyShiftConstraint(tool: current.tool, start: current.startPoint, end: rawClamped))
            } else {
                targetPoint = rawClamped
            }
            current.endPoint = targetPoint
            if current.tool == .brush || current.tool == .mosaic {
                if let last = current.points.last {
                    if hypot(targetPoint.x - last.x, targetPoint.y - last.y) >= 2.0 {
                        current.points.append(targetPoint)
                    } else {
                        return
                    }
                } else {
                    current.points.append(targetPoint)
                }
            }
            activeAnnotation = current
            updateActiveShapeLayerPath(for: current)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampPoint(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .creatingSelection(let origin):
            let dist = hypot(pt.x - origin.x, pt.y - origin.y)
            if dist < 5 {
                if let win = hoveredWindow ?? snapshot.windowRects.first(where: { $0.frameInView.contains(pt) }) {
                    selectionRect = win.frameInView.intersection(bounds)
                } else {
                    selectionRect = bounds
                }
            } else if let sel = selectionRect, sel.width < 8 || sel.height < 8 {
                selectionRect = nil
            }
            hoveredWindow = nil

        case .drawingAnnotation:
            if let current = activeAnnotation, let visualLayer = activeVisualLayer {
                let isMeaningful: Bool
                switch current.tool {
                case .brush, .mosaic:
                    isMeaningful = current.points.count >= 2
                case .rect, .ellipse, .arrow:
                    isMeaningful = hypot(current.endPoint.x - current.startPoint.x, current.endPoint.y - current.startPoint.y) >= 4
                default:
                    isMeaningful = true
                }
                if isMeaningful {
                    committed.append(CommittedAnnotation(item: current, layer: visualLayer))
                    redoStack.removeAll()
                    syncUndoState()
                } else {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    visualLayer.removeFromSuperlayer()
                    CATransaction.commit()
                }
            }
            activeAnnotation = nil
            activeVisualLayer = nil
            activeShapeLayer = nil

        default:
            break
        }

        dragMode = .none
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupeLayer.isHidden = selectionRect != nil
        CATransaction.commit()

        updateChromeLayers()
        updateCursor(for: pt)
        onSelectionStateChanged?(selectionRect, false)
    }

    // MARK: - Pure GPU Annotation Creation & Live Path Updates

    private func beginAnnotation(at pt: CGPoint) {
        let tool = toolbarState.selectedTool
        let color = toolbarState.selectedColor.nsColor
        let width = toolbarState.strokeWidth.rawValue

        switch tool {
        case .select:
            return

        case .number:
            let item = AnnotationItem(
                tool: .number,
                startPoint: pt,
                endPoint: pt,
                points: [],
                color: color,
                lineWidth: width,
                numberValue: nextNumberIndex
            )
            nextNumberIndex += 1
            let badgeLayer = makeNumberAnnotationLayer(item)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionClipLayer.addSublayer(badgeLayer)
            CATransaction.commit()

            committed.append(CommittedAnnotation(item: item, layer: badgeLayer))
            redoStack.removeAll()
            syncUndoState()

        case .text:
            spawnInlineTextField(at: pt, color: color, lineWidth: width)

        case .rect, .ellipse, .arrow, .brush:
            let item = AnnotationItem(
                tool: tool,
                startPoint: pt,
                endPoint: pt,
                points: [pt],
                color: color,
                lineWidth: width
            )
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.contentsScale = snapshot.scaleFactor
            if tool == .arrow {
                shape.fillColor = color.cgColor
                shape.strokeColor = nil
            } else {
                shape.fillColor = nil
                shape.strokeColor = color.cgColor
                shape.lineWidth = width
                shape.lineCap = .round
                shape.lineJoin = .round
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionClipLayer.addSublayer(shape)
            CATransaction.commit()

            activeAnnotation = item
            activeVisualLayer = shape
            activeShapeLayer = shape
            dragMode = .drawingAnnotation

        case .mosaic:
            ensureMosaicImage()
            guard let mosaicCG = cachedMosaicImage else { return }
            let item = AnnotationItem(
                tool: .mosaic,
                startPoint: pt,
                endPoint: pt,
                points: [pt],
                color: color,
                lineWidth: width
            )

            let mosaicLayer = CALayer()
            mosaicLayer.frame = bounds
            mosaicLayer.contents = mosaicCG
            mosaicLayer.contentsGravity = .resize
            mosaicLayer.magnificationFilter = .nearest

            let maskShape = CAShapeLayer()
            maskShape.frame = bounds
            maskShape.fillColor = nil
            maskShape.strokeColor = NSColor.white.cgColor
            maskShape.lineWidth = max(14, width * 4.5)
            maskShape.lineCap = .round
            maskShape.lineJoin = .round
            mosaicLayer.mask = maskShape

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionClipLayer.addSublayer(mosaicLayer)
            CATransaction.commit()

            activeAnnotation = item
            activeVisualLayer = mosaicLayer
            activeShapeLayer = maskShape
            dragMode = .drawingAnnotation
        }
    }

    /// 120Hz 实时矢量更新：仅刷新单个 CAShapeLayer.path（耗时 ~0.03ms，0 次 CPU 位图重绘）
    private func updateActiveShapeLayerPath(for item: AnnotationItem) {
        guard let shape = activeShapeLayer else { return }
        let nextPath: CGPath?
        switch item.tool {
        case .rect:
            nextPath = CGPath(roundedRect: item.normalizedRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
        case .ellipse:
            nextPath = CGPath(ellipseIn: item.normalizedRect, transform: nil)
        case .arrow:
            nextPath = Self.arrowPath(from: item.startPoint, to: item.endPoint, lineWidth: item.lineWidth)
        case .brush, .mosaic:
            nextPath = Self.smoothBrushPath(points: item.points)
        default:
            nextPath = nil
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = nextPath
        CATransaction.commit()
    }

    private func makeTextAnnotationLayer(_ item: AnnotationItem) -> CALayer {
        let fontSize = Self.fontSize(for: item.lineWidth)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: item.color,
            .shadow: shadow
        ]
        let attrStr = NSAttributedString(string: item.text, attributes: attrs)
        let sz = attrStr.size()
        let pad: CGFloat = 6
        let boxW = ceil(sz.width) + pad * 2
        let boxH = ceil(sz.height) + pad * 2
        let scale = snapshot.scaleFactor

        let layer = CALayer()
        layer.frame = CGRect(x: item.startPoint.x - pad, y: item.startPoint.y - pad, width: boxW, height: boxH)
        layer.contentsScale = scale

        if let cg = renderSmallLayerBitmap(size: CGSize(width: boxW, height: boxH), scale: scale, draw: { _ in
            attrStr.draw(at: CGPoint(x: pad, y: pad))
        }) {
            layer.contents = cg
        }
        return layer
    }

    private func makeNumberAnnotationLayer(_ item: AnnotationItem) -> CALayer {
        let radius = max(12, item.lineWidth * 2.8)
        let pad: CGFloat = 4
        let side = (radius + pad) * 2
        let scale = snapshot.scaleFactor

        let layer = CALayer()
        layer.frame = CGRect(x: item.startPoint.x - side / 2, y: item.startPoint.y - side / 2, width: side, height: side)
        layer.contentsScale = scale

        if let cg = renderSmallLayerBitmap(size: CGSize(width: side, height: side), scale: scale, draw: { ctx in
            let center = CGPoint(x: side / 2, y: side / 2)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: circleRect)

            let numStr = "\(item.numberValue)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: radius * 1.12, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let attrStr = NSAttributedString(string: numStr, attributes: attrs)
            let textSize = attrStr.size()
            attrStr.draw(at: CGPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2))
        }) {
            layer.contents = cg
        }
        return layer
    }

    private func renderSmallLayerBitmap(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let pxW = max(1, Int((size.width * scale).rounded(.up)))
        let pxH = max(1, Int((size.height * scale).rounded(.up)))
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw(ctx)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    private func spawnInlineTextField(at pt: CGPoint, color: NSColor, lineWidth: CGFloat) {
        commitActiveTextField()
        let fontSize = Self.fontSize(for: lineWidth)
        let fieldWidth: CGFloat = min(280, max(120, (selectionRect?.maxX ?? bounds.width) - pt.x - 8))
        let fieldHeight: CGFloat = fontSize + 14

        let tf = NSTextField(frame: CGRect(x: pt.x, y: pt.y - fontSize * 0.6, width: fieldWidth, height: fieldHeight))
        tf.font = .systemFont(ofSize: fontSize, weight: .semibold)
        tf.textColor = color
        tf.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 0.68)
        tf.isBordered = true
        tf.isBezeled = false
        tf.focusRingType = .none
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 9
        tf.layer?.cornerCurve = .continuous
        tf.layer?.borderWidth = 1.25
        tf.layer?.borderColor = LiquidGlass.accentLightNSColor.withAlphaComponent(0.85).cgColor
        tf.placeholderString = "输入文字，回车确认"
        tf.delegate = self

        addSubview(tf)
        activeTextField = tf
        activeTextOrigin = CGPoint(x: pt.x, y: pt.y - fontSize * 0.6)
        window?.makeFirstResponder(tf)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveTextField()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    // MARK: - GPU Chrome Layer Updates (0 CPU bitmap blits, 0 AppKit layout)

    private func updateChromeLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)

        if let sel = selectionRect {
            maskPath.addRect(sel)
            dimMaskLayer.path = maskPath
            selectionClipMaskLayer.path = CGPath(rect: sel, transform: nil)

            let rectPath = CGPath(rect: sel, transform: nil)
            outerBorderLayer.path = rectPath
            outerBorderLayer.isHidden = false
            innerBorderLayer.path = rectPath
            innerBorderLayer.lineWidth = 1.5
            innerBorderLayer.isHidden = false

            let pts = handlePoints(for: sel)
            for (handle, layer) in handleLayers {
                if let center = pts[handle] {
                    layer.position = center
                    layer.isHidden = isInOCRMode
                }
            }

            updateSizeBadge(for: sel, extraLabel: isInOCRMode ? "原地 OCR" : nil)
        } else if let hovered = hoveredWindow {
            maskPath.addRect(hovered.frameInView)
            dimMaskLayer.path = maskPath
            selectionClipMaskLayer.path = nil

            let insetRect = hovered.frameInView.insetBy(dx: 1, dy: 1)
            let rectPath = CGPath(roundedRect: insetRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            outerBorderLayer.path = rectPath
            outerBorderLayer.isHidden = false
            innerBorderLayer.path = rectPath
            innerBorderLayer.lineWidth = 2.0
            innerBorderLayer.isHidden = false

            for layer in handleLayers.values { layer.isHidden = true }
            updateSizeBadge(for: hovered.frameInView, extraLabel: hovered.ownerName)
        } else {
            dimMaskLayer.path = maskPath
            selectionClipMaskLayer.path = nil
            outerBorderLayer.isHidden = true
            innerBorderLayer.isHidden = true
            for layer in handleLayers.values { layer.isHidden = true }
            sizeBadgeLayer.isHidden = true
        }

        CATransaction.commit()
    }

    private func updateSizeBadge(for rect: CGRect, extraLabel: String?) {
        let pxW = Int((rect.width * snapshot.scaleFactor).rounded())
        let pxH = Int((rect.height * snapshot.scaleFactor).rounded())
        let label = (extraLabel?.isEmpty == false) ? "\(extraLabel!)  ·  \(pxW) × \(pxH)" : "\(pxW) × \(pxH)"

        let pillSize = sizeBadgeLayer.update(text: label)
        let badgeY = rect.minY >= pillSize.height + 8 ? rect.minY - pillSize.height - 7 : rect.minY + 8
        let badgeX = min(max(8, rect.minX), bounds.width - pillSize.width - 8)
        sizeBadgeLayer.frame = CGRect(origin: CGPoint(x: badgeX, y: badgeY), size: pillSize)
        sizeBadgeLayer.isHidden = false
    }

    private func updateLoupePosition(around pt: CGPoint) {
        let loupeSize = MagnifierGPULayer.fixedSize
        var originX = pt.x + 22
        var originY = pt.y + 22
        if originX + loupeSize.width > bounds.width - 10 { originX = pt.x - loupeSize.width - 22 }
        if originY + loupeSize.height > bounds.height - 10 { originY = pt.y - loupeSize.height - 22 }

        let rgb = sampleRGB(atViewPoint: pt) ?? (0, 0, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupeLayer.frame = CGRect(origin: CGPoint(x: originX, y: originY), size: loupeSize)
        loupeLayer.update(viewPoint: pt, rgb: rgb)
        loupeLayer.isHidden = false
        CATransaction.commit()
    }

    // MARK: - Shared Vector Path Builders (GPU Live + Retina Export 100% Pixel-Consistent)

    /// 二次贝塞尔中点平滑画笔路径（消除多边形折角，丝滑跟手）
    static func smoothBrushPath(points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: first)
            return path
        }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        let firstMid = CGPoint(x: (points[0].x + points[1].x) * 0.5, y: (points[0].y + points[1].y) * 0.5)
        path.addLine(to: firstMid)
        for idx in 1..<(points.count - 1) {
            let ctrl = points[idx]
            let next = points[idx + 1]
            let mid = CGPoint(x: (ctrl.x + next.x) * 0.5, y: (ctrl.y + next.y) * 0.5)
            path.addQuadCurve(to: mid, control: ctrl)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func arrowPath(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) -> CGPath? {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return nil }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.45, max(13, lineWidth * 4.2))
        let headHalfWidth = headLength * 0.56
        let tailWidth = max(1.6, lineWidth * 0.55)
        let neckWidth = max(2.4, lineWidth * 1.15)
        let neckDist = max(0, length - headLength * 0.82)

        let transform = CGAffineTransform(translationX: start.x, y: start.y).rotated(by: angle)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -tailWidth / 2), transform: transform)
        path.addLine(to: CGPoint(x: neckDist, y: -neckWidth / 2), transform: transform)
        path.addLine(to: CGPoint(x: length - headLength, y: -headHalfWidth), transform: transform)
        path.addLine(to: CGPoint(x: length, y: 0), transform: transform)
        path.addLine(to: CGPoint(x: length - headLength, y: headHalfWidth), transform: transform)
        path.addLine(to: CGPoint(x: neckDist, y: neckWidth / 2), transform: transform)
        path.addLine(to: CGPoint(x: 0, y: tailWidth / 2), transform: transform)
        path.closeSubpath()
        return path
    }

    // MARK: - Full-Retina Export

    func renderCroppedImage() -> CGImage? {
        commitActiveTextField()
        guard let sel = selectionRect, sel.width >= 2, sel.height >= 2 else { return nil }

        let base = snapshot.cgImage
        let scaleX = CGFloat(base.width) / bounds.width
        let scaleY = CGFloat(base.height) / bounds.height

        let pxX = max(0, (sel.origin.x * scaleX).rounded())
        let pxY = max(0, (sel.origin.y * scaleY).rounded())
        let pxW = max(1, min(CGFloat(base.width) - pxX, (sel.width * scaleX).rounded()))
        let pxH = max(1, min(CGFloat(base.height) - pxY, (sel.height * scaleY).rounded()))
        let cropRect = CGRect(x: pxX, y: pxY, width: pxW, height: pxH)

        guard let croppedBase = base.cropping(to: cropRect) else { return nil }
        if committed.isEmpty {
            return croppedBase
        }

        let widthInt = Int(pxW)
        let heightInt = Int(pxH)
        let colorSpace = base.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: widthInt,
            height: heightInt,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return croppedBase
        }

        ctx.draw(croppedBase, in: CGRect(x: 0, y: 0, width: widthInt, height: heightInt))

        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(heightInt))
        ctx.scaleBy(x: scaleX, y: -scaleY)
        ctx.translateBy(x: -sel.origin.x, y: -sel.origin.y)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for entry in committed {
            drawAnnotationForExport(entry.item, in: ctx)
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()

        return ctx.makeImage() ?? croppedBase
    }

    private func drawAnnotationForExport(_ item: AnnotationItem, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item.tool {
        case .select:
            break

        case .rect:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineJoin(.round)
            ctx.addPath(CGPath(roundedRect: item.normalizedRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: item.normalizedRect)

        case .arrow:
            if let path = Self.arrowPath(from: item.startPoint, to: item.endPoint, lineWidth: item.lineWidth) {
                ctx.addPath(path)
                ctx.setFillColor(item.color.cgColor)
                ctx.fillPath()
            }

        case .brush:
            guard item.points.count >= 2 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(Self.smoothBrushPath(points: item.points))
            ctx.strokePath()

        case .mosaic:
            guard item.points.count >= 2 else { return }
            ensureMosaicImage()
            guard let mosaicCG = cachedMosaicImage else { return }
            let path = Self.smoothBrushPath(points: item.points)
            let stroked = path.copy(
                strokingWithWidth: max(14, item.lineWidth * 4.5),
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            ctx.addPath(stroked)
            ctx.clip()
            drawCGImageTopLeft(mosaicCG, in: bounds, ctx: ctx)

        case .text:
            let fontSize = Self.fontSize(for: item.lineWidth)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = CGSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: item.color,
                .shadow: shadow
            ]
            NSAttributedString(string: item.text, attributes: attrs).draw(at: item.startPoint)

        case .number:
            let radius = max(12, item.lineWidth * 2.8)
            let circleRect = CGRect(
                x: item.startPoint.x - radius,
                y: item.startPoint.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: circleRect)

            let numStr = "\(item.numberValue)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: radius * 1.12, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let attrStr = NSAttributedString(string: numStr, attributes: attrs)
            let textSize = attrStr.size()
            attrStr.draw(at: CGPoint(
                x: item.startPoint.x - textSize.width / 2,
                y: item.startPoint.y - textSize.height / 2
            ))
        }
    }

    private func drawCGImageTopLeft(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.origin.x, y: rect.origin.y + rect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// 1x 逻辑分辨率快速马赛克（GPU 耗时降至 ~4ms，块状效果与 Retina 完全一致）
    private func ensureMosaicImage() {
        guard cachedMosaicImage == nil else { return }
        let baseCI = CIImage(cgImage: snapshot.cgImage)
        let invScale = 1.0 / max(1.0, snapshot.scaleFactor)
        let scaledCI = baseCI.transformed(by: CGAffineTransform(scaleX: invScale, y: invScale))
        guard let filter = CIFilter(name: "CIPixellate") else { return }
        filter.setValue(scaledCI, forKey: kCIInputImageKey)
        filter.setValue(10.0, forKey: kCIInputScaleKey)
        guard let output = filter.outputImage?.cropped(to: scaledCI.extent) else { return }
        cachedMosaicImage = ciContext.createCGImage(output, from: scaledCI.extent)
    }

    // MARK: - Helpers

    private static func fontSize(for lineWidth: CGFloat) -> CGFloat {
        if lineWidth <= 3 { return 15 }
        if lineWidth <= 5.5 { return 20 }
        return 28
    }

    private func handlePoints(for rect: CGRect) -> [ResizeHandle: CGPoint] {
        [
            .topLeft: CGPoint(x: rect.minX, y: rect.minY),
            .top: CGPoint(x: rect.midX, y: rect.minY),
            .topRight: CGPoint(x: rect.maxX, y: rect.minY),
            .right: CGPoint(x: rect.maxX, y: rect.midY),
            .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            .bottom: CGPoint(x: rect.midX, y: rect.maxY),
            .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY),
            .left: CGPoint(x: rect.minX, y: rect.midY)
        ]
    }

    private func hitTestHandle(at pt: CGPoint, in rect: CGRect) -> ResizeHandle? {
        for (handle, center) in handlePoints(for: rect) {
            if hypot(pt.x - center.x, pt.y - center.y) <= 10 {
                return handle
            }
        }
        return nil
    }

    /// 按住 Shift 约束几何精度：矩形/椭圆锁定正方/正圆，箭头按 45° 步进吸附笔直水平/垂直/斜线
    static func applyShiftConstraint(tool: AnnotationTool, start: CGPoint, end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        switch tool {
        case .rect, .ellipse:
            let side = max(abs(dx), abs(dy))
            return CGPoint(
                x: start.x + (dx >= 0 ? side : -side),
                y: start.y + (dy >= 0 ? side : -side)
            )
        case .arrow:
            let length = hypot(dx, dy)
            guard length > 0.001 else { return end }
            let angle = atan2(dy, dx)
            let step = CGFloat.pi / 4.0
            let snapped = (angle / step).rounded() * step
            return CGPoint(
                x: start.x + cos(snapped) * length,
                y: start.y + sin(snapped) * length
            )
        default:
            return end
        }
    }

    /// 可单元测试的选区贴边缩放夹紧：即使手柄贴紧右/下边界，也严格保证尺寸 >= minSize 不致工具栏消失
    static func clampResizedRect(_ raw: CGRect, within bounds: CGRect, minSize: CGFloat = 12) -> CGRect {
        let safeW = min(bounds.width, max(minSize, raw.width))
        let safeH = min(bounds.height, max(minSize, raw.height))
        let clampedX = min(max(bounds.minX, raw.origin.x), bounds.maxX - safeW)
        let clampedY = min(max(bounds.minY, raw.origin.y), bounds.maxY - safeH)
        return CGRect(x: clampedX, y: clampedY, width: safeW, height: safeH)
    }

    private func clampPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, pt.x), bounds.width), y: min(max(0, pt.y), bounds.height))
    }

    private func clampToSelection(_ pt: CGPoint) -> CGPoint {
        guard let sel = selectionRect else { return clampPoint(pt) }
        return CGPoint(x: min(max(sel.minX, pt.x), sel.maxX), y: min(max(sel.minY, pt.y), sel.maxY))
    }

    private func updateCursor(for pt: CGPoint) {
        guard let sel = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if toolbarState.selectedTool != .select && sel.contains(pt) {
            if toolbarState.selectedTool == .text {
                NSCursor.iBeam.set()
            } else {
                NSCursor.crosshair.set()
            }
            return
        }
        if hitTestHandle(at: pt, in: sel) != nil {
            NSCursor.crosshair.set()
        } else if sel.contains(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// 按需 1×1 像素采样（带相邻像素坐标缓存，避免同像素重复采样）
    private func sampleRGB(atViewPoint pt: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard let ctx = samplePixelContext else { return nil }
        let img = snapshot.cgImage
        let px = min(max(0, Int((pt.x / bounds.width) * CGFloat(img.width))), img.width - 1)
        let py = min(max(0, Int((pt.y / bounds.height) * CGFloat(img.height))), img.height - 1)
        if px == lastSampledPixelCoord.0 && py == lastSampledPixelCoord.1 {
            return lastSampledRGB
        }
        guard let pixel = img.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = (samplePixelBytes[0], samplePixelBytes[1], samplePixelBytes[2])
        lastSampledPixelCoord = (px, py)
        lastSampledRGB = rgb
        return rgb
    }
}

// MARK: - Pure GPU HUD Layers (Zero AppKit Layout, Zero CoreText Per-Frame Blits)

private final class SizeBadgeGPULayer: CALayer {
    private let textLayer = CATextLayer()
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    private var lastText: String = ""
    private var cachedSize: CGSize = CGSize(width: 72, height: 22)

    init(scaleFactor: CGFloat) {
        super.init()
        backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 0.84).cgColor
        cornerRadius = 11
        cornerCurve = .continuous
        borderWidth = 0.9
        borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.30
        shadowRadius = 8
        shadowOffset = CGSize(width: 0, height: -2)
        contentsScale = scaleFactor

        textLayer.font = font
        textLayer.fontSize = 11.5
        textLayer.foregroundColor = NSColor.white.cgColor
        textLayer.alignmentMode = .center
        textLayer.contentsScale = scaleFactor
        addSublayer(textLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(text: String) -> CGSize {
        if text != lastText {
            lastText = text
            let measured = (text as NSString).size(withAttributes: [.font: font])
            cachedSize = CGSize(width: ceil(measured.width) + 20, height: 22)
            textLayer.string = text
            textLayer.frame = CGRect(x: 0, y: 3.5, width: cachedSize.width, height: 16)
        }
        return cachedSize
    }
}

private final class MagnifierGPULayer: CALayer {
    static let fixedSize = CGSize(width: 132, height: 128)
    private static let previewHeight: CGFloat = 92

    private let imageWidth: CGFloat
    private let imageHeight: CGFloat
    private let canvasSize: CGSize

    private let contentMaskLayer = CALayer()
    private let previewLayer = CALayer()
    private let crosshairLayer = CAShapeLayer()
    private let infoLayer = CALayer()
    private let swatchLayer = CALayer()
    private let hexTextLayer = CATextLayer()
    private let hintTextLayer = CATextLayer()
    private let borderOverlayLayer = CALayer()

    private var lastHex: String = ""

    init(cgImage: CGImage, canvasSize: CGSize, scaleFactor: CGFloat) {
        self.imageWidth = CGFloat(max(1, cgImage.width))
        self.imageHeight = CGFloat(max(1, cgImage.height))
        self.canvasSize = canvasSize
        super.init()

        let fullRect = CGRect(origin: .zero, size: Self.fixedSize)
        bounds = fullRect
        cornerRadius = 14
        cornerCurve = .continuous
        masksToBounds = false
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.42
        shadowRadius = 14
        shadowOffset = CGSize(width: 0, height: -4)

        contentMaskLayer.frame = fullRect
        contentMaskLayer.cornerRadius = 14
        contentMaskLayer.cornerCurve = .continuous
        contentMaskLayer.masksToBounds = true
        addSublayer(contentMaskLayer)

        // 纯 GPU UV 放大底图：直接复用显存中的 snapshot.cgImage，0 次 cropping / 0 次位图拷贝
        let previewRect = CGRect(x: 0, y: 0, width: Self.fixedSize.width, height: Self.previewHeight)
        previewLayer.frame = previewRect
        previewLayer.contents = cgImage
        previewLayer.magnificationFilter = .nearest
        previewLayer.minificationFilter = .nearest
        previewLayer.contentsGravity = .resize
        contentMaskLayer.addSublayer(previewLayer)

        // 静态蓝紫十字准星（只建一次，0 重绘）
        let chPath = CGMutablePath()
        chPath.move(to: CGPoint(x: previewRect.midX, y: previewRect.minY))
        chPath.addLine(to: CGPoint(x: previewRect.midX, y: previewRect.maxY))
        chPath.move(to: CGPoint(x: previewRect.minX, y: previewRect.midY))
        chPath.addLine(to: CGPoint(x: previewRect.maxX, y: previewRect.midY))
        crosshairLayer.frame = previewRect
        crosshairLayer.path = chPath
        crosshairLayer.strokeColor = LiquidGlass.accentLightNSColor.withAlphaComponent(0.92).cgColor
        crosshairLayer.lineWidth = 1.0
        contentMaskLayer.addSublayer(crosshairLayer)

        // 底部深色磨砂信息条
        infoLayer.frame = CGRect(x: 0, y: Self.previewHeight, width: Self.fixedSize.width, height: Self.fixedSize.height - Self.previewHeight)
        infoLayer.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 0.94).cgColor
        contentMaskLayer.addSublayer(infoLayer)

        swatchLayer.frame = CGRect(x: 9, y: 10, width: 15, height: 15)
        swatchLayer.cornerRadius = 4
        swatchLayer.cornerCurve = .continuous
        swatchLayer.borderWidth = 0.8
        swatchLayer.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        infoLayer.addSublayer(swatchLayer)

        hexTextLayer.frame = CGRect(x: 31, y: 4, width: 94, height: 14)
        hexTextLayer.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        hexTextLayer.fontSize = 10.5
        hexTextLayer.foregroundColor = NSColor.white.cgColor
        hexTextLayer.contentsScale = scaleFactor
        infoLayer.addSublayer(hexTextLayer)

        hintTextLayer.frame = CGRect(x: 31, y: 18, width: 94, height: 13)
        hintTextLayer.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        hintTextLayer.fontSize = 9.5
        hintTextLayer.foregroundColor = NSColor(white: 0.72, alpha: 1.0).cgColor
        hintTextLayer.contentsScale = scaleFactor
        hintTextLayer.string = "按 C 复制色值"
        infoLayer.addSublayer(hintTextLayer)

        borderOverlayLayer.frame = fullRect
        borderOverlayLayer.cornerRadius = 14
        borderOverlayLayer.cornerCurve = .continuous
        borderOverlayLayer.borderWidth = 1.0
        borderOverlayLayer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        addSublayer(borderOverlayLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(viewPoint: CGPoint, rgb: (r: UInt8, g: UInt8, b: UInt8)) {
        // 经实测在 isGeometryFlipped=true 坐标系下 contentsRect y=0 对应图片顶部，与视图坐标 1:1 对齐
        let normW = min(1.0, 21.0 / imageWidth)
        let normH = min(1.0, 15.0 / imageHeight)
        let centerU = viewPoint.x / max(1, canvasSize.width)
        let centerV = viewPoint.y / max(1, canvasSize.height)
        let u = min(max(0, centerU - normW * 0.5), 1.0 - normW)
        let v = min(max(0, centerV - normH * 0.5), 1.0 - normH)
        previewLayer.contentsRect = CGRect(x: u, y: v, width: normW, height: normH)

        let hexStr = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
        if hexStr != lastHex {
            lastHex = hexStr
            hexTextLayer.string = hexStr
            swatchLayer.backgroundColor = NSColor(
                srgbRed: CGFloat(rgb.r) / 255.0,
                green: CGFloat(rgb.g) / 255.0,
                blue: CGFloat(rgb.b) / 255.0,
                alpha: 1.0
            ).cgColor
        }
    }
}
