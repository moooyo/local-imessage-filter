import Foundation
import Testing
@testable import DealRadarCore

@Suite("Current discovery versus historical offers")
struct DiscoveryPolicyTests {
    @Test func defaultFeedUsesBusinessDatesAndChronologicalInstants() throws {
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-01T16:00:00Z"))
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let card = HoldingRecord(kind: .card, institution: "Bank", name: "Card")
        let fixtures = [
            ("first", "2026-12-01T07:59:59+08:00", "2026-12-01"),
            ("second", "2026-12-01T00:00:00Z", "2026-12-02"),
            ("third", "2026-12-01T00:00:00.900Z", "2026-12-02"),
            ("fourth", "2026-12-01T00:00:01Z", "2026-12-01T15:59:59Z"),
        ]
        for (id, posted, deadline) in fixtures {
            try repo.insertOffer(.init(id: id, issuer: "Bank", title: "Coffee", benefit: "10", category: .directDiscount,
                                       deadline: deadline, isFavorite: true, publishedAt: posted))
        }
        let stored = try repo.fetchActiveOffers()
        #expect(stored.map(\.id) == ["fourth", "third", "second", "first"])
        let engine = LocalSearchEngine(offers: stored)
        for scope in [OfferScope.discovery, .favorites] {
            let results = engine.search(query: "", scope: scope, holdings: [card], now: now)
            #expect(results.map(\.offer.id) == ["third", "second"])
        }
        #expect(engine.search(query: "", scope: .global, now: now).map(\.offer.id) == stored.map(\.id))
    }

    @Test func exclusionsArePerCardAndARegionCannotSupplyTheBranchOfAnotherCard() {
        let card = HoldingRecord(kind: .card, institution: "招行", name: "商务卡", network: .unionpay, tier: .gold, region: "上海")
        let alternate = HoldingRecord(kind: .card, institution: "招行", name: "经典白", network: .visa, tier: .platinum, region: "北京")
        let personal = HoldingRecord(kind: .region, institution: "Profile", name: "北京")
        func status(_ clause: SingleCardClause, _ exclusions: [String] = [], _ others: [HoldingRecord] = []) -> FitStatus {
            FitEvaluator.evaluate(predicate: .init(clauses: [clause], exclusions: exclusions),
                                  holdings: [card, personal] + others, catalogInitialized: true)
        }
        #expect(status(.init(bank: "招行"), ["不含商务卡"]) == .ineligible)
        #expect(status(.init(bank: "招行"), ["商务卡除外"], [alternate]) == .eligible)
        #expect(status(.init(bank: "招行", network: .visa)) == .pending)
        #expect(status(.init(bank: "招行", minTier: .platinum)) == .pending)
        #expect(status(.init(bank: "招行", region: "北京")) == .pending)
        #expect(status(.init(bank: "招行", region: "北京"), [], [alternate]) == .eligible)
        #expect(status(.init(bank: "招行", network: .unionpay, minTier: .platinum), [], [alternate]) == .pending)
        #expect(status(.init(bank: "招行", network: .visa, minTier: .platinum), [], [alternate]) == .eligible)
    }
}
