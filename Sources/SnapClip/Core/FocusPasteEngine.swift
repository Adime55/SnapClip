import AppKit
import ApplicationServices
import Carbon

extension NSPasteboard.PasteboardType {
    static let snapClipTransient = NSPasteboard.PasteboardType("local.adime.SnapClip.transient")
}

private struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    static func capture(from pb: NSPasteboard) -> PasteboardSnapshot {
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).compactMap { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if type == .snapClipTransient { continue }
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict.isEmpty ? nil : dict
        }
        return PasteboardSnapshot(items: saved)
    }

    func restore(to pb: NSPasteboard) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        let pbItems: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(pbItems)
        ClipboardMonitor.shared.ignoreChangeCount(pb.changeCount)
    }
}

final class FocusPasteEngine {
    static let shared = FocusPasteEngine()

    private(set) var previousApp: NSRunningApplication?
    private var lastExternalApp: NSRunningApplication?
    private var workspaceObserver: NSObjectProtocol?
    private let pasteQueue = DispatchQueue(label: "local.adime.SnapClip.paste", qos: .userInteractive)

    // 连续短语粘贴防竞态状态：保留用户真正的原始剪贴板快照，绝不被前一条短语覆盖
    private var pendingRestoreSnapshot: PasteboardSnapshot?
    private var pendingRestoreWork: DispatchWorkItem?
    private var pendingExpectedChangeCount: Int = -1
    private var lazyPasteImageTIFFProvider: LazyURLTIFFDataProvider?

    var onToast: ((String) -> Void)?

