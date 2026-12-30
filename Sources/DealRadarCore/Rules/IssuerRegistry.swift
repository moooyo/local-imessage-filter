import Foundation
import os

public enum IssuerDomain: String, Codable, Hashable, CaseIterable, Sendable {
    case bank
    case cardNetwork = "card_network"
    case payment
    case airline
    case merchant
}

public struct CanonicalIssuer: Sendable, Hashable {
    public let key: String
    public let canonicalName: String
    public let domain: IssuerDomain
    public let aliases: [String]
    public let smsShortcodes: [String]

    public init(
        key: String,
        canonicalName: String,
        domain: IssuerDomain,
        aliases: [String] = [],
        smsShortcodes: [String] = []
    ) {
        self.key = key
        self.canonicalName = canonicalName
        self.domain = domain
        self.aliases = aliases
        self.smsShortcodes = smsShortcodes
    }
}

/// Open-world canonical registry for banks, card networks, payment apps, airlines,
/// and major co-brand merchants. Populates `canonical_issuer`, `canonical_institution`,
/// and `entity_keys_json` for decoupled dedup recall and in-app search alias expansion.
public enum IssuerRegistry {
    public static let allIssuers: [CanonicalIssuer] = [
        // MARK: Banks
        CanonicalIssuer(key: "cmb", canonicalName: "招商银行", domain: .bank,
                        aliases: ["招行", "招银", "招行信用卡", "招商银行信用卡", "掌上生活", "cmb", "cmbchina"],
                        smsShortcodes: ["95555"]),
        CanonicalIssuer(key: "icbc", canonicalName: "中国工商银行", domain: .bank,
                        aliases: ["工商银行", "工行", "工行信用卡", "工商信用卡", "工银", "工银信用卡", "工银e生活", "icbc"],
                        smsShortcodes: ["95588"]),
        CanonicalIssuer(key: "ccb", canonicalName: "中国建设银行", domain: .bank,
                        aliases: ["建设银行", "建行", "建银", "建行信用卡", "龙卡", "建行生活", "ccb"],
                        smsShortcodes: ["95533"]),
        CanonicalIssuer(key: "abc", canonicalName: "中国农业银行", domain: .bank,
                        aliases: ["农业银行", "农行", "农银", "掌银", "农行信用卡", "中国农业银行信用卡", "abc"],
                        smsShortcodes: ["95599"]),
        CanonicalIssuer(key: "boc", canonicalName: "中国银行", domain: .bank,
                        aliases: ["中行", "中银", "中行信用卡", "中国银行信用卡", "缤纷生活", "boc", "boc pay", "bocpay"],
                        smsShortcodes: ["95566"]),
        CanonicalIssuer(key: "bocom", canonicalName: "交通银行", domain: .bank,
                        aliases: ["交行", "交银", "交行信用卡", "买单吧", "最红星期五", "bankcomm", "bocom"],
                        smsShortcodes: ["95559"]),
        CanonicalIssuer(key: "cib", canonicalName: "兴业银行", domain: .bank,
                        aliases: ["兴业", "兴业信用卡", "兴业生活", "cib"],
                        smsShortcodes: ["95561"]),
        CanonicalIssuer(key: "citic", canonicalName: "中信银行", domain: .bank,
                        aliases: ["中信", "中信信用卡", "动卡空间", "citic"],
                        smsShortcodes: ["95558"]),
        CanonicalIssuer(key: "spdb", canonicalName: "浦发银行", domain: .bank,
                        aliases: ["上海浦东发展银行", "中国浦发银行", "浦发", "浦发信用卡", "浦大喜奔", "spdb"],
                        smsShortcodes: ["95528"]),
        CanonicalIssuer(key: "cgb", canonicalName: "广发银行", domain: .bank,
                        aliases: ["广发", "广发信用卡", "发现精彩", "cgb"],
                        smsShortcodes: ["95508"]),
        CanonicalIssuer(key: "pab", canonicalName: "平安银行", domain: .bank,
                        aliases: ["平安", "中国平安", "中国平安银行", "平安信用卡", "平安口袋银行", "pab"],
                        smsShortcodes: ["95511"]),
        CanonicalIssuer(key: "ceb", canonicalName: "中国光大银行", domain: .bank,
                        aliases: ["光大银行", "光大", "光大信用卡", "阳光惠生活", "ceb"],
                        smsShortcodes: ["95595"]),
        CanonicalIssuer(key: "cmbc", canonicalName: "中国民生银行", domain: .bank,
                        aliases: ["民生银行", "民生", "民生信用卡", "全民生活", "cmbc"],
                        smsShortcodes: ["95568"]),
        CanonicalIssuer(key: "hxb", canonicalName: "华夏银行", domain: .bank,
                        aliases: ["华夏", "华夏信用卡", "华彩生活", "hxb"],
                        smsShortcodes: ["95577"]),
        CanonicalIssuer(key: "psbc", canonicalName: "中国邮政储蓄银行", domain: .bank,
                        aliases: ["邮储银行", "邮储", "邮政储蓄银行", "邮储信用卡", "邮政信用卡", "邮政银行", "psbc"],
                        smsShortcodes: ["95580"]),
        CanonicalIssuer(key: "bosc", canonicalName: "上海银行", domain: .bank,
                        aliases: ["上行", "上行信用卡", "上海银行信用卡", "bosc"],
                        smsShortcodes: ["95594"]),
        CanonicalIssuer(key: "bob", canonicalName: "北京银行", domain: .bank,
                        aliases: ["北银", "北银信用卡", "北京银行信用卡", "bob"],
                        smsShortcodes: ["95526"]),
        CanonicalIssuer(key: "hsbc", canonicalName: "汇丰银行", domain: .bank,
                        aliases: ["汇丰", "汇丰中国", "汇丰香港", "滙豐", "滙豐銀行", "滙豐香港", "匯豐", "匯豐銀行", "hsbc"],
                        smsShortcodes: ["95366"]),
        CanonicalIssuer(key: "scb", canonicalName: "渣打银行", domain: .bank,
                        aliases: ["渣打", "渣打中国", "中国渣打银行", "中国渣打", "渣打香港", "渣打銀行", "standard chartered", "scb"],
                        smsShortcodes: ["956083"]),
        CanonicalIssuer(key: "hangseng", canonicalName: "恒生银行", domain: .bank,
                        aliases: ["恒生", "恒生中国", "恒生香港", "恒生銀行", "恆生", "恆生銀行", "hang seng"],
                        smsShortcodes: []),
        CanonicalIssuer(key: "ghbank", canonicalName: "华兴银行", domain: .bank,
                        aliases: ["广东华兴银行", "华兴"],
                        smsShortcodes: []),
        CanonicalIssuer(key: "welab", canonicalName: "汇立银行", domain: .bank,
                        aliases: ["welab", "welab bank", "汇立"],
                        smsShortcodes: []),
        CanonicalIssuer(key: "nbcb", canonicalName: "宁波银行", domain: .bank,
                        aliases: ["宁波银行信用卡", "nbcb"],
                        smsShortcodes: ["95574"]),
        CanonicalIssuer(key: "webank", canonicalName: "微众银行", domain: .bank,
                        aliases: ["微众", "webank"]),
        CanonicalIssuer(key: "njcb", canonicalName: "南京银行", domain: .bank,
                        aliases: ["南京银行信用卡", "njcb"],
                        smsShortcodes: ["95302"]),
        CanonicalIssuer(key: "scbank", canonicalName: "四川银行", domain: .bank,
                        aliases: ["四川银行信用卡", "scbank"]),
        CanonicalIssuer(key: "czbank", canonicalName: "浙商银行", domain: .bank,
                        aliases: ["浙商", "浙商银行信用卡", "czbank"],
                        smsShortcodes: ["95527"]),
        CanonicalIssuer(key: "csbank", canonicalName: "长沙银行", domain: .bank,
                        aliases: ["长沙银行信用卡", "快乐e行"]),
        CanonicalIssuer(key: "zybank", canonicalName: "中原银行", domain: .bank,
                        aliases: ["中原银行信用卡", "zybank"]),
        CanonicalIssuer(key: "gzbank", canonicalName: "广州银行", domain: .bank,
                        aliases: ["广州银行信用卡", "广银"]),
        CanonicalIssuer(key: "mybank", canonicalName: "网商银行", domain: .bank,
                        aliases: ["网商", "mybank"]),
        CanonicalIssuer(key: "bbwbank", canonicalName: "广西北部湾银行", domain: .bank,
                        aliases: ["北部湾银行"]),
        CanonicalIssuer(key: "jsrcb", canonicalName: "江苏农商联合银行", domain: .bank,
                        aliases: ["江苏农商行", "江苏农信"]),
        CanonicalIssuer(key: "hfbank", canonicalName: "恒丰银行", domain: .bank,
                        aliases: ["恒丰", "hfbank"],
                        smsShortcodes: ["95395"]),
        CanonicalIssuer(key: "bea", canonicalName: "东亚银行", domain: .bank,
                        aliases: ["东亚", "东亚中国", "東亞銀行", "bea"],
                        smsShortcodes: ["95382"]),
        CanonicalIssuer(key: "cmbwlb", canonicalName: "招商永隆银行", domain: .bank,
                        aliases: ["招商永隆", "永隆银行", "cmb wing lung"]),
        CanonicalIssuer(key: "bochk", canonicalName: "中银香港", domain: .bank,
                        aliases: ["中銀香港", "中国银行香港", "中國銀行(香港)", "bochk", "boc pay+"]),

        // MARK: Card Networks
        CanonicalIssuer(key: "amex", canonicalName: "美国运通", domain: .cardNetwork,
                        aliases: ["运通", "美國運通", "運通", "american express", "amex", "运通礼遇"]),
        CanonicalIssuer(key: "visa", canonicalName: "Visa", domain: .cardNetwork,
                        aliases: ["visa", "维萨", "威士"]),
        CanonicalIssuer(key: "mastercard", canonicalName: "万事达", domain: .cardNetwork,
                        aliases: ["万事达卡", "萬事達", "萬事達卡", "mastercard", "master card"]),
        CanonicalIssuer(key: "jcb", canonicalName: "JCB", domain: .cardNetwork,
                        aliases: ["jcb", "jcb卡"]),
        CanonicalIssuer(key: "unionpay", canonicalName: "中国银联", domain: .cardNetwork,
                        aliases: ["银联", "中國銀聯", "銀聯", "unionpay", "银联国际"],
                        smsShortcodes: ["95516"]),

        // MARK: Payment Platforms
        CanonicalIssuer(key: "wechatpay", canonicalName: "微信支付", domain: .payment,
                        aliases: ["wechat pay", "wechatpay", "微信立减金", "财付通", "tenpay"]),
        CanonicalIssuer(key: "alipay", canonicalName: "支付宝", domain: .payment,
                        aliases: ["alipay", "蚂蚁支付宝"],
                        smsShortcodes: ["95188"]),
        CanonicalIssuer(key: "alipayhk", canonicalName: "AlipayHK", domain: .payment,
                        aliases: ["alipayhk", "alipay hk", "alipay+", "支付宝hk", "支付宝香港"]),
        CanonicalIssuer(key: "cloudquickpass", canonicalName: "云闪付", domain: .payment,
                        aliases: ["中国银联云闪付", "银联云闪付", "云闪付app"]),
        CanonicalIssuer(key: "douyinpay", canonicalName: "抖音支付", domain: .payment,
                        aliases: ["douyin pay", "字节支付"]),
        CanonicalIssuer(key: "jdpay", canonicalName: "京东支付", domain: .payment,
                        aliases: ["jd pay", "jdpay"]),
        CanonicalIssuer(key: "meituanpay", canonicalName: "美团支付", domain: .payment,
                        aliases: ["美团月付", "meituan pay"]),
        CanonicalIssuer(key: "applepay", canonicalName: "Apple Pay", domain: .payment,
                        aliases: ["apple pay", "applepay", "苹果支付"]),
        CanonicalIssuer(key: "ecny", canonicalName: "数字人民币", domain: .payment,
                        aliases: ["e-cny", "ecny", "数币"]),
        CanonicalIssuer(key: "bestpay", canonicalName: "翼支付", domain: .payment,
                        aliases: ["甜橙金融", "bestpay"]),

        // MARK: Airlines
        CanonicalIssuer(key: "airchina", canonicalName: "中国国航", domain: .airline,
                        aliases: ["国航", "中国国际航空", "凤凰知音", "air china", "airchina"],
                        smsShortcodes: ["95583"]),
        CanonicalIssuer(key: "csair", canonicalName: "中国南方航空", domain: .airline,
                        aliases: ["南航", "南方航空", "明珠俱乐部", "china southern", "csair"],
                        smsShortcodes: ["95539"]),
        CanonicalIssuer(key: "ceair", canonicalName: "中国东方航空", domain: .airline,
                        aliases: ["东航", "东方航空", "东方万里行", "china eastern", "ceair"],
                        smsShortcodes: ["95530"]),
        CanonicalIssuer(key: "hnair", canonicalName: "海南航空", domain: .airline,
                        aliases: ["海航", "金鹏俱乐部", "hainan airlines", "hnair"],
                        smsShortcodes: ["95339"]),
        CanonicalIssuer(key: "xiamenair", canonicalName: "厦门航空", domain: .airline,
                        aliases: ["厦航", "白鹭俱乐部", "xiamen air", "xiamenair"],
                        smsShortcodes: ["95557"]),
        CanonicalIssuer(key: "shenzhenair", canonicalName: "深圳航空", domain: .airline,
                        aliases: ["深航", "凤凰知音·深航", "尊鹏俱乐部", "shenzhen airlines", "shenzhenair"],
                        smsShortcodes: ["95361"]),
        CanonicalIssuer(key: "sichuanair", canonicalName: "四川航空", domain: .airline,
                        aliases: ["川航", "金熊猫", "金熊猫俱乐部", "sichuan airlines", "sichuanair"],
                        smsShortcodes: ["95378"]),
        CanonicalIssuer(key: "cathaypacific", canonicalName: "国泰航空", domain: .airline,
                        aliases: ["国泰", "亚洲万里通", "cathay pacific", "asia miles", "cathay"]),
        CanonicalIssuer(key: "juneyaoair", canonicalName: "吉祥航空", domain: .airline,
                        aliases: ["吉祥", "如意俱乐部", "juneyao air"],
                        smsShortcodes: ["95520"]),
        CanonicalIssuer(key: "springair", canonicalName: "春秋航空", domain: .airline,
                        aliases: ["春秋", "绿翼会员", "spring airlines", "springair"],
                        smsShortcodes: ["95524"]),
        CanonicalIssuer(key: "ana", canonicalName: "全日空", domain: .airline,
                        aliases: ["ana", "all nippon airways"]),

        // MARK: Major Co-Brand Merchants (for entity_keys co-brand recall)
        CanonicalIssuer(key: "sinopec", canonicalName: "中石化", domain: .merchant,
                        aliases: ["中国石化", "易捷", "易捷加油", "sinopec"]),
        CanonicalIssuer(key: "petrochina", canonicalName: "中石油", domain: .merchant,
                        aliases: ["中国石油", "昆仑好客", "petrochina"]),
        CanonicalIssuer(key: "starbucks", canonicalName: "星巴克", domain: .merchant,
                        aliases: ["starbucks", "星礼卡"]),
        CanonicalIssuer(key: "luckin", canonicalName: "瑞幸咖啡", domain: .merchant,
                        aliases: ["瑞幸", "luckin"]),
        CanonicalIssuer(key: "meituan", canonicalName: "美团", domain: .merchant,
                        aliases: ["美团外卖", "大众点评", "meituan"]),
        CanonicalIssuer(key: "jd", canonicalName: "京东", domain: .merchant,
                        aliases: ["京东商城", "京东plus", "jd"]),
        CanonicalIssuer(key: "taobao", canonicalName: "淘宝", domain: .merchant,
                        aliases: ["天猫", "88vip", "taobao", "tmall"]),
        CanonicalIssuer(key: "sams", canonicalName: "山姆会员店", domain: .merchant,
                        aliases: ["山姆", "sam's club", "sams"]),
        CanonicalIssuer(key: "hema", canonicalName: "盒马", domain: .merchant,
                        aliases: ["盒马鲜生", "hema"]),
        CanonicalIssuer(key: "ctrip", canonicalName: "携程", domain: .merchant,
                        aliases: ["携程旅行", "ctrip"]),
        CanonicalIssuer(key: "marriott", canonicalName: "万豪", domain: .merchant,
                        aliases: ["万豪旅享家", "marriott", "bonvoy"]),
        CanonicalIssuer(key: "hilton", canonicalName: "希尔顿", domain: .merchant,
                        aliases: ["希尔顿荣誉客会", "hilton"]),
        CanonicalIssuer(key: "ihg", canonicalName: "洲际酒店", domain: .merchant,
                        aliases: ["洲际", "ihg"]),
        CanonicalIssuer(key: "dragonpass", canonicalName: "龙腾出行", domain: .merchant,
                        aliases: ["龙腾", "龙腾点数", "dragonpass"]),
    ]

