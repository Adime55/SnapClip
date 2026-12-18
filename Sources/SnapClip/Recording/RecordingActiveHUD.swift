import AppKit
import QuartzCore
import SwiftUI

/// 录制中实时状态（供悬浮控制胶囊与菜单栏共显）
final class RecordingActiveHUDState: ObservableObject {
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var fileSizeBytes: Int64 = 0
    @Published var isPaused: Bool = false
    @Published var qualityLabel: String = ""
}

/// 录制中非阻塞边界指示框（ignoresMouseEvents = true，且被 ScreenCaptureKit 自动排除绝不入画）
@objc(SnapClipRecordingBorderWindow)
final class RecordingBorderOverlayWindow: NSPanel {
    private let borderLayer = CAShapeLayer()

    init(captureGlobalRect: NSRect, isFullScreen: Bool) {
        let pad: CGFloat = isFullScreen ? 0 : 4
        let windowRect = captureGlobalRect.insetBy(dx: -pad, dy: -pad)
        super.init(
            contentRect: windowRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        sharingType = .readOnly
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false

        let host = NSView(frame: NSRect(origin: .zero, size: windowRect.size))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor

        let inset: CGFloat = isFullScreen ? 2.5 : 2.0
        let pathRect = NSRect(origin: .zero, size: windowRect.size).insetBy(dx: inset, dy: inset)
        borderLayer.path = CGPath(roundedRect: pathRect, cornerWidth: isFullScreen ? 0 : 6, cornerHeight: isFullScreen ? 0 : 6, transform: nil)
        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.strokeColor = NSColor(srgbRed: 0.96, green: 0.28, blue: 0.34, alpha: 0.90).cgColor
        borderLayer.lineWidth = isFullScreen ? 2.5 : 2.0
        borderLayer.lineDashPattern = isFullScreen ? nil : [7, 5]
        host.layer?.addSublayer(borderLayer)

        contentView = host
    }

    func setPaused(_ paused: Bool) {
        borderLayer.strokeColor = paused
            ? NSColor.systemOrange.withAlphaComponent(0.85).cgColor
            : NSColor(srgbRed: 0.96, green: 0.28, blue: 0.34, alpha: 0.90).cgColor
    }
}

/// 支持首次点击且允许非按钮区域丝滑拖拽的悬浮控制胶囊容器（修复 FirstMouseHostingView 阻断背景拖动的问题）
private final class DraggableHUDHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 录制中悬浮可拖拽 Apple Liquid Glass 控制胶囊（同样被 ScreenCaptureKit 自动排除绝不入画）
@objc(SnapClipRecordingControlHUDWindow)
final class RecordingControlHUDWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(
        state: RecordingActiveHUDState,
        anchorGlobalRect: NSRect,
        screenFrame: NSRect,
        onTogglePause: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onDiscard: @escaping () -> Void
    ) {
        let view = RecordingControlHUDView(
            state: state,
            onTogglePause: onTogglePause,
            onStop: onStop,
            onDiscard: onDiscard
        )
        let hosting = DraggableHUDHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize

        let margin: CGFloat = 14
        let originX = min(
            max(screenFrame.minX + margin, anchorGlobalRect.midX - size.width / 2),
            screenFrame.maxX - size.width - margin
        ).rounded()

        let originY: CGFloat
        if anchorGlobalRect.minY - size.height - 14 >= screenFrame.minY + margin {
            originY = (anchorGlobalRect.minY - size.height - 14).rounded()
        } else if anchorGlobalRect.maxY + 14 + size.height <= screenFrame.maxY - margin {
            originY = (anchorGlobalRect.maxY + 14).rounded()
        } else {
            // 全屏录制时优雅停靠在屏幕顶部中央偏下位置，不遮挡底部输入栏
            originY = (screenFrame.maxY - size.height - 46).rounded()
        }

        super.init(
            contentRect: NSRect(x: originX, y: originY, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        sharingType = .readOnly
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        contentView = hosting
    }
}

private struct RecordingControlHUDView: View {
    @ObservedObject var state: RecordingActiveHUDState
    let onTogglePause: () -> Void
    let onStop: () -> Void
    let onDiscard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isPulseDim = !state.isPaused && (Int(state.elapsedSeconds) % 2 == 1)
        HStack(spacing: 9) {
            // 1Hz 随秒轻呼吸红点（彻底取代 60/120fps repeatForever，把 CPU/GPU 留给 60fps 硬件编码）
            HStack(spacing: 6) {
                Circle()
                    .fill(state.isPaused ? Color.orange : Color(red: 0.96, green: 0.24, blue: 0.30))
                    .frame(width: 8, height: 8)
                    .opacity(isPulseDim ? 0.38 : 1.0)
                    .animation(.easeInOut(duration: 0.42), value: isPulseDim)

                Text(RecordingGeometry.formatClock(state.elapsedSeconds))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LiquidGlass.inkPrimary(colorScheme))
                    .fixedSize()

                Text(state.fileSizeBytes > 0 ? RecordingGeometry.formatFileSize(state.fileSizeBytes) : "0 KB")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(LiquidGlass.inkSecondary(colorScheme))
                    .monospacedDigit()
                    .frame(minWidth: 48, alignment: .trailing)
                    .fixedSize()
            }
            .padding(.leading, 4)

            Rectangle()
                .fill(LiquidGlass.hairline(colorScheme))
                .frame(width: 0.75, height: 16)

            // 暂停 / 继续
            AppleGlassIconButton(
                systemImage: state.isPaused ? "play.fill" : "pause.fill",
                help: state.isPaused ? "继续录制" : "暂停录制",
                size: 26,
                action: onTogglePause
            )

            // 停止并预览裁切
            Button(action: onStop) {
                HStack(spacing: 4.5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                    Text("完成")
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(
                    LiquidGlassActiveCapsule(
                        tintTop: Color(red: 0.98, green: 0.36, blue: 0.38),
                        tintBottom: Color(red: 0.88, green: 0.19, blue: 0.28),
                        glowColor: Color(red: 0.96, green: 0.28, blue: 0.34),
                        glowRadius: 7
                    )
                )
            }
            .buttonStyle(.plain)
            .glassTooltip("停止录制并进入预览与裁切", shortcut: AppSettings.shared.recordingShortcut.displayString)

            // 丢弃取消
            AppleGlassIconButton(
                systemImage: "trash",
                help: "取消并丢弃本次录屏",
                size: 26,
                action: onDiscard
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                LiquidGlass.panelTint(colorScheme)
                WindowDragAreaView()
            }
            .clipShape(Capsule())
        }
        .overlay(
            Capsule()
                .stroke(LiquidGlass.outerBorderGradient(colorScheme), lineWidth: 1.0)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 16, y: 6)
        .padding(8)
        .fixedSize()
    }
}
