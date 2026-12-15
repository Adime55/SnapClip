import AppKit
import QuartzCore
import SwiftUI

/// 统一 Liquid Glass（高清晰度珠光玻璃 + 蓝紫微光液态胶囊 + 编辑级锐利文字排版）视觉令牌，自动适配浅色与深色模式
enum LiquidGlass {
    // 标志性液态蓝紫发光渐变
    static let accentTop = Color(red: 0.56, green: 0.52, blue: 1.00)     // #8F85FF
    static let accentBottom = Color(red: 0.44, green: 0.40, blue: 0.96)  // #7066F5
    static let accentGlow = Color(red: 0.49, green: 0.45, blue: 0.99)    // #7D73FC

    // AppKit / CoreGraphics 专用同源主题色
    static let accentNSColor = NSColor(srgbRed: 0.48, green: 0.44, blue: 0.98, alpha: 1.0)
    static let accentLightNSColor = NSColor(srgbRed: 0.62, green: 0.58, blue: 1.00, alpha: 1.0)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accentTop, accentBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - 高对比度锐利文字墨色（拒绝系统 hudWindow vibrancy 造成的发灰发虚）

    static func inkPrimary(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.953, green: 0.961, blue: 0.980) // #F3F5FA
            : Color(red: 0.094, green: 0.106, blue: 0.133) // #181B22
    }

    static func inkSecondary(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.635, green: 0.663, blue: 0.737) // #A2A9BC
            : Color(red: 0.345, green: 0.376, blue: 0.439) // #586070
    }

    static func inkTertiary(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.447, green: 0.478, blue: 0.553) // #727A8D
            : Color(red: 0.545, green: 0.576, blue: 0.643) // #8B93A4
    }

    static func inkPrimaryNSColor(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(srgbRed: 0.953, green: 0.961, blue: 0.980, alpha: 1.0)
            : NSColor(srgbRed: 0.094, green: 0.106, blue: 0.133, alpha: 1.0)
    }

    // MARK: - 玻璃底板与表面材质（更高纯度珠光通透底，保证中文字形极度锐利）

    static func panelTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.086, green: 0.094, blue: 0.125).opacity(0.87)
            : Color(red: 0.984, green: 0.988, blue: 0.996).opacity(0.92)
    }

    static func modalSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.114, green: 0.122, blue: 0.157).opacity(0.97)
            : Color(red: 0.992, green: 0.994, blue: 1.000).opacity(0.985)
    }

    static func readingSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.082, green: 0.090, blue: 0.122)
            : Color.white
    }

    static func codeChipFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.095)
            : Color(red: 0.937, green: 0.949, blue: 0.969) // #EFF2F7 精致浅灰蓝胶囊
    }

    static func toolbarTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.11, green: 0.12, blue: 0.16).opacity(0.88)
            : Color(red: 0.988, green: 0.990, blue: 0.998).opacity(0.93)
    }

    static func capsuleTrack(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.085)
            : Color(red: 0.925, green: 0.937, blue: 0.961).opacity(0.85)
    }

    static func inputFieldFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.075)
            : Color.white.opacity(0.96)
    }

    static func elevatedRowFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.115)
            : Color.white.opacity(0.98)
    }

    static func hoverRowFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.068)
            : Color.white.opacity(0.76)
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.105)
            : Color.black.opacity(0.07)
    }

    static func outerBorderGradient(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark
                ? [Color.white.opacity(0.24), Color.white.opacity(0.07)]
                : [Color.white.opacity(0.96), Color.black.opacity(0.09)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// 统一字体与行距排版刻度（对标高级文档阅读观感：13.5pt 主正文 + 舒展行距 + 清晰层级）
enum LiquidGlassType {
    static let modalTitle = Font.system(size: 15, weight: .semibold)
    static let sectionTitle = Font.system(size: 12.5, weight: .semibold)
    static let body = Font.system(size: 13.5, weight: .regular)
    static let bodyMedium = Font.system(size: 13.5, weight: .medium)
    static let bodySemibold = Font.system(size: 13.5, weight: .semibold)
    static let subtext = Font.system(size: 12, weight: .regular)
    static let meta = Font.system(size: 11, weight: .regular)
    static let badge = Font.system(size: 11.5, weight: .semibold)
    static let mono = Font.system(size: 12.5, weight: .regular, design: .monospaced)
    static let keycap = Font.system(size: 10.5, weight: .medium, design: .monospaced)

    static let rowLineSpacing: CGFloat = 3.5
    static let readerLineSpacing: CGFloat = 6.0
}

/// 高清晰度原生多行文本阅读/编辑器：
/// - 彻底解决 SwiftUI TextEditor 忽略 lineSpacing、自带丑陋灰滚动槽、粘贴带脏样式与自动把英文引号改成弯引号的问题
/// - 真实 6pt 段落行距 + 13.5pt PingFang SC / SF Pro 锐利墨色，观感对标精致阅读器
struct LiquidGlassTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var isEditable: Bool = true
    var monospaced: Bool = false
    var lineSpacing: CGFloat = LiquidGlassType.readerLineSpacing
    var autoFocus: Bool = false
    var onFocusChange: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true

        let textView = PlaceholderNSTextView()
        textView.delegate = context.coordinator
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 4

        applyTypography(to: textView)
        textView.string = text
        textView.placeholderText = placeholder
        textView.onFocusChanged = onFocusChange

        scrollView.documentView = textView

        if autoFocus && isEditable {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PlaceholderNSTextView else { return }
        context.coordinator.parent = self
        textView.isEditable = isEditable
        textView.placeholderText = placeholder
        textView.onFocusChanged = onFocusChange

        applyTypography(to: textView)

        if textView.string != text && !textView.hasMarkedText() {
            let oldLen = (textView.string as NSString).length
            let newLen = (text as NSString).length
            let selected = textView.selectedRange()
            textView.string = text
            applyParagraphStyleToStorage(textView)
            let targetLoc = newLen > oldLen ? min(newLen, selected.location + (newLen - oldLen)) : min(selected.location, newLen)
            textView.setSelectedRange(NSRange(location: max(0, targetLoc), length: 0))
            textView.needsDisplay = true
        }
    }

    private func applyTypography(to textView: PlaceholderNSTextView) {
        let font: NSFont = monospaced
            ? .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            : .systemFont(ofSize: 13.5, weight: .regular)
        let ink = LiquidGlass.inkPrimaryNSColor(colorScheme)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping

        textView.font = font
        textView.textColor = ink
        textView.insertionPointColor = LiquidGlass.accentNSColor
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: ink,
            .paragraphStyle: style
        ]
        textView.placeholderColor = colorScheme == .dark
            ? NSColor(srgbRed: 0.50, green: 0.54, blue: 0.62, alpha: 0.85)
            : NSColor(srgbRed: 0.56, green: 0.60, blue: 0.67, alpha: 0.90)
        applyParagraphStyleToStorage(textView)
    }

    private func applyParagraphStyleToStorage(_ textView: NSTextView) {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        let style = textView.defaultParagraphStyle ?? NSParagraphStyle.default
        let font = textView.font ?? NSFont.systemFont(ofSize: 13.5)
        let ink = LiquidGlass.inkPrimaryNSColor(colorScheme)
        storage.beginEditing()
        storage.addAttributes([
            .paragraphStyle: style,
            .font: font,
            .foregroundColor: ink
        ], range: fullRange)
        storage.endEditing()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LiquidGlassTextView

        init(_ parent: LiquidGlassTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if textView.string != parent.text {
                parent.text = textView.string
            }
            textView.needsDisplay = true
        }
    }
}

