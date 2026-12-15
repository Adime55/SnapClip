import AppKit
import SwiftUI

enum BilingualDisplayMode: String, CaseIterable, Identifiable {
    case aligned = "aligned"
    case sideBySide = "sideBySide"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .aligned: return "逐句对照"
        case .sideBySide: return "左右双栏"
        }
    }
}

@MainActor
final class BilingualTranslationViewModel: ObservableObject {
    @Published var sourceText: String = ""
    @Published var translatedText: String = ""
    @Published var segments: [BilingualSegment] = []
    @Published var directionBadge: String = "自动识别"
    @Published var targetLanguage: TranslationTargetLanguage = .auto
    @Published var displayMode: BilingualDisplayMode = .aligned
    @Published var isRecognizingOCR: Bool = false
    @Published var isTranslating: Bool = false
    @Published var errorMessage: String? = nil
    @Published var isPinnedOnTop: Bool = true
    @Published var noticeMessage: String? = nil

    private var activeTask: Task<Void, Never>?
    private var noticeHideWork: DispatchWorkItem?

    func cancelTasks() {
        activeTask?.cancel()
        activeTask = nil
        noticeHideWork?.cancel()
        noticeHideWork = nil
    }

    func startFromImage(_ cgImage: CGImage) {
        cancelTasks()
        sourceText = ""
        translatedText = ""
        segments = []
        errorMessage = nil
        isRecognizingOCR = true
        isTranslating = false
        directionBadge = "正在识别文字…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let recognized = try await OCRService.recognizeText(from: cgImage)
                guard !Task.isCancelled else { return }
                let cleaned = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
                self.isRecognizingOCR = false
                if cleaned.isEmpty {
                    self.errorMessage = "选区内未识别到可翻译的文字"
                    self.directionBadge = "未识别到文字"
                    return
                }
                self.sourceText = cleaned
                await self.runTranslation(text: cleaned, target: self.targetLanguage)
            } catch {
                guard !Task.isCancelled else { return }
                self.isRecognizingOCR = false
                self.errorMessage = "图片文字识别失败：\(error.localizedDescription)"
                self.directionBadge = "识别失败"
            }
        }
    }

    func startFromText(_ text: String) {
        cancelTasks()
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceText = cleaned
        translatedText = ""
        segments = []
        errorMessage = nil
        isRecognizingOCR = false

        guard !cleaned.isEmpty else {
            errorMessage = "没有可翻译的文字内容"
            directionBadge = "暂无文字"
            return
        }

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runTranslation(text: cleaned, target: self.targetLanguage)
        }
    }

    func retranslate(target: TranslationTargetLanguage? = nil) {
        if let target {
            targetLanguage = target
        }
        let cleaned = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runTranslation(text: cleaned, target: self.targetLanguage)
        }
    }

    private func runTranslation(text: String, target: TranslationTargetLanguage) async {
        isTranslating = true
        errorMessage = nil
        directionBadge = "正在对照翻译…"

        do {
            let outcome = try await TranslationService.translate(text: text, target: target)
            guard !Task.isCancelled else { return }
            self.translatedText = outcome.translatedText
            self.segments = outcome.segments
            self.directionBadge = outcome.directionBadgeText
            self.isTranslating = false
            SoundEffectPlayer.shared.play(.saveOrOCR)
        } catch {
            guard !Task.isCancelled else { return }
            self.isTranslating = false
            self.errorMessage = error.localizedDescription
            self.directionBadge = "翻译受阻"
        }
    }

    func showNotice(_ msg: String) {
        noticeHideWork?.cancel()
        noticeMessage = msg
        let work = DispatchWorkItem { [weak self] in
            self?.noticeMessage = nil
        }
        noticeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}

/// Apple Liquid Glass 一键对照翻译悬浮窗：
/// 支持「逐句对照」与「左右双栏」切换、单句一键复制、自定义修改原文重译、多语种切换与一键直粘目标输入框
@MainActor
final class BilingualTranslationWindowController: NSObject, NSWindowDelegate {
    static let shared = BilingualTranslationWindowController()

    private var window: NSPanel?
    private var viewModel: BilingualTranslationViewModel?
    private var localKeyMonitor: Any?

    private override init() {
        super.init()
    }

    func show(cgImage: CGImage, anchorScreenRect: NSRect? = nil) {
        let vm = ensureWindow(anchorScreenRect: anchorScreenRect)
        vm.startFromImage(cgImage)
    }

    func show(sourceText: String, anchorScreenRect: NSRect? = nil) {
        let vm = ensureWindow(anchorScreenRect: anchorScreenRect)
        vm.startFromText(sourceText)
    }

    func dismissIfOpen() {
        closeWindow()
    }

