import Compression
import DealRadarAI
import DealRadarCore
import Foundation
import PDFKit
import Vision

// MARK: - Parse Draft Output

public struct TravelBenefitParseDraft: Sendable {
    public var kind: TravelBenefitKind
    public var sourceFilename: String?
    public var parseMethodSummary: String
    public var lounges: [TravelLoungeDraft]
    public var transfers: [TravelTransferDraft]
    public var rules: TravelProgramRules
    public var warnings: [String]

    public init(
        kind: TravelBenefitKind,
        sourceFilename: String? = nil,
        parseMethodSummary: String,
        lounges: [TravelLoungeDraft] = [],
        transfers: [TravelTransferDraft] = [],
        rules: TravelProgramRules = TravelProgramRules(),
        warnings: [String] = []
    ) {
        self.kind = kind
        self.sourceFilename = sourceFilename
        self.parseMethodSummary = parseMethodSummary
        self.lounges = lounges
        self.transfers = transfers
        self.rules = rules
        self.warnings = warnings
    }

    public var entryCount: Int {
        kind == .lounge ? lounges.count : transfers.count
    }
}

// MARK: - Hybrid Deterministic + Local AI Document Parser

public struct TravelRemoteDownload: Sendable {
    public let data: Data
    public let mimeType: String?
    public let suggestedFilename: String?

    public init(data: Data, mimeType: String? = nil, suggestedFilename: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.suggestedFilename = suggestedFilename
    }
}

public enum TravelBenefitDocumentParser {
    public typealias RemoteFetcher = @Sendable (URL) async throws -> TravelRemoteDownload

    public enum InputSource: Sendable {
        case fileURL(URL)
        case remoteURL(URL)
        case pasted(text: String, imageData: Data?)
    }

    public static let maxRemoteDownloadBytes = 30 * 1024 * 1024

    public static func parse(
        kind: TravelBenefitKind,
        source: InputSource,
        issuerHint: String? = nil,
        aiTransport: (any AIInferenceTransport)? = nil,
        remoteFetcher: RemoteFetcher? = nil
    ) async -> TravelBenefitParseDraft {
        switch source {
        case .fileURL(let url):
            return await parseFile(url: url, kind: kind, issuerHint: issuerHint, aiTransport: aiTransport)
        case .remoteURL(let url):
            return await parseRemoteURL(
                url: url,
                kind: kind,
                issuerHint: issuerHint,
                aiTransport: aiTransport,
                remoteFetcher: remoteFetcher ?? defaultFetchRemoteDocument
            )
        case .pasted(let text, let imageData):
            return await parsePasted(text: text, imageData: imageData, kind: kind, issuerHint: issuerHint, aiTransport: aiTransport)
        }
    }

    /// Infers canonical bank/issuer name from official bank website domains when pasting a remote PDF/doc URL.
    public static func inferIssuerFromURL(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let domainMap: [(suffix: String, issuer: String)] = [
            ("abchina.com", "中国农业银行"),
            ("cmbchina.com", "招商银行"),
            ("icbc.com.cn", "中国工商银行"),
            ("ccb.com", "中国建设银行"),
            ("bankcomm.com", "交通银行"),
            ("boc.cn", "中国银行"),
            ("ecitic.com", "中信银行"),
            ("cgbchina.com.cn", "广发银行"),
            ("pingan.com", "平安银行"),
            ("spdb.com.cn", "浦发银行"),
            ("cmbc.com.cn", "民生银行"),
            ("cebbank.com", "光大银行"),
            ("cib.com.cn", "兴业银行"),
            ("hsbc.com.cn", "汇丰银行"),
            ("hxb.com.cn", "华夏银行"),
            ("psbc.com", "邮储银行"),
            ("bosc.cn", "上海银行"),
            ("bankofbeijing.com.cn", "北京银行"),
            ("nbcb.com.cn", "宁波银行"),
            ("unionpay.com", "中国银联"),
        ]
        for entry in domainMap {
            if host == entry.suffix || host.hasSuffix(".\(entry.suffix)") {
                return entry.issuer
            }
        }
        return nil
    }

    // MARK: - Remote URL Download & Safe Isolated Parsing

