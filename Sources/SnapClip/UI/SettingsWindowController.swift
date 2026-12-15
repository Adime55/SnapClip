import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let snapClipSettingsWindowWillClose = Notification.Name("local.adime.SnapClip.settingsWindowWillClose")
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用"
    case shortcuts = "快捷键"
    case permissions = "权限诊断"
    case data = "数据与隐私"
    case support = "打赏支持"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .general: return "gearshape.fill"
        case .shortcuts: return "command"
        case .permissions: return "checkmark.shield.fill"
        case .data: return "externaldrive.fill"
        case .support: return "heart.fill"
        }
    }
}

final class SettingsNavigationState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private let navState = SettingsNavigationState()

    private override init() {
        super.init()
    }

    func windowWillClose(_ notification: Notification) {
        // 防止正在录制快捷键时直接点红叉关闭设置窗导致全局热键永久挂起或监听器泄漏
        ShortcutRecorderSession.shared.stop()
        NotificationCenter.default.post(name: .snapClipSettingsWindowWillClose, object: nil)
        HotkeyManager.shared.resume()
    }

    func show(tab: SettingsTab? = nil) {
        PermissionsService.shared.refreshAsync()
        if let tab {
            navState.selectedTab = tab
        }

        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let hosting = FirstMouseHostingView(rootView: SettingsRootView(navState: navState))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 696),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = "轻匣 设置"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        // 关键修复：防止拖动自动粘贴延迟滑块或互动元素时误拖整个设置窗口
        w.isMovableByWindowBackground = false
        w.contentView = hosting
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        self.window = w
    }
}

private enum ClipboardLimitOption: Int, CaseIterable, Identifiable, Hashable {
    case hundred = 100
    case twoHundred = 200
    case fiveHundred = 500

    var id: Int { rawValue }
    var label: String { "\(rawValue) 条" }

    init(closestTo value: Int) {
        if value <= 150 {
            self = .hundred
        } else if value <= 350 {
            self = .twoHundred
        } else {
            self = .fiveHundred
        }
    }
}

private struct SettingsRootView: View {
    @ObservedObject var navState: SettingsNavigationState
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNS

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
            LiquidGlass.panelTint(colorScheme)

            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Text("轻匣 偏好设置")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)

                    HStack(spacing: 3) {
                        ForEach(SettingsTab.allCases) { tab in
                            let active = navState.selectedTab == tab
                            let isSupport = tab == .support
                            Button {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                                    navState.selectedTab = tab
                                }
                                if tab == .permissions {
                                    PermissionsService.shared.refreshAsync()
                                }
                            } label: {
                                HStack(spacing: 5.5) {
                                    Image(systemName: tab.systemImage)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(
                                            active
                                                ? Color.white
                                                : (isSupport ? Color(red: 0.94, green: 0.36, blue: 0.50) : Color.secondary)
                                        )
                                    Text(tab.rawValue)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.white : Color.primary.opacity(0.78))
                                        .fixedSize()
                                }
                                .padding(.horizontal, 12.5)
                                .padding(.vertical, 6.5)
                                .background {
                                    if active {
                                        if isSupport {
                                            LiquidGlassActiveCapsule(
                                                tintTop: Color(red: 0.98, green: 0.45, blue: 0.56),
                                                tintBottom: Color(red: 0.72, green: 0.34, blue: 0.92),
                                                glowColor: Color(red: 0.95, green: 0.38, blue: 0.58),
                                                glowRadius: 10
                                            )
                                            .matchedGeometryEffect(id: "settingsTabBg", in: tabNS)
                                        } else {
                                            LiquidGlassActiveCapsule(glowRadius: 10)
                                                .matchedGeometryEffect(id: "settingsTabBg", in: tabNS)
                                        }
                                    }
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                    .background(LiquidGlass.inputFieldFill(colorScheme), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.9)
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.06), radius: 12, y: 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .background(WindowDragAreaView())

                Rectangle()
                    .fill(LiquidGlass.hairline(colorScheme))
                    .frame(height: 0.5)

                ScrollView {
                    Group {
                        switch navState.selectedTab {
                        case .general: GeneralSettingsTab()
                        case .shortcuts: ShortcutsSettingsTab()
                        case .permissions: PermissionsSettingsTab()
                        case .data: DataMigrationSettingsTab()
                        case .support: SupportSponsorTab()
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
            }
        }
        .tint(LiquidGlass.accentBottom)
        .frame(width: 720, height: 696)
    }
}