    private init() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self?.lastExternalApp = app
            }
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    /// 在浮窗显示之前锁定目标前台应用
    func capturePreviousApp() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != selfPID {
            previousApp = front
            lastExternalApp = front
        } else {
            previousApp = lastExternalApp
        }
    }

    // MARK: - Copy only (no auto-paste)

    func copyText(_ text: String, transient: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if transient {
            item.setData(Data([1]), forType: .snapClipTransient)
        }
        pb.writeObjects([item])
        if transient {
            ClipboardMonitor.shared.ignoreChangeCount(pb.changeCount)
        } else {
            ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
        }
    }

    /// 极速图片写剪贴板（直接复用磁盘无损 PNG + 按需懒提供 TIFF，兼容微信/浏览器/Office/原生应用且零卡顿）
    func copyImageFile(at url: URL, transient: Bool = false) -> Bool {
        guard let pngData = try? Data(contentsOf: url), !pngData.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        let provider = LazyURLTIFFDataProvider(pngData: pngData)
        self.lazyPasteImageTIFFProvider = provider
        item.setDataProvider(provider, forTypes: [.tiff])
        if transient {
            item.setData(Data([1]), forType: .snapClipTransient)
        }
        pb.writeObjects([item])
        if transient {
            ClipboardMonitor.shared.ignoreChangeCount(pb.changeCount)
        } else {
            ClipboardMonitor.shared.suppressSound(forChangeCount: pb.changeCount)
        }
        return true
    }

    func pasteImageFile(
        at url: URL,
        dismissPanel: @escaping () -> Void
    ) {
        guard PermissionsService.shared.requestAccessibility(prompt: false) else {
            if copyImageFile(at: url, transient: true) {
                SoundEffectPlayer.shared.play(.copy)
                onToast?("已复制图片（开启辅助功能后可自动填入）")
            } else {
                onToast?("原图文件不存在")
            }
            return
        }
        pendingRestoreWork?.cancel()
        pendingRestoreSnapshot = nil
        pendingExpectedChangeCount = -1
        guard copyImageFile(at: url, transient: true) else {
            onToast?("原图文件不存在")
            return
        }
        performDirectPaste(
            dismissPanel: dismissPanel,
            snapshotToRestore: nil,
            expectedChangeCount: NSPasteboard.general.changeCount
        )
    }

    func copyImage(_ image: NSImage, transient: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
        }
        if transient {
            item.setData(Data([1]), forType: .snapClipTransient)
        }
        pb.writeObjects([item])
        if transient {
            ClipboardMonitor.shared.ignoreChangeCount(pb.changeCount)
        }
    }

    func copyFiles(_ paths: [String], transient: Bool = false) {
        let urls = paths.map { URL(fileURLWithPath: $0) as NSURL }
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls)
        if transient {
            ClipboardMonitor.shared.ignoreChangeCount(pb.changeCount)
        }
    }

    // MARK: - Direct Paste to previous active app

    func pasteText(
        _ text: String,
        restoreAfter: Bool,
        waitForModifiersRelease: Bool = false,
        dismissPanel: @escaping () -> Void
    ) {
        guard PermissionsService.shared.requestAccessibility(prompt: false) else {
            // 未授权辅助功能时先保留浮窗并清晰弹出提示，同时写入普通剪贴板供用户手动 ⌘V
            copyText(text, transient: false)
            SoundEffectPlayer.shared.play(.copy)
            onToast?("已复制到剪贴板（开启辅助功能后可自动填入）")
            return
        }

        let pb = NSPasteboard.general
        let snapshotToRestore: PasteboardSnapshot?
        if restoreAfter {
            // 若 650ms 内有上一次待还原的原始剪贴板且期间未被外部改写，沿用那份真正的原始快照！
            if let existing = pendingRestoreSnapshot, pb.changeCount == pendingExpectedChangeCount {
                pendingRestoreWork?.cancel()
                snapshotToRestore = existing
            } else {
                pendingRestoreWork?.cancel()
                let fresh = PasteboardSnapshot.capture(from: pb)
                pendingRestoreSnapshot = fresh
                snapshotToRestore = fresh
            }
        } else {
            pendingRestoreWork?.cancel()
            pendingRestoreSnapshot = nil
            pendingExpectedChangeCount = -1
            snapshotToRestore = nil
        }

        copyText(text, transient: restoreAfter)
        let writeCount = pb.changeCount
        if restoreAfter {
            pendingExpectedChangeCount = writeCount
        }

        performDirectPaste(
            dismissPanel: dismissPanel,
            snapshotToRestore: snapshotToRestore,
            expectedChangeCount: writeCount,
            waitForModifiersRelease: waitForModifiersRelease
        )
    }

    func pasteImage(
        _ image: NSImage,
        dismissPanel: @escaping () -> Void
    ) {
        guard PermissionsService.shared.requestAccessibility(prompt: false) else {
            copyImage(image, transient: true)
            SoundEffectPlayer.shared.play(.copy)
            onToast?("已复制图片（开启辅助功能后可自动填入）")
            return
        }
        pendingRestoreWork?.cancel()
        pendingRestoreSnapshot = nil
        pendingExpectedChangeCount = -1
        copyImage(image, transient: true)
        performDirectPaste(
            dismissPanel: dismissPanel,
            snapshotToRestore: nil,
            expectedChangeCount: NSPasteboard.general.changeCount
        )
    }

    func pasteFiles(
        _ paths: [String],
        dismissPanel: @escaping () -> Void
    ) {
        guard PermissionsService.shared.requestAccessibility(prompt: false) else {
            copyFiles(paths, transient: true)
            SoundEffectPlayer.shared.play(.copy)
            onToast?("已复制文件（开启辅助功能后可自动填入）")
            return
        }
        pendingRestoreWork?.cancel()
        pendingRestoreSnapshot = nil
        pendingExpectedChangeCount = -1
        copyFiles(paths, transient: true)
        performDirectPaste(
            dismissPanel: dismissPanel,
            snapshotToRestore: nil,
            expectedChangeCount: NSPasteboard.general.changeCount
        )
    }

    private func performDirectPaste(
        dismissPanel: @escaping () -> Void,
        snapshotToRestore: PasteboardSnapshot?,
        expectedChangeCount: Int,
        waitForModifiersRelease: Bool = false
    ) {
        let targetApp = previousApp ?? lastExternalApp
        let baseDelayMs = max(40, AppSettings.shared.pasteDelayMs)

        // 先无动画收起面板（绝不调用 NSApp.hide，避免窗口焦点状态漂移）
        dismissPanel()

        var delayMs = waitForModifiersRelease ? 40 : baseDelayMs
        if let targetApp, !targetApp.isTerminated {
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if frontPID != targetApp.processIdentifier {
                targetApp.activate(options: [])
                delayMs = max(baseDelayMs, 140)
            }
        }

        pasteQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            // 专属短语快捷键直填时：若手指还按在 Option/Control/Shift 上，温和等待释放（上限 650ms，松开瞬间即放行），防止系统合成 ⌥⌘V / ⌃⌘V 串键
            if waitForModifiersRelease {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.65
                var waited = false
                while CFAbsoluteTimeGetCurrent() < deadline {
                    let currentFlags = CGEventSource.flagsState(.hidSystemState)
                    if !Self.hasConflictingPhysicalModifiers(currentFlags) {
                        break
                    }
                    waited = true
                    usleep(12_000)
                }
                if waited {
                    usleep(15_000)
                }
            }

            Self.sendCommandV()
            SoundEffectPlayer.shared.play(.paste)

            if let snapshotToRestore {
                DispatchQueue.main.async {
                    guard let self else { return }
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let pb = NSPasteboard.general
                        if pb.changeCount == expectedChangeCount {
                            snapshotToRestore.restore(to: pb)
                        }
                        if self.pendingExpectedChangeCount == expectedChangeCount {
                            self.pendingRestoreSnapshot = nil
                            self.pendingExpectedChangeCount = -1
                            self.pendingRestoreWork = nil
                        }
                    }
                    self.pendingRestoreWork?.cancel()
                    self.pendingRestoreWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(650), execute: work)
                }
            }
        }
    }

    /// 检测物理键盘上是否仍按着会污染 ⌘V 的修饰键（Option / Control / Shift）
    static func hasConflictingPhysicalModifiers(_ flags: CGEventFlags) -> Bool {
        !flags.intersection([.maskAlternate, .maskControl, .maskShift]).isEmpty
    }

    /// 使用独立私有事件源发送干净的 Cmd+V，隔绝宿主残留修饰键并保留 12ms 键值间隔（防 Electron/Chromium 丢键）
    private static func sendCommandV() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.localEventsSuppressionInterval = 0.0

        let vKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        usleep(12_000)
        keyUp.post(tap: .cghidEventTap)
    }
}

private final class LazyURLTIFFDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff, let image = NSImage(data: pngData), let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}