private final class PlaceholderNSTextView: NSTextView {
    var placeholderText: String = "" {
        didSet { needsDisplay = true }
    }
    var placeholderColor: NSColor = .placeholderTextColor
    var onFocusChanged: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChanged?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChanged?(false) }
        return ok
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty && !hasMarkedText() {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13.5),
                .foregroundColor: placeholderColor,
                .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default
            ]
            let inset = textContainerInset
            let pad = textContainer?.lineFragmentPadding ?? 4
            let rect = NSRect(
                x: inset.width + pad,
                y: inset.height,
                width: max(0, bounds.width - (inset.width + pad) * 2),
                height: max(0, bounds.height - inset.height * 2)
            )
            (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
        }
    }
}

/// 发光液态玻璃激活胶囊背景（带顶部白色玻璃高光边缘与柔光外溢阴影）
struct LiquidGlassActiveCapsule: View {
    var tintTop: Color = LiquidGlass.accentTop
    var tintBottom: Color = LiquidGlass.accentBottom
    var glowColor: Color = LiquidGlass.accentGlow
    var glowRadius: CGFloat = 10

    var body: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [tintTop, tintBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.72), Color.white.opacity(0.16), Color.white.opacity(0.42)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.0
                    )
            )
            .shadow(color: glowColor.opacity(0.42), radius: glowRadius, y: 3.5)
    }
}