private struct GeneralSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            AppleSettingsGroup("启动与浮窗") {
                Toggle("开机自动启动轻匣", isOn: $settings.launchAtLogin)
                    .toggleStyle(.switch)
                groupDivider
                Toggle("浮窗智能避让输入框（跟随鼠标位置弹出）", isOn: $settings.followMouse)
                    .toggleStyle(.switch)
                groupDivider
                Toggle("鼠标悬停自动切换分类 / 短语分组", isOn: $settings.hoverSwitchCategory)
                    .toggleStyle(.switch)
            }

            AppleSettingsGroup("粘贴手感与音效") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("列表点击填入方式")
                        Spacer()
                        LiquidGlassSegmentedControl(
                            options: PasteClickMode.allCases,
                            selection: $settings.pasteClickMode,
                            label: \.label
                        )
                    }
                    Text("默认「单击 / 双击皆可」：单击立刻填入，也兼容习惯性双击（380ms 内自动防重复粘贴）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                groupDivider
                Toggle("开启全局复制 / 截图 / 粘贴提示音效", isOn: $settings.soundEffectsEnabled)
                    .toggleStyle(.switch)
                groupDivider
                Toggle("粘贴快捷短语后自动还原原剪贴板内容", isOn: $settings.restoreClipboardAfterPhrasePaste)
                    .toggleStyle(.switch)
                groupDivider
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("自动粘贴延迟")
                        Spacer()
                        Text("\(settings.pasteDelayMs) ms")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(LiquidGlass.accentBottom)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.pasteDelayMs) },
                            set: { settings.pasteDelayMs = Int($0.rounded()) }
                        ),
                        in: 60...260,
                        step: 10
                    )
                    Text("默认 120ms，兼顾原生 App 与 Electron / 浏览器输入框的焦点恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AppleSettingsGroup("历史、截图与录屏") {
                HStack {
                    Text("剪贴板保留条数（不含收藏）")
                    Spacer()
                    LiquidGlassSegmentedControl(
                        options: ClipboardLimitOption.allCases,
                        selection: Binding(
                            get: { ClipboardLimitOption(closestTo: settings.clipboardHistoryLimit) },
                            set: { settings.clipboardHistoryLimit = $0.rawValue }
                        ),
                        label: \.label
                    )
                }
                groupDivider
                HStack {
                    Text("录屏默认画质")
                    Spacer()
                    LiquidGlassSegmentedControl(
                        options: RecordingQuality.allCases,
                        selection: $settings.recordingQuality,
                        label: \.shortTitle,
                        compact: true
                    )
                }
                groupDivider
                Toggle("录屏时显示并录制鼠标指针", isOn: $settings.recordingShowCursor)
                    .toggleStyle(.switch)
                groupDivider
                Toggle("录屏时同步录制电脑系统声音", isOn: $settings.recordingCaptureSystemAudio)
                    .toggleStyle(.switch)
                groupDivider
                HStack(spacing: 8) {
                    Text("截图默认保存目录")
                    Spacer()
                    Text(settings.screenshotSaveDirectory)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .trailing)
                    LiquidGlassSecondaryButton(title: "选择…", compact: true) {
                        pickSaveFolder(isRecording: false)
                    }
                }
                groupDivider
                HStack(spacing: 8) {
                    Text("录屏默认保存目录")
                    Spacer()
                    Text(settings.recordingSaveDirectory)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .trailing)
                    LiquidGlassSecondaryButton(title: "选择…", compact: true) {
                        pickSaveFolder(isRecording: true)
                    }
                }
            }
        }
    }

    private func pickSaveFolder(isRecording: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: isRecording ? settings.recordingSaveDirectory : settings.screenshotSaveDirectory)
        if panel.runModal() == .OK, let url = panel.url {
            if isRecording {
                settings.recordingSaveDirectory = url.path
            } else {
                settings.screenshotSaveDirectory = url.path
            }
        }
    }
}

