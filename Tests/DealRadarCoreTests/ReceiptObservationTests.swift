import Foundation
import Testing
@testable import DealRadarCore

@Suite("Receipt evidence, batch resolution and replica replay")
struct ReceiptObservationTests {
    private let period = "2026-12", time = "2026-12-16T11:00:00Z"
    private typealias Plan = SourceRepository.FactPlan

    private func seed(_ raw: String) throws -> (DatabaseContainer, SourceRepository, WalletRepository, OfferRecord, SourceRecord) {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db)
        let campaign = try OfferRepository(container: db).insertOffer(.init(id: "a", issuer: "Bank", title: "Winter",
            benefit: "Credit", category: .taskCampaign, cadence: "monthly", deadline: "2026-12-31", publishedAt: time))
        let msg = try repo.captureSource(.init(id: "source", kind: .messages, streamKey: "sim", receivedAt: time,
                                              discoverStatus: .done, rawText: raw))
        return (db, repo, WalletRepository(container: db), campaign, msg)
    }

    private func read(_ plans: [Plan], _ repo: SourceRepository, _ msg: SourceRecord) throws {
        try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try repo.commitFacts(plans, source: msg, now: time)
    }

    private func signup(_ card: String? = nil, period: String = "2026-12") -> FactReadItem {
        .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
              summary: "Signup confirmed", period: period, cardLast4: card)
    }

    @Test(arguments: ["、", ", ", "及", " ", "，"])
    func sameValueDoesNotIdentifyAnAction(_ separator: String) throws {
        let a = "上午新增100元", b = "下午新增100元"
        let (_, repo, wallet, offer, msg) = try seed(a + separator + b)
        func delta(_ quote: String) -> Plan {
            .init(fact: .init(src: "B1", category: .progress, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
                summary: "Progress", amount: 100, unit: .cny, progressKind: .delta, period: period, evidenceQuote: quote), target: offer)
        }
        try read([delta(a), delta(b)], repo, msg)
        try read([delta(b), delta(a), delta(a)], repo, msg)
        #expect(try wallet.fetchParticipations().first?.logs.count == 2)
        #expect(try repo.receiptFacts(for: .source(msg.id)).count == 2)
    }

    @Test func oneDebitAcrossTwoDescriptions() throws {
        let (_, repo, wallet, _, msg) = try seed("贵宾厅核销成功，本次已使用1次")
        _ = try wallet.grantEntitlements([.init(id: "pool", family: .allowancePool, issuer: "Bank", title: "贵宾厅", valueDisplay: "5",
            logs: [.init(kind: .grant, deltaMinorUnits: 500, unit: .count, effectiveAt: time, origin: .manualMac)])])
        for label in ["贵宾厅核销成功", "本次已使用1次"] {
            try read([.init(fact: .init(src: "B1", category: .usage, polarity: .confirmed, issuer: "Bank", campaignName: "贵宾厅",
                summary: label, amount: 1, unit: .count, evidenceQuote: label))], repo, msg)
        }
        let pool = try #require(wallet.fetchActiveEntitlements().first)
        #expect(BalanceCalculator.remainingBalance(from: pool.logs)?.minorUnits == 400)
    }

    @Test func contextSurvivesClauseSelection() throws {
        let (_, repo, wallet, offer, msg) = try seed("您的消费返现，10元已到账。已确认奖励资格，预计12月21日发放10元券。")
        let cash = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
            summary: "10元已到账", amount: 10, unit: .cny, period: period, evidenceQuote: "10元已到账")
        let due = FactReadItem(src: "B1", category: .awardPromised, polarity: .expectedFuture, issuer: "Bank", campaignName: "Winter",
            summary: "已确认奖励资格", period: period, rewardKind: .voucher, payoutDeadline: "2026-12-21")
        try read([cash, due].map { Plan(fact: $0, target: offer) }, repo, msg)
        let rows = try wallet.fetchActiveEntitlements()
        #expect(rows.contains { $0.state == .credited })
        #expect(rows.allSatisfy { $0.expectedPayoutDeadline == nil })
    }

    @Test(arguments: [true, false])
    func partialValuesAndRemoteEcho(_ amountFirst: Bool) throws {
        let (db, repo, wallet, offer, msg) = try seed("Winter 截至12月15日新增100元")
        func observation(_ amount: Bool) -> Plan {
            .init(fact: .init(src: "B1", category: .progress, polarity: .confirmed, issuer: "Bank",
                campaignName: amount ? "Winter" : "Winter Campaign", summary: "Spending", amount: amount ? 100 : nil,
                unit: .cny, progressKind: .delta, cutoffDate: amount ? nil : "2026-12-15", period: period), target: offer)
        }
        try read([observation(amountFirst)], repo, msg)
        let first = try #require(wallet.fetchParticipations().first)
        try read([observation(!amountFirst)], repo, msg)
        try SyncApplier(container: db).applyCloudKitBatch(.init(participations: [first]))
        let logs = try #require(wallet.fetchParticipations().first?.logs)
        #expect(logs.count == 1 && logs.first?.id == first.logs.first?.id)
        #expect(logs.first?.value?.minorUnits == 10000 && logs.first?.cutoffDate?.isoString == "2026-12-15")
        let fact = try #require(repo.receiptFacts(for: .source(msg.id)).first)
        #expect(fact.review.fact.amount == 100 && fact.review.fact.cutoffDate == "2026-12-15")
    }

    @Test(arguments: [true, false])
    func contradictoryTargetsStayPending(_ reversed: Bool) throws {
        let (db, repo, wallet, a, msg) = try seed("Winter 报名成功")
        var b = a; b.id = "b"
        let saved = try OfferRepository(container: db).insertOffer(b)
        try read((reversed ? [saved, a] : [a, saved]).map { Plan(fact: signup(), target: $0) }, repo, msg)
        #expect(try wallet.fetchParticipations().isEmpty)
        #expect(try repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first?.candidateOfferIds == ["a", "b"])
    }

    @Test func newlyIdentifiedCardReopensOnlyAutomaticEnrollment() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 2222 报名成功")
        for id in ["1111", "2222"] { try wallet.saveHolding(.init(id: id, kind: .card, institution: "Bank", name: id, last4: id)) }
        try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "1111")
        try read([.init(fact: signup(), target: offer)], repo, msg)
        try read([.init(fact: signup("2222"), target: offer)], repo, msg)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try repo.confirmPendingEnrollment(sourceId: msg.id, pending: pending, offer: offer, periodKey: period, holdingID: "2222")
        let parts = try wallet.fetchParticipations()
        #expect(parts.filter { $0.enrollmentState == .enrolled }.map(\.subjectHoldingId) == ["2222"])
        #expect(parts.first { $0.subjectHoldingId == "1111" }?.trackingEnabled == true)
    }

    @Test(arguments: ["2026-13", "2027-01", "one_time"])
    func invalidPeriodCanBeCorrectedNotCommitted(_ invalid: String) throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 报名成功")
        try read([.init(fact: signup(period: invalid), target: offer)], repo, msg)
        let item = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(throws: WriteConflict.stale("period")) {
            try repo.confirmPendingEnrollment(sourceId: msg.id, pending: item, offer: offer, periodKey: invalid)
        }
        #expect(throws: WriteConflict.stale("period")) {
            try repo.confirmPendingEnrollment(sourceId: msg.id, pending: item, offer: offer, periodKey: period)
        }
        try repo.confirmPendingEnrollment(sourceId: msg.id, pending: item, offer: offer, periodKey: period,
                                          verifiedEnrollmentCycle: .monthly)
        #expect(try wallet.fetchParticipations().map(\.periodKey) == [period])
    }

    @Test(arguments: [true, false])
    func quantityAndCredentialsDescribeTheSameIssuance(_ quantityFirst: Bool) throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 报名成功，已发放两张10元券，券码AA、BB")
        func voucher(_ code: String?) -> Plan {
            .init(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
                summary: "Gift", quantity: code == nil ? 2 : 1, amount: 10, unit: .cny, credentialCode: code,
                period: period, rewardKind: .voucher), target: offer)
        }
        let batch = [voucher(nil)], labels = [voucher("BB"), voucher("AA")]
        try read(quantityFirst ? batch : labels, repo, msg)
        let ids = try wallet.fetchActiveEntitlements().map(\.id).sorted()
        try read([Plan(fact: signup(), target: offer)] + (quantityFirst ? labels : batch), repo, msg)
        try read(labels.reversed(), repo, msg)
        let rows = try wallet.fetchActiveEntitlements()
        #expect(rows.map(\.id).sorted() == ids && rows.compactMap(\.credentialCode).sorted() == ["AA", "BB"])
        #expect(rows.allSatisfy { $0.linkedParticipationId != nil })
    }

    @Test(arguments: ["ecd", "edc", "ced", "cde", "dec", "dce"])
    func firstAwardAndEnrollmentConverge(_ order: String) throws {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db), w = WalletRepository(container: db)
        for c in order {
            let msg = try repo.captureSource(.init(id: String(c), kind: .messages, streamKey: "test", receivedAt: time,
                discoverStatus: .done, rawText: "Winter"))
            let item = c == "e" ? signup() : FactReadItem(src: "B1", category: c == "c" ? .claimUnlocked : .awardDelivered,
                polarity: .confirmed, issuer: "Bank", campaignName: "Winter", summary: "Gift", amount: 10, unit: .cny,
                period: period, rewardKind: .voucher)
            _ = try repo.commitFacts([.init(fact: item)], source: msg)
        }
        let rows = try w.fetchActiveEntitlements(), part = try #require(w.fetchParticipations().first)
        #expect(rows.count == 2 && rows.allSatisfy { $0.linkedParticipationId == part.id })
        #expect(Set(rows.map(\.state)) == [.available, .fulfilled])
    }

    @Test func exactDecisionReservedBeforeMatchingRenamedSiblings() throws {
        let (db, repo, wallet, a, msg) = try seed("Winter 和 Spring 已报名")
        var other = a; other.id = "b"; other.title = "Spring"
        let b = try OfferRepository(container: db).insertOffer(other)
        func spring(_ name: String) -> FactReadItem {
            .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "Bank", campaignName: name,
                  summary: "Enrolled", period: period)
        }
        try read([.init(fact: signup(), unresolved: [a]), .init(fact: spring("Spring"), unresolved: [b])], repo, msg)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first { $0.fact.campaignName == "Winter" })
        _ = try repo.receipts.dismissCampaignFact(sourceId: msg.id, pending: pending)
        try read([.init(fact: spring("Spring 2026"), target: b), .init(fact: signup(), target: a)], repo, msg)
        #expect(try wallet.fetchParticipations().map(\.offerId) == [b.id])
        #expect(try repo.receiptFacts(for: .source(msg.id)).first { $0.id == pending.id }?.decision == .dismissed)
    }

    @Test func normalizedDismissalCannotBeOverwritten() throws {
        let (_, repo, wallet, offer, msg) = try seed("尾号1234 Winter 报名成功")
        try wallet.saveHolding(.init(id: "h", kind: .card, institution: "Bank", name: "Card", last4: "1234"))
        try read([.init(fact: signup("尾号1234", period: " 2026-12 "), unresolved: [offer])], repo, msg)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try repo.receipts.dismissCampaignFact(sourceId: msg.id, pending: pending)
        try read([.init(fact: signup("1234"), target: offer)], repo, msg)
        #expect(try wallet.fetchParticipations().isEmpty)
        #expect(try repo.receiptFacts(for: .source(msg.id)).map(\.decision) == [.dismissed])
    }

    @Test func overlappingBatchAndCodedUnitRetainThreeDistinctIDs() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 已发放3张10元券，其中一张码为 X")
        func grant(_ quantity: Int, code: String? = nil, expiry: String? = nil) -> FactReadItem {
            .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
                  summary: "Issued", quantity: quantity, amount: 10, unit: .cny, credentialCode: code,
                  expiresAt: expiry, period: period, rewardKind: .voucher)
        }
        let plans: [Plan] = [.init(fact: grant(3), target: offer), .init(fact: grant(2, expiry: "2026-12-25"), target: offer),
                             .init(fact: grant(1, code: "X"))]
        try read(plans, repo, msg)
        try read(plans.reversed(), repo, msg)
        let facts = try repo.receiptFacts(for: .source(msg.id))
        #expect(facts.count == 3 && facts.allSatisfy { $0.decision == .applied && $0.offerID == offer.id })
        #expect(Set(facts.flatMap(\.entitlementIDs)).count == 3)
        #expect(try wallet.fetchActiveEntitlements().compactMap(\.credentialCode) == ["X"])
    }

    @Test func oneVerbCanCoverTwoPeriods() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 11月和12月均报名成功，分别新增20元和30元")
        let plans = ["2026-11", period].flatMap { key in
            [Plan(fact: signup(period: key), target: offer), Plan(fact: .init(src: "B1", category: .progress,
                polarity: .confirmed, issuer: "Bank", campaignName: "Winter", summary: "Progress",
                amount: key == period ? 30 : 20, unit: .cny, progressKind: .delta, period: key), target: offer)]
        }
        try read(Array(plans.prefix(2)), repo, msg)
        try read(plans.reversed(), repo, msg)
        let rows = try wallet.fetchParticipations().sorted { $0.periodKey < $1.periodKey }
        #expect(rows.filter { $0.enrollmentState == .enrolled }.map(\.periodKey) == ["2026-11", period])
        #expect(rows.flatMap(\.logs).compactMap { $0.value?.minorUnits } == [2000, 3000])
    }

    private func gift(_ offer: OfferRecord, code: String? = nil, count: Int = 1, date: String? = nil,
                      key: String = "2026-12", quote: String? = nil, card: String? = nil) -> Plan {
        .init(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
            summary: "Gift", quantity: count, amount: 10, unit: .cny, credentialCode: code, expiresAt: date,
            period: key, cardLast4: card, rewardKind: .voucher, evidenceQuote: quote), target: offer)
    }

    @Test(arguments: [true, false]) func separateTermsDoNotOverwriteEachOther(_ grouped: Bool) throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 已发放两张券，第一张12月21日到期，第二张12月31日到期")
        if grouped { try read([gift(offer, count: 2)], repo, msg) }
        let a = gift(offer, date: "2026-12-21", quote: "第一张12月21日到期")
        let b = gift(offer, date: "2026-12-31", quote: "第二张12月31日到期")
        try read([b, a], repo, msg)
        try read([a], repo, msg)
        #expect(try wallet.fetchActiveEntitlements().compactMap(\.expiresAt).sorted() == ["2026-12-21", "2026-12-31"])
    }

    @Test(arguments: [true, false]) func correctedOrIgnoredMonthSurvivesReanalysis(_ ignore: Bool) throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 12月已发放一张券")
        let invalid = gift(offer, key: "2026-13")
        try read([invalid], repo, msg)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        if ignore { _ = try repo.receipts.dismissCampaignFact(sourceId: msg.id, pending: pending) }
        else { try repo.confirmPendingCampaignFact(sourceId: msg.id, pending: pending, offer: offer, periodKey: period) }
        try read([gift(offer)], repo, msg)
        try read([invalid], repo, msg)
        #expect(try wallet.fetchActiveEntitlements().count == (ignore ? 0 : 1))
        #expect(try repo.receiptFacts(for: .source(msg.id)).count == 1)
    }

    @Test func weakerObservationCannotRemoveReviewConstraints() throws {
        let (_, repo, _, offer, msg) = try seed("Winter 11月尾号6789报名成功")
        try read([.init(fact: signup("6789", period: "2026-11"), unresolved: [offer])], repo, msg)
        try read([.init(fact: signup(period: "2026-11"), unresolved: [offer])], repo, msg)
        let item = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(item.fact.cardLast4 == "6789")
        #expect(throws: WriteConflict.stale("holding")) {
            try repo.confirmPendingEnrollment(sourceId: msg.id, pending: item, offer: offer, periodKey: "2026-11")
        }
    }

    @Test(arguments: [true, false]) func usedAnonymousUnitRequiresExplicitPairing(_ reverse: Bool) throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 已发放两张券，券码AAA和BBB")
        try read([gift(offer, count: 2)], repo, msg)
        let first = try #require(wallet.fetchActiveEntitlements().first)
        _ = try wallet.recordEntitlementUse(entitlementId: first.id, entry: .init(kind: .use, deltaMinorUnits: -100,
            unit: .count, effectiveAt: time, origin: .manualIphone))
        for code in (reverse ? ["BBB", "AAA"] : ["AAA", "BBB"]) { try read([gift(offer, code: code)], repo, msg) }
        let units = try wallet.fetchActiveEntitlements()
        #expect(units.count == 2 && units.allSatisfy { $0.credentialCode == nil && $0.rewardMetadata.pairing?.codes == ["AAA", "BBB"] })
        #expect(try repo.fetchSourcesWithPendingFacts().isEmpty)
        let available = try #require(units.first { $0.isRedeemableVoucher })
        try wallet.pairVoucherCode("BBB", basedOn: available)
        #expect(throws: WriteConflict.stale("credential")) { try wallet.pairVoucherCode("AAA", basedOn: available) }
        try read([gift(offer, code: "AAA"), gift(offer, code: "BBB")], repo, msg)
        let after = try wallet.fetchActiveEntitlements()
        #expect(after.count == 2 && after.allSatisfy { $0.rewardMetadata.pairing == nil })
        #expect(after.first { $0.id == first.id }?.credentialCode == "AAA")
        let saved = try #require(after.first { $0.isRedeemableVoucher })
        #expect(saved.credentialCode == "BBB")
        let merged = after.map { row in
            SyncMergeRules.mergeEntitlement(local: row, remote: units.first { $0.id == row.id }!)
        }
        #expect(merged.allSatisfy { $0.credentialCode == nil && $0.rewardMetadata.pairing == nil })
        let peer = try DatabaseContainer(inMemory: true)
        try SyncApplier(container: peer).applyCloudKitBatch(.init(entitlements: merged))
        let synced = try #require(try WalletRepository(container: peer).fetchEntitlement(id: saved.id))
        #expect(synced.credentialCode == "BBB" && synced.rewardMetadata.pairing == nil)
    }

    @Test func incomparableCredentialScopesDoNotAbortSiblings() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 已发放两张10元券，同码X和独立Y")
        for card in ["1234", "6789"] {
            try wallet.saveHolding(.init(id: card, kind: .card, institution: "Bank", name: card, last4: card))
            _ = try wallet.grantEntitlements([.init(id: card, family: .voucherInstance, issuer: "Bank", title: "Winter",
                valueDisplay: "10", credentialCode: "X", linkedHoldingIds: [card], state: .available)])
        }
        let plans = [gift(offer, code: "X"), gift(offer, code: "Y")]
        try read(plans, repo, msg)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(pending.candidateEntitlementIds.sorted() == ["1234", "6789"])
        #expect(try wallet.fetchActiveEntitlements().compactMap(\.credentialCode).sorted() == ["X", "X", "Y"])
        let chosen = try #require(try wallet.fetchEntitlement(id: "6789"))
        try repo.confirmVoucherMatch(pending, basedOn: chosen)
        #expect(throws: WriteConflict.stale("receipt")) { try repo.confirmVoucherMatch(pending, basedOn: chosen) }
        try read(plans.reversed(), repo, msg)
        #expect(try wallet.fetchActiveEntitlements().count == 3)
        #expect(try repo.receiptFacts(for: .entitlement(chosen.id)).map(\.decision) == [.applied])
        #expect(try repo.fetchSourcesWithPendingFacts().isEmpty)
    }

    @Test func sharedCodeCanBeSupplementedOnDistinctCards() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 尾号1234获赠10元券X，尾号6789获赠10元券X")
        let cards = ["1234", "6789"]
        for id in cards { try wallet.saveHolding(.init(id: id, kind: .card, institution: "Bank", name: id, last4: id)) }
        try read(cards.map { gift(offer, card: $0) }, repo, msg)
        try read(cards.reversed().map { gift(offer, code: "X", card: $0) }, repo, msg)
        let grants = try wallet.fetchActiveEntitlements()
        #expect(grants.compactMap(\.credentialCode) == ["X", "X"])
        #expect(grants.flatMap(\.linkedHoldingIds).sorted() == cards)
    }

    @Test func correctionWithdrawsOnlyAffectedPosting() throws {
        let (_, repo, wallet, offer, msg) = try seed("Winter 尾号6789 报名成功，新增40元，获赠10元券")
        for id in ["1234", "6789"] { try wallet.saveHolding(.init(id: id, kind: .card, institution: "Bank", name: id, last4: id)) }
        try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "1234")
        func actions(_ card: String?) -> [Plan] {
            [.init(fact: signup(card), target: offer), gift(offer, card: card),
             .init(fact: .init(src: "B1", category: .progress, polarity: .confirmed, issuer: "Bank", campaignName: "Winter",
                 summary: "Delta", amount: 40, unit: .cny, progressKind: .delta, period: period, cardLast4: card), target: offer)]
        }
        try read(actions(nil), repo, msg)
        let stale = try #require(wallet.fetchParticipations().first)
        let id = try #require(wallet.fetchActiveEntitlements().first?.id)
        try read(actions("6789"), repo, msg)
        try read(actions(nil), repo, msg)
        let old = try #require(wallet.fetchParticipations().first)
        #expect(old.enrollmentState == .notEnrolled && old.logs.allSatisfy { $0.deletedAt != nil })
        #expect(old.userFieldTimestamps["enrollment_state"] == nil)
        #expect(SyncMergeRules.mergeParticipation(local: stale, remote: old).enrollmentState == .notEnrolled)
        let pending = try #require(repo.fetchSourcesWithPendingFacts().first?.pendingFacts)
        #expect(pending.count == 3 && pending.allSatisfy { $0.fact.cardLast4 == "6789" })
        for item in pending {
            let base = try wallet.fetchParticipation(offerId: offer.id, periodKey: period, subjectHoldingId: "6789")
            if item.fact.category == .enrollment {
                try repo.confirmPendingEnrollment(sourceId: msg.id, pending: item, offer: offer, periodKey: period, holdingID: "6789", basedOn: base)
            } else {
                try repo.confirmPendingCampaignFact(sourceId: msg.id, pending: item, offer: offer, periodKey: period, holdingID: "6789", basedOn: base)
            }
        }
        try read(actions("6789"), repo, msg)
        let parts = try wallet.fetchParticipations()
        #expect(parts.filter { $0.enrollmentState == .enrolled }.map(\.subjectHoldingId) == ["6789"])
        #expect(parts.flatMap(\.logs).filter { $0.deletedAt == nil }.count == 1)
        let grants = try wallet.fetchActiveEntitlements()
        #expect(grants.map(\.id) == [id] && grants.first?.linkedHoldingIds == ["6789"])
    }

    @Test func ambiguousAchievementNeverSeedsAnotherCampaign() throws {
        let (db, repo, wallet, a, msg) = try seed("1111 已报名 Winter；2222 已报名 Winter；已达标")
        let offers = OfferRepository(container: db)
        var other = a; other.id = "b"
        let b = try offers.insertOffer(other)
        for id in ["1111", "2222"] { try wallet.saveHolding(.init(id: id, kind: .card, institution: "Bank", name: id, last4: id)) }
        let achieved = FactReadItem(src: "B1", category: .achievement, polarity: .confirmed, issuer: "Bank",
                                    campaignName: "Winter", summary: "Achieved", period: period)
        try read([.init(fact: achieved), .init(fact: signup("1111"), target: a), .init(fact: signup("2222"), target: b)], repo, msg)
        #expect(try offers.fetchActiveOffers().count == 2)
        #expect(try repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first?.candidateOfferIds == ["a", "b"])
    }
}