/// 主操作液态发光胶囊按钮（全应用统一替代默认蓝色 borderedProminent）
struct LiquidGlassPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .fixedSize()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 12 : 15)
            .frame(height: compact ? 26 : 30)
            .background(
                LiquidGlassActiveCapsule(glowRadius: isHovered && !isDisabled ? 11 : 7)
                    .opacity(isDisabled ? 0.42 : 1.0)
            )
            .scaleEffect(isHovered && !isDisabled ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}

/// 次操作珠光磨砂胶囊按钮（全应用统一替代默认灰框按钮）
struct LiquidGlassSecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .fixedSize()
            }
            .foregroundStyle(isDisabled ? LiquidGlass.inkTertiary(colorScheme) : LiquidGlass.inkPrimary(colorScheme))
            .padding(.horizontal, compact ? 11 : 14)
            .frame(height: compact ? 26 : 30)
            .background(
                Capsule()
                    .fill(
                        isHovered && !isDisabled
                            ? LiquidGlass.elevatedRowFill(colorScheme)
                            : LiquidGlass.inputFieldFill(colorScheme)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(
                        isHovered && !isDisabled
                            ? LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.36 : 0.25)
                            : LiquidGlass.hairline(colorScheme),
                        lineWidth: 0.85
                    )
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.14 : 0.035), radius: 4, y: 1.5)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}

/// 危险/删除操作柔光玫瑰胶囊按钮
struct LiquidGlassDestructiveButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .fixedSize()
            }
            .foregroundStyle(isHovered ? Color.white : Color.red.opacity(0.92))
            .padding(.horizontal, compact ? 11 : 13)
            .frame(height: compact ? 26 : 30)
            .background(
                Capsule()
                    .fill(
                        isHovered
                            ? Color.red.opacity(0.88)
                            : Color.red.opacity(colorScheme == .dark ? 0.16 : 0.09)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(Color.red.opacity(isHovered ? 0.5 : 0.22), lineWidth: 0.8)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// 液态玻璃输入框/纯净阅读容器（彻底取代默认白框 roundedBorder）
struct LiquidGlassFieldModifier: ViewModifier {
    var cornerRadius: CGFloat = 11
    var isFocused: Bool = false
    var useReadingSurface: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                useReadingSurface ? LiquidGlass.readingSurface(colorScheme) : LiquidGlass.inputFieldFill(colorScheme),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        isFocused
                            ? LiquidGlass.accentGlow.opacity(0.75)
                            : LiquidGlass.hairline(colorScheme),
                        lineWidth: isFocused ? 1.25 : 0.85
                    )
            )
            .shadow(
                color: isFocused
                    ? LiquidGlass.accentGlow.opacity(0.16)
                    : Color.black.opacity(colorScheme == .dark ? 0.14 : 0.03),
                radius: isFocused ? 6 : 3,
                y: 1
            )
    }
}

extension View {
    func liquidGlassField(cornerRadius: CGFloat = 11, isFocused: Bool = false, useReadingSurface: Bool = false) -> some View {
        modifier(LiquidGlassFieldModifier(cornerRadius: cornerRadius, isFocused: isFocused, useReadingSurface: useReadingSurface))
    }
}

