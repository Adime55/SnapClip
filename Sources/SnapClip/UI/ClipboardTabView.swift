import AppKit
import SwiftUI

struct ClipboardTabView: View {
    @ObservedObject var viewModel: PanelViewModel
    @ObservedObject private var monitor = ClipboardMonitor.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var filterNamespace

    let onPaste: (ClipboardItem) -> Void
    let onCopy: (ClipboardItem) -> Void
    let onSaveAsPhrase: (ClipboardItem) -> Void

    @State private var lastTappedItemId: String? = nil
    @State private var lastTappedTime: TimeInterval = 0

    private var filtered: [ClipboardItem] {
        monitor.filteredItems(filter: viewModel.selectedClipboardFilter, query: viewModel.searchText)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar

            if filtered.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                ClipboardRowView(
                                    item: item,
                                    index: index,
                                    isSelected: viewModel.selectedIndex == index,
                                    onTapRow: { handleRowClick(item: item, index: index) },
                                    onPaste: { onPaste(item) },
                                    onCopy: { onCopy(item) },
                                    onTogglePin: { monitor.togglePin(item) },
                                    onPreview: {
                                        viewModel.previewAutoStartOCR = false
                                        viewModel.previewItem = item
                                    },
                                    onOCRPreview: {
                                        viewModel.previewAutoStartOCR = true
                                        viewModel.previewItem = item
                                    },
                                    onSaveAsPhrase: { onSaveAsPhrase(item) },
                                    onDelete: { monitor.deleteItem(item) }
                                )
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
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
            ClipboardHoverPreviewController.shared.prewarm(items: filtered)
        }
        .onChange(of: monitor.items.first?.id) { _, _ in
            ClipboardHoverPreviewController.shared.prewarm(items: filtered)
        }
        .onChange(of: viewModel.selectedClipboardFilter) { _, _ in
            ClipboardHoverPreviewController.shared.hideImmediately()
            LiquidGlassContextMenuController.shared.dismiss()
        }
        .onChange(of: viewModel.searchText) { _, _ in
            ClipboardHoverPreviewController.shared.hideImmediately()
        }
        .onDisappear {
            ClipboardHoverPreviewController.shared.hideImmediately()
            LiquidGlassContextMenuController.shared.dismiss()
        }
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(ClipboardFilter.allCases) { filter in
                    let active = viewModel.selectedClipboardFilter == filter
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            viewModel.selectedClipboardFilter = filter
                        }
                        viewModel.selectedIndex = 0
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: filter.systemImage)
                                .font(.system(size: 10, weight: .medium))
                            Text(filter.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .fixedSize()
                        }
                        .foregroundStyle(active ? Color.white : Color.secondary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4.5)
                        .background {
                            if active {
                                LiquidGlassActiveCapsule(glowRadius: 7)
                                    .matchedGeometryEffect(id: "clipFilterPill", in: filterNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering && settings.hoverSwitchCategory && viewModel.selectedClipboardFilter != filter {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                viewModel.selectedClipboardFilter = filter
                            }
                            viewModel.selectedIndex = 0
                        }
                    }
                }
            }
            .padding(2.5)
            .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())

            Spacer(minLength: 4)

            if !monitor.items.isEmpty {
                AppleGlassIconButton(
                    systemImage: "trash",
                    help: "清空未收藏的剪贴板记录",
                    size: 25
                ) {
                    monitor.clearUnpinnedHistory()
                    viewModel.showToast("已清空非收藏历史")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private func handleRowClick(item: ClipboardItem, index: Int) {
        viewModel.selectedIndex = index
        if settings.pasteClickMode == .singleOrDouble {
            onPaste(item)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if lastTappedItemId == item.id && (now - lastTappedTime) < 0.45 {
            lastTappedItemId = nil
            lastTappedTime = 0
            onPaste(item)
        } else {
            lastTappedItemId = item.id
            lastTappedTime = now
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LiquidGlass.capsuleTrack(colorScheme))
                    .frame(width: 48, height: 48)
                Image(systemName: "clipboard")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            Text(viewModel.searchText.isEmpty ? "剪贴板还是空的" : "没有匹配的剪贴板记录")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if viewModel.searchText.isEmpty {
                Text("复制文字、图片、文件或截图后会自动收纳在这里")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 独立隔离的行子视图：hover 状态仅重绘单行，纯净珠光玻璃高亮卡
private struct ClipboardRowView: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let onTapRow: () -> Void
    let onPaste: () -> Void
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    let onPreview: () -> Void
    let onOCRPreview: () -> Void
    let onSaveAsPhrase: () -> Void
    let onDelete: () -> Void

    @State private var isOuterHovered = false
    @State private var isContentHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var isHovered: Bool {
        isOuterHovered || isContentHovered
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                leadingBadge

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.primaryPreviewText)
                        .font(LiquidGlassType.body)
                        .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                        .lineSpacing(LiquidGlassType.rowLineSpacing)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        if item.isPinned {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                        }

                        if let appIcon = ClipboardMonitor.shared.appIcon(for: item.sourceBundleId) {
                            Image(nsImage: appIcon)
                                .resizable()
                                .frame(width: 12.5, height: 12.5)
                                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                        }

                        if !item.sourceAppName.isEmpty {
                            Text(item.sourceAppName)
                                .lineLimit(1)
                        }
                        Text(item.detailMetaText)
                            .monospacedDigit()
                            .fixedSize()
                        Text("·")
                        Text(item.relativeTimeText)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .font(LiquidGlassType.meta)
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                }
            }
            .padding(.leading, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                ClipboardRowNativeInteractionView(
                    item: item,
                    onClick: onTapRow,
                    onHoverChanged: { inside in
                        isContentHovered = inside
                        if item.kind == .image {
                            if inside {
                                ClipboardHoverPreviewController.shared.scheduleShow(item: item)
                            } else if !isOuterHovered {
                                ClipboardHoverPreviewController.shared.scheduleHide(forItemId: item.id)
                            }
                        }
                    },
                    onHoverActiveHeartbeat: {
                        if item.kind == .image && !ClipboardHoverPreviewController.shared.isShowing(itemId: item.id) {
                            ClipboardHoverPreviewController.shared.scheduleShow(item: item)
                        }
                    }
                )
            )

            Group {
                if isHovered || isSelected {
                    HStack(spacing: 2) {
                        RowMiniActionButton(systemImage: "arrow.uturn.left.circle.fill", tint: LiquidGlass.accentBottom, help: "直接粘贴", action: onPaste)
                        RowMiniActionButton(systemImage: "doc.on.doc", tint: .secondary, help: "仅复制", action: onCopy)
                        RowMiniActionButton(systemImage: item.isPinned ? "star.fill" : "star", tint: item.isPinned ? .orange : .secondary, help: item.isPinned ? "取消收藏 (⌘P)" : "收藏 (⌘P)", action: onTogglePin)
                        RowMiniActionButton(systemImage: "eye", tint: .secondary, help: "预览 (空格)", action: onPreview)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(LiquidGlass.inputFieldFill(colorScheme), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.6)
                    )
                    .fixedSize()
                } else {
                    Text("\(index + 1)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 18, alignment: .trailing)
                        .fixedSize()
                }
            }
            .padding(.trailing, 10)
        }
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
        .onHover { isOuterHovered = $0 }
        .onChange(of: isHovered) { _, hovering in
            guard item.kind == .image else { return }
            if hovering {
                ClipboardHoverPreviewController.shared.scheduleShow(item: item)
            } else {
                ClipboardHoverPreviewController.shared.scheduleHide(forItemId: item.id)
            }
        }
        .onDisappear {
            // 浮窗隐藏/行销毁时强制清空残留悬停态，彻底杜绝下次呼出浮窗滑回同行时 .onChange(of: isHovered) 不触发
            isOuterHovered = false
            isContentHovered = false
            if item.kind == .image {
                ClipboardHoverPreviewController.shared.scheduleHide(forItemId: item.id)
            }
        }
        .liquidGlassContextMenu {
            makeContextMenuEntries()
        }
    }

    private func makeContextMenuEntries() -> [GlassMenuEntry] {
        var entries: [GlassMenuEntry] = [
            .item(id: "paste", title: "直接粘贴", systemImage: "arrow.uturn.left.circle.fill", role: .accent, action: onPaste),
            .item(id: "copy", title: "仅复制", systemImage: "doc.on.doc", action: onCopy),
            .item(id: "preview", title: "预览详情", systemImage: "eye", action: onPreview)
        ]

        if item.kind == .text || item.kind == .link {
            entries.append(.divider(id: "d1"))
            entries.append(.item(id: "savePhrase", title: "存为快捷短语…", systemImage: "plus.bubble", action: onSaveAsPhrase))
            if item.kind == .link, let url = URL(string: item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) {
                entries.append(.item(id: "openLink", title: "在浏览器中打开", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                })
            }
        }

        if item.kind == .file, !item.filePaths.isEmpty {
            entries.append(.divider(id: "d2"))
            entries.append(.item(id: "revealFinder", title: "在 Finder 中显示", systemImage: "folder") {
                let urls = item.filePaths.map { URL(fileURLWithPath: $0) }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            })
        }

        if item.kind == .image, item.imageURL != nil {
            entries.append(.divider(id: "d3"))
            entries.append(.item(id: "ocr", title: "原地 OCR 识字", systemImage: "doc.text.viewfinder", action: onOCRPreview))
            entries.append(.item(id: "translate", title: "一键对照翻译", systemImage: TranslationService.translateSymbolName) {
                if let img = ClipboardMonitor.shared.fullImage(for: item)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    Task { @MainActor in
                        BilingualTranslationWindowController.shared.show(cgImage: img, anchorScreenRect: FloatingPanelController.shared.panelFrame)
                    }
                }
            })
            entries.append(.item(id: "pinScreen", title: "贴图到屏幕", systemImage: "pin") {
                if let img = ClipboardMonitor.shared.fullImage(for: item)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    PinWindowManager.shared.pin(cgImage: img, initialScreenRect: nil)
                }
            })
        }

        entries.append(.divider(id: "d4"))
        entries.append(.item(
            id: "togglePin",
            title: item.isPinned ? "取消收藏" : "收藏置顶",
            systemImage: item.isPinned ? "star.slash" : "star",
            action: onTogglePin
        ))
        entries.append(.item(id: "delete", title: "删除记录", systemImage: "trash", role: .destructive, action: onDelete))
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

    @ViewBuilder
    private var leadingBadge: some View {
        if item.kind == .image {
            AsyncClipboardThumbnail(item: item)
        } else {
            let tint = kindTint(item.kind)
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.11))
                    .frame(width: 30, height: 30)
                Image(systemName: item.kind.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
    }

    private func kindTint(_ kind: ClipboardItemKind) -> Color {
        switch kind {
        case .text: return .secondary
        case .link: return LiquidGlass.accentBottom
        case .image: return .purple
        case .file: return .orange
        }
    }
}

