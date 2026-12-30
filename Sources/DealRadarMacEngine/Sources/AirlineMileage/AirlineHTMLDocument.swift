import DealRadarCore
import Foundation

/// Single exact XPath rule for extracting a scalar field from an airline HTML DOM.
public struct AirlineHTMLFieldXPath: Sendable {
    public let xpath: String
    /// Optional label prefix stripped when the XPath targets a combined `"label: value"` element
    /// (leave `nil` for direct value nodes such as `//*[@id='m_kylc']`).
    public let stripPrefix: String?
    /// When `true`, expects a strict `"numerator / denominator"` leaf node and extracts `numerator`.
    public let ratioNumerator: Bool

    public init(_ xpath: String, stripPrefix: String? = nil, ratioNumerator: Bool = false) {
        self.xpath = xpath
        self.stripPrefix = stripPrefix
        self.ratioNumerator = ratioNumerator
    }

    public static func followingSibling(ofLabel label: String) -> AirlineHTMLFieldXPath {
        let lit = AirlineHTMLDocument.xpathLiteral(label)
        return AirlineHTMLFieldXPath(
            "//*[contains(normalize-space(.), \(lit)) and not(.//*[contains(normalize-space(.), \(lit))])]/following-sibling::*[1]"
        )
    }

    public static func inlineValue(afterLabel label: String) -> AirlineHTMLFieldXPath {
        let lit = AirlineHTMLDocument.xpathLiteral(label)
        return AirlineHTMLFieldXPath(
            "//*[contains(normalize-space(.), \(lit)) and not(.//*[contains(normalize-space(.), \(lit))])]",
            stripPrefix: label
        )
    }

    public static func definitionValue(forTerm label: String) -> AirlineHTMLFieldXPath {
        let lit = AirlineHTMLDocument.xpathLiteral(label)
        return AirlineHTMLFieldXPath("//dt[contains(normalize-space(.), \(lit))]/following-sibling::dd[1]")
    }

    public static func tableValueCell(forHeader label: String) -> AirlineHTMLFieldXPath {
        let lit = AirlineHTMLDocument.xpathLiteral(label)
        return AirlineHTMLFieldXPath("//tr[./*[self::th or self::td][contains(normalize-space(.), \(lit))]]/td[last()]")
    }

    public static func labelValueGroup(forLabel label: String) -> [AirlineHTMLFieldXPath] {
        let exact = AirlineHTMLDocument.xpathLiteral(label)
        let colonCN = AirlineHTMLDocument.xpathLiteral("\(label)：")
        let colonEN = AirlineHTMLDocument.xpathLiteral("\(label):")
        let parentSibling = AirlineHTMLFieldXPath(
            "//*[normalize-space(.)=\(exact) or normalize-space(.)=\(colonCN) or normalize-space(.)=\(colonEN)]/parent::*/following-sibling::*[1]"
        )
        return [
            .definitionValue(forTerm: label),
            .tableValueCell(forHeader: label),
            .followingSibling(ofLabel: label),
            parentSibling,
            .inlineValue(afterLabel: label)
        ]
    }

    public static func exactLeafBadges(
        _ badges: [String],
        excludingAncestorTexts: [String] = []
    ) -> AirlineHTMLFieldXPath {
        let matchExpr = badges
            .map { "normalize-space(.)=\(AirlineHTMLDocument.xpathLiteral($0))" }
            .joined(separator: " or ")
        var predicates = [
            "(\(matchExpr))",
            "not(.//*[\(matchExpr)])"
        ]
        if !excludingAncestorTexts.isEmpty {
            let excludeExpr = excludingAncestorTexts
                .map { "contains(normalize-space(.), \(AirlineHTMLDocument.xpathLiteral($0)))" }
                .joined(separator: " or ")
            predicates.append("not(parent::*[\(excludeExpr)])")
            predicates.append("not(ancestor::*[self::p or self::li or self::a or self::label or self::td or self::th][\(excludeExpr)])")
        }
        return AirlineHTMLFieldXPath("//*[\(predicates.joined(separator: " and "))]")
    }
}