/// 液态玻璃分段胶囊选择器（替代设置页传统蓝色下拉框）
struct LiquidGlassSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var compact: Bool = true

    @Namespace private var pillNS
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { opt in
                let active = selection == opt
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        selection = opt
                    }
                } label: {
                    Text(label(opt))
                        .font(.system(size: compact ? 12 : 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.white : LiquidGlass.inkSecondary(colorScheme))
                        .padding(.horizontal, compact ? 10 : 12)
                        .padding(.vertical, compact ? 4.5 : 5.5)
                        .background {
                            if active {
                                LiquidGlassActiveCapsule(glowRadius: 6)
                                    .matchedGeometryEffect(id: "lgSegPill", in: pillNS)
                            }
                        }
                        .contentShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(LiquidGlass.capsuleTrack(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.65)
        )
        .fixedSize()
    }
}

private final class ScreenToastRenderState: ObservableObject {
    @Published var message: String = ""
    @Published var systemImage: String = "checkmark.circle.fill"
}

/// 屏幕顶中浮出的非侵入式 Liquid Glass 轻提示（单实例复用 NSHostingView，0 视图树重建开销）
final class ScreenToastHUD {
    static let shared = ScreenToastHUD()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<ScreenToastPillView>?
    private let renderState = ScreenToastRenderState()
    private var hideWork: DispatchWorkItem?

    private init() {}

    func show(_ message: String, systemImage: String = "checkmark.circle.fill", duration: TimeInterval = 1.35) {
        DispatchQueue.main.async {
            self.hideWork?.cancel()

            self.renderState.message = message
            self.renderState.systemImage = systemImage

            let hosting: NSHostingView<ScreenToastPillView>
            if let existingHost = self.hostingView {
                hosting = existingHost
            } else {
                hosting = NSHostingView(rootView: ScreenToastPillView(state: self.renderState))
                self.hostingView = hosting
            }
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize

            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)

            let origin = NSPoint(
                x: (visible.midX - size.width / 2).rounded(),
                y: (visible.maxY - size.height - 28).rounded()
            )

            let p: NSPanel
            if let existing = self.panel {
                p = existing
                p.setFrame(NSRect(origin: origin, size: size), display: true)
            } else {
                p = NSPanel(
                    contentRect: NSRect(origin: origin, size: size),
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered,
                    defer: false
                )
                p.level = .statusBar
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                p.hidesOnDeactivate = false
                p.sharingType = .readOnly
                p.backgroundColor = .clear
                p.isOpaque = false
                p.hasShadow = false
                p.ignoresMouseEvents = true
                p.isReleasedWhenClosed = false
                p.contentView = hosting
                self.panel = p
            }

            p.alphaValue = 0
            p.setFrameOrigin(NSPoint(x: origin.x, y: origin.y + 8))
            p.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                p.animator().alphaValue = 1.0
                p.animator().setFrameOrigin(origin)
            }

            let work = DispatchWorkItem { [weak self] in
                guard let self, let panel = self.panel else { return }
                let cur = panel.frame.origin
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    panel.animator().alphaValue = 0.0
                    panel.animator().setFrameOrigin(NSPoint(x: cur.x, y: cur.y + 6))
                }, completionHandler: {
                    if panel.alphaValue <= 0.01 {
                        panel.orderOut(nil)
                    }
                })
            }
            self.hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }
}

private struct ScreenToastPillView: View {
    @ObservedObject var state: ScreenToastRenderState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: state.systemImage)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(LiquidGlassActiveCapsule(glowRadius: 5))

            Text(state.message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                .fixedSize()
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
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
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.12), radius: 14, y: 6)
        .padding(18)
    }
}

// MARK: - Explicit Window Drag Handle (replaces buggy isMovableByWindowBackground)

/// 显式窗口标题栏拖拽热区：仅在空白顶栏允许拖拽移动窗口，彻底避免劫持列表拖出图片、短语拖拽排序与视频时间轴裁切手柄
struct WindowDragAreaView: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            ClipboardHoverPreviewController.shared.hideImmediately()
            LiquidGlassContextMenuController.shared.dismiss()
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Apple Liquid Glass Custom Context Menu

enum GlassMenuEntry: Identifiable {
    case item(id: String, title: String, systemImage: String, role: GlassMenuRole = .normal, action: () -> Void)
    case divider(id: String)

