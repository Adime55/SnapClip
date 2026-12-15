import AppKit
import Combine

extension Notification.Name {
    static let snapClipReopen = Notification.Name("local.adime.SnapClip.reopen")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu = NSMenu()
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 严格单实例护栏：防止重复拉起导致双浮窗抢焦点
        if isAnotherInstanceRunning() {
            DistributedNotificationCenter.default().postNotificationName(
                .snapClipReopen,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleReopenNotification),
            name: .snapClipReopen,
            object: nil
        )

        // 首次启动自动迁移（若有旧库）或为全新用户准备默认分组与引导体验
        let isBrandNewUser = !AppSettings.shared.hasLaunchedBefore && !AppSettings.shared.hasMigratedIPhrase
        performInitialMigrationIfNeeded()
        AppSettings.shared.hasLaunchedBefore = true

        // 启动剪贴板监听、音效预加载、清理过期录屏缓存与统一快捷键内核
        _ = FocusPasteEngine.shared
        _ = SoundEffectPlayer.shared
        TempRecordingCleanupManager.shared.cleanupStaleOnLaunch()
        ClipboardMonitor.shared.start()

        HotkeyManager.shared.onTrigger = { kind in
            switch kind {
            case .screenshot:
                ScreenshotCoordinator.shared.beginCapture()
            case .screenRecording:
                Task { @MainActor in
                    RecordingCoordinator.shared.toggleOrBegin()
                }
            case .clipboard:
                FloatingPanelController.shared.toggle(tab: .clipboard)
            case .phraseAlt, .phraseDoubleTap:
                FloatingPanelController.shared.toggle(tab: .phrases)
            }
        }
        HotkeyManager.shared.onPhraseShortcutTrigger = { phraseId in
            if let phrase = PhraseStore.shared.items.first(where: { $0.id == phraseId }) {
                FloatingPanelController.shared.pastePhraseFromGlobalHotkey(phrase)
            }
        }
        HotkeyManager.shared.start()

        setupStatusBar()
        observeChangesForMenu()

        // 闲时预热浮窗；若为新设备首次打开，自动呼出浮窗并展示欢迎提示，避免菜单栏应用“点开没反应”的困惑
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if isBrandNewUser {
                FloatingPanelController.shared.show(tab: .phrases)
                FloatingPanelController.shared.viewModel.showToast("欢迎使用轻匣 · ⌥1截图 / ⌘1剪贴板 / ⌥⌥短语")
            } else {
                FloatingPanelController.shared.warmUpIfNeeded()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        FloatingPanelController.shared.show(tab: .phrases)
        return false
    }

    @objc private func handleReopenNotification() {
        DispatchQueue.main.async {
            FloatingPanelController.shared.show(tab: .phrases)
        }
    }

    private func isAnotherInstanceRunning() -> Bool {
        let bundleId = Bundle.main.bundleIdentifier ?? "local.adime.SnapClip"
        let myPID = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        return running.contains { $0.processIdentifier != myPID }
    }

    private func performInitialMigrationIfNeeded() {
        let settings = AppSettings.shared
        if !settings.hasMigratedIPhrase {
            if IPhraseImporter.sourceExists {
                let summary = IPhraseImporter.importFromDefaultLocation()
                NSLog("[SnapClip] Initial migration: %@", summary.message)
            }
            settings.hasMigratedIPhrase = true
        }
        PhraseStore.shared.ensureDefaultGroupIfNeeded()
        // 仅当全新设备完全没有短语时写入 2 条可删除的引导示例，绝不触碰已有用户数据
        if PhraseStore.shared.items.isEmpty, let firstGroupId = PhraseStore.shared.groups.first?.id {
            _ = PhraseStore.shared.addPhrase(
                groupId: firstGroupId,
                title: "上手指南",
                content: "单击任意短语即可直接填入当前输入框（⌥1 区域截图 · ⌘1 剪贴板 · 双击 ⌥ 呼出短语）"
            )
            _ = PhraseStore.shared.addPhrase(
                groupId: firstGroupId,
                title: "动态模板",
                content: "请帮我优化并检查以下内容：\n{clipboard}"
            )
        }
    }

    // MARK: - Standard macOS Main Menu (enables Cmd+V/C/X/A/Z across all TextField/TextEditor windows)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "轻匣")
        appMenu.addItem(withTitle: "偏好设置…", action: #selector(actionOpenSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出轻匣", action: #selector(actionQuit), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Bar

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarAppearance(isRecording: false, isPaused: false, elapsed: 0)

        statusMenu.delegate = self
        rebuildMenu()
        item.menu = statusMenu
        self.statusItem = item
        updateStatusBarAppearance(isRecording: false, isPaused: false, elapsed: 0)
    }

