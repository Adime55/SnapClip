import SwiftUI

struct PhraseGroup: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var colorHex: String
    var sortOrder: Int
    let createdAt: Date

    var color: Color {
        Color(hex: colorHex) ?? .accentColor
    }

    static let paletteHexes: [String] = [
        "#EC4899", // 粉红（匹配 常用）
        "#22C55E", // 翠绿（匹配 工作）
        "#3B82F6", // 晴空蓝
        "#F59E0B", // 琥珀橙
        "#8B5CF6", // 紫罗兰
        "#06B6D4", // 青蓝
        "#EF4444", // 珊瑚红
        "#64748B"  // 岩石灰
    ]
}

struct PhraseItem: Identifiable, Equatable, Codable {
    let id: String
    var groupId: String
    var title: String
    var content: String
    var sortOrder: Int
    let createdAt: Date
    var updatedAt: Date
    var shortcut: ShortcutSpec? = nil

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let firstLine = content
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init) ?? content
        return String(firstLine.prefix(24))
    }

    var singleLinePreview: String {
        content
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct PhraseBackupPayload: Codable {
    let version: Int
    let exportedAt: Date
    let groups: [PhraseGroup]
    let items: [PhraseItem]
}

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
