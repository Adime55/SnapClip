import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// 快速无损/高质量视频首尾时间轴裁切导出器
enum VideoTrimExporter {
    static func exportTrimmedIfNeeded(
        sourceURL: URL,
        trimRange: VideoTrimRange,
        totalDuration: Double,
        destinationURL: URL
    ) async throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: destinationURL)

        // 未裁切首尾时直接极速零损耗拷贝，0ms 等待
        if !trimRange.isTrimmed(totalDuration: totalDuration) {
            try fm.copyItem(at: sourceURL, to: destinationURL)
            return destinationURL
        }

        let asset = AVURLAsset(url: sourceURL)
        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        var lastError: Error?

        for preset in presets {
            try? fm.removeItem(at: destinationURL)
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                continue
            }
            let supported = session.supportedFileTypes
            guard supported.contains(.mp4) else { continue }
            session.outputURL = destinationURL
            session.outputFileType = .mp4
            session.timeRange = trimRange.cmTimeRange()
            session.shouldOptimizeForNetworkUse = true

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }

            if session.status == .completed, fm.fileExists(atPath: destinationURL.path) {
                return destinationURL
            }
            lastError = session.error
        }

        throw lastError ?? NSError(
            domain: "SnapClip.VideoTrimExporter",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "视频裁切导出失败，请重试"]
        )
    }
}

/// 预览工作台视图模型（管理 AVPlayer、缩略图胶片条、首尾裁切区间与导出状态）
@MainActor
final class RecordingPreviewViewModel: ObservableObject {
    let result: RecordingResult
    let player: AVPlayer

    @Published var totalDuration: Double = 0
    @Published var currentTime: Double = 0
    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 0
    @Published var isPlaying: Bool = true
    @Published var isMuted: Bool = false
    @Published var isExporting: Bool = false
    @Published var exportingMessage: String = ""
    @Published var filmstripImages: [NSImage] = []
    @Published var fileSizeBytes: Int64 = 0
    @Published var statusNotice: String? = nil

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var noticeHideWork: DispatchWorkItem?
    private var hasAudioTrack: Bool = false
    private var isSeekInProgress: Bool = false
    private var pendingSeekRequest: (time: Double, precise: Bool)?

    var trimRange: VideoTrimRange {
        VideoTrimRange.clamped(start: trimStart, end: trimEnd, totalDuration: totalDuration)
    }

    var isTrimmed: Bool {
        trimRange.isTrimmed(totalDuration: totalDuration)
    }

    var showMuteToggle: Bool {
        hasAudioTrack
    }

    init(result: RecordingResult) {
        self.result = result
        let item = AVPlayerItem(url: result.fileURL)
        self.player = AVPlayer(playerItem: item)
        self.player.actionAtItemEnd = .none

        let attrs = try? FileManager.default.attributesOfItem(atPath: result.fileURL.path)
        self.fileSizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        let initialDur = max(0.1, result.durationSeconds)
        self.totalDuration = initialDur
        self.trimStart = 0
        self.trimEnd = initialDur

        setupObservers()
        loadAssetMetadataAndFilmstrip()
        player.play()
    }

    func tearDown() {
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        noticeHideWork?.cancel()
    }

