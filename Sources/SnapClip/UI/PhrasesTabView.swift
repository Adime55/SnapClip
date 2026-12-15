import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PhrasesTabView: View {
    @ObservedObject var viewModel: PanelViewModel
    @ObservedObject private var store = PhraseStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var hotkeys = HotkeyManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var groupNamespace

    let onPaste: (PhraseItem) -> Void
    let onCopy: (PhraseItem) -> Void

    @State private var draggingPhraseId: String? = nil
    @State private var lastTappedPhraseId: String? = nil
    @State private var lastTappedPhraseTime: TimeInterval = 0
    @FocusState private var isQuickAddFieldFocused: Bool

    private var filtered: [PhraseItem] {
        store.filteredItems(groupId: viewModel.selectedPhraseGroupId, query: viewModel.searchText)
    }

    private var currentGroupName: String {
        if let id = viewModel.selectedPhraseGroupId {
            let name = store.groupName(for: id)
            if !name.isEmpty { return name }
        }
        return store.groups.first?.name ?? "常用"
    }

    var body: some View {
        VStack(spacing: 0) {
            groupBar
            quickAddBar

            if filtered.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                PhraseRowView(
                                    item: item,
                                    index: index,
                                    isSelected: viewModel.selectedIndex == index,
                                    isDragging: draggingPhraseId == item.id,
                                    shortcutStatus: hotkeys.phraseShortcutStatuses[item.id],
                                    groupBadgeName: viewModel.searchText.isEmpty ? nil : store.groupName(for: item.groupId),
                                    canReorder: viewModel.searchText.isEmpty,
                                    onTapRow: { handleRowClick(item: item, index: index) },
                                    onPaste: { onPaste(item) },
                                    onCopy: { onCopy(item) },
                                    onPreview: { viewModel.previewPhrase = item },
                                    onEdit: { viewModel.openEditPhraseEditor(item) },
                                    onClearShortcut: { store.updatePhraseShortcut(id: item.id, shortcut: nil) },
                                    onMoveUp: { store.movePhrase(id: item.id, direction: -1) },
                                    onMoveDown: { store.movePhrase(id: item.id, direction: 1) },
                                    onDelete: { store.deletePhrase(id: item.id) }
                                )
                                .id(item.id)
                                .onDrag {
                                    guard viewModel.searchText.isEmpty else { return NSItemProvider() }
                                    draggingPhraseId = item.id
                                    return NSItemProvider(object: item.id as NSString)
                                }
                                .onDrop(
                                    of: [UTType.plainText],
                                    delegate: PhraseReorderDropDelegate(
                                        targetItem: item,
                                        canReorder: viewModel.searchText.isEmpty,
                                        draggingId: $draggingPhraseId,
                                        onReorder: { sourceId, targetId in
                                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                                store.reorderPhrase(draggedId: sourceId, targetId: targetId)
                                            }
                                        }
                                    )
                                )
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: viewModel.selectedIndex) { _, nextIdx in
                        if nextIdx >= 0 && nextIdx < filtered.count {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(filtered[nextIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            viewModel.ensureValidSelectedGroup()
        }
        .onChange(of: isQuickAddFieldFocused) { _, focused in
            viewModel.isQuickAddFocused = focused
        }
        .onChange(of: viewModel.quickAddFocusTrigger) { _, _ in
            isQuickAddFieldFocused = true
        }
        .onChange(of: viewModel.quickAddBlurTrigger) { _, _ in
            isQuickAddFieldFocused = false
        }
        .onChange(of: viewModel.quickAddSubmitTrigger) { _, _ in
            submitQuickAdd()
        }
    }

    /// 零弹窗极速快添栏：打字/粘贴后回车秒存当前分组，或一键直接把剪贴板文字存入
    private var quickAddBar: some View {
        let trimmed = viewModel.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Image(systemName: isQuickAddFieldFocused ? "plus.circle.fill" : "plus.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isQuickAddFieldFocused ? LiquidGlass.accentBottom : LiquidGlass.inkSecondary(colorScheme).opacity(0.8))

            TextField("快速添加短语到「\(currentGroupName)」… 回车直存", text: $viewModel.quickAddText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                .focused($isQuickAddFieldFocused)
                .onSubmit {
                    submitQuickAdd()
                }

            if !trimmed.isEmpty {
                Button {
                    submitQuickAdd()
                } label: {
                    HStack(spacing: 3) {
                        Text("存入")
                            .font(.system(size: 11, weight: .semibold))
                        Text("⏎")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(LiquidGlassActiveCapsule(glowRadius: 5))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .glassTooltip("直接存入当前分组", shortcut: "⏎")

                Button {
                    let draft = viewModel.quickAddText
                    viewModel.quickAddText = ""
                    isQuickAddFieldFocused = false
                    viewModel.openNewPhraseEditor(prefillContent: draft)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                        .frame(width: 22, height: 22)
                        .background(LiquidGlass.codeChipFill(colorScheme), in: Circle())
                }
                .buttonStyle(.plain)
                .glassTooltip("展开完整编辑框（可设标签、多行与专属快捷键）", shortcut: "⌘⏎")
            } else {
                Button {
                    quickSaveFromClipboard()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 10, weight: .semibold))
                        Text("剪贴板直存")
                            .font(.system(size: 11, weight: .medium))
                            .fixedSize()
                    }
                    .foregroundStyle(LiquidGlass.accentBottom)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(
                        LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.20 : 0.10),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.34 : 0.20), lineWidth: 0.65)
                    )
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .glassTooltip("一键将当前系统剪贴板文字存入「\(currentGroupName)」")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 31)
        .background(LiquidGlass.inputFieldFill(colorScheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    isQuickAddFieldFocused
                        ? LiquidGlass.accentGlow.opacity(0.62)
                        : LiquidGlass.hairline(colorScheme),
                    lineWidth: isQuickAddFieldFocused ? 1.05 : 0.7
                )
        )
        .shadow(
            color: isQuickAddFieldFocused
                ? LiquidGlass.accentGlow.opacity(0.12)
                : Color.clear,
            radius: 6,
            y: 1
        )
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 5)
    }

    private func submitQuickAdd() {
        let raw = viewModel.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        quickAddContent(raw)
        viewModel.quickAddText = ""
    }

    private func quickSaveFromClipboard() {
        let raw = (NSPasteboard.general.string(forType: .string) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            viewModel.showToast("当前剪贴板里没有可保存的文字")
            return
        }
        quickAddContent(raw)
    }

    private func quickAddContent(_ content: String) {
        viewModel.ensureValidSelectedGroup()
        let targetGroupId = viewModel.selectedPhraseGroupId ?? store.groups.first?.id ?? ""
        let groupName = store.groupName(for: targetGroupId)

        // 若当前分组已存在一模一样的短语，直接滚动高亮并提示，防止手快连点重复入库
        let existingInGroup = store.items.filter { $0.groupId == targetGroupId }
        if let dupIdx = existingInGroup.firstIndex(where: { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) == content }) {
            viewModel.searchText = ""
            viewModel.selectedIndex = dupIdx
            viewModel.showToast("「\(groupName)」里已有这条短语")
            return
        }

        if store.addPhrase(groupId: targetGroupId, title: "", content: content) != nil {
            viewModel.searchText = ""
            let updated = store.filteredItems(groupId: targetGroupId, query: "")
            viewModel.selectedIndex = max(0, updated.count - 1)
            SoundEffectPlayer.shared.play(.copy)
            viewModel.showToast("已快速存入「\(groupName)」")
        }
    }

    private var groupBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(store.groups) { group in
                        let isSelected = viewModel.selectedPhraseGroupId == group.id && viewModel.searchText.isEmpty
                        Button {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                                viewModel.selectedPhraseGroupId = group.id
                            }
                            viewModel.selectedIndex = 0
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(isSelected ? Color.white.opacity(0.95) : group.color.opacity(0.85))
                                    .frame(width: 6, height: 6)
                                Text(group.name)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                    .fixedSize()
                            }
                            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.76))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background {
                                if isSelected {
                                    LiquidGlassActiveCapsule(glowRadius: 8)
                                        .matchedGeometryEffect(id: "phraseGroupPill", in: groupNamespace)
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            if hovering && settings.hoverSwitchCategory && viewModel.searchText.isEmpty && viewModel.selectedPhraseGroupId != group.id {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    viewModel.selectedPhraseGroupId = group.id
                                }
                                viewModel.selectedIndex = 0
                            }
                        }
                    }
                }
                .padding(2.5)
                .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                .padding(.vertical, 5)
                .padding(.horizontal, 2)
            }

            HStack(spacing: 2) {
                AppleGlassIconButton(systemImage: "square.and.pencil", help: "完整编辑新建（可设标签/多行/直填快捷键，⇧⌘N）", size: 26) {
                    let draft = viewModel.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
                    viewModel.quickAddText = ""
                    isQuickAddFieldFocused = false
                    viewModel.openNewPhraseEditor(prefillContent: draft.isEmpty ? nil : draft)
                }
                AppleGlassIconButton(systemImage: "folder.badge.gearshape", help: "管理短语分组", size: 26) {
                    viewModel.previewItem = nil
                    viewModel.previewPhrase = nil
                    viewModel.showPhraseEditor = false
                    viewModel.showGroupManager = true
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 1)
    }

    private func handleRowClick(item: PhraseItem, index: Int) {
        viewModel.selectedIndex = index
        if settings.pasteClickMode == .singleOrDouble {
            onPaste(item)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if lastTappedPhraseId == item.id && (now - lastTappedPhraseTime) < 0.45 {
            lastTappedPhraseId = nil
            lastTappedPhraseTime = 0
            onPaste(item)
        } else {
            lastTappedPhraseId = item.id
            lastTappedPhraseTime = now
        }
    }

    private var emptyState: some View {
        VStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(LiquidGlass.capsuleTrack(colorScheme))
                    .frame(width: 48, height: 48)
                Image(systemName: "text.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            Text(viewModel.searchText.isEmpty ? "当前分组还没有短语" : "未找到匹配的快捷短语")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if viewModel.searchText.isEmpty {
                LiquidGlassPrimaryButton(title: "去上方快速添加", systemImage: "plus", compact: true) {
                    isQuickAddFieldFocused = true
                }
            } else {
                let candidate = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    LiquidGlassPrimaryButton(title: "直接存为「\(currentGroupName)」短语", systemImage: "plus.circle.fill", compact: true) {
                        quickAddContent(candidate)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 独立隔离的短语行视图：克制通透的液态玻璃质感 + 零延迟双击直接填入
private struct PhraseRowView: View {
    let item: PhraseItem
    let index: Int
    let isSelected: Bool
    var isDragging: Bool = false
    let shortcutStatus: HotkeyStatus?
    let groupBadgeName: String?
    let canReorder: Bool

    let onTapRow: () -> Void
    let onPaste: () -> Void
    let onCopy: () -> Void
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onClearShortcut: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isPasteHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            // 左侧圆形液态直粘按钮：常态微紫柔光圆，悬停发光液态玻璃球
            Button(action: onPaste) {
                ZStack {
                    if isPasteHovered {
                        LiquidGlassActiveCapsule(glowRadius: 6)
                            .frame(width: 24, height: 24)
                    } else {
                        Circle()
                            .fill(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .frame(width: 24, height: 24)
                    }
                    Image(systemName: "arrow.uturn.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isPasteHovered ? Color.white : LiquidGlass.accentBottom)
                }
            }
            .buttonStyle(.plain)
            .onHover { isPasteHovered = $0 }
            .glassTooltip("直接将此短语填入原输入框")

            RowMiniActionButton(systemImage: "doc.on.doc", tint: .secondary, help: "仅复制到剪贴板", action: onCopy)

            HStack(spacing: 7) {
                let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanTitle.isEmpty {
                    Text(cleanTitle)
                        .font(LiquidGlassType.badge)
                        .foregroundStyle(colorScheme == .dark ? LiquidGlass.accentTop : LiquidGlass.accentBottom)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3)
                        .background(
                            LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: Capsule()
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Text(item.singleLinePreview)
                    .font(LiquidGlassType.body)
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if PhraseTemplateExpander.containsDynamicVariables(item.content) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LiquidGlass.accentBottom.opacity(0.85))
                        .help("包含动态变量（填入时自动替换剪贴板 / 日期 / 时间）")
                }
            }

            if let shortcut = item.shortcut {
                let isConflict = (shortcutStatus?.isHealthy == false)
                HStack(spacing: 3) {
                    if isConflict {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5, height: 5)
                    }
                    Text(shortcut.displayString)
                        .font(LiquidGlassType.keycap)
                        .foregroundStyle(isConflict ? Color.orange : LiquidGlass.inkSecondary(colorScheme))
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    isConflict ? Color.orange.opacity(0.12) : LiquidGlass.codeChipFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .stroke(isConflict ? Color.orange.opacity(0.32) : LiquidGlass.hairline(colorScheme), lineWidth: 0.6)
                )
                .fixedSize()
                .help(isConflict ? "此快捷键当前与其他应用或核心热键冲突，请点编辑更换" : "全局直填快捷键：在任意输入框按 \(shortcut.displayString) 直接填入")
            }

            if let groupBadgeName, !groupBadgeName.isEmpty {
                Text(groupBadgeName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                    .fixedSize()
            }

            if isHovered {
                HStack(spacing: 1) {
                    if item.content.count > 26 || item.content.contains("\n") {
                        RowMiniActionButton(systemImage: "eye", tint: .secondary, help: "查看全文 (空格)", action: onPreview)
                    }
                    RowMiniActionButton(systemImage: "pencil", tint: .secondary, help: "编辑短语 (⌘E)", action: onEdit)
                }
                .fixedSize()
            } else {
                Text("\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 18, alignment: .trailing)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(rowBackground)
                .shadow(
                    color: isSelected
                        ? LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.12)
                        : (isHovered ? Color.black.opacity(colorScheme == .dark ? 0.14 : 0.04) : .clear),
                    radius: isSelected ? 8 : 4,
                    y: isSelected ? 2 : 1
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected
                        ? LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.48 : 0.34)
                        : (isHovered ? LiquidGlass.hairline(colorScheme) : Color.clear),
                    lineWidth: isSelected ? 0.9 : 0.6
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(isDragging ? 0.45 : 1.0)
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onTapRow)
        .liquidGlassContextMenu {
            makeContextMenuEntries()
        }
    }

    private func makeContextMenuEntries() -> [GlassMenuEntry] {
        var entries: [GlassMenuEntry] = [
            .item(id: "paste", title: "直接填入", systemImage: "arrow.uturn.left.circle.fill", role: .accent, action: onPaste),
            .item(id: "copy", title: "仅复制", systemImage: "doc.on.doc", action: onCopy),
            .item(id: "preview", title: "预览全文", systemImage: "eye", action: onPreview),
            .divider(id: "d1"),
            .item(id: "edit", title: "编辑短语 / 设置直填快捷键…", systemImage: "pencil", action: onEdit)
        ]

        if item.shortcut != nil {
            entries.append(.item(id: "clearShortcut", title: "清除直填快捷键", systemImage: "xmark.circle", action: onClearShortcut))
        }
        if canReorder {
            entries.append(.item(id: "moveUp", title: "上移一位", systemImage: "arrow.up", action: onMoveUp))
            entries.append(.item(id: "moveDown", title: "下移一位", systemImage: "arrow.down", action: onMoveDown))
        }

        entries.append(.divider(id: "d2"))
        entries.append(.item(id: "delete", title: "删除短语", systemImage: "trash", role: .destructive, action: onDelete))
        return entries
    }

    private var rowBackground: Color {
        if isSelected {
            return LiquidGlass.elevatedRowFill(colorScheme)
        }
        if isHovered {
            return LiquidGlass.hoverRowFill(colorScheme)
        }
        return Color.clear
    }
}

/// 快捷短语全文预览浮层（空格键快速检视长 Prompt / 多行模板）
struct PhrasePreviewOverlay: View {
    let item: PhraseItem
    let groupName: String
    let onPaste: () -> Void
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.42 : 0.22)
                .onTapGesture { onClose() }

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTitle.isEmpty {
                        Text(cleanTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(LiquidGlassActiveCapsule(glowRadius: 5))
                            .fixedSize()
                    }
                    if !groupName.isEmpty {
                        Text(groupName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                            .fixedSize()
                    }
                    Spacer()
                    AppleGlassIconButton(systemImage: "xmark", help: "关闭 (Esc)", size: 25, action: onClose)
                }

                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)

                LiquidGlassTextView(
                    text: .constant(item.content),
                    isEditable: false,
                    lineSpacing: LiquidGlassType.readerLineSpacing
                )
                .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    Text("共 \(item.content.count) 字")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    LiquidGlassSecondaryButton(title: "编辑", systemImage: "pencil", compact: true, action: onEdit)
                    LiquidGlassSecondaryButton(title: "复制", systemImage: "doc.on.doc", compact: true, action: onCopy)
                    LiquidGlassPrimaryButton(title: "直接填入", systemImage: "arrow.uturn.left", compact: true, action: onPaste)
                }
            }
            .padding(16)
            .frame(maxWidth: 444, maxHeight: 336)
            .background(LiquidGlass.modalSurface(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 24, y: 10)
            .padding(14)
        }
    }
}