private struct ShortcutsSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var hotkeys = HotkeyManager.shared
    @ObservedObject private var phraseStore = PhraseStore.shared
    @Environment(\.colorScheme) private var colorScheme

    private var boundPhrases: [PhraseItem] {
        phraseStore.items.filter { $0.shortcut != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if hotkeys.hasAnyConflict {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("检测到部分快捷键当前被其他应用占用")
                            .font(.subheadline.weight(.semibold))
                        Text("退出或关闭占用该热键的应用后，点下方「重新注册快捷键」即可立刻接管。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
            }

            AppleSettingsGroup("全局触发快捷键") {
                shortcutRow(title: "区域截图", kind: .screenshot) {
                    ShortcutRecorderView(shortcut: settings.screenshotShortcut, allowClear: false) { spec in
                        if let spec { settings.screenshotShortcut = spec }
                    }
                }
                groupDivider
                shortcutRow(title: "录制屏幕", kind: .screenRecording) {
                    ShortcutRecorderView(shortcut: settings.recordingShortcut, allowClear: false) { spec in
                        if let spec { settings.recordingShortcut = spec }
                    }
                }
                groupDivider
                shortcutRow(title: "打开剪贴板", kind: .clipboard) {
                    ShortcutRecorderView(shortcut: settings.clipboardShortcut, allowClear: false) { spec in
                        if let spec { settings.clipboardShortcut = spec }
                    }
                }
                groupDivider
                shortcutRow(title: "打开快捷短语（组合键）", kind: .phraseAlt) {
                    ShortcutRecorderView(shortcut: settings.phraseAltShortcut, allowClear: true) { spec in
                        settings.phraseAltShortcut = spec
                    }
                }
                groupDivider
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("打开快捷短语（双击修饰键）")
                        Spacer()
                        statusBadge(hotkeys.statuses[.phraseDoubleTap] ?? .registered)
                    }
                    LiquidGlassSegmentedControl(
                        options: DoubleTapModifier.allCases,
                        selection: $settings.phraseDoubleTap,
                        label: { mod in
                            switch mod {
                            case .option: return "⌥⌥ Option"
                            case .command: return "⌘⌘ Cmd"
                            case .control: return "⌃⌃ Ctrl"
                            case .shift: return "⇧⇧ Shift"
                            case .disabled: return "关闭"
                            }
                        }
                    )
                }
            }

            AppleSettingsGroup("单条短语专属直填快捷键") {
                if boundPhrases.isEmpty {
                    HStack(alignment: .center, spacing: 10) {
                        Text("在「快捷短语 → 编辑任意短语」中点击「直填快捷键」即可绑定专属组合键；在任何输入框按下该键，直接把对应句子填入光标处，无需呼出浮窗。")
                            .font(.caption)
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                            .lineSpacing(3.5)
                        Spacer(minLength: 4)
                        LiquidGlassSecondaryButton(title: "去绑定", compact: true) {
                            FloatingPanelController.shared.show(tab: .phrases)
                        }
                    }
                } else {
                    ForEach(Array(boundPhrases.enumerated()), id: \.element.id) { idx, phrase in
                        if idx > 0 {
                            groupDivider
                        }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(phrase.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                                    .lineLimit(1)
                                Text(phrase.singleLinePreview)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            statusBadge(hotkeys.phraseShortcutStatuses[phrase.id] ?? .registered)

                            ShortcutRecorderView(
                                shortcut: phrase.shortcut,
                                allowClear: true,
                                compact: true
                            ) { nextSpec in
                                if let nextSpec,
                                   HotkeyManager.isReservedSystemShortcut(nextSpec) || hotkeys.globalConflictKind(for: nextSpec) != nil {
                                    NSSound.beep()
                                    return
                                }
                                phraseStore.updatePhraseShortcut(id: phrase.id, shortcut: nextSpec)
                            }
                        }
                    }
                }
            }

            AppleSettingsGroup("浮窗与截图高效快捷键") {
                HStack(spacing: 12) {
                    shortcutCheatItem("⌘F", "聚焦搜索")
                    shortcutCheatItem("← / →", "切换分组")
                    shortcutCheatItem("Space", "全文预览")
                    shortcutCheatItem("⌘N", "新建短语")
                }
                groupDivider
                HStack(spacing: 12) {
                    shortcutCheatItem("1-7", "3画笔 4箭头")
                    shortcutCheatItem("O / T", "识字 / 翻译")
                    shortcutCheatItem("Shift", "正形/直箭头")
                    shortcutCheatItem("C / ⏎", "确认复制")
                }
            }

            HStack(spacing: 10) {
                LiquidGlassPrimaryButton(title: "重新注册快捷键", systemImage: "arrow.clockwise") {
                    hotkeys.reloadFromSettings()
                }
                LiquidGlassSecondaryButton(title: "恢复默认按键") {
                    settings.resetDefaultShortcuts()
                }
                Spacer()
            }
        }
    }

    private func shortcutCheatItem(_ key: String, _ desc: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(LiquidGlassType.keycap)
                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(LiquidGlass.codeChipFill(colorScheme), in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.6)
                )
                .fixedSize()
            Text(desc)
                .font(.system(size: 11.5))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortcutRow<Content: View>(
        title: String,
        kind: HotkeyKind,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let status = hotkeys.statuses[kind] ?? .registered
        return HStack(spacing: 10) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            statusBadge(status)
            content()
        }
    }

    private func statusBadge(_ status: HotkeyStatus) -> some View {
        let color: Color
        switch status {
        case .registered: color = .green
        case .conflict: color = .orange
        case .disabled: color = .secondary
        }
        return Text(status.badgeText)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

private struct PermissionsSettingsTab: View {
    @ObservedObject private var permissions = PermissionsService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppleSettingsGroup("系统隐私授权") {
                permissionRow(
                    title: "辅助功能 (Accessibility)",
                    subtitle: "用于单击剪贴板 / 短语后自动填入目标输入框，以及全局监听双击 Option。",
                    granted: permissions.accessibilityGranted,
                    onOpen: {
                        permissions.requestAccessibility(prompt: true)
                        permissions.openAccessibilitySettings()
                    }
                )
                groupDivider
                permissionRow(
                    title: "录屏与系统音频录制 (Screen Recording)",
                    subtitle: "用于高清晰度截取当前屏幕与自动吸附窗口边界（完全离线，绝不上传）。",
                    granted: permissions.screenRecordingGranted,
                    onOpen: {
                        permissions.requestScreenRecording()
                        permissions.openScreenRecordingSettings()
                    }
                )
            }

            HStack {
                LiquidGlassSecondaryButton(title: "刷新权限状态", systemImage: "arrow.clockwise") {
                    permissions.refresh()
                }
                Spacer()
                Text("Bundle ID: \(Bundle.main.bundleIdentifier ?? "local.adime.SnapClip")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        onOpen: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 19))
                .foregroundStyle(granted ? .green : .orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(granted ? "已授权" : "未授权")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(granted ? .green : .orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((granted ? Color.green : Color.orange).opacity(0.13), in: Capsule())
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if granted {
                LiquidGlassSecondaryButton(title: "打开设置", compact: true, action: onOpen)
            } else {
                LiquidGlassPrimaryButton(title: "去开启", compact: true, action: onOpen)
            }
        }
    }
}

private struct DataMigrationSettingsTab: View {
    @ObservedObject private var phraseStore = PhraseStore.shared
    @ObservedObject private var clipboardMonitor = ClipboardMonitor.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var statusMessage: String? = nil
    @State private var cacheFileCount: Int = 0
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppleSettingsGroup("本地数据与图片缓存") {
                HStack(spacing: 10) {
                    metricTile(label: "短语分组", value: "\(phraseStore.groups.count)", icon: "folder.fill", color: LiquidGlass.accentBottom)
                    metricTile(label: "快捷短语", value: "\(phraseStore.items.count)", icon: "text.bubble.fill", color: Color(red: 0.25, green: 0.56, blue: 0.96))
                    metricTile(label: "剪贴板", value: "\(clipboardMonitor.items.count)", icon: "clipboard.fill", color: Color(red: 0.18, green: 0.72, blue: 0.52))
                    metricTile(label: "图片缓存", value: formatBytes(cacheBytes), icon: "photo.stack.fill", color: .orange)
                }
                groupDivider
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("图片缓存共 \(cacheFileCount) 张（已收藏截图受保护）")
                            .font(.system(size: 12, weight: .medium))
                        Text(SQLiteStore.shared.appSupportDirectory.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 6)
                    LiquidGlassSecondaryButton(title: "清理非收藏图片", systemImage: "sparkles", compact: true) {
                        clipboardMonitor.clearUnpinnedImagesAndOrphans { removed, freed in
                            refreshCacheStats()
                            statusMessage = removed > 0
                                ? "已清理 \(removed) 张非收藏/冗余图片，释放 \(formatBytes(freed))"
                                : "没有可清理的非收藏图片（已收藏图片均已保留）"
                        }
                    }
                }
            }

            AppleSettingsGroup("剪贴板隐私排除应用") {
                HStack(spacing: 8) {
                    Text("从以下应用复制的内容将自动忽略，绝不写入剪贴板历史（系统密码框与 1Password 机密内容默认已自动保护）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    LiquidGlassPrimaryButton(title: "添加应用…", systemImage: "plus", compact: true) {
                        pickIgnoredApplication()
                    }
                }

                if settings.ignoredClipboardBundleIds.isEmpty {
                    Text("当前未添加自定义排除应用")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                } else {
                    groupDivider
                    VStack(spacing: 6) {
                        ForEach(settings.ignoredClipboardBundleIds, id: \.self) { bundleId in
                            HStack(spacing: 8) {
                                if let icon = clipboardMonitor.appIcon(for: bundleId) {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                } else {
                                    Image(systemName: "app.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18, height: 18)
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(appDisplayName(for: bundleId))
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(bundleId)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                AppleGlassIconButton(systemImage: "xmark", help: "移除排除", size: 24) {
                                    settings.removeIgnoredClipboardBundleId(bundleId)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(LiquidGlass.inputFieldFill(colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.65)
                            )
                        }
                    }
                }
            }

            AppleSettingsGroup("短语 JSON 备份与恢复") {
                if IPhraseImporter.sourceExists {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("从旧版 iPhrasePasteTest 导入")
                                .font(.subheadline.weight(.medium))
                            Text("检测到旧版 reply.sqlite（只读导入，自动跳过重复项）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        LiquidGlassSecondaryButton(title: "立即导入", compact: true) {
                            let summary = IPhraseImporter.importFromDefaultLocation()
                            statusMessage = summary.message
                        }
                    }
                    groupDivider
                }
                HStack(spacing: 10) {
                    LiquidGlassPrimaryButton(title: "导出 JSON 备份", systemImage: "square.and.arrow.up", compact: true) {
                        exportJSON()
                    }
                    LiquidGlassSecondaryButton(title: "导入 JSON 备份", systemImage: "square.and.arrow.down", compact: true) {
                        importJSON()
                    }
                    Spacer()
                    LiquidGlassSecondaryButton(title: "在 Finder 中打开", systemImage: "folder", compact: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([SQLiteStore.shared.appSupportDirectory])
                    }
                }
            }

            if let statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(LiquidGlass.accentBottom)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.85))
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.18 : 0.10),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(LiquidGlass.accentGlow.opacity(0.24), lineWidth: 0.7)
                )
            }
        }
        .onAppear {
            refreshCacheStats()
        }
    }

    private func refreshCacheStats() {
        let stats = clipboardMonitor.imageCacheStats()
        cacheFileCount = stats.fileCount
        cacheBytes = stats.totalBytes
    }

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }

    private func appDisplayName(for bundleId: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return FileManager.default.displayName(atPath: url.path)
        }
        return bundleId
    }

    private func pickIgnoredApplication() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK {
            var added = 0
            for url in panel.urls {
                if let bundle = Bundle(url: url), let bid = bundle.bundleIdentifier {
                    settings.addIgnoredClipboardBundleId(bid)
                    added += 1
                }
            }
            if added > 0 {
                statusMessage = "已添加 \(added) 个剪贴板隐私排除应用"
            }
        }
    }

    private func metricTile(label: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(LiquidGlass.inputFieldFill(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.7)
        )
    }

    private func exportJSON() {
        guard let data = phraseStore.exportBackupJSON() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmm"
        panel.nameFieldStringValue = "轻匣短语备份_\(df.string(from: Date())).json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                statusMessage = "已成功导出备份到 \(url.lastPathComponent)"
            } catch {
                statusMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url),
           let result = phraseStore.importBackupJSON(data) {
            statusMessage = "导入完成：新增 \(result.groupsAdded) 个分组、\(result.phrasesAdded) 条短语"
        } else {
            statusMessage = "未导入任何数据（文件格式不匹配或已取消）"
        }
    }
}

