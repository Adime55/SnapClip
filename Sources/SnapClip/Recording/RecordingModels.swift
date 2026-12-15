import AppKit
import CoreGraphics
import CoreMedia
import Foundation

/// 录屏画质档位（兼顾 Retina 清晰度、流畅度与微信/飞书发送体积）
enum RecordingQuality: String, Codable, CaseIterable, Identifiable {
    case ultra = "ultra"
    case balanced = "balanced"
    case compact = "compact"

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .ultra: return "超清 60fps"
        case .balanced: return "高清 30fps"
        case .compact: return "轻量分享"
        }
    }

    var detailSubtitle: String {
        switch self {
        case .ultra: return "2.5K 丝滑 · 60 帧硬件实时编码"
        case .balanced: return "清晰流畅 · 30 帧体积均衡（推荐）"
        case .compact: return "紧凑小体积 · 24 帧适合微信直发"
        }
    }

    var fps: Int {
        switch self {
        case .ultra: return 60
        case .balanced: return 30
        case .compact: return 24
        }
    }

    /// 相对于逻辑点宽高的最大采样倍率（60/30fps 均取 1.5× Retina 清晰甜点，兼顾锐利文字与零卡顿）
    var maxScaleFactor: CGFloat {
        switch self {
        case .ultra: return 1.5
        case .balanced: return 1.5
        case .compact: return 1.0
        }
    }

    /// 长边像素上限，避免 4K/5K 屏下 60fps 显存带宽与磁盘 IO 暴涨
    var maxPixelLongEdge: Int {
        switch self {
        case .ultra: return 2560
        case .balanced: return 2560
        case .compact: return 1440
        }
    }

    /// 根据最终像素尺寸自适应计算 H.264 硬件实时编码码率（bps）
    func targetBitrate(pixelWidth: Int, pixelHeight: Int) -> Int {
        let pixels = Double(max(1, pixelWidth * pixelHeight))
        let baseRef = 1920.0 * 1080.0
        let areaFactor = max(0.35, min(1.8, pixels / baseRef))
        switch self {
        case .ultra:
            return Int((10_000_000.0 * areaFactor).rounded())
        case .balanced:
            return Int((6_000_000.0 * areaFactor).rounded())
        case .compact:
            return Int((2_500_000.0 * areaFactor).rounded())
        }
    }
}

/// 录屏目标描述（统一全屏、自动识别窗口与手绘框选区域）
enum RecordingTarget: Equatable {
    case fullScreen(displayID: CGDirectDisplayID, screenFrame: NSRect, scale: CGFloat)
    case window(displayID: CGDirectDisplayID, windowID: CGWindowID, ownerName: String, title: String, localRect: CGRect, screenFrame: NSRect, scale: CGFloat)
    case region(displayID: CGDirectDisplayID, localRect: CGRect, screenFrame: NSRect, scale: CGFloat)

    var displayID: CGDirectDisplayID {
        switch self {
        case .fullScreen(let id, _, _): return id
        case .window(let id, _, _, _, _, _, _): return id
        case .region(let id, _, _, _): return id
        }
    }

    var screenFrame: NSRect {
        switch self {
        case .fullScreen(_, let f, _): return f
        case .window(_, _, _, _, _, let f, _): return f
        case .region(_, _, let f, _): return f
        }
    }

    var backingScale: CGFloat {
        switch self {
        case .fullScreen(_, _, let s): return s
        case .window(_, _, _, _, _, _, let s): return s
        case .region(_, _, _, let s): return s
        }
    }

    /// 在所属显示器左上角坐标系（points）中的录制区域
    var localCaptureRect: CGRect {
        switch self {
        case .fullScreen(_, let f, _):
            return CGRect(origin: .zero, size: f.size)
        case .window(_, _, _, _, let r, _, _):
            return r
        case .region(_, let r, _, _):
            return r
        }
    }

