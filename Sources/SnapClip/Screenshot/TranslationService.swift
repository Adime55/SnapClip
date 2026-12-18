import AppKit
import Foundation

/// 一键对照翻译目标语种
enum TranslationTargetLanguage: String, CaseIterable, Identifiable, Hashable {
    case auto = "auto"
    case zhHans = "zh-CN"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .auto: return "智能互译"
        case .zhHans: return "中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    var displayName: String {
        switch self {
        case .auto: return "自动"
        case .zhHans: return "简体中文"
        case .en: return "英语"
        case .ja: return "日语"
        case .ko: return "韩语"
        }
    }

    var googleCode: String {
        switch self {
        case .auto, .zhHans: return "zh-CN"
        case .en: return "en"
        case .ja: return "ja"
        case .ko: return "ko"
        }
    }

    var myMemoryCode: String {
        switch self {
        case .auto, .zhHans: return "zh-CN"
        case .en: return "en"
        case .ja: return "ja"
        case .ko: return "ko"
        }
    }
}

struct BilingualSegment: Identifiable, Equatable {
    let id: String
    let original: String
    let translated: String
}

struct TranslationOutcome: Equatable {
    let sourceText: String
    let translatedText: String
    let detectedSourceCode: String
    let resolvedTarget: TranslationTargetLanguage
    let segments: [BilingualSegment]

    var sourceLanguageName: String {
        TranslationService.languageDisplayName(code: detectedSourceCode)
    }

    var directionBadgeText: String {
        "\(sourceLanguageName) → \(resolvedTarget.displayName)"
    }
}

enum TranslationServiceError: LocalizedError {
    case emptyInput
    case networkUnavailable
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "选区内未识别到可翻译的文字"
        case .networkUnavailable:
            return "翻译请求连接超时，请检查网络后点重试"
        case .invalidResponse:
            return "翻译服务返回异常，请稍后重试"
        }
    }
}

/// 零配置快速双语对照翻译服务：
/// - 自动识别源语言（中文默认互译为英语，外语默认译为简体中文，亦可一键切日/韩/英/中）
/// - 主通道走 Google GTX 句子级双语对齐接口，自动生成「逐句对照」卡片；主通道不可达时自动降级到 MyMemory 兜底
enum TranslationService {
    /// SF Symbols 兼容图标名（macOS 15 使用原生 translate，macOS 14 自动回退 character.book.closed）
    static let translateSymbolName: String = {
        NSImage(systemSymbolName: "translate", accessibilityDescription: nil) != nil
            ? "translate"
            : "character.book.closed"
    }()

    /// 可单元测试的自动目标语种判定不变量：
    /// 汉字占比 >= 28% 时默认译为英语；其余（英/日/韩/欧文等）默认译为简体中文
    static func detectDefaultTargetLanguage(for text: String) -> TranslationTargetLanguage {
        var cjkCount = 0
        var letterCount = 0
        var kanaOrHangulCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjkCount += 1
                letterCount += 1
            } else if (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                kanaOrHangulCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }

        guard letterCount > 0 else { return .zhHans }
        // 若明显含日文假名或韩文音节，直接译为简体中文
        if kanaOrHangulCount >= 2 {
            return .zhHans
        }
        let cjkRatio = Double(cjkCount) / Double(letterCount)
        return cjkRatio >= 0.28 ? .en : .zhHans
    }

    /// 可单元测试的精准源语种检测（支持中/日/韩/英，避免兜底通道将日韩文本误判为英文）
    static func detectSourceLanguageCode(for text: String) -> String {
        var cjkCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var letterCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
                letterCount += 1
            } else if (0xAC00...0xD7AF).contains(v) {
                hangulCount += 1
                letterCount += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjkCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }

        if kanaCount >= 2 { return "ja" }
        if hangulCount >= 2 { return "ko" }
        guard letterCount > 0 else { return "en" }
        return (Double(cjkCount) / Double(letterCount)) >= 0.28 ? "zh-CN" : "en"
    }

    static func languageDisplayName(code: String) -> String {
        let lower = code.lowercased()
        if lower.hasPrefix("zh") { return "中文" }
        if lower.hasPrefix("en") { return "英语" }
        if lower.hasPrefix("ja") { return "日语" }
        if lower.hasPrefix("ko") { return "韩语" }
        if lower.hasPrefix("fr") { return "法语" }
        if lower.hasPrefix("de") { return "德语" }
        if lower.hasPrefix("es") { return "西班牙语" }
        if lower.hasPrefix("ru") { return "俄语" }
        if lower.hasPrefix("pt") { return "葡萄牙语" }
        if lower.hasPrefix("it") { return "意大利语" }
        if lower.hasPrefix("ar") { return "阿拉伯语" }
        return lower.isEmpty ? "自动识别" : lower.uppercased()
    }

    static func formatBilingualCopy(segments: [BilingualSegment]) -> String {
        segments
            .map { seg in
                let orig = seg.original.trimmingCharacters(in: .whitespacesAndNewlines)
                let trans = seg.translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if orig.isEmpty { return trans }
                if trans.isEmpty { return orig }
                return "\(orig)\n\(trans)"
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    static func translate(
        text: String,
        target: TranslationTargetLanguage = .auto
    ) async throws -> TranslationOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranslationServiceError.emptyInput
        }

        let resolvedTarget = (target == .auto) ? detectDefaultTargetLanguage(for: trimmed) : target
        let chunks = splitIntoChunks(trimmed, maxChars: 1600)

        // 主通道：Google GTX（速度快、原生返回逐句对齐数组）
        do {
            var allSegments: [BilingualSegment] = []
            var allTranslated: [String] = []
            var detectedCode = ""

            for chunk in chunks {
                let outcome = try await requestGoogleGTX(text: chunk, target: resolvedTarget)
                if detectedCode.isEmpty {
                    detectedCode = outcome.detectedSourceCode
                }
                allTranslated.append(outcome.translatedText)
                allSegments.append(contentsOf: outcome.segments)
            }

            let mergedTranslated = allTranslated.joined(separator: "\n")
            let finalSegments = allSegments.isEmpty
                ? [BilingualSegment(id: "seg-0", original: trimmed, translated: mergedTranslated)]
                : reindexSegments(allSegments)
            return TranslationOutcome(
                sourceText: trimmed,
                translatedText: mergedTranslated,
                detectedSourceCode: detectedCode,
                resolvedTarget: resolvedTarget,
                segments: finalSegments
            )
        } catch {
            // 自动静默降级至备用通道 MyMemory，确保弱网/无代理环境也可用
            return try await requestMyMemoryFallback(text: trimmed, target: resolvedTarget)
        }
    }

    /// 可单元测试的 Google GTX JSON 解析器（自动合并纯换行片段并输出整齐的逐句/逐段双语对齐数组）
    static func parseGoogleGTXResponse(
        _ data: Data,
        originalText: String,
        target: TranslationTargetLanguage
    ) -> TranslationOutcome? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else {
            return nil
        }

        let detectedCode = (root.count > 2 ? (root[2] as? String) : nil) ?? ""
        var fullTranslated = ""
        var pairs: [BilingualSegment] = []
        var idx = 0

        for item in sentences {
            guard let tuple = item as? [Any], tuple.count >= 2 else { continue }
            let translatedPart = (tuple[0] as? String) ?? ""
            let originalPart = (tuple[1] as? String) ?? ""
            fullTranslated += translatedPart

            let cleanOrig = originalPart.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTrans = translatedPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanOrig.isEmpty || !cleanTrans.isEmpty else { continue }

            // 若接口返回了多行块，按行数一致时细拆成逐行对照，阅读体验更清爽
            let origLines = cleanOrig.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let transLines = cleanTrans.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if origLines.count > 1 && origLines.count == transLines.count {
                for (o, t) in zip(origLines, transLines) {
                    pairs.append(BilingualSegment(id: "seg-\(idx)", original: o, translated: t))
                    idx += 1
                }
            } else {
                pairs.append(BilingualSegment(id: "seg-\(idx)", original: cleanOrig, translated: cleanTrans))
                idx += 1
            }
        }

        let cleanedFull = fullTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedFull.isEmpty else { return nil }

        if pairs.isEmpty {
            pairs = [BilingualSegment(id: "seg-0", original: originalText, translated: cleanedFull)]
        }

        return TranslationOutcome(
            sourceText: originalText,
            translatedText: cleanedFull,
            detectedSourceCode: detectedCode,
            resolvedTarget: target,
            segments: pairs
        )
    }

    // MARK: - Private Network Calls

    private static let primarySession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        // 主通道收紧至 3.5s：国内无代理用户无需干等 6.5s，更快切入兜底通道
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 7.0
        return URLSession(configuration: cfg)
    }()

    private static let fallbackSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 12.0
        return URLSession(configuration: cfg)
    }()

    private static func requestGoogleGTX(
        text: String,
        target: TranslationTargetLanguage
    ) async throws -> TranslationOutcome {
        var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        comps.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target.googleCode),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = comps.url else { throw TranslationServiceError.invalidResponse }

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await primarySession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw TranslationServiceError.networkUnavailable
        }
        guard let parsed = parseGoogleGTXResponse(data, originalText: text, target: target) else {
            throw TranslationServiceError.invalidResponse
        }
        return parsed
    }

    private static func requestMyMemoryFallback(
        text: String,
        target: TranslationTargetLanguage
    ) async throws -> TranslationOutcome {
        let inferredSource = detectSourceLanguageCode(for: text)
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let units = lines.count <= 6 ? lines : [text]

        // 多行分段并发翻译，大幅降低无代理环境下的总耗时
        let indexedResults: [(Int, String, String)] = try await withThrowingTaskGroup(of: (Int, String, String).self) { group in
            for (i, unit) in units.enumerated() {
                group.addTask {
                    let trimmedUnit = String(unit.prefix(480))
                    var comps = URLComponents(string: "https://api.mymemory.translated.net/get")!
                    comps.queryItems = [
                        URLQueryItem(name: "q", value: trimmedUnit),
                        URLQueryItem(name: "langpair", value: "\(inferredSource)|\(target.myMemoryCode)")
                    ]
                    guard let url = comps.url else { throw TranslationServiceError.invalidResponse }

                    let (data, response): (Data, URLResponse)
                    do {
                        (data, response) = try await fallbackSession.data(from: url)
                    } catch {
                        throw TranslationServiceError.networkUnavailable
                    }
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let respData = json["responseData"] as? [String: Any],
                          let translated = respData["translatedText"] as? String else {
                        throw TranslationServiceError.invalidResponse
                    }
                    return (i, unit, translated.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            var collected: [(Int, String, String)] = []
            for try await entry in group {
                collected.append(entry)
            }
            return collected.sorted { $0.0 < $1.0 }
        }

        let pairs = indexedResults.map { BilingualSegment(id: "seg-\($0.0)", original: $0.1, translated: $0.2) }
        let translatedLines = indexedResults.map(\.2)

        return TranslationOutcome(
            sourceText: text,
            translatedText: translatedLines.joined(separator: "\n"),
            detectedSourceCode: inferredSource,
            resolvedTarget: target,
            segments: pairs
        )
    }

    private static func splitIntoChunks(_ text: String, maxChars: Int) -> [String] {
        guard text.count > maxChars else { return [text] }
        let lines = text.components(separatedBy: .newlines)
        var chunks: [String] = []
        var current = ""

        for line in lines {
            if !current.isEmpty && current.count + line.count + 1 > maxChars {
                chunks.append(current)
                current = line
            } else {
                current = current.isEmpty ? line : (current + "\n" + line)
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks.isEmpty ? [text] : chunks
    }

    private static func reindexSegments(_ segments: [BilingualSegment]) -> [BilingualSegment] {
        segments.enumerated().map { idx, seg in
            BilingualSegment(id: "seg-\(idx)", original: seg.original, translated: seg.translated)
        }
    }
}