    private func ensureWindow(anchorScreenRect: NSRect?) -> BilingualTranslationViewModel {
        LiquidGlassTooltipController.shared.hideImmediately()

        let vm: BilingualTranslationViewModel
        if let existingVM = viewModel, let win = window {
            vm = existingVM
            if let anchor = anchorScreenRect {
                let targetOrigin = Self.computeWindowOrigin(
                    windowSize: win.frame.size,
                    anchorScreenRect: anchor
                )
                win.setFrameOrigin(targetOrigin)
            }
            win.level = vm.isPinnedOnTop ? .floating : .normal
            win.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return vm
        }

        vm = BilingualTranslationViewModel()
        self.viewModel = vm

        let root = BilingualTranslationView(
            viewModel: vm,
            onTogglePin: { [weak self] pinned in
                self?.window?.level = pinned ? .floating : .normal
            },
            onCopySource: { [weak self] in self?.copySource() },
            onCopyBilingual: { [weak self] in self?.copyBilingual() },
            onCopyTranslated: { [weak self] in self?.copyTranslated() },
            onPasteTranslated: { [weak self] in self?.pasteTranslated() },
            onSaveAsPhrase: { [weak self] in self?.saveTranslatedAsPhrase() },
            onClose: { [weak self] in self?.closeWindow() }
        )

        let defaultSize = NSSize(width: 632, height: 468)
        let origin = Self.computeWindowOrigin(windowSize: defaultSize, anchorScreenRect: anchorScreenRect)

        let win = NSPanel(
            contentRect: NSRect(origin: origin, size: defaultSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "轻匣 · 对照翻译"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.backgroundColor = .clear
        win.isOpaque = false
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.hidesOnDeactivate = false
        win.sharingType = .readOnly
        win.minSize = NSSize(width: 510, height: 350)
        win.contentView = FirstMouseHostingView(rootView: root)
        win.isReleasedWhenClosed = false
        win.delegate = self

        self.window = win
        installKeyMonitor(for: win)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return vm
    }

    static func computeWindowOrigin(windowSize: NSSize, anchorScreenRect: NSRect?) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen: NSScreen?
        if let anchor = anchorScreenRect {
            screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main ?? NSScreen.screens.first
        } else {
            screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        }
        let visible = screen?.visibleFrame ?? NSRect(x: 80, y: 80, width: 1280, height: 800)
        let margin: CGFloat = 14
        let gap: CGFloat = 14

        guard let anchor = anchorScreenRect else {
            return NSPoint(
                x: (visible.midX - windowSize.width * 0.5).rounded(),
                y: (visible.midY - windowSize.height * 0.5).rounded()
            )
        }

        // 优先贴选区右侧并排展示，方便边看原图边读译文；右侧不够则放左侧或居中
        let x: CGFloat
        if anchor.maxX + gap + windowSize.width <= visible.maxX - margin {
            x = anchor.maxX + gap
        } else if anchor.minX - gap - windowSize.width >= visible.minX + margin {
            x = anchor.minX - gap - windowSize.width
        } else {
            x = min(max(visible.minX + margin, anchor.midX - windowSize.width * 0.5), visible.maxX - margin - windowSize.width)
        }

        let desiredY = anchor.maxY - windowSize.height
        let y = min(max(visible.minY + margin, desiredY), visible.maxY - margin - windowSize.height)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func installKeyMonitor(for targetWin: NSWindow) {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 && mods.isEmpty { // Esc 关闭对照翻译窗
                self.closeWindow()
                return nil
            }
            if (event.keyCode == 36 || event.keyCode == 76) && mods == .command { // ⌘⏎ 直接粘贴译文
                self.pasteTranslated()
                return nil
            }
            return event
        }
    }

    private func copySource() {
        guard let text = viewModel?.sourceText, !text.isEmpty else { return }
        FocusPasteEngine.shared.copyText(text, transient: false)
        SoundEffectPlayer.shared.play(.copy)
        viewModel?.showNotice("已复制原文")
    }

    private func copyBilingual() {
        guard let vm = viewModel else { return }
        let formatted = vm.segments.isEmpty
            ? "\(vm.sourceText)\n\n\(vm.translatedText)"
            : TranslationService.formatBilingualCopy(segments: vm.segments)
        guard !formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        FocusPasteEngine.shared.copyText(formatted, transient: false)
        SoundEffectPlayer.shared.play(.copy)
        viewModel?.showNotice("已复制双语对照")
    }

    private func copyTranslated() {
        guard let text = viewModel?.translatedText, !text.isEmpty else { return }
        FocusPasteEngine.shared.copyText(text, transient: false)
        SoundEffectPlayer.shared.play(.copy)
        viewModel?.showNotice("已复制译文")
    }

    private func pasteTranslated() {
        guard let text = viewModel?.translatedText, !text.isEmpty else { return }
        FocusPasteEngine.shared.pasteText(text, restoreAfter: false) { [weak self] in
            self?.closeWindow()
        }
    }

    private func saveTranslatedAsPhrase() {
        guard let text = viewModel?.translatedText, !text.isEmpty else { return }
        closeWindow()
        FloatingPanelController.shared.showNewPhraseEditor(prefillContent: text)
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
    }

    private func closeWindow() {
        if let win = window {
            win.delegate = nil
            win.orderOut(nil)
            self.window = nil
        }
        cleanup()
    }

    private func cleanup() {
        LiquidGlassTooltipController.shared.hideImmediately()
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        viewModel?.cancelTasks()
        viewModel = nil
    }
}

// MARK: - SwiftUI Bilingual Comparison View

private struct BilingualTranslationView: View {
    @ObservedObject var viewModel: BilingualTranslationViewModel
    let onTogglePin: (Bool) -> Void
    let onCopySource: () -> Void
    let onCopyBilingual: () -> Void
    let onCopyTranslated: () -> Void
    let onPasteTranslated: () -> Void
    let onSaveAsPhrase: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
            LiquidGlass.panelTint(colorScheme)

