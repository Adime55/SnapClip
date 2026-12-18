import AppKit
import ApplicationServices
import CoreGraphics

final class PermissionsService: ObservableObject {
    static let shared = PermissionsService()

    @Published private(set) var accessibilityGranted: Bool = false
    @Published private(set) var screenRecordingGranted: Bool = false

    private init() {
        refresh()
    }

    func refresh() {
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        if Thread.isMainThread {
            let axBecameGranted = !self.accessibilityGranted && ax
            if self.accessibilityGranted != ax { self.accessibilityGranted = ax }
            if self.screenRecordingGranted != sr { self.screenRecordingGranted = sr }
            if axBecameGranted { HotkeyManager.shared.ensureEventTapIfPermitted() }
        } else {
            DispatchQueue.main.async {
                let axBecameGranted = !self.accessibilityGranted && ax
                if self.accessibilityGranted != ax { self.accessibilityGranted = ax }
                if self.screenRecordingGranted != sr { self.screenRecordingGranted = sr }
                if axBecameGranted { HotkeyManager.shared.ensureEventTapIfPermitted() }
            }
        }
    }

    func refreshAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.refresh()
        }
    }

    @discardableResult
    func requestAccessibility(prompt: Bool = true) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let granted = AXIsProcessTrustedWithOptions(opts)
        DispatchQueue.main.async { self.accessibilityGranted = granted }
        return granted
    }

    @discardableResult
    func requestScreenRecording() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        DispatchQueue.main.async { self.screenRecordingGranted = granted }
        return granted
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