    enum GlassMenuRole {
        case normal
        case accent
        case destructive
    }

    var id: String {
        switch self {
        case .item(let id, _, _, _, _): return id
        case .divider(let id): return id
        }
    }
}

/// 统一 Apple Liquid Glass 浮层右键菜单（替代系统灰框 NSMenu，不抢 .nonactivatingPanel 焦点）
final class LiquidGlassContextMenuController {
    static let shared = LiquidGlassContextMenuController()

    private var panel: NSPanel?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isOpen = false

    private init() {}

    var isVisible: Bool { isOpen }

    func show(entries: [GlassMenuEntry], atScreenPoint screenPoint: NSPoint) {
        dismiss()
        guard !entries.isEmpty else { return }

        ClipboardHoverPreviewController.shared.hideImmediately()

        let menuView = LiquidGlassContextMenuView(entries: entries) { [weak self] action in
            self?.dismiss()
            DispatchQueue.main.async {
                action()
            }
        }
        let hosting = FirstMouseHostingView(rootView: menuView)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize

        let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10

        var originX = screenPoint.x + 2
        if originX + size.width > visible.maxX - margin {
            originX = screenPoint.x - size.width - 2
        }
        originX = min(max(visible.minX + margin, originX), visible.maxX - size.width - margin)

        var originY = screenPoint.y - size.height + 6
        if originY < visible.minY + margin {
            originY = min(screenPoint.y - 6, visible.maxY - size.height - margin)
        }
        originY = min(max(visible.minY + margin, originY), visible.maxY - size.height - margin)

        let p = NSPanel(
            contentRect: NSRect(x: originX.rounded(), y: originY.rounded(), width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.sharingType = .readOnly
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.contentView = hosting

        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p
        self.isOpen = true

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
            p.animator().alphaValue = 1.0
        }

        installDismissMonitors()
    }

    func dismiss() {
        removeDismissMonitors()
        isOpen = false
        if let panel {
            panel.orderOut(nil)
            panel.close()
            self.panel = nil
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, self.isOpen, let panel = self.panel else { return event }
            if event.window === panel {
                return event
            }
            self.dismiss()
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.dismiss()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isOpen else { return event }
            if event.keyCode == 53 { // Esc 关闭右键菜单，不连带关掉主浮窗
                self.dismiss()
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}

private struct LiquidGlassContextMenuView: View {
    let entries: [GlassMenuEntry]
    let onSelect: (@escaping () -> Void) -> Void

    @State private var hoveredId: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(entries) { entry in
                switch entry {
                case .divider:
                    Rectangle()
                        .fill(LiquidGlass.hairline(colorScheme))
                        .frame(height: 0.65)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)

                case .item(let id, let title, let systemImage, let role, let action):
                    let hovered = hoveredId == id
                    Button {
                        onSelect(action)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: systemImage)
                                .font(.system(size: 11.5, weight: .semibold))
                                .frame(width: 15, alignment: .center)
                                .foregroundStyle(iconColor(role: role, hovered: hovered))
                            Text(title)
                                .font(.system(size: 12.5, weight: hovered ? .semibold : .medium))
                                .foregroundStyle(textColor(role: role, hovered: hovered))
                                .fixedSize()
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(minWidth: 168, alignment: .leading)
                        .background(rowFill(role: role, hovered: hovered), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        hoveredId = inside ? id : (hoveredId == id ? nil : hoveredId)
                    }
                }
            }
        }
        .padding(6)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.modalSurface(colorScheme)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.95)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.18), radius: 18, y: 8)
        .padding(10)
        .fixedSize()
    }

    private func rowFill(role: GlassMenuEntry.GlassMenuRole, hovered: Bool) -> Color {
        guard hovered else { return .clear }
        switch role {
        case .destructive:
            return Color.red.opacity(colorScheme == .dark ? 0.24 : 0.12)
        case .accent, .normal:
            return LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.26 : 0.14)
        }
    }

    private func iconColor(role: GlassMenuEntry.GlassMenuRole, hovered: Bool) -> Color {
        switch role {
        case .destructive:
            return Color.red.opacity(hovered ? 1.0 : 0.85)
        case .accent:
            return LiquidGlass.accentBottom
        case .normal:
            return hovered ? LiquidGlass.accentBottom : LiquidGlass.inkSecondary(colorScheme)
        }
    }

    private func textColor(role: GlassMenuEntry.GlassMenuRole, hovered: Bool) -> Color {
        switch role {
        case .destructive:
            return Color.red.opacity(hovered ? 1.0 : 0.92)
        case .accent, .normal:
            return LiquidGlass.inkPrimary(colorScheme)
        }
    }
}