/// 原生 AppKit 剪贴板行交互层（点击填入 + 原生 CoreDrag 跨应用拖出图片/文件/文本 + 精准悬停）：
/// 彻底解决 SwiftUI .onDrag 在非激活浮窗内与 .onTapGesture / 窗口拖动互相抢事件的系统坑，
/// 让图片可直接拖入微信、浏览器上传框、Finder 或任意聊天窗口而不移动浮窗！
private struct ClipboardRowNativeInteractionView: NSViewRepresentable {
    let item: ClipboardItem
    let onClick: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onHoverActiveHeartbeat: () -> Void

    func makeNSView(context: Context) -> ClipboardRowInteractionNSView {
        let view = ClipboardRowInteractionNSView()
        sync(view)
        return view
    }

    func updateNSView(_ nsView: ClipboardRowInteractionNSView, context: Context) {
        sync(nsView)
    }

    private func sync(_ view: ClipboardRowInteractionNSView) {
        view.item = item
        view.onClick = onClick
        view.onHoverChanged = onHoverChanged
        view.onHoverActiveHeartbeat = onHoverActiveHeartbeat
    }

    final class ClipboardRowInteractionNSView: NSView, NSDraggingSource {
        var item: ClipboardItem?
        var onClick: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?
        var onHoverActiveHeartbeat: (() -> Void)?

