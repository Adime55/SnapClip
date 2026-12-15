#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="轻匣"
EXECUTABLE_NAME="SnapClip"
BUNDLE_ID="local.adime.SnapClip"
INSTALL_PATH="/Applications/${APP_NAME}.app"
SIGN_IDENTITY="${SNAPCLIP_SIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
  AUTO_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep -E "Developer ID Application|Apple Development" | head -n 1 | awk '{print $2}' || true)"
  if [[ -n "${AUTO_ID}" ]]; then
    SIGN_IDENTITY="${AUTO_ID}"
  else
    SIGN_IDENTITY="-"
  fi
fi
UNIVERSAL="${SNAPCLIP_UNIVERSAL:-0}"
SKIP_INSTALL="${SNAPCLIP_SKIP_INSTALL:-0}"

cd "${PROJECT_DIR}"
if [[ "${UNIVERSAL}" == "1" ]]; then
  echo "==> [1/5] Building ${EXECUTABLE_NAME} (release universal arm64 + x86_64)..."
  swift build -c release --arch arm64 --arch x86_64
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  echo "==> [1/5] Building ${EXECUTABLE_NAME} (release)..."
  swift build -c release
  BIN_DIR="$(swift build -c release --show-bin-path)"
fi
BIN_PATH="${BIN_DIR}/${EXECUTABLE_NAME}"

if [[ ! -x "${BIN_PATH}" ]]; then
  echo "ERROR: Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> [2/5] Generating macOS AppIcon.icns..."
ICON_WORK="${PROJECT_DIR}/.build/icon_work"
ICONSET_DIR="${ICON_WORK}/AppIcon.iconset"
rm -rf "${ICON_WORK}"
mkdir -p "${ICONSET_DIR}"

swift - "${ICONSET_DIR}" <<'SWIFT_ICON'
import AppKit
import CoreGraphics

let outDir = CommandLine.arguments[1]

