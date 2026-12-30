import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
@testable import DealRadarMacUI
import Foundation
import XCTest

private actor StubRuntimeNotificationCenter: NotificationCenterClient {
    private(set) var reconcileRequests: [String: PendingNotificationSnapshot] = [:]
    private(set) var removeCalls: Int = 0

    func pendingRequests() -> [PendingNotificationSnapshot] {
        Array(reconcileRequests.values)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        removeCalls += 1
        for id in identifiers { reconcileRequests[id] = nil }
    }

    func schedule(_ reminder: ScheduledReminder) {
        reconcileRequests[reminder.stableID] = PendingNotificationSnapshot(
            identifier: reminder.stableID,
            title: reminder.title,
            body: reminder.body,
            fireDate: reminder.fireDate,
            isMustGrab: reminder.isMustGrab
        )
    }
}

private final class StubNoopAITransport: AIInferenceTransport, @unchecked Sendable {
    func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["Qwen3.5-4B-8bit"]) }
    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        AIChatResponse(content: "[]")
    }
}

private final class StubMidBatchOfflineAITransport: AIInferenceTransport, @unchecked Sendable {
    let lock = NSLock()
    var sendCalls = 0
    func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["Qwen3.5-4B-8bit"]) }
    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        lock.withLock { sendCalls += 1 }
        throw OMLXClientError.networkError("Connection refused")
    }
}

private final class CountingExpiredAirlineClient: AirlineMileageDirectClient, @unchecked Sendable {
    let lock = NSLock()
    var refreshCalls = 0
    var keepAliveOutcome: AirlineSessionKeepAliveOutcome = .expired

    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        lock.withLock { refreshCalls += 1 }
        return (.tokenExpired(reason: "会话已过期"), credential)
    }

    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        (keepAliveOutcome, credential)
    }
}

@MainActor
final class AutomationReliabilityIntegrationTests: XCTestCase {
    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rf-auto-rel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testRollingPoolPass2BoundariesCalibrationRejectionAndSummaryMetrics() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let dec20 = CivilDate(year: 2026, month: 12, day: 20)
        let jan2 = CivilDate(year: 2027, month: 1, day: 2)
        let pool = EntitlementRecord(
            id: "pool-citic", family: .allowancePool, issuer: "中信银行", title: "36+1", valueDisplay: "点数",
            rewardMetadata: .init(rollingExpiryRule: .init(
                grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points
            )),
            state: .available
        )
        _ = try repo.grantEntitlements([pool])
        _ = try repo.recordRollingBatchGrant(
            entitlementId: pool.id, label: "11月", quantity: .init(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 12, day: 1), expiresAt: CivilDate(year: 2027, month: 1, day: 5),
            batchID: "spend:o:2026-11", asOf: dec20, now: "2026-12-01T01:00:00Z"
        )
        _ = try repo.recordRollingBatchGrant(
            entitlementId: pool.id, label: "12月", quantity: .init(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2027, month: 1, day: 1), expiresAt: CivilDate(year: 2027, month: 2, day: 5),
            batchID: "spend:o:2026-12", asOf: dec20, now: "2026-12-20T01:00:00Z"
        )

        // Summary metrics must count only active points on Dec 20 (3 pts), excluding pending Jan grant (3 pts).
        let store = WorkspaceStore(container: db, fixedReferenceDate: dec20)
        XCTAssertEqual(store.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 300)

        // Rolling pools reject direct balance calibration instead of writing ignored calibration logs.
        XCTAssertThrowsError(try store.calibrateBalance(entitlementId: pool.id, newBalance: 1))
        let loaded = try XCTUnwrap(repo.fetchEntitlement(id: pool.id))
        XCTAssertThrowsError(try repo.recordBalanceCheckpoint(
            entitlementId: pool.id,
            checkpoint: .init(kind: .calibration, deltaMinorUnits: 100, unit: .points, effectiveAt: "2026-12-20T02:00:00Z", origin: .manualMac, createdAt: "2026-12-20T02:00:00Z"),
            basedOn: loaded,
            now: "2026-12-20T02:00:00Z"
        ))

