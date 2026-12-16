import Foundation
import Testing
@testable import DealRadarCore

@Suite("Voucher review boundaries")
struct VoucherGroupReviewTests {
    private let t = "2026-12-15T10:00:00Z"
    private struct Library {
        let database: DatabaseContainer
        let wallet: WalletRepository
        let sources: SourceRepository
        let sync: SyncApplier

        init() throws {
            database = try DatabaseContainer(inMemory: true)
            wallet = WalletRepository(container: database)
            sources = SourceRepository(container: database)
            sync = SyncApplier(container: database)
        }

        func rows() throws -> [EntitlementRecord] {
            try wallet.fetchActiveEntitlements().sorted { $0.id < $1.id }
        }

        func receive(_ rows: [EntitlementRecord]) throws {
            let wire = try rows.map { try #require(CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode($0))) }
            try sync.applyCloudKitBatch(.init(entitlements: wire))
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

    @Test func oneWritePerIssuanceAndNoWritesOnReplay() throws {
        let lib = try Library()
        try submit(lib, [])
        try useFirst(lib)
        let before = try lib.rows()
        try submit(lib, ["B", "A", "C", "A"])
        let rows = try lib.rows()
        #expect(zip(before, rows).map { $1.localRevision - $0.localRevision }.reduce(0, +) == 1)
        #expect(rows.compactMap { $0.rewardMetadata.voucherGroup }.count == 1)
        #expect(rows.allSatisfy { $0.rewardMetadata.pairing?.codes == ["A", "B", "C"] })
        try submit(lib, ["C", "B", "A"])
        #expect(try lib.rows() == rows)
    }

    @Test(arguments: [true, false]) func codeSpecificExpiryFollowsTheDecision(_ pairFirst: Bool) throws {
        let lib = try Library(), peer = try Library()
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
        #expect(rows.allSatisfy { CloudKitRecordCodec.encode($0)["expires_at"] == nil })
        try peer.receive(rows.reversed())
        #expect(try peer.rows().map(\.expiresAt) == [nil, nil, "2026-12-21"])
    }

    @Test func concurrentEvidenceFollowsCodeWithoutOverridingPersonalExpiry() throws {
        let a = try Library(), b = try Library()
        try submit(a, [], expiry: nil)
        try useFirst(a)
        try submit(a, ["A", "B", "C"], expiry: nil)
        try b.receive(a.rows())
        try a.wallet.pairVoucherCode("A", basedOn: a.rows()[0], now: t)
        try submit(a, ["A"], expiry: "2026-12-19")
        try b.wallet.pairVoucherCode("A", basedOn: b.rows()[2], now: "2026-12-15T11:00:00Z")
        let left = try a.rows(), right = try b.rows()
        try a.receive(right)
        try b.receive(left)
        for lib in [a, b] {
            let rows = try lib.rows()
            #expect(rows.map(\.credentialCode) == [nil, nil, "A"])
            #expect(rows.map(\.expiresAt) == [nil, nil, "2026-12-19"])
        }
        var manual = try a.rows()[2]
        manual.expiresAt = "2026-12-18"
        manual.userFieldTimestamps["expires_at"] = t
        try b.receive([manual])
        #expect(try b.rows()[2].expiresAt == "2026-12-18")
        manual.expiresAt = nil
        manual.userFieldTimestamps["expires_at"] = "2026-12-15T12:00:00Z"
        try b.receive([manual])
        #expect(try b.rows()[2].expiresAt == nil)
        try submit(a, ["A"], expiry: "2026-12-20")
        #expect(try a.rows()[2].expiresAt == nil)
    }

    @Test func secondReceiptCannotWriteASecondCode() throws {
        let lib = try Library(), peer = try Library()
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
        try peer.receive(rows)
        let copy = try peer.rows()
        #expect(copy[0].rewardMetadata.pairing?.codes == ["A", "C"])
        #expect(copy[1].credentialCode == "B" && copy[1].expiresAt == "2026-12-21")
        #expect(copy[2].rewardMetadata.pairing?.codes == ["A", "C"])
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t, origin: .manualIphone)
        let used = try peer.wallet.recordEntitlementUse(entitlementId: id, entry: use)
        #expect(try used == peer.wallet.fetchEntitlement(id: id))
        let undone = try peer.wallet.softDeleteEntitlementLog(entitlementId: id, logId: use.id)
        #expect(try undone == peer.wallet.fetchEntitlement(id: id))
    }

    @Test(arguments: [true, false]) func interleavedDecisionsConvergeAsAWhole(_ tie: Bool) throws {
        let a = try Library(), b = try Library()
        try submit(a, [])
        try useFirst(a)
        try submit(a, ["A", "B", "C"])
        try b.receive(a.rows())
        try a.wallet.pairVoucherCode("A", basedOn: a.rows()[0], now: t)
        try a.wallet.pairVoucherCode("C", basedOn: a.rows()[1], now: "2026-12-15T10:04:00Z")
        try b.wallet.pairVoucherCode("B", basedOn: b.rows()[0], now: tie ? "2026-12-15T10:04:00Z" : "2026-12-15T10:03:00Z")
        let left = try a.rows(), right = try b.rows()
        let partial = try Library()
        try partial.receive([left[0]])
        #expect(try partial.rows()[0].credentialCode == nil)
        try partial.receive([left[2], left[1]])
        #expect(try partial.rows().map(\.credentialCode) == left.map(\.credentialCode))
        try a.receive(right.reversed())
        try b.receive(left)
        try a.receive(b.rows())
        let codes = try a.rows().map(\.credentialCode)
        #expect(try b.rows().map(\.credentialCode) == codes)
        for (l, r) in zip(left, right) {
            let lr = SyncMergeRules.mergeEntitlement(local: l, remote: r)
            let rl = SyncMergeRules.mergeEntitlement(local: r, remote: l)
            #expect(lr.credentialCode == rl.credentialCode)
            #expect(lr.rewardMetadata.pairing == rl.rewardMetadata.pairing)
        }
        #expect(codes == left.map(\.credentialCode) || (tie && codes == right.map(\.credentialCode)))
        #expect(Set(codes.compactMap { $0 }).count == codes.compactMap { $0 }.count)
        #expect(try a.rows().filter { $0.state == .used }.count == 1)
        #expect(try a.rows().allSatisfy { $0.expiresAt == "2026-12-21" })
        if !tie {
            try submit(a, ["B"], count: 1, source: "another")
            #expect(try a.rows().count == 3)
            #expect(try a.rows().map(\.credentialCode) == codes)
        }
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
}
