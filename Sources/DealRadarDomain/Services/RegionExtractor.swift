import Foundation

/// Deterministic extractor and hierarchical matcher for Chinese regional deal scopes.
/// Deals with no detected regional restriction default to `nationalScope` (`"全国"`).
public enum RegionExtractor {
    public static let nationalScope = "全国"

    /// Canonical provinces, municipalities, autonomous regions, SARs, and overseas scope.
    public static let provincesAndTopRegions: [String] = [
        "北京", "上海", "天津", "重庆",
        "广东", "江苏", "浙江", "山东", "四川", "湖北", "湖南", "安徽",
        "福建", "河南", "河北", "陕西", "辽宁", "黑龙江", "吉林", "江西",
        "广西", "云南", "贵州", "山西", "海南", "内蒙古", "甘肃", "新疆",
        "宁夏", "青海", "西藏", "台湾",
        "香港", "澳门", "境外"
    ]

    /// High-frequency prefecture-level cities mapped to their parent canonical province.
    public static let cityToProvince: [String: String] = [
        // 广东
        "广州": "广东", "深圳": "广东", "佛山": "广东", "东莞": "广东", "珠海": "广东",
        "惠州": "广东", "中山": "广东", "江门": "广东", "汕头": "广东", "湛江": "广东",
        "肇庆": "广东", "清远": "广东", "揭阳": "广东", "茂名": "广东", "梅州": "广东",
        // 江苏
        "南京": "江苏", "苏州": "江苏", "无锡": "江苏", "常州": "江苏", "南通": "江苏",
        "徐州": "江苏", "扬州": "江苏", "镇江": "江苏", "盐城": "江苏", "泰州": "江苏",
        "淮安": "江苏", "连云港": "江苏", "宿迁": "江苏", "昆山": "江苏",
        // 浙江
        "杭州": "浙江", "宁波": "浙江", "温州": "浙江", "嘉兴": "浙江", "绍兴": "浙江",
        "台州": "浙江", "金华": "浙江", "湖州": "浙江", "舟山": "浙江", "衢州": "浙江",
        "丽水": "浙江", "义乌": "浙江",
        // 山东
        "济南": "山东", "青岛": "山东", "烟台": "山东", "潍坊": "山东", "临沂": "山东",
        "淄博": "山东", "济宁": "山东", "威海": "山东", "泰安": "山东", "东营": "山东",
        // 四川
        "成都": "四川", "绵阳": "四川", "德阳": "四川", "宜宾": "四川", "南充": "四川",
        "泸州": "四川", "乐山": "四川",
        // 湖北
        "武汉": "湖北", "宜昌": "湖北", "襄阳": "湖北", "荆州": "湖北", "黄石": "湖北",
        "十堰": "湖北", "孝感": "湖北",
        // 湖南
        "长沙": "湖南", "株洲": "湖南", "湘潭": "湖南", "衡阳": "湖南", "岳阳": "湖南",
        "常德": "湖南", "郴州": "湖南",
        // 安徽
        "合肥": "安徽", "芜湖": "安徽", "蚌埠": "安徽", "马鞍山": "安徽", "安庆": "安徽",
        "阜阳": "安徽", "滁州": "安徽", "六安": "安徽",
        // 福建
        "福州": "福建", "厦门": "福建", "泉州": "福建", "漳州": "福建", "莆田": "福建",
        "宁德": "福建", "龙岩": "福建",
        // 河南
        "郑州": "河南", "洛阳": "河南", "南阳": "河南", "新乡": "河南", "开封": "河南",
        "许昌": "河南", "安阳": "河南",
        // 河北
        "石家庄": "河北", "唐山": "河北", "保定": "河北", "廊坊": "河北", "沧州": "河北",
        "邯郸": "河北", "秦皇岛": "河北", "雄安": "河北",
        // 陕西
        "西安": "陕西", "咸阳": "陕西", "宝鸡": "陕西", "榆林": "陕西", "渭南": "陕西",
        // 辽宁
        "沈阳": "辽宁", "大连": "辽宁", "鞍山": "辽宁", "锦州": "辽宁",
        // 黑龙江 / 吉林
        "哈尔滨": "黑龙江", "大庆": "黑龙江", "齐齐哈尔": "黑龙江",
        "长春": "吉林", "吉林市": "吉林",
        // 江西
        "南昌": "江西", "赣州": "江西", "九江": "江西", "上饶": "江西",
        // 广西 / 云南 / 贵州 / 海南
        "南宁": "广西", "桂林": "广西", "柳州": "广西", "北海": "广西",
        "昆明": "云南", "大理": "云南", "丽江": "云南",
        "贵阳": "贵州", "遵义": "贵州",
        "海口": "海南", "三亚": "海南",
        // 山西 / 内蒙古 / 甘肃 / 宁夏 / 青海 / 新疆 / 西藏
        "太原": "山西", "大同": "山西",
        "呼和浩特": "内蒙古", "包头": "内蒙古", "鄂尔多斯": "内蒙古",
        "兰州": "甘肃",
        "银川": "宁夏",
        "西宁": "青海",
        "乌鲁木齐": "新疆",
        "拉萨": "西藏"
    ]