    private func setupObservers() {
        // 15Hz 播放头刷新（匹配 0.1s 时间显示精度，把回放期间 SwiftUI 视图树重算砍半）
        let interval = CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isSeekInProgress else { return }
                let sec = CMTimeGetSeconds(time)
                guard sec.isFinite else { return }
                if self.isPlaying || abs(sec - self.currentTime) >= 0.015 {
                    self.currentTime = sec
                }
                let range = self.trimRange
                if self.isPlaying && range.end > range.start && sec >= range.end - 0.03 {
                    self.seek(to: range.start, resumePlaying: true, precise: true)
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.seek(to: self.trimRange.start, resumePlaying: self.isPlaying, precise: true)
            }
        }
    }

    private func loadAssetMetadataAndFilmstrip() {
        let url = result.fileURL
        Task {
            let asset = AVURLAsset(url: url)
            let loadedDuration: Double
            if let cmDur = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(cmDur)
                loadedDuration = (sec.isFinite && sec > 0.05) ? sec : max(0.1, self.result.durationSeconds)
            } else {
                loadedDuration = max(0.1, self.result.durationSeconds)
            }

            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            self.hasAudioTrack = !audioTracks.isEmpty
            self.totalDuration = loadedDuration
            self.trimStart = 0
            self.trimEnd = loadedDuration

            let thumbs = await Self.generateFilmstrip(url: url, duration: loadedDuration, count: 14)
            self.filmstripImages = thumbs
        }
    }

    private static func generateFilmstrip(url: URL, duration: Double, count: Int) async -> [NSImage] {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 180, height: 110)
        // 放宽关键帧容差至 0.5s，走单趟异步流水线解码（60/30fps 长视频出缩略图快 3–5 倍）
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let safeCount = max(1, count)
        let times: [CMTime] = (0..<safeCount).map { i in
            let fraction = safeCount == 1 ? 0.0 : Double(i) / Double(safeCount - 1)
            let sec = min(max(0, duration * fraction), max(0, duration - 0.02))
            return CMTime(seconds: sec, preferredTimescale: 600)
        }

        var images: [NSImage] = []
        images.reserveCapacity(safeCount)
        for await result in gen.images(for: times) {
            if case .success(_, let cg, _) = result {
                images.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        return images
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            let range = trimRange
            if currentTime < range.start || currentTime >= range.end - 0.05 {
                seek(to: range.start, resumePlaying: true)
            } else {
                player.play()
                isPlaying = true
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    func seek(to seconds: Double, resumePlaying: Bool? = nil, precise: Bool = true) {
        let clamped = min(max(0, seconds), totalDuration)
        currentTime = clamped
        if let resumePlaying {
            isPlaying = resumePlaying
            if resumePlaying {
                player.play()
            } else {
                player.pause()
            }
        }

        // WWDC AVPlayer 合流定位：高频拖动裁切手柄时不堆叠解码队列，上一帧解码完立即追最新目标帧
        if isSeekInProgress {
            pendingSeekRequest = (clamped, precise)
            return
        }
        dispatchSeek(to: clamped, precise: precise)
    }

    private func dispatchSeek(to clamped: Double, precise: Bool) {
        isSeekInProgress = true
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 0.035, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let next = self.pendingSeekRequest {
                    self.pendingSeekRequest = nil
                    self.dispatchSeek(to: next.time, precise: next.precise)
                } else {
                    self.isSeekInProgress = false
                }
            }
        }
    }

    func updateTrimStart(_ newStart: Double) {
        let next = VideoTrimRange.clamped(start: newStart, end: trimEnd, totalDuration: totalDuration)
        trimStart = next.start
        trimEnd = next.end
        seek(to: trimStart, resumePlaying: false, precise: false)
    }

    func updateTrimEnd(_ newEnd: Double) {
        let next = VideoTrimRange.clamped(start: trimStart, end: newEnd, totalDuration: totalDuration)
        trimStart = next.start
        trimEnd = next.end
        seek(to: trimEnd, resumePlaying: false, precise: false)
    }

    func commitPreciseCurrentSeek() {
        seek(to: currentTime, resumePlaying: false, precise: true)
    }

    func resetTrim() {
        trimStart = 0
        trimEnd = totalDuration
        seek(to: 0, resumePlaying: true)
    }

    func showNotice(_ text: String) {
        noticeHideWork?.cancel()
        statusNotice = text
        let work = DispatchWorkItem { [weak self] in
            self?.statusNotice = nil
        }
        noticeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }
}

/// 纯净无铬 AVPlayerLayer 播放容器（点击画面即可播放/暂停）
private struct RecordingPlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    let onTapTogglePlay: () -> Void

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.onTap = onTapTogglePlay
        return view
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {
        nsView.playerLayer.player = player
        nsView.onTap = onTapTogglePlay
    }

    final class PlayerLayerNSView: NSView {
        let playerLayer = AVPlayerLayer()
        var onTap: (() -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.92).cgColor
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 1 {
                onTap?()
            }
        }
    }
}

/// 原生 AppKit 时间轴裁切手势层：mouseDownCanMoveWindow = false，彻底杜绝拖动紫色手柄时误拖整个窗口，
/// 同时提供 26pt 宽大抓手热区与原生左右调节光标（NSCursor.resizeLeftRight），拖拽跟手零迟滞
private struct VideoTrimGestureOverlay: NSViewRepresentable {
    let handleWidth: CGFloat
    let totalDuration: Double
    let trimStart: Double
    let trimEnd: Double
    let onUpdateStart: (Double) -> Void
    let onUpdateEnd: (Double) -> Void
    let onScrub: (Double) -> Void
    let onEndDrag: () -> Void

