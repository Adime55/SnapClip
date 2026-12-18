import AppKit
import Combine
import SwiftUI

/// 全局轻便录屏总控协调器：
/// 串联「自动识窗/全屏/框选 -> 硬件录屏中（含防入画红框与悬浮胶囊）-> 录后预览裁切与导出」全闭环
@MainActor
final class RecordingCoordinator: ObservableObject {
    static let shared = RecordingCoordinator()

    enum Phase: Equatable {
        case idle
        case selecting
        case recording
        case finalizing
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var isPaused: Bool = false

    private final class SelectionEntry {
        let displayID: CGDirectDisplayID
        let screen: NSScreen
        let window: RecordingOverlayWindow
        let canvas: RecordingSelectionCanvasView
        var dockHost: FirstMouseHostingView<RecordingSelectionDockView>?

        init(displayID: CGDirectDisplayID, screen: NSScreen, window: RecordingOverlayWindow, canvas: RecordingSelectionCanvasView) {
            self.displayID = displayID
            self.screen = screen
            self.window = window
            self.canvas = canvas
        }
    }

    private var selectionEntries: [SelectionEntry] = []
    private var activeDisplayID: CGDirectDisplayID?
    private let dockState = RecordingSelectionDockState()
    private var selectionKeyMonitor: Any?
    private var selectionGlobalEscMonitor: Any?

    private var engine: ScreenRecorderEngine?
    private var borderWindow: RecordingBorderOverlayWindow?
    private var hudWindow: RecordingControlHUDWindow?
    private let hudState = RecordingActiveHUDState()
    private var tickTimer: Timer?
    private var accumulatedActiveDuration: TimeInterval = 0
    private var activeSegmentStartedAt: Date?

    private init() {}

    var isRecording: Bool {
        phase == .recording
    }

    /// 快捷键 / 菜单栏 / 浮窗按钮统一入口：正在录屏时再按立刻停止并进入预览；空闲时进入选区模式
    func toggleOrBegin() {
        switch phase {
        case .recording:
            stopRecording(discard: false)
        case .selecting:
            cancelSelection()
        case .finalizing:
            return
        case .idle:
            beginSelection()
        }
    }

