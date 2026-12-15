import AppKit
import AVFoundation
import Foundation
import SQLite3

struct RecordingHistoryItem: Identifiable, Equatable {
    let id: String
    let filename: String
    let filePath: String
    let title: String
    let pixelWidth: Int
    let pixelHeight: Int
    let fps: Int
    let quality: RecordingQuality
    let durationSeconds: TimeInterval
    let fileSizeBytes: Int64
    var isPinned: Bool
    let createdAt: Date

    var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    var fileExists: Bool {
        FileManager.default.fileExists(atPath: filePath)
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? filename : trimmed
    }

    var resolutionText: String {
        if pixelWidth > 0 && pixelHeight > 0 {
            return "\(pixelWidth)×\(pixelHeight)"
        }
        return quality.shortTitle
    }

    var durationText: String {
        RecordingGeometry.formatClock(durationSeconds)
    }

    var sizeText: String {
        RecordingGeometry.formatFileSize(fileSizeBytes)
    }

    var relativeTimeText: String {
        let delta = max(0, Date().timeIntervalSince(createdAt))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
        if delta < 86400 { return "\(Int(delta / 3600)) 小时前" }
        let days = Int(delta / 86400)
        if days < 30 { return "\(days) 天前" }
        return Self.dateFormatter.string(from: createdAt)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    func asRecordingResult() -> RecordingResult {
        RecordingResult(
            fileURL: fileURL,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fps: fps,
            quality: quality,
            durationSeconds: durationSeconds,
            targetTitle: displayTitle
        )
    }
}

/// 录屏历史持久化仓库：
/// - 将每次正常完成的录屏自动归档到 Application Support/SnapClip/RecordingHistory 并写入 SQLite
/// - 支持搜索、收藏保护（永不自动淘汰）、单条删除、清空非收藏、以及默认保留最近 30 条未收藏录屏防磁盘膨胀
/// - 异步提取视频首帧缩略图并缓存，滚动列表 120fps 零卡顿
final class RecordingHistoryStore: ObservableObject {
    static let shared = RecordingHistoryStore()

    @Published private(set) var items: [RecordingHistoryItem] = []

    private let store: SQLiteStore
    private let maxUnpinnedCount: Int
    private let fm = FileManager.default
    private let reloadQueue = DispatchQueue(label: "local.adime.SnapClip.recordingReload", qos: .userInitiated)
    private let thumbQueue = DispatchQueue(label: "local.adime.SnapClip.recordingThumb", qos: .userInitiated)
    private let thumbCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 40
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    init(store: SQLiteStore = .shared, maxUnpinnedCount: Int = 30) {
        self.store = store
        self.maxUnpinnedCount = max(1, maxUnpinnedCount)
        reload()
    }