    func makeNSView(context: Context) -> TrimTrackGestureNSView {
        let view = TrimTrackGestureNSView()
        sync(view)
        return view
    }

    func updateNSView(_ nsView: TrimTrackGestureNSView, context: Context) {
        sync(nsView)
    }

    private func sync(_ view: TrimTrackGestureNSView) {
        view.handleWidth = handleWidth
        view.totalDuration = max(0.05, totalDuration)
        view.trimStart = trimStart
        view.trimEnd = trimEnd
        view.onUpdateStart = onUpdateStart
        view.onUpdateEnd = onUpdateEnd
        view.onScrub = onScrub
        view.onEndDrag = onEndDrag
    }

    final class TrimTrackGestureNSView: NSView {
        private enum DragMode {
            case none
            case leftHandle
            case rightHandle
            case scrub
        }

        var handleWidth: CGFloat = 13
        var totalDuration: Double = 1
        var trimStart: Double = 0
        var trimEnd: Double = 1
        var onUpdateStart: ((Double) -> Void)?
        var onUpdateEnd: ((Double) -> Void)?
        var onScrub: ((Double) -> Void)?
        var onEndDrag: (() -> Void)?

        private var dragMode: DragMode = .none
        private var dragGrabOffsetX: CGFloat = 0
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        private func metrics() -> (trackW: CGFloat, leftX: CGFloat, rightX: CGFloat) {
            let totalW = max(1, bounds.width)
            let trackW = max(1, totalW - handleWidth * 2)
            let dur = max(0.05, totalDuration)
            let startRatio = min(max(0, trimStart / dur), 1)
            let endRatio = min(max(startRatio, trimEnd / dur), 1)
            let leftX = handleWidth + trackW * startRatio
            let rightX = handleWidth + trackW * endRatio
            return (trackW, leftX, rightX)
        }

        private func hitTestMode(atX x: CGFloat) -> DragMode {
            let (_, leftX, rightX) = metrics()
            let extraSlop: CGFloat = 10
            let leftCenter = leftX - handleWidth * 0.5
            let rightCenter = rightX + handleWidth * 0.5

            let inLeft = (x >= leftX - handleWidth - extraSlop) && (x <= leftX + extraSlop)
            let inRight = (x >= rightX - extraSlop) && (x <= rightX + handleWidth + extraSlop)

            if inLeft && inRight {
                return abs(x - leftCenter) <= abs(x - rightCenter) ? .leftHandle : .rightHandle
            }
            if inLeft { return .leftHandle }
            if inRight { return .rightHandle }
            return .scrub
        }

        private func apply(x: CGFloat, mode: DragMode) {
            let (trackW, leftX, rightX) = metrics()
            let dur = max(0.05, totalDuration)
            switch mode {
            case .leftHandle:
                let clampedX = min(max(handleWidth, x + dragGrabOffsetX), rightX)
                let sec = Double((clampedX - handleWidth) / trackW) * dur
                onUpdateStart?(sec)
            case .rightHandle:
                let clampedX = min(max(leftX, x + dragGrabOffsetX), handleWidth + trackW)
                let sec = Double((clampedX - handleWidth) / trackW) * dur
                onUpdateEnd?(sec)
            case .scrub:
                let rel = min(max(0, (x - handleWidth) / trackW), 1)
                onScrub?(Double(rel) * dur)
            case .none:
                break
            }
        }