    static func validateRemoteURL(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return "仅支持 http 或 https 链接。"
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return "链接缺少有效域名。"
        }
        if host == "localhost"
            || host == "::1"
            || host.hasSuffix(".local")
            || host.hasPrefix("127.")
            || host.hasPrefix("10.")
            || host.hasPrefix("192.168.")
            || host.hasPrefix("169.254.")
            || host.hasPrefix("0.") {
            return "出于安全限制，不支持下载本机或局域网地址。"
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count == 4, let second = Int(parts[1]), (16...31).contains(second) {
                return "出于安全限制，不支持下载本机或局域网地址。"
            }
        }
        return nil
    }

    private static func defaultFetchRemoteDocument(_ url: URL) async throws -> TravelRemoteDownload {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 45
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Safari/605.1.15"
        ]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(
                domain: "TravelBenefitDocumentParser",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "服务器返回 HTTP \(http.statusCode)"]
            )
        }
        guard data.count <= maxRemoteDownloadBytes else {
            throw NSError(
                domain: "TravelBenefitDocumentParser",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "文件超过 30 MB 限制。"]
            )
        }
        return TravelRemoteDownload(
            data: data,
            mimeType: http.mimeType,
            suggestedFilename: http.suggestedFilename
        )
    }

    private static func parseRemoteURL(
        url: URL,
        kind: TravelBenefitKind,
        issuerHint: String?,
        aiTransport: (any AIInferenceTransport)?,
        remoteFetcher: RemoteFetcher
    ) async -> TravelBenefitParseDraft {
        if let rejection = validateRemoteURL(url) {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent,
                parseMethodSummary: "链接校验未通过",
                warnings: [rejection]
            )
        }

        let download: TravelRemoteDownload
        do {
            download = try await remoteFetcher(url)
        } catch {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent,
                parseMethodSummary: "链接下载失败",
                warnings: ["下载链接失败：\(error.localizedDescription)"]
            )
        }

        guard !download.data.isEmpty else {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: url.lastPathComponent,
                parseMethodSummary: "下载内容为空",
                warnings: ["该链接返回了空内容。"]
            )
        }

        guard download.data.count <= maxRemoteDownloadBytes else {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: url.lastPathComponent,
                parseMethodSummary: "文件过大",
                warnings: ["下载内容超过 30 MB 上限。"]
            )
        }

        let resolvedExt = resolveDownloadedExtension(url: url, download: download)
        let displayFilename = resolveDisplayFilename(url: url, download: download, ext: resolvedExt)

        // HTML webpage: strip scripts/styles/tags and run text/table/handbook parser cleanly
        if resolvedExt == "html" || resolvedExt == "htm" {
            let htmlString = decodeText(download.data) ?? ""
            let plain = stripHTMLToPlainText(htmlString)
            var draft = await parseUnstructuredOrTabularText(
                plain,
                imageData: nil,
                kind: kind,
                filename: displayFilename,
                issuerHint: issuerHint,
                baseMethod: "网页链接解析",
                aiTransport: aiTransport
            )
            draft.sourceFilename = displayFilename
            return draft
        }

        // Write untrusted remote file into its own fresh isolated temporary directory and always clean up
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-travel-dl-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: displayFilename,
                parseMethodSummary: "临时目录创建失败",
                warnings: ["无法创建临时解析目录：\(error.localizedDescription)"]
            )
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let safeBaseName = "remote-document.\(resolvedExt)"
        let localFileURL = tempDir.appendingPathComponent(safeBaseName)
        do {
            try download.data.write(to: localFileURL, options: .atomic)
        } catch {
            return TravelBenefitParseDraft(
                kind: kind,
                sourceFilename: displayFilename,
                parseMethodSummary: "保存临时文件失败",
                warnings: ["写入临时文件失败：\(error.localizedDescription)"]
            )
        }

        var draft = await parseFile(url: localFileURL, kind: kind, issuerHint: issuerHint, aiTransport: aiTransport)
        draft.sourceFilename = displayFilename
        return draft
    }

    private static func resolveDownloadedExtension(url: URL, download: TravelRemoteDownload) -> String {
        // Check magic bytes first for PDF / ZIP(XLSX) / PNG / JPEG
        let head = download.data.prefix(8)
        if head.starts(with: [0x25, 0x50, 0x44, 0x46]) { // %PDF
            return "pdf"
        }
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { // PK.. (xlsx)
            return "xlsx"
        }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return "png"
        }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) {
            return "jpg"
        }
        if let mime = download.mimeType?.lowercased() {
            if mime.contains("pdf") { return "pdf" }
            if mime.contains("spreadsheetml") || mime.contains("excel") { return "xlsx" }
            if mime.contains("csv") { return "csv" }
            if mime.contains("tab-separated") { return "tsv" }
            if mime.contains("html") { return "html" }
            if mime.contains("png") { return "png" }
            if mime.contains("jpeg") || mime.contains("jpg") { return "jpg" }
        }
        let suggestedExt = download.suggestedFilename.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""
        if !suggestedExt.isEmpty { return suggestedExt }
        let urlExt = url.pathExtension.lowercased()
        if !urlExt.isEmpty { return urlExt }
        return "txt"
    }

    private static func resolveDisplayFilename(url: URL, download: TravelRemoteDownload, ext: String) -> String {
        if let suggested = download.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suggested.isEmpty,
           suggested.lowercased() != "unknown" {
            return suggested
        }
        let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty && last != "/" {
            return last
        }
        return "\(url.host ?? "remote").\(ext)"
    }

    private static func stripHTMLToPlainText(_ html: String) -> String {
        var s = html
        for blockTag in ["script", "style", "noscript"] {
            if let regex = try? NSRegularExpression(pattern: "(?is)<\(blockTag)\\b[^>]*>.*?</\(blockTag)>") {
                s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
            }
        }
        if let cellRegex = try? NSRegularExpression(pattern: #"(?i)</t[dh]>\s*<t[dh][^>]*>"#) {
            s = cellRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\t")
        }
        if let brRegex = try? NSRegularExpression(pattern: #"(?i)<(?:br|/p|/div|/tr|/li|/h[1-6])[^>]*>"#) {
            s = brRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
        }
        if let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#) {
            s = tagRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    // MARK: - File Dispatch

    private static func parseFile(
        url: URL,
        kind: TravelBenefitKind,
        issuerHint: String?,
        aiTransport: (any AIInferenceTransport)?
    ) async -> TravelBenefitParseDraft {
        let filename = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        switch ext {
        case "csv", "tsv":
            guard let data = try? Data(contentsOf: url), let raw = decodeText(data) else {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "读取文件失败",
                    warnings: ["无法读取 \(filename)，请确认文件未损坏且有读取权限。"]
                )
            }
            let delimiter: Character = ext == "tsv" ? "\t" : (detectDelimiter(in: raw) ?? ",")
            let rows = parseDelimitedRows(raw, delimiter: delimiter)
            var draft = buildDraftFromTable(rows: rows, kind: kind, filename: filename, method: "表格精确解析（\(ext.uppercased())）")
            draft.rules = draft.rules.merged(with: extractRulesHeuristically(from: raw))
            return draft

        case "xlsx":
            do {
                let sheets = try XLSXSimpleReader.readSheets(from: url)
                return buildDraftFromXLSXSheets(sheets, kind: kind, filename: filename)
            } catch {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "Excel 解析失败",
                    warnings: ["解析 \(filename) 失败：\(error.localizedDescription)"]
                )
            }

        case "pdf":
            guard let pdf = PDFDocument(url: url) else {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "PDF 读取失败",
                    warnings: ["无法打开 PDF 文件 \(filename)。"]
                )
            }
            var pageTexts: [String] = []
            for idx in 0..<pdf.pageCount {
                if let text = pdf.page(at: idx)?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pageTexts.append(text)
                }
            }
            let fullText = pageTexts.joined(separator: "\n")
            if fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "PDF 无可选中文本",
                    warnings: ["该 PDF 可能是纯图片扫描件，请截图后粘贴或转换为 Excel/CSV 导入。"]
                )
            }
            return await parseUnstructuredOrTabularText(
                fullText,
                imageData: nil,
                kind: kind,
                filename: filename,
                issuerHint: issuerHint,
                baseMethod: "PDF 文档解析",
                aiTransport: aiTransport
            )

        case "png", "jpg", "jpeg", "heic", "webp", "tiff", "bmp":
            guard let data = try? Data(contentsOf: url) else {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "图片读取失败",
                    warnings: ["无法读取图片 \(filename)。"]
                )
            }
            return await parsePasted(text: "", imageData: data, kind: kind, issuerHint: issuerHint, aiTransport: aiTransport, filename: filename)

        default:
            guard let data = try? Data(contentsOf: url), let raw = decodeText(data) else {
                return TravelBenefitParseDraft(
                    kind: kind, sourceFilename: filename,
                    parseMethodSummary: "不支持的文件格式",
                    warnings: ["不支持 .\(ext) 格式，请使用 PDF、Excel(.xlsx)、CSV/TSV、文本或截图。"]
                )
            }
            return await parseUnstructuredOrTabularText(
                raw,
                imageData: nil,
                kind: kind,
                filename: filename,
                issuerHint: issuerHint,
                baseMethod: "文本规则解析",
                aiTransport: aiTransport
            )
        }
    }

    // MARK: - Pasted Text / Screenshot Dispatch

    private static func parsePasted(
        text: String,
        imageData: Data?,
        kind: TravelBenefitKind,
        issuerHint: String?,
        aiTransport: (any AIInferenceTransport)?,
        filename: String? = nil
    ) async -> TravelBenefitParseDraft {
        var combinedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var usedOCR = false

        if let imageData {
            let ocrLines = recognizeTextLines(from: imageData)
            if !ocrLines.isEmpty {
                usedOCR = true
                let ocrText = ocrLines.joined(separator: "\n")
                combinedText = combinedText.isEmpty ? ocrText : "\(combinedText)\n\n\(ocrText)"
            }
        }

        if combinedText.isEmpty && imageData == nil {
            return TravelBenefitParseDraft(
                kind: kind, sourceFilename: filename,
                parseMethodSummary: "无输入内容",
                warnings: ["请上传文件、粘贴规则文本或粘贴截图。"]
            )
        }

        let baseMethod = imageData != nil ? (usedOCR ? "截图识别 + 规则解析" : "截图识别") : "粘贴内容解析"
        return await parseUnstructuredOrTabularText(
            combinedText,
            imageData: imageData,
            kind: kind,
            filename: filename,
            issuerHint: issuerHint,
            baseMethod: baseMethod,
            aiTransport: aiTransport
        )
    }

    // MARK: - Unified Text + Optional AI Pipeline

    private static func parseUnstructuredOrTabularText(
        _ rawText: String,
        imageData: Data?,
        kind: TravelBenefitKind,
        filename: String?,
        issuerHint: String?,
        baseMethod: String,
        aiTransport: (any AIInferenceTransport)?
    ) async -> TravelBenefitParseDraft {
        let heuristicRules = extractRulesHeuristically(from: rawText)

        // 1. Check for numbered multi-page bank lounge handbooks (e.g. `1.北京首都国际机场` ... `52．湛江吴川国际机场`)
        if kind == .lounge {
            let handbook = parseNumberedLoungeHandbook(rawText, filename: filename, baseMethod: baseMethod)
            if handbook.lounges.count >= 2 {
                var merged = handbook
                merged.rules = merged.rules.merged(with: heuristicRules)
                return merged
            }
        }

        // 2. Check if the text has genuine tabular structure (avoid misclassifying comma-bearing prose as CSV)
        if let detected = detectGenuineTable(in: rawText, kind: kind) {
            var draft = buildDraftFromTable(rows: detected.rows, kind: kind, filename: filename, method: "\(baseMethod)（表格精确解析）")
            draft.rules = draft.rules.merged(with: heuristicRules)
            if draft.entryCount > 0 {
                // For structured tables, deterministic extraction avoids 4B LLM row drops.
                return draft
            }
        }

        // 3. Try deterministic line-pattern parsing (common Chinese bank prose / list format)
        var deterministicLounges: [TravelLoungeDraft] = []
        var deterministicTransfers: [TravelTransferDraft] = []
        if kind == .transfer {
            deterministicTransfers = parseTransferProseLines(rawText)
        } else {
            deterministicLounges = disambiguateCollidingLounges(parseLoungeProseLines(rawText))
        }

        // 4. When local oMLX AI transport is available, run AI structured extraction for prose / screenshots
        if let aiTransport {
            do {
                let aiResult = try await TravelBenefitRuleCodec.extract(
                    kind: kind,
                    text: rawText,
                    imageData: imageData,
                    issuerHint: issuerHint,
                    transport: aiTransport
                )
                let mergedRules = heuristicRules.merged(with: aiResult.rules)
                var warnings = aiResult.warnings

                let lounges: [TravelLoungeDraft]
                let transfers: [TravelTransferDraft]

                switch kind {
                case .lounge:
                    if aiResult.lounges.isEmpty {
                        lounges = deterministicLounges
                        if !deterministicLounges.isEmpty && aiResult.hasIncompleteChunks {
                            warnings.append("本机 AI 部分分段未完整返回，已保留离线规则识别的 \(deterministicLounges.count) 条贵宾厅记录，请核对。")
                        }
                    } else if !deterministicLounges.isEmpty && (aiResult.lounges.count < deterministicLounges.count || aiResult.hasIncompleteChunks) {
                        lounges = disambiguateCollidingLounges(
                            mergeLoungeDrafts(ai: aiResult.lounges, deterministic: deterministicLounges)
                        )
                        let reason = aiResult.hasIncompleteChunks ? "，且部分分段解析异常" : ""
                        warnings.append("本机 AI 返回 \(aiResult.lounges.count) 条记录（离线规则识别 \(deterministicLounges.count) 条\(reason)），已合并保留离线识别条目，请核对。")
                    } else {
                        lounges = disambiguateCollidingLounges(aiResult.lounges)
                    }
                    transfers = []

                case .transfer:
                    if aiResult.transfers.isEmpty {
                        transfers = deterministicTransfers
                        if !deterministicTransfers.isEmpty && aiResult.hasIncompleteChunks {
                            warnings.append("本机 AI 部分分段未完整返回，已保留离线规则识别的 \(deterministicTransfers.count) 条接送机记录，请核对。")
                        }
                    } else if !deterministicTransfers.isEmpty && (aiResult.transfers.count < deterministicTransfers.count || aiResult.hasIncompleteChunks) {
                        transfers = mergeTransferDrafts(ai: aiResult.transfers, deterministic: deterministicTransfers)
                        let reason = aiResult.hasIncompleteChunks ? "，且部分分段解析异常" : ""
                        warnings.append("本机 AI 返回 \(aiResult.transfers.count) 条记录（离线规则识别 \(deterministicTransfers.count) 条\(reason)），已合并保留离线识别条目，请核对。")
                    } else {
                        transfers = aiResult.transfers
                    }
                    lounges = []
                }

                if (kind == .lounge ? lounges.isEmpty : transfers.isEmpty) && warnings.isEmpty {
                    warnings.append("已提取通用规则，但未识别出明确的城市/站点条目，可在下方手动核对或补充。")
                }
                return TravelBenefitParseDraft(
                    kind: kind,
                    sourceFilename: filename,
                    parseMethodSummary: "\(baseMethod) + 本机 AI 整理",
                    lounges: lounges,
                    transfers: transfers,
                    rules: mergedRules,
                    warnings: deduplicateStrings(warnings)
                )
            } catch {
                // Fall back cleanly to deterministic extraction if local oMLX is offline or busy
                var warnings = ["本机 AI 暂不可用，已自动切换为离线规则解析（\(error.localizedDescription)）。"]
                if (kind == .lounge ? deterministicLounges.isEmpty : deterministicTransfers.isEmpty) {
                    warnings.append("未能从非结构化文本中自动拆分出站点行，建议粘贴表格/CSV/Excel 或待本机 AI 就绪后重试。")
                }
                return TravelBenefitParseDraft(
                    kind: kind,
                    sourceFilename: filename,
                    parseMethodSummary: "\(baseMethod)（离线回退）",
                    lounges: deterministicLounges,
                    transfers: deterministicTransfers,
                    rules: heuristicRules,
                    warnings: warnings
                )
            }
        }

        // 5. Pure offline deterministic result
        var warnings: [String] = []
        if (kind == .lounge ? deterministicLounges.isEmpty : deterministicTransfers.isEmpty) && heuristicRules.isEmpty {
            warnings.append("未识别到结构化列头或常见城市/机场条目。建议上传 Excel/CSV 表格，或按「城市 | 机场 | 支持区域」格式粘贴。")
        }
        return TravelBenefitParseDraft(
            kind: kind,
            sourceFilename: filename,
            parseMethodSummary: "\(baseMethod)（确定性解析）",
            lounges: deterministicLounges,
            transfers: deterministicTransfers,
            rules: heuristicRules,
            warnings: warnings
        )
    }

    // MARK: - Deterministic Table Column Mapping

    private static func buildDraftFromXLSXSheets(
        _ sheets: [XLSXSimpleReader.Sheet],
        kind: TravelBenefitKind,
        filename: String
    ) -> TravelBenefitParseDraft {
        let baseMethod = "Excel 表格精确解析（.xlsx）"
        var combinedRules = TravelProgramRules()
        var headedSheets: [(sheet: XLSXSimpleReader.Sheet, score: Int)] = []
        var unheadedSheets: [XLSXSimpleReader.Sheet] = []

        for sheet in sheets {
            let nonEmptyRows = sheet.rows
                .map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
                .filter { $0.contains(where: { !$0.isEmpty }) }
            guard !nonEmptyRows.isEmpty else { continue }

            let sheetText = nonEmptyRows.map { $0.joined(separator: " ") }.joined(separator: "\n")
            combinedRules = combinedRules.merged(with: extractRulesHeuristically(from: sheetText))

            let (_, bestScore) = locateHeaderRow(in: nonEmptyRows, kind: kind)
            if bestScore >= 2 {
                headedSheets.append((sheet: sheet, score: bestScore))
            } else {
                unheadedSheets.append(sheet)
            }
        }

        var combinedLounges: [TravelLoungeDraft] = []
        var combinedTransfers: [TravelTransferDraft] = []
        var warnings: [String] = []
        var contributingSheets = 0

        if !headedSheets.isEmpty {
            // Parse each data worksheet independently with its own header & column map;
            // skip cover/rules sheets that have no recognized table header or valid data rows.
            for item in headedSheets {
                let draft = buildDraftFromTable(rows: item.sheet.rows, kind: kind, filename: filename, method: baseMethod)
                guard draft.entryCount > 0 else { continue }
                contributingSheets += 1
                combinedLounges.append(contentsOf: draft.lounges)
                combinedTransfers.append(contentsOf: draft.transfers)
            }
            if contributingSheets == 0 {
                warnings.append("未在工作表中识别出有效的数据行，请核对文件内容。")
            }
        } else {
            for sheet in unheadedSheets {
                let draft = buildDraftFromTable(rows: sheet.rows, kind: kind, filename: filename, method: baseMethod)
                guard draft.entryCount > 0 else { continue }
                contributingSheets += 1
                combinedLounges.append(contentsOf: draft.lounges)
                combinedTransfers.append(contentsOf: draft.transfers)
                warnings.append(contentsOf: draft.warnings)
            }
            if contributingSheets == 0 {
                warnings.append("表格内容为空或未识别出有效站点行。")
            }
        }

        combinedLounges = disambiguateCollidingLounges(combinedLounges)
        let entryCount = kind == .lounge ? combinedLounges.count : combinedTransfers.count
        let entryUnit = kind == .lounge ? "个贵宾厅" : "条接送机线路"
        let sheetSuffix = contributingSheets > 1 ? "（\(contributingSheets) 个工作表）" : ""

        return TravelBenefitParseDraft(
            kind: kind,
            sourceFilename: filename,
            parseMethodSummary: "\(baseMethod)\(sheetSuffix) · 识别 \(entryCount) \(entryUnit)",
            lounges: combinedLounges,
            transfers: combinedTransfers,
            rules: combinedRules,
            warnings: deduplicateStrings(warnings)
        )
    }

    private static func locateHeaderRow(in nonEmptyRows: [[String]], kind: TravelBenefitKind) -> (index: Int, bestScore: Int) {
        let headerScanLimit = min(8, nonEmptyRows.count)
        var headerIndex = 0
        var bestScore = -1
        for i in 0..<headerScanLimit {
            let score = scoreHeaderRow(nonEmptyRows[i], kind: kind)
            if score > bestScore {
                bestScore = score
                headerIndex = i
            }
        }
        return (headerIndex, bestScore)
    }

    static func buildDraftFromTable(
        rows: [[String]],
        kind: TravelBenefitKind,
        filename: String?,
        method: String
    ) -> TravelBenefitParseDraft {
        let nonEmptyRows = rows
            .map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
            .filter { $0.contains(where: { !$0.isEmpty }) }
        guard !nonEmptyRows.isEmpty else {
            return TravelBenefitParseDraft(kind: kind, sourceFilename: filename, parseMethodSummary: method, warnings: ["表格内容为空。"])
        }

        let (headerIndex, bestScore) = locateHeaderRow(in: nonEmptyRows, kind: kind)
        let headers = nonEmptyRows[headerIndex]
        let dataRows = bestScore >= 2 ? Array(nonEmptyRows.dropFirst(headerIndex + 1)) : nonEmptyRows
        let colMap = resolveColumnMap(headers: bestScore >= 2 ? headers : [], kind: kind)

        var warnings: [String] = []
        if bestScore < 2 {
            warnings.append("未检测到明确表头，已按默认列顺序尝试映射，请在入库前核对。")
        }

        switch kind {
        case .lounge:
            var lounges: [TravelLoungeDraft] = []
            var lastCity = ""
            var lastNormalizedCity = ""
            var lastStation: String? = nil
            var lastCountry = "中国内地"
            for row in dataRows {
                let country = cell(row, colMap["country"]) ?? lastCountry
                let rawCity = cell(row, colMap["city"]) ?? ""
                let rawStation = cell(row, colMap["station"]) ?? ""
                let terminal = cell(row, colMap["terminal"])
                let rawLounge = cell(row, colMap["lounge"]) ?? ""
                let location = cell(row, colMap["location"])
                let code = cell(row, colMap["code"])
                let secRaw = cell(row, colMap["security"]) ?? location ?? rawLounge
                let domIntl = cell(row, colMap["domestic"])
                let hours = cell(row, colMap["hours"])
                let guestRule = cell(row, colMap["guest"])
                let featuresRaw = cell(row, colMap["features"])
                let notes = cell(row, colMap["notes"])

                // Carry forward merged Excel cells for city/station when lounge content is present,
                // but reset `lastStation` whenever `rawCity` changes to a new city with an empty station.
                let hasLoungeContent = !rawLounge.isEmpty || !(location ?? "").isEmpty
                if !rawCity.isEmpty {
                    let normalizedIncomingCity = TravelLocationCatalog.normalizeCity(rawCity, stationName: rawStation)
                    if !lastNormalizedCity.isEmpty && normalizedIncomingCity != lastNormalizedCity && rawStation.isEmpty {
                        lastStation = nil
                    }
                    lastCity = rawCity
                    lastNormalizedCity = normalizedIncomingCity
                }
                if !rawStation.isEmpty {
                    lastStation = rawStation
                }
                if let c = cell(row, colMap["country"]), !c.isEmpty { lastCountry = c }

                let city = rawCity.isEmpty ? (hasLoungeContent ? lastCity : "") : rawCity
                let station = rawStation.isEmpty ? (hasLoungeContent ? (lastStation ?? "") : "") : rawStation

                let resolvedCity = TravelLocationCatalog.normalizeCity(city, stationName: station)
                let resolvedStation = station.isEmpty ? (resolvedCity.isEmpty ? "" : "\(resolvedCity)机场") : station
                let resolvedLounge = rawLounge.isEmpty ? (location ?? "") : rawLounge
                guard !resolvedStation.isEmpty && !resolvedLounge.isEmpty else { continue }

                lounges.append(TravelLoungeDraft(
                    countryRegion: country,
                    city: resolvedCity.isEmpty ? resolvedStation : resolvedCity,
                    stationName: resolvedStation,
                    stationCode: code,
                    terminal: terminal,
                    loungeName: resolvedLounge,
                    locationDetail: location,
                    securityArea: parseSecurityArea(secRaw),
                    domesticOrInternational: domIntl ?? inferDomesticIntl(from: "\(terminal ?? "") \(resolvedLounge) \(location ?? "")"),
                    openHours: hours,
                    features: splitTokens(featuresRaw),
                    guestRule: guestRule,
                    notes: notes
                ))
            }
            lounges = disambiguateCollidingLounges(lounges)
            return TravelBenefitParseDraft(
                kind: .lounge,
                sourceFilename: filename,
                parseMethodSummary: "\(method) · 识别 \(lounges.count) 个贵宾厅",
                lounges: lounges,
                warnings: warnings
            )

        case .transfer:
            var transfers: [TravelTransferDraft] = []
            var lastCity = ""
            var lastCountry = "中国内地"
            for row in dataRows {
                let country = cell(row, colMap["country"]) ?? lastCountry
                let rawCity = cell(row, colMap["city"]) ?? ""
                let rawStation = cell(row, colMap["station"]) ?? ""
                let code = cell(row, colMap["code"])
                let supportedRaw = cell(row, colMap["supported"])
                let excludedRaw = cell(row, colMap["excluded"])
                let distanceRaw = cell(row, colMap["distance"])
                let vehiclesRaw = cell(row, colMap["vehicles"])
                let leadRaw = cell(row, colMap["lead"])
                let surcharge = cell(row, colMap["surcharge"])
                let notes = cell(row, colMap["notes"])

                let city = rawCity.isEmpty ? (rawStation.isEmpty ? "" : lastCity) : rawCity
                if !rawCity.isEmpty { lastCity = rawCity }
                if let c = cell(row, colMap["country"]), !c.isEmpty { lastCountry = c }

                // Split multiple airports in a single cell like "浦东机场、虹桥机场"
                let stations = splitStations(rawStation)
                let resolvedCity = TravelLocationCatalog.normalizeCity(city, stationName: stations.first ?? "")
                guard !resolvedCity.isEmpty || !stations.isEmpty else { continue }
                let targetStations = stations.isEmpty ? ["\(resolvedCity)机场"] : stations

                let (parsedSupported, inlineExcluded) = parseAreasWithInlineExclusion(supportedRaw)
                let explicitExcluded = splitAreaTokens(excludedRaw)
                let km = extractFirstInt(from: distanceRaw) ?? extractDistanceKm(from: "\(supportedRaw ?? "") \(notes ?? "")")

                for st in targetStations {
                    transfers.append(TravelTransferDraft(
                        countryRegion: country,
                        city: resolvedCity.isEmpty ? st : resolvedCity,
                        stationName: st,
                        stationCode: targetStations.count == 1 ? code : nil,
                        supportedAreas: parsedSupported,
                        excludedAreas: explicitExcluded + inlineExcluded,
                        distanceLimitKm: km,
                        vehicleTypes: splitTokens(vehiclesRaw),
                        bookingLeadTime: leadRaw,
                        surchargeNote: surcharge,
                        notes: notes
                    ))
                }
            }
            return TravelBenefitParseDraft(
                kind: .transfer,
                sourceFilename: filename,
                parseMethodSummary: "\(method) · 识别 \(transfers.count) 条接送机线路",
                transfers: transfers,
                warnings: warnings
            )
        }
    }

    // MARK: - Numbered Bank Handbook Parser (Multi-Page PDF / Text Directory)

    private struct HandbookSection {
        let number: Int
        let rawHeading: String
        let bodyLines: [String]
    }

    private struct ParsedLocationUnit {
        let categoryPrefix: String?
        let rawText: String
        let localOpenHours: String?
    }

    private static let provinceNames: Set<String> = [
        "内蒙古", "云南", "四川", "甘肃", "福建", "广西", "贵州", "浙江", "山东", "安徽",
        "江西", "辽宁", "山西", "湖北", "湖南", "新疆", "青海", "西藏", "河南", "黑龙江",
        "河北", "吉林", "陕西", "广东", "宁夏", "海南", "江苏", "北京", "上海", "天津", "重庆",
    ]

    static func parseNumberedLoungeHandbook(
        _ rawText: String,
        filename: String?,
        baseMethod: String
    ) -> TravelBenefitParseDraft {
        let rawLines = rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                // Strip bare PDF page numbers ("1", "2", ..., "46")
                if line.count <= 3, line.allSatisfy(\.isNumber) { return false }
                return true
            }

        guard let headingRegex = try? NSRegularExpression(pattern: #"^(\d{1,3})\s*[\.．、]\s*(.+)$"#) else {
            return TravelBenefitParseDraft(kind: .lounge, sourceFilename: filename, parseMethodSummary: baseMethod)
        }

        // First pass: identify top-level numbered airport/station sections (supporting multi-part restarts at 1)
        var preambleLines: [String] = []
        var sections: [HandbookSection] = []
        var currentNum: Int?
        var currentHeading = ""
        var currentLines: [String] = []
        var lastTopNum = 0
        var awaitingClosingParen = false
        var headingContinuationCount = 0
        var pendingDividerLines: [String] = []
        var currentSectionHasPostLocationField = false
        var lastBodyLineWasCategoryHeader = false

        func isValidHeadingTransition(num: Int, candidateTitle: String) -> Bool {
            let isSubLounge = isSubLoungeDescription(candidateTitle)
            let isMonotonicNext = num > lastTopNum && num <= lastTopNum + 5
            if isMonotonicNext {
                if lastTopNum == 0 { return !isSubLounge }
                if lastBodyLineWasCategoryHeader && isSubLounge { return false }
                return !isSubLounge
            }
            // Allow numbering to restart at 1 for multi-part handbooks (e.g. Domestic 1..52 -> Overseas 1..15 / HSR 1..30)
            if num == 1 && lastTopNum >= 1 && !isSubLounge {
                if !pendingDividerLines.isEmpty {
                    return true
                }
                let sameStation = stripParentheticalSuffix(candidateTitle) == stripParentheticalSuffix(currentHeading)
                if !sameStation && !lastBodyLineWasCategoryHeader && (lastTopNum >= 2 || currentSectionHasPostLocationField) {
                    return true
                }
            }
            return false
        }

        for line in rawLines {
            if awaitingClosingParen {
                let isNextHeading: Bool = {
                    guard let parsed = parseTopLevelStationHeading(line, headingRegex: headingRegex) else { return false }
                    return isValidHeadingTransition(num: parsed.num, candidateTitle: parsed.title)
                }()
                if headingContinuationCount >= 2
                    || isHandbookFieldLabel(line)
                    || isBulletStart(line)
                    || isHandbookPartDivider(line)
                    || isNextHeading {
                    // Stop waiting for a missing closing parenthesis so body lines and subsequent headings are never swallowed.
                    awaitingClosingParen = false
                } else {
                    currentHeading += line
                    headingContinuationCount += 1
                    let openParens = currentHeading.filter { $0 == "（" || $0 == "(" }.count
                    let closeParens = currentHeading.filter { $0 == "）" || $0 == ")" }.count
                    if closeParens >= openParens {
                        awaitingClosingParen = false
                    }
                    continue
                }
            }

            if let parsed = parseTopLevelStationHeading(line, headingRegex: headingRegex),
               isValidHeadingTransition(num: parsed.num, candidateTitle: parsed.title) {
                if let prevNum = currentNum {
                    sections.append(HandbookSection(number: prevNum, rawHeading: currentHeading, bodyLines: currentLines))
                }
                pendingDividerLines.removeAll()
                lastTopNum = parsed.num
                currentNum = parsed.num
                currentHeading = parsed.title
                currentLines = []
                currentSectionHasPostLocationField = false
                lastBodyLineWasCategoryHeader = false
                headingContinuationCount = 0
                let openParens = parsed.title.filter { $0 == "（" || $0 == "(" }.count
                let closeParens = parsed.title.filter { $0 == "）" || $0 == ")" }.count
                awaitingClosingParen = openParens > closeParens
                continue
            }

            if currentNum == nil {
                preambleLines.append(line)
            } else {
                if isHandbookPartDivider(line) {
                    pendingDividerLines.append(line)
                    continue
                }
                if !pendingDividerLines.isEmpty {
                    currentLines.append(contentsOf: pendingDividerLines)
                    pendingDividerLines.removeAll()
                }
                if stripPrefixLabel(line, labels: [
                    "服务时间", "营业时间", "开放时间",
                    "使用方式", "预约方式", "使用规则",
                    "服务内容", "服务设施", "权益内容",
                    "携带宾客礼遇", "携伴规则", "携伴礼遇", "随行人员",
                    "备注", "注意事项", "温馨提示",
                ]) != nil {
                    currentSectionHasPostLocationField = true
                }
                if let locRest = stripPrefixLabel(line, labels: ["贵宾室位置", "贵宾厅位置", "休息室位置", "位置"]) {
                    lastBodyLineWasCategoryHeader = locRest.isEmpty
                } else if isBulletStart(line) && (line.hasSuffix("：") || line.hasSuffix(":")) {
                    lastBodyLineWasCategoryHeader = true
                } else {
                    lastBodyLineWasCategoryHeader = false
                }
                currentLines.append(line)
            }
        }
        if let prevNum = currentNum {
            sections.append(HandbookSection(number: prevNum, rawHeading: currentHeading, bodyLines: currentLines))
        }

        // Need at least 2 numbered sections to treat as a structured handbook
        guard sections.count >= 2 else {
            return TravelBenefitParseDraft(kind: .lounge, sourceFilename: filename, parseMethodSummary: baseMethod)
        }

        var lounges: [TravelLoungeDraft] = []
        for section in sections {
            lounges.append(contentsOf: parseHandbookSection(section))
        }
        lounges = disambiguateCollidingLounges(lounges)

        var extraNotes: [String] = []
        let preambleText = joinCJKLines(preambleLines)
        if !preambleText.isEmpty {
            let trimmedPreamble = preambleText.count > 220 ? String(preambleText.prefix(220)) + "…" : preambleText
            extraNotes.append(trimmedPreamble)
        }
        let rules = TravelProgramRules(extraNotes: extraNotes)

        return TravelBenefitParseDraft(
            kind: .lounge,
            sourceFilename: filename,
            parseMethodSummary: "\(baseMethod)（手册结构化解析 · \(sections.count) 个站点 / \(lounges.count) 个贵宾厅）",
            lounges: lounges,
            rules: rules
        )
    }

    private static func parseTopLevelStationHeading(
        _ line: String,
        headingRegex: NSRegularExpression
    ) -> (num: Int, title: String)? {
        guard let match = headingRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges >= 3,
              let numRange = Range(match.range(at: 1), in: line),
              let titleRange = Range(match.range(at: 2), in: line),
              let num = Int(line[numRange]) else {
            return nil
        }
        let candidateTitle = String(line[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidateTitle.isEmpty else { return nil }
        let hasColon = candidateTitle.contains("：") || candidateTitle.contains(":")
        guard !hasColon else { return nil }
        let baseTitle = stripParentheticalSuffix(candidateTitle)
        let lowerBase = baseTitle.lowercased()
        let isStationLike = baseTitle.contains("机场")
            || baseTitle.contains("高铁")
            || baseTitle.hasSuffix("站")
            || lowerBase.contains("airport")
            || lowerBase.contains("station")
        guard isStationLike else { return nil }
        return (num, candidateTitle)
    }

    private static func stripParentheticalSuffix(_ raw: String) -> String {
        if let openIdx = raw.firstIndex(where: { $0 == "（" || $0 == "(" }) {
            return String(raw[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSubLoungeDescription(_ title: String) -> Bool {
        let base = stripParentheticalSuffix(title)
        if base.count > 26 { return true }
        let detailTokens = [
            "航站楼", "登机口", "安检", "休息室", "贵宾厅", "贵宾室",
            "出发大厅", "候车室", "到达厅", "对面", "旁边", "左转", "右转", "楼层",
        ]
        return detailTokens.contains(where: { base.contains($0) })
    }

    private static func isHandbookFieldLabel(_ line: String) -> Bool {
        stripPrefixLabel(line, labels: [
            "贵宾室位置", "贵宾厅位置", "休息室位置", "位置",
            "服务时间", "营业时间", "开放时间",
            "使用方式", "预约方式", "使用规则",
            "服务内容", "服务设施", "权益内容",
            "携带宾客礼遇", "携伴规则", "携伴礼遇", "随行人员",
            "备注", "注意事项", "温馨提示",
        ]) != nil
    }

    private static func isHandbookPartDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 36 else { return false }
        guard !isBulletStart(trimmed), !isHandbookFieldLabel(trimmed) else { return false }
        if trimmed.contains("：") || trimmed.contains(":") { return false }
        let patterns = [
            #"^[一二三四五六七八九十]+[、\.．\s].{1,24}$"#,
            #"^第[一二三四五六七八九十\d]+[部分篇章节]"#,
            #"(?i)^(?:part|section)\s+\d+"#,
            #"^(?:国内|境内|境外|国际|海外|港澳台|高铁|铁路|火车站|机场).{0,14}(?:机场|高铁|高铁站|车站|贵宾厅|贵宾室|休息室|名录|列表|站点|部分)$"#,
        ]
        for pattern in patterns {
            if firstMatch(in: trimmed, pattern: pattern) != nil {
                return true
            }
        }
        return false
    }

    private static func parseHandbookSection(_ section: HandbookSection) -> [TravelLoungeDraft] {
        // Parse heading: "湛江吴川国际机场（广东）" or "大连周水子机场（仅限大连分行...）" (also tolerating missing closing paren)
        var stationName = section.rawHeading
        var headingNote: String?
        if let openIdx = section.rawHeading.firstIndex(where: { $0 == "（" || $0 == "(" }) {
            stationName = String(section.rawHeading[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tailStart = section.rawHeading.index(after: openIdx)
            let inside: String
            if let closeIdx = section.rawHeading.lastIndex(where: { $0 == "）" || $0 == ")" }), closeIdx > openIdx {
                inside = String(section.rawHeading[tailStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                inside = String(section.rawHeading[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !inside.isEmpty && !provinceNames.contains(inside) {
                headingNote = inside
            }
        }

        let inferredCity = inferCityFromStationName(stationName)
        let stationCode = TravelLocationCatalog.inferStationCode(city: inferredCity, stationName: stationName)
        let countryRegion = TravelLocationCatalog.inferCountryRegion(city: inferredCity, stationName: stationName)
        let stationKind = TravelLocationCatalog.inferStationKind(stationName: stationName)

        // Split section body into labeled blocks: 贵宾室位置 / 服务时间 / 使用方式 / 服务内容 / 携带宾客礼遇 / 备注
        enum FieldKey { case location, hours, usage, service, guest, remark }
        var locationLines: [String] = []
        var hoursLines: [String] = []
        var usageLines: [String] = []
        var serviceLines: [String] = []
        var guestLines: [String] = []
        var remarkLines: [String] = []

        var activeField: FieldKey = .location
        var inLocationBlock = false
        var inlineHoursIndex: Int? = nil
        var capturingSectionHours = false

        for line in section.bodyLines {
            if let rest = stripPrefixLabel(line, labels: ["贵宾室位置", "贵宾厅位置", "休息室位置", "位置"]) {
                activeField = .location
                inLocationBlock = true
                inlineHoursIndex = nil
                capturingSectionHours = false
                if !rest.isEmpty { locationLines.append(rest) }
            } else if let rest = stripPrefixLabel(line, labels: ["服务时间", "营业时间", "开放时间"]) {
                // Always switch `activeField = .hours` so wrapped multi-line hours populate `openHours`
                // instead of being concatenated onto `locationDetail`.
                activeField = .hours
                if inLocationBlock && !locationLines.isEmpty {
                    // Keep inline per-category 服务时间 inside locationLines so multi-group airports (Shenzhen/Xi'an) preserve it
                    locationLines.append("__HOURS__:\(rest)")
                    inlineHoursIndex = locationLines.count - 1
                    if hoursLines.isEmpty {
                        capturingSectionHours = true
                        if !rest.isEmpty { hoursLines.append(rest) }
                    } else {
                        capturingSectionHours = false
                    }
                } else {
                    inlineHoursIndex = nil
                    capturingSectionHours = true
                    if !rest.isEmpty { hoursLines.append(rest) }
                }
            } else if let rest = stripPrefixLabel(line, labels: ["使用方式", "预约方式", "使用规则"]) {
                inLocationBlock = false
                inlineHoursIndex = nil
                capturingSectionHours = false
                activeField = .usage
                if !rest.isEmpty { usageLines.append(rest) }
            } else if let rest = stripPrefixLabel(line, labels: ["服务内容", "服务设施", "权益内容"]) {
                inLocationBlock = false
                inlineHoursIndex = nil
                capturingSectionHours = false
                activeField = .service
                if !rest.isEmpty { serviceLines.append(rest) }
            } else if let rest = stripPrefixLabel(line, labels: ["携带宾客礼遇", "携伴规则", "携伴礼遇", "随行人员"]) {
                inLocationBlock = false
                inlineHoursIndex = nil
                capturingSectionHours = false
                activeField = .guest
                if !rest.isEmpty { guestLines.append(rest) }
            } else if let rest = stripPrefixLabel(line, labels: ["备注", "注意事项", "温馨提示"]) {
                inLocationBlock = false
                inlineHoursIndex = nil
                capturingSectionHours = false
                activeField = .remark
                if !rest.isEmpty { remarkLines.append(rest) }
            } else {
                // If line starts with a new ◆ bullet while previously on inline hours, return to location block
                if inLocationBlock && isBulletStart(line) {
                    activeField = .location
                    inlineHoursIndex = nil
                    capturingSectionHours = false
                    locationLines.append(line)
                    continue
                }
                switch activeField {
                case .location:
                    locationLines.append(line)
                case .hours:
                    if let idx = inlineHoursIndex {
                        let existingRest = String(locationLines[idx].dropFirst("__HOURS__:".count))
                        let joined = existingRest.isEmpty ? line : joinCJKLines([existingRest, line])
                        locationLines[idx] = "__HOURS__:\(joined)"
                    }
                    if capturingSectionHours || inlineHoursIndex == nil {
                        hoursLines.append(line)
                    }
                case .usage: usageLines.append(line)
                case .service: serviceLines.append(line)
                case .guest: guestLines.append(line)
                case .remark: remarkLines.append(line)
                }
            }
        }

        let sectionHours = normalizeOpenHours(joinCJKLines(hoursLines))
        let usageText = joinCJKLines(usageLines)
        let serviceText = joinCJKLines(serviceLines)
        let guestText = cleanPunctuation(joinCJKLines(guestLines))
        let remarkText = cleanPunctuation(joinCJKLines(remarkLines))

        let units = extractLocationUnits(from: locationLines)
        let extractedFeatures = extractLoungeFeatures(serviceText: serviceText, usageText: usageText)
        let conciseUsage = summarizeUsageRule(usageText)
        let hasSeparateNamedHallBooking = usageText.contains("冠名厅") && usageText.contains("预约")

        var baseNotesParts: [String] = []
        if let headingNote { baseNotesParts.append(headingNote) }
        if let conciseUsage { baseNotesParts.append(conciseUsage) }
        if !remarkText.isEmpty { baseNotesParts.append(remarkText) }
        let combinedNotes = baseNotesParts.isEmpty ? nil : baseNotesParts.joined(separator: "；")

        if units.isEmpty {
            return [
                TravelLoungeDraft(
                    countryRegion: countryRegion,
                    city: inferredCity,
                    stationName: stationName,
                    stationCode: stationCode,
                    stationKind: stationKind,
                    loungeName: "\(stationName)贵宾厅",
                    openHours: sectionHours,
                    features: extractedFeatures,
                    guestRule: guestText.isEmpty ? nil : guestText,
                    notes: combinedNotes
                )
            ]
        }

        return units.map { unit in
            let fullText = unit.rawText
            let terminal = extractTerminal(from: fullText)
            let secArea = parseSecurityArea(unit.categoryPrefix.map { "\($0) \(fullText)" } ?? fullText)
            var domIntl = inferDomesticIntl(from: fullText)
            if domIntl == nil && remarkText.contains("国际航班未开通") {
                domIntl = "国内"
            }
            let title = deriveConciseLoungeTitle(from: fullText, categoryPrefix: unit.categoryPrefix, stationName: stationName, terminal: terminal)
            let hours = unit.localOpenHours ?? sectionHours
            var unitFeatures = extractedFeatures
            if let cat = unit.categoryPrefix, cat.contains("冠名") {
                if !unitFeatures.contains("冠名贵宾厅") {
                    unitFeatures.insert("冠名贵宾厅", at: 0)
                }
                if hasSeparateNamedHallBooking {
                    unitFeatures.removeAll { $0 == "无需预约" }
                    if !unitFeatures.contains(where: { $0.contains("预约") }) {
                        unitFeatures.insert("需电话预约", at: 1)
                    }
                }
            }
            return TravelLoungeDraft(
                countryRegion: countryRegion,
                city: inferredCity,
                stationName: stationName,
                stationCode: stationCode,
                stationKind: stationKind,
                terminal: terminal,
                loungeName: title,
                locationDetail: fullText,
                securityArea: secArea,
                domesticOrInternational: domIntl,
                openHours: hours,
                features: unitFeatures,
                guestRule: guestText.isEmpty ? nil : guestText,
                notes: combinedNotes
            )
        }
    }

    private static func extractLocationUnits(from lines: [String]) -> [ParsedLocationUnit] {
        // First group lines by top-level bullet (◆ / • / ● / ▪)
        struct BulletBlock {
            var lines: [String] = []
            var hours: String?
        }
        var blocks: [BulletBlock] = []
        var current = BulletBlock()

        for line in lines {
            if line.hasPrefix("__HOURS__:") {
                let h = normalizeOpenHours(String(line.dropFirst("__HOURS__:".count)))
                if !current.lines.isEmpty {
                    current.hours = h
                } else if !blocks.isEmpty {
                    blocks[blocks.count - 1].hours = h
                }
                continue
            }
            if isBulletStart(line) {
                if !current.lines.isEmpty {
                    blocks.append(current)
                }
                current = BulletBlock(lines: [stripBulletPrefix(line)], hours: nil)
            } else {
                current.lines.append(line)
            }
        }
        if !current.lines.isEmpty {
            blocks.append(current)
        }

        // Expand each bullet block: if it contains sub-numbered items (1. / 2. / 3.), split cleanly!
        var units: [ParsedLocationUnit] = []
        let subItemRegex = try? NSRegularExpression(pattern: #"^(\d{1,2})\s*[\.．、]\s*(.+)$"#)

        for block in blocks {
            var categoryPrefix: String?
            var subItems: [String] = []
            var activeSubLines: [String] = []
            var foundSubNumbering = false

            for (idx, line) in block.lines.enumerated() {
                // Check if first line is a category prefix like "冠名厅：" or "安检后贵宾厅：1.深圳机场..."
                if idx == 0,
                   let colonIdx = line.firstIndex(where: { $0 == "：" || $0 == ":" }) {
                    let prefix = String(line[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let remainder = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let isCategory = ["冠名厅", "安检后贵宾厅", "安检后休息室", "安检前贵宾厅", "休息室", "国内贵宾厅", "国际贵宾厅"].contains(where: { prefix.contains($0) })
                    if isCategory {
                        categoryPrefix = prefix
                        if remainder.isEmpty {
                            continue
                        }
                        // Check if remainder starts with "1.xxx"
                        if let subItemRegex,
                           let m = subItemRegex.firstMatch(in: remainder, range: NSRange(remainder.startIndex..., in: remainder)),
                           let r = Range(m.range(at: 2), in: remainder) {
                            foundSubNumbering = true
                            activeSubLines = [String(remainder[r])]
                            continue
                        } else if block.lines.count == 1 {
                            activeSubLines = [remainder]
                            continue
                        }
                    }
                }

                if let subItemRegex,
                   let m = subItemRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let r = Range(m.range(at: 2), in: line) {
                    foundSubNumbering = true
                    if !activeSubLines.isEmpty {
                        subItems.append(joinCJKLines(activeSubLines))
                    }
                    activeSubLines = [String(line[r])]
                } else {
                    // Handle unlabeled sibling lounge line after numbered items (e.g. Shenzhen 4th lounge)
                    if foundSubNumbering && (line.contains("休息室（") || line.contains("贵宾室（")) && line.contains("：") {
                        if !activeSubLines.isEmpty {
                            subItems.append(joinCJKLines(activeSubLines))
                        }
                        activeSubLines = [line]
                    } else {
                        activeSubLines.append(line)
                    }
                }
            }
            if !activeSubLines.isEmpty {
                subItems.append(joinCJKLines(activeSubLines))
            }

            for item in subItems {
                let cleaned = cleanPunctuation(item)
                guard !cleaned.isEmpty else { continue }
                units.append(ParsedLocationUnit(
                    categoryPrefix: categoryPrefix,
                    rawText: cleaned,
                    localOpenHours: block.hours
                ))
            }
        }
        return units
    }

    private static func deriveConciseLoungeTitle(
        from rawLocation: String,
        categoryPrefix: String?,
        stationName: String,
        terminal: String?
    ) -> String {
        // 1. Named lounge inside quotes or explicit lounge suffix (e.g. CHUM 嘉宾国内休息室 / 迅邦达 V22 头等舱休息室 / CIP 国际休息室)
        if let colonIdx = rawLocation.firstIndex(where: { $0 == "：" || $0 == ":" }) {
            let head = String(rawLocation[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(rawLocation[rawLocation.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.contains("休息室") || head.contains("贵宾室") || head.contains("贵宾厅") {
                return categoryPrefix.map { head.contains($0) ? head : "\($0) · \(head)" } ?? head
            }
            if !tail.isEmpty {
                let shortTail = tail.count > 28 ? String(tail.prefix(28)) + "…" : tail
                if let cat = categoryPrefix {
                    return "\(cat) · \(head) · \(shortTail)"
                }
                return "\(head) · \(shortTail)"
            }
        }
        if let cat = categoryPrefix {
            let short = rawLocation.count > 28 ? String(rawLocation.prefix(28)) + "…" : rawLocation
            return "\(cat) · \(short)"
        }
        if let terminal {
            let short = rawLocation.count > 30 ? String(rawLocation.prefix(30)) + "…" : rawLocation
            return short.contains(terminal) ? short : "\(terminal) · \(short)"
        }
        return rawLocation.count > 34 ? String(rawLocation.prefix(34)) + "…" : rawLocation
    }

    private static func inferCityFromStationName(_ stationName: String) -> String {
        let lower = stationName.lowercased()
        for airport in TravelLocationCatalog.airports {
            if airport.aliases.contains(where: { lower.contains($0.lowercased()) }) || lower.contains(airport.city) {
                return airport.city
            }
        }
        // Strip common airport/station suffixes to get city name (e.g. "湛江吴川国际机场" -> "湛江")
        var stripped = stationName
        for suffix in ["国际机场", "机场", "高铁站", "火车站"] {
            if stripped.hasSuffix(suffix) {
                stripped = String(stripped.dropLast(suffix.count))
                break
            }
        }
        return stripped.count >= 4 ? String(stripped.prefix(2)) : stripped
    }

    private static func stripPrefixLabel(_ line: String, labels: [String]) -> String? {
        for label in labels {
            for sep in ["：", ":"] {
                let prefix = label + sep
                if line.hasPrefix(prefix) {
                    return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    private static func isBulletStart(_ line: String) -> Bool {
        line.hasPrefix("◆") || line.hasPrefix("•") || line.hasPrefix("●") || line.hasPrefix("▪") || line.hasPrefix("■")
    }

    private static func stripBulletPrefix(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "◆•●▪■ \t"))
    }

    private static func joinCJKLines(_ lines: [String]) -> String {
        var result = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if result.isEmpty {
                result = line
            } else if line == "-" || result.hasSuffix("-") {
                result += line
            } else if let last = result.last, let first = line.first, last.isASCII && first.isASCII && last.isLetter && first.isLetter {
                result += " " + line
            } else {
                result += line
            }
        }
        return result
    }

    private static func normalizeOpenHours(_ raw: String) -> String? {
        let cleaned = cleanPunctuation(raw)
            .replacingOccurrences(of: "：", with: ":")
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func cleanPunctuation(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("。。") { s.removeLast() }
        while s.hasSuffix("；。") { s = String(s.dropLast(2)) }
        if s.hasSuffix("。") || s.hasSuffix("；") { s.removeLast() }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractLoungeFeatures(serviceText: String, usageText: String) -> [String] {
        var feats: [String] = []
        if usageText.contains("无需预约") {
            feats.append("无需预约")
        } else if let lead = firstMatch(in: usageText, pattern: #"提前\s*\d+(?:-\d+)?\s*(?:小时|日|天)"#) {
            feats.append("需\(lead)预约")
        } else if usageText.contains("预约") {
            feats.append("需预约")
        }
        if serviceText.contains("热食") || serviceText.contains("正餐") { feats.append("热食") }
        if serviceText.contains("茶点") || serviceText.contains("点心") || serviceText.contains("小食") || serviceText.contains("饮料") {
            feats.append("茶点饮料")
        }
        if serviceText.contains("安检通道") || serviceText.contains("快速安检") { feats.append("贵宾安检通道") }
        if serviceText.contains("登机牌") || serviceText.contains("托运") || serviceText.contains("值机") { feats.append("代办值机托运") }
        if serviceText.contains("摆渡") || serviceText.contains("机坪") { feats.append("专车摆渡") }
        if serviceText.contains("导乘") || serviceText.contains("引导登机") { feats.append("专人导乘") }
        if serviceText.contains("免费停车") || serviceText.contains("专用停车场") { feats.append("贵宾停车") }
        if serviceText.contains("淋浴") { feats.append("淋浴") }
        if let limit = firstMatch(in: serviceText, pattern: #"(?:不超过|免费使用|时限为|提供)\s*(\d+)\s*(?:个)?小时"#),
           let h = firstCapture(in: limit, pattern: #"(\d+)"#) {
            feats.append("限时 \(h) 小时")
        }
        return feats
    }

    private static func summarizeUsageRule(_ usageText: String) -> String? {
        guard !usageText.isEmpty else { return nil }
        var parts: [String] = []
        if usageText.contains("无需预约") {
            parts.append("无需预约")
        } else if let lead = firstMatch(in: usageText, pattern: #"提前\s*\d+(?:-\d+)?\s*(?:小时|日|天)[^。；，,]*(?:预约|致电)[^。；，,]*"#) {
            parts.append(lead)
        } else if let phone = firstMatch(in: usageText, pattern: #"400\d{7}"#) {
            parts.append("需致电 \(phone) 预约")
        }
        if usageText.contains("券码") || usageText.contains("二维码") || usageText.contains("礼券") {
            parts.append("小程序/掌银礼券核验")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }

    // MARK: - Prose Line Extractors (Offline Fallback)

    private static func parseTransferProseLines(_ text: String) -> [TravelTransferDraft] {
        var results: [TravelTransferDraft] = []
        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 4 else { continue }

            // Pattern: "上海：浦东机场、虹桥机场（支持徐汇、静安、浦东新区，不含崇明、金山，限65公里）"
            // or "上海 | 浦东国际机场 | 徐汇、静安 | 不含崇明"
            let parts = line
                .replacingOccurrences(of: "：", with: ":")
                .split(separator: ":", maxSplits: 1)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

            let cityCandidate: String
            let body: String
            if parts.count == 2, parts[0].count <= 10 {
                cityCandidate = parts[0].replacingOccurrences(of: #"^[\d\.\-\•\*\s]+"#, with: "", options: .regularExpression)
                body = parts[1]
            } else {
                // Check if line begins with a known airport city
                if let matchedAirport = TravelLocationCatalog.airports.first(where: { line.hasPrefix($0.city) }) {
                    cityCandidate = matchedAirport.city
                    body = String(line.dropFirst(matchedAirport.city.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ：:|-，,"))
                } else {
                    continue
                }
            }

            let stations = extractStationsFromProse(body, city: cityCandidate)
            guard !stations.isEmpty else { continue }
            let (supported, excluded) = extractAreasFromProse(body)
            let km = extractDistanceKm(from: body)
            for station in stations {
                results.append(TravelTransferDraft(
                    city: cityCandidate,
                    stationName: station,
                    supportedAreas: supported,
                    excludedAreas: excluded,
                    distanceLimitKm: km,
                    notes: supported.isEmpty ? body : nil
                ))
            }
        }
        return results
    }

    private static func parseLoungeProseLines(_ text: String) -> [TravelLoungeDraft] {
        var results: [TravelLoungeDraft] = []
        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 6 else { continue }
            guard line.contains("贵宾") || line.contains("休息室") || line.contains("头等舱") || line.contains("VIP") || line.contains("Lounge") else {
                continue
            }
            let matchedAirport = TravelLocationCatalog.airports.first(where: { airport in
                line.contains(airport.city) || airport.aliases.contains(where: { line.localizedCaseInsensitiveContains($0) }) || line.contains(airport.code)
            })
            guard let airport = matchedAirport else { continue }
            let terminal = extractTerminal(from: line)
            let stationName = airport.aliases.first(where: { line.contains($0) }) ?? "\(airport.city)机场"
            results.append(TravelLoungeDraft(
                countryRegion: airport.countryRegion,
                city: airport.city,
                stationName: stationName,
                stationCode: airport.code,
                terminal: terminal,
                loungeName: line,
                securityArea: parseSecurityArea(line),
                domesticOrInternational: inferDomesticIntl(from: line)
            ))
        }
        return results
    }

    // MARK: - Heuristic General Rule Extraction

    static func extractRulesHeuristically(from text: String) -> TravelProgramRules {
        var bookingLeadTime: String?
        if let m = firstMatch(in: text, pattern: #"提前\s*(\d+(?:\.\d+)?)\s*(小时|天|h|H)(?:预约|预订)?"#) {
            bookingLeadTime = m
        }

        var cancellationPolicy: String?
        if let m = firstMatch(in: text, pattern: #"(?:用车前|提前)\s*\d+\s*(?:小时|分钟)[^。\n；;]*取消[^。\n；;]*"#) {
            cancellationPolicy = m
        }

        var guestPolicy: String?
        if let m = firstMatch(in: text, pattern: #"(?:可免费(?:携伴|带人)|免费携伴|携伴)[^。\n；;]{1,24}"#) {
            guestPolicy = m
        }

        var vehicleTypes: [String] = []
        for vt in ["舒适型", "商务型", "豪华型", "七座商务", "7座商务", "经济型", "尊享型"] {
            if text.contains(vt) { vehicleTypes.append(vt) }
        }

        let distanceKm = extractDistanceKm(from: text)

        var freeWaitMinutes: Int?
        if let m = firstCapture(in: text, pattern: #"免费等候\s*(\d+)\s*分钟"#), let mins = Int(m) {
            freeWaitMinutes = mins
        }

        var overageFee: String?
        if let m = firstMatch(in: text, pattern: #"超(?:里程|公里|出)[^。\n；;]{0,20}(?:\d+\s*元|¥\s*\d+)[^。\n；;]{0,10}"#) {
            overageFee = m
        }

        var pointsCost: String?
        if let m = firstMatch(in: text, pattern: #"(?:每次|每趟|单次)[^。\n；;]{0,10}(?:扣|消耗)[^。\n；;]{1,16}"#) {
            pointsCost = m
        }

        return TravelProgramRules(
            bookingLeadTime: bookingLeadTime,
            cancellationPolicy: cancellationPolicy,
            guestPolicy: guestPolicy,
            vehicleTypes: vehicleTypes,
            defaultDistanceLimitKm: distanceKm,
            freeWaitMinutes: freeWaitMinutes,
            overageFee: overageFee,
            pointsCostNote: pointsCost
        )
    }

    // MARK: - Lounge Collision Disambiguation & Deterministic/AI Merge

    static func disambiguateCollidingLounges(_ lounges: [TravelLoungeDraft]) -> [TravelLoungeDraft] {
        guard lounges.count >= 2 else { return lounges }
        var result = lounges

        var indicesByKey: [String: [Int]] = [:]
        for (idx, lounge) in result.enumerated() {
            let key = TravelLoungeEntryRecord.makeDedupKey(
                city: lounge.city,
                stationName: lounge.stationName,
                terminal: lounge.terminal,
                loungeName: lounge.loungeName
            )
            indicesByKey[key, default: []].append(idx)
        }

        var usedKeys = Set(indicesByKey.keys)

        for (_, indices) in indicesByKey where indices.count >= 2 {
            let distinctDetails = Set(indices.compactMap {
                result[$0].locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty })
            // Leave literal duplicates (same or empty locationDetail) untouched so repository dedup still collapses them.
            guard distinctDetails.count >= 2 else { continue }

            let details = indices.map { result[$0].locationDetail ?? "" }
            let commonPrefix = adjustedCommonPrefix(of: details)

            var usedNamesInGroup = Set<String>()
            for (position, idx) in indices.enumerated() {
                let original = result[idx]
                let detail = original.locationDetail ?? ""
                let rawSuffix: String
                if !commonPrefix.isEmpty, detail.hasPrefix(commonPrefix) {
                    rawSuffix = String(detail.dropFirst(commonPrefix.count))
                } else {
                    rawSuffix = detail
                }
                let trimmedSuffix = rawSuffix.trimmingCharacters(in: CharacterSet(charactersIn: " \t，,、。；;：:·-（）()"))
                let conciseSuffix: String
                if !trimmedSuffix.isEmpty {
                    conciseSuffix = trimmedSuffix.count > 24 ? String(trimmedSuffix.prefix(24)) + "…" : trimmedSuffix
                } else if !detail.isEmpty {
                    conciseSuffix = detail.count > 24 ? "…" + String(detail.suffix(24)) : detail
                } else {
                    conciseSuffix = "\(position + 1)"
                }

                var candidateName: String
                if original.loungeName.hasSuffix("…") {
                    if let sepRange = original.loungeName.range(of: " · ") {
                        let prefixHead = String(original.loungeName[..<sepRange.lowerBound])
                        candidateName = "\(prefixHead) · \(conciseSuffix)"
                    } else if let terminal = original.terminal, !terminal.isEmpty {
                        candidateName = "\(terminal) · \(conciseSuffix)"
                    } else {
                        candidateName = conciseSuffix
                    }
                } else {
                    candidateName = "\(original.loungeName)（\(conciseSuffix)）"
                }

                var candidateKey = TravelLoungeEntryRecord.makeDedupKey(
                    city: original.city,
                    stationName: original.stationName,
                    terminal: original.terminal,
                    loungeName: candidateName
                )
                if usedNamesInGroup.contains(candidateName.lowercased()) || usedKeys.contains(candidateKey) {
                    // Try trailing portion of locationDetail when differing characters appear past char 24 of suffix.
                    let tailSlice = detail.count > 24 ? "…" + String(detail.suffix(24)) : detail
                    if !tailSlice.isEmpty && tailSlice != conciseSuffix {
                        let tailCandidate = original.loungeName.hasSuffix("…")
                            ? (original.terminal.map { "\($0) · \(tailSlice)" } ?? tailSlice)
                            : "\(original.loungeName)（\(tailSlice)）"
                        let tailKey = TravelLoungeEntryRecord.makeDedupKey(
                            city: original.city,
                            stationName: original.stationName,
                            terminal: original.terminal,
                            loungeName: tailCandidate
                        )
                        if !usedNamesInGroup.contains(tailCandidate.lowercased()) && !usedKeys.contains(tailKey) {
                            candidateName = tailCandidate
                            candidateKey = tailKey
                        }
                    }
                }
                var ordinal = 2
                let baseCandidate = candidateName
                while usedNamesInGroup.contains(candidateName.lowercased()) || usedKeys.contains(candidateKey) {
                    candidateName = "\(baseCandidate)（\(ordinal)）"
                    candidateKey = TravelLoungeEntryRecord.makeDedupKey(
                        city: original.city,
                        stationName: original.stationName,
                        terminal: original.terminal,
                        loungeName: candidateName
                    )
                    ordinal += 1
                }

                usedNamesInGroup.insert(candidateName.lowercased())
                usedKeys.insert(candidateKey)
                result[idx].loungeName = candidateName
            }
        }
        return result
    }

    private static func adjustedCommonPrefix(of strings: [String]) -> String {
        let nonEmpty = strings.filter { !$0.isEmpty }
        guard var prefix = nonEmpty.first, nonEmpty.count >= 2 else { return "" }
        for s in nonEmpty.dropFirst() {
            prefix = String(zip(prefix, s).prefix(while: { $0 == $1 }).map(\.0))
            if prefix.isEmpty { return "" }
        }
        // Avoid splitting mid-number or mid-ASCII-word (e.g. "12号" vs "15号" -> keep "12号"/"15号" intact)
        while let last = prefix.last, last.isASCII && (last.isNumber || last.isLetter) {
            prefix.removeLast()
        }
        return prefix
    }

    private static func mergeTransferDrafts(
        ai: [TravelTransferDraft],
        deterministic: [TravelTransferDraft]
    ) -> [TravelTransferDraft] {
        var merged = ai
        for det in deterministic {
            if let matchIdx = merged.firstIndex(where: { transfersMatch($0, det) }) {
                let existing = merged[matchIdx]
                merged[matchIdx] = TravelTransferDraft(
                    id: existing.id,
                    countryRegion: existing.countryRegion == "中国内地" ? det.countryRegion : existing.countryRegion,
                    city: existing.city.isEmpty ? det.city : existing.city,
                    stationName: existing.stationName.isEmpty ? det.stationName : existing.stationName,
                    stationCode: existing.stationCode ?? det.stationCode,
                    stationKind: existing.stationKind,
                    supportedAreas: existing.supportedAreas.isEmpty ? det.supportedAreas : existing.supportedAreas,
                    excludedAreas: existing.excludedAreas.isEmpty ? det.excludedAreas : existing.excludedAreas,
                    distanceLimitKm: existing.distanceLimitKm ?? det.distanceLimitKm,
                    vehicleTypes: existing.vehicleTypes.isEmpty ? det.vehicleTypes : existing.vehicleTypes,
                    bookingLeadTime: existing.bookingLeadTime ?? det.bookingLeadTime,
                    surchargeNote: existing.surchargeNote ?? det.surchargeNote,
                    notes: existing.notes ?? det.notes
                )
            } else {
                merged.append(det)
            }
        }
        return merged
    }

    private static func transfersMatch(_ lhs: TravelTransferDraft, _ rhs: TravelTransferDraft) -> Bool {
        if TravelTransferEntryRecord.makeDedupKey(city: lhs.city, stationName: lhs.stationName)
            == TravelTransferEntryRecord.makeDedupKey(city: rhs.city, stationName: rhs.stationName) {
            return true
        }
        if let lc = lhs.stationCode, let rc = rhs.stationCode, !lc.isEmpty, lc == rc, lhs.city == rhs.city {
            return true
        }
        return false
    }

    private static func mergeLoungeDrafts(
        ai: [TravelLoungeDraft],
        deterministic: [TravelLoungeDraft]
    ) -> [TravelLoungeDraft] {
        var merged = ai
        for det in deterministic {
            if let matchIdx = merged.firstIndex(where: { loungesMatch($0, det) }) {
                let existing = merged[matchIdx]
                merged[matchIdx] = TravelLoungeDraft(
                    id: existing.id,
                    countryRegion: existing.countryRegion == "中国内地" ? det.countryRegion : existing.countryRegion,
                    city: existing.city.isEmpty ? det.city : existing.city,
                    stationName: existing.stationName.isEmpty ? det.stationName : existing.stationName,
                    stationCode: existing.stationCode ?? det.stationCode,
                    stationKind: existing.stationKind,
                    terminal: existing.terminal ?? det.terminal,
                    loungeName: existing.loungeName.isEmpty ? det.loungeName : existing.loungeName,
                    locationDetail: existing.locationDetail ?? det.locationDetail,
                    securityArea: existing.securityArea == .unknown ? det.securityArea : existing.securityArea,
                    domesticOrInternational: existing.domesticOrInternational ?? det.domesticOrInternational,
                    openHours: existing.openHours ?? det.openHours,
                    features: existing.features.isEmpty ? det.features : existing.features,
                    guestRule: existing.guestRule ?? det.guestRule,
                    notes: existing.notes ?? det.notes
                )
            } else {
                merged.append(det)
            }
        }
        return merged
    }

    private static func loungesMatch(_ lhs: TravelLoungeDraft, _ rhs: TravelLoungeDraft) -> Bool {
        if TravelLoungeEntryRecord.makeDedupKey(
            city: lhs.city, stationName: lhs.stationName, terminal: lhs.terminal, loungeName: lhs.loungeName
        ) == TravelLoungeEntryRecord.makeDedupKey(
            city: rhs.city, stationName: rhs.stationName, terminal: rhs.terminal, loungeName: rhs.loungeName
        ) {
            return true
        }
        let sameStation = (lhs.stationCode != nil && lhs.stationCode == rhs.stationCode)
            || (lhs.city == rhs.city && lhs.stationName == rhs.stationName)
        guard sameStation else { return false }
        let terminalCompatible = lhs.terminal == nil || rhs.terminal == nil || lhs.terminal == rhs.terminal
        guard terminalCompatible else { return false }
        let ln = lhs.loungeName.lowercased()
        let rn = rhs.loungeName.lowercased()
        return ln.contains(rn) || rn.contains(ln)
    }

    private static func deduplicateStrings(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }

    // MARK: - Column Scoring & Header Matching

    private static func isPlausibleHeaderCell(_ cell: String) -> Bool {
        let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24 else { return false }
        if trimmed.contains("。") || trimmed.contains("！") || trimmed.contains("？") {
            return false
        }
        // Reject prose "label: value" fragments like "预约须知: 提前6小时"
        if let colonIdx = trimmed.firstIndex(where: { $0 == ":" || $0 == "：" }) {
            let after = trimmed[trimmed.index(after: colonIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !after.isEmpty {
                return false
            }
        }
        // Reject numeric rule phrases like "提前6小时" or "免费65公里"
        if firstMatch(in: trimmed, pattern: #"\d+\s*(?:小时|分钟|天|公里|km|KM|元|¥|次|点|人)"#) != nil {
            return false
        }
        return true
    }

    private static func scoreHeaderRow(_ row: [String], kind: TravelBenefitKind) -> Int {
        let keywords: [String] = kind == .lounge
            ? ["城市", "机场", "高铁", "站点", "航站楼", "贵宾", "休息室", "安检", "营业", "位置", "city", "airport", "lounge", "terminal"]
            : ["城市", "机场", "站点", "支持区域", "覆盖", "服务范围", "不含", "公里", "里程", "车型", "预约", "city", "airport", "area"]
        var hits = 0
        for cell in row {
            guard isPlausibleHeaderCell(cell) else { continue }
            let lower = cell.lowercased()
            if keywords.contains(where: { lower.contains($0) }) {
                hits += 1
            }
        }
        return hits
    }

    private static func resolveColumnMap(headers: [String], kind: TravelBenefitKind) -> [String: Int] {
        var map: [String: Int] = [:]
        guard !headers.isEmpty else {
            if kind == .lounge {
                return ["city": 0, "station": 1, "terminal": 2, "lounge": 3, "location": 4, "hours": 5]
            } else {
                return ["city": 0, "station": 1, "supported": 2, "excluded": 3, "distance": 4, "notes": 5]
            }
        }

        for (idx, raw) in headers.enumerated() {
            let h = raw.lowercased().replacingOccurrences(of: " ", with: "")
            if map["country"] == nil && (h.contains("国家") || h.contains("境内") || h.contains("country")) {
                map["country"] = idx
            } else if map["code"] == nil && (h.contains("三字码") || h.contains("iata") || h.contains("机场代码") || h.contains("城市代码")) {
                map["code"] = idx
            } else if map["city"] == nil && (h.contains("城市") || h == "地区" || h.contains("city")) && !h.contains("不含") && !h.contains("除外") {
                map["city"] = idx
            } else if map["station"] == nil && (h.contains("机场") || h.contains("高铁") || h.contains("车站") || h.contains("站点") || h.contains("airport") || h.contains("station")) {
                map["station"] = idx
            } else if kind == .lounge {
                if map["terminal"] == nil && (h.contains("航站楼") || h.contains("楼宇") || h.contains("terminal")) {
                    map["terminal"] = idx
                } else if map["location"] == nil && (h.contains("位置") || h.contains("地址") || h.contains("指引") || h.contains("location")) {
                    map["location"] = idx
                } else if map["lounge"] == nil && (h.contains("贵宾厅") || h.contains("贵宾室") || h.contains("休息室") || h.contains("厅名") || h.contains("lounge") || (h.contains("贵宾") && !h.contains("时间"))) {
                    map["lounge"] = idx
                } else if map["security"] == nil && (h.contains("安检")) {
                    map["security"] = idx
                } else if map["domestic"] == nil && (h.contains("国内") || h.contains("国际") || h.contains("航班类型")) {
                    map["domestic"] = idx
                } else if map["hours"] == nil && (h.contains("营业") || h.contains("开放") || h.contains("服务时间") || h.contains("hours")) {
                    map["hours"] = idx
                } else if map["guest"] == nil && (h.contains("携伴") || h.contains("带人")) {
                    map["guest"] = idx
                } else if map["features"] == nil && (h.contains("设施") || h.contains("服务内容") || h.contains("特色")) {
                    map["features"] = idx
                } else if map["notes"] == nil && (h.contains("备注") || h.contains("说明") || h.contains("规则")) {
                    map["notes"] = idx
                }
            } else {
                if map["excluded"] == nil && (h.contains("不含") || h.contains("不支持") || h.contains("除外") || h.contains("不覆盖") || h.contains("exclud")) {
                    map["excluded"] = idx
                } else if map["supported"] == nil && (h.contains("支持区域") || h.contains("服务范围") || h.contains("覆盖") || h.contains("接送范围") || h.contains("服务区域") || h.contains("行政区") || h.contains("区域") || h.contains("范围") || h.contains("area")) {
                    map["supported"] = idx
                } else if map["distance"] == nil && (h.contains("公里") || h.contains("里程") || h.contains("距离") || h.contains("km")) {
                    map["distance"] = idx
                } else if map["vehicles"] == nil && (h.contains("车型") || h.contains("车辆") || h.contains("vehicle")) {
                    map["vehicles"] = idx
                } else if map["lead"] == nil && (h.contains("预约") || h.contains("提前")) {
                    map["lead"] = idx
                } else if map["surcharge"] == nil && (h.contains("加价") || h.contains("超距") || h.contains("收费")) {
                    map["surcharge"] = idx
                } else if map["notes"] == nil && (h.contains("备注") || h.contains("说明") || h.contains("规则")) {
                    map["notes"] = idx
                }
            }
        }
        return map
    }

    // MARK: - Delimited Text (CSV / TSV) & Encoding Helpers

    private static func decodeText(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) {
            return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) {
            return s
        }
        return String(data: data, encoding: .utf16)
    }

    static func detectDelimiter(in text: String) -> Character? {
        let sampleLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(12)
        guard !sampleLines.isEmpty else { return nil }
        let tabCount = sampleLines.reduce(0) { $0 + $1.filter { $0 == "\t" }.count }
        let pipeCount = sampleLines.reduce(0) { $0 + $1.filter { $0 == "|" }.count }
        let commaCount = sampleLines.reduce(0) { $0 + $1.filter { $0 == "," }.count }
        if tabCount >= sampleLines.count { return "\t" }
        if pipeCount >= sampleLines.count * 2 && pipeCount > commaCount { return "|" }
        if commaCount >= sampleLines.count * 2 { return "," }
        return nil
    }

    /// Detects whether arbitrary pasted/PDF text is a genuine structured table rather than prose with commas.
    static func detectGenuineTable(
        in text: String,
        kind: TravelBenefitKind
    ) -> (delimiter: Character, rows: [[String]])? {
        let candidates: [Character] = ["\t", "|", ","]
        var bestMatch: (delimiter: Character, rows: [[String]], headerScore: Int, priority: Int)?

        for (priority, delimiter) in candidates.enumerated() {
            guard text.contains(delimiter) else { continue }
            let rawRows = parseDelimitedRows(text, delimiter: delimiter)
            let nonEmpty = rawRows
                .map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
                .filter { $0.contains(where: { !$0.isEmpty }) }
            guard nonEmpty.count >= 2 else { continue }

            // Criterion A: Recognized header row (bestScore >= 2) with at least one location column and data rows.
            let (headerIdx, bestScore) = locateHeaderRow(in: nonEmpty, kind: kind)
            if bestScore >= 2 {
                let headerRow = nonEmpty[headerIdx]
                let dataRows = Array(nonEmpty.dropFirst(headerIdx + 1))
                let colMap = resolveColumnMap(headers: headerRow, kind: kind)
                let hasLocationColumn = colMap["city"] != nil || colMap["station"] != nil
                let hasStructuredData = dataRows.contains(where: { $0.count >= 2 })
                if headerRow.count >= 3 && hasLocationColumn && hasStructuredData {
                    let candidate = (delimiter: delimiter, rows: rawRows, headerScore: bestScore, priority: priority)
                    if bestMatch == nil || candidate.headerScore > bestMatch!.headerScore {
                        bestMatch = candidate
                    }
                    continue
                }
            }

            // Criterion B: Headerless multi-row table with consistent delimiter counts and short non-prose cells.
            let wideRows = nonEmpty.filter { $0.count >= 3 }
            guard wideRows.count >= 2, wideRows.count * 2 >= nonEmpty.count else { continue }

            let colCounts = wideRows.map(\.count)
            var freq: [Int: Int] = [:]
            for c in colCounts { freq[c, default: 0] += 1 }
            guard let modeCols = freq.max(by: { $0.value < $1.value })?.key else { continue }
            let consistentCount = colCounts.filter { abs($0 - modeCols) <= 1 }.count
            guard consistentCount * 4 >= wideRows.count * 3 else { continue }

            let looksLikeProse = wideRows.contains { row in
                let col0 = row[0]
                let col1 = row[1]
                if col0.count > 18 || col1.count > 36 { return true }
                let prosePunct = CharacterSet(charactersIn: ":：。！？")
                if col0.rangeOfCharacter(from: prosePunct) != nil { return true }
                if col1.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？")) != nil { return true }
                if row.contains(where: { $0.contains("。") }) { return true }
                return false
            }
            if looksLikeProse { continue }

            let totalCells = wideRows.reduce(0) { $0 + $1.count }
            let totalChars = wideRows.reduce(0) { sum, row in sum + row.reduce(0) { $0 + $1.count } }
            guard totalCells > 0, (totalChars / totalCells) <= 30 else { continue }

            if delimiter == "," {
                // For headerless comma-separated lines, require real travel location signals in col 0 / col 1
                // so natural-language comma lists never get misclassified as CSV.
                let hasTravelSignal = wideRows.contains { row in
                    let c0 = TravelLocationCatalog.normalizeCity(row[0], stationName: row[1])
                    let c1 = row[1].lowercased()
                    let isKnownCity = TravelLocationCatalog.airports.contains(where: { $0.city == c0 })
                    let isStation = c1.contains("机场") || c1.contains("高铁") || c1.hasSuffix("站") || c1.contains("airport") || c1.contains("station")
                    return isKnownCity || isStation
                }
                guard hasTravelSignal else { continue }
            }

            let candidate = (delimiter: delimiter, rows: rawRows, headerScore: 0, priority: priority)
            if bestMatch == nil {
                bestMatch = candidate
            }
        }

        return bestMatch.map { ($0.delimiter, $0.rows) }
    }

    static func parseDelimitedRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pendingChar: Character?

        func nextChar() -> Character? {
            if let p = pendingChar {
                pendingChar = nil
                return p
            }
            return iterator.next()
        }

        while let ch = nextChar() {
            if inQuotes {
                if ch == "\"" {
                    if let next = nextChar() {
                        if next == "\"" {
                            currentField.append("\"")
                        } else {
                            inQuotes = false
                            pendingChar = next
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" || ch == "\r\n" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else if ch == "\r" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        if delimiter == "|" {
            return rows.map { row in
                var trimmed = row
                if trimmed.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { trimmed.removeFirst() }
                if trimmed.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { trimmed.removeLast() }
                return trimmed
            }.filter { row in
                !row.allSatisfy { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-: ")).isEmpty }
            }
        }
        return rows
    }

    // MARK: - Vision OCR (Native Offline macOS)

    private static func recognizeTextLines(from imageData: Data) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: imageData, options: [:])
        do {
            try handler.perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        } catch {
            return []
        }
    }

    // MARK: - Field Parsing Helpers

    private static func cell(_ row: [String], _ index: Int?) -> String? {
        guard let index, index >= 0, index < row.count else { return nil }
        let v = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func parseSecurityArea(_ text: String) -> TravelLoungeArea {
        if text.contains("安检后") || text.contains("安检内") || text.contains("隔离区内") || text.contains("禁区内") || text.contains("边检后") || text.lowercased().contains("airside") {
            return .airside
        }
        if text.contains("安检前") || text.contains("安检外") || text.contains("隔离区外") || text.lowercased().contains("landside") {
            return .landside
        }
        return .unknown
    }

    private static func inferDomesticIntl(from text: String) -> String? {
        // Strip "国际机场" / "国际航站楼" so an airport's proper name never falsely marks a domestic lounge as international.
        let cleaned = text
            .replacingOccurrences(of: "国际机场", with: "机场")
            .replacingOccurrences(of: "国际航空", with: "航空")
        let hasDom = cleaned.contains("国内")
        let hasIntl = cleaned.contains("国际") || cleaned.contains("港澳台") || cleaned.contains("边检") || cleaned.contains("边防")
        if hasDom && hasIntl { return "国内/国际" }
        if hasIntl { return "国际/港澳台" }
        if hasDom { return "国内" }
        return nil
    }

    private static func extractTerminal(from text: String) -> String? {
        firstMatch(in: text, pattern: #"(?:T[1-5](?:-[A-Z])?|[1-5]号航站楼|卫星厅|S[12])"#)
    }

    private static func splitTokens(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: "、，,/;；|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func splitStations(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return trimmed
            .components(separatedBy: CharacterSet(charactersIn: "、，,/;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func splitAreaTokens(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let cleaned = raw
            .replacingOccurrences(of: "不含：", with: "")
            .replacingOccurrences(of: "不含:", with: "")
            .replacingOccurrences(of: "不含", with: "")
            .replacingOccurrences(of: "不支持：", with: "")
            .replacingOccurrences(of: "不支持", with: "")
            .replacingOccurrences(of: "除外", with: "")
        return cleaned
            .components(separatedBy: CharacterSet(charactersIn: "、，,/;；"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t（）()。")) }
            .filter { !$0.isEmpty }
    }

    private static func parseAreasWithInlineExclusion(_ raw: String?) -> (supported: [String], excluded: [String]) {
        guard let raw, !raw.isEmpty else { return ([], []) }
        let markers = ["不含：", "不含:", "不含", "不支持：", "不支持:", "不支持", "除外：", "除外:"]
        for marker in markers {
            if let range = raw.range(of: marker) {
                let left = String(raw[..<range.lowerBound])
                let right = String(raw[range.upperBound...])
                return (splitAreaTokens(left), splitAreaTokens(right))
            }
        }
        return (splitAreaTokens(raw), [])
    }

    private static func extractStationsFromProse(_ body: String, city: String) -> [String] {
        var found: [String] = []
        let pattern = #"[\p{Han}A-Za-z0-9]{1,12}(?:国际机场|机场|高铁站|火车站|南站|东站|西站|北站|虹桥站)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let matches = regex.matches(in: body, range: NSRange(body.startIndex..., in: body))
            for m in matches {
                if let range = Range(m.range, in: body) {
                    let s = String(body[range])
                    if !found.contains(s) { found.append(s) }
                }
            }
        }
        if found.isEmpty {
            for airport in TravelLocationCatalog.airports where airport.city == city {
                if body.contains(airport.code) || airport.aliases.contains(where: { body.contains($0) }) {
                    found.append(airport.aliases.first ?? "\(city)机场")
                }
            }
        }
        return found
    }

    private static func extractAreasFromProse(_ body: String) -> (supported: [String], excluded: [String]) {
        if let match = firstCapture(in: body, pattern: #"(?:支持(?:区域|范围)?|覆盖(?:区域|范围)?|服务范围)[：:]?\s*([^。\n]+)"#) {
            return parseAreasWithInlineExclusion(match)
        }
        if let paren = firstCapture(in: body, pattern: #"[（(]([^）)]+)[）)]"#) {
            return parseAreasWithInlineExclusion(paren)
        }
        return ([], [])
    }

    private static func extractDistanceKm(from text: String) -> Int? {
        if let numStr = firstCapture(in: text, pattern: #"(?:上限|限|≤|<=|不超过|以内|免费)?\s*(\d{2,3})\s*(?:公里|km|KM|千米)"#),
           let v = Int(numStr), v >= 10, v <= 500 {
            return v
        }
        return nil
    }

    private static func extractFirstInt(from text: String?) -> Int? {
        guard let text, let s = firstCapture(in: text, pattern: #"(\d+)"#) else { return nil }
        return Int(s)
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Pure-Swift Zero-Dependency XLSX Reader (ZIP + Compression + XMLParser)

enum XLSXSimpleReader {
    struct Sheet {
        let name: String
        let rows: [[String]]
    }

    enum ReaderError: LocalizedError {
        case invalidArchive
        case decompressionFailed

        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "不是有效的 .xlsx 文件"
            case .decompressionFailed: return "解压工作表数据失败"
            }
        }
    }

    static func readSheets(from url: URL) throws -> [Sheet] {
        let data = try Data(contentsOf: url)
        let entries = try unzipEntries(from: data)
        let sharedStrings = entries["xl/sharedStrings.xml"].map(parseSharedStrings) ?? []
        let sheetPaths = entries.keys
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !sheetPaths.isEmpty else { throw ReaderError.invalidArchive }
        return sheetPaths.compactMap { path in
            guard let xmlData = entries[path] else { return nil }
            let rows = parseWorksheet(xmlData, sharedStrings: sharedStrings)
            return Sheet(name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, rows: rows)
        }
    }

    private static func unzipEntries(from data: Data) throws -> [String: Data] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 22 else { throw ReaderError.invalidArchive }

        // Locate End of Central Directory (EOCD) signature 0x06054b50
        let minOffset = max(0, count - 65_557)
        var eocdOffset: Int?
        var pos = count - 22
        while pos >= minOffset {
            if bytes[pos] == 0x50 && bytes[pos + 1] == 0x4B && bytes[pos + 2] == 0x05 && bytes[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else { throw ReaderError.invalidArchive }

        let totalEntries = Int(readUInt16(bytes, eocd + 10))
        let cdOffset = Int(readUInt32(bytes, eocd + 16))
        guard cdOffset >= 0, cdOffset < count else { throw ReaderError.invalidArchive }

        var result: [String: Data] = [:]
        var cursor = cdOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= count,
                  bytes[cursor] == 0x50 && bytes[cursor + 1] == 0x4B && bytes[cursor + 2] == 0x01 && bytes[cursor + 3] == 0x02 else {
                break
            }
            let compressionMethod = readUInt16(bytes, cursor + 10)
            let compressedSize = Int(readUInt32(bytes, cursor + 20))
            let uncompressedSize = Int(readUInt32(bytes, cursor + 24))
            let nameLen = Int(readUInt16(bytes, cursor + 28))
            let extraLen = Int(readUInt16(bytes, cursor + 30))
            let commentLen = Int(readUInt16(bytes, cursor + 32))
            let localHeaderOffset = Int(readUInt32(bytes, cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= count else { break }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen

            guard name == "xl/sharedStrings.xml" || (name.hasPrefix("xl/worksheets/sheet") && name.hasSuffix(".xml")) else {
                continue
            }
            guard localHeaderOffset + 30 <= count,
                  bytes[localHeaderOffset] == 0x50 && bytes[localHeaderOffset + 1] == 0x4B && bytes[localHeaderOffset + 2] == 0x03 && bytes[localHeaderOffset + 3] == 0x04 else {
                continue
            }
            let localNameLen = Int(readUInt16(bytes, localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= count else { continue }

            let payload = Data(bytes[dataStart..<dataEnd])
            if compressionMethod == 0 {
                result[name] = payload
            } else if compressionMethod == 8 {
                result[name] = try inflateRawDeflate(payload, expectedSize: max(uncompressedSize, 4096))
            }
        }
        return result
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        var capacity = max(expectedSize + 1024, compressed.count * 4)
        for _ in 0..<5 {
            var dst = [UInt8](repeating: 0, count: capacity)
            let decodedSize: Int = compressed.withUnsafeBytes { srcBuf in
                guard let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(&dst, capacity, srcPtr, compressed.count, nil, COMPRESSION_ZLIB)
            }
            if decodedSize > 0 && decodedSize < capacity {
                return Data(dst.prefix(decodedSize))
            }
            capacity *= 2
        }
        throw ReaderError.decompressionFailed
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func parseSharedStrings(_ data: Data) -> [String] {
        final class Delegate: NSObject, XMLParserDelegate {
            var strings: [String] = []
            var inSI = false
            var inT = false
            var rubyDepth = 0
            var current = ""

            private func localName(_ elementName: String) -> String {
                if let colon = elementName.lastIndex(of: ":") {
                    return String(elementName[elementName.index(after: colon)...])
                }
                return elementName
            }

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                let name = localName(elementName)
                if name == "si" {
                    inSI = true
                    rubyDepth = 0
                    current = ""
                } else if inSI && name == "rPh" {
                    rubyDepth += 1
                } else if inSI && rubyDepth == 0 && name == "t" {
                    inT = true
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inT && rubyDepth == 0 { current.append(string) }
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                let name = localName(elementName)
                if name == "t" {
                    inT = false
                } else if name == "rPh" {
                    rubyDepth = max(0, rubyDepth - 1)
                } else if name == "si" {
                    inSI = false
                    rubyDepth = 0
                    strings.append(current)
                }
            }
        }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    private static func parseWorksheet(_ data: Data, sharedStrings: [String]) -> [[String]] {
        final class Delegate: NSObject, XMLParserDelegate {
            let sharedStrings: [String]
            var rows: [[String]] = []
            var currentCells: [Int: String] = [:]
            var currentColIndex = 0
            var currentCellType = ""
            var inV = false
            var inInlineT = false
            var rubyDepth = 0
            var buffer = ""

            init(sharedStrings: [String]) {
                self.sharedStrings = sharedStrings
            }

            private func localName(_ elementName: String) -> String {
                if let colon = elementName.lastIndex(of: ":") {
                    return String(elementName[elementName.index(after: colon)...])
                }
                return elementName
            }

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                let name = localName(elementName)
                if name == "row" {
                    currentCells = [:]
                    currentColIndex = 0
                } else if name == "c" {
                    currentCellType = attributeDict["t"] ?? ""
                    if let ref = attributeDict["r"], let col = columnIndex(from: ref) {
                        currentColIndex = col
                    }
                    rubyDepth = 0
                    buffer = ""
                } else if name == "rPh" {
                    rubyDepth += 1
                } else if name == "v" {
                    inV = true
                    buffer = ""
                } else if name == "t" && rubyDepth == 0 {
                    inInlineT = true
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inV || (inInlineT && rubyDepth == 0) { buffer.append(string) }
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                let name = localName(elementName)
                if name == "v" {
                    inV = false
                } else if name == "t" {
                    inInlineT = false
                } else if name == "rPh" {
                    rubyDepth = max(0, rubyDepth - 1)
                } else if name == "c" {
                    let value: String
                    if currentCellType == "s", let idx = Int(buffer.trimmingCharacters(in: .whitespacesAndNewlines)),
                       idx >= 0, idx < sharedStrings.count {
                        value = sharedStrings[idx]
                    } else {
                        value = buffer
                    }
                    currentCells[currentColIndex] = value
                    currentColIndex += 1
                    rubyDepth = 0
                } else if name == "row" {
                    if let maxCol = currentCells.keys.max() {
                        var line = [String](repeating: "", count: maxCol + 1)
                        for (col, val) in currentCells { line[col] = val }
                        rows.append(line)
                    }
                }
            }

            private func columnIndex(from cellRef: String) -> Int? {
                var value = 0
                var hasLetter = false
                for scalar in cellRef.unicodeScalars {
                    if scalar.value >= 65 && scalar.value <= 90 {
                        value = value * 26 + Int(scalar.value - 64)
                        hasLetter = true
                    } else if scalar.value >= 97 && scalar.value <= 122 {
                        value = value * 26 + Int(scalar.value - 96)
                        hasLetter = true
                    } else {
                        break
                    }
                }
                return hasLetter ? value - 1 : nil
            }
        }
        let delegate = Delegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rows
    }
}