    /// 转换为 AppKit 全局左下角坐标系矩形（用于录制中非阻塞边框指示）
    var appKitGlobalRect: NSRect {
        let local = localCaptureRect
        let f = screenFrame
        return NSRect(
            x: f.origin.x + local.origin.x,
            y: f.origin.y + (f.size.height - local.origin.y - local.size.height),
            width: local.size.width,
            height: local.size.height
        )
    }

    var badgeText: String {
        let w = Int(localCaptureRect.width.rounded())
        let h = Int(localCaptureRect.height.rounded())
        switch self {
        case .fullScreen:
            return "全屏 · \(w)×\(h)"
        case .window(_, _, let owner, _, _, _, _):
            let name = owner.isEmpty ? "窗口" : owner
            return "窗口 · \(name) · \(w)×\(h)"
        case .region:
            return "框选区域 · \(w)×\(h)"
        }
    }

    var isFullScreen: Bool {
        if case .fullScreen = self { return true }
        return false
    }

    /// 写入录屏历史列表的简洁可读标题（避免直接露出冰冷的时间戳文件名）
    var historyTitle: String {
        switch self {
        case .fullScreen:
            return "全屏录制"
        case .window(_, _, let owner, _, _, _, _):
            let clean = owner.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "窗口录制" : "窗口 · \(clean)"
        case .region:
            return "框选区域录制"
        }
    }
}

/// 纯数学几何与目标判定工具（供属性测试覆盖不变量）
enum RecordingGeometry {
    /// 计算硬件 H.264 编码器安全的偶数像素尺寸（杜绝奇数分辨率导致的绿边/编码失败）
    static func computeEncoderPixelSize(
        logicalSize: CGSize,
        backingScale: CGFloat,
        quality: RecordingQuality
    ) -> (width: Int, height: Int) {
        let safeW = max(32.0, logicalSize.width)
        let safeH = max(32.0, logicalSize.height)
        let effectiveScale = min(max(1.0, backingScale), quality.maxScaleFactor)

        var pxW = safeW * effectiveScale
        var pxH = safeH * effectiveScale

        let longEdge = max(pxW, pxH)
        let cap = CGFloat(quality.maxPixelLongEdge)
        if longEdge > cap, longEdge > 0 {
            let ratio = cap / longEdge
            pxW *= ratio
            pxH *= ratio
        }

        let evenW = max(64, (Int(pxW.rounded()) / 2) * 2)
        let evenH = max(64, (Int(pxH.rounded()) / 2) * 2)
        return (evenW, evenH)
    }

    /// 将录制选区严格裁剪在显示器逻辑尺寸内
    static func clampSourceRect(_ rect: CGRect, displaySize: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: displaySize)
        let clipped = rect.standardized.intersection(bounds)
        if clipped.isNull || clipped.width < 16 || clipped.height < 16 {
            return bounds
        }
        return CGRect(
            x: clipped.origin.x.rounded(.down),
            y: clipped.origin.y.rounded(.down),
            width: min(bounds.width - clipped.origin.x.rounded(.down), max(16, clipped.width.rounded())),
            height: min(bounds.height - clipped.origin.y.rounded(.down), max(16, clipped.height.rounded()))
        )
    }

    /// 按用户交互规则自动解析最终录制目标：
    /// 1. 有手绘框选或锁定的区域 -> 录该区域
    /// 2. 否则如果鼠标正停留在某个可见窗口上 -> 录该窗口
    /// 3. 否则（停在桌面/空白处或未移动） -> 录整个屏幕
    static func resolveStartTarget(
        displayID: CGDirectDisplayID,
        screenFrame: NSRect,
        backingScale: CGFloat,
        customRegion: CGRect?,
        lockedWindow: WindowRectInfo?,
        hoveredWindow: WindowRectInfo?,
        forceFullScreen: Bool
    ) -> RecordingTarget {
        if forceFullScreen {
            return .fullScreen(displayID: displayID, screenFrame: screenFrame, scale: backingScale)
        }
        if let customRegion, customRegion.width >= 16, customRegion.height >= 16 {
            let safe = clampSourceRect(customRegion, displaySize: screenFrame.size)
            return .region(displayID: displayID, localRect: safe, screenFrame: screenFrame, scale: backingScale)
        }
        if let win = lockedWindow ?? hoveredWindow {
            let safe = clampSourceRect(win.frameInView, displaySize: screenFrame.size)
            return .window(
                displayID: displayID,
                windowID: win.windowID,
                ownerName: win.ownerName,
                title: win.title,
                localRect: safe,
                screenFrame: screenFrame,
                scale: backingScale
            )
        }
        return .fullScreen(displayID: displayID, screenFrame: screenFrame, scale: backingScale)
    }

    static func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    static func formatPreciseTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 1024 * 1024 {
            return String(format: "%.0f KB", max(1, b / 1024.0))
        }
        return String(format: "%.1f MB", b / (1024.0 * 1024.0))
    }
}

