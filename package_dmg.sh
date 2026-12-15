#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="轻匣"
VERSION="1.0.0"
DIST_DIR="${PROJECT_DIR}/dist"
STAGE_DMG_DIR="${PROJECT_DIR}/.build/dmg_stage"
STAGE_APP="${PROJECT_DIR}/.build/${APP_NAME}.app"
DMG_NAME="${APP_NAME}_v${VERSION}_macOS通用版.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

echo "==> [1/3] Building Universal (arm64 + x86_64) signed ${APP_NAME}.app..."
SNAPCLIP_UNIVERSAL=1 "${PROJECT_DIR}/build_app.sh"

echo "==> [2/3] Preparing DMG staging folder..."
rm -rf "${STAGE_DMG_DIR}"
mkdir -p "${STAGE_DMG_DIR}" "${DIST_DIR}"

ditto "${STAGE_APP}" "${STAGE_DMG_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DMG_DIR}/Applications"

cat > "${STAGE_DMG_DIR}/安装与使用说明.txt" <<'README'
轻匣 (SnapClip) v1.0.0 — macOS 原生截图 · 录屏 · 剪贴板 · 快捷短语四合一工具
支持系统：macOS 14.0 及以上（Apple Silicon M 系列与 Intel Mac 通用）
开源地址：https://github.com/Adime55/SnapClip

==============================
一、安装步骤（30 秒搞定）
==============================
1. 将本窗口中的「轻匣.app」直接拖到右侧「Applications（应用程序）」文件夹中。
2. 从「应用程序」或启动台打开「轻匣」。
3. 若首次打开时系统提示“无法验证开发者 / Apple 无法检查其是否包含恶意软件”：
   - 点「完成」或「好」关闭弹窗；
   - 打开「系统设置 → 隐私与安全性」，拉到最下方找到关于「轻匣」的提示，点「仍要打开」并输入开机密码即可（之后永久不再提示）。
4. 首次进入后建议在「偏好设置 → 权限诊断」中开启两项系统权限（本地离线运行，不收集任何隐私）：
   - 辅助功能：用于点击短语/剪贴板后自动填入当前输入框，以及双击 Option 呼出短语；
   - 录屏与系统音频录制：用于区域截图、自动识窗与屏幕录制。

==============================
二、默认快捷键速查
==============================
【全局触发】
- ⌥1（Option + 1）：区域截图（标注 / OCR / 一键对照翻译 / 贴图）
- ⌥2（Option + 2）：轻便录屏（自动识窗 / 空白回车全屏 / 手绘框选）
- ⌘1（Command + 1）：打开剪贴板历史
- ⌥⌥（快速双击 Option）或 ⌃S（Control + S）：打开快捷短语
（以上全部可在顶部菜单栏图标 → 偏好设置 → 快捷键 中自定义）

【截图内快捷操作】
- 数字键 1~7 切换工具：1矩形 / 2椭圆 / 3画笔 / 4箭头 / 5马赛克 / 6文字 / 7序号
- 按住 Shift：画正方形 / 正圆 / 笔直水平或 45° 箭头
- C / 回车 / 双击选区：复制截图并完成；Esc：取消退出
- O：原地实时 OCR 识字（原地划词，⌘C 局部复制，C/回车 复制收工，⌘⏎ 直接粘贴）
- T：一键中英/多语种对照翻译（支持逐句对照与左右双栏）
- P：将选区置顶贴图到桌面悬浮对比
- 右键：清空选区重选 / 退出截图；方向键：1px 微调选区

【轻便录屏】
- ⌥2 进入选区：鼠标悬停自动吸附窗口，拖框自定义区域，空白处直接按回车录全屏，F 一键切全屏
- 底部可直调画质（超清 60fps / 高清 30fps / 轻量分享）、录系统声音与录鼠标开关
- 录完直接弹窗预览：拖动左右紫色手柄首尾裁切，一键保存、复制到剪贴板或复制后自动删除
- 所有录屏自动归档到主浮窗「屏幕录制」页签，支持收藏置顶、检索、二次裁切与拖出发送

【浮窗内快捷操作】
- 呼出浮窗后直接打字即可实时搜索（支持中文拼音）
- ↑ / ↓ 选行，← / → 切换分组或分类，Tab 循环切换「剪贴板 / 快捷短语 / 屏幕录制」
- 单击 / 双击 / 回车：直接填入当前光标输入框；Space：预览全文或原图
- 鼠标悬停剪贴板图片自动向左侧弹出放大预览；图片/视频/文件支持直接拖出到微信/浏览器
- 短语支持顶部极速添加、每条绑定独立全局快捷键、{clipboard}/{date}/{time} 动态模板与拖拽排序
README

echo "==> [3/3] Creating compressed DMG: ${DMG_PATH}..."
rm -f "${DMG_PATH}"
hdiutil create \
  -volname "${APP_NAME} v${VERSION}" \
  -srcfolder "${STAGE_DMG_DIR}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}"

echo "==> Verifying DMG & universal architecture..."
hdiutil verify "${DMG_PATH}"
lipo -info "${STAGE_APP}/Contents/MacOS/SnapClip"
ls -lh "${DMG_PATH}"
echo "✅ Release DMG ready: ${DMG_PATH}"
