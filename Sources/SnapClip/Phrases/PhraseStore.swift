import Foundation
import SQLite3

/// 快捷短语动态模板变量展开器（零心智负担：未包含 {变量} 时 O(1) 原样返回）
enum PhraseTemplateExpander {
    static let supportedTokens = ["{clipboard}", "{date}", "{time}", "{datetime}", "{weekday}"]

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    private static let weekdayNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]

    static func containsDynamicVariables(_ text: String) -> Bool {
        guard text.contains("{") else { return false }
        return supportedTokens.contains(where: { text.contains($0) })
    }

    static func expand(_ template: String, clipboardText: String?, now: Date = Date()) -> String {
        guard template.contains("{") else { return template }
        var result = template
        if result.contains("{clipboard}") {
            result = result.replacingOccurrences(of: "{clipboard}", with: clipboardText ?? "")
        }
        if result.contains("{datetime}") {
            result = result.replacingOccurrences(of: "{datetime}", with: dateTimeFormatter.string(from: now))
        }
        if result.contains("{date}") {
            result = result.replacingOccurrences(of: "{date}", with: dateFormatter.string(from: now))
        }
        if result.contains("{time}") {
            result = result.replacingOccurrences(of: "{time}", with: timeFormatter.string(from: now))
        }
        if result.contains("{weekday}") {
            let weekdayIdx = Calendar.current.component(.weekday, from: now) - 1
            let name = (weekdayIdx >= 0 && weekdayIdx < weekdayNames.count) ? weekdayNames[weekdayIdx] : ""
            result = result.replacingOccurrences(of: "{weekday}", with: name)
        }
        return result
    }
}

final class PhraseStore: ObservableObject {
    static let shared = PhraseStore()

    @Published private(set) var groups: [PhraseGroup] = []
    @Published private(set) var items: [PhraseItem] = []

    var onShortcutsDidChange: (() -> Void)?

    private let store: SQLiteStore

    init(store: SQLiteStore = .shared) {
        self.store = store
        reloadFromDatabase()
    }

