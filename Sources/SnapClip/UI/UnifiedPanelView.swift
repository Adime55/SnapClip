import AppKit
import SwiftUI

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

struct UnifiedPanelView: View {
    @ObservedObject var viewModel: PanelViewModel
    @ObservedObject private var permissions = PermissionsService.shared
    @ObservedObject private var phraseStore = PhraseStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNamespace
    @FocusState private var isSearchFocused: Bool
    @State private var isRecordingActive: Bool = false

    let onPasteClipboard: (ClipboardItem) -> Void
    let onCopyClipboard: (ClipboardItem) -> Void
    let onSaveClipboardAsPhrase: (ClipboardItem) -> Void
    let onPastePhrase: (PhraseItem) -> Void
    let onCopyPhrase: (PhraseItem) -> Void
    let onStartScreenshot: () -> Void
    let onStartRecording: () -> Void
    let onStartFullScreenRecording: () -> Void
    let onPreviewRecording: (RecordingHistoryItem) -> Void
    let onCopyRecording: (RecordingHistoryItem) -> Void
    let onSaveRecordingAs: (RecordingHistoryItem) -> Void
    let onOpenSettings: () -> Void
    let onClosePanel: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            // 高清珠光液态玻璃底板：改用 .popover + 高纯度珠光层，保留通透质感同时让中文字形极度锐利不发虚
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
            LiquidGlass.panelTint(colorScheme)