        private var mouseDownPoint: NSPoint = .zero
        private var mouseDownEvent: NSEvent?
        private var didStartDrag = false
        private var isPointerInside = false
        private var trackingArea: NSTrackingArea?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil && isPointerInside {
                isPointerInside = false
                onHoverChanged?(false)
            }
        }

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

        override func mouseEntered(with event: NSEvent) {
            isPointerInside = true
            onHoverChanged?(true)
        }

        override func mouseMoved(with event: NSEvent) {
            if !isPointerInside {
                isPointerInside = true
                onHoverChanged?(true)
            } else {
                onHoverActiveHeartbeat?()
            }
        }

        override func mouseExited(with event: NSEvent) {
            isPointerInside = false
            onHoverChanged?(false)
        }

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = event.locationInWindow
            mouseDownEvent = event
            didStartDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, let item else { return }
            let dx = event.locationInWindow.x - mouseDownPoint.x
            let dy = event.locationInWindow.y - mouseDownPoint.y
            guard hypot(dx, dy) >= 4.5 else { return }

            didStartDrag = true
            ClipboardHoverPreviewController.shared.hideImmediately()
            LiquidGlassContextMenuController.shared.dismiss()

            let localCursor = convert(event.locationInWindow, from: nil)
            let dragItems = makeDraggingItems(for: item, anchorPoint: localCursor)
            guard !dragItems.isEmpty else { return }