        override func mouseDown(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            let (_, leftX, rightX) = metrics()
            dragMode = hitTestMode(atX: pt.x)
            switch dragMode {
            case .leftHandle:
                dragGrabOffsetX = leftX - pt.x
            case .rightHandle:
                dragGrabOffsetX = rightX - pt.x
            case .scrub, .none:
                dragGrabOffsetX = 0
            }
            updateCursor(forMode: dragMode)
            if dragMode == .scrub {
                apply(x: pt.x, mode: dragMode)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragMode != .none else { return }
            let pt = convert(event.locationInWindow, from: nil)
            apply(x: pt.x, mode: dragMode)
        }

        override func mouseUp(with event: NSEvent) {
            let wasDragging = dragMode != .none
            dragMode = .none
            if wasDragging {
                onEndDrag?()
            }
            let pt = convert(event.locationInWindow, from: nil)
            if bounds.contains(pt) {
                updateCursor(forMode: hitTestMode(atX: pt.x))
            } else {
                NSCursor.arrow.set()
            }
        }

        override func mouseMoved(with event: NSEvent) {
            guard dragMode == .none else { return }
            let pt = convert(event.locationInWindow, from: nil)
            updateCursor(forMode: hitTestMode(atX: pt.x))
        }

        override func mouseExited(with event: NSEvent) {
            if dragMode == .none {
                NSCursor.arrow.set()
            }
        }

        private func updateCursor(forMode mode: DragMode) {
            switch mode {
            case .leftHandle, .rightHandle:
                NSCursor.resizeLeftRight.set()
            case .scrub:
                NSCursor.pointingHand.set()
            case .none:
                NSCursor.arrow.set()
            }
        }
    }
}

/// 可拖拽首尾手柄的 Apple Liquid Glass 视频时间轴裁切条
private struct VideoTrimTimelineView: View {
    @ObservedObject var viewModel: RecordingPreviewViewModel
    @Environment(\.colorScheme) private var colorScheme

    private let handleWidth: CGFloat = 13

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                Button {
                    viewModel.togglePlayPause()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(LiquidGlassActiveCapsule(glowRadius: 6))
                }
                .buttonStyle(.plain)
                .glassTooltip("播放或暂停预览视频", shortcut: "Space")

                if viewModel.showMuteToggle {
                    AppleGlassIconButton(
                        systemImage: viewModel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        help: viewModel.isMuted ? "取消静音" : "静音试看",
                        size: 26,
                        action: { viewModel.toggleMute() }
                    )
                }