private var groupDivider: some View {
    Rectangle()
        .fill(Color.primary.opacity(0.075))
        .frame(height: 0.5)
}

private struct AppleSettingsGroup<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(LiquidGlassType.sectionTitle)
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 11) {
                content
            }
            .font(LiquidGlassType.body)
            .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LiquidGlass.elevatedRowFill(colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 0.85)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.16 : 0.04), radius: 10, y: 3)
        }
    }
}

// MARK: - 打赏支持与联系作者专属面板

private enum SponsorAssetLoader {
    private static var cache: [String: NSImage] = [:]

    static func loadQRImage(named name: String, ext: String = "jpg") -> NSImage? {
        let key = "\(name).\(ext)"
        if let cached = cache[key] {
            return cached
        }
        var loaded: NSImage?
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
           let image = NSImage(contentsOf: url) {
            loaded = image
        } else {
            let devURL = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/\(name).\(ext)")
            if FileManager.default.fileExists(atPath: devURL.path),
               let image = NSImage(contentsOf: devURL) {
                loaded = image
            }
        }
        if let loaded {
            cache[key] = loaded
        }
        return loaded
    }
}

private enum SponsorMoodTier: String, CaseIterable, Identifiable {
    case coffee = "coffee"
    case tea = "tea"
    case supper = "supper"
    case free = "free"

