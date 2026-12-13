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

/// Pure mileage snapshot merge & prompt helpers shared across Apple On-Device and Cloud backends.
public enum MileageSnapshotAI {
    static let cloudSystemPrompt = """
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

    /// Merges AI-extracted mileage fields into a deterministic snapshot without overwriting
    /// already-verified deterministic values or accepting out-of-range hallucinated numbers.
    public static func mergeMileageSnapshot(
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
}