    func reloadFromDatabase() {
        let result: ([PhraseGroup], [PhraseItem]) = store.sync { db in
            var loadedGroups: [PhraseGroup] = []
            var gStmt: OpaquePointer?
            let gSQL = "SELECT id, name, color_hex, sort_order, created_at FROM phrase_groups ORDER BY sort_order ASC, created_at ASC;"
            if sqlite3_prepare_v2(db, gSQL, -1, &gStmt, nil) == SQLITE_OK {
                while sqlite3_step(gStmt) == SQLITE_ROW {
                    loadedGroups.append(PhraseGroup(
                        id: SQLiteStore.columnText(gStmt, index: 0),
                        name: SQLiteStore.columnText(gStmt, index: 1),
                        colorHex: SQLiteStore.columnText(gStmt, index: 2),
                        sortOrder: Int(sqlite3_column_int(gStmt, 3)),
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(gStmt, 4))
                    ))
                }
            }
            sqlite3_finalize(gStmt)

            var loadedItems: [PhraseItem] = []
            var iStmt: OpaquePointer?
            let iSQL = "SELECT id, group_id, title, content, sort_order, created_at, updated_at, shortcut_json FROM phrase_items ORDER BY sort_order ASC, created_at ASC;"
            if sqlite3_prepare_v2(db, iSQL, -1, &iStmt, nil) == SQLITE_OK {
                while sqlite3_step(iStmt) == SQLITE_ROW {
                    let shortcutJSON = SQLiteStore.columnOptionalText(iStmt, index: 7)
                    let shortcut = shortcutJSON.flatMap { Self.decodeShortcut($0) }
                    loadedItems.append(PhraseItem(
                        id: SQLiteStore.columnText(iStmt, index: 0),
                        groupId: SQLiteStore.columnText(iStmt, index: 1),
                        title: SQLiteStore.columnText(iStmt, index: 2),
                        content: SQLiteStore.columnText(iStmt, index: 3),
                        sortOrder: Int(sqlite3_column_int(iStmt, 4)),
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(iStmt, 5)),
                        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(iStmt, 6)),
                        shortcut: shortcut
                    ))
                }
            }
            sqlite3_finalize(iStmt)
            return (loadedGroups, loadedItems)
        } ?? ([], [])

        if Thread.isMainThread {
            self.groups = result.0
            self.items = result.1
        } else {
            DispatchQueue.main.async {
                self.groups = result.0
                self.items = result.1
            }
        }
    }

    func ensureDefaultGroupIfNeeded() {
        if groups.isEmpty {
            _ = addGroup(name: "常用", colorHex: PhraseGroup.paletteHexes[0])
        }
    }

    func filteredItems(groupId: String?, query: String) -> [PhraseItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmed.isEmpty {
            return items.filter {
                $0.title.lowercased().contains(trimmed) || $0.content.lowercased().contains(trimmed)
            }
        }
        guard let groupId else { return items }
        return items.filter { $0.groupId == groupId }
    }

    func groupName(for groupId: String) -> String {
        groups.first(where: { $0.id == groupId })?.name ?? ""
    }

    func groupColorHex(for groupId: String) -> String {
        groups.first(where: { $0.id == groupId })?.colorHex ?? PhraseGroup.paletteHexes[2]
    }

    /// 查找当前已占用该快捷键的其他短语（用于编辑弹窗内即时提示）
    func phraseUsingShortcut(_ spec: ShortcutSpec, excludingId: String? = nil) -> PhraseItem? {
        items.first { $0.shortcut == spec && $0.id != excludingId }
    }

    // MARK: - Group CRUD

    @discardableResult
    func addGroup(name: String, colorHex: String? = nil) -> PhraseGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "新分组" : trimmed
        let id = UUID().uuidString
        let nextOrder = (groups.map(\.sortOrder).max() ?? -1) + 1
        let hex = colorHex ?? PhraseGroup.paletteHexes[groups.count % PhraseGroup.paletteHexes.count]
        let now = Date()

        _ = store.sync { db in
            var stmt: OpaquePointer?
            let sql = "INSERT INTO phrase_groups (id, name, color_hex, sort_order, created_at) VALUES (?, ?, ?, ?, ?);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: id)
                SQLiteStore.bindText(stmt, index: 2, value: finalName)
                SQLiteStore.bindText(stmt, index: 3, value: hex)
                sqlite3_bind_int(stmt, 4, Int32(nextOrder))
                sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
        return PhraseGroup(id: id, name: finalName, colorHex: hex, sortOrder: nextOrder, createdAt: now)
    }

    func updateGroup(id: String, name: String, colorHex: String) {
        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalName.isEmpty else { return }
        _ = store.sync { db in
            var stmt: OpaquePointer?
            let sql = "UPDATE phrase_groups SET name = ?, color_hex = ? WHERE id = ?;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: finalName)
                SQLiteStore.bindText(stmt, index: 2, value: colorHex)
                SQLiteStore.bindText(stmt, index: 3, value: id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
    }

    func deleteGroup(id: String) {
        _ = store.sync { db in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM phrase_groups WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
        ensureDefaultGroupIfNeeded()
        onShortcutsDidChange?()
    }

    func findOrCreateGroup(name: String, preferredColorHex: String? = nil) -> PhraseGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = groups.first(where: { $0.name == trimmed }) {
            return existing
        }
        return addGroup(name: trimmed, colorHex: preferredColorHex)
    }

    // MARK: - Phrase CRUD

    private func resolveValidGroupId(_ requestedGroupId: String) -> String {
        if groups.contains(where: { $0.id == requestedGroupId }) {
            return requestedGroupId
        }
        ensureDefaultGroupIfNeeded()
        return groups.first?.id ?? addGroup(name: "常用", colorHex: PhraseGroup.paletteHexes[0]).id
    }

    private static func encodeShortcut(_ spec: ShortcutSpec?) -> String? {
        guard let spec, let data = try? JSONEncoder().encode(spec) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeShortcut(_ json: String) -> ShortcutSpec? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ShortcutSpec.self, from: data)
    }

    @discardableResult
    func addPhrase(groupId: String, title: String, content: String, shortcut: ShortcutSpec? = nil) -> PhraseItem? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let safeGroupId = resolveValidGroupId(groupId)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID().uuidString
        let nextOrder = (items.filter { $0.groupId == safeGroupId }.map(\.sortOrder).max() ?? -1) + 1
        let now = Date()
        let encodedShortcut = Self.encodeShortcut(shortcut)

        let inserted: Bool = store.sync { db in
            // 保证全局唯一性：同一快捷键自动从旧短语解绑转移给新短语
            if let shortcut {
                clearDuplicateShortcutLocked(db: db, matching: shortcut, excludingId: id)
            }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO phrase_items (id, group_id, title, content, sort_order, created_at, updated_at, shortcut_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var ok = false
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: id)
                SQLiteStore.bindText(stmt, index: 2, value: safeGroupId)
                SQLiteStore.bindText(stmt, index: 3, value: trimmedTitle)
                SQLiteStore.bindText(stmt, index: 4, value: content)
                sqlite3_bind_int(stmt, 5, Int32(nextOrder))
                sqlite3_bind_double(stmt, 6, now.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 7, now.timeIntervalSince1970)
                SQLiteStore.bindText(stmt, index: 8, value: encodedShortcut)
                ok = (sqlite3_step(stmt) == SQLITE_DONE)
            }
            sqlite3_finalize(stmt)
            return ok
        } ?? false

        guard inserted else { return nil }
        reloadFromDatabase()
        if shortcut != nil {
            onShortcutsDidChange?()
        }
        return PhraseItem(id: id, groupId: safeGroupId, title: trimmedTitle, content: content, sortOrder: nextOrder, createdAt: now, updatedAt: now, shortcut: shortcut)
    }

    func updatePhrase(id: String, groupId: String, title: String, content: String, shortcut: ShortcutSpec? = nil) {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let safeGroupId = resolveValidGroupId(groupId)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date().timeIntervalSince1970
        let encodedShortcut = Self.encodeShortcut(shortcut)
        _ = store.sync { db in
            if let shortcut {
                clearDuplicateShortcutLocked(db: db, matching: shortcut, excludingId: id)
            }
            var stmt: OpaquePointer?
            let sql = "UPDATE phrase_items SET group_id = ?, title = ?, content = ?, updated_at = ?, shortcut_json = ? WHERE id = ?;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: safeGroupId)
                SQLiteStore.bindText(stmt, index: 2, value: trimmedTitle)
                SQLiteStore.bindText(stmt, index: 3, value: content)
                sqlite3_bind_double(stmt, 4, now)
                SQLiteStore.bindText(stmt, index: 5, value: encodedShortcut)
                SQLiteStore.bindText(stmt, index: 6, value: id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
        onShortcutsDidChange?()
    }

    func updatePhraseShortcut(id: String, shortcut: ShortcutSpec?) {
        let now = Date().timeIntervalSince1970
        let encodedShortcut = Self.encodeShortcut(shortcut)
        _ = store.sync { db in
            if let shortcut {
                clearDuplicateShortcutLocked(db: db, matching: shortcut, excludingId: id)
            }
            var stmt: OpaquePointer?
            let sql = "UPDATE phrase_items SET shortcut_json = ?, updated_at = ? WHERE id = ?;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: encodedShortcut)
                sqlite3_bind_double(stmt, 2, now)
                SQLiteStore.bindText(stmt, index: 3, value: id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
        onShortcutsDidChange?()
    }

    private func clearDuplicateShortcutLocked(db: OpaquePointer, matching spec: ShortcutSpec, excludingId: String) {
        var idsToClear: [String] = []
        var qStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, shortcut_json FROM phrase_items WHERE shortcut_json IS NOT NULL AND id != ?;", -1, &qStmt, nil) == SQLITE_OK {
            SQLiteStore.bindText(qStmt, index: 1, value: excludingId)
            while sqlite3_step(qStmt) == SQLITE_ROW {
                let rowId = SQLiteStore.columnText(qStmt, index: 0)
                if let json = SQLiteStore.columnOptionalText(qStmt, index: 1),
                   Self.decodeShortcut(json) == spec {
                    idsToClear.append(rowId)
                }
            }
        }
        sqlite3_finalize(qStmt)

        for cid in idsToClear {
            var uStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE phrase_items SET shortcut_json = NULL WHERE id = ?;", -1, &uStmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(uStmt, index: 1, value: cid)
                sqlite3_step(uStmt)
            }
            sqlite3_finalize(uStmt)
        }
    }

    func deletePhrase(id: String) {
        let hadShortcut = items.first(where: { $0.id == id })?.shortcut != nil
        _ = store.sync { db in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM phrase_items WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                SQLiteStore.bindText(stmt, index: 1, value: id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
        if hadShortcut {
            onShortcutsDidChange?()
        }
    }

    func movePhrase(inGroup groupId: String, fromOffsets: IndexSet, toOffset: Int) {
        var groupItems = items.filter { $0.groupId == groupId }
        groupItems.move(fromOffsets: fromOffsets, toOffset: toOffset)
        persistGroupOrder(groupItems)
    }

    func movePhrase(id: String, direction: Int) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        var groupItems = items.filter { $0.groupId == item.groupId }
        guard let currentIndex = groupItems.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = currentIndex + direction
        guard targetIndex >= 0 && targetIndex < groupItems.count else { return }
        groupItems.swapAt(currentIndex, targetIndex)
        persistGroupOrder(groupItems)
    }

    /// 拖拽实时排序：把 draggedId 移动到同分组 targetId 所在位置并持久化到 SQLite
    func reorderPhrase(draggedId: String, targetId: String) {
        guard draggedId != targetId,
              let dragged = items.first(where: { $0.id == draggedId }),
              let target = items.first(where: { $0.id == targetId }),
              dragged.groupId == target.groupId else { return }

        var groupItems = items.filter { $0.groupId == dragged.groupId }
        guard let fromIndex = groupItems.firstIndex(where: { $0.id == draggedId }),
              let toIndex = groupItems.firstIndex(where: { $0.id == targetId }),
              fromIndex != toIndex else { return }

        let moved = groupItems.remove(at: fromIndex)
        groupItems.insert(moved, at: toIndex)
        persistGroupOrder(groupItems)
    }

    private func persistGroupOrder(_ groupItems: [PhraseItem]) {
        _ = store.sync { db in
            for (idx, entry) in groupItems.enumerated() {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE phrase_items SET sort_order = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, Int32(idx))
                    SQLiteStore.bindText(stmt, index: 2, value: entry.id)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
        }
        reloadFromDatabase()
    }

    func hasPhrase(groupId: String, title: String, content: String) -> Bool {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.contains {
            $0.groupId == groupId &&
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedTitle &&
            $0.content == content
        }
    }

    // MARK: - JSON Backup & Restore

    func exportBackupJSON() -> Data? {
        let payload = PhraseBackupPayload(
            version: 1,
            exportedAt: Date(),
            groups: groups,
            items: items
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(payload)
    }

    @discardableResult
    func importBackupJSON(_ data: Data) -> (groupsAdded: Int, phrasesAdded: Int)? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(PhraseBackupPayload.self, from: data) else {
            return nil
        }

        var oldToNewGroupId: [String: String] = [:]
        var groupsAdded = 0
        var phrasesAdded = 0

        for g in payload.groups {
            if let existing = groups.first(where: { $0.name == g.name }) {
                oldToNewGroupId[g.id] = existing.id
            } else {
                let created = addGroup(name: g.name, colorHex: g.colorHex)
                oldToNewGroupId[g.id] = created.id
                groupsAdded += 1
            }
        }

        for item in payload.items {
            guard let mappedGroupId = oldToNewGroupId[item.groupId] ?? groups.first?.id else { continue }
            if !hasPhrase(groupId: mappedGroupId, title: item.title, content: item.content) {
                if addPhrase(groupId: mappedGroupId, title: item.title, content: item.content, shortcut: item.shortcut) != nil {
                    phrasesAdded += 1
                }
            }
        }

        return (groupsAdded, phrasesAdded)
    }
}