/// 零干扰右键捕获锚点：hitTest 恒返 nil（100% 不影响左键单击、双击与拖拽），
/// 全部行共用同一个本地 rightMouseDown 监听器并校验 visibleRect（杜绝滚动离屏行误触发与监听器膨胀）
private final class RightClickAnchorRegistry {
    static let shared = RightClickAnchorRegistry()

    private let anchors = NSHashTable<RightClickAnchorView.AnchorNSView>.weakObjects()
    private var monitor: Any?

    private init() {}

    func register(_ view: RightClickAnchorView.AnchorNSView) {
        anchors.add(view)
        ensureMonitorInstalled()
    }

    func unregister(_ view: RightClickAnchorView.AnchorNSView) {
        anchors.remove(view)
        if anchors.allObjects.isEmpty {
            removeMonitor()
        }
    }

    private func ensureMonitorInstalled() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self, let win = event.window else { return event }
            let vm = FloatingPanelController.shared.viewModel
            guard !vm.hasEditorModal && vm.previewItem == nil && vm.previewPhrase == nil else {
                return event
            }
            for anchor in self.anchors.allObjects {
                guard anchor.window === win, !anchor.isHiddenOrHasHiddenAncestor else { continue }
                let localPt = anchor.convert(event.locationInWindow, from: nil)
                guard anchor.visibleRect.contains(localPt),
                      let entries = anchor.entriesProvider?(),
                      !entries.isEmpty else {
                    continue
                }
                let screenPt = win.convertPoint(toScreen: event.locationInWindow)
                LiquidGlassContextMenuController.shared.show(entries: entries, atScreenPoint: screenPt)
                return nil
            }
            return event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

private struct RightClickAnchorView: NSViewRepresentable {
    let entriesProvider: () -> [GlassMenuEntry]

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView()
        view.entriesProvider = entriesProvider
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        nsView.entriesProvider = entriesProvider
    }

    final class AnchorNSView: NSView {
        var entriesProvider: (() -> [GlassMenuEntry])?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                RightClickAnchorRegistry.shared.register(self)
            } else {
                RightClickAnchorRegistry.shared.unregister(self)
            }
        }

        deinit {
            RightClickAnchorRegistry.shared.unregister(self)
        }
    }
}

extension View {
    func liquidGlassContextMenu(_ entries: @escaping () -> [GlassMenuEntry]) -> some View {
        background(RightClickAnchorView(entriesProvider: entries))
    }

    /// 统一 Apple Liquid Glass 悬浮按钮注释（240ms 秒出，支持非激活浮窗与全屏截图/录屏浮层，自动拆出快捷键徽章）
    func glassTooltip(_ text: String, shortcut: String? = nil) -> some View {
        background(GlassTooltipAnchorView(rawText: text, explicitShortcut: shortcut))
    }
}

// MARK: - Apple Liquid Glass Floating Button Tooltip

private final class GlassTooltipRenderState: ObservableObject {
    @Published var text: String = ""
    @Published var shortcut: String? = nil
}

/// 全局统一液态玻璃按钮悬浮注释控制器：
/// 彻底取代又慢又在非激活/全屏浮层里经常失灵的系统默认 .help()，
/// 单实例复用 NSHostingView（工具栏按钮间滑动 0 视图树重建开销），240ms 秒出，点击或移开 0ms 退场。
final class LiquidGlassTooltipController {
    static let shared = LiquidGlassTooltipController()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<GlassTooltipPillView>?
    private let renderState = GlassTooltipRenderState()
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var activeToken: UUID?
    private var pendingToken: UUID?
    private var isVisible = false
    private var localClickMonitor: Any?