/// Exact XPath rule for parsing a multi-row mileage expiry HTML `<table>`.
public struct AirlineHTMLTableXPathRule: Sendable {
    public let rowXPath: String
    public let dateCellXPath: String
    public let milesCellXPath: String
    public let noteCellXPath: String?
    public let defaultNote: String
    /// When non-empty, this table rule is only evaluated if the endpoint URL path contains one of these substrings.
    public let requiredURLPathSubstrings: [String]

    public init(
        rowXPath: String,
        dateCellXPath: String = Self.defaultDateCellXPath,
        milesCellXPath: String = Self.defaultMilesCellXPath,
        noteCellXPath: String? = nil,
        defaultNote: String,
        requiredURLPathSubstrings: [String] = []
    ) {
        self.rowXPath = rowXPath
        self.dateCellXPath = dateCellXPath
        self.milesCellXPath = milesCellXPath
        self.noteCellXPath = noteCellXPath
        self.defaultNote = defaultNote
        self.requiredURLPathSubstrings = requiredURLPathSubstrings
    }

    /// Selects the first `<td>` containing a date separator (`-`, `/`, `.`, or `年`).
    public static let defaultDateCellXPath =
        "./td[contains(normalize-space(.), '-') or contains(normalize-space(.), '/') or contains(normalize-space(.), '.') or contains(normalize-space(.), '年')][1]"

    /// Selects the last pure-numeric mileage `<td>` (excluding date cells and text/note cells).
    public static let defaultMilesCellXPath =
        "./td[not(contains(normalize-space(.), '-')) and not(contains(normalize-space(.), '/')) and not(contains(normalize-space(.), '年')) and string-length(translate(normalize-space(.), '0123456789,.公里里程积分里数点次分 ', ''))=0 and string-length(translate(normalize-space(.), ',.公里里程积分里数点次分 ', ''))>0][last()]"

    /// Builds a standard expiry-table rule matching tables whose `<th>` header contains any of `headerKeywords`.
    public static func headerMatched(
        headerKeywords: [String],
        defaultNote: String,
        requiredURLPathSubstrings: [String] = []
    ) -> AirlineHTMLTableXPathRule {
        let thExpr = headerKeywords
            .map { "contains(normalize-space(.), \(AirlineHTMLDocument.xpathLiteral($0)))" }
            .joined(separator: " or ")
        return AirlineHTMLTableXPathRule(
            rowXPath: "//table[.//th[\(thExpr)]]//tr[count(./td)>=2]",
            defaultNote: defaultNote,
            requiredURLPathSubstrings: requiredURLPathSubstrings
        )
    }

    /// Builds a table-scoped empty-state XPath matching empty-list text strictly inside an expiry `<table>`
    /// whose header matches `headerKeywords`, preventing unrelated portal widgets ("暂无订单") from matching.
    public static func tableScopedEmptyXPath(headerKeywords: [String]) -> String {
        let thExpr = headerKeywords
            .map { "contains(normalize-space(.), \(AirlineHTMLDocument.xpathLiteral($0)))" }
            .joined(separator: " or ")
        return "//table[.//th[\(thExpr)]]//*[contains(normalize-space(.), '暂无') or contains(normalize-space(.), '无数据') or contains(normalize-space(.), '无记录') or contains(normalize-space(.), 'No data') or contains(normalize-space(.), 'No expiring')]"
    }
}

/// Declarative per-airline exact XPath specification executed against macOS native `XMLDocument` (libxml2).
public struct AirlineHTMLXPathSpec: Sendable {
    public static let defaultExpiryPageEmptyIndicatorXPaths: [String] = [
        "//*[contains(normalize-space(.), '暂无') or contains(normalize-space(.), '无数据') or contains(normalize-space(.), '无记录') or contains(normalize-space(.), 'No data') or contains(normalize-space(.), 'No expiring')]"
    ]

    public let programName: String
    public let pageURLPathSubstrings: [String]
    public let requiredPageXPaths: [String]
    public let loginPageXPaths: [String]

    public let balanceXPaths: [AirlineHTMLFieldXPath]
    public let qualifyingMilesXPaths: [AirlineHTMLFieldXPath]
    public let qualifyingSegmentsXPaths: [AirlineHTMLFieldXPath]
    public let lifetimeQualifyingMilesXPaths: [AirlineHTMLFieldXPath]
    public let tierNameXPaths: [AirlineHTMLFieldXPath]
    public let memberNumberXPaths: [AirlineHTMLFieldXPath]

