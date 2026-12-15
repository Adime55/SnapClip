import Foundation
import SQLite3

struct IPhraseImportSummary {
    let sourceFound: Bool
    let groupsImported: Int
    let phrasesImported: Int
    let phrasesSkipped: Int
    let message: String
}

enum IPhraseImporter {
    static var defaultSourceURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Containers/local.adime.iPhrasePasteTest/Data/Documents/reply.sqlite")
    }

    static var sourceExists: Bool {
        FileManager.default.fileExists(atPath: defaultSourceURL.path)
    }

    /// 只读方式无损导入旧 iPhrasePasteTest 的 reply.sqlite（绝不改动原数据库文件）
    @discardableResult
    static func importFromDefaultLocation(store: PhraseStore = .shared) -> IPhraseImportSummary {
        let url = defaultSourceURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return IPhraseImportSummary(
                sourceFound: false,
                groupsImported: 0,
                phrasesImported: 0,
                phrasesSkipped: 0,
                message: "未检测到旧版 iPhrasePasteTest 数据文件"
            )
        }
        return importFromSQLite(url: url, store: store)
    }

    @discardableResult
    static func importFromSQLite(url: URL, store: PhraseStore = .shared) -> IPhraseImportSummary {
        var srcDB: OpaquePointer?
        let openRC = sqlite3_open_v2(url.path, &srcDB, SQLITE_OPEN_READONLY, nil)
        guard openRC == SQLITE_OK, let db = srcDB else {
            if let srcDB { sqlite3_close(srcDB) }
            return IPhraseImportSummary(
                sourceFound: true,
                groupsImported: 0,
                phrasesImported: 0,
                phrasesSkipped: 0,
                message: "无法以只读方式打开旧短语库"
            )
        }
        defer { sqlite3_close(db) }

        struct LegacyGroup {
            let legacyId: Int
            let name: String
            let sort: Int
        }
        struct LegacyReply {
            let legacyId: Int
            let legacyGroupId: Int
            let title: String
            let content: String
        }

        var legacyGroups: [LegacyGroup] = []
        var gStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, CAST(name AS TEXT), sort FROM t_group ORDER BY sort ASC, id ASC;", -1, &gStmt, nil) == SQLITE_OK {
            while sqlite3_step(gStmt) == SQLITE_ROW {
                let id = Int(sqlite3_column_int(gStmt, 0))
                let name = SQLiteStore.columnText(gStmt, index: 1)
                let sort = Int(sqlite3_column_int(gStmt, 2))
                legacyGroups.append(LegacyGroup(legacyId: id, name: name, sort: sort))
            }
        }
        sqlite3_finalize(gStmt)

        var legacyReplies: [LegacyReply] = []
        var rStmt: OpaquePointer?
        // 显式 CAST(... AS TEXT) 确保被 SQLite 存成 integer 的手机号/数字短语完整按原字符串读出
        let rSQL = "SELECT id, groupId, CAST(title AS TEXT), CAST(content AS TEXT), data FROM t_reply ORDER BY id ASC;"
        if sqlite3_prepare_v2(db, rSQL, -1, &rStmt, nil) == SQLITE_OK {
            while sqlite3_step(rStmt) == SQLITE_ROW {
                let id = Int(sqlite3_column_int(rStmt, 0))
                let groupId = Int(sqlite3_column_int(rStmt, 1))
                let title = SQLiteStore.columnText(rStmt, index: 2)
                var content = SQLiteStore.columnText(rStmt, index: 3)

                if content.isEmpty,
                   let blobPtr = sqlite3_column_blob(rStmt, 4) {
                    let blobLen = Int(sqlite3_column_bytes(rStmt, 4))
                    if blobLen > 0 {
                        let data = Data(bytes: blobPtr, count: blobLen)
                        if let extracted = extractFallbackContentFromArchive(data, excludingTitle: title) {
                            content = extracted
                        }
                    }
                }

                if !content.isEmpty {
                    legacyReplies.append(LegacyReply(
                        legacyId: id,
                        legacyGroupId: groupId,
                        title: title,
                        content: content
                    ))
                }
            }
        }
        sqlite3_finalize(rStmt)

        var groupIdMap: [Int: String] = [:]
        var groupsImported = 0
        var phrasesImported = 0
        var phrasesSkipped = 0

        for (index, lg) in legacyGroups.enumerated() {
            let existing = store.groups.first(where: { $0.name == lg.name })
            if let existing {
                groupIdMap[lg.legacyId] = existing.id
            } else {
                let hex = PhraseGroup.paletteHexes[index % PhraseGroup.paletteHexes.count]
                let created = store.addGroup(name: lg.name, colorHex: hex)
                groupIdMap[lg.legacyId] = created.id
                groupsImported += 1
            }
        }

        if store.groups.isEmpty {
            store.ensureDefaultGroupIfNeeded()
        }

        for lr in legacyReplies {
            guard let mappedGroupId = groupIdMap[lr.legacyGroupId] ?? store.groups.first?.id else { continue }
            if store.hasPhrase(groupId: mappedGroupId, title: lr.title, content: lr.content) {
                phrasesSkipped += 1
                continue
            }
            if store.addPhrase(groupId: mappedGroupId, title: lr.title, content: lr.content) != nil {
                phrasesImported += 1
            }
        }

        let msg = "已从 iPhrasePasteTest 导入 \(groupsImported) 个分组、\(phrasesImported) 条短语" +
            (phrasesSkipped > 0 ? "（跳过 \(phrasesSkipped) 条已存在）" : "")
        return IPhraseImportSummary(
            sourceFound: true,
            groupsImported: groupsImported,
            phrasesImported: phrasesImported,
            phrasesSkipped: phrasesSkipped,
            message: msg
        )
    }

    /// 兜底：若 SQLite content 列为空，从 NSKeyedArchiver bplist00 中提取正文字符串
    private static func extractFallbackContentFromArchive(_ data: Data, excludingTitle title: String) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let objects = plist["$objects"] as? [Any] else {
            return nil
        }
        let strings = objects.compactMap { $0 as? String }.filter { str in
            !str.isEmpty &&
            str != "$null" &&
            str != "ReplyModel" &&
            str != "NSObject" &&
            str != title
        }
        return strings.max(by: { $0.count < $1.count })
    }
}
