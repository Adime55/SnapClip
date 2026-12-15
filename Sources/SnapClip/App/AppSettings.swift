import AppKit
import Carbon
import Combine
import ServiceManagement

/// 统一的全局快捷键描述（兼容 Carbon 与 NSEvent）
struct ShortcutSpec: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt // NSEvent.ModifierFlags rawValue (filtered to cmd/opt/ctrl/shift)

    static let defaultScreenshot = ShortcutSpec(
        keyCode: UInt32(kVK_ANSI_1),
        modifiers: NSEvent.ModifierFlags.option.rawValue
    )
    static let defaultRecording = ShortcutSpec(
        keyCode: UInt32(kVK_ANSI_2),
        modifiers: NSEvent.ModifierFlags.option.rawValue
    )
    static let defaultClipboard = ShortcutSpec(
        keyCode: UInt32(kVK_ANSI_1),
        modifiers: NSEvent.ModifierFlags.command.rawValue
    )
    static let defaultPhraseAlt = ShortcutSpec(
        keyCode: UInt32(kVK_ANSI_S),
        modifiers: NSEvent.ModifierFlags.control.rawValue
    )

    var carbonModifiers: UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    var displayString: String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var parts = ""
        if flags.contains(.control) { parts += "⌃" }
        if flags.contains(.option) { parts += "⌥" }
        if flags.contains(.shift) { parts += "⇧" }
        if flags.contains(.command) { parts += "⌘" }
        parts += Self.keyCodeToString(keyCode)
        return parts
    }

    static func keyCodeToString(_ code: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "Esc",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
            105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
            64: "F17", 79: "F18", 80: "F19", 90: "F20",
            118: "F4", 120: "F2", 122: "F1",
            82: "Num0", 83: "Num1", 84: "Num2", 85: "Num3", 86: "Num4",
            87: "Num5", 88: "Num6", 89: "Num7", 91: "Num8", 92: "Num9",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return map[code] ?? "Key(\(code))"
    }
}

enum PasteClickMode: String, Codable, CaseIterable, Identifiable {
    case singleOrDouble = "singleOrDouble"
    case doubleOnly = "doubleOnly"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singleOrDouble: return "单击 / 双击皆可"
        case .doubleOnly: return "仅双击填入"
        }
    }
}