    private func updateStatusBarAppearance(isRecording: Bool, isPaused: Bool, elapsed: TimeInterval) {
        guard let button = statusItem?.button else { return }
        if isRecording {
            let symbolName = isPaused ? "pause.circle.fill" : "record.circle.fill"
            let config = NSImage.SymbolConfiguration(paletteColors: [isPaused ? .systemOrange : .systemRed])
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "正在录屏")?
                .withSymbolConfiguration(config)
            img?.isTemplate = false
            button.image = img
            button.imagePosition = .imageLeading
            button.title = " " + RecordingGeometry.formatClock(elapsed)
            button.toolTip = "轻匣正在录屏（点击可停止或暂停）"
        } else {
            let symbol = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "轻匣")
            symbol?.isTemplate = true
            button.image = symbol
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "轻匣 SnapClip（截图 · 录屏 · 剪贴板 · 快捷短语）"
        }
    }

    private func observeChangesForMenu() {
        HotkeyManager.shared.$statuses
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        Task { @MainActor [weak self] in
            guard let self else { return }
            // 状态/暂停切换才重建菜单；计时仅更新顶部状态栏秒数，杜绝录屏期间高频销毁重建 NSMenu
            Publishers.CombineLatest(
                RecordingCoordinator.shared.$phase.removeDuplicates(),
                RecordingCoordinator.shared.$isPaused.removeDuplicates()
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, paused in
                guard let self else { return }
                self.updateStatusBarAppearance(
                    isRecording: phase == .recording,
                    isPaused: paused,
                    elapsed: RecordingCoordinator.shared.elapsedSeconds
                )
                self.rebuildMenu()
            }
            .store(in: &self.cancellables)

            RecordingCoordinator.shared.$elapsedSeconds
                .map { Int($0.rounded(.down)) }
                .removeDuplicates()
                .receive(on: RunLoop.main)
                .sink { [weak self] wholeSec in
                    guard let self, RecordingCoordinator.shared.phase == .recording else { return }
                    self.updateStatusBarAppearance(
                        isRecording: true,
                        isPaused: RecordingCoordinator.shared.isPaused,
                        elapsed: TimeInterval(wholeSec)
                    )
                }
                .store(in: &self.cancellables)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusMenu.removeAllItems()
        let settings = AppSettings.shared

        let titleItem = NSMenuItem(title: "轻匣 SnapClip", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        statusMenu.addItem(titleItem)

        if HotkeyManager.shared.hasAnyConflict {
            let conflictItem = NSMenuItem(
                title: "⚠ 部分快捷键被其他应用占用（点此查看）",
                action: #selector(actionOpenSettings),
                keyEquivalent: ""
            )
            conflictItem.target = self
            statusMenu.addItem(conflictItem)
        }

        statusMenu.addItem(.separator())

        let shotItem = NSMenuItem(
            title: "区域截图  (\(settings.screenshotShortcut.displayString))",
            action: #selector(actionScreenshot),
            keyEquivalent: ""
        )
        shotItem.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        shotItem.target = self
        statusMenu.addItem(shotItem)

        let delayedShotItem = NSMenuItem(
            title: "延迟 3 秒截图（截右键菜单/悬停）",
            action: #selector(actionDelayedScreenshot),
            keyEquivalent: ""
        )
        delayedShotItem.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        delayedShotItem.target = self
        statusMenu.addItem(delayedShotItem)

        if MainActor.assumeIsolated({ RecordingCoordinator.shared.isRecording }) {
            let stopRecItem = NSMenuItem(
                title: "停止录屏并预览  (\(settings.recordingShortcut.displayString))",
                action: #selector(actionStopRecording),
                keyEquivalent: ""
            )
            stopRecItem.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            stopRecItem.target = self
            statusMenu.addItem(stopRecItem)

            let paused = MainActor.assumeIsolated { RecordingCoordinator.shared.isPaused }
            let pauseRecItem = NSMenuItem(
                title: paused ? "继续录屏" : "暂停录屏",
                action: #selector(actionTogglePauseRecording),
                keyEquivalent: ""
            )
            pauseRecItem.image = NSImage(systemSymbolName: paused ? "play.circle" : "pause.circle", accessibilityDescription: nil)
            pauseRecItem.target = self
            statusMenu.addItem(pauseRecItem)

            let discardRecItem = NSMenuItem(
                title: "取消并丢弃当前录屏",
                action: #selector(actionDiscardRecording),
                keyEquivalent: ""
            )
            discardRecItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            discardRecItem.target = self
            statusMenu.addItem(discardRecItem)
        } else {
            let recItem = NSMenuItem(
                title: "录制屏幕  (\(settings.recordingShortcut.displayString))",
                action: #selector(actionStartRecording),
                keyEquivalent: ""
            )
            recItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
            recItem.target = self
            statusMenu.addItem(recItem)
        }

        let clipItem = NSMenuItem(
            title: "打开剪贴板  (\(settings.clipboardShortcut.displayString))",
            action: #selector(actionOpenClipboard),
            keyEquivalent: ""
        )
        clipItem.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: nil)
        clipItem.target = self
        statusMenu.addItem(clipItem)

        let phraseShortcutText: String = {
            var parts: [String] = []
            if !settings.phraseDoubleTap.shortLabel.isEmpty { parts.append(settings.phraseDoubleTap.shortLabel) }
            if let alt = settings.phraseAltShortcut { parts.append(alt.displayString) }
            return parts.isEmpty ? "" : "  (\(parts.joined(separator: " / ")))"
        }()
        let phraseItem = NSMenuItem(
            title: "打开快捷短语\(phraseShortcutText)",
            action: #selector(actionOpenPhrases),
            keyEquivalent: ""
        )
        phraseItem.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        phraseItem.target = self
        statusMenu.addItem(phraseItem)

        let newPhraseItem = NSMenuItem(
            title: "新建快捷短语…",
            action: #selector(actionNewPhrase),
            keyEquivalent: ""
        )
        newPhraseItem.image = NSImage(systemSymbolName: "plus.bubble", accessibilityDescription: nil)
        newPhraseItem.target = self
        statusMenu.addItem(newPhraseItem)

        let recHistoryItem = NSMenuItem(
            title: "打开录屏历史",
            action: #selector(actionOpenRecordings),
            keyEquivalent: ""
        )
        recHistoryItem.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: nil)
        recHistoryItem.target = self
        statusMenu.addItem(recHistoryItem)

        statusMenu.addItem(.separator())

        let closePins = NSMenuItem(title: "关闭全部贴图", action: #selector(actionCloseAllPins), keyEquivalent: "")
        closePins.target = self
        statusMenu.addItem(closePins)

        let sponsorItem = NSMenuItem(title: "打赏支持作者 ☕", action: #selector(actionOpenSponsor), keyEquivalent: "")
        sponsorItem.image = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: nil)
        sponsorItem.target = self
        statusMenu.addItem(sponsorItem)

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(actionOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        statusMenu.addItem(settingsItem)

        statusMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出轻匣", action: #selector(actionQuit), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    @objc private func actionScreenshot() {
        ScreenshotCoordinator.shared.beginCapture()
    }

    @objc private func actionDelayedScreenshot() {
        ScreenshotCoordinator.shared.beginDelayedCapture(seconds: 3)
    }

    @objc private func actionStartRecording() {
        Task { @MainActor in
            RecordingCoordinator.shared.toggleOrBegin()
        }
    }

    @objc private func actionStopRecording() {
        Task { @MainActor in
            RecordingCoordinator.shared.stopRecording(discard: false)
        }
    }

    @objc private func actionTogglePauseRecording() {
        Task { @MainActor in
            RecordingCoordinator.shared.togglePause()
        }
    }

    @objc private func actionDiscardRecording() {
        Task { @MainActor in
            RecordingCoordinator.shared.stopRecording(discard: true)
        }
    }

    @objc private func actionOpenClipboard() {
        FloatingPanelController.shared.show(tab: .clipboard)
    }

    @objc private func actionOpenPhrases() {
        FloatingPanelController.shared.show(tab: .phrases)
    }

    @objc private func actionOpenRecordings() {
        FloatingPanelController.shared.show(tab: .recordings)
    }

    @objc private func actionNewPhrase() {
        FloatingPanelController.shared.showNewPhraseEditor()
    }

    @objc private func actionCloseAllPins() {
        PinWindowManager.shared.closeAll()
    }

    @objc private func actionOpenSponsor() {
        SettingsWindowController.shared.show(tab: .support)
    }

    @objc private func actionOpenSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func actionQuit() {
        NSApp.terminate(nil)
    }
}