    var id: String { rawValue }

    var emoji: String {
        switch self {
        case .coffee: return "☕"
        case .tea: return "🧋"
        case .supper: return "🍜"
        case .free: return "✨"
        }
    }

    var title: String {
        switch self {
        case .coffee: return "冰美式 ¥6"
        case .tea: return "续命果茶 ¥15"
        case .supper: return "深夜加餐 ¥30"
        case .free: return "随心打赏"
        }
    }

    var thankYouMessage: String {
        switch self {
        case .coffee:
            return "一杯冰美式下肚，今天又能把截图与剪贴板的细节手感再抠顺一档！"
        case .tea:
            return "续命果茶到位！作者开心得直接把下一版流畅度与实用新功能提前安排上～"
        case .supper:
            return "深夜写代码热泪盈眶！谢谢老板暖心投喂，轻匣一定继续越做越轻快好用！"
        case .free:
            return "金额多少全凭心意，你的每一份认可都是轻匣持续打磨更新的最大底气 ❤️"
        }
    }
}

private struct ZoomedQRInfo: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let accentColor: Color
    let image: NSImage
}

private struct SupportSponsorTab: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTier: SponsorMoodTier = .coffee
    @State private var isContactHovered = false
    @State private var zoomedQR: ZoomedQRInfo? = nil
    @Namespace private var tierNS

    private var wechatImage: NSImage? { SponsorAssetLoader.loadQRImage(named: "wechat_qr") }
    private var alipayImage: NSImage? { SponsorAssetLoader.loadQRImage(named: "alipay_qr") }
    private var authorWechatImage: NSImage? { SponsorAssetLoader.loadQRImage(named: "author_wechat_qr") }

    var body: some View {
        ZStack {
            VStack(spacing: 11) {
                heroCard
                moodSelectorStrip
                qrCardsRow
                warmFooter
            }
            .opacity(zoomedQR != nil ? 0.35 : 1.0)
            .animation(.easeOut(duration: 0.16), value: zoomedQR?.id)

            if let zoomed = zoomedQR {
                zoomedQROverlay(zoomed)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(20)
            }
        }
    }

    private var heroCard: some View {
        HStack(alignment: .center, spacing: 14) {
            // 左侧：暖心打赏感言 + 三项原生匠造徽章
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.0, green: 0.48, blue: 0.56),
                                        Color(red: 0.66, green: 0.38, blue: 0.96)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 40, height: 40)
                            .shadow(
                                color: Color(red: 0.96, green: 0.40, blue: 0.56).opacity(0.42),
                                radius: 10,
                                y: 3
                            )

                        Image(systemName: "heart.fill")
                            .font(.system(size: 17.5, weight: .bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 6) {
                            Text("喜欢轻匣的话，请作者喝杯咖啡吧")
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                                .lineLimit(1)

                            Text("独立匠造")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2)
                                .background(
                                    LinearGradient(
                                        colors: [Color(red: 0.98, green: 0.45, blue: 0.56), LiquidGlass.accentBottom],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    ),
                                    in: Capsule()
                                )
                                .fixedSize()
                        }

                        Text("用爱打磨的原生小工具 · 零广告 · 纯本地离线 · 永久免费")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                            .lineLimit(1)
                    }
                }

                Text("从一个顺手的念头到打磨好每一次截图、录屏、剪贴板拖放与一键短语填入，轻匣里藏着无数个深夜调手感、抠像素和死磕稳定性的瞬间。它不联网、不弹窗、不打扰，只为让你每天工作更顺滑一点。如果它确实帮你省下了时间，欢迎随心请作者喝杯咖啡，给轻匣持续进化满满动力！")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme).opacity(0.88))
                    .lineSpacing(3.8)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    craftPill(icon: "bolt.fill", text: "原生极速零卡顿", color: LiquidGlass.accentBottom)
                    craftPill(icon: "lock.shield.fill", text: "100% 离线护隐私", color: Color(red: 0.12, green: 0.72, blue: 0.46))
                    craftPill(icon: "sparkles", text: "持续迭代听劝打磨", color: Color(red: 0.95, green: 0.48, blue: 0.24))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 右侧：联系作者个人微信卡片（可直接扫码添加交流 / 反馈建议，支持点击放大）
            authorWechatContactCard
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background {
            ZStack {
                LiquidGlass.elevatedRowFill(colorScheme)

                RadialGradient(
                    colors: [
                        Color(red: 0.98, green: 0.42, blue: 0.58).opacity(colorScheme == .dark ? 0.24 : 0.15),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 230
                )

                RadialGradient(
                    colors: [
                        LiquidGlass.accentGlow.opacity(colorScheme == .dark ? 0.24 : 0.14),
                        Color.clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 8,
                    endRadius: 240
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.055), radius: 12, y: 4)
    }

    private var authorWechatContactCard: some View {
        let wechatGreen = Color(red: 0.03, green: 0.76, blue: 0.38)
        return VStack(spacing: 6) {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(wechatGreen)
                    .frame(width: 6.5, height: 6.5)
                Text("联系作者微信")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    .fixedSize()
            }

            if let qr = authorWechatImage {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        zoomedQR = ZoomedQRInfo(
                            id: "author_wechat",
                            title: "联系作者 · 微信",
                            subtitle: "扫码添加作者微信「Adimeღ」· 功能建议 / 问题反馈",
                            accentColor: wechatGreen,
                            image: qr
                        )
                    }
                } label: {
                    Image(nsImage: qr)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.black.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 0.6)
                        )
                        .shadow(color: wechatGreen.opacity(isContactHovered ? 0.28 : 0.10), radius: isContactHovered ? 9 : 4, y: 2)
                }
                .buttonStyle(.plain)
                .glassTooltip("扫码添加作者微信（反馈建议 / 交流，点击可放大）")
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                    .frame(width: 96, height: 120)
            }

            Text(isContactHovered ? "点击放大扫码" : "反馈建议 / 交流")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isContactHovered ? wechatGreen : LiquidGlass.inkSecondary(colorScheme))
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 146)
        .background {
            ZStack {
                LiquidGlass.inputFieldFill(colorScheme)
                LinearGradient(
                    colors: [wechatGreen.opacity(colorScheme == .dark ? 0.14 : 0.07), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isContactHovered
                        ? wechatGreen.opacity(0.55)
                        : LiquidGlass.hairline(colorScheme),
                    lineWidth: isContactHovered ? 1.1 : 0.75
                )
        )
        .offset(y: isContactHovered ? -1.5 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isContactHovered)
        .onHover { isContactHovered = $0 }
    }

    private func craftPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4.5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(LiquidGlass.inputFieldFill(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.65)
        )
    }

    private var moodSelectorStrip: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                ForEach(SponsorMoodTier.allCases) { tier in
                    let active = selectedTier == tier
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                            selectedTier = tier
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(tier.emoji)
                                .font(.system(size: 12.5))
                            Text(tier.title)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.white : LiquidGlass.inkPrimary(colorScheme))
                                .fixedSize()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if active {
                                LiquidGlassActiveCapsule(
                                    tintTop: Color(red: 0.98, green: 0.46, blue: 0.56),
                                    tintBottom: Color(red: 0.62, green: 0.36, blue: 0.94),
                                    glowColor: Color(red: 0.95, green: 0.42, blue: 0.58),
                                    glowRadius: 8
                                )
                                .matchedGeometryEffect(id: "sponsorTierBg", in: tierNS)
                            } else {
                                Capsule()
                                    .fill(LiquidGlass.inputFieldFill(colorScheme))
                                    .overlay(
                                        Capsule()
                                            .stroke(LiquidGlass.hairline(colorScheme), lineWidth: 0.65)
                                    )
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 7) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(red: 0.95, green: 0.42, blue: 0.56))
                Text(selectedTier.thankYouMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                    .id(selectedTier.id)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7.5)
            .background(
                Color(red: 0.96, green: 0.42, blue: 0.56).opacity(colorScheme == .dark ? 0.14 : 0.07),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color(red: 0.96, green: 0.42, blue: 0.56).opacity(0.22), lineWidth: 0.7)
            )
        }
    }

    private var qrCardsRow: some View {
        HStack(spacing: 16) {
            SponsorQRCard(
                id: "wechat",
                channelTitle: "微信扫一扫",
                accountLabel: "Adimeღ(*闯)",
                badgeIcon: "message.fill",
                accentColor: Color(red: 0.03, green: 0.76, blue: 0.38),
                image: wechatImage
            ) { img in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    zoomedQR = ZoomedQRInfo(
                        id: "wechat",
                        title: "微信赞赏",
                        subtitle: "打开微信「扫一扫」· Adimeღ(*闯)",
                        accentColor: Color(red: 0.03, green: 0.76, blue: 0.38),
                        image: img
                    )
                }
            }

            SponsorQRCard(
                id: "alipay",
                channelTitle: "支付宝扫一扫",
                accountLabel: "牧柒BEGINS(*闯)",
                badgeIcon: "qrcode",
                accentColor: Color(red: 0.09, green: 0.47, blue: 1.0),
                image: alipayImage
            ) { img in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    zoomedQR = ZoomedQRInfo(
                        id: "alipay",
                        title: "支付宝打赏",
                        subtitle: "打开支付宝「扫一扫」· 牧柒BEGINS(*闯)",
                        accentColor: Color(red: 0.09, green: 0.47, blue: 1.0),
                        image: img
                    )
                }
            }
        }
    }

    private var warmFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "hands.sparkles.fill")
                .font(.system(size: 12))
                .foregroundStyle(LiquidGlass.accentBottom)
            Text("哪怕不打赏也没关系，把「轻匣」安利给觉得好用的朋友，同样是对独立开发最大的鼓励 🤍")
                .font(.system(size: 11.5))
                .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private func zoomedQROverlay(_ info: ZoomedQRInfo) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black.opacity(colorScheme == .dark ? 0.56 : 0.32))
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.16)) {
                        zoomedQR = nil
                    }
                }

            VStack(spacing: 12) {
                HStack {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(info.accentColor)
                            .frame(width: 9, height: 9)
                        Text(info.title)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    }
                    Spacer()
                    AppleGlassIconButton(systemImage: "xmark", help: "关闭放大视图", size: 26) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            zoomedQR = nil
                        }
                    }
                }

                Image(nsImage: info.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 320, maxHeight: 370)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: info.accentColor.opacity(0.22), radius: 14, y: 5)

                Text(info.subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
            }
            .padding(18)
            .frame(width: 360)
            .background {
                ZStack {
                    VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                    LiquidGlass.modalSurface(colorScheme)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(info.accentColor.opacity(0.42), lineWidth: 1.1)
            )
            .shadow(color: .black.opacity(0.28), radius: 26, y: 12)
        }
    }
}