            beginDraggingSession(with: dragItems, event: mouseDownEvent ?? event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                didStartDrag = false
                mouseDownEvent = nil
            }
            guard !didStartDrag else { return }
            let localPt = convert(event.locationInWindow, from: nil)
            if bounds.contains(localPt) {
                onClick?()
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            switch context {
            case .outsideApplication:
                return .copy
            case .withinApplication:
                return [.copy, .generic]
            @unknown default:
                return .copy
            }
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
            true
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            didStartDrag = false
            mouseDownEvent = nil
            if operation != [] {
                SoundEffectPlayer.shared.play(.paste)
                if !FloatingPanelController.shared.viewModel.isPinned {
                    DispatchQueue.main.async {
                        FloatingPanelController.shared.hideAnimated()
                    }
                }
            }
        }

        private func makeDraggingItems(for item: ClipboardItem, anchorPoint: NSPoint) -> [NSDraggingItem] {
            switch item.kind {
            case .image:
                if let url = item.imageURL, FileManager.default.fileExists(atPath: url.path) {
                    let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                    let preview = makeImageDragPreview(for: item, url: url)
                    let size = preview.size
                    let frame = NSRect(
                        x: anchorPoint.x - size.width * 0.5,
                        y: anchorPoint.y - size.height * 0.5,
                        width: size.width,
                        height: size.height
                    )
                    draggingItem.setDraggingFrame(frame, contents: preview)
                    return [draggingItem]
                }
                if let full = ClipboardMonitor.shared.fullImage(for: item) {
                    let draggingItem = NSDraggingItem(pasteboardWriter: full)
                    let preview = renderRoundedThumbnail(full, maxSize: NSSize(width: 92, height: 68))
                    let frame = NSRect(
                        x: anchorPoint.x - preview.size.width * 0.5,
                        y: anchorPoint.y - preview.size.height * 0.5,
                        width: preview.size.width,
                        height: preview.size.height
                    )
                    draggingItem.setDraggingFrame(frame, contents: preview)
                    return [draggingItem]
                }
                return []

            case .file:
                let existingPaths = item.filePaths.filter { FileManager.default.fileExists(atPath: $0) }
                if !existingPaths.isEmpty {
                    return existingPaths.enumerated().map { idx, path in
                        let url = URL(fileURLWithPath: path)
                        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                        let icon = NSWorkspace.shared.icon(forFile: path)
                        icon.size = NSSize(width: 44, height: 44)
                        let offset = CGFloat(min(idx, 3) * 5)
                        let frame = NSRect(
                            x: anchorPoint.x - 22 + offset,
                            y: anchorPoint.y - 22 - offset,
                            width: 44,
                            height: 44
                        )
                        draggingItem.setDraggingFrame(frame, contents: icon)
                        return draggingItem
                    }
                }
                return makeTextDraggingItems(text: item.filePaths.joined(separator: "\n"), anchorPoint: anchorPoint)

            case .link:
                let trimmed = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                let pbItem = NSPasteboardItem()
                pbItem.setString(trimmed, forType: .string)
                if let url = URL(string: trimmed) {
                    pbItem.setString(url.absoluteString, forType: .URL)
                }
                let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
                let preview = makeTextPillPreview(trimmed)
                let frame = NSRect(
                    x: anchorPoint.x - preview.size.width * 0.5,
                    y: anchorPoint.y - preview.size.height * 0.5,
                    width: preview.size.width,
                    height: preview.size.height
                )
                draggingItem.setDraggingFrame(frame, contents: preview)
                return [draggingItem]

            case .text:
                return makeTextDraggingItems(text: item.textContent, anchorPoint: anchorPoint)
            }
        }

