import Foundation

/// Canonical institution entry for normalizing bank, card-network, payment-platform,
/// and airline names and grounding SMS sender shortcodes.
public struct CanonicalIssuer: Sendable, Hashable {
    public let canonicalName: String
    public let domain: DealDomain
    public let aliases: [String]
    public let smsShortcodes: [String]

    public init(
        canonicalName: String,
        domain: DealDomain,
        aliases: [String] = [],
        smsShortcodes: [String] = []
    ) {
        self.canonicalName = canonicalName
        self.domain = domain
        self.aliases = aliases
        self.smsShortcodes = smsShortcodes
    }
}

/// Deterministic grounding hints extracted from sender metadata and raw text before LLM inference.
public struct MessageGroundingHints: Sendable, Equatable {
    public let senderIssuer: CanonicalIssuer?
    public let urlHostIssuer: CanonicalIssuer?
    public let bracketSignatures: [String]
    public let extractedURLs: [String]

    public var isEmpty: Bool {
        senderIssuer == nil && urlHostIssuer == nil && bracketSignatures.isEmpty && extractedURLs.isEmpty
    }

    public func formattedForPrompt() -> String {
        var lines: [String] = []
        // Shared carrier gateway `95516` sends SMS for both UnionPay (`中国银联`) and Cloud QuickPass (`云闪付`).
        // Prefer the explicit `【云闪付】` bracket signature when present so payment-app offers aren't misrouted to cardNetwork.
        let hasCloudQuickPassSignature = bracketSignatures.contains {
            IssuerRegistry.matchKnownIssuer(rawIssuer: $0)?.canonicalName == "云闪付"
        }
        if let senderIssuer {
            if senderIssuer.canonicalName == "中国银联" && hasCloudQuickPassSignature {
                lines.append("- 官方短号线索：云闪付（支付平台）")
            } else {
                lines.append("- 官方短号线索：\(senderIssuer.canonicalName)（\(senderIssuer.domain.displayName)）")
            }
        }
        if let urlHostIssuer, senderIssuer?.canonicalName != urlHostIssuer.canonicalName {
            lines.append("- 链接官方域名归属：\(urlHostIssuer.canonicalName)（\(urlHostIssuer.domain.displayName)）")
        }
        if !bracketSignatures.isEmpty {
            let annotated = bracketSignatures.prefix(3).map { sig -> String in
                if let resolved = IssuerRegistry.matchKnownIssuer(rawIssuer: sig) {
                    if resolved.canonicalName != sig {
                        return "\(sig)（规范机构：\(resolved.canonicalName) · \(resolved.domain.displayName)）"
                    }
                    return "\(sig)（\(resolved.domain.displayName)）"
                }
                return sig
            }
            lines.append("- 原文署名标签：\(annotated.joined(separator: "、"))")
        }
        if !extractedURLs.isEmpty {
            lines.append("- 原文精确链接：\(extractedURLs.prefix(4).joined(separator: " , "))")
        }
        return lines.joined(separator: "\n")
    }
}