    var totalStorageBytes: Int64 {
        items.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var unpinnedCount: Int {
        items.reduce(0) { $0 + ($1.isPinned ? 0 : 1) }
    }

    var summaryBadgeText: String {
        guard !items.isEmpty else { return "暂无记录" }
        return "\(items.count) 条 · \(RecordingGeometry.formatFileSize(totalStorageBytes))"
    }

    func reloadAsync() {
        reloadQueue.async { [weak self] in
            self?.reload()
        }
    }

    func reload() {
        var loaded: [RecordingHistoryItem] = []
        var staleIds: [String] = []

        _ = store.sync { db in
            let sql = """
            SELECT id, filename, file_path, title, pixel_width, pixel_height, fps, quality, duration_seconds, file_size_bytes, is_pinned, created_at
            FROM recording_items
            ORDER BY is_pinned DESC, created_at DESC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }

            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = SQLiteStore.columnText(stmt, index: 0)
                let filename = SQLiteStore.columnText(stmt, index: 1)
                let filePath = SQLiteStore.columnText(stmt, index: 2)
                let title = SQLiteStore.columnText(stmt, index: 3)
                let pxW = Int(sqlite3_column_int(stmt, 4))
                let pxH = Int(sqlite3_column_int(stmt, 5))
                let fps = Int(sqlite3_column_int(stmt, 6))
                let qualityRaw = SQLiteStore.columnText(stmt, index: 7)
                let quality = RecordingQuality(rawValue: qualityRaw) ?? .balanced
                let duration = sqlite3_column_double(stmt, 8)
                var sizeBytes = sqlite3_column_int64(stmt, 9)
                let isPinned = sqlite3_column_int(stmt, 10) != 0
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))

                guard fm.fileExists(atPath: filePath) else {
                    staleIds.append(id)
                    continue
                }
                if sizeBytes <= 0 {
                    let attrs = try? fm.attributesOfItem(atPath: filePath)
                    sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                }
                loaded.append(RecordingHistoryItem(
                    id: id,
                    filename: filename,
                    filePath: filePath,
                    title: title,
                    pixelWidth: pxW,
                    pixelHeight: pxH,
                    fps: fps,
                    quality: quality,
                    durationSeconds: duration,
                    fileSizeBytes: sizeBytes,
                    isPinned: isPinned,
                    createdAt: createdAt
                ))
            }
        }

        if !staleIds.isEmpty {
            deleteRowsFromSQLite(ids: staleIds)
        }

        publish(loaded)
        prewarmThumbnails(for: Array(loaded.prefix(10)))
    }

    private func prewarmThumbnails(for candidates: [RecordingHistoryItem]) {
        for item in candidates {
            let key = item.id as NSString
            if thumbCache.object(forKey: key) != nil { continue }
            loadThumbnailAsync(for: item) { _ in }
        }
    }

    func filteredItems(pinnedOnly: Bool, query: String) -> [RecordingHistoryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if pinnedOnly && !item.isPinned {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if item.displayTitle.lowercased().contains(trimmed) { return true }
            if item.filename.lowercased().contains(trimmed) { return true }
            if item.quality.shortTitle.lowercased().contains(trimmed) { return true }
            if item.resolutionText.lowercased().contains(trimmed) { return true }
            if "\(item.fps)fps".contains(trimmed) { return true }
            return false
        }
    }

    /// 将刚录制完成（或裁切导出）的 MP4 归档进 RecordingHistory 目录并写入 SQLite
    @discardableResult
    func archiveRecording(
        from result: RecordingResult,
        customTitle: String? = nil,
        moveSourceIfTemp: Bool = true
    ) -> RecordingHistoryItem? {
        let sourceURL = result.fileURL
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }

        let id = UUID().uuidString
        let shortTag = String(id.prefix(4)).lowercased()
        let stamp = Self.filenameFormatter.string(from: Date())
        let filename = "轻匣录屏_\(stamp)_\(shortTag).mp4"
        let destURL = store.recordingsDirectory.appendingPathComponent(filename)

        try? fm.createDirectory(at: store.recordingsDirectory, withIntermediateDirectories: true)
        try? fm.removeItem(at: destURL)

        let isSourceInTemp = sourceURL.deletingLastPathComponent().standardizedFileURL
            == TempRecordingCleanupManager.shared.tempDirectoryURL.standardizedFileURL

        do {
            if moveSourceIfTemp && isSourceInTemp {
                try fm.moveItem(at: sourceURL, to: destURL)
            } else {
                try fm.copyItem(at: sourceURL, to: destURL)
            }
        } catch {
            NSLog("[SnapClip] Failed to archive recording: %@", error.localizedDescription)
            return nil
        }

        let attrs = try? fm.attributesOfItem(atPath: destURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let cleanTitle = (customTitle ?? result.targetTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? "屏幕录制" : cleanTitle
        let now = Date()

        let item = RecordingHistoryItem(
            id: id,
            filename: filename,
            filePath: destURL.path,
            title: finalTitle,
            pixelWidth: result.pixelWidth,
            pixelHeight: result.pixelHeight,
            fps: result.fps,
            quality: result.quality,
            durationSeconds: max(0, result.durationSeconds),
            fileSizeBytes: fileSize,
            isPinned: false,
            createdAt: now
        )

        let inserted = store.sync { db -> Bool in
            let sql = """
            INSERT INTO recording_items
            (id, filename, file_path, title, pixel_width, pixel_height, fps, quality, duration_seconds, file_size_bytes, is_pinned, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            SQLiteStore.bindText(stmt, index: 1, value: item.id)
            SQLiteStore.bindText(stmt, index: 2, value: item.filename)
            SQLiteStore.bindText(stmt, index: 3, value: item.filePath)
            SQLiteStore.bindText(stmt, index: 4, value: item.title)
            sqlite3_bind_int(stmt, 5, Int32(item.pixelWidth))
            sqlite3_bind_int(stmt, 6, Int32(item.pixelHeight))
            sqlite3_bind_int(stmt, 7, Int32(item.fps))
            SQLiteStore.bindText(stmt, index: 8, value: item.quality.rawValue)
            sqlite3_bind_double(stmt, 9, item.durationSeconds)
            sqlite3_bind_int64(stmt, 10, item.fileSizeBytes)
            sqlite3_bind_int(stmt, 11, 0)
            sqlite3_bind_double(stmt, 12, item.createdAt.timeIntervalSince1970)
            return sqlite3_step(stmt) == SQLITE_DONE
        } ?? false

        guard inserted else {
            try? fm.removeItem(at: destURL)
            return nil
        }

        pruneExcessUnpinned()
        reload()
        return items.first(where: { $0.id == item.id }) ?? item
    }

    func togglePin(_ item: RecordingHistoryItem) {
        let nextPinned = !item.isPinned
        _ = store.sync { db in
            let sql = "UPDATE recording_items SET is_pinned = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, nextPinned ? 1 : 0)
            SQLiteStore.bindText(stmt, index: 2, value: item.id)
            _ = sqlite3_step(stmt)
        }
        reload()
    }

    func deleteItem(id: String) {
        guard let target = items.first(where: { $0.id == id }) else {
            deleteRowsFromSQLite(ids: [id])
            reload()
            return
        }
        deleteItem(target)
    }

    func deleteItem(_ item: RecordingHistoryItem) {
        deleteRowsFromSQLite(ids: [item.id])
        thumbCache.removeObject(forKey: item.id as NSString)
        removeManagedFileIfOwned(path: item.filePath)
        reload()
    }

    @discardableResult
    func clearUnpinnedHistory() -> (removedCount: Int, freedBytes: Int64) {
        let unpinned = items.filter { !$0.isPinned }
        guard !unpinned.isEmpty else { return (0, 0) }

        let ids = unpinned.map(\.id)
        let freed = unpinned.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
        deleteRowsFromSQLite(ids: ids)
        for item in unpinned {
            thumbCache.removeObject(forKey: item.id as NSString)
            removeManagedFileIfOwned(path: item.filePath)
        }
        reload()
        return (unpinned.count, freed)
    }

    // MARK: - Thumbnail Loading

    func cachedThumbnail(for item: RecordingHistoryItem) -> NSImage? {
        thumbCache.object(forKey: item.id as NSString)
    }

    func loadThumbnailAsync(for item: RecordingHistoryItem, completion: @escaping (NSImage?) -> Void) {
        let key = item.id as NSString
        if let cached = thumbCache.object(forKey: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }
        let url = item.fileURL
        thumbQueue.async { [weak self] in
            guard let self else { return }
            guard self.fm.fileExists(atPath: url.path) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 150)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)

            let sampleSec = min(0.35, max(0, item.durationSeconds * 0.15))
            let targetTime = CMTime(seconds: sampleSec, preferredTimescale: 600)
            var resultImage: NSImage?
            if let cg = (try? gen.copyCGImage(at: targetTime, actualTime: nil))
                ?? (try? gen.copyCGImage(at: .zero, actualTime: nil)) {
                resultImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }

            if let resultImage {
                let cost = Int(resultImage.size.width * resultImage.size.height * 4)
                self.thumbCache.setObject(resultImage, forKey: key, cost: cost)
            }
            DispatchQueue.main.async {
                completion(resultImage)
            }
        }
    }