    public let rollingExpiryDateXPaths: [AirlineHTMLFieldXPath]
    public let rollingExpiryNote: String?

    public let currentMonthExpiringXPaths: [AirlineHTMLFieldXPath]
    public let currentMonthExpiringNote: String?

    public let expiryTableRules: [AirlineHTMLTableXPathRule]
    /// URL path substrings identifying dedicated expiry-only pages where page-level empty-state text is authoritative.
    public let expiryPageURLPathSubstrings: [String]
    public let zeroExpiryNumericXPaths: [AirlineHTMLFieldXPath]
    public let zeroExpiryIndicatorXPaths: [String]
    public let expiryPageEmptyIndicatorXPaths: [String]

    public init(
        programName: String,
        pageURLPathSubstrings: [String] = [],
        requiredPageXPaths: [String] = [],
        loginPageXPaths: [String] = ["//input[@type='password']"],
        balanceXPaths: [AirlineHTMLFieldXPath],
        qualifyingMilesXPaths: [AirlineHTMLFieldXPath] = [],
        qualifyingSegmentsXPaths: [AirlineHTMLFieldXPath] = [],
        lifetimeQualifyingMilesXPaths: [AirlineHTMLFieldXPath] = [],
        tierNameXPaths: [AirlineHTMLFieldXPath] = [],
        memberNumberXPaths: [AirlineHTMLFieldXPath] = [],
        rollingExpiryDateXPaths: [AirlineHTMLFieldXPath] = [],
        rollingExpiryNote: String? = nil,
        currentMonthExpiringXPaths: [AirlineHTMLFieldXPath] = [],
        currentMonthExpiringNote: String? = nil,
        expiryTableRules: [AirlineHTMLTableXPathRule] = [],
        expiryPageURLPathSubstrings: [String] = [],
        zeroExpiryNumericXPaths: [AirlineHTMLFieldXPath] = [],
        zeroExpiryIndicatorXPaths: [String] = [],
        expiryPageEmptyIndicatorXPaths: [String] = AirlineHTMLXPathSpec.defaultExpiryPageEmptyIndicatorXPaths
    ) {
        self.programName = programName
        self.pageURLPathSubstrings = pageURLPathSubstrings
        self.requiredPageXPaths = requiredPageXPaths
        self.loginPageXPaths = loginPageXPaths
        self.balanceXPaths = balanceXPaths
        self.qualifyingMilesXPaths = qualifyingMilesXPaths
        self.qualifyingSegmentsXPaths = qualifyingSegmentsXPaths
        self.lifetimeQualifyingMilesXPaths = lifetimeQualifyingMilesXPaths
        self.tierNameXPaths = tierNameXPaths
        self.memberNumberXPaths = memberNumberXPaths
        self.rollingExpiryDateXPaths = rollingExpiryDateXPaths
        self.rollingExpiryNote = rollingExpiryNote
        self.currentMonthExpiringXPaths = currentMonthExpiringXPaths
        self.currentMonthExpiringNote = currentMonthExpiringNote
        self.expiryTableRules = expiryTableRules
        self.expiryPageURLPathSubstrings = expiryPageURLPathSubstrings
        self.zeroExpiryNumericXPaths = zeroExpiryNumericXPaths
        self.zeroExpiryIndicatorXPaths = zeroExpiryIndicatorXPaths
        self.expiryPageEmptyIndicatorXPaths = expiryPageEmptyIndicatorXPaths
    }

    /// Returns every XPath expression in this spec so tests can compile-check every expression against `XMLDocument`.
    public var allXPathExpressions: [String] {
        var all: [String] = []
        all.append(contentsOf: requiredPageXPaths)
        all.append(contentsOf: loginPageXPaths)
        all.append(contentsOf: balanceXPaths.map(\.xpath))
        all.append(contentsOf: qualifyingMilesXPaths.map(\.xpath))
        all.append(contentsOf: qualifyingSegmentsXPaths.map(\.xpath))
        all.append(contentsOf: lifetimeQualifyingMilesXPaths.map(\.xpath))
        all.append(contentsOf: tierNameXPaths.map(\.xpath))
        all.append(contentsOf: memberNumberXPaths.map(\.xpath))
        all.append(contentsOf: rollingExpiryDateXPaths.map(\.xpath))
        all.append(contentsOf: currentMonthExpiringXPaths.map(\.xpath))
        for table in expiryTableRules {
            all.append(table.rowXPath)
            all.append(table.dateCellXPath)
            all.append(table.milesCellXPath)
            if let note = table.noteCellXPath {
                all.append(note)
            }
        }
        all.append(contentsOf: zeroExpiryNumericXPaths.map(\.xpath))
        all.append(contentsOf: zeroExpiryIndicatorXPaths)
        all.append(contentsOf: expiryPageEmptyIndicatorXPaths)
        return all
    }
}