        private func makeTextDraggingItems(text: String, anchorPoint: NSPoint) -> [NSDraggingItem] {
            let draggingItem = NSDraggingItem(pasteboardWriter: text as NSString)
            let preview = makeTextPillPreview(text)
            let frame = NSRect(
                x: anchorPoint.x - preview.size.width * 0.5,
                y: anchorPoint.y - preview.size.height * 0.5,
                width: preview.size.width,
                height: preview.size.height
            )
            draggingItem.setDraggingFrame(frame, contents: preview)
            return [draggingItem]
        }

        private func makeImageDragPreview(for item: ClipboardItem, url: URL) -> NSImage {
            if let source = ClipboardMonitor.shared.cachedThumbnail(for: item) ?? NSImage(contentsOf: url) {
                return renderRoundedThumbnail(source, maxSize: NSSize(width: 96, height: 72))
            }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 48, height: 48)
            return icon
        }

        private func renderRoundedThumbnail(_ image: NSImage, maxSize: NSSize) -> NSImage {
            let srcW = max(1, image.size.width)
            let srcH = max(1, image.size.height)
            let scale = min(maxSize.width / srcW, maxSize.height / srcH)
            let dstSize = NSSize(width: max(36, (srcW * scale).rounded()), height: max(32, (srcH * scale).rounded()))
            let out = NSImage(size: dstSize)
            out.lockFocus()
            let rect = NSRect(origin: .zero, size: dstSize)
            let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            path.addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.96)
            NSColor.white.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            out.unlockFocus()
            return out
        }

        private func makeTextPillPreview(_ text: String) -> NSImage {
            let compact = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = compact.count > 22 ? String(compact.prefix(22)) + "…" : (compact.isEmpty ? "剪贴板文本" : compact)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor
            ]
            let textSize = (snippet as NSString).size(withAttributes: attrs)
            let size = NSSize(width: min(210, max(72, textSize.width + 24)), height: 28)
            let img = NSImage(size: size)
            img.lockFocus()
            let rect = NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13)
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            path.fill()
            NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
            path.stroke()
            let textRect = NSRect(x: 12, y: (size.height - textSize.height) * 0.5, width: size.width - 24, height: textSize.height)
            (snippet as NSString).draw(in: textRect, withAttributes: attrs)
            img.unlockFocus()
            return img
        }
    }
}

/// 异步 160px 下采样缩略图视图：滚动剪贴板绝不在主线程解码原图 PNG，并在刚截屏落盘竞态时自动重试一次防空白图标
private struct AsyncClipboardThumbnail: View {
    let item: ClipboardItem
    @State private var thumb: NSImage?