    // MARK: - Helpers

    private func pruneExcessUnpinned() {
        var toDelete: [(id: String, path: String)] = []
        _ = store.sync { db in
            let sql = """
            SELECT id, file_path
            FROM recording_items
            WHERE is_pinned = 0
            ORDER BY created_at DESC
            LIMIT -1 OFFSET ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(maxUnpinnedCount))
            while sqlite3_step(stmt) == SQLITE_ROW {
                toDelete.append((
                    id: SQLiteStore.columnText(stmt, index: 0),
                    path: SQLiteStore.columnText(stmt, index: 1)
                ))
            }
        }
        guard !toDelete.isEmpty else { return }
        deleteRowsFromSQLite(ids: toDelete.map(\.id))
        for entry in toDelete {
            thumbCache.removeObject(forKey: entry.id as NSString)
            removeManagedFileIfOwned(path: entry.path)
        }
    }

    private func deleteRowsFromSQLite(ids: [String]) {
        guard !ids.isEmpty else { return }
        _ = store.sync { db in
            let sql = "DELETE FROM recording_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            for id in ids {
                sqlite3_reset(stmt)
                SQLiteStore.bindText(stmt, index: 1, value: id)
                _ = sqlite3_step(stmt)
            }
        }
    }

    private func removeManagedFileIfOwned(path: String) {
        let fileURL = URL(fileURLWithPath: path).standardizedFileURL
        let ownedDir = store.recordingsDirectory.standardizedFileURL
        if fileURL.deletingLastPathComponent() == ownedDir {
            try? fm.removeItem(at: fileURL)
        }
    }

    private func publish(_ next: [RecordingHistoryItem]) {
        if Thread.isMainThread {
            self.items = next
        } else {
            DispatchQueue.main.async {
                self.items = next
            }
        }
    }

    private static let filenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()
}
