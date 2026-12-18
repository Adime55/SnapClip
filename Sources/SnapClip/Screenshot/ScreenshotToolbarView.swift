import SwiftUI

enum ScreenshotOCRPhase: Equatable {
    case inactive
    case analyzing
    case ready(totalChars: Int, selectedChars: Int)
    case empty
    case failed(String)

    var isActive: Bool {
        if case .inactive = self { return false }
        return true
    }
}

final class ScreenshotToolbarState: ObservableObject {
    @Published var selectedTool: AnnotationTool = .select
    @Published var selectedColor: AnnotationColor = .defaultColor
    @Published var strokeWidth: StrokeWidthOption = .medium
    @Published var canUndo: Bool = false
    @Published var canRedo: Bool = false
    @Published var ocrPhase: ScreenshotOCRPhase = .inactive
}

struct ScreenshotToolbarView: View {
    @ObservedObject var state: ScreenshotToolbarState
    @Environment(\.colorScheme) private var colorScheme

    let onSelectTool: (AnnotationTool) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onOCR: () -> Void
    let onTranslate: () -> Void
    let onOCRCopy: () -> Void
    let onOCRPaste: () -> Void
    let onOCRSaveAsPhrase: () -> Void
    let onOCRExit: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onCopyDone: () -> Void

    private var showsStyleSubbar: Bool {
        !state.ocrPhase.isActive && state.selectedTool != .select
    }