    private static let shadowPad: CGFloat = 10

    private init() {}

    /// 可单元测试的注释文案与快捷键自动拆分器：
    /// 例如 "撤销 (⌘Z)" -> ("撤销", "⌘Z")，"矩形（快捷键 1）" -> ("矩形", "1")
    static func splitHintAndShortcut(_ raw: String, explicitShortcut: String? = nil) -> (text: String, shortcut: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit = explicitShortcut?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return (trimmed, explicit)
        }
        guard !trimmed.isEmpty else { return ("", nil) }

        let pairs: [(open: String, close: String)] = [("(", ")"), ("（", "）")]
        for pair in pairs {
            guard trimmed.hasSuffix(pair.close),
                  let openRange = trimmed.range(of: pair.open, options: .backwards) else {
                continue
            }
            let main = trimmed[..<openRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let innerRaw = String(trimmed[openRange.upperBound..<trimmed.index(before: trimmed.endIndex)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !main.isEmpty, !innerRaw.isEmpty else { continue }

            let cleanedKey = innerRaw
                .replacingOccurrences(of: "快捷键 ", with: "")
                .replacingOccurrences(of: "快捷键", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let hasShortcutGlyph = cleanedKey.rangeOfCharacter(from: CharacterSet(charactersIn: "⌘⌥⌃⇧⏎↩⇥SpaceEscF0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ/")) != nil
            if cleanedKey.count <= 14 && hasShortcutGlyph && !cleanedKey.contains("，") && !cleanedKey.contains("。") {
                return (main, cleanedKey)
            }
        }
        return (trimmed, nil)
    }

    /// 可单元测试的纯悬浮注释定位不变量：
    /// 优先居中弹在按钮正上方，上方空间不足时自动翻到正下方，并严格钳位在屏幕安全区内。
    static func computeTooltipFrame(
        anchorScreenRect: NSRect,
        tooltipSize: NSSize,
        visibleFrame: NSRect
    ) -> NSRect {
        let gap: CGFloat = 7
        let margin: CGFloat = 8

        let desiredX = anchorScreenRect.midX - tooltipSize.width * 0.5
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - tooltipSize.width)
        let x = min(max(minX, desiredX), maxX)

        let aboveY = anchorScreenRect.maxY + gap
        let belowY = anchorScreenRect.minY - gap - tooltipSize.height
        let y: CGFloat
        if aboveY + tooltipSize.height <= visibleFrame.maxY - margin {
            y = aboveY
        } else if belowY >= visibleFrame.minY + margin {
            y = belowY
        } else {
            let minY = visibleFrame.minY + margin
            let maxY = max(minY, visibleFrame.maxY - margin - tooltipSize.height)
            y = min(max(minY, aboveY), maxY)
        }

        return NSRect(x: x.rounded(), y: y.rounded(), width: tooltipSize.width.rounded(), height: tooltipSize.height.rounded())
    }

    func scheduleShow(token: UUID, rawText: String, explicitShortcut: String?, anchorScreenRectProvider: @escaping () -> NSRect?) {
        let (text, shortcut) = Self.splitHintAndShortcut(rawText, explicitShortcut: explicitShortcut)
        guard !text.isEmpty else { return }

        hideWork?.cancel()
        hideWork = nil
        showWork?.cancel()
        pendingToken = token

        let delay: TimeInterval = isVisible ? 0.04 : 0.24
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingToken == token else { return }
            guard !LiquidGlassContextMenuController.shared.isVisible else { return }
            guard let anchorRect = anchorScreenRectProvider(), anchorRect.width > 1, anchorRect.height > 1 else { return }
            self.present(token: token, text: text, shortcut: shortcut, anchorScreenRect: anchorRect)
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func scheduleHide(token: UUID) {
        if pendingToken == token {
            showWork?.cancel()
            showWork = nil
            pendingToken = nil
        }
        guard activeToken == token else { return }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeToken == token else { return }
            self.hideImmediately()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func hideImmediately() {
        showWork?.cancel()
        showWork = nil
        hideWork?.cancel()
        hideWork = nil
        pendingToken = nil
        activeToken = nil
        isVisible = false
        removeClickMonitor()
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func present(token: UUID, text: String, shortcut: String?, anchorScreenRect: NSRect) {
        renderState.text = text
        renderState.shortcut = shortcut

        let hosting: NSHostingView<GlassTooltipPillView>
        if let existingHost = hostingView {
            hosting = existingHost
        } else {
            hosting = NSHostingView(rootView: GlassTooltipPillView(state: renderState, shadowPad: Self.shadowPad))
            hostingView = hosting
        }
        hosting.layoutSubtreeIfNeeded()
        let fullSize = hosting.fittingSize
        let pad = Self.shadowPad
        let visualSize = NSSize(width: max(40, fullSize.width - pad * 2), height: max(22, fullSize.height - pad * 2))

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorScreenRect) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let visualRect = Self.computeTooltipFrame(
            anchorScreenRect: anchorScreenRect,
            tooltipSize: visualSize,
            visibleFrame: visible
        )
        let windowRect = visualRect.insetBy(dx: -pad, dy: -pad)

        let wasVisible = isVisible
        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            p = NSPanel(
                contentRect: windowRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            // 层级设为 popUpMenu + 3 (104)：稳居截图工具栏 (102) 与右键菜单 (101) 之上，同时远低于 screenSaver (1000) 保证所有录屏软件完整录到
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 3)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.sharingType = .readOnly
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            p.contentView = hosting
            self.panel = p
        }

        activeToken = token
        isVisible = true
        installClickMonitor()

        if wasVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.09
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                p.animator().setFrame(windowRect, display: true)
                p.animator().alphaValue = 1.0
            }
            p.orderFrontRegardless()
        } else {
            let startYOffset: CGFloat = visualRect.minY >= anchorScreenRect.maxY ? -4 : 4
            var startRect = windowRect
            startRect.origin.y += startYOffset
            p.setFrame(startRect, display: true)
            p.alphaValue = 0.0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                p.animator().alphaValue = 1.0
                p.animator().setFrame(windowRect, display: true)
            }
        }
    }