enum DoubleTapModifier: String, Codable, CaseIterable, Identifiable {
    case option = "option"
    case command = "command"
    case control = "control"
    case shift = "shift"
    case disabled = "disabled"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .option: return "双击 Option (⌥⌥)"
        case .command: return "双击 Command (⌘⌘)"
        case .control: return "双击 Control (⌃⌃)"
        case .shift: return "双击 Shift (⇧⇧)"
        case .disabled: return "关闭"
        }
    }

    var shortLabel: String {
        switch self {
        case .option: return "⌥⌥"
        case .command: return "⌘⌘"
        case .control: return "⌃⌃"
        case .shift: return "⇧⇧"
        case .disabled: return ""
        }
    }

    var flag: NSEvent.ModifierFlags? {
        switch self {
        case .option: return .option
        case .command: return .command
        case .control: return .control
        case .shift: return .shift
        case .disabled: return nil
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var screenshotShortcut: ShortcutSpec {
        didSet { saveCodable(screenshotShortcut, key: Keys.screenshotShortcut); notifyHotkeysChanged() }
    }
    @Published var recordingShortcut: ShortcutSpec {
        didSet { saveCodable(recordingShortcut, key: Keys.recordingShortcut); notifyHotkeysChanged() }
    }
    @Published var clipboardShortcut: ShortcutSpec {
        didSet { saveCodable(clipboardShortcut, key: Keys.clipboardShortcut); notifyHotkeysChanged() }
    }
    @Published var phraseAltShortcut: ShortcutSpec? {
        didSet { saveOptionalCodable(phraseAltShortcut, key: Keys.phraseAltShortcut); notifyHotkeysChanged() }
    }
    @Published var phraseDoubleTap: DoubleTapModifier {
        didSet { defaults.set(phraseDoubleTap.rawValue, forKey: Keys.phraseDoubleTap); notifyHotkeysChanged() }
    }

    @Published var followMouse: Bool {
        didSet { defaults.set(followMouse, forKey: Keys.followMouse) }
    }
    @Published var hoverSwitchCategory: Bool {
        didSet { defaults.set(hoverSwitchCategory, forKey: Keys.hoverSwitchCategory) }
    }
    @Published var restoreClipboardAfterPhrasePaste: Bool {
        didSet { defaults.set(restoreClipboardAfterPhrasePaste, forKey: Keys.restoreClipboardAfterPhrasePaste) }
    }
    @Published var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) }
    }
    @Published var pasteClickMode: PasteClickMode {
        didSet { defaults.set(pasteClickMode.rawValue, forKey: Keys.pasteClickMode) }
    }
    @Published var pasteDelayMs: Int {
        didSet { defaults.set(pasteDelayMs, forKey: Keys.pasteDelayMs) }
    }
    @Published var clipboardHistoryLimit: Int {
        didSet { defaults.set(clipboardHistoryLimit, forKey: Keys.clipboardHistoryLimit) }
    }
    @Published var screenshotSaveDirectory: String {
        didSet { defaults.set(screenshotSaveDirectory, forKey: Keys.screenshotSaveDirectory) }
    }
    @Published var recordingSaveDirectory: String {
        didSet { defaults.set(recordingSaveDirectory, forKey: Keys.recordingSaveDirectory) }
    }
    @Published var recordingQuality: RecordingQuality {
        didSet { defaults.set(recordingQuality.rawValue, forKey: Keys.recordingQuality) }
    }
    @Published var recordingCaptureSystemAudio: Bool {
        didSet { defaults.set(recordingCaptureSystemAudio, forKey: Keys.recordingCaptureSystemAudio) }
    }
    @Published var recordingShowCursor: Bool {
        didSet { defaults.set(recordingShowCursor, forKey: Keys.recordingShowCursor) }
    }
    @Published var lastAnnotationColorId: String {
        didSet { defaults.set(lastAnnotationColorId, forKey: Keys.lastAnnotationColorId) }
    }
    @Published var lastAnnotationStrokeWidth: Double {
        didSet { defaults.set(lastAnnotationStrokeWidth, forKey: Keys.lastAnnotationStrokeWidth) }
    }
    @Published var ignoredClipboardBundleIds: [String] {
        didSet { defaults.set(ignoredClipboardBundleIds, forKey: Keys.ignoredClipboardBundleIds) }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    var onHotkeysChanged: (() -> Void)?

    private enum Keys {
        static let screenshotShortcut = "snapclip.shortcut.screenshot"
        static let recordingShortcut = "snapclip.shortcut.recording"
        static let clipboardShortcut = "snapclip.shortcut.clipboard"
        static let phraseAltShortcut = "snapclip.shortcut.phraseAlt"
        static let phraseDoubleTap = "snapclip.shortcut.phraseDoubleTap"
        static let followMouse = "snapclip.ui.followMouse"
        static let hoverSwitchCategory = "snapclip.ui.hoverSwitchCategory"
        static let restoreClipboardAfterPhrasePaste = "snapclip.paste.restoreAfterPhrase"
        static let soundEffectsEnabled = "snapclip.sound.enabled"
        static let pasteClickMode = "snapclip.ui.pasteClickMode"
        static let pasteDelayMs = "snapclip.paste.delayMs"
        static let clipboardHistoryLimit = "snapclip.clipboard.limit"
        static let screenshotSaveDirectory = "snapclip.screenshot.saveDir"
        static let recordingSaveDirectory = "snapclip.recording.saveDir"
        static let recordingQuality = "snapclip.recording.quality"
        static let recordingCaptureSystemAudio = "snapclip.recording.captureSystemAudio"
        static let recordingShowCursor = "snapclip.recording.showCursor"
        static let lastAnnotationColorId = "snapclip.screenshot.lastColorId"
        static let lastAnnotationStrokeWidth = "snapclip.screenshot.lastStrokeWidth"
        static let ignoredClipboardBundleIds = "snapclip.clipboard.ignoredBundleIds"
        static let launchAtLogin = "snapclip.app.launchAtLogin"
        static let hasMigratedIPhrase = "snapclip.migration.iPhraseDone.v1"
        static let hasLaunchedBefore = "snapclip.app.hasLaunchedBefore.v1"
    }

    var hasMigratedIPhrase: Bool {
        get { defaults.bool(forKey: Keys.hasMigratedIPhrase) }
        set { defaults.set(newValue, forKey: Keys.hasMigratedIPhrase) }
    }

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: Keys.hasLaunchedBefore) }
        set { defaults.set(newValue, forKey: Keys.hasLaunchedBefore) }
    }

    private init() {
        self.screenshotShortcut = Self.loadCodable(defaults: defaults, key: Keys.screenshotShortcut) ?? .defaultScreenshot
        self.recordingShortcut = Self.loadCodable(defaults: defaults, key: Keys.recordingShortcut) ?? .defaultRecording
        self.clipboardShortcut = Self.loadCodable(defaults: defaults, key: Keys.clipboardShortcut) ?? .defaultClipboard
        if defaults.object(forKey: Keys.phraseAltShortcut) != nil {
            self.phraseAltShortcut = Self.loadCodable(defaults: defaults, key: Keys.phraseAltShortcut)
        } else {
            self.phraseAltShortcut = .defaultPhraseAlt
        }
        if let raw = defaults.string(forKey: Keys.phraseDoubleTap),
           let parsed = DoubleTapModifier(rawValue: raw) {
            self.phraseDoubleTap = parsed
        } else {
            self.phraseDoubleTap = .option
        }

        self.followMouse = defaults.object(forKey: Keys.followMouse) as? Bool ?? true
        self.hoverSwitchCategory = defaults.object(forKey: Keys.hoverSwitchCategory) as? Bool ?? true
        self.restoreClipboardAfterPhrasePaste = defaults.object(forKey: Keys.restoreClipboardAfterPhrasePaste) as? Bool ?? true
        self.soundEffectsEnabled = defaults.object(forKey: Keys.soundEffectsEnabled) as? Bool ?? true
        if let rawClick = defaults.string(forKey: Keys.pasteClickMode),
           let parsedClick = PasteClickMode(rawValue: rawClick) {
            self.pasteClickMode = parsedClick
        } else {
            self.pasteClickMode = .singleOrDouble
        }
        let savedDelay = defaults.integer(forKey: Keys.pasteDelayMs)
        self.pasteDelayMs = savedDelay > 0 ? savedDelay : 120
        let savedLimit = defaults.integer(forKey: Keys.clipboardHistoryLimit)
        self.clipboardHistoryLimit = savedLimit > 0 ? savedLimit : 200
        let defaultDesktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")
        self.screenshotSaveDirectory = defaults.string(forKey: Keys.screenshotSaveDirectory) ?? defaultDesktop
        self.recordingSaveDirectory = defaults.string(forKey: Keys.recordingSaveDirectory) ?? defaultDesktop
        if let rawQuality = defaults.string(forKey: Keys.recordingQuality),
           let parsedQuality = RecordingQuality(rawValue: rawQuality) {
            self.recordingQuality = parsedQuality
        } else {
            self.recordingQuality = .balanced
        }
        self.recordingCaptureSystemAudio = defaults.object(forKey: Keys.recordingCaptureSystemAudio) as? Bool ?? false
        self.recordingShowCursor = defaults.object(forKey: Keys.recordingShowCursor) as? Bool ?? true
        self.lastAnnotationColorId = defaults.string(forKey: Keys.lastAnnotationColorId) ?? AnnotationColor.defaultColor.id
        let savedStroke = defaults.double(forKey: Keys.lastAnnotationStrokeWidth)
        self.lastAnnotationStrokeWidth = savedStroke > 0 ? savedStroke : Double(StrokeWidthOption.medium.rawValue)
        self.ignoredClipboardBundleIds = defaults.stringArray(forKey: Keys.ignoredClipboardBundleIds) ?? []
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func addIgnoredClipboardBundleId(_ bundleId: String) {
        let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !ignoredClipboardBundleIds.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            ignoredClipboardBundleIds.append(trimmed)
        }
    }

    func removeIgnoredClipboardBundleId(_ bundleId: String) {
        ignoredClipboardBundleIds.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
    }

    func resetDefaultShortcuts() {
        screenshotShortcut = .defaultScreenshot
        recordingShortcut = .defaultRecording
        clipboardShortcut = .defaultClipboard
        phraseAltShortcut = .defaultPhraseAlt
        phraseDoubleTap = .option
    }

    private func notifyHotkeysChanged() {
        onHotkeysChanged?()
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            NSLog("[SnapClip] LaunchAtLogin update failed: %@", error.localizedDescription)
        }
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private func saveOptionalCodable<T: Encodable>(_ value: T?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.set(Data(), forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
