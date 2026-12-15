import AppKit
import SwiftUI

/// 主浮窗「屏幕录制」页签：
/// 顶部提供一键选区/识窗录屏、直接录全屏、画质与系统音直调、录制中实时控制条；
/// 下方展示持久化录屏历史（异步视频首帧缩略图、预览与二次裁切、一键复制、原生拖拽发微信/浏览器、液态玻璃右键菜单）。
struct RecordingsTabView: View {
    @ObservedObject var viewModel: PanelViewModel
    @ObservedObject private var history = RecordingHistoryStore.shared
    @ObservedObject private var coordinator = RecordingCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var filterNS

    let onStartSelectionRecording: () -> Void
    let onStartFullScreenRecording: () -> Void
    let onPreviewRecording: (RecordingHistoryItem) -> Void
    let onCopyRecording: (RecordingHistoryItem) -> Void
    let onSaveRecordingAs: (RecordingHistoryItem) -> Void

    private var filtered: [RecordingHistoryItem] {
        history.filteredItems(pinnedOnly: viewModel.showPinnedRecordingsOnly, query: viewModel.searchText)
    }

    var body: some View {
        VStack(spacing: 0) {
            recordingControlDeck
            historyToolbar

            if filtered.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                RecordingHistoryRowView(
                                    item: item,
                                    index: index,
                                    isSelected: viewModel.selectedIndex == index,
                                    onOpenPreview: {
                                        viewModel.selectedIndex = index
                                        onPreviewRecording(item)
                                    },
                                    onCopy: { onCopyRecording(item) },
                                    onSaveAs: { onSaveRecordingAs(item) },
                                    onTogglePin: {
                                        history.togglePin(item)
                                        viewModel.showToast(item.isPinned ? "已取消收藏" : "已收藏置顶")
                                    },
                                    onRevealInFinder: {
                                        if item.fileExists {
                                            NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                                        } else {
                                            history.reload()
                                            viewModel.showToast("该视频文件已被移除")
                                        }
                                    },
                                    onDelete: {
                                        history.deleteItem(item)
                                        viewModel.showToast("已删除该条录屏")
                                    }
                                )
                                .id(item.id)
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
            history.reloadAsync()
        }
        .onDisappear {
            LiquidGlassContextMenuController.shared.dismiss()
        }
    }

    // MARK: - Top Quick Recording Controls

    private var recordingControlDeck: some View {
        VStack(spacing: 8) {
            if coordinator.phase == .recording {
                activeRecordingBanner
            } else {
                HStack(spacing: 7) {
                    Button(action: onStartSelectionRecording) {
                        HStack(spacing: 6) {
                            Image(systemName: "record.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text("开始录屏（选窗口 / 框选）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(settings.recordingShortcut.displayString)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.22), in: Capsule())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 31)
                        .frame(maxWidth: .infinity)
                        .background(LiquidGlassActiveCapsule(glowRadius: 8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassTooltip("自动识别悬停窗口、手绘框选区域或空白处回车录全屏", shortcut: settings.recordingShortcut.displayString)

                    LiquidGlassSecondaryButton(
                        title: "直接录全屏",
                        systemImage: "rectangle.dashed.badge.record",
                        compact: false,
                        action: onStartFullScreenRecording
                    )
                    .glassTooltip("跳过选区步骤，立刻开始录制当前完整屏幕")
                }

                HStack(spacing: 6) {
                    LiquidGlassSegmentedControl(
                        options: RecordingQuality.allCases,
                        selection: $settings.recordingQuality,
                        label: \.shortTitle,
                        compact: true
                    )
                    .glassTooltip("切换录屏默认清晰度与帧率")

                    Spacer(minLength: 4)

                    compactTogglePill(
                        isOn: settings.recordingCaptureSystemAudio,
                        activeIcon: "speaker.wave.2.fill",
                        inactiveIcon: "speaker.slash",
                        activeTitle: "系统音",
                        inactiveTitle: "静音",
                        tooltip: settings.recordingCaptureSystemAudio ? "已开启录制电脑系统声音，点击切换静音" : "当前静音录制，点击开启电脑系统声音"
                    ) {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                            settings.recordingCaptureSystemAudio.toggle()
                        }
                    }

                    compactTogglePill(
                        isOn: settings.recordingShowCursor,
                        activeIcon: "cursorarrow",
                        inactiveIcon: "cursorarrow.slash",
                        activeTitle: "录鼠标",
                        inactiveTitle: "藏鼠标",
                        tooltip: settings.recordingShowCursor ? "录屏画面显示鼠标指针，点击切换隐藏" : "已隐藏鼠标指针，点击重新录制鼠标"
                    ) {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                            settings.recordingShowCursor.toggle()
                        }
                    }

                    AppleGlassIconButton(
                        systemImage: "folder",
                        help: "在 Finder 中打开默认保存目录",
                        size: 24
                    ) {
                        let url = URL(fileURLWithPath: settings.recordingSaveDirectory, isDirectory: true)
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            LiquidGlass.elevatedRowFill(colorScheme),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 5)
    }

    private func compactTogglePill(
        isOn: Bool,
        activeIcon: String,
        inactiveIcon: String,
        activeTitle: String,
        inactiveTitle: String,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: isOn ? activeIcon : inactiveIcon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(isOn ? activeTitle : inactiveTitle)
                    .font(.system(size: 11, weight: isOn ? .semibold : .medium))
                    .fixedSize()
            }
            .foregroundStyle(isOn ? LiquidGlass.accentBottom : LiquidGlass.inkSecondary(colorScheme))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                isOn
                    ? LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.11)
                    : LiquidGlass.capsuleTrack(colorScheme),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        isOn ? LiquidGlass.accentGlow.opacity(0.36) : LiquidGlass.hairline(colorScheme),
                        lineWidth: 0.65
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassTooltip(tooltip)
    }

    private var activeRecordingBanner: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(coordinator.isPaused ? Color.orange : Color.red)
                    .frame(width: 8, height: 8)
                Text(coordinator.isPaused ? "录屏已暂停" : "正在录屏")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                Text(RecordingGeometry.formatClock(coordinator.elapsedSeconds))
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(coordinator.isPaused ? Color.orange : Color.red)
            }

