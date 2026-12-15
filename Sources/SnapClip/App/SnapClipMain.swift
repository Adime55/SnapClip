import AppKit
import CoreGraphics
import Foundation

@main
struct SnapClipMain {
    static func main() {
        // 可选离线自检入口：验证 Vision OCR 引擎可用性，不改动任何用户数据
        if CommandLine.arguments.contains("--self-test-ocr") {
            let width = 760
            let height = 200
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                let sample = "轻匣 SnapClip 2026 OCR 测试"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 42, weight: .semibold),
                    .foregroundColor: NSColor.black
                ]
                NSAttributedString(string: sample, attributes: attrs).draw(at: NSPoint(x: 40, y: 74))
                NSGraphicsContext.restoreGraphicsState()

                if let cgImg = ctx.makeImage() {
                    let sem = DispatchSemaphore(value: 0)
                    var outputText = ""
                    var outputErr: String?
                    Task.detached {
                        do {
                            outputText = try await OCRService.recognizeText(from: cgImg)
                        } catch {
                            outputErr = error.localizedDescription
                        }
                        sem.signal()
                    }
                    sem.wait()
                    if let outputErr {
                        fputs("OCR_ERROR: \(outputErr)\n", stderr)
                        exit(1)
                    }
                    print("OCR_OK: \(outputText)")
                    exit(0)
                }
            }
            fputs("OCR_ERROR: failed to render sample image\n", stderr)
            exit(1)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