func renderIcon(px: Int) -> Data? {
    let size = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let pad = size * 0.085
    let bodyRect = CGRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
    let corner = bodyRect.width * 0.225
    let squircle = CGPath(roundedRect: bodyRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // 柔和外阴影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.018), blur: size * 0.04, color: NSColor(srgbRed: 0.34, green: 0.28, blue: 0.86, alpha: 0.34).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(srgbRed: 0.96, green: 0.965, blue: 1.0, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // 渐变底板（Apple Liquid Glass 珠光柔白 -> 淡紫琉璃）
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let colors = [
        NSColor(srgbRed: 0.92, green: 0.925, blue: 0.995, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.975, green: 0.98, blue: 1.0, alpha: 1.0).cgColor,
        NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
            end: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY),
            options: []
        )
    }

    // 顶部柔和蓝紫光晕
    let glowColors = [
        NSColor(srgbRed: 0.56, green: 0.52, blue: 1.0, alpha: 0.26).cgColor,
        NSColor(srgbRed: 0.56, green: 0.52, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: bodyRect.midX, y: bodyRect.maxY * 0.85),
            startRadius: 0,
            endCenter: CGPoint(x: bodyRect.midX, y: bodyRect.maxY * 0.85),
            endRadius: bodyRect.width * 0.72,
            options: []
        )
    }

    // 后层淡紫玻璃卡片（象征剪贴板堆叠与轻匣收纳）
    let backCard = CGRect(
        x: bodyRect.minX + bodyRect.width * 0.25,
        y: bodyRect.minY + bodyRect.height * 0.30,
        width: bodyRect.width * 0.55,
        height: bodyRect.height * 0.46
    )
    let backPath = CGPath(roundedRect: backCard, cornerWidth: size * 0.075, cornerHeight: size * 0.075, transform: nil)
    ctx.addPath(backPath)
    ctx.setFillColor(NSColor(srgbRed: 0.54, green: 0.50, blue: 1.0, alpha: 0.22).cgColor)
    ctx.fillPath()

    // 前层主卡片（标志性蓝紫发光液态玻璃胶囊卡片）
    let frontCard = CGRect(
        x: bodyRect.minX + bodyRect.width * 0.18,
        y: bodyRect.minY + bodyRect.height * 0.20,
        width: bodyRect.width * 0.58,
        height: bodyRect.height * 0.48
    )
    let frontPath = CGPath(roundedRect: frontCard, cornerWidth: size * 0.085, cornerHeight: size * 0.085, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.022), blur: size * 0.06, color: NSColor(srgbRed: 0.49, green: 0.45, blue: 0.99, alpha: 0.48).cgColor)
    ctx.addPath(frontPath)
    ctx.setFillColor(NSColor(srgbRed: 0.48, green: 0.44, blue: 0.98, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(frontPath)
    ctx.clip()
    let cardGradColors = [
        NSColor(srgbRed: 0.44, green: 0.40, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.60, green: 0.56, blue: 1.00, alpha: 1.0).cgColor
    ] as CFArray
    if let cardGrad = CGGradient(colorsSpace: colorSpace, colors: cardGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            cardGrad,
            start: CGPoint(x: frontCard.minX, y: frontCard.minY),
            end: CGPoint(x: frontCard.maxX, y: frontCard.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // 前层玻璃卡片内描边高光
    ctx.addPath(frontPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.62).cgColor)
    ctx.setLineWidth(max(1.2, size * 0.015))
    ctx.strokePath()

    // 卡片内部纯白短语横条
    let lineH = size * 0.042
    let lineX = frontCard.minX + frontCard.width * 0.16
    let line1Y = frontCard.maxY - frontCard.height * 0.34
    let line2Y = frontCard.maxY - frontCard.height * 0.57
    let line3Y = frontCard.maxY - frontCard.height * 0.78

    let bar1 = CGRect(x: lineX, y: line1Y, width: frontCard.width * 0.48, height: lineH)
    let bar2 = CGRect(x: lineX, y: line2Y, width: frontCard.width * 0.66, height: lineH)
    let bar3 = CGRect(x: lineX, y: line3Y, width: frontCard.width * 0.38, height: lineH)

    ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
    ctx.addPath(CGPath(roundedRect: bar1, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
    ctx.fillPath()

    ctx.setFillColor(NSColor.white.withAlphaComponent(0.56).cgColor)
    ctx.addPath(CGPath(roundedRect: bar2, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
    ctx.addPath(CGPath(roundedRect: bar3, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
    ctx.fillPath()

    // 右上角液态蓝紫截图取景角标
    let bracketStroke = max(2.2, size * 0.032)
    let bx = bodyRect.maxX - bodyRect.width * 0.15
    let by = bodyRect.maxY - bodyRect.height * 0.15
    let bLen = bodyRect.width * 0.14
    ctx.setStrokeColor(NSColor(srgbRed: 0.47, green: 0.43, blue: 0.97, alpha: 0.92).cgColor)
    ctx.setLineWidth(bracketStroke)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: bx - bLen, y: by))
    ctx.addLine(to: CGPoint(x: bx, y: by))
    ctx.addLine(to: CGPoint(x: bx, y: by - bLen))
    ctx.strokePath()

    // 外框珠光内描边
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor(srgbRed: 0.56, green: 0.52, blue: 1.0, alpha: 0.28).cgColor)
    ctx.setLineWidth(max(1.2, size * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    if let png = renderIcon(px: px) {
        let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
        try png.write(to: url)
    }
}
SWIFT_ICON

ICNS_PATH="${ICON_WORK}/AppIcon.icns"
iconutil -c icns "${ICONSET_DIR}" -o "${ICNS_PATH}"

echo "==> [3/5] Assembling ${APP_NAME}.app bundle..."
STAGE_APP="${PROJECT_DIR}/.build/${APP_NAME}.app"
rm -rf "${STAGE_APP}"
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Resources"

cp "${BIN_PATH}" "${STAGE_APP}/Contents/MacOS/${EXECUTABLE_NAME}"
cp "${ICNS_PATH}" "${STAGE_APP}/Contents/Resources/AppIcon.icns"
if [[ -d "${PROJECT_DIR}/Sources/SnapClip/Resources" ]]; then
  cp -R "${PROJECT_DIR}/Sources/SnapClip/Resources/." "${STAGE_APP}/Contents/Resources/"
fi

cat > "${STAGE_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>轻匣需要录屏权限以进行本地区域截图与自动识别窗口边框（完全离线，不上传任何画面）。</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>轻匣需要辅助功能权限以在双击剪贴板或快捷短语后自动将内容粘贴到目标输入框。</string>
</dict>
</plist>
EOF

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "==> [4/5] Ad-hoc signing bundle (set SNAPCLIP_SIGN_IDENTITY for Developer ID / Apple Development)..."
  codesign --force --deep --sign - "${STAGE_APP}"
else
  echo "==> [4/5] Signing bundle with identity ${SIGN_IDENTITY}..."
  codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" "${STAGE_APP}"
fi
codesign --verify --deep --strict --verbose=2 "${STAGE_APP}"

if [[ "${SKIP_INSTALL}" == "1" ]]; then
  echo "✅ Done! Staged and signed at: ${STAGE_APP}"
else
  echo "==> [5/5] Installing to ${INSTALL_PATH}..."
  # 如果旧进程在运行，先温和退出再替换安装
  pkill -x "${EXECUTABLE_NAME}" 2>/dev/null || true
  sleep 0.3
  rm -rf "${INSTALL_PATH}"
  ditto "${STAGE_APP}" "${INSTALL_PATH}"
  codesign --verify --deep --strict "${INSTALL_PATH}"
  echo "✅ Done! Installed and signed at: ${INSTALL_PATH}"
fi
