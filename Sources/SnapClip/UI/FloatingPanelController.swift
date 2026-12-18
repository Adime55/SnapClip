import AppKit
import ApplicationServices
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case clipboard
    case phrases
    case recordings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clipboard: return "剪贴板"
        case .phrases: return "快捷短语"
        case .recordings: return "屏幕录制"
        }
    }

    var systemImage: String {
        switch self {
        case .clipboard: return "clipboard"
        case .phrases: return "text.bubble"
        case .recordings: return "record.circle"
        }
    }

    func cycled(delta: Int) -> PanelTab {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .clipboard }
        return all[(idx + delta + all.count) % all.count]
    }
}

final class PanelViewModel: ObservableObject {
    @Published var activeTab: PanelTab = .phrases
    @Published var searchText: String = ""
    @Published var isPinned: Bool = false
    @Published var selectedClipboardFilter: ClipboardFilter = .all
    @Published var selectedPhraseGroupId: String? = nil
    @Published var showPinnedRecordingsOnly: Bool = false
    @Published var selectedIndex: Int = 0
    @Published var previewItem: ClipboardItem? = nil
    @Published var previewAutoStartOCR: Bool = false
    @Published var previewPhrase: PhraseItem? = nil
    @Published var toastMessage: String? = nil

    @Published var showPhraseEditor: Bool = false
    @Published var editingPhrase: PhraseItem? = nil
    @Published var prefillPhraseTitle: String? = nil
    @Published var prefillPhraseContent: String? = nil
    @Published var showGroupManager: Bool = false

    @Published var searchFocusTrigger: Int = 0
    @Published var editorSaveTrigger: Int = 0

    // 快捷短语顶部极速快添栏状态（输入即存，无需弹窗）
    @Published var quickAddText: String = ""
    @Published var isQuickAddFocused: Bool = false
    @Published var quickAddFocusTrigger: Int = 0
    @Published var quickAddBlurTrigger: Int = 0
    @Published var quickAddSubmitTrigger: Int = 0

    private var toastHideWork: DispatchWorkItem?

    var hasEditorModal: Bool {
        showPhraseEditor || showGroupManager
    }

    func openNewPhraseEditor(prefillTitle: String? = nil, prefillContent: String? = nil) {
        ensureValidSelectedGroup()
        previewItem = nil
        previewAutoStartOCR = false
        previewPhrase = nil
        showGroupManager = false
        editingPhrase = nil
        prefillPhraseTitle = prefillTitle
        prefillPhraseContent = prefillContent
        showPhraseEditor = true
    }

    func openEditPhraseEditor(_ item: PhraseItem) {
        previewItem = nil
        previewPhrase = nil
        showGroupManager = false
        prefillPhraseTitle = nil
        prefillPhraseContent = nil
        editingPhrase = item
        showPhraseEditor = true
    }

    func dismissEditorModals() {
        showPhraseEditor = false
        editingPhrase = nil
        prefillPhraseTitle = nil
        prefillPhraseContent = nil
        showGroupManager = false
    }

    func showToast(_ message: String) {
        DispatchQueue.main.async {
            self.toastHideWork?.cancel()
            self.toastMessage = message
            let work = DispatchWorkItem { [weak self] in
                self?.toastMessage = nil
            }
            self.toastHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
        }
    }

    func ensureValidSelectedGroup() {
        let groups = PhraseStore.shared.groups
        if let current = selectedPhraseGroupId, groups.contains(where: { $0.id == current }) {
            return
        }
        selectedPhraseGroupId = groups.first?.id
    }

    func currentClipboardItems() -> [ClipboardItem] {
        ClipboardMonitor.shared.filteredItems(filter: selectedClipboardFilter, query: searchText)
    }

    func currentPhraseItems() -> [PhraseItem] {
        ensureValidSelectedGroup()
        return PhraseStore.shared.filteredItems(groupId: selectedPhraseGroupId, query: searchText)
    }

    func currentRecordingItems() -> [RecordingHistoryItem] {
        RecordingHistoryStore.shared.filteredItems(pinnedOnly: showPinnedRecordingsOnly, query: searchText)
    }
}

