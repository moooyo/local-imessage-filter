import Foundation

public enum OfferCampaignParser {

    // MARK: - Deterministic Campaign Normalization, Tiers & Target Parsers

    /// Deterministic guard correcting small-model (3B) over-classification of instant vouchers/earned perks as campaigns.
    public static func shouldNormalizeCampaignToReward(
        sourceText: String,
        hasDirectRedeemCode: Bool,
        isCompletionNotice: Bool,
        targetValue: Double,
        tiersCount: Int
    ) -> Bool {
        // 1. Any message delivering a concrete coupon code / passphrase or announcing campaign completion is directly redeemable.
        if hasDirectRedeemCode || isCompletionNotice {
            return true
        }

        // Progress-tracked campaign cues (Policy A): enrollment/invitation, cumulative progression,
        // recurring periodic rules, count/flight/mileage accumulation, multi-tier ladders, AUM/ranking, or spend-to-draw lotteries.
        let hasProgressTrackedCampaignCue = tiersCount >= 2 || sourceText.range(
            of: #"(?:报名|邀约|受邀|登记参与|消费进阶|累计|达标|挑战赛|挑战|笔笔返|笔笔享|消费排名|资产提升|升金有礼|每[个]?[周月日期]|每天|每周[一二三四五六日天]|月月刷|月月达标|月月笔笔|(?:满|达)\s*\d+\s*(?:笔|次|个?航段|段)|消费满\s*\d[\d,\.]*\s*元?\s*抽|\benroll\b|\bregister\s+and\s+spend\b|\bspend\s+(?:at\s+least\s+)?(?:\$|USD|US\$|¥|CNY|RMB)?\s*\d)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        // 1b. Direct passphrase-claim instant voucher (e.g. "搜索口令：... 即可直接领取满20减10元立减金")
        // without enrollment or recurring/cumulative spend tasks is a Reward, not a Campaign.
        let hasDirectPassphraseClaim = sourceText.range(
            of: #"(搜索口令|复制口令|口令[：:]|直接领取[^\n]{0,16}(立减金|代金券|优惠券|红包))"#,
            options: .regularExpression
        ) != nil
        if hasDirectPassphraseClaim && !hasProgressTrackedCampaignCue {
            return true
        }

        // 2. Policy A: one-shot instant checkout/recharge/repayment discounts or single-tx rebates
        //    with NO enrollment, NO accumulation, NO recurrence, and NO multi-tier ladder -> Reward.
        let looksLikeOneShotInstantDiscount = sourceText.range(
            of: #"(?:随机立减|随机减|即减|即減|直减券|直减|充值满|还款满|签账满|簽賬滿|实付满\s*\d[\d,\.]*\s*元?\s*(?:立减|减)|单笔(?:线上)?消费满\s*\d[\d,\.]*\s*(?:元|港币|HK\$|美元)?\s*(?:返|减|立减|即减)|消费满\s*\d[\d,\.]*\s*(?:元|港币|HK\$|美元)?\s*(?:随机|立减|即减|即減))"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        if looksLikeOneShotInstantDiscount && !hasProgressTrackedCampaignCue {
            return true
        }

        // 3. Check whether the text asks the user to complete a future spend/enrollment task (Chinese & English).
        // Do NOT match bare "statement credit" since delivered credit notifications are Rewards, not Campaigns.
        let requiresFutureTask = hasProgressTrackedCampaignCue || sourceText.range(
            of: #"(?:消费满\s*\d+|单笔满\s*\d+|满\s*\d+.*返|满\s*\d+.*减|缴存即可)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        // 4. Already-earned / delivered / expiring perks and instant one-click redemptions -> Reward.
        let alreadyEarnedOrInstant = sourceText.range(
            of: #"(已达标|已满足.*条件|优惠券到账|已到账|可享无限次|尚未使用|待领取|待使用|里程将在.*到期|积分.*到期|1分起购|0元购|老客回馈.*红包|积分兑|积分抵现|积分抵扣)"#,
            options: .regularExpression
        ) != nil
        if alreadyEarnedOrInstant && !requiresFutureTask {
            return true
        }

        // 5. Zero-threshold, non-tiered items without any enrollment/spend/recurring cues are instant rewards.
        if targetValue <= 0 && tiersCount == 0 && !requiresFutureTask {
            return true
        }

        return false
    }

    private static let firstTierNumberRegex = try! NSRegularExpression(
        pattern: #"(\d[\d,]*(?:\.\d+)?)\s*(万|千)?"#
    )

    public static func parseTiers(from rawList: [String]) -> [CampaignTier] {
        var tiers: [CampaignTier] = []
        for raw in rawList {
            let normalized = raw.replacingOccurrences(of: "：", with: ":")
            let parts = normalized.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let targetPart = String(parts[0])
            let targetRange = NSRange(targetPart.startIndex..<targetPart.endIndex, in: targetPart)
            // Extract ONLY the first numeric threshold and its immediately adjacent `万/千` multiplier
            // so compound phrases like "6笔每笔满20元" parse as 6 instead of concatenating digits into 620.
            guard let match = firstTierNumberRegex.firstMatch(in: targetPart, range: targetRange),
                  let numRange = Range(match.range(at: 1), in: targetPart) else {
                continue
            }
            let numStr = String(targetPart[numRange]).replacingOccurrences(of: ",", with: "")
            if var value = Double(numStr), value.isFinite, value > 0 {
                if match.range(at: 2).location != NSNotFound,
                   let multRange = Range(match.range(at: 2), in: targetPart) {
                    let mult = String(targetPart[multRange])
                    if mult == "万" {
                        value *= 10_000
                    } else if mult == "千" {
                        value *= 1_000
                    }
                }
                let reward = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !reward.isEmpty {
                    tiers.append(CampaignTier(targetValue: value, rewardDescription: reward))
                }
            }
        }
        return tiers.sorted { $0.targetValue < $1.targetValue }
    }

    /// Bounds a target value safely before rounding to `Int64` so malformed OCR numbers never trap.
    static func safeTargetKey(_ value: Double) -> Int64? {
        guard value.isFinite, value > 0, value <= 1_000_000_000 else { return nil }
        return Int64(value.rounded())
    }

    /// Deterministically extracts explicit multi-tier threshold->reward clauses from source text
    /// (e.g., "满5000元赠20元刷卡金，满20000元赠88元刷卡金" or "满1万元赠30元刷卡金、满2万元赠88元刷卡金"),
    /// protecting against small-model `万` unit drops or omitted/hallucinated tiers.
    /// Groups candidates by normalized unit (`cny`, `usd`, `count`) and returns a non-empty array
    /// only when at least 2 distinct tiers of the SAME unit are explicitly present.
    public static func extractDeterministicCampaignTiers(from text: String) -> [CampaignTier] {
        guard !text.isEmpty,
              let regex = try? NSRegularExpression(
                  pattern: #"(累计|单笔)?(?:消费|刷卡|支付|乘机|实飞|飞行|飞|定级)?\s*(?:满|达)\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?\s*(元|人民币|RMB|CNY|美元|USD|个?航段|笔|次|公里|定级里程|里程|积分|积点)\s*(?:即可|可)?\s*(?:获赠|赠送|赠|送|返现|返|享|领|领取|得|立减|奖励)\s*([^\n，,。；;、/或]{2,28}?)(?=(?:[，,。；;、/\s]|或|(?:累计|单笔)?(?:消费|刷卡|支付|乘机|实飞|飞行|飞|定级)?(?:满|达)|$))"#,
                  options: [.caseInsensitive]
              ) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        struct RawTierMatch {
            let scope: String
            let unit: ProgressUnit
            let key: Int64
            let tier: CampaignTier
        }
        var rawMatches: [RawTierMatch] = []
        for match in regex.matches(in: text, range: nsRange) {
            guard let numRange = Range(match.range(at: 2), in: text),
                  let unitRange = Range(match.range(at: 4), in: text),
                  let rewardRange = Range(match.range(at: 5), in: text) else { continue }
            let rawNum = String(text[numRange]).replacingOccurrences(of: ",", with: "")
            guard var val = Double(rawNum), val.isFinite, val > 0 else { continue }
            if match.range(at: 3).location != NSNotFound,
               let multRange = Range(match.range(at: 3), in: text) {
                let mult = String(text[multRange])
                if mult == "万" {
                    val *= 10_000
                } else if mult == "千" {
                    val *= 1_000
                }
            }
            guard let key = safeTargetKey(val) else { continue }
            let unitStr = String(text[unitRange]).lowercased()
            let normalizedUnit: ProgressUnit = {
                if unitStr.contains("usd") || unitStr.contains("美元") { return .usd }
                if unitStr == "笔" || unitStr == "次" || unitStr.contains("航段") { return .count }
                if unitStr.contains("里程") || unitStr.contains("公里") || unitStr.contains("积分") || unitStr.contains("积点") { return .points }
                return .cny
            }()
            let scope: String = (match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: text).map { String(text[$0]) }
                : nil) ?? ""
            let reward = String(text[rewardRange])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "！!。，,；;、/")))
            guard !reward.isEmpty else { continue }
            rawMatches.append(RawTierMatch(
                scope: scope,
                unit: normalizedUnit,
                key: key,
                tier: CampaignTier(targetValue: val, rewardDescription: reward)
            ))
        }

        // Group by unit and pick the strongest single-unit bucket with >= 2 distinct thresholds.
        // If a unit mixes "单笔" (per-transaction qualifier) with "累计"/unscoped cumulative tiers, drop "单笔".
        let grouped = Dictionary(grouping: rawMatches, by: \.unit)
        var bestTiers: [CampaignTier] = []
        for (_, items) in grouped {
            let hasCumulativeOrUnscoped = items.contains { $0.scope != "单笔" }
            let filtered = hasCumulativeOrUnscoped ? items.filter { $0.scope != "单笔" } : items
            var byTarget: [Int64: CampaignTier] = [:]
            for item in filtered {
                if let existing = byTarget[item.key] {
                    if item.tier.rewardDescription.count > existing.rewardDescription.count {
                        byTarget[item.key] = item.tier
                    }
                } else {
                    byTarget[item.key] = item.tier
                }
            }
            if byTarget.count >= 2 && byTarget.count > bestTiers.count {
                bestTiers = byTarget.values.sorted { $0.targetValue < $1.targetValue }
            }
        }
        return bestTiers
    }

    /// Extracts an explicit numeric campaign target from source text when small on-device models omit
    /// `targetValue` or under-report the top tier of a multi-tier spend campaign.
    public static func extractDeterministicCampaignTarget(
        from text: String
    ) -> (unit: ProgressUnit, targetValue: Double, isMultiTierMax: Bool)? {
        // Strip participation-limit phrases like "每人限参与1次" so caps never masquerade as count targets.
        let cleanedText: String = {
            guard let capRegex = try? NSRegularExpression(
                pattern: #"(?:每人|每位|每户|每卡|活动期间|每[周月日])?限(?:参与|领|领取|享|兑|兑换|购|用|获赠)\s*\d+\s*[次笔份张]"#
            ) else {
                return text
            }
            let r = NSRange(text.startIndex..<text.endIndex, in: text)
            return capRegex.stringByReplacingMatches(in: text, range: r, withTemplate: "")
        }()
        let nsRange = NSRange(cleanedText.startIndex..<cleanedText.endIndex, in: cleanedText)

        // 1. Explicit transaction/flight/check-in count target (supports multi-tier flight challenges like "飞满2航段...飞满4航段...飞满6航段").
        if let countRegex = try? NSRegularExpression(
            pattern: #"(?:累计|支付|消费|刷卡|交易|乘坐|搭乘|实飞|飞行|飞|打卡|签到|达标|满|达)\s*(?:满|达)?\s*(\d{1,3})\s*(?:笔|次|个?航段)"#
        ) {
            var countVals: [Double] = []
            for match in countRegex.matches(in: cleanedText, range: nsRange) {
                if let numRange = Range(match.range(at: 1), in: cleanedText),
                   let val = Double(cleanedText[numRange]), val > 0 {
                    countVals.append(val)
                }
            }
            if let maxCount = countVals.max() {
                return (.count, maxCount, Set(countVals).count >= 2)
            }
        }

        // 1b. Explicit mileage/points accumulation target (supports multi-tier & 万/千 multipliers, e.g., "累计满5000定级里程...满1万里程").
        if let milesRegex = try? NSRegularExpression(
            pattern: #"(?:刷卡|消费|乘机|飞行|定级)?(?:累计|满|达)\s*(?:满|达)?\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?\s*(?:公里|定级里程|消费里程|里程|积分|积点)"#
        ) {
            var mileVals: [Double] = []
            for match in milesRegex.matches(in: cleanedText, range: nsRange) {
                guard let numRange = Range(match.range(at: 1), in: cleanedText) else { continue }
                let rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                guard var val = Double(rawNum), val > 0 else { continue }
                if match.range(at: 2).location != NSNotFound,
                   let multRange = Range(match.range(at: 2), in: cleanedText) {
                    let mult = String(cleanedText[multRange])
                    if mult == "万" { val *= 10_000 }
                    else if mult == "千" { val *= 1_000 }
                }
                mileVals.append(val)
            }
            if let maxMiles = mileVals.max() {
                return (.points, maxMiles, Set(mileVals).count >= 2)
            }
        }

        // 2. Explicit spend-amount thresholds (e.g., "满5000元赠20元...满20000元赠88元", "刷满20000直接送88元", "满3000港币返150港币", "满HK$3000", "spend $500 USD").
        if let spendRegex = try? NSRegularExpression(
            pattern: #"(?:累计|单笔|單筆|累計)?(?:消费|消費|刷卡|刷|支付|签账|簽賬)?\s*(?:满|滿|达|達)\s*(?:(?:(HK\$|HKD\s*)(\d[\d,]*(?:\.\d+)?)\s*(万|萬)?)|(\d[\d,]*(?:\.\d+)?)\s*(万|萬)?\s*(元|人民币|RMB|CNY|港币|港元|港幣|HKD|美元|USD)|(\d{3,}[\d,]*(?:\.\d+)?)\s*(万|萬)?(?=\s*(?:给|送|赠|返|立减|直接送|直接返|即送|即返)))"#,
            options: [.caseInsensitive]
        ) {
            var cnyValues: [Double] = []
            var usdValues: [Double] = []
            for match in spendRegex.matches(in: cleanedText, range: nsRange) {
                let rawNum: String
                let hasWan: Bool
                let unitStr: String
                if match.range(at: 2).location != NSNotFound,
                   let numRange = Range(match.range(at: 2), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    hasWan = match.range(at: 3).location != NSNotFound
                    unitStr = "hkd"
                } else if match.range(at: 4).location != NSNotFound,
                          let numRange = Range(match.range(at: 4), in: cleanedText),
                          let unitRange = Range(match.range(at: 6), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    hasWan = match.range(at: 5).location != NSNotFound
                    unitStr = String(cleanedText[unitRange]).lowercased()
                } else if match.range(at: 7).location != NSNotFound,
                          let numRange = Range(match.range(at: 7), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    hasWan = match.range(at: 8).location != NSNotFound
                    unitStr = "cny"
                } else {
                    continue
                }
                guard var val = Double(rawNum), val > 0 else { continue }
                if hasWan {
                    val *= 10_000
                }
                if unitStr.contains("usd") || unitStr.contains("美元") {
                    usdValues.append(val)
                } else {
                    cnyValues.append(val)
                }
            }
            if let maxUSD = usdValues.max() {
                return (.usd, maxUSD, usdValues.count >= 2)
            }
            if let maxCNY = cnyValues.max() {
                return (.cny, maxCNY, cnyValues.count >= 2)
            }
        }

        // 2b. English spend-amount thresholds (e.g., "spend $800 USD", "spend a cumulative $500 USD", "spend 800 USD", "spend ¥3,000").
        // Word boundary `\b` prevents matching "surcharge $50" or "recharge $20".
        if let engSpendRegex = try? NSRegularExpression(
            pattern: #"\b(?:spend|purchase|charge)\s+(?:(?:(?:a\s+)?(?:cumulative|total(?:\s+of)?)|at\s+least|over|more\s+than)\s+)?(?:(\$|USD\s*|US\$\s*|¥|CNY\s*|RMB\s*)(\d[\d,]*(?:\.\d+)?)(?:\s*(USD|CNY|RMB))?|(\d[\d,]*(?:\.\d+)?)\s*(USD|CNY|RMB)\b)"#,
            options: [.caseInsensitive]
        ) {
            var usdValues: [Double] = []
            var cnyValues: [Double] = []
            for match in engSpendRegex.matches(in: cleanedText, range: nsRange) {
                let rawNum: String
                let currHint: String
                if match.range(at: 2).location != NSNotFound,
                   let currRange = Range(match.range(at: 1), in: cleanedText),
                   let numRange = Range(match.range(at: 2), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    let prefix = String(cleanedText[currRange]).lowercased()
                    let suffix = (match.range(at: 3).location != NSNotFound
                        ? Range(match.range(at: 3), in: cleanedText).map { String(cleanedText[$0]).lowercased() }
                        : nil) ?? ""
                    currHint = "\(prefix) \(suffix)"
                } else if match.range(at: 4).location != NSNotFound,
                          let numRange = Range(match.range(at: 4), in: cleanedText),
                          let suffixRange = Range(match.range(at: 5), in: cleanedText) {
                    rawNum = String(cleanedText[numRange]).replacingOccurrences(of: ",", with: "")
                    currHint = String(cleanedText[suffixRange]).lowercased()
                } else {
                    continue
                }
                guard let val = Double(rawNum), val.isFinite, val > 0, val <= 1_000_000_000 else { continue }
                if currHint.contains("¥") || currHint.contains("cny") || currHint.contains("rmb") {
                    cnyValues.append(val)
                } else {
                    usdValues.append(val)
                }
            }
            if let maxUSD = usdValues.max() {
                return (.usd, maxUSD, usdValues.count >= 2)
            }
            if let maxCNY = cnyValues.max() {
                return (.cny, maxCNY, cnyValues.count >= 2)
            }
        }

        return nil
    }
}
