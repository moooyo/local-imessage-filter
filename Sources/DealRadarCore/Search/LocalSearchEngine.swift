import Foundation
import NaturalLanguage

public enum SearchTokenFilter: Hashable, Sendable {
    case issuer(String)
    case category(OfferCategory)
    case favoriteOnly
    case fitStatus(FitStatus)
}

public struct SearchHit: Equatable, Sendable {
    public let offer: OfferRecord
    public let score: Double

    public init(offer: OfferRecord, score: Double) {
        self.offer = offer
        self.score = score
    }
}

/// Offline in-memory search engine for personal libraries (1,000–5,000 offers in 1–3 ms).
/// Combines Apple `NLTokenizer`, `CFStringTransform` Pinyin (full + initials) and Simplified/Traditional
/// normalization, `IssuerRegistry` alias expansion, and a compact domain synonym table.
public final class LocalSearchEngine: @unchecked Sendable {
    public static let domainSynonyms: [[String]] = [
        ["贵宾厅", "龙腾", "休息室", "机场贵宾", "lounge"],
        ["加油", "中石化", "中石油", "油卡", "易捷"],
        ["立减金", "立减", "满减", "微信立减金"],
        ["返现", "刷卡金", "消费返现", "境外返现", "cashback"],
        ["里程", "积分", "航空里程", "亚万", "知音"],
        ["咖啡", "星巴克", "瑞幸", "奶茶"],
        ["接送机", "接机", "送机", "出行"],
        ["酒店", "万豪", "希尔顿", "洲际", "住二送一"],
        ["办卡", "首刷", "新户礼", "开卡礼"],
    ]

    private static let normalizedSynonymsByTerm: [String: [String]] = {
        var map: [String: [String]] = [:]
        for group in domainSynonyms {
            let normalizedGroup = group.map { toSimplifiedLower($0) }
            for term in normalizedGroup {
                map[term, default: []].append(contentsOf: normalizedGroup)
            }
        }
        return map
    }()

    private struct PreparedQueryTerm {
        let text: String
        let providerKey: String
        let synonyms: [String]
        let isPinyinEligible: Bool
    }

    private struct IndexedOffer {
        let offer: OfferRecord
        let simplifiedLower: String
        let pinyinFull: String
        let pinyinInitials: String
        let titleLower: String
        let issuerLower: String
        let providerKeys: Set<String>
    }

    private let lock = NSLock()
    private var index: [IndexedOffer] = []

    public init(offers: [OfferRecord] = []) {
        rebuild(with: offers)
    }

    public func rebuild(with offers: [OfferRecord]) {
        let built = offers
            .filter { $0.deletedAt == nil }
            .map { buildEntry(for: $0) }
        lock.withLock {
            self.index = built
        }
    }