/// 100% Apple Liquid Glass 新建 / 编辑快捷短语内嵌浮层弹窗
struct PhraseEditorModal: View {
    @ObservedObject private var store = PhraseStore.shared
    @ObservedObject private var recorderSession = ShortcutRecorderSession.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var modalGroupNS

    let existingItem: PhraseItem?
    let saveTrigger: Int
    let onSaved: (String) -> Void
    let onDismiss: () -> Void

    @State private var groupId: String
    @State private var title: String
    @State private var content: String
    @State private var shortcut: ShortcutSpec?
    @State private var isContentEditorFocused = false
    @FocusState private var isTitleFocused: Bool

    init(
        existingItem: PhraseItem?,
        defaultGroupId: String,
        prefillTitle: String? = nil,
        prefillContent: String? = nil,
        saveTrigger: Int = 0,
        onSaved: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.existingItem = existingItem
        self.saveTrigger = saveTrigger
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        self._groupId = State(initialValue: existingItem?.groupId ?? defaultGroupId)
        self._title = State(initialValue: existingItem?.title ?? prefillTitle ?? "")
        self._content = State(initialValue: existingItem?.content ?? prefillContent ?? "")
        self._shortcut = State(initialValue: existingItem?.shortcut)
    }

    private var isReservedSystemShortcut: Bool {
        guard let shortcut else { return false }
        return HotkeyManager.isReservedSystemShortcut(shortcut)
    }