        // Usage on Dec 20 (3 pts), then 11月 batch shrinks to 1 pt: Dec 20 usage must NOT steal from Jan 1 batch.
        _ = try repo.recordEntitlementUse(
            entitlementId: pool.id,
            entry: .init(kind: .use, deltaMinorUnits: -300, unit: .points, effectiveAt: "2026-12-20T03:00:00Z", origin: .manualMac, createdAt: "2026-12-20T03:00:00Z"),
            now: "2026-12-20T03:00:00Z"
        )
        _ = try repo.recordRollingBatchGrant(
            entitlementId: pool.id, label: "11月", quantity: .init(minorUnits: 100, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 12, day: 1), expiresAt: CivilDate(year: 2027, month: 1, day: 5),
            batchID: "spend:o:2026-11", asOf: dec20, now: "2026-12-21T01:00:00Z"
        )
        let afterShrink = try XCTUnwrap(repo.fetchEntitlement(id: pool.id))
        XCTAssertEqual(afterShrink.effectivePoolBalance(asOf: jan2)?.minorUnits, 300)

        // Early-posted usage 1 day before nominal grant date still consumes that batch cleanly.
        var earlyPool = pool
        earlyPool.buckets = [.init(
            label: "3月", quantity: .init(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 4, day: 1), expiresAt: CivilDate(year: 2026, month: 5, day: 5),
            kind: .redeemableExpiry, batchID: "early"
        )]
        earlyPool.logs = [.init(
            kind: .use, deltaMinorUnits: -300, unit: .points,
            effectiveAt: "2026-03-31T04:00:00Z", origin: .manualMac, createdAt: "2026-03-31T04:00:00Z"
        )]
        XCTAssertEqual(earlyPool.effectivePoolBalance(asOf: CivilDate(year: 2026, month: 5, day: 1))?.minorUnits, 0)
    }

    func testManualClaimClearsClaimDeadlineSoPromisedRewardDoesNotPrematurelyExpire() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let card = try repo.saveHolding(.init(id: "card-boc", kind: .card, institution: "中国银行", name: "测试卡", cardType: .credit))
        let claimable = EntitlementRecord(
            id: "claim-1", originKey: "test-claim-1", family: .recurringClaimRight, issuer: "中国银行", title: "月度立减金", valueDisplay: "¥20",
            linkedHoldingIds: [card.id], expiresAt: "2026-12-31", state: .claimable
        )
        let granted = try XCTUnwrap(try repo.grantEntitlements([claimable]).first)
        let base = try XCTUnwrap(repo.fetchEntitlement(id: granted.id))
        let promised = try repo.recordManualClaim(
            entitlementId: granted.id, basedOn: base, expectedPayoutDeadline: "2027-01-15", now: "2026-12-30T10:00:00Z"
        )
        XCTAssertEqual(promised.state, .promised)
        XCTAssertNil(promised.expiresAt)
        XCTAssertTrue(promised.isFieldLocked("expires_at"))
        XCTAssertEqual(promised.expectedPayoutDeadline, "2027-01-15")

        // Replaying the original claimable receipt must not restore the stale claim deadline.
        _ = try repo.grantEntitlements([claimable])
        let afterReplay = try XCTUnwrap(repo.fetchEntitlement(id: granted.id))
        XCTAssertEqual(afterReplay.state, .promised)
        XCTAssertNil(afterReplay.expiresAt)

        // Legacy `.promised` row with stale `expiresAt` and no `expectedPayoutDeadline` must not expire or surface stale deadline.
        let legacyPromised = EntitlementRecord(
            id: "claim-legacy", family: .recurringClaimRight, issuer: "中国银行", title: "旧待发放", valueDisplay: "¥10",
            linkedHoldingIds: [card.id], expiresAt: "2026-12-31", state: .promised
        )
        _ = try repo.grantEntitlements([legacyPromised])

        let jan2Store = WorkspaceStore(container: db, fixedReferenceDate: CivilDate(year: 2027, month: 1, day: 2))
        XCTAssertEqual(jan2Store.walletExpiryRows().map(\.entitlementID), [granted.id])
        let currentRows = jan2Store.walletCardGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows)
        XCTAssertEqual(Set(currentRows.map(\.entitlement.id)), Set([granted.id, "claim-legacy"]))
        XCTAssertTrue(jan2Store.walletCardGroups(statusFilter: .expired, institutionKey: nil).flatMap(\.rows).isEmpty)
    }

    func testSMSMileageExpiryAlertDetectionAndAirlineCalibrationClockAlignment() throws {
        var structuredSMS = EntitlementRecord(
            family: .voucherInstance, issuer: "中国国航", title: "凤凰知音里程", valueDisplay: "3200里程",
            expiresAt: "2027-01-03", state: .available
        )
        structuredSMS.rewardMetadata = .init(amountMinorUnits: 320_000, amountUnit: .miles)
        XCTAssertTrue(structuredSMS.isSMSMileageExpiryAlert)

        let codedCoupon = EntitlementRecord(
            family: .voucherInstance, issuer: "中国国航", title: "里程兑换50元机票券到期", valueDisplay: "¥50",
            credentialCode: "CA50XYZ", expiresAt: "2027-01-03", state: .available
        )
        XCTAssertFalse(codedCoupon.isSMSMileageExpiryAlert)

        let uncodedCoupon = EntitlementRecord(
            family: .voucherInstance, issuer: "中国国航", title: "里程兑换50元机票券即将到期", valueDisplay: "¥50",
            expiresAt: "2027-01-03", state: .available
        )
        XCTAssertFalse(uncodedCoupon.isSMSMileageExpiryAlert)

        // Same-millisecond manual calibration beats prior official checkpoint regardless of UUID sort order.
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let t1 = "2026-06-01T10:00:00.000Z"
        let acc = EntitlementRecord(
            id: "air-clock", family: .pointsMilesAccount, issuer: "中国国航", title: "凤凰知音", valueDisplay: "10000里程",
            logs: [.init(id: "ffff-official", kind: .balanceCheckpoint, deltaMinorUnits: 1_000_000, unit: .miles, effectiveAt: t1, origin: .airlineAPI, createdAt: t1)],
            state: .available
        )
        _ = try repo.grantEntitlements([acc])
        let base = try XCTUnwrap(repo.fetchEntitlement(id: acc.id))
        let calibrated = try repo.recordBalanceCheckpoint(
            entitlementId: acc.id,
            checkpoint: .init(id: "0000-cal", kind: .calibration, deltaMinorUnits: 800_000, unit: .miles, effectiveAt: t1, origin: .manualMac, createdAt: t1),
            basedOn: base,
            now: t1
        )
        XCTAssertEqual(BalanceCalculator.remainingBalance(from: calibrated.logs)?.minorUnits, 800_000)
        XCTAssertEqual(calibrated.valueDisplay, "8000里程")

        // Inactive (expired) airline account rejects recordAirlineRefresh.
        let expired = try repo.updateEntitlementFields(
            entitlementId: acc.id, patch: .init(state: .expired), basedOn: calibrated, now: "2026-06-02T00:00:00Z"
        )
        XCTAssertThrowsError(try repo.recordAirlineRefresh(
            basedOn: expired, verifiedMetadata: AirlineMetadata(programName: "凤凰知音"),
            redeemableBatches: [], availableMiles: .init(minorUnits: 500_000, unit: .miles)
        ))
    }

    func testAirlineCircuitBreakerLiveFallbackPersistenceKeepAliveReconcileAndTrashPurge() async throws {
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.auto.rel.\(UUID().uuidString)")!
        let client = CountingExpiredAirlineClient()
        let center = StubRuntimeNotificationCenter()
        var silentCalls = 0

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: StubNoopAITransport(),
            airlineClient: client,
            silentReauthExecutor: { _, _, _, _ in
                silentCalls += 1
                return .invalidCredentials(message: "密码错误")
            },
            notificationClient: center,
            chatDBURL: root.appendingPathComponent("missing.db"),
            defaults: defaults,
            useSystemKeychain: false
        )
        let runtime = try XCTUnwrap(store.runtime)

        // 1. Live fallback snapshot stays non-stale (`sessionNeedsReauth == false`) even when direct replay returns `.tokenExpired`.
        let holding = try store.createManualHolding(
            kind: .membership, institution: "中国国航", name: "凤凰知音",
            network: nil, tier: nil, cardType: nil, last4: "1234", region: "中国内地"
        )
        let account = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "airchina").first { $0.holding?.id == holding.id })
        let fallback = ParsedMileageSnapshot(
            issuerName: "中国国航", programName: "凤凰知音", availableBalance: 25_000,
            expiringBatches: [.init(expireDate: CivilDate(year: 2027, month: 1, day: 4).date()!, milesAmount: 5_000, note: "到期")],
            expiryBatchesVerified: true
        )
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "sid", value: "v1", domain: "ffp.airchina.com.cn")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")]
        )
        let loginOutcome = await runtime.saveAirlineCredentialAndRefresh(
            cred, fallbackSnapshot: fallback, entitlementId: account.id, deferBackgroundRefresh: false
        )
        if case .success = loginOutcome {} else { XCTFail("Expected live fallback success") }
        store.reload()
        let savedAfterLogin = try XCTUnwrap(store.entitlementDetail(entitlementId: account.id, contextHoldingId: nil)?.entitlement)
        XCTAssertFalse(savedAfterLogin.airlineMetadata.sessionNeedsReauth)

        // 2. Wrong password disables automatic silent re-auth; subsequent hourly scheduled polls never resubmit wrong password.
        var oldCred = cred
        oldCred.lastDirectRefreshAt = Date.distantPast
        try runtime.airlineCredentialStore.save(oldCred, entitlementId: account.id)
        try await runtime.saveAirlineLoginAccount(
            AirlineLoginAccountCredential(issuerName: "中国国航", username: "u", password: "wrong"),
            entitlementId: account.id
        )
        _ = await runtime.refreshDueAirlineAccounts(forceAll: false)
        XCTAssertEqual(silentCalls, 1)
        _ = await runtime.refreshDueAirlineAccounts(forceAll: false)
        XCTAssertEqual(silentCalls, 1, "Scheduled poll must not retry wrong password every hour")

        // 3. Keep-alive expiry triggers notification reconciliation.
        _ = await runtime.saveAirlineCredentialAndRefresh(
            cred, fallbackSnapshot: fallback, entitlementId: account.id, deferBackgroundRefresh: false
        )
        let removesBefore = await center.removeCalls
        // Seed a fake airline reminder so expiry removal is observable.
        if let rem = ScheduledReminder(
            eventIdentity: .airlineValidity(AirlineEventIdentity(
                entitlementID: account.id, localDate: CivilDate(year: 2027, month: 1, day: 4), kind: .redeemableExpiry, batchID: nil
            )),
            offsetLabel: "7d", title: "国航到期", body: "即将到期",
            fireDate: Date().addingTimeInterval(3600)
        ) {
            await center.schedule(rem)
        }
        await runtime.keepAliveShortSessionAirlines()
        let removesAfter = await center.removeCalls
        XCTAssertGreaterThan(removesAfter, removesBefore)

        // 4. 30-day expired trash is automatically purged by `purgeExpiredTrashIfDue`, keeping recent trash intact.
        let testDB = try DatabaseContainer(databaseURL: root.appendingPathComponent("library.sqlite"))
        let offerRepo = OfferRepository(container: testDB)
        let oldTrashed = try offerRepo.insertOffer(.init(
            id: "trash-old", issuer: "招行", title: "旧活动", benefit: "立减", category: .directDiscount,
            publishedAt: "2026-01-01T00:00:00Z", deletedAt: "2026-01-02T00:00:00Z"
        ))
        let recentTrashed = try offerRepo.insertOffer(.init(
            id: "trash-new", issuer: "招行", title: "新活动", benefit: "立减", category: .directDiscount,
            publishedAt: "2026-12-20T00:00:00Z", deletedAt: "2026-12-25T00:00:00Z"
        ))
        let dec30 = CivilDate(year: 2026, month: 12, day: 30).date()!
        let purged = await runtime.purgeExpiredTrashIfDue(now: dec30)
        XCTAssertEqual(purged, 1)
        XCTAssertNil(try offerRepo.fetchOffer(id: oldTrashed.id))
        XCTAssertNotNil(try offerRepo.fetchOffer(id: recentTrashed.id))
    }

    func testCampaignDeadlineAndResetDayQuotaAndOfflineQueueCircuitBreaker() async throws {
        // 1. WalletRepository.changeOccurrence works on `.campaignDeadline` and enforces `PeriodQuota.resetDay`.
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let offer = try offerRepo.insertOffer(.init(
            id: "offer-deadline-resetday", issuer: "招商银行", title: "免报名截止活动", benefit: "返现20",
            category: .directDiscount, deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: .init(count: 1, period: .monthly, resetDay: 15)
            ),
            publishedAt: "2026-12-01T00:00:00Z"
        ))
        let part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-10T01:00:00Z"
        )
        // Record a quota use on Dec 10 (belongs to Nov 15 – Dec 14 billing cycle, so Dec 31 is in the next resetDay=15 cycle!).
        let withUse = try walletRepo.recordPeriodQuotaUse(
            offerId: offer.id, periodKey: "2026-12", useActionId: "u1",
            occurredOn: CivilDate(year: 2026, month: 12, day: 10), now: "2026-12-10T02:00:00Z"
        )
        let identity = OccurrenceIdentity(
            participationID: part.id, offerID: offer.id, periodKey: "2026-12",
            kind: .campaignDeadline, slotKey: "2026-12-31"
        )
        let updated = try walletRepo.changeOccurrence(
            identity, to: .enrolled, basedOn: withUse, now: "2026-12-20T02:00:00Z"
        )
        XCTAssertEqual(updated.occurrenceState(for: identity)?.status, EnrollmentState.enrolled)

        // Recording another use on Dec 20 (same Dec 15 – Jan 14 cycle) exhausts the Dec 31 slot.
        let exhaustedBase = try walletRepo.recordPeriodQuotaUse(
            offerId: offer.id, periodKey: "2026-12", useActionId: "u2",
            occurredOn: CivilDate(year: 2026, month: 12, day: 20), now: "2026-12-20T03:00:00Z"
        )
        let reverted = try walletRepo.changeOccurrence(
            identity, to: .notEnrolled, basedOn: exhaustedBase, now: "2026-12-20T04:00:00Z"
        )
        XCTAssertThrowsError(try walletRepo.changeOccurrence(
            identity, to: .enrolled, basedOn: reverted, now: "2026-12-20T05:00:00Z"
        ))

        // 2. Mid-batch oMLX disconnect trips the runtime circuit breaker and leaves pending sources `.pending` (never `.failed`).
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.auto.offline.\(UUID().uuidString)")!
        let transport = StubMidBatchOfflineAITransport()
        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: transport,
            notificationClient: StubRuntimeNotificationCenter(),
            chatDBURL: root.appendingPathComponent("missing.db"),
            defaults: defaults,
            useSystemKeychain: false
        )
        let runtime = try XCTUnwrap(store.runtime)
        let diskDB = try DatabaseContainer(databaseURL: root.appendingPathComponent("library.sqlite"))
        let sourceRepo = SourceRepository(container: diskDB)
        for idx in 1...6 {
            _ = try sourceRepo.captureSource(SourceRecord(
                id: "offline-src-\(idx)", kind: .messages, streamKey: "bank",
                receivedAt: "2026-12-30T08:00:0\(idx)Z",
                rawText: "【招商银行】消费满3000元返现50元活动，12月31日前报名有效，第\(idx)条"
            ))
        }
        runtime.markPendingQueueDirty()
        await runtime.processPendingQueue(limit: 6, forceProbe: true)
        XCTAssertFalse(runtime.aiHealth.isReady)
        for idx in 1...6 {
            let saved = try XCTUnwrap(try sourceRepo.fetchSource(id: "offline-src-\(idx)"))
            XCTAssertEqual(saved.discoverStatus, .pending, "Offline disconnect must not mark source \(idx) failed")
        }
        // Circuit breaker stopped dispatching remaining items after the first worker(s) hit offline error.
        let calls = transport.lock.withLock { transport.sendCalls }
        XCTAssertLessThan(calls, 6)
    }
}