/// 关键修复：确保非激活浮窗在第一次点击/双击时绝不吞掉鼠标事件，且绝不把列表/控件拖拽误当成拖窗口
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// 显式指定非 _Tt 前缀的 ObjC 类名：彻底消除 panel.animator() 触发 libswiftCore 遍历全进程 Swift 类型描述符导致的 230ms 主线程卡顿！
@objc(SnapClipFloatingPanel)
final class NonactivatingFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 根治 .nonactivatingPanel 在未激活态无法走 NSApp.mainMenu 的 AppKit 坑：
    /// 显式把 ⌘V/⌘C/⌘X/⌘A/⌘Z/⇧⌘Z 直接派发到当前活跃的文本框 firstResponder
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 正在录制短语专属快捷键时绝不拦截 ⌘V/⌘C/⌘X/⌘A/⌘Z，完整交给录制器捕获
        if ShortcutRecorderSession.shared.isRecording || HotkeyManager.shared.isSuspended {
            return false
        }
        if Self.dispatchStandardEditShortcut(event, in: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func dispatchStandardEditShortcut(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command || mods == [.command, .shift] else { return false }
        guard let responder = window.firstResponder else { return false }

        // 仅当焦点处于文本控件内时拦截标准编辑键（避免吞掉外层列表的 ⌘C）
        let isTextInput = (responder is NSText) || (responder is NSTextField)
        guard isTextInput else { return false }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let action: Selector?
        switch (mods, key) {
        case (.command, "v"): action = #selector(NSText.paste(_:))
        case (.command, "c"): action = #selector(NSText.copy(_:))
        case (.command, "x"): action = #selector(NSText.cut(_:))
        case (.command, "a"): action = #selector(NSText.selectAll(_:))
        case (.command, "z"): action = Selector(("undo:"))
        case ([.command, .shift], "z"): action = Selector(("redo:"))
        default: action = nil
        }

        guard let action else { return false }
        if responder.tryToPerform(action, with: window) {
            return true
        }
        return NSApp.sendAction(action, to: nil, from: window)
    }
}