                Text("\(RecordingGeometry.formatPreciseTime(viewModel.currentTime)) / \(RecordingGeometry.formatPreciseTime(viewModel.totalDuration))")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))

                Spacer()

                if viewModel.isTrimmed {
                    HStack(spacing: 6) {
                        Text("已裁切 \(RecordingGeometry.formatPreciseTime(viewModel.trimStart)) → \(RecordingGeometry.formatPreciseTime(viewModel.trimEnd))（共 \(RecordingGeometry.formatPreciseTime(viewModel.trimRange.duration))）")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(LiquidGlass.accentBottom)
                            .fixedSize()

                        Button("重置") {
                            viewModel.resetTrim()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(LiquidGlass.codeChipFill(colorScheme), in: Capsule())
                    }
                } else {
                    Text("拖动左右紫色手柄可快速裁切首尾片段")
                        .font(.system(size: 11))
                        .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                }
            }

            GeometryReader { geo in
                let totalW = max(1, geo.size.width)
                let trackW = max(1, totalW - handleWidth * 2)
                let duration = max(0.05, viewModel.totalDuration)

                let startRatio = min(max(0, viewModel.trimStart / duration), 1)
                let endRatio = min(max(startRatio, viewModel.trimEnd / duration), 1)
                let playRatio = min(max(0, viewModel.currentTime / duration), 1)

                let leftX = handleWidth + trackW * startRatio
                let rightX = handleWidth + trackW * endRatio
                let playX = handleWidth + trackW * playRatio

                ZStack(alignment: .leading) {
                    // 1. 胶片缩略图底轨
                    HStack(spacing: 0) {
                        if viewModel.filmstripImages.isEmpty {
                            Rectangle()
                                .fill(LiquidGlass.inputFieldFill(colorScheme))
                        } else {
                            ForEach(Array(viewModel.filmstripImages.enumerated()), id: \.offset) { _, img in
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .clipped()
                            }
                        }
                    }
                    .frame(width: trackW, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .offset(x: handleWidth)

                    // 2. 两侧被裁掉区域的压暗遮罩
                    if leftX > handleWidth {
                        Rectangle()
                            .fill(Color.black.opacity(0.58))
                            .frame(width: max(0, leftX - handleWidth), height: 46)
                            .offset(x: handleWidth)
                            .allowsHitTesting(false)
                    }
                    if rightX < handleWidth + trackW {
                        Rectangle()
                            .fill(Color.black.opacity(0.58))
                            .frame(width: max(0, handleWidth + trackW - rightX), height: 46)
                            .offset(x: rightX)
                            .allowsHitTesting(false)
                    }

                    // 3. 保留区间上下紫色高亮边框
                    VStack {
                        Rectangle()
                            .fill(LiquidGlass.accentBottom)
                            .frame(height: 2.5)
                        Spacer()
                        Rectangle()
                            .fill(LiquidGlass.accentBottom)
                            .frame(height: 2.5)
                    }
                    .frame(width: max(2, rightX - leftX), height: 46)
                    .offset(x: leftX)
                    .allowsHitTesting(false)

                    // 4. 白色播放进度指针
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 2.5, height: 52)
                        .shadow(color: .black.opacity(0.45), radius: 3)
                        .offset(x: playX - 1.25)
                        .allowsHitTesting(false)

                    // 5. 左侧起止裁切手柄（视觉层）
                    trimHandle(isLeft: true)
                        .frame(width: handleWidth, height: 46)
                        .offset(x: leftX - handleWidth)
                        .allowsHitTesting(false)

                    // 6. 右侧结束裁切手柄（视觉层）
                    trimHandle(isLeft: false)
                        .frame(width: handleWidth, height: 46)
                        .offset(x: rightX)
                        .allowsHitTesting(false)

                    // 7. 原生 AppKit 手势捕获层：彻底避免被窗口拖动劫持，支持 26pt 宽热区丝滑拖拽手柄与跳转播放头
                    VideoTrimGestureOverlay(
                        handleWidth: handleWidth,
                        totalDuration: duration,
                        trimStart: viewModel.trimStart,
                        trimEnd: viewModel.trimEnd,
                        onUpdateStart: { sec in viewModel.updateTrimStart(sec) },
                        onUpdateEnd: { sec in viewModel.updateTrimEnd(sec) },
                        onScrub: { sec in viewModel.seek(to: sec, resumePlaying: false, precise: false) },
                        onEndDrag: { viewModel.commitPreciseCurrentSeek() }
                    )
                    .frame(width: totalW, height: 52)
                }
            }
            .frame(height: 52)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(LiquidGlass.elevatedRowFill(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.75)
        )
    }

    private func trimHandle(isLeft: Bool) -> some View {
        ZStack {
            UnevenRoundedRectangle(
                topLeadingRadius: isLeft ? 7 : 0,
                bottomLeadingRadius: isLeft ? 7 : 0,
                bottomTrailingRadius: isLeft ? 0 : 7,
                topTrailingRadius: isLeft ? 0 : 7,
                style: .continuous
            )
            .fill(
                LinearGradient(
                    colors: [LiquidGlass.accentTop, LiquidGlass.accentBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.92))
                .frame(width: 2.2, height: 16)
        }
        .contentShape(Rectangle())
    }
}

/// 录后预览与多路导出工作台主视图
private struct RecordingPreviewStudioView: View {
    @ObservedObject var viewModel: RecordingPreviewViewModel
    var discardTitle: String = "丢弃"
    let onSaveAs: () -> Void
    let onCopyKeep: () -> Void
    let onCopyAndDelete: () -> Void
    let onDiscard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
            LiquidGlass.panelTint(colorScheme)

            VStack(spacing: 12) {
                // 顶栏信息
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "video.badge.checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(LiquidGlass.accentBottom)
                        Text("录屏预览与裁切")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    }

                    HStack(spacing: 6) {
                        metaChip("\(viewModel.result.pixelWidth)×\(viewModel.result.pixelHeight)")
                        metaChip("\(viewModel.result.fps) fps")
                        metaChip(RecordingGeometry.formatFileSize(viewModel.fileSizeBytes))
                    }

                    Spacer()