    private static let aliasLookup: [String: CanonicalIssuer] = {
        var map: [String: CanonicalIssuer] = [:]
        for issuer in allIssuers {
            map[normalizeKey(issuer.key)] = issuer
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
            .sorted { $0.code.count != $1.code.count ? $0.code.count > $1.code.count : $0.code < $1.code }
    }()

    private static let matchCache = OSAllocatedUnfairLock<[String: CanonicalIssuer?]>(initialState: [:])

    public static func matchKnownIssuer(rawIssuer: String) -> CanonicalIssuer? {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = normalizeKey(trimmed)
        if let exact = aliasLookup[key] { return exact }

        if let cached = matchCache.withLock({ $0[trimmed] }) {
            return cached
        }

        let resolved = matchKnownIssuerFallback(trimmed: trimmed)
        matchCache.withLock { cache in
            if cache.count >= 1024 { cache.removeAll(keepingCapacity: true) }
            cache[trimmed] = resolved
        }
        return resolved
    }

    private static func matchKnownIssuerFallback(trimmed: String) -> CanonicalIssuer? {
        // Strip trailing parenthetical annotations like "中信银行（动卡空间）" or "Cathay Pacific (国泰航空)".
        let parenStripped = stripParentheticalAnnotations(trimmed)
        if parenStripped != trimmed, let matched = aliasLookup[normalizeKey(parenStripped)] {
            return matched
        }
        // Also check inner parenthetical text (e.g. "Airline Co (国泰航空)") when outer label wasn't matched.
        for inner in extractParentheticalContents(trimmed) {
            if let matched = aliasLookup[normalizeKey(inner)] {
                return matched
            }
        }

        // Strip bank app / channel suffixes like "农业银行掌银" or "广发银行发现精彩".
        let appStripped = stripChannelSuffixes(parenStripped)
        if appStripped != parenStripped, let matched = aliasLookup[normalizeKey(appStripped)] {
            return matched
        }

        let prefixStripped = stripLeadingRegionPrefix(appStripped)
        if prefixStripped != appStripped, let matched = aliasLookup[normalizeKey(prefixStripped)] {
            return matched
        }
        let branchStripped = stripRegionalBranchAffixes(appStripped)
        if let matched = aliasLookup[normalizeKey(branchStripped)] {
            return matched
        }

        if !trimmed.contains("香港") && !trimmed.contains("澳门") {
            let suffixes: [(String, String)] = [
                ("农行", "abc"), ("中行", "boc"), ("工行", "icbc"), ("建行", "ccb"),
                ("交行", "bocom"), ("招行", "cmb"), ("邮储", "psbc"), ("北银", "bob"),
            ]
            for (suffix, code) in suffixes where appStripped.hasSuffix(suffix) {
                if let entry = aliasLookup[code] { return entry }
            }
        }

        // Collapse bank-branded campaign labels like "建设银行社保卡福利日" into their sponsoring bank
        // while keeping multi-issuer co-brands ("京东/平安银行", "中国银行 × 海南航空") untouched.
        if !trimmed.contains("/") && !trimmed.contains("×") && !trimmed.contains("+") && !trimmed.contains("&") && !trimmed.contains("、") {
            for bank in bankPrefixCandidates where appStripped.hasPrefix(bank.prefix) {
                return bank.issuer
            }
        }
        return nil
    }

    private static let bankPrefixCandidates: [(prefix: String, issuer: CanonicalIssuer)] = {
        var pairs: [(String, CanonicalIssuer)] = []
        for issuer in allIssuers where issuer.domain == .bank {
            let names = [issuer.canonicalName] + issuer.aliases.filter { $0.contains("银行") && $0.count >= 4 }
            for name in Set(names) {
                pairs.append((name, issuer))
            }
        }
        return pairs.sorted { $0.0.count > $1.0.count }
    }()

    private static let parentheticalRegex = try! NSRegularExpression(
        pattern: #"[（(][^）)]+[）)]"#,
        options: []
    )

    private static let channelSuffixes: [String] = [
        "手机银行", "网上银行", "信用卡中心", "官方APP", "官方App", "官方app",
        "信用卡", "借记卡", "储蓄卡",
        "掌银", "动卡空间", "掌上生活", "买单吧", "发现精彩", "口袋银行",
        "缤纷生活", "阳光惠生活", "全民生活", "华彩生活", "工银e生活",
        "建行生活", "兴业生活", "浦大喜奔", "小程序", "APP", "App", "app",
    ]

    private static let openWorldChannelSuffixes: [String] = [
        "信用卡中心", "手机银行", "网上银行", "官方APP", "官方App", "官方app",
        "信用卡", "借记卡", "储蓄卡", "APP", "App", "app",
    ]

    private static func normalizeOpenWorldIssuer(_ trimmed: String) -> String {
        var current = stripParentheticalAnnotations(trimmed)
        if current.isEmpty {
            current = trimmed
        }
        var changed = true
        while changed {
            changed = false
            for suffix in openWorldChannelSuffixes where current.count > suffix.count && current.hasSuffix(suffix) {
                let candidate = String(current.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 2 {
                    current = candidate
                    changed = true
                    break
                }
            }
        }
        return current
    }

    private static func stripParentheticalAnnotations(_ raw: String) -> String {
        guard raw.contains("(") || raw.contains("（") else { return raw }
        let stripped = parentheticalRegex.stringByReplacingMatches(
            in: raw,
            range: NSRange(raw.startIndex..<raw.endIndex, in: raw),
            withTemplate: ""
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractParentheticalContents(_ raw: String) -> [String] {
        guard raw.contains("(") || raw.contains("（") else { return [] }
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return parentheticalRegex.matches(in: raw, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: raw) else { return nil }
            let token = String(raw[range]).dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }
    }

    private static func stripChannelSuffixes(_ raw: String) -> String {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for suffix in channelSuffixes where current.count > suffix.count && current.hasSuffix(suffix) {
                current = String(current.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        return current
    }

    /// Classifies both registered issuers and open-world newly discovered institutions
    /// (banks, payment platforms, airlines) without requiring manual catalog setup.
    public static func inferDomain(for rawIssuer: String) -> IssuerDomain? {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let known = matchKnownIssuer(rawIssuer: trimmed) {
            return known.domain
        }
        // Skip composite co-brand strings (e.g. "京东/平安银行", "中国银行 × 海南航空") from spawning duplicate categories.
        if trimmed.contains("/") || trimmed.contains("×") || trimmed.contains("+") || trimmed.contains("&") || trimmed.contains("、") {
            return nil
        }
        let lower = trimmed.lowercased()
        if trimmed.contains("银行") || trimmed.contains("农商行") || trimmed.contains("农信")
            || trimmed.contains("信用社") || lower.contains("bank") {
            return .bank
        }
        if trimmed.contains("支付") || trimmed.contains("闪付") || trimmed.contains("钱包")
            || lower.hasSuffix("pay") || lower.contains(" pay") || lower == "paypal" {
            return .payment
        }
        if trimmed.contains("航空") || trimmed.contains("航司")
            || lower.contains("airlines") || lower.contains("airways") {
            return .airline
        }
        return nil
    }

    public static func canonicalName(for rawIssuer: String) -> String {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let known = matchKnownIssuer(rawIssuer: trimmed) {
            return known.canonicalName
        }
        return normalizeOpenWorldIssuer(trimmed)
    }

    public static func canonicalKey(for rawIssuer: String) -> String {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let known = matchKnownIssuer(rawIssuer: trimmed) {
            return known.key
        }
        return normalizeKey(normalizeOpenWorldIssuer(trimmed))
    }

    /// Returns all known aliases (including canonical name and key) for search query expansion.
    public static func aliases(for rawQuery: String) -> [String] {
        guard let known = matchKnownIssuer(rawIssuer: rawQuery) else { return [] }
        return Array(Set([known.canonicalName, known.key] + known.aliases))
    }

    // Index the fixed vocabulary once. Short ASCII codes are valid for exact issuer
    // lookup but too ambiguous to match as substrings in an offer or message.
    private struct AliasAutomaton: Sendable {
        struct Node: Sendable {
            var next: [UInt8: Int] = [:]
            var fail: Int = 0
            var outputs: [String] = []
        }

        let nodes: [Node]

        init(entries: [(key: String, aliases: Set<String>)]) {
            var nodes = [Node()]
            for entry in entries {
                for alias in entry.aliases {
                    var state = 0
                    for byte in alias.utf8 {
                        if let nextState = nodes[state].next[byte] {
                            state = nextState
                        } else {
                            let newState = nodes.count
                            nodes.append(Node())
                            nodes[state].next[byte] = newState
                            state = newState
                        }
                    }
                    if !nodes[state].outputs.contains(entry.key) {
                        nodes[state].outputs.append(entry.key)
                    }
                }
            }

            // Build Aho-Corasick failure links via BFS.
            var queue: [Int] = []
            for (_, nextState) in nodes[0].next {
                nodes[nextState].fail = 0
                queue.append(nextState)
            }
            var head = 0
            while head < queue.count {
                let current = queue[head]
                head += 1
                for (byte, child) in nodes[current].next {
                    var f = nodes[current].fail
                    while f != 0 && nodes[f].next[byte] == nil {
                        f = nodes[f].fail
                    }
                    let targetFail = nodes[f].next[byte] ?? 0
                    nodes[child].fail = targetFail
                    for key in nodes[targetFail].outputs where !nodes[child].outputs.contains(key) {
                        nodes[child].outputs.append(key)
                    }
                    queue.append(child)
                }
            }
            self.nodes = nodes
        }

        func collectMatches(in text: String, into keys: inout Set<String>) {
            var state = 0
            for byte in text.utf8 {
                while state != 0 && nodes[state].next[byte] == nil {
                    state = nodes[state].fail
                }
                if let nextState = nodes[state].next[byte] {
                    state = nextState
                }
                let matched = nodes[state].outputs
                if !matched.isEmpty {
                    for key in matched {
                        keys.insert(key)
                    }
                }
            }
        }
    }

    /// Common 2-character Chinese words that remain valid for exact `matchKnownIssuer` lookup
    /// when supplied as an explicit issuer name, but are too ambiguous for unanchored substring
    /// matching in free text (e.g. "发送上行短信", "平安夜立减", "水电燃气民生缴费").
    private static let ambiguousFreeTextAliases: Set<String> = [
        "上行", "平安", "民生", "华夏", "东亚", "吉祥", "春秋",
    ]

    private static let textAliases: [(key: String, aliases: Set<String>)] = allIssuers.map { issuer in
        let aliases = ([issuer.canonicalName] + issuer.aliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter {
                !ambiguousFreeTextAliases.contains($0)
                    && ($0.count >= 4 || ($0.count >= 2 && !$0.allSatisfy(\.isASCII)))
            }
        return (key: issuer.key, aliases: Set(aliases))
    }

    private static let aliasAutomaton = AliasAutomaton(entries: textAliases)

    /// Extract normalized keys from the supplied terms, independently of historical recall.
    public static func extractEntityKeys(issuer: String, title: String = "", text: String = "") -> [String] {
        var keys = Set<String>()
        let primaryKey = canonicalKey(for: issuer)
        if !primaryKey.isEmpty {
            keys.insert(primaryKey)
        }

        let haystack = "\(issuer) \(title) \(text)".lowercased()
        aliasAutomaton.collectMatches(in: haystack, into: &keys)
        return keys.sorted()
    }

    public static func matchSenderShortcode(_ sender: String) -> CanonicalIssuer? {
        let rawDigits = sender.filter(\.isNumber)
        guard rawDigits.count >= 5 else { return nil }
        if let exact = shortcodeLookup[rawDigits] { return exact }

        let digits: String
        if rawDigits.hasPrefix("0086"), rawDigits.count >= 9 {
            digits = String(rawDigits.dropFirst(4))
        } else if rawDigits.hasPrefix("86"), rawDigits.count >= 7 {
            digits = String(rawDigits.dropFirst(2))
        } else {
            digits = rawDigits
        }
        if let exact = shortcodeLookup[digits] { return exact }

        if digits.hasPrefix("106"), digits.count >= 9 {
            // Search strictly after the 4-digit `106x` carrier/SP prefix so `1069` never steals `9`
            // to false-match `95555` / `95588` on unrelated SP numbers like `106955551234`.
            let afterCarrier = String(digits.dropFirst(4))
            for entry in sortedShortcodes where afterCarrier.hasSuffix(entry.code) {
                let lead = afterCarrier.count - entry.code.count
                if lead <= 6 {
                    return entry.issuer
                }
            }
            for entry in sortedShortcodes where entry.code.count >= 5 {
                if let range = afterCarrier.range(of: entry.code) {
                    let lead = afterCarrier.distance(from: afterCarrier.startIndex, to: range.lowerBound)
                    let trail = afterCarrier.distance(from: range.upperBound, to: afterCarrier.endIndex)
                    if lead <= 6 && trail <= 6 && digits.count <= 20 {
                        return entry.issuer
                    }
                }
            }
        }
        return nil
    }

    public static func isAirline(issuer: String) -> Bool {
        if let known = matchKnownIssuer(rawIssuer: issuer) {
            return known.domain == .airline
        }
        let lowered = issuer.lowercased()
        return issuer.hasSuffix("航空") || issuer.hasSuffix("航司")
            || lowered.contains("airlines") || lowered.contains("airways")
    }

    private static let officialURLDomainMap: [(suffix: String, issuerKey: String)] = [
        ("ccb.com", "ccb"),
        ("ccb.cn", "ccb"),
        ("abchina.com.cn", "abc"),
        ("abchina.com", "abc"),
        ("icbc.com.cn", "icbc"),
        ("icbc.com", "icbc"),
        ("boc.cn", "boc"),
        ("cmbchina.com", "cmb"),
        ("cmbt.cn", "cmb"),
        ("bankcomm.com", "bocom"),
        ("95559.com.cn", "bocom"),
        ("cib.com.cn", "cib"),
        ("ecitic.com", "citic"),
        ("zxcard.cn", "citic"),
        ("citicbank.com", "citic"),
        ("spdb.com.cn", "spdb"),
        ("spdbccc.com.cn", "spdb"),
        ("cgbchina.com.cn", "cgb"),
        ("gdb.com.cn", "cgb"),
        ("pingan.com.cn", "pab"),
        ("pingan.com", "pab"),
        ("cebbank.com", "ceb"),
        ("cmbc.com.cn", "cmbc"),
        ("hxb.com.cn", "hxb"),
        ("psbc.com", "psbc"),
        ("hsbc.com.cn", "hsbc"),
        ("hsbc.com.hk", "hsbc"),
        ("bosc.cn", "bosc"),
        ("bankofbeijing.com.cn", "bob"),
        ("cup.com.cn", "unionpay"),
        ("95516.com", "unionpay"),
    ]

    /// Maps an unambiguous official bank/card-network campaign URL host (e.g. `syx6.dmsp.ccb.com`)
    /// to its canonical issuer. Returns `nil` for generic third-party or unrecognized hosts.
    public static func matchIssuerFromURL(_ urlString: String) -> CanonicalIssuer? {
        guard let host = URLComponents(string: urlString)?.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        for entry in officialURLDomainMap {
            if host == entry.suffix || host.hasSuffix("." + entry.suffix) {
                return aliasLookup[entry.issuerKey]
            }
        }
        return nil
    }

    /// Extracts distinct canonical bank/network issuers identified by official campaign URLs inside `text`.
    public static func extractOfficialURLIssuers(from text: String) -> [CanonicalIssuer] {
        let urls = extractOrderedURLs(from: text)
        guard !urls.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [CanonicalIssuer] = []
        for url in urls {
            if let issuer = matchIssuerFromURL(url), seen.insert(issuer.key).inserted {
                result.append(issuer)
            }
        }
        return result
    }

    private static let orderedURLRegex = try! NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#\[@!$&*+,;=%]+"#
    )

    public static func extractOrderedURLs(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var urls: [String] = []
        let trimSet = CharacterSet(charactersIn: #".,;:!?，。；：！？)）】]'">"#)
        for match in orderedURLRegex.matches(in: text, range: nsRange) {
            if let r = Range(match.range, in: text) {
                let cleaned = String(text[r]).trimmingCharacters(in: trimSet)
                if !cleaned.isEmpty && !urls.contains(cleaned) {
                    urls.append(cleaned)
                }
            }
        }
        return urls
    }

    public static let chineseMainlandRegions = [
        "北京", "上海", "深圳", "广州", "杭州", "南京", "成都", "武汉", "重庆", "天津",
        "苏州", "厦门", "宁波", "青岛", "大连", "江苏", "浙江", "广东", "福建", "山东",
        "四川", "湖北", "湖南", "河南", "河北", "陕西", "辽宁", "安徽",
    ]

    public static let chineseExplicitRegions = chineseMainlandRegions + ["香港", "澳门"]

    private static let mainlandRegionPattern = "(\(chineseMainlandRegions.joined(separator: "|")))[省市]?"
    private static let leadingMainlandRegionRegex = try! NSRegularExpression(pattern: "^\(mainlandRegionPattern)")
    private static let trailingMainlandRegionRegex = try! NSRegularExpression(pattern: "\(mainlandRegionPattern)$")

    private static func firstMatchRange(_ regex: NSRegularExpression, in string: String) -> Range<String.Index>? {
        guard let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..<string.endIndex, in: string)) else {
            return nil
        }
        return Range(match.range, in: string)
    }

    private static func stripLeadingRegionPrefix(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.contains("香港") && !s.contains("澳门") else { return s }
        if let range = firstMatchRange(leadingMainlandRegionRegex, in: s) {
            let candidate = String(s[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= 2 { return candidate }
        }
        return s
    }

    private static func stripRegionalBranchAffixes(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["信用卡中心", "信用卡", "借记卡", "总行", "分行", "支行"] where s.hasSuffix(suffix) && s.count > suffix.count + 1 {
            s = String(s.dropLast(suffix.count))
        }
        if let range = firstMatchRange(trailingMainlandRegionRegex, in: s) {
            let candidate = String(s[..<range.lowerBound])
            if candidate.count >= 2 { s = candidate }
        }
        if !raw.contains("香港") && !raw.contains("澳门"),
           let range = firstMatchRange(leadingMainlandRegionRegex, in: s) {
            let candidate = String(s[range.upperBound...])
            if candidate.count >= 2 { s = candidate }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeKey(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
    }
}
