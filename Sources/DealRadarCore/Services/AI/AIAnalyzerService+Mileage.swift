import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GenerableMileageSnapshot {
    @Guide(description: "当前可用里程/积分总数（纯数字，无法确定时为 -1）")
    var availableBalance: Double

    @Guide(description: "当前已累计定级航段数（纯数字，可含 0.5 小数，无法确定时为 -1）")
    var qualifyingSegments: Double

    @Guide(description: "当前已累计定级里程/升级积分（纯数字，无法确定时为 -1）")
    var qualifyingMiles: Double

    @Guide(description: "会员等级名称，如 普卡、银卡、金卡、白金卡，未知填空")
    var tierName: String

    @Guide(description: "即将到期批次列表，每项格式严格为 'YYYY-MM-DD:数量'，例如 '2026-12-31:3200'；无到期批次时为空数组")
    var expiringBatches: [String]

    @Guide(description: "简短中文摘要，说明抓取到的余额、航段或到期信息")
    var summaryNote: String
}
#endif

struct CloudMileageSnapshotPayload: Decodable {
    let availableBalance: Double?
    let qualifyingSegments: Double?
    let qualifyingMiles: Double?
    let tierName: String?
    let expiringBatches: [String]?
    let summaryNote: String?
}

extension AIAnalyzerService {