/// Structured HTML DOM wrapper backed by macOS native `XMLDocument` (libxml2 `.documentTidyHTML`)
/// and exact XPath (`nodes(forXPath:)`) queries.
/// Automatically prunes non-content subtrees (`script`, `style`, `noscript`, `template`, `select`, `option`,
/// `aside`, `nav`) on construction so sidebar links and form dropdowns can never pollute extracted values.
public final class AirlineHTMLDocument {
    #if os(macOS)
    private let document: XMLDocument
    #endif

    public init?(html: String) {
        #if os(macOS)
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Ensure libxml2 parses the byte stream strictly as UTF-8 even when `<meta charset="utf-8">` is absent.
        let prepared: String
        let lowerPrefix = trimmed.prefix(512).lowercased()
        if lowerPrefix.contains("charset") {
            prepared = trimmed
        } else if let headRange = trimmed.range(of: "<head>", options: [.caseInsensitive]) {
            var copy = trimmed
            copy.insert(contentsOf: "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">", at: headRange.upperBound)
            prepared = copy
        } else {
            prepared = "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\"></head><body>\(trimmed)</body></html>"
        }

        guard let data = prepared.data(using: .utf8),
              let doc = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeCompactEmptyElement]) else {
            return nil
        }

        let pruneXPath = "//script | //style | //noscript | //template | //select | //option | //aside | //nav"
        if let noise = try? doc.nodes(forXPath: pruneXPath) {
            for node in noise {
                node.detach()
            }
        }
        self.document = doc
        #else
        return nil
        #endif
    }

    #if os(macOS)
    public func strictNodes(forXPath xpath: String) throws -> [XMLNode] {
        try document.nodes(forXPath: xpath)
    }

    public func nodes(forXPath xpath: String) -> [XMLNode] {
        (try? document.nodes(forXPath: xpath)) ?? []
    }

    public func hasNode(xpath: String) -> Bool {
        !nodes(forXPath: xpath).isEmpty
    }

    /// Normalizes whitespace inside an XMLNode's string value (matching XPath `normalize-space(.)`).
    public static func normalizedText(of node: XMLNode) -> String {
        guard let raw = node.stringValue else { return "" }
        return raw
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Extracts a single pure numeric token (`1,234` or `12.5`, optionally followed by a known unit suffix).
    public static func pureNumber(from text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [
            "Asia Miles", "miles", "mile", "points", "point", "pts",
            "公里", "里程", "积分", "里数", "航段", "段", "点", "分", "次", "マイル"
        ]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes {
                if cleaned.lowercased().hasSuffix(suffix.lowercased()) {
                    cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        cleaned = cleaned.replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty,
              cleaned.allSatisfy({ $0.isNumber || $0 == "." }),
              cleaned.filter({ $0 == "." }).count <= 1,
              let value = Double(cleaned),
              value.isFinite else {
            return nil
        }
        return value
    }

    /// Parses a leaf ratio node (`"1,561 / 40,000"`, `"1.00 / 25.00"`, or inline `"里程数 3.9% 1,561 / 40,000"`).
    public static func pureRatio(from text: String) -> (numerator: Double, denominator: Double)? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let leftRaw = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rightRaw = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        let num = pureNumber(from: leftRaw)
            ?? leftRaw.split(whereSeparator: \.isWhitespace).last.flatMap { pureNumber(from: String($0)) }
        let den = pureNumber(from: rightRaw)
            ?? rightRaw.split(whereSeparator: \.isWhitespace).first.flatMap { pureNumber(from: String($0)) }
        guard let num, let den, num >= 0, den > 0 else {
            return nil
        }
        return (num, den)
    }

    /// Builds a 100%-redacted structural DOM/XPath summary (element tags, ids, classes, table headers,
    /// and structural node counts — with ZERO digits, balances, card numbers, or personal text).
    public func redactedStructureSummary(maxLines: Int = 20) -> [String] {
        var lines: [String] = []
        let tables = nodes(forXPath: "//table")
        if !tables.isEmpty {
            lines.append("DOMTables: \(tables.count)")
            for (idx, table) in tables.prefix(4).enumerated() {
                let rowCount = ((try? table.nodes(forXPath: ".//tr[count(./td) >= 2]")) ?? []).count
                let headers = ((try? table.nodes(forXPath: ".//th")) ?? [])
                    .map { Self.redactDigits(Self.normalizedText(of: $0)) }
                    .filter { !$0.isEmpty }
                let cls = (table as? XMLElement)?.attribute(forName: "class")?.stringValue ?? ""
                let idAttr = (table as? XMLElement)?.attribute(forName: "id")?.stringValue ?? ""
                lines.append("  table[\(idx)] id=\(idAttr) class=\(cls) dataRows=\(rowCount) th=[\(headers.joined(separator: ", "))]")
            }
        }
        let ratioNodes = nodes(forXPath: "//*[contains(normalize-space(.), '/') and not(.//*[contains(normalize-space(.), '/')])]")
            .filter { Self.pureRatio(from: Self.normalizedText(of: $0)) != nil }
        if !ratioNodes.isEmpty {
            lines.append("DOMRatioLeafNodes: \(ratioNodes.count)")
            for node in ratioNodes.prefix(4) {
                lines.append("  xpath=\(node.xPath ?? "(unknown)")")
            }
        }
        return Array(lines.prefix(maxLines))
    }

    private static func redactDigits(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\d"#, with: "#", options: .regularExpression)
            .prefix(24)
            .description
    }

    public static func xpathLiteral(_ value: String) -> String {
        if !value.contains("'") {
            return "'\(value)'"
        }
        if !value.contains("\"") {
            return "\"\(value)\""
        }
        let parts = value.split(separator: "'", omittingEmptySubsequences: false).map { "'\($0)'" }
        return "concat(\(parts.joined(separator: ", \"'\", ")))"
    }
    #endif
}