            Spacer()

            LiquidGlassSecondaryButton(
                title: coordinator.isPaused ? "继续" : "暂停",
                systemImage: coordinator.isPaused ? "play.fill" : "pause.fill",
                compact: true
            ) {
                coordinator.togglePause()
            }

            LiquidGlassPrimaryButton(
                title: "停止并预览",
                systemImage: "stop.fill",
                compact: true
            ) {
                coordinator.stopRecording(discard: false)
            }

            AppleGlassIconButton(systemImage: "trash", help: "取消并丢弃当前录屏", size: 25) {
                coordinator.stopRecording(discard: true)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - History Filter & Storage Bar

    private var historyToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                filterPill(title: "全部历史", pinnedOnly: false)
                filterPill(title: "已收藏", pinnedOnly: true)
            }
            .padding(2.5)
            .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())

            Text(history.summaryBadgeText)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .monospacedDigit()
                .fixedSize()

            Spacer(minLength: 4)

            if history.unpinnedCount > 0 {
                AppleGlassIconButton(
                    systemImage: "trash",
                    help: "清空未收藏的录屏历史（已收藏视频受保护）",
                    size: 24
                ) {
                    let res = history.clearUnpinnedHistory()
                    if res.removedCount > 0 {
                        viewModel.showToast("已清理 \(res.removedCount) 条非收藏录屏，释放 \(RecordingGeometry.formatFileSize(res.freedBytes))")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func filterPill(title: String, pinnedOnly: Bool) -> some View {
        let active = viewModel.showPinnedRecordingsOnly == pinnedOnly
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                viewModel.showPinnedRecordingsOnly = pinnedOnly
            }
            viewModel.selectedIndex = 0
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4)
                .background {
                    if active {
                        LiquidGlassActiveCapsule(glowRadius: 6)
                            .matchedGeometryEffect(id: "recFilterPill", in: filterNS)
                    }
                }
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LiquidGlass.capsuleTrack(colorScheme))
                    .frame(width: 48, height: 48)
                Image(systemName: viewModel.showPinnedRecordingsOnly ? "star" : "video")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            Text(
                viewModel.searchText.isEmpty
                    ? (viewModel.showPinnedRecordingsOnly ? "还没有收藏的录屏" : "还没有录屏历史")
                    : "没有匹配的录屏记录"
            )
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)

            if viewModel.searchText.isEmpty && !viewModel.showPinnedRecordingsOnly {
                Text("点上方「开始录屏」或按 \(settings.recordingShortcut.displayString) 录制，结束后自动收纳在这里，随时回看裁切与拖出发送")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Single Recording Row

private struct RecordingHistoryRowView: View {
    let item: RecordingHistoryItem
    let index: Int
    let isSelected: Bool
    let onOpenPreview: () -> Void
    let onCopy: () -> Void
    let onSaveAs: () -> Void
    let onTogglePin: () -> Void
    let onRevealInFinder: () -> Void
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
                AsyncRecordingThumbnail(item: item)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if item.isPinned {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                        }
                        Text(item.displayTitle)
                            .font(LiquidGlassType.body)
                            .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    HStack(spacing: 5) {
                        Text(item.resolutionText)
                            .monospacedDigit()
                            .fixedSize()
                        Text("·")
                        Text("\(item.fps)fps")
                            .monospacedDigit()
                            .fixedSize()
                        Text("·")
                        Text(item.sizeText)
                            .monospacedDigit()
                            .fixedSize()
                        Text("·")
                        Text(item.relativeTimeText)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .font(LiquidGlassType.meta)
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RecordingRowNativeInteractionView(
                    item: item,
                    onClick: onOpenPreview,
                    onHoverChanged: { isContentHovered = $0 }
                )
            )

            Group {
                if isHovered || isSelected {
                    HStack(spacing: 2) {
                        RowMiniActionButton(systemImage: "play.circle.fill", tint: LiquidGlass.accentBottom, help: "预览与裁切 (⏎ / 空格)", action: onOpenPreview)
                        RowMiniActionButton(systemImage: "doc.on.doc", tint: .secondary, help: "复制视频到剪贴板 (⌘C)", action: onCopy)
                        RowMiniActionButton(systemImage: item.isPinned ? "star.fill" : "star", tint: item.isPinned ? .orange : .secondary, help: item.isPinned ? "取消收藏 (⌘P)" : "收藏置顶 (⌘P)", action: onTogglePin)
                        RowMiniActionButton(systemImage: "folder", tint: .secondary, help: "在 Finder 中显示", action: onRevealInFinder)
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
        .liquidGlassContextMenu {
            makeContextMenuEntries()
        }
    }

    private func makeContextMenuEntries() -> [GlassMenuEntry] {
        [
            .item(id: "preview", title: "预览与裁切", systemImage: "play.circle.fill", role: .accent, action: onOpenPreview),
            .item(id: "copy", title: "复制视频到剪贴板", systemImage: "doc.on.doc", action: onCopy),
            .item(id: "saveAs", title: "另存为 MP4…", systemImage: "square.and.arrow.down", action: onSaveAs),
            .divider(id: "d1"),
            .item(id: "finder", title: "在 Finder 中显示", systemImage: "folder", action: onRevealInFinder),
            .item(
                id: "pin",
                title: item.isPinned ? "取消收藏" : "收藏置顶",
                systemImage: item.isPinned ? "star.slash" : "star",
                action: onTogglePin
            ),
            .divider(id: "d2"),
            .item(id: "delete", title: "删除此录屏", systemImage: "trash", role: .destructive, action: onDelete)
        ]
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

private struct AsyncRecordingThumbnail: View {
    let item: RecordingHistoryItem
    @State private var thumb: NSImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.24))

                if let display = thumb ?? RecordingHistoryStore.shared.cachedThumbnail(for: item) {
                    Image(nsImage: display)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "video.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                }

                // 轻柔的中心播放微标
                Circle()
                    .fill(Color.black.opacity(0.38))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 0.7)
                    )
            }
            .frame(width: 72, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.65)
            )

            Text(item.durationText)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(3)
        }
        .onAppear {
            if thumb == nil, RecordingHistoryStore.shared.cachedThumbnail(for: item) == nil {
                RecordingHistoryStore.shared.loadThumbnailAsync(for: item) { loaded in
                    self.thumb = loaded
                }
            }
        }
    }
}

