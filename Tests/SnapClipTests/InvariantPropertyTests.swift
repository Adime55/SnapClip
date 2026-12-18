import AppKit
import XCTest
@testable import SnapClip

final class InvariantPropertyTests: XCTestCase {

    // MARK: - INV-1: NonactivatingFloatingPanel must perform Cmd+V/C/X/A even when NSApp is inactive / mainMenu nil

    func testNonactivatingPanelStandardEditShortcuts() {
        _ = NSApplication.shared
        let pb = NSPasteboard.general
        let savedBackup = pb.string(forType: .string)
        defer {
            pb.clearContents()
            if let savedBackup { pb.setString(savedBackup, forType: .string) }
        }

        pb.clearContents()
        pb.setString("SnapClip_Paste_Invariant", forType: .string)

        let panel = NonactivatingFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        panel.contentView = tv
        panel.makeFirstResponder(tv)

        // Cmd+V 必须把内容完整粘贴入文本框
        let cmdV = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9
        )!
        XCTAssertTrue(panel.performKeyEquivalent(with: cmdV))
        XCTAssertEqual(tv.string, "SnapClip_Paste_Invariant")

        // Cmd+A 必须全选
        let cmdA = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        )!
        XCTAssertTrue(panel.performKeyEquivalent(with: cmdA))
        XCTAssertEqual(tv.selectedRange().length, "SnapClip_Paste_Invariant".utf16.count)

        // Cmd+X 必须剪切清空文本
        let cmdX = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7
        )!
        XCTAssertTrue(panel.performKeyEquivalent(with: cmdX))
        XCTAssertEqual(tv.string, "")
    }

    // MARK: - INV-5A & INV-5B: PhraseStore FK self-healing + whitespace-title idempotency + JSON round-trip

    func testPhraseStoreForeignKeyRecoveryAndIdempotentImport() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapclip_prop_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sqlStore = SQLiteStore(customDirectory: tmpDir)
        let phraseStore = PhraseStore(store: sqlStore)

        // 传入空或已删除的非法 groupId，绝不能因为 SQLite FK 约束静默丢弃短语
        let added = phraseStore.addPhrase(groupId: "non-existent-group-id", title: "  测试标签  ", content: "测试正文123")
        XCTAssertNotNil(added, "Stale/missing groupId must fall back to a valid group and persist")
        XCTAssertEqual(added?.title, "测试标签")
        XCTAssertEqual(phraseStore.items.count, 1)

        // 空白内容必须被拒绝
        XCTAssertNil(phraseStore.addPhrase(groupId: added!.groupId, title: "空", content: "   \n\t  "))
        XCTAssertEqual(phraseStore.items.count, 1)

        // INV-5B: 带首尾空格的 title 必须命中去重，保证导出/重导幂等
        XCTAssertTrue(phraseStore.hasPhrase(groupId: added!.groupId, title: " 测试标签 ", content: "测试正文123"))
        XCTAssertTrue(phraseStore.hasPhrase(groupId: added!.groupId, title: "测试标签", content: "测试正文123"))

        let jsonData = try XCTUnwrap(phraseStore.exportBackupJSON())
        let reimport = try XCTUnwrap(phraseStore.importBackupJSON(jsonData))
        XCTAssertEqual(reimport.groupsAdded, 0)
        XCTAssertEqual(reimport.phrasesAdded, 0)
        XCTAssertEqual(phraseStore.items.count, 1)
    }

    // MARK: - INV-6A: Screenshot edge resize clamping invariant across 400+ extreme boundary rectangles

    func testSelectionResizeClampAlwaysPreservesMinSizeInsideBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let edgeXs: [CGFloat] = [-200, 0, 5, 700, 1430, 1437, 1440, 1600]
        let edgeYs: [CGFloat] = [-100, 0, 4, 450, 892, 898, 900, 1020]
        let widths: [CGFloat] = [0, 1, 3, 12, 100, 2000]
        let heights: [CGFloat] = [0, 1, 5, 12, 100, 1200]

        for x in edgeXs {
            for y in edgeYs {
                for w in widths {
                    for h in heights {
                        let clamped = AnnotationCanvasView.clampResizedRect(
                            CGRect(x: x, y: y, width: w, height: h),
                            within: bounds,
                            minSize: 12
                        )
                        XCTAssertGreaterThanOrEqual(clamped.width, 12)
                        XCTAssertGreaterThanOrEqual(clamped.height, 12)
                        XCTAssertGreaterThanOrEqual(clamped.minX, bounds.minX)
                        XCTAssertGreaterThanOrEqual(clamped.minY, bounds.minY)
                        XCTAssertLessThanOrEqual(clamped.maxX, bounds.maxX)
                        XCTAssertLessThanOrEqual(clamped.maxY, bounds.maxY)
                    }
                }
            }
        }
    }

    // MARK: - INV-7: Floating panel positioning never occludes bottom input box across all screen positions

    func testFloatingPanelPositionNeverOccludesBottomInputBox() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let panelSize = NSSize(width: 492, height: 396)
        let bottomInput = NSRect(x: 220, y: 65, width: 900, height: 90) // y: 65...155

        for mouseX in stride(from: 0, through: 1440, by: 160) {
            for mouseY in stride(from: 40, through: 860, by: 20) {
                let mouse = NSPoint(x: CGFloat(mouseX), y: CGFloat(mouseY))

                // Case A: AX focused bottom input box known -> panel must NEVER intersect it
                let originWithBox = FloatingPanelController.computePanelOrigin(
                    visibleFrame: visible,
                    panelSize: panelSize,
                    mouse: mouse,
                    focusedInputRect: bottomInput,
                    followMouse: true
                )
                let rectWithBox = NSRect(origin: originWithBox, size: panelSize)
                XCTAssertTrue(visible.contains(rectWithBox), "Panel escaped screen at mouse=\(mouse)")
                XCTAssertFalse(rectWithBox.intersects(bottomInput), "Panel overlapped AX input box at mouse=\(mouse), panel=\(rectWithBox)")

                // Case B: Electron webview (no AX box) -> panel must stay above bottom 155pt chat bar
                let originNoBox = FloatingPanelController.computePanelOrigin(
                    visibleFrame: visible,
                    panelSize: panelSize,
                    mouse: mouse,
                    focusedInputRect: nil,
                    followMouse: true
                )
                let rectNoBox = NSRect(origin: originNoBox, size: panelSize)
                XCTAssertTrue(visible.contains(rectNoBox), "Panel escaped screen (no AX) at mouse=\(mouse)")
                XCTAssertFalse(rectNoBox.intersects(bottomInput), "Panel overlapped bottom chat box (no AX) at mouse=\(mouse), panel=\(rectNoBox)")
            }
        }
    }

    // MARK: - INV-8: Double-tap modifier state machine must reject Carbon combos, mouse clicks & slow presses

    func testDoubleTapStateMachinePurity() {
        let hm = HotkeyManager.shared
        hm.resetDoubleTapState()

        // 1. 干净的双击 Option (间隔 200ms) -> 必须触发
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 1.00))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 1.08))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 1.22))
        XCTAssertTrue(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 1.30))

        // 2. Option + 鼠标点击 / Option + 按键 -> 绝不误触
        hm.resetDoubleTapState()
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 2.00))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: true, activeModifiers: .option, targetFlag: .option, timestamp: 2.05))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 2.10))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 2.20))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 2.28))

        // 3. 模拟 Carbon 热键 (Option+1) 触发后调用 resetDoubleTapState -> 紧接着单按一次 Option 绝不误触
        hm.resetDoubleTapState()
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 3.00))
        hm.resetDoubleTapState()
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 3.10))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 3.22))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 3.30))

        // 4. 长按 Option (>350ms) 后再单击 -> 绝不误触
        hm.resetDoubleTapState()
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 4.00))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 4.50))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: .option, targetFlag: .option, timestamp: 4.60))
        XCTAssertFalse(hm.feedDoubleTapSignal(isInterruptingInput: false, activeModifiers: [], targetFlag: .option, timestamp: 4.68))
    }

    // MARK: - INV-10: Clipboard payload classification priority

    func testClipboardClassificationPriority() {
        // 微信/QQ/飞书/Finder 复制单张本地图片 URL -> 必须归类为 .image 展示缩略图与原图
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/wx_photo.jpg")))
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/wx_photo.webp")))
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/iphone_pic.HEIC")))
        XCTAssertFalse(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/report.pdf")))
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.fileURL, .string], hasFileURLs: true, isSingleImageFile: true, rawString: "wx_photo.jpg"),
            .image
        )
        // 多文件或非图片文件 URL -> 归类为 .file
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.fileURL, .png, .string], hasFileURLs: true, isSingleImageFile: false, rawString: "a.pdf"),
            .file
        )
        // 明确包含 PNG / JPEG / WebP / HEIC 图像 + 回退文本/URL -> 必须保留为图片而不是文本
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.png, .string], hasFileURLs: false, rawString: "https://example.com/pic.png"),
            .image
        )
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [NSPasteboard.PasteboardType("org.webmproject.webp"), .string], hasFileURLs: false, rawString: "https://example.com/pic.webp"),
            .image
        )
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [NSPasteboard.PasteboardType("public.jpeg"), .string], hasFileURLs: false, rawString: "photo.jpg"),
            .image
        )
        // 富文本带 TIFF 预览 -> 归类为文本（不误当成截图）
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.rtf, .tiff, .string], hasFileURLs: false, rawString: "Hello World"),
            .text
        )
        // 纯链接 -> 归类为 .link
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.string], hasFileURLs: false, rawString: "https://example.com"),
            .link
        )
        // 纯 TIFF（无文本） -> 归类为 .image
        XCTAssertEqual(
            ClipboardMonitor.classifyPasteboard(types: [.tiff], hasFileURLs: false, rawString: nil),
            .image
        )
        // 纯空白字符串且无图无文件 -> 忽略
        XCTAssertNil(
            ClipboardMonitor.classifyPasteboard(types: [.string], hasFileURLs: false, rawString: "   \n  ")
        )
    }

    // MARK: - INV-11: Screenshot arrow-key nudge never shrinks or escapes bounds

    func testSelectionNudgeAlwaysPreservesSizeInsideBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rects = [
            CGRect(x: 0, y: 0, width: 120, height: 80),
            CGRect(x: 1320, y: 820, width: 120, height: 80),
            CGRect(x: 600, y: 400, width: 300, height: 200),
            CGRect(x: 0, y: 0, width: 1440, height: 900)
        ]
        let deltas: [(CGFloat, CGFloat)] = [(-1, 0), (1, 0), (0, -1), (0, 1), (-10, 0), (10, 0), (0, -10), (0, 10), (-999, 999), (999, -999)]

        for rect in rects {
            for (dx, dy) in deltas {
                let next = AnnotationCanvasView.clampNudgedRect(rect, dx: dx, dy: dy, within: bounds)
                XCTAssertEqual(next.size, rect.size, "Nudging must never alter selection dimensions")
                XCTAssertGreaterThanOrEqual(next.minX, bounds.minX)
                XCTAssertGreaterThanOrEqual(next.minY, bounds.minY)
                XCTAssertLessThanOrEqual(next.maxX, bounds.maxX)
                XCTAssertLessThanOrEqual(next.maxY, bounds.maxY)
            }
        }
    }

    // MARK: - INV-12: In-panel modals remain mutually exclusive & clean up prefill state

    func testPanelViewModelModalTransitionsAreMutuallyExclusive() {
        let vm = PanelViewModel()
        vm.showGroupManager = true
        vm.openNewPhraseEditor(prefillTitle: "自动标题", prefillContent: "剪贴板来的内容")
        XCTAssertTrue(vm.showPhraseEditor)
        XCTAssertFalse(vm.showGroupManager)
        XCTAssertNil(vm.previewItem)
        XCTAssertNil(vm.previewPhrase)
        XCTAssertEqual(vm.prefillPhraseTitle, "自动标题")
        XCTAssertEqual(vm.prefillPhraseContent, "剪贴板来的内容")

        vm.dismissEditorModals()
        XCTAssertFalse(vm.hasEditorModal)
        XCTAssertNil(vm.editingPhrase)
        XCTAssertNil(vm.prefillPhraseTitle)
        XCTAssertNil(vm.prefillPhraseContent)
    }

    // MARK: - INV-13: Screenshot numeric tool hotkeys (1-7 main & numpad) + smooth Bezier brush path

    func testScreenshotToolHotkeyMappingAndSmoothBrushPath() {
        // 主键盘 1-7 与小键盘 1-7 全部按工具栏顺序精准映射（3画笔 4箭头）
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 18), .rect)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 19), .ellipse)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 20), .brush)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 21), .arrow)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 23), .mosaic)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 22), .text)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 26), .number)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 83), .rect)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 85), .brush)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 86), .arrow)
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 87), .mosaic)
        XCTAssertNil(ScreenshotCoordinator.annotationTool(forKeyCode: 8)) // C 键绝不误映射到标注工具

        // 二次贝塞尔平滑路径在空点/单点/多点下绝不崩溃且准确覆盖起终点
        XCTAssertTrue(AnnotationCanvasView.smoothBrushPath(points: []).isEmpty)
        let pts = [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 20), CGPoint(x: 80, y: 70), CGPoint(x: 120, y: 50)]
        let path = AnnotationCanvasView.smoothBrushPath(points: pts)
        XCTAssertFalse(path.isEmpty)
        XCTAssertEqual(path.currentPoint, pts.last)
        XCTAssertNotNil(AnnotationCanvasView.arrowPath(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 50), lineWidth: 4.5))
        XCTAssertNil(AnnotationCanvasView.arrowPath(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10.5, y: 10.5), lineWidth: 4.5))
    }

    // MARK: - INV-14: Phrase dynamic template variables + drag reorder persistence

    func testPhraseTemplateExpansionAndDragReorderPersistence() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 13; comps.hour = 21; comps.minute = 45
        let fixedDate = Calendar.current.date(from: comps)!

        XCTAssertFalse(PhraseTemplateExpander.containsDynamicVariables("普通文本 {not_a_token}"))
        XCTAssertTrue(PhraseTemplateExpander.containsDynamicVariables("请审查：\n{clipboard}"))

        let expanded = PhraseTemplateExpander.expand(
            "日期:{date} 时间:{time} 代码:\n{clipboard}",
            clipboardText: "let x = 42",
            now: fixedDate
        )
        XCTAssertEqual(expanded, "日期:2026-12-13 时间:21:45 代码:\nlet x = 42")

        // 无剪贴板文本时不残留原始占位符
        XCTAssertEqual(PhraseTemplateExpander.expand("A{clipboard}B", clipboardText: nil, now: fixedDate), "AB")

        // 拖拽排序持久化到 SQLite
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapclip_reorder_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let sqlStore = SQLiteStore(customDirectory: tmpDir)
        let store = PhraseStore(store: sqlStore)
        let g = store.addGroup(name: "测试组")
        let p1 = store.addPhrase(groupId: g.id, title: "一", content: "1")!
        let p2 = store.addPhrase(groupId: g.id, title: "二", content: "2")!
        let p3 = store.addPhrase(groupId: g.id, title: "三", content: "3")!

        store.reorderPhrase(draggedId: p3.id, targetId: p1.id)
        let orderedIds = store.filteredItems(groupId: g.id, query: "").map(\.id)
        XCTAssertEqual(orderedIds, [p3.id, p1.id, p2.id])
    }

    // MARK: - INV-15: Shift geometric constraint (square/circle + 45-deg arrow), type-to-search & privacy app exclusion

    func testShiftConstraintTypeToSearchAndPrivacyExclusion() {
        // Shift 矩形/椭圆必须锁定正方/正圆
        let sq = AnnotationCanvasView.applyShiftConstraint(tool: .rect, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 180, y: 130))
        XCTAssertEqual(abs(sq.x - 100), abs(sq.y - 100), accuracy: 0.001)
        XCTAssertEqual(sq.x, 180, accuracy: 0.001)
        XCTAssertEqual(sq.y, 180, accuracy: 0.001)

        // Shift 箭头接近水平时必须吸附为完全水平 (dy == 0)
        let horizArrow = AnnotationCanvasView.applyShiftConstraint(tool: .arrow, start: CGPoint(x: 10, y: 50), end: CGPoint(x: 110, y: 58))
        XCTAssertEqual(horizArrow.y, 50, accuracy: 0.001)
        XCTAssertGreaterThan(horizArrow.x, 100)

        // 打开即搜按键分流：空搜索且非 IME 组字期允许空格/左右键；有输入词或 IME 组字期全部归还给输入
        XCTAssertTrue(FloatingPanelController.shouldRouteEmptySearchShortcut(searchText: "", hasMarkedText: false))
        XCTAssertFalse(FloatingPanelController.shouldRouteEmptySearchShortcut(searchText: "abc", hasMarkedText: false))
        XCTAssertFalse(FloatingPanelController.shouldRouteEmptySearchShortcut(searchText: "", hasMarkedText: true))

        // 隐私应用排除大小写无关且空 bundleId 不误杀
        XCTAssertTrue(ClipboardMonitor.shouldIgnoreSourceApp(bundleId: "com.1password.1password", ignoredBundleIds: ["COM.1PASSWORD.1PASSWORD"]))
        XCTAssertFalse(ClipboardMonitor.shouldIgnoreSourceApp(bundleId: "com.tencent.xinWeChat", ignoredBundleIds: ["com.1password.1password"]))
        XCTAssertFalse(ClipboardMonitor.shouldIgnoreSourceApp(bundleId: "", ignoredBundleIds: [""]))

        // 全局外部复制音效防重响不变量
        XCTAssertTrue(ClipboardMonitor.shouldPlayExternalCopySound(isSilent: false, didAcceptPayload: true))
        XCTAssertFalse(ClipboardMonitor.shouldPlayExternalCopySound(isSilent: true, didAcceptPayload: true))
        XCTAssertFalse(ClipboardMonitor.shouldPlayExternalCopySound(isSilent: false, didAcceptPayload: false))
    }

    // MARK: - INV-16: Global & screenshot default shortcut preset permanently locked to user's standard setup

    func testDefaultShortcutsMatchUserStandardPreset() {
        XCTAssertEqual(ShortcutSpec.defaultScreenshot.displayString, "⌥1")
        XCTAssertEqual(ShortcutSpec.defaultClipboard.displayString, "⌘1")
        XCTAssertEqual(ShortcutSpec.defaultPhraseAlt.displayString, "⌃S")
        XCTAssertEqual(DoubleTapModifier.option.shortLabel, "⌥⌥")
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 18), .rect)    // 1
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 19), .ellipse) // 2
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 20), .brush)   // 3
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 21), .arrow)   // 4
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 23), .mosaic)  // 5
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 22), .text)    // 6
        XCTAssertEqual(ScreenshotCoordinator.annotationTool(forKeyCode: 26), .number)  // 7
    }

    // MARK: - INV-17: Per-phrase global shortcuts SQLite persistence, uniqueness transfer, conflict guard & modifier release check

    func testPerPhraseShortcutPersistenceUniquenessAndModifierCheck() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapclip_phrase_shortcut_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sqlStore = SQLiteStore(customDirectory: tmpDir)
        let store = PhraseStore(store: sqlStore)
        let group = store.addGroup(name: "直填测试")

        let optE = ShortcutSpec(keyCode: 14, modifiers: NSEvent.ModifierFlags.option.rawValue) // ⌥E
        let ctrlQ = ShortcutSpec(keyCode: 12, modifiers: NSEvent.ModifierFlags.control.rawValue) // ⌃Q

        let p1 = try XCTUnwrap(store.addPhrase(groupId: group.id, title: "邮箱", content: "me@example.com", shortcut: optE))
        XCTAssertEqual(p1.shortcut, optE)

        // 新短语绑定同一个 ⌥E 时，必须自动从旧短语解绑，保证全局唯一不冲突
        let p2 = try XCTUnwrap(store.addPhrase(groupId: group.id, title: "地址", content: "北京市朝阳区", shortcut: optE))
        XCTAssertEqual(p2.shortcut, optE)
        XCTAssertNil(store.items.first(where: { $0.id == p1.id })?.shortcut)
        XCTAssertEqual(store.items.first(where: { $0.id == p2.id })?.shortcut, optE)

        // 单独修改/清除短语快捷键后重新从 SQLite 加载必须完整保留
        store.updatePhraseShortcut(id: p1.id, shortcut: ctrlQ)
        let reloaded = PhraseStore(store: sqlStore)
        XCTAssertEqual(reloaded.items.first(where: { $0.id == p1.id })?.shortcut, ctrlQ)
        XCTAssertEqual(reloaded.items.first(where: { $0.id == p2.id })?.shortcut, optE)

        // JSON 备份导出/导入必须完整保留单条短语专属快捷键
        let jsonData = try XCTUnwrap(reloaded.exportBackupJSON())
        let tmpDir2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapclip_phrase_shortcut_restore_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir2) }
        let restoredStore = PhraseStore(store: SQLiteStore(customDirectory: tmpDir2))
        let res = try XCTUnwrap(restoredStore.importBackupJSON(jsonData))
        XCTAssertEqual(res.phrasesAdded, 2)
        XCTAssertEqual(restoredStore.items.first(where: { $0.title == "邮箱" })?.shortcut, ctrlQ)
        XCTAssertEqual(restoredStore.items.first(where: { $0.title == "地址" })?.shortcut, optE)

        // 核心全局热键冲突检测（不能抢占 ⌥1 截图 / ⌘1 剪贴板 / ⌃S）
        XCTAssertEqual(
            HotkeyManager.conflictsWithGlobalShortcut(.defaultScreenshot, screenshot: .defaultScreenshot, clipboard: .defaultClipboard, phraseAlt: .defaultPhraseAlt),
            .screenshot
        )
        XCTAssertNil(
            HotkeyManager.conflictsWithGlobalShortcut(optE, screenshot: .defaultScreenshot, clipboard: .defaultClipboard, phraseAlt: .defaultPhraseAlt)
        )

        // 系统保留纯 ⌘ 编辑键拦截（尤其防止 ⌘V 与直填 SendCommandV 形成自触发死循环）
        let cmdV = ShortcutSpec(keyCode: 9, modifiers: NSEvent.ModifierFlags.command.rawValue)
        let cmdC = ShortcutSpec(keyCode: 8, modifiers: NSEvent.ModifierFlags.command.rawValue)
        let cmdQ = ShortcutSpec(keyCode: 12, modifiers: NSEvent.ModifierFlags.command.rawValue)
        let optV = ShortcutSpec(keyCode: 9, modifiers: NSEvent.ModifierFlags.option.rawValue)
        let cmdShiftV = ShortcutSpec(keyCode: 9, modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue)
        let cmd2 = ShortcutSpec(keyCode: 19, modifiers: NSEvent.ModifierFlags.command.rawValue)
        XCTAssertTrue(HotkeyManager.isReservedSystemShortcut(cmdV))
        XCTAssertTrue(HotkeyManager.isReservedSystemShortcut(cmdC))
        XCTAssertTrue(HotkeyManager.isReservedSystemShortcut(cmdQ))
        XCTAssertFalse(HotkeyManager.isReservedSystemShortcut(optV))
        XCTAssertFalse(HotkeyManager.isReservedSystemShortcut(cmdShiftV))
        XCTAssertFalse(HotkeyManager.isReservedSystemShortcut(cmd2))
        XCTAssertFalse(HotkeyManager.isReservedSystemShortcut(.defaultClipboard))

        // 物理修饰键防串键检测（Option / Control / Shift 按住时判定冲突，释放后放行）
        XCTAssertTrue(FocusPasteEngine.hasConflictingPhysicalModifiers(.maskAlternate))
        XCTAssertTrue(FocusPasteEngine.hasConflictingPhysicalModifiers(.maskControl))
        XCTAssertTrue(FocusPasteEngine.hasConflictingPhysicalModifiers(.maskShift))
        XCTAssertFalse(FocusPasteEngine.hasConflictingPhysicalModifiers([]))
        XCTAssertFalse(FocusPasteEngine.hasConflictingPhysicalModifiers(.maskCommand))

        // 录制器纯按键判定：Option+2 必须精准捕获，Esc 取消，裸数字/Shift+数字拒收，纯修饰键与连击忽略，F6 放行
        let opt2 = ShortcutSpec(keyCode: 19, modifiers: NSEvent.ModifierFlags.option.rawValue)
        XCTAssertEqual(opt2.displayString, "⌥2")
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 19, modifiers: .option, isRepeat: false),
            .captured(opt2)
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 53, modifiers: [], isRepeat: false),
            .cancel
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 19, modifiers: [], isRepeat: false),
            .needsModifier
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 19, modifiers: .shift, isRepeat: false),
            .needsModifier
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 58, modifiers: .option, isRepeat: false),
            .ignore
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 19, modifiers: .option, isRepeat: true),
            .ignore
        )
        XCTAssertEqual(
            ShortcutRecorderSession.evaluateKeyEvent(keyCode: 97, modifiers: [], isRepeat: false),
            .captured(ShortcutSpec(keyCode: 97, modifiers: 0))
        )

        // 极速快添栏按键分流不变量：聚焦输入时 Space / ← / → / ↑ / ↓ / ⌘V 必须透传给输入框，Enter / Esc / ⌘N / ⌘F 由面板统一调度
        XCTAssertTrue(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 49, flags: []))       // Space
        XCTAssertTrue(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 123, flags: []))      // Left
        XCTAssertTrue(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 124, flags: []))      // Right
        XCTAssertTrue(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 9, flags: .command))  // ⌘V
        XCTAssertFalse(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 36, flags: []))      // Enter
        XCTAssertFalse(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 53, flags: []))      // Esc
        XCTAssertFalse(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 45, flags: .command)) // ⌘N
        XCTAssertFalse(FloatingPanelController.shouldPassThroughKeyToQuickAdd(keyCode: 3, flags: .command))  // ⌘F
    }

    /// INV-18：轻便录屏核心几何、自动识窗/全屏优先级、偶数像素编码对齐、首尾时间轴裁切与全局热键冲突不变量
    func testScreenRecordingGeometryTargetResolutionAndTrimInvariants() {
        // 1. H.264 硬件编码必须严格输出偶数像素尺寸且受画质上限约束，任何奇数/极小/超宽屏幕均不破防
        let sampleSizes: [CGSize] = [
            CGSize(width: 19, height: 27),
            CGSize(width: 333, height: 211),
            CGSize(width: 1512, height: 982),
            CGSize(width: 2560, height: 1440),
            CGSize(width: 3840, height: 2160)
        ]
        for quality in RecordingQuality.allCases {
            for sz in sampleSizes {
                for scale in [CGFloat(1.0), CGFloat(2.0)] {
                    let out = RecordingGeometry.computeEncoderPixelSize(logicalSize: sz, backingScale: scale, quality: quality)
                    XCTAssertEqual(out.width % 2, 0, "Encoder width must be even for \(quality) \(sz)")
                    XCTAssertEqual(out.height % 2, 0, "Encoder height must be even for \(quality) \(sz)")
                    XCTAssertGreaterThanOrEqual(out.width, 64)
                    XCTAssertGreaterThanOrEqual(out.height, 64)
                    XCTAssertLessThanOrEqual(max(out.width, out.height), quality.maxPixelLongEdge)
                    XCTAssertGreaterThan(quality.targetBitrate(pixelWidth: out.width, pixelHeight: out.height), 500_000)
                }
            }
        }

        // 2. 自动识窗 -> 空白处全屏 -> 框选区域 -> 强制全屏 优先级不变量
        let displayID: CGDirectDisplayID = 1
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let safariWin = WindowRectInfo(windowID: 101, ownerName: "Safari", title: "Demo", frameInView: CGRect(x: 100, y: 80, width: 900, height: 600))
        let region = CGRect(x: 200, y: 150, width: 640, height: 360)

        // 鼠标未停在任何窗口时按回车 -> 必须录制整个屏幕
        let emptyTarget = RecordingGeometry.resolveStartTarget(
            displayID: displayID, screenFrame: screenFrame, backingScale: 2.0,
            customRegion: nil, lockedWindow: nil, hoveredWindow: nil, forceFullScreen: false
        )
        XCTAssertTrue(emptyTarget.isFullScreen)
        XCTAssertEqual(emptyTarget.localCaptureRect, CGRect(origin: .zero, size: screenFrame.size))

        // 鼠标停在 Safari 窗口上 -> 自动识别录制该窗口
        let hoverTarget = RecordingGeometry.resolveStartTarget(
            displayID: displayID, screenFrame: screenFrame, backingScale: 2.0,
            customRegion: nil, lockedWindow: nil, hoveredWindow: safariWin, forceFullScreen: false
        )
        if case .window(_, let wid, let owner, _, let rect, _, _) = hoverTarget {
            XCTAssertEqual(wid, 101)
            XCTAssertEqual(owner, "Safari")
            XCTAssertEqual(rect, safariWin.frameInView)
        } else {
            XCTFail("Expected hovered window target")
        }

        // 手绘框选区域优先级高于悬停窗口
        let regionTarget = RecordingGeometry.resolveStartTarget(
            displayID: displayID, screenFrame: screenFrame, backingScale: 2.0,
            customRegion: region, lockedWindow: nil, hoveredWindow: safariWin, forceFullScreen: false
        )
        if case .region(_, let r, _, _) = regionTarget {
            XCTAssertEqual(r, region)
        } else {
            XCTFail("Expected custom region target")
        }

        // 显式切回全屏覆盖所有窗口/区域
        let forcedFull = RecordingGeometry.resolveStartTarget(
            displayID: displayID, screenFrame: screenFrame, backingScale: 2.0,
            customRegion: region, lockedWindow: safariWin, hoveredWindow: safariWin, forceFullScreen: true
        )
        XCTAssertTrue(forcedFull.isFullScreen)

        // 3. 首尾时间轴裁切区间不变量（防负数、反转、越界、零长度）
        let t1 = VideoTrimRange.clamped(start: -5, end: 999, totalDuration: 12.0)
        XCTAssertEqual(t1.start, 0)
        XCTAssertEqual(t1.end, 12.0)
        XCTAssertFalse(t1.isTrimmed(totalDuration: 12.0))

        let t2 = VideoTrimRange.clamped(start: 8.0, end: 3.0, totalDuration: 12.0)
        XCTAssertGreaterThanOrEqual(t2.end - t2.start, VideoTrimRange.minSpan - 0.001)
        XCTAssertLessThanOrEqual(t2.end, 12.0)
        XCTAssertTrue(t2.isTrimmed(totalDuration: 12.0))

        let tTiny = VideoTrimRange.clamped(start: 0.0, end: 0.1, totalDuration: 0.15)
        XCTAssertEqual(tTiny.start, 0.0, accuracy: 0.001)
        XCTAssertEqual(tTiny.end, 0.15, accuracy: 0.001)

        // 4. 默认录屏快捷键 ⌥2 与核心快捷键冲突检测
        XCTAssertEqual(ShortcutSpec.defaultRecording.displayString, "⌥2")
        XCTAssertEqual(
            HotkeyManager.conflictsWithGlobalShortcut(
                .defaultRecording,
                screenshot: .defaultScreenshot,
                recording: .defaultRecording,
                clipboard: .defaultClipboard,
                phraseAlt: .defaultPhraseAlt
            ),
            .screenRecording
        )
    }

    // MARK: - INV-19: Hover-enlarged left-side preview geometry, single+double click paste dedup & sponsor QR asset integrity

    func testHoverPreviewPlacementClickDedupAndSponsorAssets() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 950)

        // 1. 浮窗在屏幕中右区域时，图片悬浮放大预览必须优先弹在浮窗左侧（card.maxX <= panel.minX）且严格留在屏幕内
        let centerPanel = NSRect(x: 620, y: 260, width: 492, height: 396)
        let leftCard = ClipboardHoverPreviewController.computeHoverPreviewFrame(
            panelFrame: centerPanel,
            mouseY: 460,
            imagePixelSize: NSSize(width: 1920, height: 1080),
            visibleFrame: screen
        )
        XCTAssertLessThanOrEqual(leftCard.maxX, centerPanel.minX - 10)
        XCTAssertTrue(screen.contains(leftCard), "Hover preview must stay strictly inside screen visibleFrame")
        XCTAssertGreaterThan(leftCard.width, leftCard.height, "Landscape image must keep landscape proportions")

        // 2. 浮窗紧贴屏幕最左侧时，左侧净空不足必须自动翻转到主浮窗右侧（card.minX >= panel.maxX）
        let leftEdgePanel = NSRect(x: 24, y: 260, width: 492, height: 396)
        let flippedRightCard = ClipboardHoverPreviewController.computeHoverPreviewFrame(
            panelFrame: leftEdgePanel,
            mouseY: 460,
            imagePixelSize: NSSize(width: 1080, height: 1920),
            visibleFrame: screen
        )
        XCTAssertGreaterThanOrEqual(flippedRightCard.minX, leftEdgePanel.maxX + 10)
        XCTAssertTrue(screen.contains(flippedRightCard))
        XCTAssertGreaterThan(flippedRightCard.height, flippedRightCard.width, "Portrait image must keep portrait proportions")

        // 3. 极端尺寸（超宽全景、超长截屏、微小图标、0×0 畸形元数据）均不溢出屏幕且宽高合理
        let extremeSizes: [NSSize] = [
            NSSize(width: 0, height: 0),
            NSSize(width: 48, height: 48),
            NSSize(width: 3840, height: 700),
            NSSize(width: 600, height: 3600)
        ]
        for imgSize in extremeSizes {
            for mouseY in [CGFloat(20), CGFloat(480), CGFloat(940)] {
                let r = ClipboardHoverPreviewController.computeHoverPreviewFrame(
                    panelFrame: centerPanel,
                    mouseY: mouseY,
                    imagePixelSize: imgSize,
                    visibleFrame: screen
                )
                XCTAssertTrue(screen.contains(r), "Extreme size \(imgSize) at mouseY=\(mouseY) escaped screen: \(r)")
                XCTAssertGreaterThanOrEqual(r.width, 200)
                XCTAssertGreaterThanOrEqual(r.height, 100)
            }
        }

        // 4. 单击 + 双击并存防连粘去重不变量（380ms 窗口）
        XCTAssertTrue(
            FloatingPanelController.shouldSuppressDuplicateClickPaste(
                lastKey: "phrase:abc", lastTimestamp: 100.0, nextKey: "phrase:abc", now: 100.18
            ),
            "Habitual double-click second tap within 380ms must be deduplicated"
        )
        XCTAssertFalse(
            FloatingPanelController.shouldSuppressDuplicateClickPaste(
                lastKey: "phrase:abc", lastTimestamp: 100.0, nextKey: "phrase:xyz", now: 100.12
            ),
            "Rapid click on a different item must paste immediately"
        )
        XCTAssertFalse(
            FloatingPanelController.shouldSuppressDuplicateClickPaste(
                lastKey: "phrase:abc", lastTimestamp: 100.0, nextKey: "phrase:abc", now: 100.45
            ),
            "Intentional repeat click after 380ms must be allowed"
        )
        XCTAssertFalse(
            FloatingPanelController.shouldSuppressDuplicateClickPaste(
                lastKey: nil, lastTimestamp: 0, nextKey: "phrase:abc", now: 100.0
            )
        )

        // 5. 默认点击模式支持单击+双击
        XCTAssertEqual(PasteClickMode.allCases, [.singleOrDouble, .doubleOnly])

        // 6. 打赏收款码 + 联系作者个人微信码资源必须全部真实存在且可解码为有效非零像素图片
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SnapClipTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // SnapClip
        for filename in ["wechat_qr.jpg", "alipay_qr.jpg", "author_wechat_qr.jpg"] {
            let url = repoRoot.appendingPathComponent("Sources/SnapClip/Resources/\(filename)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing sponsor asset \(filename)")
            let img = NSImage(contentsOf: url)
            XCTAssertNotNil(img, "Failed to decode sponsor asset \(filename)")
            XCTAssertGreaterThan(img?.size.width ?? 0, 200)
            XCTAssertGreaterThan(img?.size.height ?? 0, 200)
        }
    }

    // MARK: - INV-20: 3-tab floating panel cycling & RecordingHistoryStore persistence, pin protection, pruning & self-healing

    func testRecordingHistoryPersistencePruningPinProtectionAndThreeTabCycle() throws {
        // 1. 三栏页签顺序与循环切换不变量（剪贴板 -> 快捷短语 -> 屏幕录制 -> 剪贴板）
        XCTAssertEqual(PanelTab.allCases, [.clipboard, .phrases, .recordings])
        XCTAssertEqual(PanelTab.recordings.title, "屏幕录制")
        XCTAssertEqual(PanelTab.clipboard.cycled(delta: 1), .phrases)
        XCTAssertEqual(PanelTab.phrases.cycled(delta: 1), .recordings)
        XCTAssertEqual(PanelTab.recordings.cycled(delta: 1), .clipboard)
        XCTAssertEqual(PanelTab.clipboard.cycled(delta: -1), .recordings)

        // 2. 隔离临时目录测试 SQLite 录屏历史归档、收藏保护、自动淘汰与失联文件自愈
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapclip_rec_history_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let sqlStore = SQLiteStore(customDirectory: tmpDir)
        let history = RecordingHistoryStore(store: sqlStore, maxUnpinnedCount: 2)

        func makeDummySource(name: String, byteCount: Int) throws -> URL {
            let url = tmpDir.appendingPathComponent(name)
            try Data(repeating: 0x2A, count: byteCount).write(to: url)
            return url
        }

        // 归档第 1 条并收藏（必须永久免于自动淘汰与批量清理）
        let r1 = RecordingResult(
            fileURL: try makeDummySource(name: "src1.mp4", byteCount: 2048),
            pixelWidth: 1920, pixelHeight: 1080, fps: 60, quality: .ultra,
            durationSeconds: 12.5, targetTitle: "窗口 · Safari"
        )
        let item1 = try XCTUnwrap(history.archiveRecording(from: r1, moveSourceIfTemp: false))
        history.togglePin(item1)
        XCTAssertTrue(history.items.first?.isPinned == true)
        XCTAssertEqual(history.items.first?.displayTitle, "窗口 · Safari")

        // 连续归档 3 条未收藏录屏（maxUnpinnedCount = 2 -> 最老的未收藏第 2 条必须被自动淘汰并删除磁盘文件）
        let r2 = RecordingResult(
            fileURL: try makeDummySource(name: "src2.mp4", byteCount: 3000),
            pixelWidth: 1440, pixelHeight: 900, fps: 30, quality: .balanced,
            durationSeconds: 5.0, targetTitle: "全屏录制"
        )
        let item2 = try XCTUnwrap(history.archiveRecording(from: r2, moveSourceIfTemp: false))

        let r3 = RecordingResult(
            fileURL: try makeDummySource(name: "src3.mp4", byteCount: 4000),
            pixelWidth: 1280, pixelHeight: 720, fps: 24, quality: .compact,
            durationSeconds: 8.0, targetTitle: "框选区域录制"
        )
        let item3 = try XCTUnwrap(history.archiveRecording(from: r3, moveSourceIfTemp: false))

        let r4 = RecordingResult(
            fileURL: try makeDummySource(name: "src4.mp4", byteCount: 5000),
            pixelWidth: 2560, pixelHeight: 1440, fps: 60, quality: .ultra,
            durationSeconds: 15.0, targetTitle: "窗口 · 微信"
        )
        let item4 = try XCTUnwrap(history.archiveRecording(from: r4, moveSourceIfTemp: false))

        // 最终应剩余：1 条收藏 (item1) + 2 条最新未收藏 (item4, item3)，item2 的磁盘文件已清理
        XCTAssertEqual(history.items.count, 3)
        XCTAssertTrue(history.items.contains(where: { $0.id == item1.id && $0.isPinned }))
        XCTAssertTrue(history.items.contains(where: { $0.id == item3.id }))
        XCTAssertTrue(history.items.contains(where: { $0.id == item4.id }))
        XCTAssertFalse(history.items.contains(where: { $0.id == item2.id }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item2.filePath), "Pruned recording file must be deleted from disk")

        // 关键词搜索与收藏筛选
        XCTAssertEqual(history.filteredItems(pinnedOnly: true, query: "").count, 1)
        XCTAssertEqual(history.filteredItems(pinnedOnly: false, query: "微信").map(\.id), [item4.id])
        XCTAssertEqual(history.filteredItems(pinnedOnly: false, query: "60fps").count, 2)

        // 重载数据库必须完整保留
        let reloaded = RecordingHistoryStore(store: sqlStore, maxUnpinnedCount: 2)
        XCTAssertEqual(reloaded.items.count, 3)
        XCTAssertEqual(reloaded.items.first?.id, item1.id, "Pinned recording must stay sorted first")

        // 清空非收藏：只清理 item3 & item4，收藏的 item1 毫发无损
        let clearRes = reloaded.clearUnpinnedHistory()
        XCTAssertEqual(clearRes.removedCount, 2)
        XCTAssertEqual(clearRes.freedBytes, 9000)
        XCTAssertEqual(reloaded.items.map(\.id), [item1.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: item1.filePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item4.filePath))

        // 失联文件自愈：若用户手动在 Finder 删除文件，reload 自动剔除幽灵记录
        try FileManager.default.removeItem(atPath: item1.filePath)
        reloaded.reload()
        XCTAssertTrue(reloaded.items.isEmpty)
    }

    // MARK: - INV-21: Bilingual OCR translation language detection/parser & Liquid Glass tooltip placement/parsing

    func testTranslationLanguageDetectionParserAndLiquidGlassTooltips() throws {
        // 1. 自动目标语种判定：英文/日文/韩文自动译为简体中文，中文自动译为英语
        XCTAssertEqual(TranslationService.detectDefaultTargetLanguage(for: "Hello world, screenshot translation."), .zhHans)
        XCTAssertEqual(TranslationService.detectDefaultTargetLanguage(for: "这是一个支持一键对照翻译的原生工具"), .en)
        XCTAssertEqual(TranslationService.detectDefaultTargetLanguage(for: "こんにちは世界、スクリーンショット翻訳"), .zhHans)
        XCTAssertEqual(TranslationService.detectDefaultTargetLanguage(for: "안녕하세요 스크린샷 번역"), .zhHans)
        XCTAssertEqual(TranslationService.detectDefaultTargetLanguage(for: "SwiftUI NSHostingView error 404"), .zhHans)

        // 2. Google GTX JSON 逐句双语对齐解析 + 双语复制格式化
        let mockJSON = """
        [
          [
            ["第一句译文。\\n", "First sentence.\\n", null, null, 3],
            ["第二句译文。", "Second sentence.", null, null, 3]
          ],
          null,
          "en"
        ]
        """.data(using: .utf8)!
        let parsed = try XCTUnwrap(
            TranslationService.parseGoogleGTXResponse(
                mockJSON,
                originalText: "First sentence.\nSecond sentence.",
                target: .zhHans
            )
        )
        XCTAssertEqual(parsed.detectedSourceCode, "en")
        XCTAssertEqual(parsed.sourceLanguageName, "英语")
        XCTAssertEqual(parsed.directionBadgeText, "英语 → 简体中文")
        XCTAssertEqual(parsed.segments.count, 2)
        XCTAssertEqual(parsed.segments[0].original, "First sentence.")
        XCTAssertEqual(parsed.segments[0].translated, "第一句译文。")
        XCTAssertEqual(parsed.segments[1].original, "Second sentence.")
        XCTAssertEqual(parsed.segments[1].translated, "第二句译文。")
        let formattedCopy = TranslationService.formatBilingualCopy(segments: parsed.segments)
        XCTAssertTrue(formattedCopy.contains("First sentence.\n第一句译文。"))
        XCTAssertTrue(formattedCopy.contains("Second sentence.\n第二句译文。"))

        // 3. 悬浮注释文案 + 快捷键徽标自动拆分不变量
        let s1 = LiquidGlassTooltipController.splitHintAndShortcut("撤销 (⌘Z)")
        XCTAssertEqual(s1.text, "撤销")
        XCTAssertEqual(s1.shortcut, "⌘Z")

        let s2 = LiquidGlassTooltipController.splitHintAndShortcut("箭头（快捷键 4）")
        XCTAssertEqual(s2.text, "箭头")
        XCTAssertEqual(s2.shortcut, "4")

        let s3 = LiquidGlassTooltipController.splitHintAndShortcut("仅复制到剪贴板")
        XCTAssertEqual(s3.text, "仅复制到剪贴板")
        XCTAssertNil(s3.shortcut)

        let s4 = LiquidGlassTooltipController.splitHintAndShortcut("切换录制整个屏幕", explicitShortcut: "F")
        XCTAssertEqual(s4.text, "切换录制整个屏幕")
        XCTAssertEqual(s4.shortcut, "F")

        // 4. 悬浮注释定位不变量：正常位置优先弹在按钮正上方；贴屏幕顶边时自动翻到下方，且永不溢出屏幕
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 950)
        let tipSize = NSSize(width: 150, height: 28)

        let normalBtn = NSRect(x: 700, y: 400, width: 30, height: 28)
        let aboveRect = LiquidGlassTooltipController.computeTooltipFrame(anchorScreenRect: normalBtn, tooltipSize: tipSize, visibleFrame: screen)
        XCTAssertGreaterThanOrEqual(aboveRect.minY, normalBtn.maxY + 6)
        XCTAssertTrue(screen.contains(aboveRect))

        let topEdgeBtn = NSRect(x: 1490, y: 920, width: 20, height: 26)
        let flippedBelow = LiquidGlassTooltipController.computeTooltipFrame(anchorScreenRect: topEdgeBtn, tooltipSize: tipSize, visibleFrame: screen)
        XCTAssertLessThanOrEqual(flippedBelow.maxY, topEdgeBtn.minY - 6)
        XCTAssertTrue(screen.contains(flippedBelow))

        // 5. 录屏精准排除不变量：仅排除红框与控制胶囊 ID，绝不误排除剪贴板/短语/翻译/设置等演示窗口
        let excluded = ScreenRecorderEngine.selectExcludedWindowIDs(
            availableWindowIDs: [101, 202, 303, 404, 505],
            chromeWindowIDs: [202, 404]
        )
        XCTAssertEqual(excluded, Set([202, 404]))
        XCTAssertFalse(excluded.contains(101))
        XCTAssertFalse(excluded.contains(303))
        XCTAssertFalse(excluded.contains(505))
    }

    // MARK: - INV-22: 60fps/30fps/24fps hardware NV12 encoder profile, bandwidth ceiling & zero-backpressure drop gate

    func testRecordingHardwareEncoderProfileBandwidthCeilingAndBackpressureGate() {
        // 1. 全档位（60/30/24fps）必须统一使用硬件原生 NV12、RealTime 编码、低队列深度与非 userInteractive 优先级
        for quality in RecordingQuality.allCases {
            let profile = RecordingEncoderProfile.make(for: quality)
            XCTAssertEqual(
                profile.pixelFormat,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                "All presets must capture NV12 directly for VideoToolbox instead of 32BGRA"
            )
            XCTAssertLessThanOrEqual(profile.queueDepth, 3, "Queue depth must stay <= 3 to avoid starving WindowServer IOSurface pool")
            XCTAssertNotEqual(profile.sampleQueueQoS, .userInteractive, "Sample queue must not preempt HID mouse cursor threads")
            XCTAssertTrue(profile.realTimeEncoding, "VideoToolbox RealTime flag must be enabled for all presets")
            XCTAssertFalse(profile.allowFrameReordering, "Frame reordering must stay disabled for low-latency live recording")
            XCTAssertLessThanOrEqual(profile.maxKeyFrameIntervalDuration, 2.5)
            XCTAssertEqual(profile.colorMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        }

        // 2. 60fps / 30fps / 24fps 分辨率上限与码率梯度不变量（杜绝 60fps 3840px 显存带宽爆炸）
        XCTAssertEqual(RecordingQuality.ultra.maxPixelLongEdge, 2560)
        XCTAssertEqual(RecordingQuality.ultra.maxScaleFactor, 1.5)
        XCTAssertEqual(RecordingQuality.balanced.maxPixelLongEdge, 2560)
        XCTAssertEqual(RecordingQuality.compact.maxPixelLongEdge, 1440)

        let retina14Ultra = RecordingGeometry.computeEncoderPixelSize(
            logicalSize: CGSize(width: 1512, height: 982),
            backingScale: 2.0,
            quality: .ultra
        )
        XCTAssertLessThanOrEqual(max(retina14Ultra.width, retina14Ultra.height), 2560)
        let ultraBps = RecordingQuality.ultra.targetBitrate(pixelWidth: retina14Ultra.width, pixelHeight: retina14Ultra.height)
        let balancedBps = RecordingQuality.balanced.targetBitrate(pixelWidth: retina14Ultra.width, pixelHeight: retina14Ultra.height)
        let compactBps = RecordingQuality.compact.targetBitrate(pixelWidth: 1440, pixelHeight: 934)
        XCTAssertLessThanOrEqual(ultraBps, 18_500_000, "60fps bitrate must stay bounded to prevent I/O & encoder stalls")
        XCTAssertGreaterThan(ultraBps, balancedBps)
        XCTAssertGreaterThan(balancedBps, compactBps)

        // 3. 单在途视频帧背压闸门不变量：编码器忙碌期间必须当场丢帧，释放后立刻恢复接帧
        let gate = RecordingBackpressureGate()
        XCTAssertTrue(gate.tryAcquire(), "First frame must acquire the single in-flight slot")
        XCTAssertEqual(gate.droppedFrameCount, 0)
        XCTAssertFalse(gate.tryAcquire(), "Second frame while encoding must drop immediately")
        XCTAssertFalse(gate.tryAcquire(), "Third frame while encoding must drop immediately")
        XCTAssertEqual(gate.droppedFrameCount, 2)

        gate.release()
        XCTAssertTrue(gate.tryAcquire(), "After encoder finishes, next frame must acquire cleanly")
        XCTAssertEqual(gate.droppedFrameCount, 2)

        gate.reset()
        XCTAssertEqual(gate.droppedFrameCount, 0)
        XCTAssertTrue(gate.tryAcquire())
    }

    // MARK: - INV-23: Dual-layer HotkeyManager CGEventTap matching/dedup & Pin window drag origin math

    func testDualLayerHotkeyMatchingDedupAndPinWindowDragOrigin() {
        let bindings: [HotkeyBinding] = [
            HotkeyBinding(spec: .defaultScreenshot, action: .global(.screenshot)),
            HotkeyBinding(spec: .defaultRecording, action: .global(.screenRecording)),
            HotkeyBinding(spec: .defaultClipboard, action: .global(.clipboard)),
            HotkeyBinding(spec: .defaultPhraseAlt, action: .global(.phraseAlt)),
            HotkeyBinding(
                spec: ShortcutSpec(keyCode: 14, modifiers: NSEvent.ModifierFlags.option.rawValue),
                action: .phrase("phrase-email")
            )
        ]

        // 1. ⌥1 在干净状态、开启大写锁定 CapsLock、附加 Fn/小键盘位时均必须 100% 命中截图
        XCTAssertEqual(
            HotkeyManager.matchKeyEvent(keyCode: 18, modifiers: [.option], bindings: bindings),
            .global(.screenshot)
        )
        XCTAssertEqual(
            HotkeyManager.matchKeyEvent(keyCode: 18, modifiers: [.option, .capsLock, .function, .numericPad], bindings: bindings),
            .global(.screenshot)
        )
        XCTAssertEqual(
            HotkeyManager.matchKeyEvent(keyCode: 19, modifiers: [.option], bindings: bindings),
            .global(.screenRecording)
        )
        XCTAssertEqual(
            HotkeyManager.matchKeyEvent(keyCode: 18, modifiers: [.command], bindings: bindings),
            .global(.clipboard)
        )
        XCTAssertEqual(
            HotkeyManager.matchKeyEvent(keyCode: 14, modifiers: [.option, .capsLock], bindings: bindings),
            .phrase("phrase-email")
        )

        // 2. 额外修饰键（如 ⌘⌥1）或普通打字绝不可误触发
        XCTAssertNil(HotkeyManager.matchKeyEvent(keyCode: 18, modifiers: [.command, .option], bindings: bindings))
        XCTAssertNil(HotkeyManager.matchKeyEvent(keyCode: 18, modifiers: [], bindings: bindings))

        // 3. CGEventTap + Carbon 双引擎防双触发去重不变量（150ms 内去重，超过 150ms 或不同动作立即放行）
        XCTAssertTrue(
            HotkeyManager.shouldSuppressDuplicateTrigger(
                lastAction: .global(.screenshot),
                lastTimestamp: 10.00,
                nextAction: .global(.screenshot),
                now: 10.04
            )
        )
        XCTAssertFalse(
            HotkeyManager.shouldSuppressDuplicateTrigger(
                lastAction: .global(.screenshot),
                lastTimestamp: 10.00,
                nextAction: .global(.clipboard),
                now: 10.04
            )
        )
        XCTAssertFalse(
            HotkeyManager.shouldSuppressDuplicateTrigger(
                lastAction: .global(.screenshot),
                lastTimestamp: 10.00,
                nextAction: .global(.screenshot),
                now: 10.20
            )
        )

        // 4. 贴图窗口自由拖拽坐标原点计算（正向/负向/跨屏零漂移）
        let movedRightUp = PinWindowController.computeDraggedWindowOrigin(
            initialOrigin: NSPoint(x: 320, y: 240),
            dragStartMouse: NSPoint(x: 400, y: 300),
            currentMouse: NSPoint(x: 560, y: 410)
        )
        XCTAssertEqual(movedRightUp, NSPoint(x: 480, y: 350))

        let movedCrossDisplay = PinWindowController.computeDraggedWindowOrigin(
            initialOrigin: NSPoint(x: 100, y: 500),
            dragStartMouse: NSPoint(x: 150, y: 550),
            currentMouse: NSPoint(x: -250, y: 350)
        )
        XCTAssertEqual(movedCrossDisplay, NSPoint(x: -300, y: 300))
    }

    // MARK: - INV-24: Pin P shortcut, stale hover-preview decode skipping & multilingual fallback source detection

    func testPinShortcutHoverStaleDecodeGateAndTranslationSourceDetection() {
        // 1. 截图内裸按 P 一键贴图，带修饰键绝不误触
        XCTAssertTrue(ScreenshotCoordinator.shouldTriggerPinShortcut(keyCode: 35, flags: []))
        XCTAssertTrue(ScreenshotCoordinator.shouldTriggerPinShortcut(keyCode: 35, flags: [.capsLock]))
        XCTAssertFalse(ScreenshotCoordinator.shouldTriggerPinShortcut(keyCode: 35, flags: [.command]))
        XCTAssertFalse(ScreenshotCoordinator.shouldTriggerPinShortcut(keyCode: 18, flags: []))

        // 2. 剪贴板悬停大图过期解码跳过不变量：滑走后必须立即跳过旧图解码
        XCTAssertFalse(
            ClipboardHoverPreviewController.shouldSkipStaleDecode(requestedItemId: "img-2", currentPendingItemId: "img-2")
        )
        XCTAssertTrue(
            ClipboardHoverPreviewController.shouldSkipStaleDecode(requestedItemId: "img-1", currentPendingItemId: "img-2")
        )
        XCTAssertTrue(
            ClipboardHoverPreviewController.shouldSkipStaleDecode(requestedItemId: "img-1", currentPendingItemId: nil)
        )

        // 3. 翻译兜底源语种精准识别（中/日/韩/英）
        XCTAssertEqual(TranslationService.detectSourceLanguageCode(for: "轻匣四合一截图工具"), "zh-CN")
        XCTAssertEqual(TranslationService.detectSourceLanguageCode(for: "スクリーンショット翻訳ツール"), "ja")
        XCTAssertEqual(TranslationService.detectSourceLanguageCode(for: "스크린샷 번역 도구"), "ko")
        XCTAssertEqual(TranslationService.detectSourceLanguageCode(for: "Native macOS screenshot utility"), "en")
    }
}