private struct SponsorQRCard: View {
    let id: String
    let channelTitle: String
    let accountLabel: String
    let badgeIcon: String
    let accentColor: Color
    let image: NSImage?
    let onZoom: (NSImage) -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: badgeIcon)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(accentColor, in: Circle())
                    .shadow(color: accentColor.opacity(0.40), radius: 5, y: 2)

                Text(channelTitle)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))

                Spacer(minLength: 0)

                Text(isHovered ? "点击放大" : accountLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isHovered ? accentColor : LiquidGlass.inkSecondary(colorScheme))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(
                        isHovered ? accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12) : LiquidGlass.codeChipFill(colorScheme),
                        in: Capsule()
                    )
                    .fixedSize()
            }

            if let image {
                Button {
                    onZoom(image)
                } label: {
                    ZStack {
                        // 纯硬件零开销径向品牌背晕（替代高开销 .blur 离屏渲染，帧率丝滑）
                        RadialGradient(
                            colors: [
                                accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16),
                                accentColor.opacity(0.0)
                            ],
                            center: .center,
                            startRadius: 12,
                            endRadius: 120
                        )
                        .frame(width: 220, height: 220)

                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 224)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.85), lineWidth: 1.0)
                            )
                            .shadow(
                                color: accentColor.opacity(isHovered ? 0.34 : 0.16),
                                radius: isHovered ? 14 : 7,
                                y: 4
                            )
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassTooltip("手机扫一扫支持作者（点击可放大高清扫码）")
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("收款码加载失败")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(height: 224)
                .frame(maxWidth: .infinity)
                .background(LiquidGlass.inputFieldFill(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                LiquidGlass.elevatedRowFill(colorScheme)
                LinearGradient(
                    colors: [accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    isHovered
                        ? LinearGradient(
                            colors: [
                                accentColor.opacity(colorScheme == .dark ? 0.72 : 0.56),
                                accentColor.opacity(colorScheme == .dark ? 0.36 : 0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        : LiquidGlass.outerBorderGradient(colorScheme),
                    lineWidth: isHovered ? 1.2 : 0.85
                )
        )
        .shadow(
            color: isHovered ? accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16) : Color.black.opacity(colorScheme == .dark ? 0.18 : 0.05),
            radius: isHovered ? 16 : 10,
            y: isHovered ? 6 : 3
        )
        .offset(y: isHovered ? -2 : 0)
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
