import AppKit
import ImageIO
import QuartzCore
import SwiftUI

private final class HoverPreviewRenderState: ObservableObject {
    @Published var item: ClipboardItem? = nil
    @Published var image: NSImage? = nil
    @Published var cardSize: NSSize = NSSize(width: 280, height: 220)
}

/// 剪贴板图片悬浮放大预览窗控制器：
/// 鼠标悬停在剪贴板图片条目上时，自动在主浮窗左侧平滑弹出高清大图卡片（左侧空间不足时自动翻至右侧），
/// 单实例复用 NSHostingView（列表间滑过 0 视图树重建开销），ignoresMouseEvents = true 绝不抢焦点或闪烁。
final class ClipboardHoverPreviewController {
    static let shared = ClipboardHoverPreviewController()

    private let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 18
        cache.totalCostLimit = 36 * 1024 * 1024
        return cache
    }()

    private let decodeQueue = DispatchQueue(label: "local.adime.SnapClip.hoverPreviewDecode", qos: .userInitiated)
    private var panel: NSPanel?
    private var hostingView: NSHostingView<ClipboardHoverPreviewCard>?
    private let renderState = HoverPreviewRenderState()
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var activeItemId: String?
    private var pendingItemId: String?
    private var isVisible = false

    private static let shadowPad: CGFloat = 16

    private init() {}

    /// 可单元测试的纯悬浮预览定位不变量：
    /// 1) 优先贴主浮窗左侧弹出（card.maxX <= panelFrame.minX）；
    /// 2) 左侧屏幕净空不足时自动翻转至主浮窗右侧（card.minX >= panelFrame.maxX）；
    /// 3) 永远严格落在 visibleFrame 屏幕安全区内且保持图片原始宽高比。
    static func computeHoverPreviewFrame(
        panelFrame: NSRect,
        mouseY: CGFloat,
        imagePixelSize: NSSize,
        visibleFrame: NSRect
    ) -> NSRect {
        let maxImgW: CGFloat = 360
        let maxImgH: CGFloat = 320
        let minCardW: CGFloat = 200
        let cardPad: CGFloat = 10
        let footerH: CGFloat = 30
        let gap: CGFloat = 12
        let screenMargin: CGFloat = 10

        let rawW = imagePixelSize.width > 1 ? imagePixelSize.width : 280
        let rawH = imagePixelSize.height > 1 ? imagePixelSize.height : 200
        let scale = min(maxImgW / rawW, maxImgH / rawH, 1.0)
        // 小图适度放大到清晰可见尺寸（不超过 2x 防止过度糊化）
        let boost = (rawW < 180 && rawH < 140) ? min(2.0, min(maxImgW / rawW, maxImgH / rawH)) : scale
        let effectiveScale = rawW < 180 && rawH < 140 ? boost : scale

        let imgW = max(120, min(maxImgW, (rawW * effectiveScale).rounded()))
        let imgH = max(84, min(maxImgH, (rawH * effectiveScale).rounded()))

        let availW = max(160, visibleFrame.width - screenMargin * 2)
        let availH = max(140, visibleFrame.height - screenMargin * 2)
        let cardW = min(availW, max(minCardW, imgW + cardPad * 2))
        let cardH = min(availH, imgH + cardPad * 2 + footerH)

        let leftX = panelFrame.minX - gap - cardW
        let rightX = panelFrame.maxX + gap
        let minSafeX = visibleFrame.minX + screenMargin
        let maxSafeX = max(minSafeX, visibleFrame.maxX - screenMargin - cardW)

        let chosenX: CGFloat
        if leftX >= minSafeX {
            chosenX = leftX
        } else if rightX + cardW <= visibleFrame.maxX - screenMargin {
            chosenX = rightX
        } else {
            let leftSpace = panelFrame.minX - visibleFrame.minX
            let rightSpace = visibleFrame.maxX - panelFrame.maxX
            let fallbackX = leftSpace >= rightSpace ? leftX : rightX
            chosenX = min(max(minSafeX, fallbackX), maxSafeX)
        }

        let desiredY = mouseY - cardH * 0.5
        let minSafeY = visibleFrame.minY + screenMargin
        let maxSafeY = max(minSafeY, visibleFrame.maxY - screenMargin - cardH)
        let chosenY = min(max(minSafeY, desiredY), maxSafeY)

        return NSRect(
            x: chosenX.rounded(),
            y: chosenY.rounded(),
            width: cardW.rounded(),
            height: cardH.rounded()
        )
    }

    func scheduleShow(item: ClipboardItem) {
        guard item.kind == .image else {
            hideImmediately()
            return
        }
        hideWork?.cancel()
        hideWork = nil

        if activeItemId == item.id && isVisible {
            return
        }

        showWork?.cancel()
        pendingItemId = item.id
        let delay: TimeInterval = isVisible ? 0.02 : 0.11

        let work = DispatchWorkItem { [weak self] in
            self?.prepareAndPresent(item: item)
        }
        showWork = work
        if delay <= 0.02 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func scheduleHide(forItemId itemId: String) {
        if pendingItemId == itemId {
            showWork?.cancel()
            showWork = nil
            pendingItemId = nil
        }
        guard activeItemId == itemId || isVisible else { return }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.pendingItemId == nil || self.pendingItemId == itemId {
                self.hideImmediately()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: work)
    }

    func hideImmediately() {
        showWork?.cancel()
        showWork = nil
        hideWork?.cancel()
        hideWork = nil
        pendingItemId = nil
        activeItemId = nil
        isVisible = false
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func canPresentNow() -> Bool {
        let controller = FloatingPanelController.shared
        guard controller.isVisible, controller.panelFrame != nil else { return false }
        let vm = controller.viewModel
        guard vm.activeTab == .clipboard,
              !vm.hasEditorModal,
              vm.previewItem == nil,
              vm.previewPhrase == nil,
              !LiquidGlassContextMenuController.shared.isVisible else {
            return false
        }
        return true
    }

    private func prepareAndPresent(item: ClipboardItem) {
        guard pendingItemId == item.id, canPresentNow() else { return }

        let cacheKey = "\(item.id):\(item.imageFilename ?? "")" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            present(item: item, image: cached)
            return
        }

        guard let url = item.imageURL else { return }
        decodeQueue.async { [weak self] in
            guard let self else { return }
            guard let decoded = Self.loadDownsampledImage(at: url, maxPixelSize: 780) else { return }
            let approxCost = Int(decoded.size.width * decoded.size.height * 4)
            self.imageCache.setObject(decoded, forKey: cacheKey, cost: approxCost)
            DispatchQueue.main.async {
                guard self.pendingItemId == item.id, self.canPresentNow() else { return }
                self.present(item: item, image: decoded)
            }
        }
    }

    private static func loadDownsampledImage(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(contentsOf: url)
    }

    private func present(item: ClipboardItem, image: NSImage) {
        guard let panelFrame = FloatingPanelController.shared.panelFrame else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(panelFrame) })
            ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let pixelSize: NSSize
        if item.imageWidth > 1 && item.imageHeight > 1 {
            pixelSize = NSSize(width: CGFloat(item.imageWidth), height: CGFloat(item.imageHeight))
        } else {
            pixelSize = image.size
        }

        let cardRect = Self.computeHoverPreviewFrame(
            panelFrame: panelFrame,
            mouseY: mouse.y,
            imagePixelSize: pixelSize,
            visibleFrame: visible
        )
        let pad = Self.shadowPad
        let windowRect = cardRect.insetBy(dx: -pad, dy: -pad)

        renderState.item = item
        renderState.image = image
        renderState.cardSize = cardRect.size

        let hosting: NSHostingView<ClipboardHoverPreviewCard>
        if let existingHost = hostingView {
            hosting = existingHost
        } else {
            hosting = NSHostingView(rootView: ClipboardHoverPreviewCard(state: renderState, shadowPad: pad))
            hostingView = hosting
        }

        let wasVisible = isVisible
        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            p = NSPanel(
                contentRect: windowRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.sharingType = .readOnly
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            p.contentView = hosting
            self.panel = p
        }

        activeItemId = item.id
        isVisible = true

        if wasVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                p.animator().setFrame(windowRect, display: true)
                p.animator().alphaValue = 1.0
            }
            p.orderFrontRegardless()
        } else {
            let slideOffset: CGFloat = cardRect.maxX <= panelFrame.minX ? 10 : -10
            var startRect = windowRect
            startRect.origin.x += slideOffset
            p.setFrame(startRect, display: true)
            p.alphaValue = 0.0
            p.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                p.animator().alphaValue = 1.0
                p.animator().setFrame(windowRect, display: true)
            }
        }
    }
}

private struct ClipboardHoverPreviewCard: View {
    @ObservedObject var state: HoverPreviewRenderState
    let shadowPad: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.035))

                if let image = state.image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                if let item = state.item {
                    if item.imageWidth > 0 && item.imageHeight > 0 {
                        Text("\(item.imageWidth)×\(item.imageHeight)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                            .fixedSize()
                    }
                    if !item.sourceAppName.isEmpty {
                        Text("·")
                            .foregroundStyle(LiquidGlass.inkTertiary(colorScheme))
                        Text(item.sourceAppName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    Image(systemName: "hand.draw")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("拖拽直发")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(LiquidGlass.accentBottom)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.11),
                    in: Capsule()
                )
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)
            }
        }
        .frame(width: state.cardSize.width, height: state.cardSize.height)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.modalSurface(colorScheme)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.44 : 0.18),
            radius: 16,
            y: 7
        )
        .padding(shadowPad)
    }
}