    private var showsColors: Bool {
        state.selectedTool != .select && state.selectedTool != .mosaic
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if state.ocrPhase.isActive {
                    inPlaceOCRBar
                } else {
                    annotationMainBar
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                    LiquidGlass.toolbarTint(colorScheme)
                }
                .clipShape(Capsule())
            )
            .overlay(
                Capsule()
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.18), radius: 16, y: 6)

            if showsStyleSubbar {
                styleSubbar
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: showsStyleSubbar)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: state.ocrPhase)
        .fixedSize()
    }

    private var annotationMainBar: some View {
        HStack(spacing: 2) {
            // 按用户肌肉记忆排序：1矩形 2椭圆 3画笔 4箭头 5马赛克 6文字 7序号
            toolButton(.rect, shortcut: "1")
            toolButton(.ellipse, shortcut: "2")
            toolButton(.brush, shortcut: "3")
            toolButton(.arrow, shortcut: "4")
            toolButton(.mosaic, shortcut: "5")
            toolButton(.text, shortcut: "6")
            toolButton(.number, shortcut: "7")

            barDivider

            ToolbarIconButton(systemImage: "arrow.uturn.backward", help: "撤销 (⌘Z)", disabled: !state.canUndo, action: onUndo)
            ToolbarIconButton(systemImage: "arrow.uturn.forward", help: "重做 (⇧⌘Z)", disabled: !state.canRedo, action: onRedo)

            barDivider

            ToolbarIconButton(systemImage: "doc.text.viewfinder", help: "原地识别图片文字 (O)", badgeText: "O", action: onOCR)
            ToolbarIconButton(systemImage: TranslationService.translateSymbolName, help: "识别并一键对照翻译 (T)", badgeText: "T", action: onTranslate)
            ToolbarIconButton(systemImage: "pin", help: "贴图置顶到屏幕 (P)", badgeText: "P", action: onPin)
            ToolbarIconButton(systemImage: "square.and.arrow.down", help: "保存为 PNG 图片 (⌘S)", action: onSave)

            barDivider

            ToolbarIconButton(systemImage: "xmark", help: "取消截图 (Esc)", tint: .secondary, action: onCancel)

            Button(action: onCopyDone) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                    Text("完成")
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(LiquidGlassActiveCapsule(glowRadius: 8))
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            .glassTooltip("复制截图到剪贴板并完成", shortcut: "C / ⏎")
        }
    }

    /// 原地 OCR 模式专属液态玻璃悬浮栏：无需弹新窗口，原地划词即可复制或直粘进输入框
    @ViewBuilder
    private var inPlaceOCRBar: some View {
        switch state.ocrPhase {
        case .inactive:
            EmptyView()

        case .analyzing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text("正在原地识别文字…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.9))
                    .fixedSize()
                barDivider
                ToolbarIconButton(systemImage: "xmark", help: "取消 (Esc)", tint: .secondary, action: onCancel)
            }
            .padding(.horizontal, 4)

        case .ready(let totalChars, let selectedChars):
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LiquidGlass.accentBottom)
                    Text(selectedChars > 0 ? "已划选 \(selectedChars) 字" : "已识别 \(totalChars) 字 · 可直接划词")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize()
                }
                .padding(.horizontal, 6)

                barDivider

                ToolbarIconButton(systemImage: "arrow.uturn.backward", help: "返回截图与标注", tint: .secondary, action: onOCRExit)
                ToolbarIconButton(systemImage: TranslationService.translateSymbolName, help: "一键对照翻译识别文字 (T)", tint: LiquidGlass.accentBottom, badgeText: "T", action: onTranslate)
                ToolbarIconButton(systemImage: "plus.bubble", help: "存为快捷短语", tint: .secondary, action: onOCRSaveAsPhrase)

                LiquidGlassSecondaryButton(
                    title: selectedChars > 0 ? "复制选中" : "复制全文",
                    systemImage: "doc.on.doc",
                    compact: true,
                    action: onOCRCopy
                )
                .glassTooltip("复制文字并完成（⌘C 可局部复制继续划词）", shortcut: "C / ⏎")

                LiquidGlassPrimaryButton(
                    title: selectedChars > 0 ? "粘贴选中" : "直接粘贴",
                    systemImage: "arrow.uturn.left",
                    compact: true,
                    action: onOCRPaste
                )
                .glassTooltip("直接将识别文字填入原输入框", shortcut: "⌘⏎")

                ToolbarIconButton(systemImage: "xmark", help: "退出原地识字 (Esc)", tint: .secondary, action: onCancel)
            }

        case .empty:
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text("选区内未识别到文字")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                barDivider
                LiquidGlassSecondaryButton(title: "返回标注", compact: true, action: onOCRExit)
                ToolbarIconButton(systemImage: "xmark", help: "关闭 (Esc)", tint: .secondary, action: onCancel)
            }
            .padding(.horizontal, 4)

        case .failed(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .frame(maxWidth: 220)
                barDivider
                LiquidGlassSecondaryButton(title: "返回标注", compact: true, action: onOCRExit)
                ToolbarIconButton(systemImage: "xmark", help: "关闭 (Esc)", tint: .secondary, action: onCancel)
            }
            .padding(.horizontal, 4)
        }
    }

    private var styleSubbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(StrokeWidthOption.allCases) { opt in
                    let selected = state.strokeWidth == opt
                    Button {
                        withAnimation(.spring(response: 0.2, dampingFraction: 0.85)) {
                            state.strokeWidth = opt
                            AppSettings.shared.lastAnnotationStrokeWidth = Double(opt.rawValue)
                        }
                    } label: {
                        ZStack {
                            if selected {
                                Circle()
                                    .fill(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.26 : 0.16))
                                    .frame(width: 24, height: 24)
                            }
                            Circle()
                                .fill(selected ? LiquidGlass.accentBottom : Color.primary.opacity(0.75))
                                .frame(width: opt.dotDiameter, height: opt.dotDiameter)
                        }
                        .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .glassTooltip("画笔粗细：\(opt == .thin ? "细" : (opt == .medium ? "标准" : "粗"))")
                }
            }

            if showsColors {
                barDivider

                HStack(spacing: 5) {
                    ForEach(AnnotationColor.palette) { item in
                        let selected = state.selectedColor.id == item.id
                        Button {
                            withAnimation(.spring(response: 0.2, dampingFraction: 0.85)) {
                                state.selectedColor = item
                                AppSettings.shared.lastAnnotationColorId = item.id
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(nsColor: item.nsColor))
                                    .frame(width: 15, height: 15)
                                    .overlay(
                                        Circle().stroke(Color.primary.opacity(0.18), lineWidth: 0.75)
                                    )
                                if selected {
                                    Circle()
                                        .stroke(LiquidGlass.accentBottom, lineWidth: 2)
                                        .frame(width: 21, height: 21)
                                }
                            }
                            .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .glassTooltip("标注颜色：\(item.name)")
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.toolbarTint(colorScheme)
            }
            .clipShape(Capsule())
        )
        .overlay(
            Capsule()
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.14), radius: 12, y: 4)
        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
    }

    private var barDivider: some View {
        Rectangle()
            .fill(LiquidGlass.hairline(colorScheme))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }

    private func toolButton(_ tool: AnnotationTool, shortcut: String) -> some View {
        let isActive = state.selectedTool == tool
        return ToolbarIconButton(
            systemImage: tool.systemImage,
            help: "\(tool.title)（快捷键 \(shortcut)）",
            badgeText: shortcut,
            isActive: isActive
        ) {
            let next: AnnotationTool = isActive ? .select : tool
            state.selectedTool = next
            onSelectTool(next)
        }
    }
}

private struct ToolbarIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = .primary
    var badgeText: String? = nil
    var isActive: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(
                        isActive
                            ? Color.white
                            : (disabled ? Color.secondary.opacity(0.38) : tint)
                    )
                    .frame(width: 30, height: 28)

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .foregroundStyle(isActive ? Color.white.opacity(0.86) : Color.secondary.opacity(0.68))
                        .padding(.trailing, 3)
                        .padding(.bottom, 1.5)
                }
            }
            .background {
                if isActive {
                    LiquidGlassActiveCapsule(glowRadius: 6)
                } else if isHovered && !disabled {
                    Circle()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.86))
                        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovered = $0 }
        .glassTooltip(help)
    }
}
