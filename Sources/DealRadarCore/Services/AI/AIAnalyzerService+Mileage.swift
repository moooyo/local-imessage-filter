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

    @Guide(description: "会员等级名称，如 普卡、银卡、金卡、白金卡，未知填空")
    var tierName: String

    @Guide(description: "即将到期批次列表，每项格式严格为 'YYYY-MM-DD:数量'，例如 '2026-12-31:3200'；无到期批次时为空数组")
    var expiringBatches: [String]

    @Guide(description: "简短中文摘要，说明抓取到的余额或到期信息")
    var summaryNote: String
}
#endif

extension AIAnalyzerService {

    /// Parses an airline mileage screenshot, pasted text, or WebView captured page text + intercepted JSON
    /// into a `ParsedMileageSnapshot`. Uses fast deterministic JSON/regex parsing first and invokes
    /// Vision OCR + Apple Intelligence (when available) as fallback for messy screenshots or unfamiliar layouts.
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
        if deterministic.availableBalance != nil && (!deterministic.expiringBatches.isEmpty || combinedText.count < 40) {
            return deterministic
        }

        // 2. Fallback to on-device Apple Intelligence when available to parse unstructured OCR/DOM text.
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
            2) 会员等级（如 普卡/银卡/金卡/白金卡）
            3) 即将过期的里程批次，每条严格输出 'YYYY-MM-DD:数量'（若只写了年月如 2026年12月，输出当月最后一天如 '2026-12-31:数量'）

            原文：
            \(truncated)
            """
            do {
                let session = LanguageModelSession(instructions: "你是精准的航司里程账单解析器，严禁编造原文未出现的数字或日期。")
                let response = try await session.respond(to: prompt, generating: GenerableMileageSnapshot.self)
                let gen = response.content
                var merged = deterministic
                if merged.availableBalance == nil, gen.availableBalance >= 0, gen.availableBalance <= 100_000_000 {
                    merged.availableBalance = gen.availableBalance
                }
                if (merged.tierName ?? "").isEmpty, !gen.tierName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    merged.tierName = gen.tierName.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if merged.expiringBatches.isEmpty {
                    var parsedBatches: [ParsedMileageExpiryBatch] = []
                    for item in gen.expiringBatches {
                        let parts = item.replacingOccurrences(of: "：", with: ":").split(separator: ":", maxSplits: 1)
                        guard parts.count == 2,
                              let date = AirlineMileageSMSExtractor.parseExpiryDate(String(parts[0])),
                              let miles = Double(String(parts[1]).replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)),
                              miles > 0, miles <= 100_000_000 else { continue }
                        parsedBatches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "AI 识别到期批次"))
                    }
                    merged.expiringBatches = parsedBatches
                }
                if merged.summaryNote.isEmpty {
                    merged.summaryNote = gen.summaryNote
                }
                return merged
            } catch {
                return deterministic
            }
        }
        #endif

        return deterministic
    }
}