    private var globalShortcutConflict: HotkeyKind? {
        guard let shortcut else { return nil }
        return HotkeyManager.shared.globalConflictKind(for: shortcut)
    }

    private var duplicatePhraseOwner: PhraseItem? {
        guard let shortcut else { return nil }
        return store.phraseUsingShortcut(shortcut, excludingId: existingItem?.id)
    }

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isReservedSystemShortcut
            && globalShortcutConflict == nil
    }

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.44 : 0.22)
                .onTapGesture { onDismiss() }

            VStack(alignment: .leading, spacing: 11) {
                // 顶栏标题 + 关闭按钮
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .frame(width: 26, height: 26)
                        Image(systemName: existingItem == nil ? "plus.bubble.fill" : "pencil")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LiquidGlass.accentBottom)
                    }
                    Text(existingItem == nil ? "新建快捷短语" : "编辑快捷短语")
                        .font(.system(size: 14.5, weight: .semibold))
                    Spacer()
                    AppleGlassIconButton(systemImage: "xmark", help: "取消 (Esc)", size: 25, action: onDismiss)
                }

                // 分组胶囊选择器（替代传统蓝色下拉 Picker）
                HStack(spacing: 8) {
                    Text("分组")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .leading)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 3) {
                            ForEach(store.groups) { g in
                                let active = groupId == g.id
                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                                        groupId = g.id
                                    }
                                } label: {
                                    HStack(spacing: 4.5) {
                                        Circle()
                                            .fill(active ? Color.white.opacity(0.95) : g.color)
                                            .frame(width: 6, height: 6)
                                        Text(g.name)
                                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                            .fixedSize()
                                    }
                                    .foregroundStyle(active ? Color.white : Color.primary.opacity(0.8))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background {
                                        if active {
                                            LiquidGlassActiveCapsule(glowRadius: 6)
                                                .matchedGeometryEffect(id: "editorGroupPill", in: modalGroupNS)
                                        }
                                    }
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2.5)
                        .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                        .padding(.vertical, 1)
                    }
                }

                // 标签 + 直填快捷键同一行紧凑排布
                HStack(spacing: 8) {
                    Text("标签")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .leading)

                    TextField("选填，如「常用邮箱」", text: $title)
                        .textFieldStyle(.plain)
                        .font(LiquidGlassType.body)
                        .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                        .focused($isTitleFocused)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .liquidGlassField(cornerRadius: 10, isFocused: isTitleFocused, useReadingSurface: true)

                    Text("热键")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    ShortcutRecorderView(
                        shortcut: shortcut,
                        allowClear: true,
                        compact: true,
                        emptyLabel: "直填快捷键"
                    ) { spec in
                        shortcut = spec
                    }
                }

                if isReservedSystemShortcut {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Text("⌘V / ⌘C / ⌘Q 等系统保留编辑键不可占用，请改用 ⌥ / ⌃ / ⌘⇧ 组合")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                    .padding(.leading, 42)
                } else if let conflictKind = globalShortcutConflict {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Text("与核心快捷键「\(conflictKind.title)」冲突，请换一组快捷键")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                    .padding(.leading, 42)
                } else if let owner = duplicatePhraseOwner {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5))
                            .foregroundStyle(LiquidGlass.accentBottom)
                        Text("保存后将自动把该快捷键从「\(owner.displayTitle)」转移到此短语")
                            .font(.system(size: 11))
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                            .lineLimit(1)
                    }
                    .padding(.leading, 42)
                }

                // 短语正文玻璃多行编辑器（彻底隐藏右侧丑陋滚动条轨道 + 动态变量一键插入胶囊）
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("短语正文")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 4) {
                            variableInsertChip("{clipboard}", help: "插入当前剪贴板内容")
                            variableInsertChip("{date}", help: "插入当前日期 (yyyy-MM-dd)")
                            variableInsertChip("{time}", help: "插入当前时间 (HH:mm)")
                        }

                        Spacer()
                        Text(content.isEmpty ? "支持 ⌘V" : "\(content.count) 字 · ⌘⏎")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }

                    LiquidGlassTextView(
                        text: $content,
                        placeholder: "输入或 ⌘V 粘贴常用回复、Prompt、邮箱、地址…",
                        isEditable: true,
                        lineSpacing: LiquidGlassType.readerLineSpacing,
                        autoFocus: content.isEmpty,
                        onFocusChange: { focused in
                            isContentEditorFocused = focused
                        }
                    )
                    .frame(minHeight: 118, maxHeight: .infinity)
                    .liquidGlassField(cornerRadius: 12, isFocused: isContentEditorFocused, useReadingSurface: true)
                }

                // 底部操作区：液态玻璃胶囊按钮
                HStack(spacing: 8) {
                    if let existingItem {
                        LiquidGlassDestructiveButton(title: "删除", systemImage: "trash", compact: true) {
                            store.deletePhrase(id: existingItem.id)
                            onSaved("已删除短语")
                        }
                    }
                    Spacer()
                    LiquidGlassSecondaryButton(title: "取消", compact: true, action: onDismiss)
                    LiquidGlassPrimaryButton(
                        title: "保存",
                        systemImage: "checkmark",
                        compact: true,
                        isDisabled: !canSave,
                        action: savePhrase
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 452, maxHeight: 356)
            .background(LiquidGlass.modalSurface(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.16), radius: 24, y: 10)
            .padding(14)
        }
        .onAppear {
            if groupId.isEmpty {
                groupId = store.groups.first?.id ?? ""
            }
            if !content.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    isTitleFocused = true
                }
            }
        }
        .onDisappear {
            ShortcutRecorderSession.shared.stop()
        }
        .onChange(of: saveTrigger) { _, _ in
            if canSave {
                savePhrase()
            }
        }
        .onChange(of: recorderSession.activeId) { _, nextActive in
            if nextActive != nil {
                isTitleFocused = false
            }
        }
    }

    private func variableInsertChip(_ token: String, help: String) -> some View {
        Button {
            content.append(token)
        } label: {
            Text(token)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(LiquidGlass.codeChipFill(colorScheme), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.6)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func savePhrase() {
        ShortcutRecorderSession.shared.stop()
        let targetGroup = groupId.isEmpty ? (store.groups.first?.id ?? "") : groupId
        if let existingItem {
            store.updatePhrase(id: existingItem.id, groupId: targetGroup, title: title, content: content, shortcut: shortcut)
            onSaved(shortcut != nil ? "已更新短语（\(shortcut!.displayString) 直填）" : "已更新短语")
        } else {
            _ = store.addPhrase(groupId: targetGroup, title: title, content: content, shortcut: shortcut)
            onSaved(shortcut != nil ? "已添加短语（\(shortcut!.displayString) 直填）" : "已添加快捷短语")
        }
    }
}

/// 100% Apple Liquid Glass 短语分组管理浮层弹窗（可视化色板 + 内联删除二次确认，绝不弹割裂系统框）
struct GroupManagerModal: View {
    @ObservedObject private var store = PhraseStore.shared
    @Environment(\.colorScheme) private var colorScheme
    let onDismiss: () -> Void

    @State private var newGroupName = ""
    @State private var newGroupHex = PhraseGroup.paletteHexes[2]
    @State private var pendingDeleteGroup: PhraseGroup? = nil
    @FocusState private var isNewNameFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.44 : 0.22)
                .onTapGesture { onDismiss() }

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .frame(width: 26, height: 26)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LiquidGlass.accentBottom)
                    }
                    Text("管理短语分组")
                        .font(.system(size: 14.5, weight: .semibold))
                    Spacer()
                    AppleGlassIconButton(systemImage: "xmark", help: "关闭 (Esc)", size: 25, action: onDismiss)
                }

                if let target = pendingDeleteGroup {
                    let count = store.items.filter { $0.groupId == target.id }.count
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 13))
                        Text("「\(target.name)」下有 \(count) 条短语，删除将一并清空")
                            .font(.system(size: 11.5))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        LiquidGlassSecondaryButton(title: "取消", compact: true) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                pendingDeleteGroup = nil
                            }
                        }
                        LiquidGlassDestructiveButton(title: "确认删除", compact: true) {
                            store.deleteGroup(id: target.id)
                            pendingDeleteGroup = nil
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                ScrollView {
                    VStack(spacing: 7) {
                        ForEach(store.groups) { group in
                            GroupRowEditor(
                                group: group,
                                canDelete: store.groups.count > 1,
                                onRequestDelete: {
                                    let count = store.items.filter { $0.groupId == group.id }.count
                                    if count == 0 {
                                        store.deleteGroup(id: group.id)
                                    } else {
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            pendingDeleteGroup = group
                                        }
                                    }
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 145)

                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)

                VStack(alignment: .leading, spacing: 8) {
                    Text("新增分组")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        TextField("输入分组名（支持 Emoji）", text: $newGroupName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .focused($isNewNameFocused)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .liquidGlassField(cornerRadius: 10, isFocused: isNewNameFocused)
                            .onSubmit {
                                addNewGroup()
                            }

                        LiquidGlassPrimaryButton(
                            title: "添加",
                            systemImage: "plus",
                            compact: true,
                            isDisabled: newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            action: addNewGroup
                        )
                    }

                    HStack(spacing: 6) {
                        ForEach(PhraseGroup.paletteHexes, id: \.self) { hex in
                            Button {
                                withAnimation(.spring(response: 0.2, dampingFraction: 0.8)) {
                                    newGroupHex = hex
                                }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: hex) ?? LiquidGlass.accentBottom)
                                        .frame(width: 17, height: 17)
                                    if newGroupHex == hex {
                                        Circle()
                                            .stroke(LiquidGlass.accentBottom, lineWidth: 2)
                                            .frame(width: 23, height: 23)
                                    }
                                }
                                .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        LiquidGlassPrimaryButton(title: "完成", compact: true, action: onDismiss)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 444, maxHeight: 354)
            .background(LiquidGlass.modalSurface(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.16), radius: 24, y: 10)
            .padding(14)
        }
    }

    private func addNewGroup() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = store.addGroup(name: trimmed, colorHex: newGroupHex)
        newGroupName = ""
    }
}