/// 视频首尾时间轴裁切区间不变量
struct VideoTrimRange: Equatable {
    var start: Double
    var end: Double

    static let minSpan: Double = 0.25

    var duration: Double {
        max(0, end - start)
    }

    func isTrimmed(totalDuration: Double) -> Bool {
        guard totalDuration > 0 else { return false }
        return start > 0.04 || (totalDuration - end) > 0.04
    }

    /// 严格保证 0 <= start < end <= totalDuration 且最小保留 span
    static func clamped(start: Double, end: Double, totalDuration: Double) -> VideoTrimRange {
        guard totalDuration.isFinite, totalDuration > 0 else {
            return VideoTrimRange(start: 0, end: 0)
        }
        let minGap = min(minSpan, totalDuration)
        var s = min(max(0, start.isFinite ? start : 0), max(0, totalDuration - minGap))
        let e = min(max(s + minGap, end.isFinite ? end : totalDuration), totalDuration)
        if e - s < minGap {
            s = max(0, e - minGap)
        }
        return VideoTrimRange(start: s, end: e)
    }

    func cmTimeRange() -> CMTimeRange {
        let startTime = CMTime(seconds: start, preferredTimescale: 600)
        let durTime = CMTime(seconds: max(0.05, end - start), preferredTimescale: 600)
        return CMTimeRange(start: startTime, duration: durTime)
    }
}

/// 录屏临时文件与「复制到剪贴板后自动删除」安全清理管家：
/// macOS 复制视频本质是把 file:// URL 放进剪贴板，目标应用（微信/飞书/Finder）在粘贴瞬间才读磁盘文件；
/// 因此必须等用户完成粘贴/剪贴板切走后再清理，既保证 100% 粘贴成功，又不留任何本地垃圾文件。
final class TempRecordingCleanupManager {
    static let shared = TempRecordingCleanupManager()

    private struct ScheduledItem {
        let url: URL
        let pasteboardChangeCount: Int
        let createdAt: Date
        var pasteboardChangedAt: Date?
    }

    private var scheduled: [ScheduledItem] = []
    private var watchTimer: Timer?
    private let fm = FileManager.default

    private init() {}