/// 录屏历史行原生 AppKit 交互层：支持点击打开预览与裁切 + 原生 CoreDrag 跨应用直接拖出 MP4 视频文件
private struct RecordingRowNativeInteractionView: NSViewRepresentable {
    let item: RecordingHistoryItem
    let onClick: () -> Void
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> RecordingRowInteractionNSView {
        let view = RecordingRowInteractionNSView()
        sync(view)
        return view
    }

    func updateNSView(_ nsView: RecordingRowInteractionNSView, context: Context) {
        sync(nsView)
    }

    private func sync(_ view: RecordingRowInteractionNSView) {
        view.item = item
        view.onClick = onClick
        view.onHoverChanged = onHoverChanged
    }

    final class RecordingRowInteractionNSView: NSView, NSDraggingSource {
        var item: RecordingHistoryItem?
        var onClick: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?

        private var mouseDownPoint: NSPoint = .zero
        private var mouseDownEvent: NSEvent?
        private var didStartDrag = false
        private var trackingArea: NSTrackingArea?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
        }

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = event.locationInWindow
            mouseDownEvent = event
            didStartDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, let item, item.fileExists else { return }
            let dx = event.locationInWindow.x - mouseDownPoint.x
            let dy = event.locationInWindow.y - mouseDownPoint.y
            guard hypot(dx, dy) >= 4.5 else { return }

            didStartDrag = true
            LiquidGlassContextMenuController.shared.dismiss()

            let url = item.fileURL
            let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
            let preview = makeVideoDragPreview(for: item)
            let localCursor = convert(event.locationInWindow, from: nil)
            let frame = NSRect(
                x: localCursor.x - preview.size.width * 0.5,
                y: localCursor.y - preview.size.height * 0.5,
                width: preview.size.width,
                height: preview.size.height
            )
            draggingItem.setDraggingFrame(frame, contents: preview)
            beginDraggingSession(with: [draggingItem], event: mouseDownEvent ?? event, source: self)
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
            context == .outsideApplication ? .copy : [.copy, .generic]
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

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

        private func makeVideoDragPreview(for item: RecordingHistoryItem) -> NSImage {
            if let source = RecordingHistoryStore.shared.cachedThumbnail(for: item) {
                let dst = NSSize(width: 96, height: 58)
                let out = NSImage(size: dst)
                out.lockFocus()
                let rect = NSRect(origin: .zero, size: dst)
                let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
                path.addClip()
                source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.96)
                NSColor.white.withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1.4
                path.stroke()
                out.unlockFocus()
                return out
            }
            let icon = NSWorkspace.shared.icon(forFile: item.filePath)
            icon.size = NSSize(width: 48, height: 48)
            return icon
        }
    }
}