                    if let notice = viewModel.statusNotice {
                        Text(notice)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LiquidGlass.accentBottom)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.12), in: Capsule())
                            .transition(.opacity)
                    }
                }
                .padding(.vertical, 2)
                .background(WindowDragAreaView())

                // 视频预览画面
                ZStack {
                    RecordingPlayerSurfaceView(
                        player: viewModel.player,
                        onTapTogglePlay: { viewModel.togglePlayPause() }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if !viewModel.isPlaying {
                        Button {
                            viewModel.togglePlayPause()
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 54, height: 54)
                                .background(LiquidGlassActiveCapsule(glowRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .transition(.scale.combined(with: .opacity))
                    }

                    if viewModel.isExporting {
                        ZStack {
                            Color.black.opacity(0.45)
                            VStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.regular)
                                    .tint(.white)
                                Text(viewModel.exportingMessage)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.85)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 时间轴首尾裁切条
                VideoTrimTimelineView(viewModel: viewModel)

                // 底部四路导出动作栏
                HStack(spacing: 8) {
                    LiquidGlassDestructiveButton(
                        title: discardTitle,
                        systemImage: "trash",
                        compact: false,
                        action: onDiscard
                    )
                    .disabled(viewModel.isExporting)
                    .glassTooltip(discardTitle == "删除" ? "从录屏历史与磁盘中永久删除此视频" : "丢弃本次录屏并清理文件")

                    Spacer()

                    LiquidGlassSecondaryButton(
                        title: "复制后删除",
                        systemImage: "doc.on.clipboard",
                        compact: false,
                        action: onCopyAndDelete
                    )
                    .disabled(viewModel.isExporting)
                    .glassTooltip("复制到剪贴板发微信/Finder，粘贴切走后自动清理本地文件")

                    LiquidGlassSecondaryButton(
                        title: "复制到剪贴板",
                        systemImage: "doc.on.doc",
                        compact: false,
                        action: onCopyKeep
                    )
                    .disabled(viewModel.isExporting)
                    .glassTooltip("复制 MP4 视频到剪贴板并保留在录屏历史中")

                    LiquidGlassPrimaryButton(
                        title: "保存到…",
                        systemImage: "square.and.arrow.down",
                        compact: false,
                        isDisabled: viewModel.isExporting,
                        action: onSaveAs
                    )
                    .glassTooltip("选择本地目录导出保存 MP4 视频（支持裁切片段）")
                }
            }
            .padding(16)
        }
        .frame(minWidth: 660, minHeight: 500)
        .animation(.easeOut(duration: 0.16), value: viewModel.isPlaying)
        .animation(.easeOut(duration: 0.16), value: viewModel.statusNotice)
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
            .padding(.horizontal, 7.5)
            .padding(.vertical, 2.5)
            .background(LiquidGlass.codeChipFill(colorScheme), in: Capsule())
            .fixedSize()
    }
}

/// 录屏预览窗口控制器
@MainActor
final class RecordingPreviewWindowController: NSObject, NSWindowDelegate {
    static let shared = RecordingPreviewWindowController()

    private var window: NSWindow?
    private var viewModel: RecordingPreviewViewModel?
    private var rawSourceURL: URL?
    private var historyItemId: String?
    private var isBackedByHistory = false
    private var handedOffSourceToTempCleanup = false
    private var localKeyMonitor: Any?

    var onClosed: (() -> Void)?

    private override init() {
        super.init()
    }

    func show(historyItem: RecordingHistoryItem, isNewlyRecorded: Bool = false) {
        guard historyItem.fileExists else {
            RecordingHistoryStore.shared.reload()
            ScreenToastHUD.shared.show("该录屏文件已不存在", systemImage: "exclamationmark.triangle.fill")
            return
        }
        presentWindow(
            result: historyItem.asRecordingResult(),
            historyItemId: historyItem.id,
            discardTitle: isNewlyRecorded ? "丢弃" : "删除"
        )
    }

    func show(result: RecordingResult) {
        presentWindow(result: result, historyItemId: nil, discardTitle: "丢弃")
    }