private struct GroupRowEditor: View {
    let group: PhraseGroup
    let canDelete: Bool
    let onRequestDelete: () -> Void

    @State private var name: String
    @State private var colorHex: String
    @State private var showColorStrip = false
    @FocusState private var isEditingName: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(group: PhraseGroup, canDelete: Bool, onRequestDelete: @escaping () -> Void) {
        self.group = group
        self.canDelete = canDelete
        self.onRequestDelete = onRequestDelete
        self._name = State(initialValue: group.name)
        self._colorHex = State(initialValue: group.colorHex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        showColorStrip.toggle()
                    }
                } label: {
                    Circle()
                        .fill(Color(hex: colorHex) ?? LiquidGlass.accentBottom)
                        .frame(width: 16, height: 16)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.75), lineWidth: 1.2)
                        )
                        .shadow(color: (Color(hex: colorHex) ?? LiquidGlass.accentBottom).opacity(0.35), radius: 3, y: 1)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("点击切换分组颜色")

                TextField("分组名称", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($isEditingName)
                    .padding(.horizontal, 9)
                    .frame(height: 29)
                    .liquidGlassField(cornerRadius: 9, isFocused: isEditingName)
                    .onSubmit {
                        saveChanges()
                    }

                let isDirty = name.trimmingCharacters(in: .whitespacesAndNewlines) != group.name
                if isDirty {
                    LiquidGlassPrimaryButton(title: "保存", compact: true, action: saveChanges)
                }

                AppleGlassIconButton(
                    systemImage: "trash",
                    help: canDelete ? "删除分组" : "至少保留一个分组",
                    size: 26,
                    action: {
                        if canDelete { onRequestDelete() }
                    }
                )
                .opacity(canDelete ? 1.0 : 0.35)
                .disabled(!canDelete)
            }

            if showColorStrip {
                HStack(spacing: 7) {
                    ForEach(PhraseGroup.paletteHexes, id: \.self) { hex in
                        Button {
                            colorHex = hex
                            PhraseStore.shared.updateGroup(id: group.id, name: name, colorHex: hex)
                            withAnimation(.easeOut(duration: 0.14)) {
                                showColorStrip = false
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: hex) ?? LiquidGlass.accentBottom)
                                    .frame(width: 15, height: 15)
                                if colorHex == hex {
                                    Circle()
                                        .stroke(LiquidGlass.accentBottom, lineWidth: 1.8)
                                        .frame(width: 21, height: 21)
                                }
                            }
                            .frame(width: 21, height: 21)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                .padding(.leading, 30)
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
            }
        }
    }

    private func saveChanges() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        PhraseStore.shared.updateGroup(id: group.id, name: trimmed, colorHex: colorHex)
        isEditingName = false
    }
}

private struct PhraseReorderDropDelegate: DropDelegate {
    let targetItem: PhraseItem
    let canReorder: Bool
    @Binding var draggingId: String?
    let onReorder: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard canReorder, let sourceId = draggingId, sourceId != targetItem.id else { return }
        onReorder(sourceId, targetItem.id)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: canReorder ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingId = nil
        return true
    }
}