    func beginSelection() {
        guard phase == .idle else { return }

        // 先检查录屏权限，避免选完区域按回车才发现被系统拦截
        if !CGPreflightScreenCaptureAccess() {
            let granted = CGRequestScreenCaptureAccess()
            PermissionsService.shared.refresh()
            if !granted {
                showPermissionAlert()
                return
            }
        }

        // 选区态互斥：若正在截图遮罩态，先自动退出截图避免两层全屏遮罩打架
        if ScreenshotCoordinator.shared.isActive {
            ScreenshotCoordinator.shared.cancelCapture()
        }
        FloatingPanelController.shared.hideIfVisible()
        RecordingPreviewWindowController.shared.dismissIfOpen()

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        phase = .selecting
        dockState.quality = AppSettings.shared.recordingQuality
        dockState.captureSystemAudio = AppSettings.shared.recordingCaptureSystemAudio
        dockState.showCursor = AppSettings.shared.recordingShowCursor

        let mouse = NSEvent.mouseLocation
        var created: [SelectionEntry] = []

        for screen in screens {
            guard let displayID = screen.displayID else { continue }
            let screenFrame = screen.frame
            let windows = ScreenCaptureService.visibleWindows(for: displayID)

            let overlay = RecordingOverlayWindow(
                contentRect: screenFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            // 层级设为 popUpMenu + 1 (102)：盖过菜单栏与普通窗口，同时远低于 screenSaver (1000)，确保第三方录屏教程也能完整录到
            overlay.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
            overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            overlay.hidesOnDeactivate = false
            overlay.sharingType = .readOnly
            overlay.backgroundColor = .clear
            overlay.isOpaque = false
            overlay.hasShadow = false
            overlay.ignoresMouseEvents = false
            overlay.acceptsMouseMovedEvents = true
            overlay.isReleasedWhenClosed = false
            overlay.setFrame(screenFrame, display: true)

            let canvas = RecordingSelectionCanvasView(displayID: displayID, screen: screen, windows: windows)
            canvas.frame = NSRect(origin: .zero, size: screenFrame.size)
            canvas.autoresizingMask = [.width, .height]

            let entry = SelectionEntry(displayID: displayID, screen: screen, window: overlay, canvas: canvas)

            canvas.onActivated = { [weak self] in
                self?.switchActiveSelectionDisplay(to: displayID)
            }
            canvas.onTargetChanged = { [weak self] target, _ in
                guard let self, self.activeDisplayID == displayID else { return }
                // 仅当底部 Dock 真正消费的全屏状态变化时才通知 SwiftUI，彻底消除 120Hz 框选拖拽时的无意义 Dock 重绘
                if self.dockState.isFullScreenSelected != target.isFullScreen {
                    self.dockState.isFullScreenSelected = target.isFullScreen
                }
            }
            canvas.onRequestCancel = { [weak self] in
                self?.cancelSelection()
            }
            canvas.dockExclusionRectProvider = { [weak entry] in
                entry?.dockHost?.frame
            }

            overlay.onKeyEvent = { [weak self] event in
                self?.handleSelectionKeyDown(event) ?? false
            }

            overlay.contentView = canvas
            created.append(entry)
        }

        guard !created.isEmpty else {
            phase = .idle
            return
        }

        selectionEntries = created

        let primaryEntry = created.first(where: { $0.screen.frame.contains(mouse) }) ?? created[0]
        activeDisplayID = primaryEntry.displayID

        for entry in created {
            entry.window.orderFrontRegardless()
            entry.canvas.updateInitialHover(globalMousePoint: mouse)
        }

        attachDock(to: primaryEntry)
        let target = primaryEntry.canvas.currentTarget()
        dockState.isFullScreenSelected = target.isFullScreen

        NSApp.activate()
        primaryEntry.window.makeKeyAndOrderFront(nil)
        primaryEntry.window.makeFirstResponder(primaryEntry.canvas)
        DispatchQueue.main.async { [weak self, weak primaryEntry] in
            guard let self, self.phase == .selecting, let primaryEntry else { return }
            NSApp.activate()
            primaryEntry.window.makeKeyAndOrderFront(nil)
            primaryEntry.window.makeFirstResponder(primaryEntry.canvas)
        }

        installSelectionKeyMonitors()
    }

    private func switchActiveSelectionDisplay(to displayID: CGDirectDisplayID) {
        guard activeDisplayID != displayID,
              let targetEntry = selectionEntries.first(where: { $0.displayID == displayID }) else {
            return
        }
        activeDisplayID = displayID
        for entry in selectionEntries where entry.displayID != displayID {
            entry.dockHost?.removeFromSuperview()
            entry.dockHost = nil
        }
        attachDock(to: targetEntry)
        let target = targetEntry.canvas.currentTarget()
        dockState.isFullScreenSelected = target.isFullScreen
        targetEntry.window.makeKeyAndOrderFront(nil)
        targetEntry.window.makeFirstResponder(targetEntry.canvas)
    }

    private func attachDock(to entry: SelectionEntry) {
        entry.dockHost?.removeFromSuperview()
        let dockView = RecordingSelectionDockView(
            state: dockState,
            onToggleFullScreen: { [weak self] in
                guard let self, let active = self.activeSelectionEntry else { return }
                let next = !active.canvas.forceFullScreen
                active.canvas.setForceFullScreen(next)
            },
            onSelectQuality: { [weak self] quality in
                self?.dockState.quality = quality
                AppSettings.shared.recordingQuality = quality
            },
            onToggleAudio: { [weak self] in
                guard let self else { return }
                self.dockState.captureSystemAudio.toggle()
                AppSettings.shared.recordingCaptureSystemAudio = self.dockState.captureSystemAudio
            },
            onToggleShowCursor: { [weak self] in
                guard let self else { return }
                self.dockState.showCursor.toggle()
                AppSettings.shared.recordingShowCursor = self.dockState.showCursor
            },
            onStartRecording: { [weak self] in
                self?.confirmStartRecording()
            },
            onCancel: { [weak self] in
                self?.cancelSelection()
            }
        )
        let host = FirstMouseHostingView(rootView: dockView)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let bounds = entry.canvas.bounds
        let x = ((bounds.width - size.width) / 2).rounded()
        let y = (bounds.height - size.height - 34).rounded()
        host.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        entry.canvas.addSubview(host)
        entry.dockHost = host
    }

    private var activeSelectionEntry: SelectionEntry? {
        if let activeDisplayID, let found = selectionEntries.first(where: { $0.displayID == activeDisplayID }) {
            return found
        }
        return selectionEntries.first
    }

    private func installSelectionKeyMonitors() {
        removeSelectionKeyMonitors()
        selectionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.phase == .selecting else { return event }
            return self.handleSelectionKeyDown(event) ? nil : event
        }
        selectionGlobalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.phase == .selecting else { return }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 && mods.isEmpty {
                DispatchQueue.main.async {
                    self.cancelSelection()
                }
            } else if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
                DispatchQueue.main.async {
                    self.confirmStartRecording()
                }
            }
        }
    }

    private func removeSelectionKeyMonitors() {
        if let selectionKeyMonitor {
            NSEvent.removeMonitor(selectionKeyMonitor)
            self.selectionKeyMonitor = nil
        }
        if let selectionGlobalEscMonitor {
            NSEvent.removeMonitor(selectionGlobalEscMonitor)
            self.selectionGlobalEscMonitor = nil
        }
    }

    private func handleSelectionKeyDown(_ event: NSEvent) -> Bool {
        guard phase == .selecting else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        switch event.keyCode {
        case 53 where mods.isEmpty: // Esc 取消选区
            cancelSelection()
            return true
        case 36 where mods.isEmpty, 76 where mods.isEmpty: // Return / Enter 直接开始录制（窗口/区域/空白处自动全屏）
            confirmStartRecording()
            return true
        case 3 where mods.isEmpty: // F 快捷切换全屏
            if let active = activeSelectionEntry {
                active.canvas.setForceFullScreen(!active.canvas.forceFullScreen)
            }
            return true
        case 123 where mods.isEmpty || mods == .shift: // Left 微调框选
            activeSelectionEntry?.canvas.nudgeSelection(dx: mods == .shift ? -10 : -1, dy: 0)
            return true
        case 124 where mods.isEmpty || mods == .shift: // Right
            activeSelectionEntry?.canvas.nudgeSelection(dx: mods == .shift ? 10 : 1, dy: 0)
            return true
        case 126 where mods.isEmpty || mods == .shift: // Up
            activeSelectionEntry?.canvas.nudgeSelection(dx: 0, dy: mods == .shift ? -10 : -1)
            return true
        case 125 where mods.isEmpty || mods == .shift: // Down
            activeSelectionEntry?.canvas.nudgeSelection(dx: 0, dy: mods == .shift ? 10 : 1)
            return true
        default:
            return false
        }
    }

    func cancelSelection() {
        dismissSelectionOverlays()
        if phase == .selecting {
            phase = .idle
        }
    }

    private func dismissSelectionOverlays() {
        LiquidGlassTooltipController.shared.hideImmediately()
        removeSelectionKeyMonitors()
        for entry in selectionEntries {
            entry.dockHost?.removeFromSuperview()
            entry.dockHost = nil
            entry.window.orderOut(nil)
            entry.window.close()
        }
        selectionEntries.removeAll()
        activeDisplayID = nil
        NSCursor.arrow.set()
    }

    // MARK: - Start / Pause / Stop Recording

    /// 从浮窗「屏幕录制」页签一键直接开始全屏录制，跳过选区步骤
    func startFullScreenImmediately() {
        guard phase == .idle else { return }

        if !CGPreflightScreenCaptureAccess() {
            let granted = CGRequestScreenCaptureAccess()
            PermissionsService.shared.refresh()
            if !granted {
                showPermissionAlert()
                return
            }
        }

        // 选区态互斥：若正在截图遮罩态，先自动退出截图避免两层全屏遮罩打架
        if ScreenshotCoordinator.shared.isActive {
            ScreenshotCoordinator.shared.cancelCapture()
        }
        FloatingPanelController.shared.hideIfVisible()
        RecordingPreviewWindowController.shared.dismissIfOpen()

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen, let displayID = screen.displayID else { return }

        let target = RecordingTarget.fullScreen(
            displayID: displayID,
            screenFrame: screen.frame,
            scale: screen.backingScaleFactor
        )
        startEngine(
            target: target,
            quality: AppSettings.shared.recordingQuality,
            captureAudio: AppSettings.shared.recordingCaptureSystemAudio,
            showCursor: AppSettings.shared.recordingShowCursor
        )
    }

    func confirmStartRecording() {
        guard phase == .selecting, let active = activeSelectionEntry else { return }
        let target = active.canvas.currentTarget()
        let quality = dockState.quality
        let captureAudio = dockState.captureSystemAudio
        let showCursor = dockState.showCursor

        dismissSelectionOverlays()
        startEngine(target: target, quality: quality, captureAudio: captureAudio, showCursor: showCursor)
    }

    private func startEngine(target: RecordingTarget, quality: RecordingQuality, captureAudio: Bool, showCursor: Bool) {
        phase = .recording
        isPaused = false
        elapsedSeconds = 0
        accumulatedActiveDuration = 0
        activeSegmentStartedAt = Date()

        hudState.elapsedSeconds = 0
        hudState.fileSizeBytes = 0
        hudState.isPaused = false
        hudState.qualityLabel = quality.shortTitle

        let recorder = ScreenRecorderEngine()
        recorder.onStreamError = { [weak self] error in
            self?.handleUnexpectedStreamError(error)
        }
        self.engine = recorder

        // 先展示防入画红框与悬浮控制胶囊（ScreenCaptureKit 自动排除本进程窗口）
        let border = RecordingBorderOverlayWindow(
            captureGlobalRect: target.appKitGlobalRect,
            isFullScreen: target.isFullScreen
        )
        border.orderFrontRegardless()
        self.borderWindow = border

        let hud = RecordingControlHUDWindow(
            state: hudState,
            anchorGlobalRect: target.appKitGlobalRect,
            screenFrame: target.screenFrame,
            onTogglePause: { [weak self] in self?.togglePause() },
            onStop: { [weak self] in self?.stopRecording(discard: false) },
            onDiscard: { [weak self] in self?.stopRecording(discard: true) }
        )
        hud.orderFrontRegardless()
        self.hudWindow = hud

        SoundEffectPlayer.shared.play(.copy)

        // 仅把红框和悬浮控制胶囊 2 个窗口 ID 传给录屏引擎排除，剪贴板/短语/翻译/截图/设置等窗口全部允许清晰入画！
        var chromeIDs: Set<CGWindowID> = []
        if border.windowNumber > 0 { chromeIDs.insert(CGWindowID(border.windowNumber)) }
        if hud.windowNumber > 0 { chromeIDs.insert(CGWindowID(hud.windowNumber)) }

        Task {
            do {
                try await recorder.start(
                    target: target,
                    quality: quality,
                    captureSystemAudio: captureAudio,
                    showCursor: showCursor,
                    excludedWindowIDs: chromeIDs
                )
                self.startTickTimer()
            } catch {
                self.teardownActiveRecordingUI()
                self.engine = nil
                self.phase = .idle
                self.showRecorderError(error)
            }
        }
    }

    func togglePause() {
        guard phase == .recording, let engine else { return }
        if isPaused {
            isPaused = false
            hudState.isPaused = false
            activeSegmentStartedAt = Date()
            borderWindow?.setPaused(false)
            engine.setPaused(false)
        } else {
            if let started = activeSegmentStartedAt {
                accumulatedActiveDuration += Date().timeIntervalSince(started)
                activeSegmentStartedAt = nil
            }
            isPaused = true
            hudState.isPaused = true
            borderWindow?.setPaused(true)
            engine.setPaused(true)
        }
    }

    func stopRecording(discard: Bool = false) {
        guard phase == .recording else { return }
        phase = .finalizing
        stopTickTimer()
        teardownActiveRecordingUI()

        let activeEngine = self.engine
        self.engine = nil

        Task {
            do {
                let result = try await activeEngine?.stop(discard: discard)
                self.phase = .idle
                self.isPaused = false
                self.elapsedSeconds = 0

                if discard {
                    ScreenToastHUD.shared.show("已取消并丢弃录屏", systemImage: "trash.fill", duration: 1.0)
                    return
                }
                if let result {
                    SoundEffectPlayer.shared.play(.screenshotCopy)
                    if let archived = RecordingHistoryStore.shared.archiveRecording(from: result) {
                        RecordingPreviewWindowController.shared.show(historyItem: archived, isNewlyRecorded: true)
                    } else {
                        RecordingPreviewWindowController.shared.show(result: result)
                    }
                }
            } catch {
                self.phase = .idle
                self.isPaused = false
                self.elapsedSeconds = 0
                ScreenToastHUD.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", duration: 2.0)
            }
        }
    }

    private func handleUnexpectedStreamError(_ error: Error) {
        guard phase == .recording else { return }
        stopRecording(discard: false)
        NSLog("[SnapClip] Recording stream interrupted: %@", error.localizedDescription)
    }

    private func startTickTimer() {
        stopTickTimer()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .recording else { return }
                let live: TimeInterval
                if self.isPaused {
                    live = self.accumulatedActiveDuration
                } else if let segStart = self.activeSegmentStartedAt {
                    live = self.accumulatedActiveDuration + Date().timeIntervalSince(segStart)
                } else {
                    live = self.accumulatedActiveDuration
                }
                // 仅整秒跳变时发布到全局 ObservableObject，并把磁盘文件大小 stat 挪到后台 utility 队列（主线程 0 磁盘 I/O，HUD 重绘频次再降 75%）
                let wholeSec = Int(live.rounded(.down))
                if wholeSec != Int(self.elapsedSeconds.rounded(.down)) || self.elapsedSeconds == 0 {
                    self.elapsedSeconds = TimeInterval(wholeSec)
                    self.hudState.elapsedSeconds = TimeInterval(wholeSec)
                    if let activeEngine = self.engine {
                        DispatchQueue.global(qos: .utility).async { [weak self] in
                            let nextSize = activeEngine.currentFileSizeBytes()
                            Task { @MainActor [weak self] in
                                guard let self, self.phase == .recording else { return }
                                if abs(nextSize - self.hudState.fileSizeBytes) >= 16_384 || self.hudState.fileSizeBytes == 0 {
                                    self.hudState.fileSizeBytes = nextSize
                                }
                            }
                        }
                    }
                }
            }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func teardownActiveRecordingUI() {
        LiquidGlassTooltipController.shared.hideImmediately()
        borderWindow?.orderOut(nil)
        borderWindow?.close()
        borderWindow = nil

        hudWindow?.orderOut(nil)
        hudWindow?.close()
        hudWindow = nil
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要开启「录屏与系统音频录制」权限"
        alert.informativeText = "请在「系统设置 -> 隐私与安全性 -> 录屏与系统音频录制」中勾选「轻匣」后重试。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            PermissionsService.shared.openScreenRecordingSettings()
        }
    }

    private func showRecorderError(_ error: Error) {
        if case ScreenRecorderError.permissionDenied = error {
            showPermissionAlert()
            return
        }
        ScreenToastHUD.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", duration: 2.4)
    }
}
