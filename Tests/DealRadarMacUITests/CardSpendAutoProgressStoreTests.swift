import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
@testable import DealRadarMacUI
import Foundation
import XCTest

private final class NeverCalledTransport: AIInferenceTransport, @unchecked Sendable {
    func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["Qwen3.5-4B-8bit"]) }
    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        XCTFail("Zero-AI bank transaction notice must not invoke LLM chat transport")
        return AIChatResponse(content: "{}")
    }
}

@MainActor
final class CardSpendAutoProgressStoreTests: XCTestCase {
    func testZeroAIPipelineAndPerTaskAutoSpendToggleRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rf-autospend-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let container = try DatabaseContainer(databaseURL: root.appendingPathComponent("library.sqlite"))
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let attachments = try AttachmentStore(libraryRoot: root)

        let card = HoldingRecord(
            id: "card-cib-7031",
            kind: .card,
            institution: "兴业银行",
            name: "兴青年白金信用卡（E人版·万事达）",
            network: .mastercard,
            tier: .platinum,
            cardType: .credit,
            last4: "7031"
        )
        _ = try walletRepo.saveHolding(card)

        let offer = OfferRecord(
            id: "offer-cib-7031",
            issuer: "兴业银行",
            title: "兴业兴青年E人版(7031) · 每月兴选生活礼",
            benefit: "线上/境外每满¥2,000得1点 · 月满¥6,000拿满3点",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [
                    SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)),
                    SpendTier(threshold: ScaledQuantity(minorUnits: 600_000, unit: .cny), reward: "3点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 300, unit: .points)),
                ]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-20T14:00:00Z",
            createdAt: "2026-12-20T14:00:00Z"
        )
        _ = try offerRepo.insertOffer(offer)

        var part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id,
            reminderLevel: .off,
            now: "2026-12-20T14:20:00Z"
        )
        part = try walletRepo.recordManualProgress(
            ProgressSnapshot(
                originKey: "prog-202612-cibxqn",
                label: "12月兴选生活礼累计达标消费",
                value: ScaledQuantity(minorUnits: 6_360, unit: .cny),
                progressKind: .total,
                cutoffDate: CivilDate(year: 2026, month: 12, day: 20),
                origin: .manualMac,
                createdAt: "2026-12-20T18:00:00Z"
            ),
            basedOn: part,
            now: "2026-12-20T18:00:00Z"
        )

        var pool = EntitlementRecord(
            id: "ent-cib-xqn-points",
            family: .allowancePool,
            issuer: "兴业银行",
            title: "兴选生活礼",
            valueDisplay: "线上/境外每满¥2,000得1点",
            linkedHoldingIds: [card.id],
            linkedOfferId: offer.id,
            state: .available
        )
        pool.rewardMetadata = RewardMetadata(
            allowanceEligibility: .limitedToLinkedHoldings,
            rollingExpiryRule: RollingExpiryRule(
                grantSchedule: .nextMonthOnDay(3),
                expirySchedule: .daysAfterGrant(60),
                unit: .points
            )
        )
        _ = try walletRepo.grantEntitlements([pool])

        let spendSource = SourceRecord(
            id: "src-cib-5995",
            kind: .wxOfficial,
            streamKey: "wxdb:gh_0e552613c87a",
            upstreamId: "srv:cib:5995",
            senderId: "兴业银行信用卡",
            receivedAt: "2026-12-26T12:56:26.000Z",
            rawText: "[链接] 交易提醒 — 交易时间：12月26日20点56分24秒成功交易\n交易类型：消费(尾号7031信用卡)\n交易金额：5995.00人民币\n可用额度：12846.20元\n交易说明：财付通快捷--悦刻攀岩"
        )
        let captured = try sourceRepo.captureSource(spendSource)

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            walletRepository: walletRepo,
            attachmentStore: attachments,
            transport: NeverCalledTransport()
        )
        let dec26 = ISO8601Timestamp.date(from: "2026-12-26T13:00:00Z")!
        let outcome = try await orchestrator.processSource(captured, now: dec26)
        XCTAssertEqual(outcome.spendProgressUpdatedParticipationIds, [part.id])

        let store = WorkspaceStore(
            container: container,
            libraryRootURL: root,
            isSyntheticPreview: false,
            fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 26)
        )
        let row1 = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertEqual(row1.headlineProgress?.value?.minorUnits, 605_860)
        XCTAssertTrue(row1.includesAutoSpendEstimate)
        XCTAssertEqual(
            try walletRepo.fetchEntitlement(id: pool.id)?.buckets.first?.quantity.minorUnits,
            300
        )

        // Turning off per-task auto-spend clears auto deltas and removes the auto-synced points batch.
        try store.setAutoSpendProgressEnabled(offerId: offer.id, enabled: false)
        let row2 = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertEqual(row2.offer.planningRules?.isAutoSpendProgressEnabled, false)
        XCTAssertEqual(row2.headlineProgress?.value?.minorUnits, 6_360)
        XCTAssertFalse(row2.includesAutoSpendEstimate)
        XCTAssertTrue(try walletRepo.fetchEntitlement(id: pool.id)?.buckets.isEmpty == true)

        // Turning it back on rescans stored December bank notices and restores ¥6,058.60 + 3 points.
        try store.setAutoSpendProgressEnabled(offerId: offer.id, enabled: true)
        let row3 = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertEqual(row3.offer.planningRules?.isAutoSpendProgressEnabled, true)
        XCTAssertEqual(row3.headlineProgress?.value?.minorUnits, 605_860)
        XCTAssertTrue(row3.includesAutoSpendEstimate)
        XCTAssertEqual(
            try walletRepo.fetchEntitlement(id: pool.id)?.buckets.first?.quantity.minorUnits,
            300
        )
    }
}