            VStack(spacing: 0) {
                compactGlassHeader

                if !permissions.accessibilityGranted {
                    accessibilityBanner
                }

                Group {
                    switch viewModel.activeTab {
                    case .clipboard:
                        ClipboardTabView(
                            viewModel: viewModel,
                            onPaste: onPasteClipboard,
                            onCopy: onCopyClipboard,
                            onSaveAsPhrase: onSaveClipboardAsPhrase
                        )
                    case .phrases:
                        PhrasesTabView(
                            viewModel: viewModel,
                            onPaste: onPastePhrase,
                            onCopy: onCopyPhrase
                        )
                    case .recordings:
                        RecordingsTabView(
                            viewModel: viewModel,
                            onStartSelectionRecording: onStartRecording,
                            onStartFullScreenRecording: onStartFullScreenRecording,
                            onPreviewRecording: onPreviewRecording,
                            onCopyRecording: onCopyRecording,
                            onSaveRecordingAs: onSaveRecordingAs
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                footerHintBar
            }

            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(LiquidGlassActiveCapsule(glowRadius: 8))
                    .padding(.bottom, 34)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(20)
            }

            if let previewItem = viewModel.previewItem {
                ClipboardPreviewOverlay(
                    item: previewItem,
                    autoStartOCR: viewModel.previewAutoStartOCR,
                    onPaste: {
                        viewModel.previewItem = nil
                        viewModel.previewAutoStartOCR = false
                        onPasteClipboard(previewItem)
                    },
                    onCopy: {
                        onCopyClipboard(previewItem)
                    },
                    onCopyText: { recognizedText in
                        FocusPasteEngine.shared.copyText(recognizedText, transient: false)
                        SoundEffectPlayer.shared.play(.copy)
                        viewModel.showToast("已复制识别文字")
                    },
                    onPasteText: { recognizedText in
                        viewModel.previewItem = nil
                        viewModel.previewAutoStartOCR = false
                        FocusPasteEngine.shared.pasteText(recognizedText, restoreAfter: false) {
                            FloatingPanelController.shared.hideIfVisible()
                        }
                    },
                    onSaveAsPhrase: {
                        viewModel.previewItem = nil
                        viewModel.previewAutoStartOCR = false
                        onSaveClipboardAsPhrase(previewItem)
                    },
                    onSaveTextAsPhrase: { recognizedText in
                        viewModel.previewItem = nil
                        viewModel.previewAutoStartOCR = false
                        FloatingPanelController.shared.showNewPhraseEditor(prefillContent: recognizedText)
                    },
                    onClose: {
                        viewModel.previewItem = nil
                        viewModel.previewAutoStartOCR = false
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .zIndex(30)
            }

            if let previewPhrase = viewModel.previewPhrase {
                PhrasePreviewOverlay(
                    item: previewPhrase,
                    groupName: phraseStore.groupName(for: previewPhrase.groupId),
                    onPaste: {
                        viewModel.previewPhrase = nil
                        onPastePhrase(previewPhrase)
                    },
                    onCopy: {
                        onCopyPhrase(previewPhrase)
                    },
                    onEdit: {
                        viewModel.openEditPhraseEditor(previewPhrase)
                        NSApp.activate(ignoringOtherApps: true)
                    },
                    onClose: {
                        viewModel.previewPhrase = nil
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .zIndex(31)
            }

            // 全部改用内嵌 Liquid Glass 磨砂浮层弹窗：彻底根除系统 .sheet 的灰白方角与割裂质感
            if viewModel.showPhraseEditor {
                PhraseEditorModal(
                    existingItem: viewModel.editingPhrase,
                    defaultGroupId: viewModel.selectedPhraseGroupId ?? phraseStore.groups.first?.id ?? "",
                    prefillTitle: viewModel.prefillPhraseTitle,
                    prefillContent: viewModel.prefillPhraseContent,
                    saveTrigger: viewModel.editorSaveTrigger,
                    onSaved: { message in
                        viewModel.dismissEditorModals()
                        viewModel.showToast(message)
                    },
                    onDismiss: {
                        viewModel.dismissEditorModals()
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(40)
                .onAppear {
                    isSearchFocused = false
                    FloatingPanelController.shared.ensureKeyFocus()
                }
            }

            if viewModel.showGroupManager {
                GroupManagerModal(onDismiss: {
                    viewModel.showGroupManager = false
                    viewModel.ensureValidSelectedGroup()
                })
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(41)
                .onAppear {
                    isSearchFocused = false
                    FloatingPanelController.shared.ensureKeyFocus()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.1)
        )
        .onChange(of: viewModel.searchFocusTrigger) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: viewModel.activeTab) { _, _ in
            LiquidGlassContextMenuController.shared.dismiss()
            ClipboardHoverPreviewController.shared.hideImmediately()
        }
        .onChange(of: viewModel.previewItem?.id) { _, newValue in
            if newValue != nil {
                LiquidGlassContextMenuController.shared.dismiss()
                ClipboardHoverPreviewController.shared.hideImmediately()
            }
        }
        .onChange(of: viewModel.showPhraseEditor) { _, show in
            if show {
                LiquidGlassContextMenuController.shared.dismiss()
                ClipboardHoverPreviewController.shared.hideImmediately()
            }
        }
        .onChange(of: viewModel.showGroupManager) { _, show in
            if show {
                LiquidGlassContextMenuController.shared.dismiss()
                ClipboardHoverPreviewController.shared.hideImmediately()
            }
        }
        .onReceive(RecordingCoordinator.shared.$phase.removeDuplicates()) { phase in
            isRecordingActive = (phase == .recording)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: viewModel.toastMessage)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: viewModel.previewItem?.id)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: viewModel.previewPhrase?.id)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: viewModel.showPhraseEditor)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: viewModel.showGroupManager)
    }

    /// 紧凑精致单行顶栏：三合一液态发光分段胶囊（剪贴板 / 快捷短语 / 屏幕录制）+ 圆润搜索胶囊 + 轻盈线框图标
    private var compactGlassHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(PanelTab.allCases) { tab in
                    let active = viewModel.activeTab == tab
                    let isLiveRecordingTab = (tab == .recordings && isRecordingActive)
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                            viewModel.activeTab = tab
                        }
                        viewModel.selectedIndex = 0
                        viewModel.previewItem = nil
                        viewModel.previewPhrase = nil
                        if tab == .phrases {
                            viewModel.ensureValidSelectedGroup()
                        } else if tab == .recordings {
                            RecordingHistoryStore.shared.reloadAsync()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isLiveRecordingTab {
                                Circle()
                                    .fill(active ? Color.white : Color.red)
                                    .frame(width: 6.5, height: 6.5)
                            } else {
                                Image(systemName: tab.systemImage)
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(tab.title)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                                .fixedSize()
                        }
                        .foregroundStyle(
                            active
                                ? Color.white
                                : (isLiveRecordingTab ? Color.red : LiquidGlass.inkSecondary(colorScheme))
                        )
                        .padding(.horizontal, 9.5)
                        .frame(height: 27)
                        .background {
                            if active {
                                if isLiveRecordingTab {
                                    LiquidGlassActiveCapsule(
                                        tintTop: Color(red: 1.0, green: 0.36, blue: 0.38),
                                        tintBottom: Color(red: 0.86, green: 0.16, blue: 0.24),
                                        glowColor: Color.red,
                                        glowRadius: 9
                                    )
                                    .matchedGeometryEffect(id: "activePanelTab", in: tabNamespace)
                                } else {
                                    LiquidGlassActiveCapsule(glowRadius: 9)
                                        .matchedGeometryEffect(id: "activePanelTab", in: tabNamespace)
                                }
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                LiquidGlass.capsuleTrack(colorScheme),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.72), lineWidth: 0.75)
            )
            .fixedSize()

            // 纯白通透圆胶囊搜索框（支持 ⌘F 一键聚焦）
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isSearchFocused ? LiquidGlass.accentBottom : .secondary.opacity(0.8))

                TextField(searchPlaceholder, text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                .focused($isSearchFocused)
                .onChange(of: viewModel.searchText) { _, _ in
                    viewModel.selectedIndex = 0
                }

                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background(LiquidGlass.inputFieldFill(colorScheme), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(
                        isSearchFocused
                            ? LiquidGlass.accentGlow.opacity(0.68)
                            : LiquidGlass.hairline(colorScheme),
                        lineWidth: isSearchFocused ? 1.15 : 0.75
                    )
            )
            .shadow(
                color: isSearchFocused
                    ? LiquidGlass.accentGlow.opacity(0.14)
                    : Color.black.opacity(colorScheme == .dark ? 0.14 : 0.03),
                radius: isSearchFocused ? 6 : 4,
                y: 1
            )

            HStack(spacing: 2) {
                AppleGlassIconButton(
                    systemImage: "viewfinder",
                    help: "区域截图 (\(AppSettings.shared.screenshotShortcut.displayString))",
                    size: 28,
                    action: onStartScreenshot
                )
                AppleGlassIconButton(
                    systemImage: viewModel.isPinned ? "pin.fill" : "pin",
                    help: viewModel.isPinned ? "取消固定窗口" : "固定窗口不自动隐藏",
                    isActive: viewModel.isPinned,
                    size: 28,
                    action: { viewModel.isPinned.toggle() }
                )
                AppleGlassIconButton(
                    systemImage: "gearshape",
                    help: "偏好设置",
                    size: 28,
                    action: onOpenSettings
                )
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 7)
        .background(WindowDragAreaView())
    }

    private var searchPlaceholder: String {
        switch viewModel.activeTab {
        case .clipboard: return "搜索剪贴板…"
        case .phrases: return "搜索短语…"
        case .recordings: return "搜索录屏…"
        }
    }

    private var accessibilityBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 13.5))
            Text("开启「辅助功能」后，单击即可直接自动填入输入框")
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            LiquidGlassPrimaryButton(title: "去授权", compact: true) {
                PermissionsService.shared.requestAccessibility(prompt: true)
                PermissionsService.shared.openAccessibilitySettings()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.orange.opacity(0.24), lineWidth: 0.7)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private var footerHintBar: some View {
        let clickHint = settings.pasteClickMode == .doubleOnly ? "双击 / ⏎" : "单击或双击 / ⏎"
        return HStack(spacing: 10) {
            switch viewModel.activeTab {
            case .clipboard:
                KeycapHint(key: clickHint, label: "粘贴")
                KeycapHint(key: "拖拽", label: "发出图片")
                KeycapHint(key: "Space", label: "预览")
            case .phrases:
                KeycapHint(key: clickHint, label: "填入")
                KeycapHint(key: "Space", label: "全文")
                KeycapHint(key: "⌘N", label: "快添")
            case .recordings:
                KeycapHint(key: "单击 / ⏎", label: "预览裁切")
                KeycapHint(key: "拖拽", label: "发出视频")
                KeycapHint(key: "⌘C", label: "复制")
            }
            Spacer()
            KeycapHint(key: "Tab", label: "切换")
            KeycapHint(key: "Esc", label: "关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(LiquidGlass.hairline(colorScheme))
                .frame(height: 0.5)
        }
    }
}

struct AppleGlassIconButton: View {
    let systemImage: String
    let help: String
    var isActive: Bool = false
    var size: CGFloat = 29
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(
                    isActive
                        ? Color.white
                        : (isHovered ? Color.primary : Color.secondary)
                )
                .frame(width: size, height: size)
                .background {
                    if isActive {
                        LiquidGlassActiveCapsule(glowRadius: 6)
                    } else if isHovered {
                        Circle()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.85))
                            .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .glassTooltip(help)
    }
}

private struct KeycapHint: View {
    let key: String
    let label: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(LiquidGlassType.keycap)
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    LiquidGlass.codeChipFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.6)
                )
                .fixedSize()
            Text(label)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .fixedSize()
        }
    }
}