/// Open-world canonical registry for target financial/travel issuers.
/// Known aliases and regional branches normalize to a single canonical name so sidebar tabs
/// never fragment, while unseen real institutions still pass through untouched.
public enum IssuerRegistry {
    public static let allIssuers: [CanonicalIssuer] = [
        // MARK: Banks
        CanonicalIssuer(
            canonicalName: "招商银行",
            domain: .bank,
            aliases: ["招行", "招银", "招行信用卡", "招商银行信用卡", "掌上生活", "cmb", "cmbchina"],
            smsShortcodes: ["95555"]
        ),
        CanonicalIssuer(
            canonicalName: "中国工商银行",
            domain: .bank,
            aliases: ["工商银行", "工行", "工行信用卡", "工商信用卡", "工银", "工银信用卡", "工银e生活", "icbc"],
            smsShortcodes: ["95588"]
        ),
        CanonicalIssuer(
            canonicalName: "中国建设银行",
            domain: .bank,
            aliases: ["建设银行", "建行", "建银", "建行信用卡", "龙卡", "建行生活", "ccb"],
            smsShortcodes: ["95533"]
        ),
        CanonicalIssuer(
            canonicalName: "中国农业银行",
            domain: .bank,
            aliases: ["农业银行", "农行", "农银", "掌银", "农行信用卡", "中国农业银行信用卡", "abc"],
            smsShortcodes: ["95599"]
        ),
        CanonicalIssuer(
            canonicalName: "中国银行",
            domain: .bank,
            aliases: ["中行", "中银", "中行信用卡", "中国银行信用卡", "缤纷生活", "boc"],
            smsShortcodes: ["95566"]
        ),
        CanonicalIssuer(
            canonicalName: "交通银行",
            domain: .bank,
            aliases: ["交行", "交银", "交行信用卡", "买单吧", "bankcomm", "bocom"],
            smsShortcodes: ["95559"]
        ),
        CanonicalIssuer(
            canonicalName: "兴业银行",
            domain: .bank,
            aliases: ["兴业", "兴业信用卡", "兴业生活", "cib"],
            smsShortcodes: ["95561"]
        ),
        CanonicalIssuer(
            canonicalName: "中信银行",
            domain: .bank,
            aliases: ["中信", "中信信用卡", "动卡空间", "citic"],
            smsShortcodes: ["95558"]
        ),
        CanonicalIssuer(
            canonicalName: "浦发银行",
            domain: .bank,
            aliases: ["上海浦东发展银行", "中国浦发银行", "浦发", "浦发信用卡", "浦大喜奔", "spdb"],
            smsShortcodes: ["95528"]
        ),
        CanonicalIssuer(
            canonicalName: "广发银行",
            domain: .bank,
            aliases: ["广发", "广发信用卡", "发现精彩", "cgb"],
            smsShortcodes: ["95508"]
        ),
        CanonicalIssuer(
            canonicalName: "平安银行",
            domain: .bank,
            aliases: ["平安", "中国平安", "中国平安银行", "平安信用卡", "平安口袋银行", "pab"],
            smsShortcodes: ["95511"]
        ),
        CanonicalIssuer(
            canonicalName: "中国光大银行",
            domain: .bank,
            aliases: ["光大银行", "光大", "光大信用卡", "阳光惠生活", "ceb"],
            smsShortcodes: ["95595"]
        ),
        CanonicalIssuer(
            canonicalName: "中国民生银行",
            domain: .bank,
            aliases: ["民生银行", "民生", "民生信用卡", "全民生活", "cmbc"],
            smsShortcodes: ["95568"]
        ),
        CanonicalIssuer(
            canonicalName: "华夏银行",
            domain: .bank,
            aliases: ["华夏", "华夏信用卡", "华彩生活", "hxb"],
            smsShortcodes: ["95577"]
        ),
        CanonicalIssuer(
            canonicalName: "中国邮政储蓄银行",
            domain: .bank,
            aliases: ["邮储银行", "邮储", "邮政储蓄银行", "psbc"],
            smsShortcodes: ["95580"]
        ),
        CanonicalIssuer(
            canonicalName: "上海银行",
            domain: .bank,
            aliases: ["上行", "上海银行信用卡"],
            smsShortcodes: ["95594"]
        ),
        CanonicalIssuer(
            canonicalName: "北京银行",
            domain: .bank,
            aliases: ["北京银行信用卡"],
            smsShortcodes: ["95526"]
        ),
        CanonicalIssuer(
            canonicalName: "汇丰银行",
            domain: .bank,
            aliases: ["汇丰", "汇丰中国", "汇丰香港", "滙豐", "滙豐銀行", "滙豐香港", "匯豐", "匯豐銀行", "hsbc"],
            smsShortcodes: ["95366"]
        ),
        CanonicalIssuer(
            canonicalName: "渣打银行",
            domain: .bank,
            aliases: ["渣打", "渣打中国", "渣打香港", "渣打銀行", "standard chartered"],
            smsShortcodes: ["956083"]
        ),
        CanonicalIssuer(
            canonicalName: "恒生银行",
            domain: .bank,
            aliases: ["恒生", "恒生中国", "恒生香港", "恒生銀行", "恆生", "恆生銀行", "hang seng"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "华兴银行",
            domain: .bank,
            aliases: ["广东华兴银行", "华兴"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "汇立银行",
            domain: .bank,
            aliases: ["welab", "welab bank", "汇立"],
            smsShortcodes: []
        ),

        // MARK: Card Networks
        CanonicalIssuer(
            canonicalName: "美国运通",
            domain: .cardNetwork,
            aliases: ["运通", "美國運通", "運通", "american express", "amex", "运通礼遇"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "Visa",
            domain: .cardNetwork,
            aliases: ["visa", "维萨", "威士"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "万事达",
            domain: .cardNetwork,
            aliases: ["万事达卡", "萬事達", "萬事達卡", "mastercard", "master card"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "JCB",
            domain: .cardNetwork,
            aliases: ["jcb", "jcb卡"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "中国银联",
            domain: .cardNetwork,
            aliases: ["银联", "中國銀聯", "銀聯", "unionpay", "银联国际"],
            smsShortcodes: ["95516"]
        ),

        // MARK: Payment Platforms
        CanonicalIssuer(
            canonicalName: "微信支付",
            domain: .payment,
            aliases: ["wechat pay", "wechatpay", "微信立减金", "财付通", "tenpay"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "支付宝",
            domain: .payment,
            aliases: ["alipay", "蚂蚁支付宝"],
            smsShortcodes: ["95188"]
        ),
        CanonicalIssuer(
            canonicalName: "AlipayHK",
            domain: .payment,
            aliases: ["alipayhk", "alipay hk", "alipay+", "支付宝hk", "支付宝香港"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "云闪付",
            domain: .payment,
            aliases: ["银联云闪付", "云闪付app"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "抖音支付",
            domain: .payment,
            aliases: ["douyin pay", "字节支付"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "京东支付",
            domain: .payment,
            aliases: ["jd pay", "jdpay"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "美团支付",
            domain: .payment,
            aliases: ["美团月付", "meituan pay"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "Apple Pay",
            domain: .payment,
            aliases: ["apple pay", "applepay", "苹果支付"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "数字人民币",
            domain: .payment,
            aliases: ["e-cny", "ecny", "数币"],
            smsShortcodes: []
        ),

        // MARK: Airlines
        CanonicalIssuer(
            canonicalName: "中国国航",
            domain: .airline,
            aliases: ["国航", "中国国际航空", "凤凰知音", "air china"],
            smsShortcodes: ["95583"]
        ),
        CanonicalIssuer(
            canonicalName: "中国南方航空",
            domain: .airline,
            aliases: ["南航", "南方航空", "明珠俱乐部", "china southern"],
            smsShortcodes: ["95539"]
        ),
        CanonicalIssuer(
            canonicalName: "中国东方航空",
            domain: .airline,
            aliases: ["东航", "东方航空", "东方万里行", "china eastern"],
            smsShortcodes: ["95530"]
        ),
        CanonicalIssuer(
            canonicalName: "海南航空",
            domain: .airline,
            aliases: ["海航", "金鹏俱乐部", "hainan airlines"],
            smsShortcodes: ["95339"]
        ),
        CanonicalIssuer(
            canonicalName: "厦门航空",
            domain: .airline,
            aliases: ["厦航", "白鹭俱乐部", "xiamen air"],
            smsShortcodes: ["95557"]
        ),
        CanonicalIssuer(
            canonicalName: "深圳航空",
            domain: .airline,
            aliases: ["深航", "shenzhen airlines"],
            smsShortcodes: ["95361"]
        ),
        CanonicalIssuer(
            canonicalName: "四川航空",
            domain: .airline,
            aliases: ["川航", "金熊猫", "sichuan airlines"],
            smsShortcodes: ["95378"]
        ),
        CanonicalIssuer(
            canonicalName: "国泰航空",
            domain: .airline,
            aliases: ["国泰", "亚洲万里通", "cathay pacific", "asia miles"],
            smsShortcodes: []
        ),
        CanonicalIssuer(
            canonicalName: "吉祥航空",
            domain: .airline,
            aliases: ["吉祥", "如意俱乐部", "juneyao air"],
            smsShortcodes: ["95520"]
        ),
        CanonicalIssuer(
            canonicalName: "春秋航空",
            domain: .airline,
            aliases: ["春秋", "spring airlines"],
            smsShortcodes: ["95524"]
        ),
        CanonicalIssuer(
            canonicalName: "全日空",
            domain: .airline,
            aliases: ["ana", "all nippon airways"],
            smsShortcodes: []
        )
    ]

    private static let aliasLookup: [String: CanonicalIssuer] = {
        var map: [String: CanonicalIssuer] = [:]
        for issuer in allIssuers {
            map[normalizeKey(issuer.canonicalName)] = issuer
            for alias in issuer.aliases {
                map[normalizeKey(alias)] = issuer
            }
        }
        return map
    }()

    private static let shortcodeLookup: [String: CanonicalIssuer] = {
        var map: [String: CanonicalIssuer] = [:]
        for issuer in allIssuers {
            for code in issuer.smsShortcodes {
                map[code] = issuer
            }
        }
        return map
    }()

    private static let sortedShortcodes: [(code: String, issuer: CanonicalIssuer)] = {
        shortcodeLookup
            .map { (code: $0.key, issuer: $0.value) }
            .sorted {
                if $0.code.count != $1.code.count { return $0.code.count > $1.code.count }
                return $0.code < $1.code
            }
    }()

    /// Looks up an official institution from an SMS sender string
    /// (e.g. `95555`, `+8695555`, `1069095555`, or sub-port gateways like `1069095555001`).
    public static func matchSenderShortcode(_ sender: String) -> CanonicalIssuer? {
        let digits = sender.filter(\.isNumber)
        guard digits.count >= 5 else { return nil }
        if let exact = shortcodeLookup[digits] {
            return exact
        }
        // Strip leading country code 86 if present.
        if digits.hasPrefix("86") {
            let stripped = String(digits.dropFirst(2))
            if let matched = shortcodeLookup[stripped] {
                return matched
            }
        }
        // Match official 5-digit bank/airline/payment shortcodes embedded as a suffix or sub-port infix
        // inside 1069/1065 carrier gateways (e.g. `1069095555`, `1069095555001`, `1069095533008`),
        // requiring the `106` carrier prefix so arbitrary personal phone numbers never match.
        if digits.hasPrefix("106") {
            for entry in sortedShortcodes where digits.hasSuffix(entry.code) {
                return entry.issuer
            }
            // Sub-port infix form: `106` + 1..4 gateway routing digits + official 5-digit code + 1..4 sub-port digits.
            let afterPrefix = String(digits.dropFirst(3))
            for entry in sortedShortcodes where entry.code.count >= 5 {
                if let range = afterPrefix.range(of: entry.code) {
                    let leadingCount = afterPrefix.distance(from: afterPrefix.startIndex, to: range.lowerBound)
                    let trailingCount = afterPrefix.distance(from: range.upperBound, to: afterPrefix.endIndex)
                    if leadingCount <= 5 && trailingCount <= 4 {
                        return entry.issuer
                    }
                }
            }
        }
        return nil
    }

    /// Returns true if `raw` names a transit card / recharge target (e.g., Octopus, Suica) rather than a funding issuer.
    public static func isTransitCardChannel(_ raw: String) -> Bool {
        let key = normalizeKey(raw)
        guard !key.isEmpty else { return false }
        let transitTokens = [
            "八达通", "八達通", "octopus", "西瓜卡", "suica", "pasmo", "icoca",
            "上海交通卡", "北京一卡通", "岭南通", "羊城通", "深圳通", "交通卡"
        ]
        return transitTokens.contains(where: { key == $0 || key.contains($0) })
    }

    /// Returns true if `raw` names a mobile telecom carrier (non-target domain).
    public static func isTelecomCarrier(_ raw: String) -> Bool {
        let key = normalizeKey(raw)
        guard !key.isEmpty else { return false }
        let carriers = ["中国联通", "联通", "中国移动", "移动", "中国电信", "电信", "中国广电"]
        return carriers.contains(key)
    }

    /// Resolves a raw issuer string against the canonical registry, returning `nil` when unseen.
    public static func matchKnownIssuer(rawIssuer: String) -> CanonicalIssuer? {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = normalizeKey(trimmed)
        if let exact = aliasLookup[key] {
            return exact
        }

        // Handle both prefix and suffix regional branch variants
        // (e.g., "深圳农行", "武汉工商信用卡", "北京工行", "上海招行信用卡", "中国农业银行深圳市分行").
        let prefixOnlyStripped = stripLeadingRegionPrefix(trimmed)
        if prefixOnlyStripped != trimmed, let matched = aliasLookup[normalizeKey(prefixOnlyStripped)] {
            return matched
        }
        let strippedBranch = stripRegionalBranchAffixes(trimmed)
        if let matched = aliasLookup[normalizeKey(strippedBranch)] {
            return matched
        }

        // Preserve "香港/澳门" distinction for Bank of China (Hong Kong), etc.
        if !trimmed.contains("香港") && !trimmed.contains("澳门") {
            let branchShorthands: [(suffix: String, canonical: String)] = [
                ("农行", "中国农业银行"),
                ("中行", "中国银行"),
                ("工行", "中国工商银行"),
                ("建行", "中国建设银行"),
                ("交行", "交通银行"),
                ("招行", "招商银行"),
                ("邮储", "中国邮政储蓄银行")
            ]
            for (suffix, canonical) in branchShorthands where trimmed.hasSuffix(suffix) {
                if let entry = aliasLookup[normalizeKey(canonical)] {
                    return entry
                }
            }
        }

        return nil
    }

    /// Scans freeform text (excluding `【微信群：...】` headers) for the strongest known issuer mention
    /// (e.g., `"中行汽车卡"` -> `中国银行`, `"华夏xyk"` -> `华夏银行`), prioritizing `.bank`/`.airline` over
    /// payment channels when both appear in the same message.
    public static func findFirstKnownIssuer(in rawText: String) -> CanonicalIssuer? {
        let stripped = rawText
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("【微信群：") }
            .joined(separator: "\n")
        let lowered = stripped.lowercased()
        guard !lowered.isEmpty else { return nil }

        let ambiguousTokens: Set<String> = ["bank", "pay", "visa", "app", "vip", "card"]
        var bestBankOrAirline: (pos: Int, len: Int, issuer: CanonicalIssuer)?
        var bestOther: (pos: Int, len: Int, issuer: CanonicalIssuer)?

        for entry in allIssuers {
            let candidates = [entry.canonicalName] + entry.aliases
            for rawAlias in candidates {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard alias.count >= 2, !ambiguousTokens.contains(alias) else { continue }
                let hasNonASCII = alias.unicodeScalars.contains { !$0.isASCII }
                guard hasNonASCII || alias.count >= 4 else { continue }
                guard let range = lowered.range(of: alias) else { continue }
                let pos = lowered.distance(from: lowered.startIndex, to: range.lowerBound)
                let len = alias.count
                if entry.domain == .bank || entry.domain == .airline {
                    if let cur = bestBankOrAirline {
                        if pos < cur.pos || (pos == cur.pos && len > cur.len) {
                            bestBankOrAirline = (pos, len, entry)
                        }
                    } else {
                        bestBankOrAirline = (pos, len, entry)
                    }
                } else {
                    if let cur = bestOther {
                        if pos < cur.pos || (pos == cur.pos && len > cur.len) {
                            bestOther = (pos, len, entry)
                        }
                    } else {
                        bestOther = (pos, len, entry)
                    }
                }
            }
        }
        return bestBankOrAirline?.issuer ?? bestOther?.issuer
    }

    /// Grounds an institution directly from official bank/payment URL domains present in a forwarded link
    /// (e.g., `rmb.pingan.com.cn` -> `平安银行`, `syx6.dmsp.ccb.com` -> `中国建设银行`, `/qs/huaxing/` -> `华兴银行`)
    /// so link-only WeChat forwards are never falsely rejected as anonymous phishing.
    public static func matchOfficialURLHost(in rawText: String) -> CanonicalIssuer? {
        let lowered = rawText.lowercased()
        let hostRules: [(needle: String, canonical: String)] = [
            ("pingan.com.cn", "平安银行"),
            ("abchina.com", "中国农业银行"),
            ("ccb.com", "中国建设银行"),
            ("ccb.cn", "中国建设银行"),
            ("icbc.com.cn", "中国工商银行"),
            ("boc.cn", "中国银行"),
            ("cmbchina.com", "招商银行"),
            ("cmbt.cn", "招商银行"),
            ("bankcomm.com", "交通银行"),
            ("cgbchina.com.cn", "广发银行"),
            ("95508.com", "广发银行"),
            ("cib.com.cn", "兴业银行"),
            ("ecitic.com", "中信银行"),
            ("citicbank.com", "中信银行"),
            ("zxcard.cn", "中信银行"),
            ("spdb.com.cn", "浦发银行"),
            ("spdbccc.com.cn", "浦发银行"),
            ("cebbank.com", "中国光大银行"),
            ("cmbc.com.cn", "中国民生银行"),
            ("psbc.com", "中国邮政储蓄银行"),
            ("hxb.com.cn", "华夏银行"),
            ("ghbank.com.cn", "华兴银行"),
            ("/huaxing/", "华兴银行"),
            ("nbcb.cn", "宁波银行"),
            ("nbcb.com.cn", "宁波银行"),
            ("alipayplus.com", "AlipayHK"),
            ("alipayhk.com", "AlipayHK"),
            ("cup.com.cn", "中国银联"),
            ("95516.com", "中国银联"),
            ("csair.com", "中国南方航空"),
            ("airchina.com", "中国国航"),
            ("ceair.com", "中国东方航空"),
            ("hnair.com", "海南航空"),
            ("xiamenair.com", "厦门航空"),
            ("shenzhenair.com", "深圳航空"),
            ("sichuanair.com", "四川航空"),
            ("juneyaoair.com", "吉祥航空")
        ]
        for rule in hostRules where lowered.contains(rule.needle) {
            if let entry = matchKnownIssuer(rawIssuer: rule.canonical) {
                return entry
            }
            let resolved = resolve(rawIssuer: rule.canonical, modelDomain: .bank)
            return CanonicalIssuer(canonicalName: resolved.issuerName, domain: resolved.domain, aliases: [], smsShortcodes: [])
        }
        return nil
    }

    /// Resolves a raw model-emitted issuer string into a canonical institution name and domain.
    /// Unknown institutions pass through untouched so the system stays open-world, while explicit bank/airline
    /// suffixes still align to `.bank` / `.airline` (e.g., "宁波银行" is never misfiled under `.payment`).
    public static func resolve(
        rawIssuer: String,
        modelDomain: DealDomain
    ) -> (issuerName: String, domain: DealDomain) {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (modelDomain.displayName, modelDomain)
        }
        if let known = matchKnownIssuer(rawIssuer: trimmed) {
            return (known.canonicalName, known.domain)
        }
        let lowered = trimmed.lowercased()
        if trimmed.hasSuffix("银行")
            || trimmed.hasSuffix("銀行")
            || trimmed.hasSuffix("农商行")
            || trimmed.hasSuffix("信用社")
            || lowered.hasSuffix(" bank") {
            return (trimmed, .bank)
        }
        if trimmed.hasSuffix("航空")
            || trimmed.hasSuffix("航司")
            || lowered.contains("airlines")
            || lowered.contains("airways") {
            return (trimmed, .airline)
        }
        return (trimmed, modelDomain)
    }

    /// Canonicalizes an issuer name for cross-deal comparison in deduplication and campaign matching.
    /// Uses the exact same lookup path as `resolve(rawIssuer:modelDomain:)` so canonicalization never diverges.
    public static func canonicalName(for rawIssuer: String) -> String {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return matchKnownIssuer(rawIssuer: trimmed)?.canonicalName ?? trimmed
    }

    /// Extracts deterministic grounding evidence (official sender shortcode, `【signature】` headers, exact URLs)
    /// from raw message metadata and text before invoking the LLM.
    public static func extractGroundingHints(
        sender: String,
        text: String,
        ocrText: String,
        trustSenderAsOfficialAccount: Bool = false
    ) -> MessageGroundingHints {
        let senderIssuer = matchSenderShortcode(sender)
            ?? (trustSenderAsOfficialAccount ? matchKnownIssuer(rawIssuer: sender) : nil)
        let combined = "\(text)\n\(ocrText)"

        var signatures: [String] = []
        if let regex = try? NSRegularExpression(pattern: #"【([^【】\n]{2,18})】"#) {
            let nsRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
            for match in regex.matches(in: combined, range: nsRange) {
                if match.numberOfRanges >= 2, let r = Range(match.range(at: 1), in: combined) {
                    let rawSig = String(combined[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                    // Skip synthetic DealRadar wrapper headers (`【微信群：...】`, `【海报二维码识别结果】`) so group names
                    // and QR labels are never presented to the LLM as official institution signatures.
                    if rawSig.hasPrefix("微信群：") || rawSig.hasPrefix("微信群:") || rawSig == "海报二维码识别结果" {
                        continue
                    }
                    let sig: String
                    if rawSig.hasPrefix("微信订阅号：") || rawSig.hasPrefix("微信订阅号:") {
                        let stripped = rawSig
                            .replacingOccurrences(of: "微信订阅号：", with: "")
                            .replacingOccurrences(of: "微信订阅号:", with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard matchKnownIssuer(rawIssuer: stripped) != nil else { continue }
                        sig = stripped
                    } else {
                        sig = rawSig
                    }
                    if !sig.isEmpty && !signatures.contains(sig) {
                        signatures.append(sig)
                    }
                }
            }
        }

        let urls = extractOrderedURLs(from: combined)

        let urlHostIssuer = urls.isEmpty ? nil : matchOfficialURLHost(in: urls.joined(separator: " "))

        return MessageGroundingHints(
            senderIssuer: senderIssuer,
            urlHostIssuer: urlHostIssuer,
            bracketSignatures: signatures,
            extractedURLs: urls
        )
    }

    private static let orderedURLRegex = try! NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'*+,;=%]+"#
    )

    /// Single canonical verbatim URL extractor shared across grounding, guardrail URL masking,
    /// and multi-offer segment action preservation. Stops cleanly before CJK text and punctuation.
    public static func extractOrderedURLs(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var urls: [String] = []
        for match in orderedURLRegex.matches(in: text, range: nsRange) {
            if let r = Range(match.range, in: text) {
                let cleaned = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?，。；：！？"))
                if !cleaned.isEmpty && !urls.contains(cleaned) {
                    urls.append(cleaned)
                }
            }
        }
        return urls
    }

    private static func stripLeadingRegionPrefix(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.contains("香港") && !s.contains("澳门") else { return s }
        let regionPattern = "(北京|上海|深圳|广州|杭州|南京|成都|武汉|重庆|天津|苏州|厦门|宁波|青岛|大连|江苏|浙江|广东|福建|山东|四川|湖北|湖南|河南|河北|陕西|辽宁|安徽|黑龙江|吉林|山西|广西|云南|贵州|江西|海南|西藏|新疆|宁夏|青海|甘肃|内蒙古)[省市]?"
        if let prefixRange = s.range(of: "^\(regionPattern)", options: .regularExpression) {
            let candidate = String(s[prefixRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= 2 {
                return candidate
            }
        }
        return s
    }

    private static func stripRegionalBranchAffixes(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = ["信用卡中心", "信用卡", "借记卡", "总行", "分行", "支行"]
        for suffix in suffixes where s.hasSuffix(suffix) && s.count > suffix.count + 1 {
            s = String(s.dropLast(suffix.count))
        }
        let regionPattern = "(北京|上海|深圳|广州|杭州|南京|成都|武汉|重庆|天津|苏州|厦门|宁波|青岛|大连|江苏|浙江|广东|福建|山东|四川|湖北|湖南|河南|河北|陕西|辽宁|安徽)[省市]?"
        if let suffixRange = s.range(of: "\(regionPattern)$", options: .regularExpression) {
            let candidate = String(s[..<suffixRange.lowerBound])
            if candidate.count >= 2 {
                s = candidate
            }
        }
        if !raw.contains("香港") && !raw.contains("澳门"),
           let prefixRange = s.range(of: "^\(regionPattern)", options: .regularExpression) {
            let candidate = String(s[prefixRange.upperBound...])
            if candidate.count >= 2 {
                s = candidate
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeKey(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
    }
}
