import AppKit
import CoreGraphics

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select
    case rect
    case ellipse
    case arrow
    case brush
    case mosaic
    case text
    case number

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "调整选区"
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .brush: return "画笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        case .number: return "序号"
        }
    }

    var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .brush: return "scribble.variable"
        case .mosaic: return "checkerboard.rectangle"
        case .text: return "textformat"
        case .number: return "1.circle"
        }
    }
}

struct AnnotationColor: Identifiable, Equatable {
    let id: String
    let name: String
    let nsColor: NSColor

    static let palette: [AnnotationColor] = [
        AnnotationColor(id: "red", name: "红", nsColor: NSColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)),
        AnnotationColor(id: "orange", name: "橙", nsColor: NSColor(red: 1.0, green: 0.58, blue: 0.0, alpha: 1.0)),
        AnnotationColor(id: "yellow", name: "黄", nsColor: NSColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1.0)),
        AnnotationColor(id: "green", name: "绿", nsColor: NSColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1.0)),
        AnnotationColor(id: "blue", name: "蓝", nsColor: NSColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)),
        AnnotationColor(id: "purple", name: "紫", nsColor: NSColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1.0)),
        AnnotationColor(id: "white", name: "白", nsColor: .white),
        AnnotationColor(id: "black", name: "黑", nsColor: NSColor(white: 0.12, alpha: 1.0))
    ]

    static var defaultColor: AnnotationColor { palette[0] } // 默认红色（匹配原 iShot Pro 习惯）
}

enum StrokeWidthOption: CGFloat, CaseIterable, Identifiable {
    case thin = 2.5
    case medium = 4.5
    case thick = 8.0

    var id: CGFloat { rawValue }

    var dotDiameter: CGFloat {
        switch self {
        case .thin: return 5
        case .medium: return 8
        case .thick: return 11
        }
    }
}

struct AnnotationItem: Identifiable {
    let id = UUID()
    var tool: AnnotationTool
    var startPoint: CGPoint
    var endPoint: CGPoint
    var points: [CGPoint]
    var color: NSColor
    var lineWidth: CGFloat
    var text: String = ""
    var numberValue: Int = 1

    var normalizedRect: CGRect {
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }
}

struct WindowRectInfo {
    let windowID: CGWindowID
    let ownerName: String
    let title: String
    let frameInView: CGRect // 以该显示器左上角为原点的翻转视图坐标（points）
}

struct CaptureDisplaySnapshot {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let cgImage: CGImage
    let scaleFactor: CGFloat
    let windowRects: [WindowRectInfo]
}