    private func installClickMonitor() {
        guard localClickMonitor == nil else { return }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            self?.hideImmediately()
            return event
        }
    }

    private func removeClickMonitor() {
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }
}

private struct GlassTooltipPillView: View {
    @ObservedObject var state: GlassTooltipRenderState
    let shadowPad: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Text(state.text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                .fixedSize()

            if let shortcut = state.shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(LiquidGlass.accentBottom)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.24 : 0.13),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.modalSurface(colorScheme)
            }
            .clipShape(Capsule())
        }
        .overlay(
            Capsule()
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 10, y: 4)
        .padding(shadowPad)
        .fixedSize()
    }
}

private struct GlassTooltipAnchorView: NSViewRepresentable {
    let rawText: String
    let explicitShortcut: String?

    func makeNSView(context: Context) -> TooltipAnchorNSView {
        let view = TooltipAnchorNSView()
        view.rawText = rawText
        view.explicitShortcut = explicitShortcut
        return view
    }

    func updateNSView(_ nsView: TooltipAnchorNSView, context: Context) {
        nsView.rawText = rawText
        nsView.explicitShortcut = explicitShortcut
    }

    final class TooltipAnchorNSView: NSView {
        let token = UUID()
        var rawText: String = ""
        var explicitShortcut: String?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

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
            guard !rawText.isEmpty, !isHiddenOrHasHiddenAncestor else { return }
            LiquidGlassTooltipController.shared.scheduleShow(
                token: token,
                rawText: rawText,
                explicitShortcut: explicitShortcut
            ) { [weak self] in
                guard let self, let win = self.window, win.isVisible, !self.isHiddenOrHasHiddenAncestor else {
                    return nil
                }
                let inWindow = self.convert(self.bounds, to: nil)
                return win.convertToScreen(inWindow)
            }
        }

        override func mouseExited(with event: NSEvent) {
            LiquidGlassTooltipController.shared.scheduleHide(token: token)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                LiquidGlassTooltipController.shared.scheduleHide(token: token)
            }
        }

        deinit {
            LiquidGlassTooltipController.shared.scheduleHide(token: token)
        }
    }
}