    public func search(
        query: String,
        tokens: [SearchTokenFilter] = [],
        scope: OfferScope = .global,
        holdings: [HoldingRecord] = [],
        catalogInitialized: Bool = false,
        includeIneligible: Bool = false,
        now: Date = Date()
    ) -> [SearchHit] {
        let snapshot = lock.withLock { self.index }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryTerms: [PreparedQueryTerm] = tokenizeQuery(trimmed).map { term in
            PreparedQueryTerm(
                text: term,
                providerKey: IssuerRegistry.canonicalKey(for: term),
                synonyms: Self.normalizedSynonymsByTerm[term] ?? [],
                isPinyinEligible: term.allSatisfy(\.isASCII) && term.count >= 2
            )
        }
        let hasFitToken = tokens.contains {
            if case .fitStatus = $0 { return true }
            return false
        }

        var hits: [SearchHit] = []
        for entry in snapshot {
            let offer = entry.offer
            let precomputedFit: FitStatus? = (hasFitToken && offer.isDismissed == (scope == .dismissed))
                ? FitEvaluator.evaluate(
                    offer: offer,
                    holdings: holdings,
                    catalogInitialized: catalogInitialized
                )
                : nil

            guard OfferVisibility.includes(
                offer,
                scope: scope,
                holdings: holdings,
                catalogInitialized: catalogInitialized,
                includeIneligible: includeIneligible,
                providerKeys: entry.providerKeys,
                now: now,
                evaluatedFit: precomputedFit
            ) else { continue }
            if !matchesTokenFilters(
                entry: entry,
                tokens: tokens,
                holdings: holdings,
                catalogInitialized: catalogInitialized,
                evaluatedFit: precomputedFit
            ) {
                continue
            }

            if queryTerms.isEmpty {
                hits.append(SearchHit(offer: offer, score: 1.0))
                continue
            }

            var totalScore = 0.0
            var matchedAll = true
            for term in queryTerms {
                let termScore = scoreTerm(term, against: entry)
                if termScore <= 0 {
                    matchedAll = false
                    break
                }
                totalScore += termScore
            }

            if matchedAll {
                if offer.isFavorite { totalScore += 2.0 }
                hits.append(SearchHit(offer: offer, score: totalScore))
            }
        }

        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let left = FieldClock.key(lhs.offer.publishedAt), right = FieldClock.key(rhs.offer.publishedAt)
            return left == right ? lhs.offer.id < rhs.offer.id : left > right
        }
    }

    // MARK: - Normalization & Tokenization

    public static func toSimplifiedLower(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Traditional-Simplified" as CFString, false)
        return (mutable as String).lowercased()
    }

    public static func toPinyin(_ text: String) -> (full: String, initials: String) {
        // Normalize common Chinese bank polyphone "行" (háng vs. default CFStringTransform xíng)
        // so queries like "zhaohang", "gonghang", "yinhang" match reliably.
        let polyphoneFixed = text
            .replacingOccurrences(of: "银行", with: "银航")
            .replacingOccurrences(of: "招行", with: "招航")
            .replacingOccurrences(of: "工行", with: "工航")
            .replacingOccurrences(of: "建行", with: "建航")
            .replacingOccurrences(of: "农行", with: "农航")
            .replacingOccurrences(of: "中行", with: "中航")
            .replacingOccurrences(of: "交行", with: "交航")
            .replacingOccurrences(of: "上行", with: "上航")
        let mutable = NSMutableString(string: polyphoneFixed)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()
        let words = latin.split { !$0.isLetter && !$0.isNumber }
        let full = words.joined()
        let initials = words.compactMap(\.first).map(String.init).joined()
        return (full, initials)
    }

    private func buildEntry(for offer: OfferRecord) -> IndexedOffer {
        let currentCanonicalIssuer = IssuerRegistry.canonicalName(for: offer.issuer)
        let providerKeys = OfferVisibility.providerKeys(for: offer)
        let aliasStrings = IssuerRegistry.aliases(for: currentCanonicalIssuer).joined(separator: " ")
        let providerNames = providerKeys
            .compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0)?.canonicalName }
            .sorted()
            .joined(separator: " ")
        let paymentChannel = offer.planningRules?.paymentChannel ?? ""
        let rawBlob = [
            offer.issuer,
            currentCanonicalIssuer,
            aliasStrings,
            providerNames,
            paymentChannel,
            offer.title,
            offer.benefit,
            offer.cadence ?? "",
            offer.path ?? "",
            offer.userNotes ?? "",
            offer.evidence.map(\.note).joined(separator: " "),
        ].joined(separator: " ")

        let simplified = Self.toSimplifiedLower(rawBlob)
        let titleSimple = Self.toSimplifiedLower("\(offer.issuer) \(currentCanonicalIssuer) \(offer.title)")
        let issuerSimple = Self.toSimplifiedLower("\(offer.issuer) \(currentCanonicalIssuer) \(aliasStrings)")
        let py = Self.toPinyin(
            "\(offer.issuer) \(currentCanonicalIssuer) \(aliasStrings) \(providerNames) \(paymentChannel) \(offer.title) \(offer.benefit)"
        )

        return IndexedOffer(
            offer: offer,
            simplifiedLower: simplified,
            pinyinFull: py.full,
            pinyinInitials: py.initials,
            titleLower: titleSimple,
            issuerLower: issuerSimple,
            providerKeys: providerKeys
        )
    }

    private func tokenizeQuery(_ query: String) -> [String] {
        guard !query.isEmpty else { return [] }
        let simplified = Self.toSimplifiedLower(query)
        let whitespaceParts = simplified.split(whereSeparator: \.isWhitespace).map(String.init)
        var terms: [String] = []

        for part in whitespaceParts {
            // Keep short 1–4 char tokens intact so 2-char CJK like "招行", "返现", "油卡" or ASCII "cmb" match directly.
            if part.count <= 4 || part.allSatisfy(\.isASCII) {
                terms.append(part)
                continue
            }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = part
            var subTokens: [String] = []
            tokenizer.enumerateTokens(in: part.startIndex..<part.endIndex) { range, _ in
                let tok = String(part[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tok.isEmpty { subTokens.append(tok) }
                return true
            }
            if subTokens.isEmpty {
                terms.append(part)
            } else {
                terms.append(contentsOf: subTokens)
            }
        }
        return terms
    }

    private func scoreTerm(_ term: PreparedQueryTerm, against entry: IndexedOffer) -> Double {
        var best = 0.0

        // 1. Direct substring match (title / issuer / full text)
        if entry.issuerLower.contains(term.text) {
            best = max(best, 30.0)
        } else if entry.titleLower.contains(term.text) {
            best = max(best, 25.0)
        } else if entry.simplifiedLower.contains(term.text) {
            best = max(best, 15.0)
        }

        // 2. Unified indexed provider key match (covers issuer aliases, payment channels, fit banks, and explicit keys)
        if !term.providerKey.isEmpty && entry.providerKeys.contains(term.providerKey) {
            best = max(best, 28.0)
        }

        // 3. Domain synonym expansion (e.g., "贵宾厅" <-> "龙腾", "加油" <-> "中石化")
        if !term.synonyms.isEmpty {
            for norm in term.synonyms {
                if entry.titleLower.contains(norm) {
                    best = max(best, 20.0)
                    break
                } else if entry.simplifiedLower.contains(norm) {
                    best = max(best, 12.0)
                    break
                }
            }
        }

        // 4. ASCII Pinyin full / initial match (e.g., "zhaohang", "zh", "fanxian", "fx")
        if term.isPinyinEligible {
            if entry.pinyinFull.contains(term.text) {
                best = max(best, 18.0)
            } else if entry.pinyinInitials.contains(term.text) {
                best = max(best, 14.0)
            }
        }

        return best
    }

    private func matchesTokenFilters(
        entry: IndexedOffer,
        tokens: [SearchTokenFilter],
        holdings: [HoldingRecord],
        catalogInitialized: Bool,
        evaluatedFit: FitStatus?
    ) -> Bool {
        let offer = entry.offer
        for token in tokens {
            switch token {
            case .issuer(let raw):
                let key = IssuerRegistry.canonicalKey(for: raw)
                if key.isEmpty || !entry.providerKeys.contains(key) {
                    return false
                }
            case .category(let cat):
                if offer.category != cat { return false }
            case .favoriteOnly:
                if !offer.isFavorite { return false }
            case .fitStatus(let expected):
                let actual = evaluatedFit ?? FitEvaluator.evaluate(
                    offer: offer,
                    holdings: holdings,
                    catalogInitialized: catalogInitialized
                )
                if actual != expected { return false }
            }
        }
        return true
    }
}