final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let shared = FloatingPanelController()

    let viewModel = PanelViewModel()

    private var panel: NonactivatingFloatingPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private let sizeDefaultsKey = "snapclip.panel.lastSize.v2"
    private var isAnimatingOut = false
    private var lastClickPasteItemKey: String?
    private var lastClickPasteTimestamp: TimeInterval = 0

    /// 可单元测试的「单击/双击并存防连粘」不变量：
    /// 同一条目在 380ms 内二次点击（例如习惯性双击或固定窗口连点）自动去重，避免把同一句话粘贴两遍；不同条目立刻放行
    static func shouldSuppressDuplicateClickPaste(
        lastKey: String?,
        lastTimestamp: TimeInterval,
        nextKey: String,
        now: TimeInterval,
        threshold: TimeInterval = 0.38
    ) -> Bool {
        guard let lastKey, lastKey == nextKey else { return false }
        let delta = now - lastTimestamp
        return delta >= 0 && delta < threshold
    }

    private func allowClickPaste(itemKey: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if Self.shouldSuppressDuplicateClickPaste(
            lastKey: lastClickPasteItemKey,
            lastTimestamp: lastClickPasteTimestamp,
            nextKey: itemKey,
            now: now
        ) {
            return false
        }
        lastClickPasteItemKey = itemKey
        lastClickPasteTimestamp = now
        return true
    }

    private override init() {
        super.init()
        FocusPasteEngine.shared.onToast = { [weak self] msg in
            self?.viewModel.showToast(msg)
        }
    }

    var isVisible: Bool {
        (panel?.isVisible ?? false) && !isAnimatingOut
    }

    var panelFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    /// 后台预热浮窗视图树，让首次快捷键唤出也达到单帧直出体验
    func warmUpIfNeeded() {
        _ = ensurePanel()
    }

    func toggle(tab: PanelTab) {
        if isVisible {
            LiquidGlassContextMenuController.shared.dismiss()
            ClipboardHoverPreviewController.shared.hideImmediately()
            LiquidGlassTooltipController.shared.hideImmediately()
            if viewModel.activeTab == tab && !viewModel.isPinned && !viewModel.hasEditorModal {
                hideAnimated()
                return
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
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
            panel?.makeKey()
            return
        }

        show(tab: tab)
    }

    func show(tab: PanelTab) {
        FocusPasteEngine.shared.capturePreviousApp()
        PermissionsService.shared.refreshAsync()

        viewModel.activeTab = tab
        viewModel.searchText = ""
        viewModel.quickAddText = ""
        viewModel.isQuickAddFocused = false
        viewModel.selectedIndex = 0
        viewModel.previewItem = nil
        viewModel.previewAutoStartOCR = false
        viewModel.previewPhrase = nil
        viewModel.dismissEditorModals()
        if tab == .phrases {
            viewModel.ensureValidSelectedGroup()
        } else if tab == .recordings {
            RecordingHistoryStore.shared.reloadAsync()
        }

        let panel = ensurePanel()
        isAnimatingOut = false
        let targetOrigin = computeTargetOrigin(for: panel)

        // 轻盈从下向上浮出（GPU 合成 0.14s，零卡顿）
        panel.alphaValue = 0.0
        panel.setFrameOrigin(NSPoint(x: targetOrigin.x, y: targetOrigin.y - 8))
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()

        // 打开即搜：自动聚焦搜索框，第一下敲中文/英文即可直接过滤，同时保留 ↑↓←→/空格/回车 列表快捷键
        DispatchQueue.main.async { [weak self] in
            self?.viewModel.searchFocusTrigger += 1
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrameOrigin(targetOrigin)
        }
    }

    /// 从菜单栏、剪贴板或 OCR 一键打开「新建快捷短语」弹窗并预填内容
    func showNewPhraseEditor(prefillTitle: String? = nil, prefillContent: String? = nil) {
        if !isVisible {
            show(tab: .phrases)
        } else {
            viewModel.activeTab = .phrases
            panel?.makeKey()
        }
        viewModel.openNewPhraseEditor(prefillTitle: prefillTitle, prefillContent: prefillContent)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 强制让浮窗重获键盘焦点（修复右键菜单关闭后 .nonactivatingPanel 丢失 KeyWindow 的系统坑）
    func ensureKeyFocus() {
        guard let panel, panel.isVisible else { return }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// 粘贴前立即 0ms 退场，保证目标应用瞬间拿回焦点
    func hideIfVisible() {
        LiquidGlassContextMenuController.shared.dismiss()
        ClipboardHoverPreviewController.shared.hideImmediately()
        LiquidGlassTooltipController.shared.hideImmediately()
        guard let panel else { return }
        ShortcutRecorderSession.shared.stop()
        if HotkeyManager.shared.isSuspended {
            HotkeyManager.shared.resume()
        }
        isAnimatingOut = false
        viewModel.isQuickAddFocused = false
        viewModel.previewItem = nil
        viewModel.previewAutoStartOCR = false
        viewModel.previewPhrase = nil
        viewModel.dismissEditorModals()
        panel.alphaValue = 1.0
        if panel.isVisible {
            panel.orderOut(nil)
        }
        removeMonitors()
    }

    /// 手动 Esc / 点外部关闭时的柔和淡出
    func hideAnimated() {
        LiquidGlassContextMenuController.shared.dismiss()
        ClipboardHoverPreviewController.shared.hideImmediately()
        LiquidGlassTooltipController.shared.hideImmediately()
        guard let panel, panel.isVisible, !isAnimatingOut else { return }
        ShortcutRecorderSession.shared.stop()
        if HotkeyManager.shared.isSuspended {
            HotkeyManager.shared.resume()
        }
        isAnimatingOut = true
        viewModel.isQuickAddFocused = false
        viewModel.previewItem = nil
        viewModel.previewAutoStartOCR = false
        viewModel.previewPhrase = nil
        viewModel.dismissEditorModals()
        removeMonitors()

        let currentOrigin = panel.frame.origin
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.11
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
            panel.animator().setFrameOrigin(NSPoint(x: currentOrigin.x, y: currentOrigin.y - 5))
        }, completionHandler: { [weak self] in
            guard let self, self.isAnimatingOut else { return }
            self.isAnimatingOut = false
            panel.orderOut(nil)
            panel.alphaValue = 1.0
        })
    }

    func pasteClipboardItem(_ item: ClipboardItem, fromClick: Bool = false) {
        if fromClick && !allowClickPaste(itemKey: "clip:\(item.id)") {
            return
        }
        LiquidGlassContextMenuController.shared.dismiss()
        ClipboardHoverPreviewController.shared.hideImmediately()
        let dismiss: () -> Void = { [weak self] in
            guard let self, !self.viewModel.isPinned else { return }
            self.hideIfVisible()
        }
        switch item.kind {
        case .text, .link:
            FocusPasteEngine.shared.pasteText(item.textContent, restoreAfter: false, dismissPanel: dismiss)
        case .image:
            if let url = item.imageURL, FileManager.default.fileExists(atPath: url.path) {
                FocusPasteEngine.shared.pasteImageFile(at: url, dismissPanel: dismiss)
            } else if let img = ClipboardMonitor.shared.fullImage(for: item) {
                FocusPasteEngine.shared.pasteImage(img, dismissPanel: dismiss)
            } else {
                viewModel.showToast("原图文件不存在")
            }
        case .file:
            FocusPasteEngine.shared.pasteFiles(item.filePaths, dismissPanel: dismiss)
        }
    }

    func copyClipboardItem(_ item: ClipboardItem) {
        switch item.kind {
        case .text, .link:
            FocusPasteEngine.shared.copyText(item.textContent, transient: true)
        case .image:
            if let url = item.imageURL, FileManager.default.fileExists(atPath: url.path) {
                _ = FocusPasteEngine.shared.copyImageFile(at: url, transient: true)
            } else if let img = ClipboardMonitor.shared.fullImage(for: item) {
                FocusPasteEngine.shared.copyImage(img, transient: true)
            }
        case .file:
            FocusPasteEngine.shared.copyFiles(item.filePaths, transient: true)
        }
        SoundEffectPlayer.shared.play(.copy)
        viewModel.showToast("已复制到剪贴板")
    }

    func saveClipboardItemAsPhrase(_ item: ClipboardItem) {
        guard item.kind == .text || item.kind == .link else { return }
        let suggestedTitle: String
        if item.kind == .link, let host = URL(string: item.textContent.trimmingCharacters(in: .whitespacesAndNewlines))?.host {
            suggestedTitle = host
        } else {
            suggestedTitle = ""
        }
        viewModel.activeTab = .phrases
        viewModel.openNewPhraseEditor(prefillTitle: suggestedTitle, prefillContent: item.textContent)
        NSApp.activate(ignoringOtherApps: true)
    }

    func pastePhraseItem(_ item: PhraseItem, fromClick: Bool = false) {
        if fromClick && !allowClickPaste(itemKey: "phrase:\(item.id)") {
            return
        }
        LiquidGlassContextMenuController.shared.dismiss()
        ClipboardHoverPreviewController.shared.hideImmediately()
        let currentClipboard = NSPasteboard.general.string(forType: .string)
        let expanded = PhraseTemplateExpander.expand(item.content, clipboardText: currentClipboard)
        let restore = AppSettings.shared.restoreClipboardAfterPhrasePaste
        FocusPasteEngine.shared.pasteText(expanded, restoreAfter: restore) { [weak self] in
            guard let self, !self.viewModel.isPinned else { return }
            self.hideIfVisible()
        }
    }

    /// 全局按下某条短语的专属快捷键：不弹浮窗、等物理修饰键松开防串键，直接填入当前输入框
    func pastePhraseFromGlobalHotkey(_ item: PhraseItem) {
        let wasVisible = isVisible
        FocusPasteEngine.shared.capturePreviousApp()
        let currentClipboard = NSPasteboard.general.string(forType: .string)
        let expanded = PhraseTemplateExpander.expand(item.content, clipboardText: currentClipboard)
        let restore = AppSettings.shared.restoreClipboardAfterPhrasePaste

        guard PermissionsService.shared.requestAccessibility(prompt: false) else {
            FocusPasteEngine.shared.copyText(expanded, transient: false)
            SoundEffectPlayer.shared.play(.copy)
            ScreenToastHUD.shared.show("已复制「\(item.displayTitle)」（开启辅助功能后可自动填入）", systemImage: "doc.on.doc.fill")
            return
        }

        FocusPasteEngine.shared.pasteText(
            expanded,
            restoreAfter: restore,
            waitForModifiersRelease: true
        ) { [weak self] in
            if wasVisible, let self, !self.viewModel.isPinned {
                self.hideIfVisible()
            }
        }
        ScreenToastHUD.shared.show("已填入「\(item.displayTitle)」", systemImage: "bolt.fill", duration: 0.95)
    }

    func copyPhraseItem(_ item: PhraseItem) {
        let currentClipboard = NSPasteboard.general.string(forType: .string)
        let expanded = PhraseTemplateExpander.expand(item.content, clipboardText: currentClipboard)
        FocusPasteEngine.shared.copyText(expanded, transient: false)
        SoundEffectPlayer.shared.play(.copy)
        viewModel.showToast("已复制短语")
    }

    func previewRecordingItem(_ item: RecordingHistoryItem, fromClick: Bool = false) {
        if fromClick && !allowClickPaste(itemKey: "rec:\(item.id)") {
            return
        }
        LiquidGlassContextMenuController.shared.dismiss()
        ClipboardHoverPreviewController.shared.hideImmediately()
        guard item.fileExists else {
            RecordingHistoryStore.shared.reload()
            viewModel.showToast("该录屏文件已被移除")
            return
        }
        if !viewModel.isPinned {
            hideIfVisible()
        }
        Task { @MainActor in
            RecordingPreviewWindowController.shared.show(historyItem: item, isNewlyRecorded: false)
        }
    }

    func copyRecordingItem(_ item: RecordingHistoryItem) {
        guard item.fileExists else {
            RecordingHistoryStore.shared.reload()
            viewModel.showToast("该录屏文件已被移除")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        if pb.writeObjects([item.fileURL as NSURL]) {
            ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
            SoundEffectPlayer.shared.play(.copy)
            viewModel.showToast("已复制录屏视频，可直接 ⌘V 粘贴")
        } else {
            viewModel.showToast("复制录屏失败")
        }
    }

    func saveRecordingItemAs(_ item: RecordingHistoryItem) {
        guard item.fileExists else {
            RecordingHistoryStore.shared.reload()
            viewModel.showToast("该录屏文件已被移除")
            return
        }
        let panel = NSSavePanel()
        panel.title = "另存为录屏视频"
        panel.nameFieldStringValue = item.filename
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        let defaultDir = URL(fileURLWithPath: AppSettings.shared.recordingSaveDirectory, isDirectory: true)
        if FileManager.default.fileExists(atPath: defaultDir.path) {
            panel.directoryURL = defaultDir
        }
        NSApp.activate()
        if panel.runModal() == .OK, let dest = panel.url {
            AppSettings.shared.recordingSaveDirectory = dest.deletingLastPathComponent().path
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: item.fileURL, to: dest)
                SoundEffectPlayer.shared.play(.saveOrOCR)
                viewModel.showToast("已保存到 \(dest.lastPathComponent)")
            } catch {
                viewModel.showToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Panel Setup

    private func ensurePanel() -> NonactivatingFloatingPanel {
        if let panel { return panel }

        let savedSize = loadSavedSize()
        let p = NonactivatingFloatingPanel(
            contentRect: NSRect(origin: .zero, size: savedSize),
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.becomesKeyOnlyIfNeeded = false
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.sharingType = .readOnly
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.minSize = NSSize(width: 536, height: 388)
        p.maxSize = NSSize(width: 820, height: 860)
        // 关键修复：禁止整个窗口背景劫持拖拽，仅允许顶部标题栏空白区通过 WindowDragAreaView 拖动窗口，
        // 彻底放行剪贴板图片拖出与快捷短语拖拽排序！
        p.isMovableByWindowBackground = false
        p.isReleasedWhenClosed = false
        p.delegate = self

        let rootView = UnifiedPanelView(
            viewModel: viewModel,
            onPasteClipboard: { [weak self] item in self?.pasteClipboardItem(item, fromClick: true) },
            onCopyClipboard: { [weak self] item in self?.copyClipboardItem(item) },
            onSaveClipboardAsPhrase: { [weak self] item in self?.saveClipboardItemAsPhrase(item) },
            onPastePhrase: { [weak self] item in self?.pastePhraseItem(item, fromClick: true) },
            onCopyPhrase: { [weak self] item in self?.copyPhraseItem(item) },
            onStartScreenshot: { [weak self] in
                self?.hideIfVisible()
                ScreenshotCoordinator.shared.beginCapture()
            },
            onStartRecording: { [weak self] in
                self?.hideIfVisible()
                Task { @MainActor in
                    RecordingCoordinator.shared.toggleOrBegin()
                }
            },
            onStartFullScreenRecording: { [weak self] in
                self?.hideIfVisible()
                Task { @MainActor in
                    RecordingCoordinator.shared.startFullScreenImmediately()
                }
            },
            onPreviewRecording: { [weak self] item in self?.previewRecordingItem(item, fromClick: true) },
            onCopyRecording: { [weak self] item in self?.copyRecordingItem(item) },
            onSaveRecordingAs: { [weak self] item in self?.saveRecordingItemAs(item) },
            onOpenSettings: {
                SettingsWindowController.shared.show()
            },
            onClosePanel: { [weak self] in
                self?.hideAnimated()
            }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 22
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        p.contentView = hosting

        self.panel = p
        return p
    }

    /// 智能防遮挡定位：
    /// 优先浮在当前输入框 / 光标正上方（绝不遮住底部聊天输入框），仅当上方空间不足时自动翻到下方
    private func computeTargetOrigin(for panel: NSPanel) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let focusedInputRect = focusedInputBoxFrameInAppKit(on: targetScreen)
        return Self.computePanelOrigin(
            visibleFrame: visible,
            panelSize: panel.frame.size,
            mouse: mouse,
            focusedInputRect: focusedInputRect,
            followMouse: AppSettings.shared.followMouse
        )
    }

    /// 可单元测试的纯定位不变量函数：严格保证既不遮挡 AX 聚焦输入框，也不在 Electron/浏览器中下屏压住底部输入栏
    static func computePanelOrigin(
        visibleFrame visible: NSRect,
        panelSize size: NSSize,
        mouse: NSPoint,
        focusedInputRect: NSRect?,
        followMouse: Bool
    ) -> NSPoint {
        let margin: CGFloat = 14
        let gap: CGFloat = 14
        let bottomInputClearance = visible.minY + min(176, visible.height * 0.22)

        if !followMouse {
            let x = visible.midX - size.width / 2
            let y = max(bottomInputClearance, visible.minY + (visible.height - size.height) * 0.48)
            return NSPoint(
                x: min(max(visible.minX + margin, x), visible.maxX - size.width - margin).rounded(),
                y: min(max(visible.minY + margin, y), visible.maxY - size.height - margin).rounded()
            )
        }

        let desiredY: CGFloat
        if let box = focusedInputRect {
            // 有明确聚焦输入框时，严格围绕输入框避让（绝不让鼠标位置把浮窗重新拉回压住输入框）
            if box.maxY + gap + size.height <= visible.maxY - margin {
                desiredY = box.maxY + gap
            } else if box.minY - gap - size.height >= visible.minY + margin {
                desiredY = box.minY - gap - size.height
            } else {
                desiredY = visible.maxY - size.height - margin
            }
        } else {
            // 无 AX 输入框（如 Electron / 网页富文本）时按屏幕区域智能防遮挡：
            let topZoneThreshold = visible.minY + visible.height * 0.78
            if mouse.y >= topZoneThreshold {
                // 光标在顶部地址栏/工具栏附近：自然落在光标下方
                desiredY = max(bottomInputClearance, mouse.y - 44 - size.height)
            } else {
                // 光标在中下部区域：落在光标上方并硬保底清出底部 176pt 聊天输入框净空区
                let aboveCursor = max(mouse.y + 84 + gap, bottomInputClearance)
                if aboveCursor + size.height <= visible.maxY - margin {
                    desiredY = aboveCursor
                } else {
                    desiredY = max(bottomInputClearance, visible.maxY - size.height - margin)
                }
            }
        }

        let desiredX = mouse.x - size.width * 0.42
        let clampedX = min(max(visible.minX + margin, desiredX), visible.maxX - size.width - margin)
        let clampedY = min(max(visible.minY + margin, desiredY), visible.maxY - size.height - margin)
        return NSPoint(x: clampedX.rounded(), y: clampedY.rounded())
    }

    /// 通过辅助功能读取当前聚焦输入框在 AppKit 全局坐标系中的矩形（仅在尺寸符合真实输入框时采纳）
    private func focusedInputBoxFrameInAppKit(on screen: NSScreen?) -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focused = focusedObj,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        let element = focused as! AXUIElement

        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posRef = posVal, let sizeRef = sizeVal,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else {
            return nil
        }

        // 只采纳真实输入框高度（18~220pt），跳过整个 WebView / 窗口容器
        guard sz.height >= 18, sz.height <= 220, sz.width >= 40 else { return nil }

        // Quartz 全局坐标原点在主屏左上角，需换算为 AppKit 左下角坐标
        let mainScreenHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? CGDisplayBounds(CGMainDisplayID()).height
        let appKitY = mainScreenHeight - pt.y - sz.height
        let rect = NSRect(x: pt.x, y: appKitY, width: sz.width, height: sz.height)

        if let screen, !screen.frame.intersects(rect) {
            return nil
        }
        return rect
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel else { return }
        let size = panel.frame.size
        UserDefaults.standard.set([Double(size.width), Double(size.height)], forKey: sizeDefaultsKey)
    }

    private func loadSavedSize() -> NSSize {
        if let arr = UserDefaults.standard.array(forKey: sizeDefaultsKey) as? [Double], arr.count == 2 {
            let w = min(max(536, arr[0]), 820)
            let h = min(max(388, arr[1]), 860)
            return NSSize(width: w, height: h)
        }
        // 黄金宽矮三栏浮窗尺寸：宽敞容纳「剪贴板 / 快捷短语 / 屏幕录制」与搜索框，停靠输入框上方绝不遮挡
        return NSSize(width: 576, height: 436)
    }

    // MARK: - Outside Click & Keyboard Navigation

    private func installMonitors() {
        removeMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible, !self.isAnimatingOut else { return }
            if self.viewModel.isPinned || self.viewModel.hasEditorModal || LiquidGlassContextMenuController.shared.isVisible {
                return
            }
            let clickLocation = NSEvent.mouseLocation
            if !panel.frame.contains(clickLocation) {
                DispatchQueue.main.async {
                    self.hideAnimated()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel { return event }
            return self.handlePanelKeyDown(event) ? nil : event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    /// 可单元测试的「打开即搜」按键分流不变量：
    /// 仅当搜索框为空且不在中文输入法组字期时，把 空格/←/→/⌘⌫ 交给列表快捷控制；一旦输入任意搜索词，立即归还给文本编辑
    static func shouldRouteEmptySearchShortcut(searchText: String, hasMarkedText: Bool) -> Bool {
        !hasMarkedText && searchText.isEmpty
    }

    /// 可单元测试的「极速快添栏」按键分流不变量：
    /// 聚焦在快添输入框时，绝不能把 Space / ← / → / ↑ / ↓ / ⌘⌫ 抢给列表，仅接管 Enter(保存) / Esc(清空或退焦) / ⌘F / ⌘N
    static func shouldPassThroughKeyToQuickAdd(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let mods = flags.intersection([.command, .shift, .option, .control])
        if keyCode == 53 && mods.isEmpty { return false } // Esc
        if (keyCode == 36 || keyCode == 76) && (mods.isEmpty || mods == .command) { return false } // Enter / ⌘Enter
        if keyCode == 3 && mods == .command { return false } // ⌘F 跳搜索
        if keyCode == 45 && mods == .command { return false } // ⌘N 展开完整编辑弹窗
        return true
    }

    private func handlePanelKeyDown(_ event: NSEvent) -> Bool {
        // 自定义液态玻璃右键菜单打开时，按 Esc 仅收起菜单而不连带关闭主浮窗
        if LiquidGlassContextMenuController.shared.isVisible {
            if event.keyCode == 53 {
                LiquidGlassContextMenuController.shared.dismiss()
                return true
            }
            LiquidGlassContextMenuController.shared.dismiss()
        }

        // 正在录制短语专属快捷键时把全部按键（含 Esc / ⌘组合键）完整交给 ShortcutRecorderSession
        if ShortcutRecorderSession.shared.isRecording || HotkeyManager.shared.isSuspended {
            return false
        }

        // 保护中文/日文等输入法组字期：只要有未上屏的拼音候选（hasMarkedText），绝不拦截任何按键！
        let activeTextView = panel?.firstResponder as? NSTextView
        let isComposingIME = activeTextView?.hasMarkedText() == true
        if isComposingIME {
            return false
        }

        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let canUseEmptySearchShortcuts = Self.shouldRouteEmptySearchShortcut(
            searchText: viewModel.searchText,
            hasMarkedText: isComposingIME
        )

        // 浮窗内嵌编辑弹窗活跃时：仅接管 Esc 关闭与 ⌘⏎ 快速保存，其余按键全部交给文本框
        if viewModel.hasEditorModal {
            if event.keyCode == 53 && flags.isEmpty {
                withAnimation(.easeOut(duration: 0.14)) {
                    viewModel.dismissEditorModals()
                }
                return true
            }
            if (event.keyCode == 36 || event.keyCode == 76) && flags == .command && viewModel.showPhraseEditor {
                viewModel.editorSaveTrigger += 1
                return true
            }
            return false
        }

        // 极速快添栏聚焦时：回车直接存入、⌘⏎ / ⌘N 展开完整编辑框、Esc 清空/退焦，其余输入与方向键全归文本框
        if viewModel.activeTab == .phrases && viewModel.isQuickAddFocused {
            if Self.shouldPassThroughKeyToQuickAdd(keyCode: event.keyCode, flags: flags) {
                return false
            }
            switch event.keyCode {
            case 53: // Esc
                if !viewModel.quickAddText.isEmpty {
                    viewModel.quickAddText = ""
                } else {
                    viewModel.isQuickAddFocused = false
                    viewModel.quickAddBlurTrigger += 1
                }
                return true
            case 36 where flags.isEmpty, 76 where flags.isEmpty: // Return / Enter 直接快添保存
                viewModel.quickAddSubmitTrigger += 1
                return true
            case 36 where flags == .command, 76 where flags == .command, 45 where flags == .command: // ⌘⏎ 或再按 ⌘N 展开完整编辑弹窗并带入草稿
                let draft = viewModel.quickAddText
                viewModel.quickAddText = ""
                viewModel.isQuickAddFocused = false
                viewModel.quickAddBlurTrigger += 1
                viewModel.openNewPhraseEditor(prefillContent: draft.isEmpty ? nil : draft)
                ensureKeyFocus()
                return true
            case 3 where flags == .command: // ⌘F 跳回搜索框
                viewModel.isQuickAddFocused = false
                viewModel.quickAddBlurTrigger += 1
                viewModel.searchFocusTrigger += 1
                return true
            default:
                return false
            }
        }

        switch event.keyCode {
        case 53: // Esc
            if viewModel.previewItem != nil {
                viewModel.previewItem = nil
            } else if viewModel.previewPhrase != nil {
                viewModel.previewPhrase = nil
            } else if !viewModel.searchText.isEmpty {
                viewModel.searchText = ""
            } else {
                hideAnimated()
            }
            return true

        case 3 where flags == .command: // Cmd+F 聚焦搜索框
            viewModel.searchFocusTrigger += 1
            return true

        case 45 where flags == .command && viewModel.activeTab == .phrases: // Cmd+N 直接聚焦极速快添栏（一步直填）
            ensureKeyFocus()
            viewModel.quickAddFocusTrigger += 1
            return true

        case 45 where flags == [.command, .shift] && viewModel.activeTab == .phrases: // Shift+Cmd+N 打开完整新建弹窗
            viewModel.openNewPhraseEditor()
            ensureKeyFocus()
            return true

        case 14 where flags == .command && viewModel.activeTab == .phrases: // Cmd+E 编辑当前短语
            let list = viewModel.currentPhraseItems()
            if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                viewModel.openEditPhraseEditor(list[viewModel.selectedIndex])
                NSApp.activate(ignoringOtherApps: true)
                return true
            }
            return false

        case 35 where flags == .command && (viewModel.activeTab == .clipboard || viewModel.activeTab == .recordings): // Cmd+P 收藏/取消收藏
            if viewModel.activeTab == .clipboard {
                let list = viewModel.currentClipboardItems()
                if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                    let target = list[viewModel.selectedIndex]
                    ClipboardMonitor.shared.togglePin(target)
                    viewModel.showToast(target.isPinned ? "已取消收藏" : "已收藏置顶")
                    return true
                }
            } else {
                let list = viewModel.currentRecordingItems()
                if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                    let target = list[viewModel.selectedIndex]
                    RecordingHistoryStore.shared.togglePin(target)
                    viewModel.showToast(target.isPinned ? "已取消收藏" : "已收藏置顶")
                    return true
                }
            }
            return false

        case 51 where flags == .command && canUseEmptySearchShortcuts && (viewModel.activeTab == .clipboard || viewModel.activeTab == .recordings): // Cmd+Backspace 删除记录
            if viewModel.activeTab == .clipboard {
                let list = viewModel.currentClipboardItems()
                if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                    ClipboardMonitor.shared.deleteItem(list[viewModel.selectedIndex])
                    viewModel.selectedIndex = max(0, min(viewModel.selectedIndex, list.count - 2))
                    viewModel.showToast("已删除该条记录")
                    return true
                }
            } else {
                let list = viewModel.currentRecordingItems()
                if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                    RecordingHistoryStore.shared.deleteItem(list[viewModel.selectedIndex])
                    viewModel.selectedIndex = max(0, min(viewModel.selectedIndex, list.count - 2))
                    viewModel.showToast("已删除该条录屏")
                    return true
                }
            }
            return false

        case 48 where flags.isEmpty || flags == .shift: // Tab / ⇧Tab 在三栏间循环切换
            LiquidGlassContextMenuController.shared.dismiss()
            ClipboardHoverPreviewController.shared.hideImmediately()
            viewModel.isQuickAddFocused = false
            let delta = flags == .shift ? -1 : 1
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                viewModel.activeTab = viewModel.activeTab.cycled(delta: delta)
            }
            viewModel.selectedIndex = 0
            viewModel.previewItem = nil
            viewModel.previewAutoStartOCR = false
            viewModel.previewPhrase = nil
            if viewModel.activeTab == .phrases {
                viewModel.ensureValidSelectedGroup()
            } else if viewModel.activeTab == .recordings {
                RecordingHistoryStore.shared.reloadAsync()
            }
            return true

        case 123 where flags.isEmpty && canUseEmptySearchShortcuts && viewModel.previewItem == nil && viewModel.previewPhrase == nil: // Left 切换上一分组/分类
            switchCategory(delta: -1)
            return true

        case 124 where flags.isEmpty && canUseEmptySearchShortcuts && viewModel.previewItem == nil && viewModel.previewPhrase == nil: // Right 切换下一分组/分类
            switchCategory(delta: 1)
            return true

        case 126: // Up
            let count = activeItemCount()
            if count > 0 {
                viewModel.selectedIndex = max(0, viewModel.selectedIndex - 1)
            }
            return true

        case 125: // Down
            let count = activeItemCount()
            if count > 0 {
                viewModel.selectedIndex = min(count - 1, viewModel.selectedIndex + 1)
            }
            return true

        case 36, 76: // Return / Enter
            if let preview = viewModel.previewItem {
                if activeTextView != nil {
                    return false
                }
                viewModel.previewItem = nil
                viewModel.previewAutoStartOCR = false
                pasteClipboardItem(preview)
            } else if let preview = viewModel.previewPhrase {
                viewModel.previewPhrase = nil
                pastePhraseItem(preview)
            } else {
                pasteSelectedItem()
            }
            return true

        case 8 where flags == .command: // Cmd+C：搜索框内有选中文本时走原生复制，否则复制当前高亮行
            if let textView = activeTextView, textView.selectedRange().length > 0 {
                return false
            }
            if let preview = viewModel.previewItem {
                copyClipboardItem(preview)
            } else if let preview = viewModel.previewPhrase {
                copyPhraseItem(preview)
            } else {
                copySelectedItem()
            }
            return true

        case 49 where flags.isEmpty: // Space 预览（搜索框为空时直接预览，有搜索词时正常输入空格）
            if !canUseEmptySearchShortcuts {
                return false
            }
            switch viewModel.activeTab {
            case .clipboard:
                if viewModel.previewItem != nil {
                    viewModel.previewItem = nil
                } else {
                    let list = viewModel.currentClipboardItems()
                    if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                        viewModel.previewItem = list[viewModel.selectedIndex]
                    }
                }
            case .phrases:
                if viewModel.previewPhrase != nil {
                    viewModel.previewPhrase = nil
                } else {
                    let list = viewModel.currentPhraseItems()
                    if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                        viewModel.previewPhrase = list[viewModel.selectedIndex]
                    }
                }
            case .recordings:
                let list = viewModel.currentRecordingItems()
                if viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count {
                    previewRecordingItem(list[viewModel.selectedIndex])
                }
            }
            return true

        default:
            return false
        }
    }

    private func switchCategory(delta: Int) {
        switch viewModel.activeTab {
        case .clipboard:
            let all = ClipboardFilter.allCases
            guard let idx = all.firstIndex(of: viewModel.selectedClipboardFilter) else { return }
            let nextIdx = (idx + delta + all.count) % all.count
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                viewModel.selectedClipboardFilter = all[nextIdx]
            }
            viewModel.selectedIndex = 0
        case .phrases:
            guard viewModel.searchText.isEmpty else { return }
            let groups = PhraseStore.shared.groups
            guard groups.count > 1 else { return }
            let currentIdx = groups.firstIndex(where: { $0.id == viewModel.selectedPhraseGroupId }) ?? 0
            let nextIdx = (currentIdx + delta + groups.count) % groups.count
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                viewModel.selectedPhraseGroupId = groups[nextIdx].id
            }
            viewModel.selectedIndex = 0
        case .recordings:
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                viewModel.showPinnedRecordingsOnly.toggle()
            }
            viewModel.selectedIndex = 0
        }
    }

    private func activeItemCount() -> Int {
        switch viewModel.activeTab {
        case .clipboard:
            return viewModel.currentClipboardItems().count
        case .phrases:
            return viewModel.currentPhraseItems().count
        case .recordings:
            return viewModel.currentRecordingItems().count
        }
    }

    private func pasteSelectedItem() {
        switch viewModel.activeTab {
        case .clipboard:
            let list = viewModel.currentClipboardItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            pasteClipboardItem(list[viewModel.selectedIndex])
        case .phrases:
            let list = viewModel.currentPhraseItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            pastePhraseItem(list[viewModel.selectedIndex])
        case .recordings:
            let list = viewModel.currentRecordingItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            previewRecordingItem(list[viewModel.selectedIndex])
        }
    }

    private func copySelectedItem() {
        switch viewModel.activeTab {
        case .clipboard:
            let list = viewModel.currentClipboardItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            copyClipboardItem(list[viewModel.selectedIndex])
        case .phrases:
            let list = viewModel.currentPhraseItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            copyPhraseItem(list[viewModel.selectedIndex])
        case .recordings:
            let list = viewModel.currentRecordingItems()
            guard viewModel.selectedIndex >= 0 && viewModel.selectedIndex < list.count else { return }
            copyRecordingItem(list[viewModel.selectedIndex])
        }
    }
}
