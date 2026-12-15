import AppKit
import QuartzCore
import Vision
import VisionKit

enum OCRService {
    /// 使用系统原生 Vision 框架执行全离线中英文混合 OCR（供剪贴板原地识别与 --self-test-ocr 使用）
    static func recognizeText(from cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let text = sortAndJoin(observations: observations)
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func sortAndJoin(observations: [VNRecognizedTextObservation]) -> String {
        struct LineCandidate {
            let text: String
            let box: CGRect
        }

        let candidates: [LineCandidate] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return LineCandidate(text: trimmed, box: obs.boundingBox)
        }

        guard !candidates.isEmpty else { return "" }

        let sortedByY = candidates.sorted { $0.box.midY > $1.box.midY }
        var rows: [[LineCandidate]] = []

        for item in sortedByY {
            if let lastIndex = rows.indices.last,
               let anchor = rows[lastIndex].first,
               abs(item.box.midY - anchor.box.midY) < max(anchor.box.height, item.box.height) * 0.55 {
                rows[lastIndex].append(item)
            } else {
                rows.append([item])
            }
        }

        let lines = rows.map { row in
            row.sorted { $0.box.minX < $1.box.minX }
                .map(\.text)
                .joined(separator: " ")
        }
        return lines.joined(separator: "\n")
    }
}

/// 全局复用 VisionKit ImageAnalyzer（避免重复冷启动，原地识别更迅速）
@MainActor
final class LiveTextAnalyzerService {
    static let shared = LiveTextAnalyzerService()

    private let analyzer = ImageAnalyzer()

    private init() {}

    var isSupported: Bool {
        ImageAnalyzer.isSupported
    }

    func analyze(cgImage: CGImage) async throws -> ImageAnalysis {
        var config = ImageAnalyzer.Configuration([.text])
        config.locales = ["zh-Hans", "zh-Hant", "en-US"]
        return try await analyzer.analyze(cgImage, orientation: .up, configuration: config)
    }
}

/// 截图选区 / 贴图窗口共用的「原地实时 Live Text」容器视图：
/// 直接覆盖在原画面上方，提供苹果原生逐字划词、双击选词、三击选段与右键菜单，完全无需弹出割裂窗口
@MainActor
final class InPlaceLiveTextOverlayView: NSView, ImageAnalysisOverlayViewDelegate {
    private let imageView = NSImageView()
    private let overlayView = ImageAnalysisOverlayView()
    private let scanContainerLayer = CALayer()
    private let scanSweepLayer = CAGradientLayer()

    private var transcriptFallback: String = ""

    var onSelectionChanged: ((_ hasSelection: Bool, _ selectedCount: Int) -> Void)?

    override var isFlipped: Bool { false }

    init(frame: NSRect, cgImage: CGImage) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true

        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.image = NSImage(cgImage: cgImage, size: frame.size)
        imageView.imageScaling = .scaleAxesIndependently
        addSubview(imageView)

        overlayView.frame = bounds
        overlayView.autoresizingMask = [.width, .height]
        overlayView.trackingImageView = imageView
        overlayView.preferredInteractionTypes = [.textSelection, .dataDetectors]
        overlayView.isSupplementaryInterfaceHidden = true
        overlayView.delegate = self
        addSubview(overlayView)

        setupScanningShimmer()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scanContainerLayer.frame = bounds
        scanSweepLayer.frame = CGRect(x: 0, y: -bounds.height * 0.45, width: bounds.width, height: bounds.height * 0.45)
        CATransaction.commit()
    }

    private func setupScanningShimmer() {
        guard let root = layer else { return }
        scanContainerLayer.frame = bounds
        scanContainerLayer.masksToBounds = true
        scanContainerLayer.backgroundColor = LiquidGlass.accentNSColor.withAlphaComponent(0.06).cgColor
        root.addSublayer(scanContainerLayer)

        scanSweepLayer.colors = [
            LiquidGlass.accentLightNSColor.withAlphaComponent(0.0).cgColor,
            LiquidGlass.accentLightNSColor.withAlphaComponent(0.32).cgColor,
            NSColor.white.withAlphaComponent(0.45).cgColor,
            LiquidGlass.accentLightNSColor.withAlphaComponent(0.0).cgColor
        ]
        scanSweepLayer.locations = [0.0, 0.45, 0.55, 1.0]
        scanSweepLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        scanSweepLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        scanSweepLayer.frame = CGRect(x: 0, y: -bounds.height * 0.45, width: bounds.width, height: bounds.height * 0.45)
        scanContainerLayer.addSublayer(scanSweepLayer)

        startScanningAnimation()
    }

    func startScanningAnimation() {
        scanContainerLayer.isHidden = false
        scanContainerLayer.opacity = 1.0
        scanSweepLayer.removeAllAnimations()

        let anim = CABasicAnimation(keyPath: "position.y")
        anim.fromValue = bounds.height + bounds.height * 0.22
        anim.toValue = -bounds.height * 0.22
        anim.duration = 0.85
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        scanSweepLayer.add(anim, forKey: "ocrScanSweep")
    }

    func stopScanningAnimation() {
        scanSweepLayer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        scanContainerLayer.opacity = 0
        CATransaction.setCompletionBlock { [weak self] in
            self?.scanContainerLayer.isHidden = true
        }
        CATransaction.commit()
    }

    func applyAnalysis(_ analysis: ImageAnalysis) {
        stopScanningAnimation()
        transcriptFallback = analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        overlayView.analysis = analysis
        overlayView.selectableItemsHighlighted = true
        overlayView.setContentsRectNeedsUpdate()
        window?.makeFirstResponder(overlayView)
    }

    var fullText: String {
        let overlayText = overlayView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return overlayText.isEmpty ? transcriptFallback : overlayText
    }

    var selectedText: String {
        overlayView.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasActiveSelection: Bool {
        overlayView.hasActiveTextSelection && !selectedText.isEmpty
    }

    var effectiveText: String {
        hasActiveSelection ? selectedText : fullText
    }

    func resetSelection() {
        overlayView.resetSelection()
        onSelectionChanged?(false, 0)
    }

    // MARK: - ImageAnalysisOverlayViewDelegate

    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) {
        let selected = overlayView.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        onSelectionChanged?(overlayView.hasActiveTextSelection && !selected.isEmpty, selected.count)
    }
}