    var tempDirectoryURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base
            .appendingPathComponent("SnapClip", isDirectory: true)
            .appendingPathComponent("TempRecordings", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 永久保留目录（仅在用户点「复制到剪贴板」而非「复制后删除」时放这里，避免误删；同时保留最近 20 条防止磁盘膨胀）
    var clipboardRecordingsDirectoryURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base
            .appendingPathComponent("SnapClip", isDirectory: true)
            .appendingPathComponent("ClipboardRecordings", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeNewTempRecordingURL() -> URL {
        let name = "轻匣录屏_\(Self.filenameTimestamp()).mp4"
        return tempDirectoryURL.appendingPathComponent(name)
    }

    func makeClipboardCopyURL() -> URL {
        let name = "轻匣录屏_\(Self.filenameTimestamp()).mp4"
        return clipboardRecordingsDirectoryURL.appendingPathComponent(name)
    }

    static func defaultExportFilename() -> String {
        "轻匣录屏_\(filenameTimestamp()).mp4"
    }

    private static let sharedFilenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()

    private static func filenameTimestamp() -> String {
        sharedFilenameFormatter.string(from: Date())
    }

    /// 写入系统剪贴板并安排「粘贴/切走后自动销毁」，不污染桌面也不进剪贴板历史
    func copyVideoAndScheduleAutoDelete(from sourceURL: URL) -> Bool {
        guard fm.fileExists(atPath: sourceURL.path) else { return false }

        // 确保文件位于 TempRecordings 目录内
        let ephemeralURL: URL
        if sourceURL.deletingLastPathComponent().standardizedFileURL == tempDirectoryURL.standardizedFileURL {
            ephemeralURL = sourceURL
        } else {
            let dest = makeNewTempRecordingURL()
            try? fm.removeItem(at: dest)
            do {
                try fm.moveItem(at: sourceURL, to: dest)
                ephemeralURL = dest
            } catch {
                ephemeralURL = sourceURL
            }
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.writeObjects([ephemeralURL as NSURL])
        guard ok else { return false }
        let changeCount = pb.changeCount
        ClipboardMonitor.shared.ignoreChangeCount(changeCount)
        ClipboardMonitor.shared.suppressSound(forChangeCount: changeCount)

        scheduled.append(ScheduledItem(
            url: ephemeralURL,
            pasteboardChangeCount: changeCount,
            createdAt: Date(),
            pasteboardChangedAt: nil
        ))
        ensureWatchTimer()
        return true
    }

    /// 常规复制到剪贴板（保留文件，不自动删除；顺手把过老的 >20 个历史缓存裁掉）
    func copyVideoToClipboardKeepingFile(from sourceURL: URL) -> URL? {
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }
        let dest = makeClipboardCopyURL()
        try? fm.removeItem(at: dest)
        do {
            try fm.copyItem(at: sourceURL, to: dest)
        } catch {
            return nil
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects([dest as NSURL]) else { return nil }
        ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
        pruneOldClipboardRecordings(keepLatest: 20)
        return dest
    }

    /// 立即安全删除某个临时录屏文件
    func deleteImmediately(_ url: URL) {
        try? fm.removeItem(at: url)
    }

    /// 应用启动时清理所有上次遗留的阅后即焚临时文件
    func cleanupStaleOnLaunch() {
        let dir = tempDirectoryURL
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files {
            try? fm.removeItem(at: f)
        }
    }

    private func ensureWatchTimer() {
        guard watchTimer == nil else { return }
        watchTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.tickCleanup()
        }
    }

    private func tickCleanup() {
        let now = Date()
        let currentChangeCount = NSPasteboard.general.changeCount
        var remaining: [ScheduledItem] = []

        for var item in scheduled {
            if currentChangeCount != item.pasteboardChangeCount {
                if item.pasteboardChangedAt == nil {
                    item.pasteboardChangedAt = now
                }
            }

            let expiredByTTL = now.timeIntervalSince(item.createdAt) >= 15 * 60
            let expiredAfterClipboardMove = item.pasteboardChangedAt.map { now.timeIntervalSince($0) >= 12.0 } ?? false

            if expiredByTTL || expiredAfterClipboardMove {
                try? fm.removeItem(at: item.url)
            } else {
                remaining.append(item)
            }
        }

        scheduled = remaining
        if scheduled.isEmpty {
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }

    private func pruneOldClipboardRecordings(keepLatest: Int) {
        let dir = clipboardRecordingsDirectoryURL
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > keepLatest else { return }

        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for old in sorted.dropFirst(keepLatest) {
            try? fm.removeItem(at: old)
        }
    }
}
