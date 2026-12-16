import Foundation
import Testing
@testable import DealRadarCore

@Suite("Voucher review boundaries")
struct VoucherGroupReviewTests {
    private let t = "2026-12-15T10:00:00Z"
    private struct Library {
        let database: DatabaseContainer
        let offers: OfferRepository
        let wallet: WalletRepository
        let sources: SourceRepository

        init() throws {
            database = try DatabaseContainer(inMemory: true)
            offers = OfferRepository(container: database)
            wallet = WalletRepository(container: database)
            sources = SourceRepository(container: database)
        }

        func rows() throws -> [EntitlementRecord] {
            try wallet.fetchActiveEntitlements().sorted { $0.id < $1.id }
        }
    }

    private func submit(_ lib: Library, _ labels: [String], count: Int = 3, polarity: FactPolarity = .confirmed,
                        source: String = "s", expiry: String? = "2026-12-21") throws {
        let message = try lib.sources.captureSource(.init(id: source, kind: .messages, streamKey: "test", upstreamId: source,
            receivedAt: t, discoverStatus: .done, rawText: "已发放\(count)张券 A B C"))
        let values: [String?] = labels.isEmpty ? [nil] : labels
        let plans = values.map { code in
            SourceRepository.FactPlan(fact: .init(src: "B1", category: .awardDelivered, polarity: polarity, issuer: "Bank",
                summary: "Gift", quantity: code == nil ? count : 1, amount: 10, unit: .cny, credentialCode: code,
                expiresAt: expiry, rewardKind: .voucher))
        }
        try lib.sources.markSourceLaneStatus(sourceId: source, factStatus: .pending)
        _ = try lib.sources.commitFacts(plans, source: message, now: t)
    }

    private func useFirst(_ lib: Library) throws {
        _ = try lib.wallet.recordEntitlementUse(entitlementId: lib.rows()[0].id,
            entry: .init(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t, origin: .manualMac))
    }

    @Test(arguments: [FactPolarity.expectedFuture, .attributedOther, .negatedOrFailed])
    func rejectedObservationsCannotSeedPairing(_ polarity: FactPolarity) throws {
        let lib = try Library()
        try submit(lib, [])
        try useFirst(lib)
        let original = try lib.rows()
        try submit(lib, ["A", "B"], polarity: polarity)
        #expect(try lib.rows() == original)
        try submit(lib, ["C"])
        #expect(try lib.rows().allSatisfy { $0.rewardMetadata.pairing?.codes == ["C"] })
    }

    @Test func replicatedGroupSnapshotAndNoOpReplay() throws {
        let lib = try Library()
        try submit(lib, [])
        try useFirst(lib)
        try submit(lib, ["B", "A", "C", "A"])
        let rows = try lib.rows()
        // Every surviving member holds the identical atomic group snapshot (no single-owner SPOF).
        #expect(rows.compactMap { $0.rewardMetadata.voucherGroup }.count == 3)
        #expect(Set(rows.compactMap { $0.rewardMetadata.voucherGroup?.revision }).count == 1)
        #expect(rows.allSatisfy { $0.rewardMetadata.pairing?.codes == ["A", "B", "C"] })
        try submit(lib, ["C", "B", "A"])
        #expect(try lib.rows() == rows)
    }