    private var taskKey: String {
        "\(item.id):\(item.imageFilename ?? "")"
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
            if let display = thumb ?? ClipboardMonitor.shared.cachedThumbnail(for: item) {
                Image(nsImage: display)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 52, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 0.6)
        )
        .task(id: taskKey) {
            if let cached = ClipboardMonitor.shared.cachedThumbnail(for: item) {
                thumb = cached
                return
            }
            thumb = nil
            let firstAttempt: NSImage? = await withCheckedContinuation { continuation in
                ClipboardMonitor.shared.loadThumbnailAsync(for: item) { loaded in
                    continuation.resume(returning: loaded)
                }
            }
            if let firstAttempt {
                thumb = firstAttempt
                return
            }
            // 若刚截图/微信图片仍在后台写盘，140ms 后自动静默重试一次，避免永久显示灰占位图标
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            let retryAttempt: NSImage? = await withCheckedContinuation { continuation in
                ClipboardMonitor.shared.loadThumbnailAsync(for: item) { loaded in
                    continuation.resume(returning: loaded)
                }
            }
            if let retryAttempt {
                thumb = retryAttempt
            }
        }
    }
}

struct RowMiniActionButton: View {
    let systemImage: String
    let tint: Color
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5))
                .foregroundStyle(isHovered ? tint : tint.opacity(0.82))
                .frame(width: 23, height: 22)
                .background(
                    Circle()
                        .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .glassTooltip(help)
    }
}