    /// Reverse lookup: province -> all mapped cities in that province.
    public static let provinceToCities: [String: [String]] = {
        var map: [String: [String]] = [:]
        for (city, province) in cityToProvince {
            map[province, default: []].append(city)
        }
        return map
    }()

    /// All canonical region names sorted longest-first so regex alternation prefers specific names
    /// (e.g., `"黑龙江"`, `"呼和浩特"`, `"石家庄"`) before shorter prefixes.
    private static let allCanonicalNamesSorted: [String] = {
        let combined = Set(provincesAndTopRegions).union(cityToProvince.keys)
        return combined.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs < rhs
        }
    }()

    private static let regionAlternation: String = {
        allCanonicalNamesSorted
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
    }()

    private static let bankShorthands =
        "工行|工商银行|农行|农业银行|中行|中国银行|建行|建设银行|交行|交通银行|邮储|邮储银行|招行|招商银行|光大|光大银行|民生|民生银行|兴业|兴业银行|平安|平安银行|中信|中信银行|广发|广发银行|浦发|浦发银行|华夏|华夏银行|农商行|农商银行|农信|农村信用社|云闪付|银联|数币|数字人民币|消费券|立减金|掌银|买单吧|缤纷生活|移动|联通|电信"

    /// Phrases that look like region names inside national issuer/product brands and must be masked
    /// before scanning for regional restrictions.
    private static let brandMaskTokens: [String] = [
        "上海浦东发展银行", "上海浦东发展", "上海吉祥航空", "上海银行", "上海交通卡",
        "北京银行", "北京首都航空", "广州银行", "广东发展银行", "广发银行", "广发信用卡", "广发卡", "广发",
        "南京银行", "宁波银行", "杭州银行", "江苏银行", "苏州银行", "浙江稠州", "浙商银行",
        "四川银行", "四川航空", "海南航空", "厦门航空", "厦门国际银行", "深圳航空", "山东航空",
        "天津银行", "重庆银行", "成都银行", "长沙银行", "郑州银行", "青岛银行", "齐鲁银行",
        "盛京银行", "徽商银行", "中原银行", "江西银行", "河北银行", "湖北银行", "汉口银行",
        "东莞银行", "珠海华润银行", "顺德农商", "广州农商", "深圳农商", "重庆农商", "武汉农商",
        "上海站", "北京站", "广州站", "深圳站", "杭州站", "成都站", "苏州站", "武汉站", "南京站"
    ]

    // Precompiled regexes for speed (runs during migration backfill and every AI extraction).
    private static let regionBeforeBankRegex = try! NSRegularExpression(
        pattern: "(\(regionAlternation))(?:省|市|地区)?\\s*(?:\(bankShorthands))"
    )
    private static let bankBeforeRegionBranchRegex = try! NSRegularExpression(
        pattern: "(?:\(bankShorthands))\\s*(\(regionAlternation))(?:省|市|地区)?(?:分行|支行|信用卡|借记卡|卡|专区|微银行|APP|App|app|代发|客户|用户)"
    )
    private static let explicitRestrictionRegex = try! NSRegularExpression(
        pattern: "(?:仅限|限于|限|面向|针对|适用于|只限|限用)?(\(regionAlternation))(?:省|市)?(?:地区|分行|持卡人|信用卡用户|信用卡客户|借记卡用户|储蓄卡用户|用户|客户|专属|专享|特惠|特邀|福利|定位|IP|ip|网点|门店|专区|本地|区域|代发)"
    )
    private static let locationPrefixRegex = try! NSRegularExpression(
        pattern: "(?:定位|IP|ip|归属地|开户行|发卡行|常驻|坐标|城市切换为|切换至|切换为|爱购|约惠|惠聚|享聚)\\s*(?:在|为|限|仅限|需在|须在|是)?\\s*(\(regionAlternation))"
    )
    private static let titleBracketOrPrefixRegex = try! NSRegularExpression(
        pattern: "(?:^|[\\[【\\(（])(\(regionAlternation))(?:省|市|地区)?(?:[\\]】\\)）]|[：:·\\s-])"
    )
    private static let titleSuffixBracketRegex = try! NSRegularExpression(
        pattern: "[\\(（\\[【](\(regionAlternation))(?:省|市|地区)?[\\)）\\]】]$"
    )
    private static let explicitNationalRegex = try! NSRegularExpression(
        pattern: "(?:全国通用|全国可用|全国地区|全国范围|全国持卡人|不限地区|不限城市|全国各地)"
    )
    private static let hongKongRegex = try! NSRegularExpression(
        pattern: "(?:AlipayHK|Alipay\\s*HK|港版支付宝|中银香港|汇丰香港|渣打香港|恒生香港|香港地区|香港消费|赴港|香港门店|港卡|香港线下|香港刷卡|港元|HKD|HK\\$|FPS转账|八达通)"
    )
    private static let macauRegex = try! NSRegularExpression(
        pattern: "(?:澳门地区|澳门消费|赴澳|澳门门店|澳门刷卡|澳门线下|澳门元|MOP)"
    )
    private static let overseasRegex = try! NSRegularExpression(
        pattern: "(?:境外消费|境外线下|境外刷卡|境外返现|境外交通|境外乐园|海外消费|出境游|出境扫码|出境权益|跨境消费|境外漫游|全球\\d+个国家和地区)"
    )
    private static let weChatHeaderLineRegex = try! NSRegularExpression(
        pattern: "^【微信(?:群|订阅号|公众号)：[^\\n]*\\n?",
        options: [.anchorsMatchLines]
    )
    private static let employeeReferralBoilerplateRegex = try! NSRegularExpression(
        pattern: "[^\\n，,。|]*?(?:为您推荐了|向您推荐了|分享给您)[^\\n|]*"
    )

    /// Normalizes a raw user or AI region label into a canonical `regionScope` (defaulting to `"全国"`).
    public static func normalize(_ raw: String?) -> String {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nationalScope
        }
        let lowered = trimmed.lowercased()
        if lowered == "national" || lowered == "all" || lowered == "china" || lowered == "cn"
            || trimmed == "全国" || trimmed == "不限" || trimmed == "不限地区"
            || trimmed == "全国通用" || trimmed == "全国可用" || trimmed == "未知" || trimmed == "无" {
            return nationalScope
        }
        if trimmed == "海外" || trimmed == "出境" || trimmed == "跨境" || lowered == "overseas" {
            return "境外"
        }
        if trimmed == "中国香港" || trimmed == "香港特别行政区" || lowered == "hk" || lowered == "hong kong" {
            return "香港"
        }
        if trimmed == "中国澳门" || trimmed == "澳门特别行政区" || lowered == "mo" || lowered == "macau" {
            return "澳门"
        }
        for suffix in ["特别行政区", "维吾尔自治区", "回族自治区", "壮族自治区", "自治区", "地区", "省", "市"] {
            if trimmed.count > suffix.count && trimmed.hasSuffix(suffix) {
                trimmed = String(trimmed.dropLast(suffix.count))
                break
            }
        }
        if trimmed == "吉林" { return "吉林" }
        if allCanonicalNamesSorted.contains(trimmed) {
            return trimmed
        }
        // Fallback: check if a canonical name is embedded cleanly inside the edited string.
        for name in allCanonicalNamesSorted where trimmed.contains(name) {
            return name
        }
        return trimmed
    }

    /// Returns the parent province for a city (e.g. `"深圳"` -> `"广东"`), or `nil` if already top-level.
    public static func parentProvince(for region: String) -> String? {
        cityToProvince[region]
    }

    /// Returns the exact set of canonical `region_scope` values that match `filterRegion`
    /// with hierarchical province <-> city awareness and optional inclusion of `"全国"` deals.
    ///
    /// - Selecting a **city** (e.g., `"深圳"`) matches `"深圳"` + parent `"广东"` (+ `"全国"` if `includeNational`).
    /// - Selecting a **province** (e.g., `"广东"`) matches `"广东"` + all cities in `"广东"` (+ `"全国"` if `includeNational`).
    /// - Selecting a **municipality / SAR / overseas** (e.g., `"上海"`, `"香港"`, `"境外"`) matches itself (+ `"全国"` if `includeNational`).
    public static func matchingRegionValues(for filterRegion: String, includeNational: Bool) -> [String] {
        let canonical = normalize(filterRegion)
        if canonical == nationalScope {
            return [nationalScope]
        }
        var set: Set<String> = [canonical]
        if let parent = cityToProvince[canonical] {
            set.insert(parent)
        }
        if let children = provinceToCities[canonical] {
            for city in children {
                set.insert(city)
            }
        }
        if includeNational {
            set.insert(nationalScope)
        }
        return Array(set).sorted()
    }

    /// Returns `true` when two canonical region scopes overlap (equal, either is `"全国"`, or one is
    /// the parent province of the other city, e.g. `"广东"` and `"深圳"`).
    public static func regionsOverlap(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalize(lhs)
        let b = normalize(rhs)
        if a == b || a == nationalScope || b == nationalScope {
            return true
        }
        return parentProvince(for: a) == b || parentProvince(for: b) == a
    }

    /// Resolves the final canonical `regionScope` combining an optional AI-provided label with
    /// deterministic extraction from the deal's title, conditions, benefit summary, and source text.
    public static func resolve(
        modelSuggested: String? = nil,
        issuerName: String,
        title: String,
        benefitSummary: String = "",
        conditions: [String] = [],
        rawText: String = "",
        ocrText: String = ""
    ) -> String {
        if let modelSuggested {
            let normalizedModel = normalize(modelSuggested)
            if normalizedModel != nationalScope {
                return normalizedModel
            }
        }
        return extract(
            issuerName: issuerName,
            title: title,
            benefitSummary: benefitSummary,
            conditions: conditions,
            rawText: rawText,
            ocrText: ocrText
        )
    }

    /// Deterministically extracts the canonical regional scope from deal metadata and source text.
    /// Returns `"全国"` when no regional restriction is detected.
    public static func extract(
        issuerName: String,
        title: String,
        benefitSummary: String = "",
        conditions: [String] = [],
        rawText: String = "",
        ocrText: String = ""
    ) -> String {
        // 0. Issuer-level Hong Kong platform (AlipayHK is strictly HK).
        if issuerName.localizedCaseInsensitiveContains("AlipayHK") {
            return "香港"
        }

        let maskedTitle = maskBrandTokens(in: title)
        let conditionsJoined = conditions.joined(separator: "\n")
        let maskedConditions = maskBrandTokens(in: conditionsJoined)
        let maskedBenefit = maskBrandTokens(in: benefitSummary)

        // Multi-message group bundles pack several unrelated deals from the same sender into one `rawText`.
        // Never leak another deal's city/branch from shared bundle rawText/ocrText into this deal.
        let isMultiMessageBundle = rawText.contains("（同发送者连续消息：")
        let sanitizedSingleRawText = isMultiMessageBundle ? "" : sanitizeRawText(rawText)
        let sanitizedSingleOCRText = isMultiMessageBundle ? "" : sanitizeRawText(ocrText)
        let singleBodyCombined = [sanitizedSingleRawText, sanitizedSingleOCRText]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let maskedBody = maskBrandTokens(in: singleBodyCombined)

        // 1. High-signal title checks (region + bank, bank + region branch, brackets, HK/Macau/overseas).
        if let region = matchHighConfidenceRegion(in: maskedTitle, allowTitleBrackets: true) {
            return region
        }
        if let special = matchSpecialRegion(in: title) {
            return special
        }

        // 2. Explicit national override in title/conditions prevents noisy footer/branch mentions in raw text
        // from falsely tagging a nationwide campaign.
        let highPriorityText = [title, conditionsJoined].joined(separator: "\n")
        if hasMatch(explicitNationalRegex, in: highPriorityText) {
            return nationalScope
        }

        // 3. Conditions & benefit summary (structured AI outputs with high precision).
        if let region = matchHighConfidenceRegion(in: maskedConditions, allowTitleBrackets: false) {
            return region
        }
        if let special = matchSpecialRegion(in: conditionsJoined) {
            return special
        }
        if let region = matchHighConfidenceRegion(in: maskedBenefit, allowTitleBrackets: false) {
            return region
        }
        if let special = matchSpecialRegion(in: benefitSummary) {
            return special
        }

        // 4. Single-message raw text & OCR text (header & employee-referral boilerplate stripped).
        if !sanitizedSingleRawText.isEmpty && hasMatch(explicitNationalRegex, in: sanitizedSingleRawText) {
            return nationalScope
        }
        if let region = matchHighConfidenceRegion(in: maskedBody, allowTitleBrackets: false) {
            return region
        }
        if let special = matchSpecialRegion(in: singleBodyCombined) {
            return special
        }

        // 5. Regional district / river aliases (e.g. 南山区 -> 深圳, 湘江支行 -> 湖南).
        let combined = [title, conditionsJoined, benefitSummary, sanitizedSingleRawText].joined(separator: "\n")
        if combined.contains("南山区") || combined.contains("福田区") || combined.contains("罗湖区") || combined.contains("宝安区") {
            return "深圳"
        }
        if combined.contains("浦东新区") || combined.contains("静安区") || combined.contains("徐汇区") {
            return "上海"
        }
        if combined.contains("湘江支行") || combined.contains("三湘") {
            return "湖南"
        }
        if combined.contains("粤港澳") || combined.contains("大湾区") {
            return "广东"
        }

        return nationalScope
    }

    private static func sanitizeRawText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = weChatHeaderLineRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: ""
        )
        cleaned = employeeReferralBoilerplateRegex.stringByReplacingMatches(
            in: cleaned,
            range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned),
            withTemplate: ""
        )
        return cleaned
    }

    private static func maskBrandTokens(in text: String) -> String {
        guard !text.isEmpty else { return "" }
        var result = text
        for token in brandMaskTokens where result.contains(token) {
            result = result.replacingOccurrences(of: token, with: " ")
        }
        return result
    }

    private static func matchHighConfidenceRegion(in text: String, allowTitleBrackets: Bool) -> String? {
        guard !text.isEmpty else { return nil }
        if let match = firstCapture(regionBeforeBankRegex, in: text) {
            return normalize(match)
        }
        if let match = firstCapture(bankBeforeRegionBranchRegex, in: text) {
            return normalize(match)
        }
        if let match = firstCapture(explicitRestrictionRegex, in: text) {
            return normalize(match)
        }
        if let match = firstCapture(locationPrefixRegex, in: text) {
            return normalize(match)
        }
        if allowTitleBrackets {
            if let match = firstCapture(titleBracketOrPrefixRegex, in: text) {
                return normalize(match)
            }
            if let match = firstCapture(titleSuffixBracketRegex, in: text) {
                return normalize(match)
            }
        }
        return nil
    }

    private static func matchSpecialRegion(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        if hasMatch(hongKongRegex, in: text) {
            return "香港"
        }
        if hasMatch(macauRegex, in: text) {
            return "澳门"
        }
        if hasMatch(overseasRegex, in: text) {
            return "境外"
        }
        return nil
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: nsRange) != nil
    }
}
