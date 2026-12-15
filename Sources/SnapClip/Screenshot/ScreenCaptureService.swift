import AppKit
import CoreGraphics
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplaysFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得录屏与系统音频录制权限，请在「系统设置 -> 隐私与安全性 -> 录屏与系统音频录制」中勾选「轻匣」后重试。"
        case .noDisplaysFound:
            return "未检测到可截取的显示器。"
        case .captureFailed(let detail):
            return "截图采集失败：\(detail)"
        }
    }
}

enum ScreenCaptureService {
    /// 采集当前全部显示器的无损快照以及可见窗口候选框
    @MainActor
    static func captureAllDisplays() async throws -> [CaptureDisplaySnapshot] {
        if !CGPreflightScreenCaptureAccess() {
            let granted = CGRequestScreenCaptureAccess()
            PermissionsService.shared.refresh()
            if !granted {
                throw ScreenCaptureError.permissionDenied
            }
        }

        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            PermissionsService.shared.refresh()
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw ScreenCaptureError.noDisplaysFound
        }

        let rawWindowInfos = fetchVisibleWindowBounds()

        struct DisplayCaptureInput {
            let index: Int
            let screen: NSScreen
            let displayID: CGDirectDisplayID
            let scale: CGFloat
            let filter: SCContentFilter
            let config: SCStreamConfiguration
            let windowRects: [WindowRectInfo]
        }

        var inputs: [DisplayCaptureInput] = []
        for (idx, screen) in screens.enumerated() {
            guard let displayID = screen.displayID,
                  let scDisplay = shareableContent.displays.first(where: { $0.displayID == displayID }) else {
                continue
            }

            let scale = max(1.0, screen.backingScaleFactor)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((screen.frame.width * scale).rounded()))
            config.height = max(1, Int((screen.frame.height * scale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false
            config.pixelFormat = kCVPixelFormatType_32BGRA

            let filter = SCContentFilter(display: scDisplay, excludingWindows: [])

            let displayBounds = CGDisplayBounds(displayID)
            var displayWindows: [WindowRectInfo] = []
            for raw in rawWindowInfos {
                let clipped = raw.bounds.intersection(displayBounds)
                guard !clipped.isNull, clipped.width >= 32, clipped.height >= 32 else { continue }
                let localRect = CGRect(
                    x: clipped.origin.x - displayBounds.origin.x,
                    y: clipped.origin.y - displayBounds.origin.y,
                    width: clipped.width,
                    height: clipped.height
                )
                displayWindows.append(WindowRectInfo(
                    windowID: raw.windowID,
                    ownerName: raw.ownerName,
                    title: raw.title,
                    frameInView: localRect
                ))
            }

            inputs.append(DisplayCaptureInput(
                index: idx,
                screen: screen,
                displayID: displayID,
                scale: scale,
                filter: filter,
                config: config,
                windowRects: displayWindows
            ))
        }

        guard !inputs.isEmpty else {
            throw ScreenCaptureError.noDisplaysFound
        }

        // 多屏并发抓取，消除串行等待
        let capturedPairs: [(Int, CGImage)] = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for item in inputs {
                let idx = item.index
                let filter = item.filter
                let config = item.config
                group.addTask {
                    do {
                        let image = try await SCScreenshotManager.captureImage(
                            contentFilter: filter,
                            configuration: config
                        )
                        return (idx, image)
                    } catch {
                        throw ScreenCaptureError.captureFailed(error.localizedDescription)
                    }
                }
            }
            var pairs: [(Int, CGImage)] = []
            for try await pair in group {
                pairs.append(pair)
            }
            return pairs
        }

        let imageByIndex = Dictionary(uniqueKeysWithValues: capturedPairs)
        let snapshots: [CaptureDisplaySnapshot] = inputs.compactMap { item in
            guard let cgImage = imageByIndex[item.index] else { return nil }
            return CaptureDisplaySnapshot(
                screen: item.screen,
                displayID: item.displayID,
                cgImage: cgImage,
                scaleFactor: item.scale,
                windowRects: item.windowRects
            )
        }

        if snapshots.isEmpty {
            throw ScreenCaptureError.noDisplaysFound
        }
        return snapshots
    }

    /// 供截图与录屏共享的可见窗口实时探测（已剔除自身进程、桌面壁纸与隐藏层）
    static func visibleWindows(for displayID: CGDirectDisplayID) -> [WindowRectInfo] {
        let rawWindowInfos = fetchVisibleWindowBounds()
        let displayBounds = CGDisplayBounds(displayID)
        var displayWindows: [WindowRectInfo] = []
        for raw in rawWindowInfos {
            let clipped = raw.bounds.intersection(displayBounds)
            guard !clipped.isNull, clipped.width >= 32, clipped.height >= 32 else { continue }
            let localRect = CGRect(
                x: clipped.origin.x - displayBounds.origin.x,
                y: clipped.origin.y - displayBounds.origin.y,
                width: clipped.width,
                height: clipped.height
            )
            displayWindows.append(WindowRectInfo(
                windowID: raw.windowID,
                ownerName: raw.ownerName,
                title: raw.title,
                frameInView: localRect
            ))
        }
        return displayWindows
    }

    private struct RawWindowEntry {
        let windowID: CGWindowID
        let ownerName: String
        let title: String
        let bounds: CGRect
    }

    private static func fetchVisibleWindowBounds() -> [RawWindowEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        var results: [RawWindowEntry] = []

        for info in list {
            let pid = info[kCGWindowOwnerPID as String] as? pid_t ?? 0
            if pid == selfPID { continue }

            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if layer != 0 { continue }

            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.01 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 32, bounds.height >= 32 else {
                continue
            }

            let windowID = info[kCGWindowNumber as String] as? CGWindowID ?? 0
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""
            results.append(RawWindowEntry(windowID: windowID, ownerName: ownerName, title: title, bounds: bounds))
        }

        return results
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }
}
