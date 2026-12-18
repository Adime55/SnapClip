<div align="center">

# 轻匣 · SnapClip

### 一款 5.3 MB 吊打 4 个效率软件的原生四合一神器（macOS + Windows 全开源）

**极速截图 · 标注 · 原地 OCR · 一键对照翻译 · 60fps 硬件录屏与裁切 · 剪贴板历史 · 快捷短语**

*拒绝臃肿 Electron · 拒绝花哨冗余功能 · 拒绝广告与订阅 · 只留每天用上百次的极致手感*

[![macOS](https://img.shields.io/badge/macOS-14.0%2B%20Universal%205.3MB-000000?logo=apple)](https://github.com/Adime55/SnapClip/releases/latest)
[![Windows](https://img.shields.io/badge/Windows-10%2F11%20x64%20原生版-0078D6?logo=windows&logoColor=white)](https://github.com/Adime55/snapclip-windows)
[![Swift](https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-100%25%20Native-F05138?logo=swift&logoColor=white)](#硬核工程实力)
[![Tests](https://img.shields.io/badge/Invariant%20Tests-20%20Passed-34C759)](#从源码构建开发者)
[![License](https://img.shields.io/badge/License-MIT-5E5CE6)](./LICENSE)

[**一键下载 macOS / Windows 安装包**](https://github.com/Adime55/SnapClip/releases/latest) · [**Windows 源码仓库**](https://github.com/Adime55/snapclip-windows) · [**快捷键肌肉记忆**](#默认快捷键速查) · [**反馈与交流**](#反馈交流与请作者喝咖啡)

</div>

---

## 为什么「轻匣」能直接取代你桌面上 4 个常驻软件？

打开你的菜单栏或系统托盘数一数：是不是同时挂着 **1 个截图软件 + 1 个剪贴板软件 + 1 个快捷短语软件 + 1 个录屏软件**？
不仅内存吃掉几百 MB、快捷键天天打架、动不动失灵卡顿，很多软件还塞满你一年用不上一次的冗余功能，甚至弹窗收费。

**轻匣（SnapClip）只做减法，不做妥协**：把这 4 个最高频的生产力刚需，用 **100% 平台原生图形与硬件编码栈** 熔炼成一个极轻、极快、美得像系统自带的 **Apple Liquid Glass 液态玻璃效率工具**：

| 对比维度 | 传统 4 款软件拼接 | 轻匣 · SnapClip |
| :--- | :--- | :--- |
| **安装包体积** | 150 ~ 500 MB（多套 Electron / 臃肿运行时） | **macOS 通用版仅 5.3 MB**（Apple Silicon + Intel 双架构） |
| **静默驻留占用** | 300 ~ 800 MB 内存，多后台进程互抢热键 | **稳态 0.0% CPU · ~70 MB 内存**，单进程零冲突 |
| **截图标注流** | 点按钮切工具、手抖画歪、还要点“复制” | **`⌥1` 呼出 → `1` 框选 / `4` 箭头 → `C` 秒复制**，1 秒行如流水 |
| **OCR & 翻译** | 弹独立大窗打断思路，想翻译还要切网页 | **`O` 原地划词提字 · `T` 一键逐句/双栏对照翻译** |
| **轻便录屏** | 录个 10 秒小视频要开 OBS，录完还要开剪映裁首尾 | **`⌥2` 自动识窗/回车全屏 · 60fps 硬件编码不卡鼠标 · 录完秒裁首尾，复制后自动删** |
| **剪贴板 & 短语** | 找图片像开盲盒，常用话术被挤没了还得重打 | **悬停左侧自动放大看图 · 原生拖出直发微信 · 剪贴板一键转短语 · 单条短语绑全局热键** |
| **跨平台 & 费用** | 动辄买断/年费会员，数据云端不透明 | **macOS + Windows 双端 100% 免费开源（MIT），数据纯本地离线** |

---

## 立即下载（macOS & Windows 双平台）

前往 [**Releases 最新版本页**](https://github.com/Adime55/SnapClip/releases/latest) 一键获取对应系统安装包：

| 平台 | 安装包文件 | 适用系统 | 源码仓库 |
| :--- | :--- | :--- | :--- |
| **macOS 通用版** | [**`SnapClip-v1.0.1-macOS-Universal.dmg`**](https://github.com/Adime55/SnapClip/releases/download/v1.0.1/SnapClip-v1.0.1-macOS-Universal.dmg)（`5.3 MB`） | macOS 14.0+（Apple Silicon M 系列 & Intel） | 本仓库（SwiftUI + AppKit） |
| **Windows 64 位** | [**`SnapClip-v1.0.0-Windows-x64-Setup.exe`**](https://github.com/Adime55/SnapClip/releases/download/v1.0.1/SnapClip-v1.0.0-Windows-x64-Setup.exe)（自包含免配环境） | Windows 10 / 11 (x64) | [**Adime55/snapclip-windows**](https://github.com/Adime55/snapclip-windows)（C# .NET 8 WPF） |

<details>
<summary><b>macOS 首次打开提示“无法验证开发者”怎么 10 秒解决？（点击展开）</b></summary>

1. 将 DMG 内的 **`轻匣.app`** 拖入 **`Applications（应用程序）`** 文件夹并打开；
2. 若系统弹出提示，先点「完成 / 好」关闭；
3. 打开 **系统设置 → 隐私与安全性**，滑到最底部找到「轻匣」，点击 **仍要打开** 即可（之后永久免提示）；
4. 打开顶部菜单栏轻匣图标 → **偏好设置 → 权限诊断**，开启 **辅助功能**（用于单击直填短语/剪贴板）与 **录屏与系统音频录制**（用于截图与录屏）。

</details>

<details>
<summary><b>Windows 首次打开 SmartScreen 提示怎么放行？（点击展开）</b></summary>

双击 `SnapClip-v1.0.0-Windows-x64-Setup.exe`，若 Windows Defender SmartScreen 提示“已保护你的电脑”，点击 **更多信息 → 仍要运行** 即可完成安装（全部源码在 [snapclip-windows](https://github.com/Adime55/snapclip-windows) 公开可查）。

</details>

---

## 四大核心模块：把每天高频操作做到极致

### 1. 极速截图 · 丝滑标注 · 原地 OCR · 一键对照翻译
- **120Hz 全 GPU 矢量画布**：冻结底图常驻 GPU 纹理，拖动选区、窗口自动吸附、缩放 8 圆点 **0 次 CPU 重绘 4K/5K 大图**，跟手如原生系统。
- **数字键 1～7 行如流水**：`1` 矩形、`2` 椭圆、`3` 丝滑画笔、`4` 箭头、`5` 马赛克、`6` 文字、`7` 自动递增序号；按住 `Shift` 强约束正方/正圆/水平或 45° 笔直箭头；按 `C` / `Enter` / 双击选区瞬间复制并伴随清脆反馈音效。
- **原地离线 OCR（`O`）**：直接调用 Apple Vision 本地神经网络，**在截图原地直接叠出可选文字层**，划哪句复制哪句，绝不突兀弹出外窗打断思路。
- **一键多语言对照翻译（`T`）**：自动识别中/英/日/韩等语种，优雅弹出液态玻璃双语窗，支持 **逐句对照** 与 **左右双栏** 切换，一键复制译文或双语全文。
- **桌面贴图（`P`）& 延迟 3 秒截图**：随时钉在屏幕最前对照，菜单栏一键延迟 3 秒轻松截取右键菜单与悬停气泡。

### 2. 轻便 60 / 30 / 24fps 硬件录屏 · 首尾裁切 · 历史管理
- **零卡顿苹果硬件录屏内核**：基于 `ScreenCaptureKit + VideoToolbox`，全档位直出硬件原生 **`NV12 + BT.709 + RealTime`** 编码（相比传统 `32BGRA` 显存带宽直降 **62.5%+**），内置**单在途帧背压保护闸门**与非抢占式队列调度，**60fps 飙高速移动鼠标也绝不卡顿**。
- **三种目标零脑暴**：`⌥2` 呼出后悬停自动吸附窗口、拖动自由框选区域、鼠标在空白处直接按 `Enter` 立刻录制整个屏幕（按 `F` 一键切回全屏）。
- **直观底部直调**：三档画质（超清 `60fps` / 高清 `30fps` / 轻量分享 `24fps`）+ **录系统声音** + **录鼠标指针** 一键开关。
- **录后秒开轻量化剪辑台**：拖动左右紫色手柄即时预览并高速裁切首尾废片，支持 **保存到…**、**复制到剪贴板**、以及超省心的 **复制后自动删除**（粘贴给朋友后自动清掉磁盘临时文件）。
- **专属「屏幕录制」历史页签**：每次录制自动归档，异步生成首帧缩略图，支持收藏置顶防淘汰、关键词检索、随时回放二次裁切、以及直接拖出 MP4 发给微信/飞书。

### 3. 剪贴板历史 · 左侧悬停放大看图 · 原生拖拽直发
- **全格式深度兼容**：纯文本、代码、链接、截图、本地文件、乃至**微信复制的特殊格式图片**全部完美收录展示。
- **悬停左侧自动大图预览**：鼠标滑过剪贴板里的图片记录，主浮窗左侧瞬间弹出高清放大预览卡（贴近屏幕左边缘自动智能右翻），再也不用盲猜哪张是哪张。
- **原生 CoreDrag 拖出发送**：图片、视频、文件直接按住拖进微信聊天框、浏览器上传区或 Finder。
- **呼出即搜（支持中文拼音）**：`⌘1` 呼出浮窗直接打字就能实时过滤，**单击/双击直填输入框**，智能避让底部聊天输入框绝不遮挡；自动屏蔽 1Password、Bitwarden 等密码管理器，护住隐私。

### 4. 快捷短语 · 一键从剪贴板收藏 · 每条绑定独立热键
- **剪贴板一键转存短语**：经常要发的话术、Prompt、地址、邮箱，点一下直接存进快捷短语，再也不怕被新复制的内容顶掉。
- **顶部极速一行快添**：不用层层弹窗，顶部直接输入回车立刻入库，支持多分组、鼠标上下拖拽排序。
- **每条短语绑定独立全局快捷键**：在任何软件的输入框里，连浮窗都不用开，直接按下你的专属快捷键，整段话瞬间自动填入！
- **动态模板变量**：内置 `{clipboard}`、`{date}`、`{time}`、`{datetime}`、`{weekday}` 一键插入（比如做一条 `帮我排查这个报错：\n{clipboard}`，复制完报错按一下快捷键直接发给 AI！）。

---

## 默认快捷键速查

| 场景 | macOS 默认键 | Windows 默认键 | 效果 |
| :--- | :--- | :--- | :--- |
| **区域截图** | `⌥ 1` | `Alt + 1` | 呼出全 GPU 截图（标注 / OCR / 翻译 / 贴图） |
| **轻便录屏** | `⌥ 2` | `Alt + 2` | 呼出录屏选区（录屏中再按立刻停止并进入裁切预览） |
| **剪贴板历史** | `⌘ 1` | `Ctrl + 1` | 呼出 / 收起剪贴板，呼出即搜、单击直填 |
| **快捷短语** | `⌥ ⌥`（双击 Option）或 `⌃ S` | 双击 `Alt` 或 `Ctrl + Alt + S` | 呼出 / 收起快捷短语，单击直填 |
| **截图工具切换** | `1` ~ `7` | `1` ~ `7` | 1矩形 / 2椭圆 / 3画笔 / 4箭头 / 5马赛克 / 6文字 / 7序号 |
| **截图收尾** | `C` / `⏎` / `O` / `T` / `P` | `C` / `Enter` / `O` / `P` | 秒复制 / 原地 OCR / 一键翻译 / 桌面贴图 |
| **录屏开录** | `⏎` / `F` / `Esc` | `Enter` / `F` / `Esc` | 立即开录（空白处全屏）/ 切回全屏 / 退出 |
| **浮窗导航** | `Tab` / `← →` / `↑ ↓` / `Space` | `Tab` / `← →` / `↑ ↓` / `Space` | 切页签 / 切分组 / 选行 / 预览全文或大图 |

> 所有全局快捷键均可自由自定义，内置实时冲突拦截；每条快捷短语还支持单独配置专属直填热键。

---

## 硬核工程实力

轻匣不是套壳玩具，而是一套按生产级标准打磨、有完整属性测试兜底的原生工程：

- **零第三方重依赖**：macOS 版纯 SwiftPM + 系统原生框架（SwiftUI / AppKit / ScreenCaptureKit / VideoToolbox / Vision / SQLite3），通用版 DMG 压缩后仅 **5.3 MB**。
- **全套 Apple Liquid Glass 视觉统一**：主浮窗、截图工具栏、录屏选区与悬浮计时条、右键菜单、全局悬停快捷键气泡（Tooltip）、设置页全面适配浅色与深色模式。
- **20 项不变量 & 属性回归测试**（[InvariantPropertyTests.swift](./Tests/SnapClipTests/InvariantPropertyTests.swift)）：覆盖热键防冲突与双引擎防吞键、双击状态机纯度、浮窗防遮挡底部输入框、硬件编码 `NV12 + RealTime` 与背压丢帧闸门、录屏时间轴裁切安全、贴图自由拖拽与 `P` 键直达、剪贴板悬停大图防排队瞬显、短语外键自愈与拖拽排序、多语种翻译解析等核心铁律。
- **100% 透明隐私**：全部历史与短语仅存于本地 `~/Library/Application Support/SnapClip/` 的 SQLite 中；正常运行零联网、零统计埋点（仅主动点截图「对照翻译」时才请求翻译接口）。

---

## 从源码构建（开发者）

### macOS 版（本仓库）
环境要求：**macOS 14.0+**、**Xcode Command Line Tools（Swift 5.9+）**。

```bash
# 1. 克隆仓库
git clone https://github.com/Adime55/SnapClip.git
cd SnapClip

# 2. 运行全部 18 项属性与不变量回归测试
swift test

# 3. 编译 Release 版本并安装到 /Applications/轻匣.app
# （自动识别本机 Apple Development / Developer ID 证书，无开发者账号时自动 ad-hoc 签名）
./build_app.sh

# 4. 打包 Apple Silicon + Intel 通用版 DMG（输出至 dist/）
./package_dmg.sh
```

### Windows 版
前往 [**Adime55/snapclip-windows**](https://github.com/Adime55/snapclip-windows) 查看完整 C# .NET 8 WPF 源码与一键构建脚本。

---

## 反馈交流与请作者喝咖啡

- 觉得顺手好用？点右上角一颗 **Star ⭐** 就是给独立开源作者最大的鼓励！
- 有任何 Bug 反馈、顺手的新点子或想参与共建，欢迎直接提 [GitHub Issue](https://github.com/Adime55/SnapClip/issues) 或 Pull Request。
- 想直接交流反馈或随心请作者喝杯咖啡，也可以在软件内 **偏好设置 → 打赏支持** 页面扫码联系作者微信或打赏支持。

## License

本项目与 Windows 版均采用 [MIT License](./LICENSE) 开源，免费无偿分享，欢迎自由使用、学习与二次开发。