    @Test(arguments: [true, false]) func codeSpecificExpiryFollowsTheDecision(_ pairFirst: Bool) throws {
        let lib = try Library()
        try submit(lib, [], expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A", "B", "C"], expiry: nil)
        if !pairFirst {
            try submit(lib, ["B"])
            #expect(try lib.rows().allSatisfy { $0.expiresAt == nil })
        }
        try lib.wallet.pairVoucherCode("C", basedOn: lib.rows()[0], now: t)
        try lib.wallet.pairVoucherCode("B", basedOn: lib.rows()[2], now: t)
        if pairFirst { try submit(lib, ["B"]) }
        let rows = try lib.rows()
        #expect(rows.map(\.expiresAt) == [nil, nil, "2026-12-21"])
        #expect(try lib.wallet.fetchActiveEntitlements().first?.credentialCode == "B")
        try submit(lib, ["B"])
        #expect(try lib.rows() == rows)
        #expect(rows.allSatisfy { $0.storedExpiry == nil })
    }

    @Test func codeSpecificExpiryNeverOverridesUserLockedExpiry() throws {
        let lib = try Library()
        try submit(lib, [], expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A", "B", "C"], expiry: nil)
        try lib.wallet.pairVoucherCode("A", basedOn: lib.rows()[2], now: t)
        try submit(lib, ["A"], expiry: "2026-12-19")
        #expect(try lib.rows()[2].expiresAt == "2026-12-19")

        // User explicitly locks/clears expiry on the row; later evidence must not override it.
        var manual = try lib.rows()[2]
        manual.expiresAt = "2026-12-18"
        manual.userFieldTimestamps["expires_at"] = "2026-12-15T11:00:00Z"
        try lib.database.writer.write { try manual.update($0) }
        #expect(try lib.rows()[2].expiresAt == "2026-12-18")

        manual.expiresAt = nil
        manual.userFieldTimestamps["expires_at"] = "2026-12-15T12:00:00Z"
        try lib.database.writer.write { try manual.update($0) }
        #expect(try lib.rows()[2].expiresAt == nil)
        try submit(lib, ["A"], expiry: "2026-12-20")
        #expect(try lib.rows()[2].expiresAt == nil)
    }

    @Test func secondReceiptCannotWriteASecondCode() throws {
        let lib = try Library()
        try submit(lib, [], expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A", "B", "C"], expiry: nil)
        let id = try lib.rows()[1].id
        let muted = try lib.wallet.setEntitlementMuted(entitlementId: id, muted: true)
        #expect(try muted == lib.wallet.fetchEntitlement(id: id))
        try lib.wallet.pairVoucherCode("B", basedOn: muted, now: t)
        try submit(lib, ["B"], count: 1, source: "another", expiry: nil)
        try submit(lib, ["B"], count: 1, source: "another")
        let rows = try lib.rows()
        #expect(rows.allSatisfy { $0.storedCode == nil })
        #expect(rows[0].rewardMetadata.pairing?.codes == ["A", "C"])
        #expect(rows[1].credentialCode == "B" && rows[1].expiresAt == "2026-12-21")
        #expect(rows[2].rewardMetadata.pairing?.codes == ["A", "C"])
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t, origin: .manualMac)
        let used = try lib.wallet.recordEntitlementUse(entitlementId: id, entry: use)
        #expect(try used == lib.wallet.fetchEntitlement(id: id))
        let undone = try lib.wallet.softDeleteEntitlementLog(entitlementId: id, logId: use.id)
        #expect(try undone == lib.wallet.fetchEntitlement(id: id))
    }

    @Test(arguments: [true, false]) func completeLateCodeReview(_ independent: Bool) throws {
        let lib = try Library()
        try submit(lib, ["A"], count: 1, source: "first")
        try submit(lib, [], count: 1)
        try submit(lib, ["A"], count: 1)
        let item = try #require(lib.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(item.candidateEntitlementIds.count == 2)
        let chosen = try #require(lib.rows().first { ($0.credentialCode == nil) == independent })
        try lib.sources.confirmVoucherMatch(item, basedOn: chosen, now: t)
        try submit(lib, ["A"], count: 1)
        let rows = try lib.rows()
        #expect(rows.count == (independent ? 2 : 1))
        #expect(rows.allSatisfy { $0.credentialCode == "A" })
        #expect(try lib.sources.fetchSourcesWithPendingFacts().isEmpty)
        #expect(try lib.sources.receiptFacts(for: .source("s")).first?.entitlementIDs == [chosen.id])
        #expect(throws: WriteConflict.stale("receipt")) { try lib.sources.confirmVoucherMatch(item, basedOn: chosen) }
    }

    // MARK: - Single-Mac Voucher Deletion / Purge & Strict 1A Invariants

    @Test func purgingFormerFirstMemberPreservesSurvivorsAndBlocksDeletedCodeResurrection() throws {
        let lib = try Library()
        try submit(lib, [], expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A", "B", "C"], expiry: nil)
        try submit(lib, ["B"], expiry: "2026-12-21")
        try submit(lib, ["C"], expiry: "2026-12-25")

        let initial = try lib.rows()
        try lib.wallet.pairVoucherCode("A", basedOn: initial[0], now: t)
        try lib.wallet.pairVoucherCode("B", basedOn: lib.rows()[1], now: "2026-12-15T10:01:00Z")
        // Third unit auto-deduced to C during explicit pairing with all members present.
        let paired = try lib.rows()
        #expect(paired.map(\.credentialCode) == ["A", "B", "C"])
        #expect(paired.map(\.expiresAt) == [nil, "2026-12-21", "2026-12-25"])

        // Hard-delete former members.first (holding code A).
        try lib.wallet.purgeEntitlement(id: paired[0].id, now: "2026-12-15T10:05:00Z")
        let survivors = try lib.rows()
        #expect(survivors.count == 2)
        #expect(survivors.map(\.credentialCode) == ["B", "C"])
        #expect(survivors.map(\.expiresAt) == ["2026-12-21", "2026-12-25"])
        #expect(survivors.allSatisfy { $0.rewardMetadata.voucherGroup?.codes == ["B", "C"] })
        #expect(survivors.allSatisfy { $0.rewardMetadata.voucherGroup?.retiredCodes == ["A"] })

        // Replaying the original source or a duplicate SMS with deleted code A must NOT resurrect A.
        try submit(lib, ["A", "B", "C"], expiry: "2026-12-22")
        try submit(lib, ["A"], count: 1, source: "dup-sms", expiry: "2026-12-22")
        let afterReplay = try lib.rows()
        #expect(afterReplay.count == 2)
        #expect(afterReplay.map(\.credentialCode) == ["B", "C"])

        // Purging the last remaining members removes the relation completely (Q3).
        try lib.wallet.purgeEntitlement(id: afterReplay[0].id, now: "2026-12-15T10:06:00Z")
        #expect(try lib.rows().map(\.credentialCode) == ["C"])
        try lib.wallet.purgeEntitlement(id: afterReplay[1].id, now: "2026-12-15T10:07:00Z")
        #expect(try lib.rows().isEmpty)
    }

    @Test func deletingNonOwnerDoesNotBrickGroupAndEnforcesStrict1ANonAutoPairing() throws {
        let lib = try Library()
        try submit(lib, [], count: 2, expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A"], count: 1, expiry: "2026-12-21")

        // 2 units, 1 unassigned candidate code "A" with expiry evidence.
        let before = try lib.rows()
        #expect(before.count == 2)
        #expect(before.allSatisfy { $0.credentialCode == nil && $0.expiresAt == nil })
        #expect(before.allSatisfy { $0.rewardMetadata.pairing?.codes == ["A"] })

        // Delete the non-owner unassigned member -> 1 surviving unit + 1 remaining candidate code "A".
        // Strict 1A: MUST NOT auto-pair, show redeemable code, or schedule expiry reminders.
        try lib.wallet.purgeEntitlement(id: before[1].id, now: "2026-12-15T10:05:00Z")
        let after = try lib.rows()
        #expect(after.count == 1)
        #expect(after[0].credentialCode == nil)
        #expect(after[0].expiresAt == nil)
        #expect(after[0].rewardMetadata.pairing?.codes == ["A"])
        #expect(after[0].rewardMetadata.pairing?.entitlementIDs == [after[0].id])

        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let nowDate = try #require(ISO8601Timestamp.date(from: t))
        let reminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: after,
            now: nowDate, horizonDays: 30, localTimeZone: tz
        )
        #expect(reminders.isEmpty)

        // User can still explicitly confirm pairing on the surviving unit.
        try lib.wallet.pairVoucherCode("A", basedOn: after[0], now: "2026-12-15T10:06:00Z")
        let confirmed = try lib.rows()
        #expect(confirmed[0].credentialCode == "A")
        #expect(confirmed[0].expiresAt == "2026-12-21")
    }

    @Test func softDeleteRestoreAndExpiredTrashPurgePreserveGroupConsistency() throws {
        let lib = try Library()
        try submit(lib, [], expiry: nil)
        try useFirst(lib)
        try submit(lib, ["A", "B", "C"], expiry: nil)
        try lib.wallet.pairVoucherCode("A", basedOn: lib.rows()[0], now: t)
        try lib.wallet.pairVoucherCode("B", basedOn: lib.rows()[1], now: "2026-12-15T10:01:00Z")

        let all = try lib.rows()
        // Soft-delete members.first (A) to 30-day trash.
        _ = try lib.wallet.softDeleteEntitlement(id: all[0].id, now: "2026-12-15T10:05:00Z")
        let whileTrashed = try lib.rows()
        #expect(whileTrashed.map(\.credentialCode) == ["B", "C"])

        // Restore from trash recovers A cleanly.
        _ = try lib.wallet.restoreEntitlement(id: all[0].id, now: "2026-12-15T10:06:00Z")
        let restored = try lib.rows()
        #expect(restored.map(\.credentialCode) == ["A", "B", "C"])

        // Soft-delete again and purge via OfferRepository.purgeExpiredTrash.
        _ = try lib.wallet.softDeleteEntitlement(id: all[0].id, now: "2026-11-01T00:00:00Z")
        let cutoff = try #require(ISO8601Timestamp.date(from: "2026-12-01T00:00:00Z"))
        let purged = try lib.offers.purgeExpiredTrash(olderThan: cutoff, now: t)
        #expect(purged == 1)
        #expect(try lib.wallet.fetchEntitlement(id: all[0].id) == nil)
        #expect(try lib.rows().map(\.credentialCode) == ["B", "C"])
    }
}