            VStack(spacing: 11) {
                headerBar
                controlsStrip
                contentBody
                footerActionBar
            }
            .padding(16)
        }
        .frame(minWidth: 510, minHeight: 350)
        .animation(.easeOut(duration: 0.16), value: viewModel.displayMode)
        .animation(.easeOut(duration: 0.16), value: viewModel.noticeMessage)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // 留出左上角 macOS 红黄绿交通灯呼吸间距
            Spacer().frame(width: 58)

            HStack(spacing: 6) {
                Image(systemName: TranslationService.translateSymbolName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(LiquidGlass.accentBottom)
                Text("对照翻译")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
            }

            Text(viewModel.directionBadge)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(LiquidGlass.accentBottom)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3)
                .background(
                    LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.12),
                    in: Capsule()
                )
                .fixedSize()

            Spacer(minLength: 4)

            if let notice = viewModel.noticeMessage {
                Text(notice)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(LiquidGlassActiveCapsule(glowRadius: 5))
                    .transition(.opacity)
            }

            AppleGlassIconButton(
                systemImage: viewModel.isPinnedOnTop ? "pin.fill" : "pin",
                help: viewModel.isPinnedOnTop ? "取消置顶（当前始终浮于最前）" : "置顶显示翻译窗",
                isActive: viewModel.isPinnedOnTop,
                size: 26
            ) {
                viewModel.isPinnedOnTop.toggle()
                onTogglePin(viewModel.isPinnedOnTop)
            }
        }
        .padding(.vertical, 1)
        .background(WindowDragAreaView())
    }

    private var controlsStrip: some View {
        HStack(spacing: 8) {
            LiquidGlassSegmentedControl(
                options: TranslationTargetLanguage.allCases,
                selection: Binding(
                    get: { viewModel.targetLanguage },
                    set: { next in
                        viewModel.retranslate(target: next)
                    }
                ),
                label: \.shortLabel,
                compact: true
            )
            .glassTooltip("切换翻译目标语言并立即重新翻译")

            Spacer(minLength: 4)

            LiquidGlassSegmentedControl(
                options: BilingualDisplayMode.allCases,
                selection: $viewModel.displayMode,
                label: \.label,
                compact: true
            )
            .glassTooltip("切换「逐句对照」卡片或「左右双栏」对照视图")
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if viewModel.isRecognizingOCR {
            statusPlaceholder(
                isLoading: true,
                icon: "text.viewfinder",
                title: "正在识别截图文字…",
                subtitle: "识别完成后立即自动对照翻译"
            )
        } else if viewModel.isTranslating && viewModel.translatedText.isEmpty {
            VStack(spacing: 10) {
                if !viewModel.sourceText.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("已识别原文")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                        ScrollView {
                            Text(viewModel.sourceText)
                                .font(LiquidGlassType.body)
                                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 110)
                    }
                    .padding(12)
                    .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
                }

                statusPlaceholder(
                    isLoading: true,
                    icon: TranslationService.translateSymbolName,
                    title: "正在生成对照译文…",
                    subtitle: nil
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = viewModel.errorMessage, viewModel.translatedText.isEmpty {
            VStack(spacing: 10) {
                if !viewModel.sourceText.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("已识别原文（可直接复制）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                        LiquidGlassTextView(
                            text: $viewModel.sourceText,
                            isEditable: true,
                            lineSpacing: LiquidGlassType.readerLineSpacing
                        )
                        .frame(maxHeight: 130)
                        .liquidGlassField(cornerRadius: 11, useReadingSurface: true)
                    }
                }

                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                        .multilineTextAlignment(.center)
                    if !viewModel.sourceText.isEmpty {
                        LiquidGlassPrimaryButton(title: "重试翻译", systemImage: "arrow.clockwise", compact: true) {
                            viewModel.retranslate()
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .liquidGlassField(cornerRadius: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.displayMode == .aligned {
            alignedComparisonView
        } else {
            sideBySideComparisonView
        }
    }

    private var alignedComparisonView: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(viewModel.segments) { segment in
                    BilingualSegmentCard(
                        segment: segment,
                        onCopyTranslation: {
                            FocusPasteEngine.shared.copyText(segment.translated, transient: false)
                            SoundEffectPlayer.shared.play(.copy)
                            viewModel.showNotice("已复制该句译文")
                        },
                        onCopyPair: {
                            let pair = "\(segment.original)\n\(segment.translated)"
                            FocusPasteEngine.shared.copyText(pair, transient: false)
                            SoundEffectPlayer.shared.play(.copy)
                            viewModel.showNotice("已复制该句双语")
                        }
                    )
                }
            }
            .padding(10)
        }
        .scrollIndicators(.hidden)
        .liquidGlassField(cornerRadius: 13, useReadingSurface: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sideBySideComparisonView: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("原文（可编辑微调）")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                    Spacer()
                    Button {
                        viewModel.retranslate()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text("重译")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(LiquidGlass.accentBottom)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(
                            LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.22 : 0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .glassTooltip("根据修改后的原文重新翻译")
                }

                LiquidGlassTextView(
                    text: $viewModel.sourceText,
                    isEditable: true,
                    lineSpacing: LiquidGlassType.readerLineSpacing
                )
                .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("译文")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LiquidGlass.accentBottom)
                    Spacer()
                    if viewModel.isTranslating {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }

                LiquidGlassTextView(
                    text: .constant(viewModel.translatedText),
                    isEditable: false,
                    lineSpacing: LiquidGlassType.readerLineSpacing
                )
                .liquidGlassField(cornerRadius: 12, useReadingSurface: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func statusPlaceholder(isLoading: Bool, icon: String, title: String, subtitle: String?) -> some View {
        VStack(spacing: 9) {
            if isLoading {
                ProgressView()
                    .controlSize(.regular)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .foregroundStyle(LiquidGlass.accentBottom)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .liquidGlassField(cornerRadius: 13)
    }

    private var footerActionBar: some View {
        let hasTranslation = !viewModel.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSource = !viewModel.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 7) {
            LiquidGlassSecondaryButton(title: "复制原文", compact: true, isDisabled: !hasSource, action: onCopySource)
                .glassTooltip("复制识别到的全部原文")

            LiquidGlassSecondaryButton(title: "复制双语", compact: true, isDisabled: !hasTranslation, action: onCopyBilingual)
                .glassTooltip("按「原文 + 译文」对照格式一键复制")

            LiquidGlassSecondaryButton(title: "存短语", systemImage: "plus.bubble", compact: true, isDisabled: !hasTranslation, action: onSaveAsPhrase)
                .glassTooltip("将译文保存为常用快捷短语")

            Spacer(minLength: 4)

            LiquidGlassSecondaryButton(title: "复制译文", systemImage: "doc.on.doc", compact: true, isDisabled: !hasTranslation, action: onCopyTranslated)
                .glassTooltip("仅复制翻译后的译文")

            LiquidGlassPrimaryButton(title: "粘贴译文", systemImage: "arrow.uturn.left", compact: true, isDisabled: !hasTranslation, action: onPasteTranslated)
                .glassTooltip("关闭并直接将译文填入原输入框", shortcut: "⌘⏎")
        }
    }
}

private struct BilingualSegmentCard: View {
    let segment: BilingualSegment
    let onCopyTranslation: () -> Void
    let onCopyPair: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [LiquidGlass.accentTop, LiquidGlass.accentBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 3)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(segment.original)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)

                Text(segment.translated)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if isHovered {
                VStack(spacing: 3) {
                    RowMiniActionButton(systemImage: "doc.on.doc", tint: LiquidGlass.accentBottom, help: "复制本句译文", action: onCopyTranslation)
                    RowMiniActionButton(systemImage: "doc.on.clipboard", tint: .secondary, help: "复制本句双语对照", action: onCopyPair)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            isHovered ? LiquidGlass.hoverRowFill(colorScheme) : LiquidGlass.inputFieldFill(colorScheme),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    isHovered ? LiquidGlass.accentGlow.opacity(0.32) : LiquidGlass.hairline(colorScheme),
                    lineWidth: 0.75
                )
        )
        .onHover { isHovered = $0 }
    }
}