    private func presentWindow(result: RecordingResult, historyItemId: String?, discardTitle: String) {
        closeCurrent(deleteRawIfNotHandedOff: true)

        let vm = RecordingPreviewViewModel(result: result)
        self.viewModel = vm
        self.rawSourceURL = result.fileURL
        self.historyItemId = historyItemId
        self.isBackedByHistory = (historyItemId != nil)
        self.handedOffSourceToTempCleanup = false

        let root = RecordingPreviewStudioView(
            viewModel: vm,
            discardTitle: discardTitle,
            onSaveAs: { [weak self] in self?.handleSaveAs() },
            onCopyKeep: { [weak self] in self?.handleCopyKeep() },
            onCopyAndDelete: { [weak self] in self?.handleCopyAndDelete() },
            onDiscard: { [weak self] in self?.handleDiscard() }
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "轻匣 · 录屏预览与裁切"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        // 关键修复：绝不允许整个窗口背景劫持时间轴裁切手柄拖拽！仅顶栏通过 WindowDragAreaView 可拖动窗口
        win.isMovableByWindowBackground = false
        win.backgroundColor = .clear
        win.isOpaque = false
        win.minSize = NSSize(width: 660, height: 500)
        win.contentView = FirstMouseHostingView(rootView: root)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self

        self.window = win
        installSpacebarMonitor(for: win)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func dismissIfOpen() {
        closeCurrent(deleteRawIfNotHandedOff: true)
    }

    private func installSpacebarMonitor(for targetWindow: NSWindow) {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 49 && mods.isEmpty { // Space 播放/暂停
                self.viewModel?.togglePlayPause()
                return nil
            }
            if event.keyCode == 53 && mods.isEmpty { // Esc 关闭预览窗口
                win.close()
                return nil
            }
            return event
        }
    }

    private func handleSaveAs() {
        guard let vm = viewModel, let win = window, !vm.isExporting else { return }
        vm.player.pause()
        vm.isPlaying = false

        let panel = NSSavePanel()
        panel.title = "保存录屏视频"
        panel.nameFieldStringValue = TempRecordingCleanupManager.defaultExportFilename()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        let defaultDir = URL(fileURLWithPath: AppSettings.shared.recordingSaveDirectory, isDirectory: true)
        if FileManager.default.fileExists(atPath: defaultDir.path) {
            panel.directoryURL = defaultDir
        }

        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self, response == .OK, let destURL = panel.url else { return }
            AppSettings.shared.recordingSaveDirectory = destURL.deletingLastPathComponent().path
            self.exportForSave(destinationURL: destURL)
        }
    }