/// Unified exact-XPath HTML parser shared by every `AirlineMileageAdapter`.
public enum AirlineHTMLXPathEvaluator {
    public static func parse(
        html: String,
        from endpointURL: URL?,
        spec: AirlineHTMLXPathSpec,
        issuerName: String,
        normalizeTier: (String) -> String?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        #if os(macOS)
        guard let doc = AirlineHTMLDocument(html: html) else {
            return .unrecognized
        }

        let urlPath = endpointURL?.path.lowercased() ?? ""
        let balance = firstNumber(in: doc, rules: spec.balanceXPaths, maxValue: 100_000_000)

        let isLoginPage = spec.loginPageXPaths.contains { doc.hasNode(xpath: $0) }
        if isLoginPage && balance == nil {
            return .unrecognized
        }

        let matchesURL = spec.pageURLPathSubstrings.contains { urlPath.contains($0.lowercased()) }
        let matchesRequiredNode = spec.requiredPageXPaths.contains { doc.hasNode(xpath: $0) }
        if !spec.pageURLPathSubstrings.isEmpty || !spec.requiredPageXPaths.isEmpty {
            guard matchesURL || matchesRequiredNode || balance != nil else {
                return .unrecognized
            }
        }

        let (qualifyingMiles, qualifyingMilesTarget) = firstNumberAndTarget(
            in: doc,
            rules: spec.qualifyingMilesXPaths,
            maxValue: 10_000_000
        )
        let (qualifyingSegments, qualifyingSegmentsTarget) = firstNumberAndTarget(
            in: doc,
            rules: spec.qualifyingSegmentsXPaths,
            maxValue: 5_000
        )
        let lifetimeQualifyingMiles = firstNumber(
            in: doc,
            rules: spec.lifetimeQualifyingMilesXPaths,
            maxValue: 100_000_000
        )

        let tierName: String? = {
            for rule in spec.tierNameXPaths {
                for node in doc.nodes(forXPath: rule.xpath) {
                    let raw = extractText(from: node, stripPrefix: rule.stripPrefix)
                    if !raw.isEmpty, let normalized = normalizeTier(raw) {
                        return normalized
                    }
                }
            }
            return nil
        }()

        let memberNumber: String? = {
            for rule in spec.memberNumberXPaths {
                for node in doc.nodes(forXPath: rule.xpath) {
                    let raw = extractText(from: node, stripPrefix: rule.stripPrefix)
                    if let normalized = AirlineAdapterParsingHelpers.normalizeMemberNumber(raw) {
                        return normalized
                    }
                }
            }
            return nil
        }()

        let timeZone = AirlineMileageCatalog.timeZone(for: issuerName)
        var batches: [ParsedMileageExpiryBatch] = []
        var expiryBatchesVerified = false
        var rollingExpiryDate: Date?
        var rollingExpiryNote: String?

        // 1. Multi-row expiry HTML tables via exact row + cell XPaths.
        for tableRule in spec.expiryTableRules {
            if !tableRule.requiredURLPathSubstrings.isEmpty,
               !tableRule.requiredURLPathSubstrings.contains(where: { urlPath.contains($0.lowercased()) }) {
                continue
            }
            let rows = doc.nodes(forXPath: tableRule.rowXPath)
            for row in rows {
                guard let dateNode = (try? row.nodes(forXPath: tableRule.dateCellXPath))?.first,
                      let milesNode = (try? row.nodes(forXPath: tableRule.milesCellXPath))?.first else {
                    continue
                }
                let dateText = normalizeDateCellText(AirlineHTMLDocument.normalizedText(of: dateNode))
                let milesText = AirlineHTMLDocument.normalizedText(of: milesNode)
                guard let date = AirlineJSONParser.parseExpiryDate(dateText, referenceDate: referenceDate, timeZone: timeZone),
                      let miles = AirlineHTMLDocument.pureNumber(from: milesText),
                      miles > 0, miles <= 100_000_000 else {
                    continue
                }
                let extraNote: String
                if let noteXPath = tableRule.noteCellXPath,
                   let noteNode = (try? row.nodes(forXPath: noteXPath))?.first {
                    let nt = AirlineHTMLDocument.normalizedText(of: noteNode)
                    extraNote = nt.isEmpty ? tableRule.defaultNote : "\(tableRule.defaultNote)（\(nt)）"
                } else {
                    extraNote = tableRule.defaultNote
                }
                batches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: extraNote))
            }
            if !batches.isEmpty {
                expiryBatchesVerified = true
                break
            }
        }

        // 2. Single rolling-activity expiry date node (e.g. Hainan `#jfyxq`, Cathay, China Eastern).
        //    When fixed expiry table rows already exist, allocate only the remaining unallocated balance
        //    so fixed + rolling sums never exceed `availableBalance`.
        if let expDate = firstDate(in: doc, rules: spec.rollingExpiryDateXPaths, referenceDate: referenceDate, timeZone: timeZone) {
            expiryBatchesVerified = true
            let note = spec.rollingExpiryNote ?? "滚动保活到期截止日"
            rollingExpiryDate = expDate
            rollingExpiryNote = note
            if let balance, balance > 0, balance <= 100_000_000 {
                let fixedSum = batches.reduce(0.0) { $0 + $1.milesAmount }
                let remaining = max(0, balance - fixedSum)
                if remaining > 0 {
                    batches.append(ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: remaining, note: note))
                }
            }
        }

        // 3. Current-month expiring miles node (e.g. Air China right-nav `.mileage .expire`).
        //    A `0` current-month metric does NOT prove future months have zero expiring miles.
        if let curMonthMiles = firstNumber(in: doc, rules: spec.currentMonthExpiringXPaths, maxValue: 100_000_000),
           curMonthMiles > 0,
           batches.isEmpty,
           let endOfMonth = AirlineAdapterParsingHelpers.endOfCurrentMonth(for: referenceDate, timeZone: timeZone) {
            batches.append(ParsedMileageExpiryBatch(
                expireDate: endOfMonth,
                milesAmount: curMonthMiles,
                note: spec.currentMonthExpiringNote ?? "本月即将到期"
            ))
            expiryBatchesVerified = true
        }

        // 4. Authoritative zero-expiry verification nodes:
        //    - Explicit multi-month `0` metric (`zeroExpiryNumericXPaths`),
        //    - Scoped expiry-table / explicit expiry-empty phrases (`zeroExpiryIndicatorXPaths`), or
        //    - Page-level empty indicators ONLY when the endpoint is a dedicated expiry-only page.
        if let zeroCandidate = firstNumber(in: doc, rules: spec.zeroExpiryNumericXPaths, maxValue: 100_000_000),
           zeroCandidate == 0 {
            expiryBatchesVerified = true
        }
        if !expiryBatchesVerified {
            let matchesExpiryPageURL = spec.expiryPageURLPathSubstrings.contains { urlPath.contains($0.lowercased()) }
            if spec.zeroExpiryIndicatorXPaths.contains(where: { doc.hasNode(xpath: $0) }) {
                expiryBatchesVerified = true
            } else if matchesExpiryPageURL,
                      spec.expiryPageEmptyIndicatorXPaths.contains(where: { doc.hasNode(xpath: $0) }) {
                expiryBatchesVerified = true
            }
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: spec.programName,
            tierName: tierName,
            memberNumber: memberNumber,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingSegmentsTarget: qualifyingSegmentsTarget,
            qualifyingMiles: qualifyingMiles,
            qualifyingMilesTarget: qualifyingMilesTarget,
            lifetimeQualifyingMiles: lifetimeQualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: timeZone),
            expiryBatchesVerified: expiryBatchesVerified || !batches.isEmpty,
            rollingExpiryDate: rollingExpiryDate,
            rollingExpiryNote: rollingExpiryNote
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberNumber != nil)
            ? .parsed(snap)
            : .unrecognized
        #else
        return .unrecognized
        #endif
    }

    #if os(macOS)
    private static func extractText(from node: XMLNode, stripPrefix: String?) -> String {
        let text = AirlineHTMLDocument.normalizedText(of: node)
        guard let prefix = stripPrefix, !prefix.isEmpty else { return text }
        guard let range = text.range(of: prefix) else { return "" }
        return text[range.upperBound...]
            .trimmingCharacters(in: CharacterSet(charactersIn: " :："))
    }

    private static func firstNumber(
        in doc: AirlineHTMLDocument,
        rules: [AirlineHTMLFieldXPath],
        maxValue: Double
    ) -> Double? {
        firstNumberAndTarget(in: doc, rules: rules, maxValue: maxValue).value
    }

    private static func firstNumberAndTarget(
        in doc: AirlineHTMLDocument,
        rules: [AirlineHTMLFieldXPath],
        maxValue: Double
    ) -> (value: Double?, target: Double?) {
        for rule in rules {
            for node in doc.nodes(forXPath: rule.xpath) {
                let text = extractText(from: node, stripPrefix: rule.stripPrefix)
                guard !text.isEmpty else { continue }
                if rule.ratioNumerator {
                    if let ratio = AirlineHTMLDocument.pureRatio(from: text),
                       ratio.numerator >= 0, ratio.numerator <= maxValue {
                        let target = (ratio.denominator > 0 && ratio.denominator <= maxValue) ? ratio.denominator : nil
                        return (ratio.numerator, target)
                    }
                } else if let value = AirlineHTMLDocument.pureNumber(from: text),
                          value >= 0, value <= maxValue {
                    return (value, nil)
                }
            }
        }
        return (nil, nil)
    }

    private static func firstDate(
        in doc: AirlineHTMLDocument,
        rules: [AirlineHTMLFieldXPath],
        referenceDate: Date,
        timeZone: TimeZone
    ) -> Date? {
        for rule in rules {
            for node in doc.nodes(forXPath: rule.xpath) {
                let raw = normalizeDateCellText(extractText(from: node, stripPrefix: rule.stripPrefix))
                guard !raw.isEmpty else { continue }
                if let date = AirlineJSONParser.parseExpiryDate(raw, referenceDate: referenceDate, timeZone: timeZone) {
                    return date
                }
            }
        }
        return nil
    }

    private static func normalizeDateCellText(_ text: String) -> String {
        text.replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-")
            .replacingOccurrences(of: "日", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }
    #endif
}