    /// Merges AI-extracted mileage fields into a deterministic snapshot without overwriting
    /// already-verified deterministic values or accepting out-of-range hallucinated numbers.
    static func mergeMileageSnapshot(
        deterministic: ParsedMileageSnapshot,
        availableBalance: Double?,
        qualifyingSegments: Double? = nil,
        qualifyingMiles: Double? = nil,
        tierName: String?,
        expiringBatches: [String],
        summaryNote: String?
    ) -> ParsedMileageSnapshot {
        var merged = deterministic
        if merged.availableBalance == nil,
           let balance = availableBalance,
           balance.isFinite, balance >= 0, balance <= 100_000_000 {
            merged.availableBalance = balance
        }
        if merged.qualifyingSegments == nil,
           let segments = qualifyingSegments,
           segments.isFinite, segments >= 0, segments <= 5000 {
            merged.qualifyingSegments = segments
        }
        if merged.qualifyingMiles == nil,
           let qMiles = qualifyingMiles,
           qMiles.isFinite, qMiles >= 0, qMiles <= 100_000_000 {
            merged.qualifyingMiles = qMiles
        }
        if (merged.tierName ?? "").isEmpty,
           let tier = tierName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tier.isEmpty {
            merged.tierName = tier
        }
        if merged.expiringBatches.isEmpty {
            var parsedBatches: [ParsedMileageExpiryBatch] = []
            for item in expiringBatches {
                let parts = item.replacingOccurrences(of: "：", with: ":").split(separator: ":", maxSplits: 1)
                guard parts.count == 2,
                      let date = AirlineMileageSMSExtractor.parseExpiryDate(String(parts[0])),
                      let miles = Double(String(parts[1]).replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)),
                      miles.isFinite, miles > 0, miles <= 100_000_000 else { continue }
                parsedBatches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "AI 识别到期批次"))
            }
            merged.expiringBatches = parsedBatches
        }
        if merged.summaryNote.isEmpty,
           let note = summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines),
           !note.isEmpty {
            merged.summaryNote = note
        }
        return merged
    }

    /// Parses an airline mileage screenshot, pasted text, or WebView captured page text + intercepted JSON
    /// into a `ParsedMileageSnapshot`. Uses fast deterministic JSON/regex parsing first and invokes
    /// Vision OCR + the configured AI engine (Cloud/LAN/oMLX API or on-device Apple Intelligence) as fallback
    /// for messy screenshots or unfamiliar layouts.
    public func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String] = [],
        imageURLs: [URL] = [],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        var ocrText = ""
        if !imageURLs.isEmpty {
            var chunks: [String] = []
            for url in imageURLs {
                if let recognized = await VisionOCRService.recognizeText(from: url), !recognized.isEmpty {
                    chunks.append(recognized)
                }
            }
            ocrText = chunks.joined(separator: "\n")
        }

        let combinedText = [text, ocrText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        // 1. Fast deterministic parse on JSON + visible text/OCR.
        let deterministic = AirlineMileageSMSExtractor.parseTextSnapshot(
            combinedText,
            interceptedJSONBlobs: interceptedJSONBlobs,
            defaultIssuer: account.issuerName
        )

        // If deterministic parser already recovered BOTH balance and (if applicable) expiry batches, return immediately.
        if deterministic.availableBalance != nil && (!deterministic.expiringBatches.isEmpty || (combinedText.count < 40 && imageURLs.isEmpty)) {
            return deterministic
        }

        // 2. Fallback to the active AI engine to parse unstructured OCR/DOM text (and screenshots for VLMs).
        var activeMode = settings.aiEngineMode
        if activeMode == .cloudAPI && !imageURLs.isEmpty && settings.cloudVisionStrategy == .routeImagesToLocalAI {
            if checkAppleAIAvailability().isAvailable {
                activeMode = .appleOnDevice
            }
        }

        if activeMode == .cloudAPI {
            guard !combinedText.isEmpty || !imageURLs.isEmpty else { return deterministic }
            let apiKey = Self.resolveCloudAPIKey(for: settings)
            let canCallCloud = !apiKey.isEmpty || (settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint)
            guard canCallCloud else { return deterministic }

            let truncated = Self.truncateOCRText(combinedText, maxChars: 6000)
            let systemPrompt = """
            你是精准的航司里程账单解析器，严禁编造原文或截图中未出现的数字或日期。
            严格只返回合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明：
            {"availableBalance": 数字或null, "qualifyingSegments": 数字或null, "qualifyingMiles": 数字或null, "tierName": "等级或空字符串", "expiringBatches": ["YYYY-MM-DD:数量"], "summaryNote": "简短中文摘要"}
            字段规范：
            - availableBalance：当前可用总里程/积分（纯数字，严禁把卡号、年份、定级航段当成可用余额；无法确定填 null）。
            - qualifyingSegments：当前已累计定级航段数（纯数字，可含小数如 8.5；严禁把目标升级航段当成已完成航段；无法确定填 null）。
            - qualifyingMiles：当前已累计定级里程/升级积分/会籍积分（纯数字，无法确定填 null）。
            - tierName：会员等级（如 普卡/银卡/金卡/白金卡，未知填空字符串）。
            - expiringBatches：即将过期的里程批次，每条严格输出 'YYYY-MM-DD:数量'（若只写了年月如 2026年12月，输出当月最后一天如 '2026-12-31:数量'）；无到期批次为空数组。
            - summaryNote：一句简洁简体中文摘要。
            """
            let bodyText = truncated.isEmpty
                ? "请直接读取截图中的可用里程余额、定级航段、会员等级与即将到期里程批次。"
                : "原文 / OCR 识别文字：\n\(truncated)"
            let userPrompt = """
            目标航司：\(account.issuerName)（\(account.programName)，单位：\(account.unitLabel)）。
            \(bodyText)
            """
            do {
                let raw = try await invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: userPrompt,
                    imageURLs: imageURLs,
                    maxTokens: 384,
                    schemaName: "mileage_snapshot",
                    jsonSchema: CloudJSONSchemaSpec.mileageSnapshot()
                )
                let payload = try decodeJSONWithQuoteRepair(CloudMileageSnapshotPayload.self, from: raw)
                return Self.mergeMileageSnapshot(
                    deterministic: deterministic,
                    availableBalance: payload.availableBalance,
                    qualifyingSegments: payload.qualifyingSegments,
                    qualifyingMiles: payload.qualifyingMiles,
                    tierName: payload.tierName,
                    expiringBatches: payload.expiringBatches ?? [],
                    summaryNote: payload.summaryNote
                )
            } catch {
                return deterministic
            }
        }

        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *),
           !combinedText.isEmpty,
           checkAppleAIAvailability().isAvailable {
            let truncated = Self.truncateOCRText(combinedText, maxChars: 2400)
            let prompt = """
            你正在解析航司常旅客里程页面或App截图的文本。
            目标航司：\(account.issuerName)（\(account.programName)，单位：\(account.unitLabel)）。
            请只提取原文中明确出现的：
            1) 当前可用总里程/积分（纯数字，不要把卡号、年份、定级航段当成可用余额；不确定填 -1）
            2) 当前已累计定级航段数（纯数字，可含小数；不确定填 -1）
            3) 当前已累计定级里程/升级积分（纯数字；不确定填 -1）
            4) 会员等级（如 普卡/银卡/金卡/白金卡）
            5) 即将过期的里程批次，每条严格输出 'YYYY-MM-DD:数量'（若只写了年月如 2026年12月，输出当月最后一天如 '2026-12-31:数量'）

            原文：
            \(truncated)
            """
            do {
                let session = LanguageModelSession(instructions: "你是精准的航司里程账单解析器，严禁编造原文未出现的数字或日期。")
                let response = try await session.respond(to: prompt, generating: GenerableMileageSnapshot.self)
                let gen = response.content
                return Self.mergeMileageSnapshot(
                    deterministic: deterministic,
                    availableBalance: gen.availableBalance >= 0 ? gen.availableBalance : nil,
                    qualifyingSegments: gen.qualifyingSegments >= 0 ? gen.qualifyingSegments : nil,
                    qualifyingMiles: gen.qualifyingMiles >= 0 ? gen.qualifyingMiles : nil,
                    tierName: gen.tierName,
                    expiringBatches: gen.expiringBatches,
                    summaryNote: gen.summaryNote
                )
            } catch {
                return deterministic
            }
        }
        #endif

        return deterministic
    }
}