    private func exportForSave(destinationURL: URL) {
        guard let vm = viewModel else { return }
        let sourceURL = vm.result.fileURL
        let range = vm.trimRange
        let total = vm.totalDuration
        vm.isExporting = true
        vm.exportingMessage = vm.isTrimmed ? "正在裁切并保存视频…" : "正在保存视频…"

        Task {
            do {
                _ = try await VideoTrimExporter.exportTrimmedIfNeeded(
                    sourceURL: sourceURL,
                    trimRange: range,
                    totalDuration: total,
                    destinationURL: destinationURL
                )
                vm.isExporting = false
                SoundEffectPlayer.shared.play(.saveOrOCR)
                ScreenToastHUD.shared.show("已保存录屏：\(destinationURL.lastPathComponent)", systemImage: "checkmark.circle.fill")
                vm.showNotice("已保存至 \(destinationURL.deletingLastPathComponent().lastPathComponent)")
            } catch {
                vm.isExporting = false
                vm.showNotice("保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func handleCopyKeep() {
        guard let vm = viewModel, !vm.isExporting else { return }
        let sourceURL = vm.result.fileURL
        let range = vm.trimRange
        let total = vm.totalDuration
        let trimmed = vm.isTrimmed

        vm.isExporting = true
        vm.exportingMessage = trimmed ? "正在裁切并复制到剪贴板…" : "正在复制到剪贴板…"

        Task {
            do {
                let copyURL: URL?
                if trimmed {
                    let tempOut = TempRecordingCleanupManager.shared.makeNewTempRecordingURL()
                    let exportedURL = try await VideoTrimExporter.exportTrimmedIfNeeded(
                        sourceURL: sourceURL,
                        trimRange: range,
                        totalDuration: total,
                        destinationURL: tempOut
                    )
                    let trimmedResult = RecordingResult(
                        fileURL: exportedURL,
                        pixelWidth: vm.result.pixelWidth,
                        pixelHeight: vm.result.pixelHeight,
                        fps: vm.result.fps,
                        quality: vm.result.quality,
                        durationSeconds: range.duration,
                        targetTitle: "\(vm.result.targetTitle)（已裁切）"
                    )
                    if let archivedTrim = RecordingHistoryStore.shared.archiveRecording(from: trimmedResult) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        let ok = pb.writeObjects([archivedTrim.fileURL as NSURL])
                        if ok {
                            ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
                            copyURL = archivedTrim.fileURL
                        } else {
                            copyURL = nil
                        }
                    } else {
                        copyURL = TempRecordingCleanupManager.shared.copyVideoToClipboardKeepingFile(from: exportedURL)
                        TempRecordingCleanupManager.shared.deleteImmediately(exportedURL)
                    }
                } else if self.isBackedByHistory {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    let ok = pb.writeObjects([sourceURL as NSURL])
                    if ok {
                        ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
                        copyURL = sourceURL
                    } else {
                        copyURL = nil
                    }
                } else {
                    copyURL = TempRecordingCleanupManager.shared.copyVideoToClipboardKeepingFile(from: sourceURL)
                }

                vm.isExporting = false
                if copyURL != nil {
                    SoundEffectPlayer.shared.play(.copy)
                    ScreenToastHUD.shared.show("已复制视频到剪贴板，可直接 ⌘V 粘贴", systemImage: "doc.on.doc.fill")
                    vm.showNotice(trimmed ? "已裁切入历史并复制到剪贴板" : "已复制到剪贴板")
                } else {
                    vm.showNotice("复制到剪贴板失败")
                }
            } catch {
                vm.isExporting = false
                vm.showNotice("裁切复制失败：\(error.localizedDescription)")
            }
        }
    }

    private func handleCopyAndDelete() {
        guard let vm = viewModel, !vm.isExporting else { return }
        let sourceURL = vm.result.fileURL
        let range = vm.trimRange
        let total = vm.totalDuration
        let trimmed = vm.isTrimmed

        vm.isExporting = true
        vm.exportingMessage = trimmed ? "正在裁切并复制…" : "正在复制到剪贴板…"

        Task {
            do {
                let targetForClipboard: URL
                if trimmed {
                    let trimmedTemp = TempRecordingCleanupManager.shared.makeNewTempRecordingURL()
                    targetForClipboard = try await VideoTrimExporter.exportTrimmedIfNeeded(
                        sourceURL: sourceURL,
                        trimRange: range,
                        totalDuration: total,
                        destinationURL: trimmedTemp
                    )
                } else {
                    targetForClipboard = sourceURL
                }

                let ok = TempRecordingCleanupManager.shared.copyVideoAndScheduleAutoDelete(from: targetForClipboard)
                vm.isExporting = false
                if ok {
                    if !trimmed {
                        self.handedOffSourceToTempCleanup = true
                    }
                    if let historyItemId = self.historyItemId {
                        RecordingHistoryStore.shared.deleteItem(id: historyItemId)
                        self.historyItemId = nil
                        self.isBackedByHistory = false
                    }
                    SoundEffectPlayer.shared.play(.copy)
                    ScreenToastHUD.shared.show("已复制到剪贴板，粘贴后自动清理临时文件", systemImage: "checkmark.circle.fill", duration: 1.8)
                    self.closeCurrent(deleteRawIfNotHandedOff: true)
                } else {
                    if trimmed {
                        TempRecordingCleanupManager.shared.deleteImmediately(targetForClipboard)
                    }
                    vm.showNotice("复制到剪贴板失败")
                }
            } catch {
                vm.isExporting = false
                vm.showNotice("裁切失败：\(error.localizedDescription)")
            }
        }
    }

    private func handleDiscard() {
        let wasHistory = isBackedByHistory
        if let historyItemId {
            RecordingHistoryStore.shared.deleteItem(id: historyItemId)
            self.historyItemId = nil
            self.isBackedByHistory = false
        }
        ScreenToastHUD.shared.show(wasHistory ? "已删除该条录屏" : "已丢弃本次录屏", systemImage: "trash.fill", duration: 1.0)
        closeCurrent(deleteRawIfNotHandedOff: !wasHistory)
    }

    func windowWillClose(_ notification: Notification) {
        cleanupAfterWindowDismissed(deleteRawIfNotHandedOff: !isBackedByHistory)
    }

    private func closeCurrent(deleteRawIfNotHandedOff: Bool) {
        if let win = window {
            win.delegate = nil
            win.orderOut(nil)
            self.window = nil
        }
        cleanupAfterWindowDismissed(deleteRawIfNotHandedOff: deleteRawIfNotHandedOff)
    }

    private func cleanupAfterWindowDismissed(deleteRawIfNotHandedOff: Bool) {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        viewModel?.tearDown()
        viewModel = nil
        if deleteRawIfNotHandedOff, !isBackedByHistory, !handedOffSourceToTempCleanup, let raw = rawSourceURL {
            TempRecordingCleanupManager.shared.deleteImmediately(raw)
        }
        rawSourceURL = nil
        historyItemId = nil
        isBackedByHistory = false
        handedOffSourceToTempCleanup = false
        onClosed?()
    }
}