/// 100% Apple Liquid Glass 剪贴板详情预览浮层（图片支持面板内原地 OCR 识字，绝不弹割裂新窗）
struct ClipboardPreviewOverlay: View {
    let item: ClipboardItem
    var autoStartOCR: Bool = false
    let onPaste: () -> Void
    let onCopy: () -> Void
    let onCopyText: (String) -> Void
    let onPasteText: (String) -> Void
    let onSaveAsPhrase: () -> Void
    let onSaveTextAsPhrase: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isRecognizingOCR = false
    @State private var ocrText: String? = nil
    @State private var ocrError: String? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.42 : 0.22)
                .onTapGesture { onClose() }

            VStack(spacing: 11) {
                HStack(spacing: 7) {
                    ZStack {
                        Circle()
                            .fill(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .frame(width: 25, height: 25)
                        Image(systemName: ocrText != nil ? "doc.text.viewfinder" : item.kind.systemImage)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(LiquidGlass.accentBottom)
                    }
                    Text(ocrText != nil ? "原地文字识别" : item.kind.label)
                        .font(.system(size: 13.5, weight: .semibold))
                    if !item.sourceAppName.isEmpty {
                        Text(item.sourceAppName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
                    }
                    Spacer()
                    AppleGlassIconButton(systemImage: "xmark", help: "关闭 (Esc)", size: 25, action: onClose)
                }

                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)

                Group {
                    if isRecognizingOCR {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                            Text("正在原地识别图片文字…")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .liquidGlassField(cornerRadius: 12)
                    } else if let ocrError {
                        VStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.orange)
                            Text(ocrError)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .liquidGlassField(cornerRadius: 12)
                    } else if let recognized = ocrText {
                        LiquidGlassTextView(
                            text: Binding(
                                get: { recognized },
                                set: { ocrText = $0 }
                            ),
                            isEditable: true,
                            lineSpacing: LiquidGlassType.readerLineSpacing
                        )
                        .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
                    } else if item.kind == .image, let img = ClipboardMonitor.shared.fullImage(for: item) {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 400, maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .scrollIndicators(.hidden)
                    } else if item.kind == .file {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(item.filePaths, id: \.self) { path in
                                    Text(path)
                                        .font(LiquidGlassType.mono)
                                        .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                                        .lineSpacing(4)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(LiquidGlass.codeChipFill(colorScheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                            .padding(10)
                        }
                        .scrollIndicators(.hidden)
                        .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
                    } else {
                        LiquidGlassTextView(
                            text: .constant(item.textContent),
                            isEditable: false,
                            lineSpacing: LiquidGlassType.readerLineSpacing
                        )
                        .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 6) {
                    if let recognized = ocrText {
                        Text("\(recognized.count) 字")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        LiquidGlassSecondaryButton(title: "看原图", compact: true) {
                            ocrText = nil
                            ocrError = nil
                        }
                        .glassTooltip("切回查看原图")
                        LiquidGlassSecondaryButton(title: "对照翻译", systemImage: TranslationService.translateSymbolName, compact: true) {
                            let textToTranslate = recognized
                            onClose()
                            Task { @MainActor in
                                BilingualTranslationWindowController.shared.show(sourceText: textToTranslate, anchorScreenRect: FloatingPanelController.shared.panelFrame)
                            }
                        }
                        .glassTooltip("打开双语对照翻译窗口")
                        LiquidGlassSecondaryButton(title: "存短语", systemImage: "plus.bubble", compact: true) {
                            onSaveTextAsPhrase(recognized)
                        }
                        .glassTooltip("存为常用快捷短语")
                        LiquidGlassSecondaryButton(title: "复制", compact: true) {
                            onCopyText(recognized)
                        }
                        .glassTooltip("复制识别文字")
                        LiquidGlassPrimaryButton(title: "粘贴", systemImage: "arrow.uturn.left", compact: true) {
                            onPasteText(recognized)
                        }
                        .glassTooltip("直接填入目标输入框")
                    } else {
                        Text(item.detailMetaText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)

                        if item.kind == .image,
                           let cg = ClipboardMonitor.shared.fullImage(for: item)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                            LiquidGlassSecondaryButton(title: "原地 OCR", systemImage: "doc.text.viewfinder", compact: true) {
                                runInlineOCR(cgImage: cg)
                            }
                            .glassTooltip("原地识别图片中的文字")
                            LiquidGlassSecondaryButton(title: "对照翻译", systemImage: TranslationService.translateSymbolName, compact: true) {
                                onClose()
                                Task { @MainActor in
                                    BilingualTranslationWindowController.shared.show(cgImage: cg, anchorScreenRect: FloatingPanelController.shared.panelFrame)
                                }
                            }
                            .glassTooltip("识别并一键双语对照翻译")
                            LiquidGlassSecondaryButton(title: "贴图", systemImage: "pin", compact: true) {
                                onClose()
                                PinWindowManager.shared.pin(cgImage: cg, initialScreenRect: nil)
                            }
                            .glassTooltip("将图片贴图置顶到桌面")
                        } else if item.kind == .text || item.kind == .link {
                            LiquidGlassSecondaryButton(title: "存短语", systemImage: "plus.bubble", compact: true, action: onSaveAsPhrase)
                            if item.kind == .link, let url = URL(string: item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                LiquidGlassSecondaryButton(title: "打开", systemImage: "safari", compact: true) {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        } else if item.kind == .file, !item.filePaths.isEmpty {
                            LiquidGlassSecondaryButton(title: "定位", systemImage: "folder", compact: true) {
                                let urls = item.filePaths.map { URL(fileURLWithPath: $0) }
                                NSWorkspace.shared.activateFileViewerSelecting(urls)
                            }
                        }

                        LiquidGlassSecondaryButton(title: "复制", compact: true, action: onCopy)
                        LiquidGlassPrimaryButton(title: "粘贴", systemImage: "arrow.uturn.left", compact: true, action: onPaste)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 444, maxHeight: 344)
            .background(LiquidGlass.modalSurface(colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 24, y: 10)
            .padding(14)
        }
        .onAppear {
            if autoStartOCR, item.kind == .image,
               let cg = ClipboardMonitor.shared.fullImage(for: item)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                runInlineOCR(cgImage: cg)
            }
        }
    }

    private func runInlineOCR(cgImage: CGImage) {
        isRecognizingOCR = true
        ocrError = nil
        Task {
            do {
                let text = try await OCRService.recognizeText(from: cgImage)
                await MainActor.run {
                    isRecognizingOCR = false
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ocrError = "未在图片中识别到文字"
                    } else {
                        ocrText = text
                        SoundEffectPlayer.shared.play(.saveOrOCR)
                    }
                }
            } catch {
                await MainActor.run {
                    isRecognizingOCR = false
                    ocrError = error.localizedDescription
                }
            }
        }
    }
}
