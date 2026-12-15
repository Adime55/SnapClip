import Foundation

enum ClipboardItemKind: String, Codable, CaseIterable {
    case text
    case link
    case image
    case file

    var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        }
    }

    var systemImage: String {
        switch self {
        case .text: return "doc.plaintext"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

enum ClipboardFilter: String, CaseIterable, Identifiable {
    case all
    case text
    case image
    case file
    case pinned

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .text: return "文本"
        case .image: return "图片"
        case .file: return "文件"
        case .pinned: return "收藏"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return "folder"
        case .pinned: return "star.fill"
        }
    }

    func matches(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all: return true
        case .text: return item.kind == .text || item.kind == .link
        case .image: return item.kind == .image
        case .file: return item.kind == .file
        case .pinned: return item.isPinned
        }
    }
}

struct ClipboardItem: Identifiable, Equatable {
    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    let id: String
    let kind: ClipboardItemKind
    let textContent: String
    let imageFilename: String?
    let imageWidth: Int
    let imageHeight: Int
    let filePaths: [String]
    let sourceAppName: String
    let sourceBundleId: String
    let contentHash: String
    var isPinned: Bool
    let createdAt: Date
    var updatedAt: Date

    // 预计算字段：避免滚动和重绘时在主线程反复做字符串清洗与小写化
    let primaryPreviewText: String
    let detailMetaText: String
    let searchableBlob: String

    init(
        id: String,
        kind: ClipboardItemKind,
        textContent: String,
        imageFilename: String?,
        imageWidth: Int,
        imageHeight: Int,
        filePaths: [String],
        sourceAppName: String,
        sourceBundleId: String,
        contentHash: String,
        isPinned: Bool,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.textContent = textContent
        self.imageFilename = imageFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceAppName = sourceAppName
        self.sourceBundleId = sourceBundleId
        self.contentHash = contentHash
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt

        switch kind {
        case .text, .link:
            let head = String(textContent.prefix(240))
            self.primaryPreviewText = head
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.detailMetaText = "\(textContent.count) 字"
        case .image:
            self.primaryPreviewText = imageWidth > 0 && imageHeight > 0
                ? "图片 · \(imageWidth) × \(imageHeight)"
                : "图片"
            self.detailMetaText = imageWidth > 0 ? "\(imageWidth)×\(imageHeight)" : "PNG"
        case .file:
            if filePaths.count == 1, let first = filePaths.first {
                self.primaryPreviewText = URL(fileURLWithPath: first).lastPathComponent
            } else if filePaths.count > 1, let first = filePaths.first {
                self.primaryPreviewText = "\(URL(fileURLWithPath: first).lastPathComponent) 等 \(filePaths.count) 项"
            } else {
                self.primaryPreviewText = "文件"
            }
            self.detailMetaText = "\(filePaths.count) 项"
        }

        var parts = [textContent.prefix(2000).lowercased(), sourceAppName.lowercased()]
        if !filePaths.isEmpty {
            parts.append(filePaths.joined(separator: " ").lowercased())
        }
        self.searchableBlob = parts.joined(separator: "\n")
    }

    var imageURL: URL? {
        guard let imageFilename, !imageFilename.isEmpty else { return nil }
        return SQLiteStore.shared.imagesDirectory.appendingPathComponent(imageFilename)
    }

    var relativeTimeText: String {
        let interval = max(0, Date().timeIntervalSince(updatedAt))
        if interval < 60 { return "刚刚" }
        if interval < 3600 { return "\(Int(interval / 60)) 分钟前" }
        if interval < 86400 { return "\(Int(interval / 3600)) 小时前" }
        return Self.shortDateFormatter.string(from: updatedAt)
    }
}
