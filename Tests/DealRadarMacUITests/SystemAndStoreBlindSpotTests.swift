import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
@testable import DealRadarMacUI
import Foundation
import XCTest

private actor SlowBlockingNotificationClient: NotificationCenterClient {
    private var requests: [String: PendingNotificationSnapshot] = [:]
    private var shouldPauseNextPendingRead = false
    private var pendingReadContinuation: CheckedContinuation<Void, Never>?
    private var enteredPendingReadContinuation: CheckedContinuation<Void, Never>?

    func armPauseOnNextPendingRead() {
        shouldPauseNextPendingRead = true
    }

    func waitUntilFirstReadPaused() async {
        if pendingReadContinuation != nil { return }
        await withCheckedContinuation { cont in
            enteredPendingReadContinuation = cont
        }
    }

    func resumePausedRead() {
        pendingReadContinuation?.resume()
        pendingReadContinuation = nil
    }

    func currentIdentifiers() -> Set<String> {
        Set(requests.keys)
    }

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        if shouldPauseNextPendingRead {
            shouldPauseNextPendingRead = false
            await withCheckedContinuation { cont in
                pendingReadContinuation = cont
                enteredPendingReadContinuation?.resume()
                enteredPendingReadContinuation = nil
            }
        }
        return Array(requests.values)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        for id in identifiers { requests[id] = nil }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        requests[reminder.stableID] = PendingNotificationSnapshot(
            identifier: reminder.stableID,
            title: reminder.title,
            body: reminder.body,
            fireDate: reminder.fireDate,
            isMustGrab: reminder.isMustGrab
        )
    }
}

private final class FlippingAirlineClient: AirlineMileageDirectClient, @unchecked Sendable {
    let lock = NSLock()
    var keepAliveOutcome: AirlineSessionKeepAliveOutcome = .expired
    var succeedAfterReauth = false

    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        let shouldSucceed = lock.withLock { succeedAfterReauth }
        if shouldSucceed {
            let snap = ParsedMileageSnapshot(
                issuerName: credential.issuerName,
                programName: "凤凰知音",
                availableBalance: 30_000,
                expiringBatches: [.init(expireDate: CivilDate(year: 2027, month: 6, day: 30).date()!, milesAmount: 4_000, note: "到期")],
                expiryBatchesVerified: true
            )
            return (.success(snapshot: snap, endpointCount: 1, elapsedMs: 1), credential)
        }
        return (.tokenExpired(reason: "会话已过期"), credential)
    }

    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        (lock.withLock { keepAliveOutcome }, credential)
    }
}

@MainActor
final class SystemAndStoreBlindSpotTests: XCTestCase {
    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rf-sys-blind-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testNotificationReconcilerSerializesConcurrentCallsAndPrioritizesMustGrabWithin64Cap() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let walletRepo = WalletRepository(container: db)
        let client = SlowBlockingNotificationClient()
        let reconciler = NotificationReconciler(walletRepository: walletRepo, client: client)

        let now = ISO8601Timestamp.date(from: "2026-12-20T08:00:00+08:00")!
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let ent = EntitlementRecord(
            id: "ent-race", family: .voucherInstance, issuer: "招商银行", title: "满减券",
            valueDisplay: "¥20", expiresAt: "2026-12-25", state: .available
        )
        _ = try walletRepo.grantEntitlements([ent])

        // 1. Overlapping reconciles must run serially so a muted entitlement is never resurrected.
        await client.armPauseOnNextPendingRead()
        let firstTask = Task {
            try await reconciler.reconcile(now: now, localTimeZone: shanghai)
        }
        await client.waitUntilFirstReadPaused()

        // Mute the entitlement while first reconcile is suspended mid-flight, then launch second reconcile.
        _ = try walletRepo.setEntitlementMuted(entitlementId: ent.id, muted: true, now: "2026-12-20T08:01:00Z")
        let secondTask = Task {
            try await reconciler.reconcile(now: now, localTimeZone: shanghai)
        }
        await client.resumePausedRead()
        _ = try await firstTask.value
        _ = try await secondTask.value

        let remainingIDs = await client.currentIdentifiers()
        XCTAssertTrue(remainingIDs.isEmpty, "Serialized second reconcile must cleanly remove muted reminder without resurrection")

        // 2. Budget cap (64) keeps later `.mustGrab` drops & card repayments ahead of ordinary daily drops.
        let offerRepo = OfferRepository(container: db)
        for idx in 1...4 {
            let dailyOffer = try offerRepo.insertOffer(.init(
                id: "daily-drop-\(idx)", issuer: "招商银行", title: "普通每日抢券\(idx)", benefit: "¥5",
                category: .directDiscount, deadline: "2027-01-31",
                planningRules: OfferPlanningRules(
                    enrollmentMode: EnrollmentMode.none,
                    dropSchedule: DropSchedule(cadence: .daily, hour: 10, minute: idx, timezone: "Asia/Shanghai")
                ),
                publishedAt: "2026-12-01T00:00:00Z"
            ))
            _ = try walletRepo.enableTrackingAndReminders(
                offerId: dailyOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-01T00:00:00Z"
            )
        }
        let mustGrabOffer = try offerRepo.insertOffer(.init(
            id: "must-grab-late", issuer: "中国工商银行", title: "月尾必抢神券", benefit: "¥100",
            category: .directDiscount, deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .monthly, hour: 10, minute: 0, timezone: "Asia/Shanghai", dayOfMonth: 30)
            ),
            publishedAt: "2026-12-01T00:00:00Z"
        ))
        let mustGrabPart = try walletRepo.enableTrackingAndReminders(
            offerId: mustGrabOffer.id, periodKey: "2026-12", reminderLevel: .mustGrab, now: "2026-12-01T00:00:00Z"
        )
        let summary = try await reconciler.reconcile(now: now, horizonDays: 30, localTimeZone: shanghai, maxScheduledCount: 10)
        XCTAssertEqual(summary.desiredCount, 10)
        let scheduled = await client.currentIdentifiers()
        XCTAssertTrue(
            scheduled.contains(where: { $0.contains(mustGrabPart.id) }),
            "`.mustGrab` reminder must never be evicted by earlier ordinary daily drops under the cap"
        )
    }

    func testPastAirlineValidityFilteredInactiveHoldingParticipationsSuppressedAndAnnualFeeSearchCacheRefreshes() throws {
        let db = try DatabaseContainer(inMemory: true)
        let walletRepo = WalletRepository(container: db)
        let offerRepo = OfferRepository(container: db)

        // 1. Past-date airline validity batches & prior-year cutoffs are excluded from walletExpiryRows and airlineAccounts.
        var air = EntitlementRecord(
            id: "air-past", family: .pointsMilesAccount, issuer: "中国国航", title: "凤凰知音",
            valueDisplay: "15000里程",
            buckets: [
                .init(label: "旧过期", quantity: .init(minorUnits: 200_000, unit: .miles), expiresAt: CivilDate(year: 2026, month: 12, day: 31), kind: .redeemableExpiry),
                .init(label: "未来过期", quantity: .init(minorUnits: 300_000, unit: .miles), expiresAt: CivilDate(year: 2027, month: 6, day: 30), kind: .redeemableExpiry),
            ],
            logs: [.init(kind: .balanceCheckpoint, deltaMinorUnits: 1_500_000, unit: .miles, effectiveAt: "2026-12-01T00:00:00Z", origin: .airlineAPI, createdAt: "2026-12-01T00:00:00Z")],
            state: .available
        )
        air.airlineMetadata = AirlineMetadata(
            programName: "凤凰知音",
            qualifyingEvaluationCutoff: CivilDate(year: 2026, month: 12, day: 31),
            accountTimeZone: "Asia/Shanghai"
        )
        _ = try walletRepo.grantEntitlements([air])
        let jan2Store = WorkspaceStore(container: db, fixedReferenceDate: CivilDate(year: 2027, month: 1, day: 2))
        let expiryDates = jan2Store.walletExpiryRows().filter { $0.entitlementID == air.id }.map(\.localDate)
        XCTAssertEqual(expiryDates, [CivilDate(year: 2027, month: 6, day: 30)])
        let accountEvents: [AirlineValidityEvent] = try XCTUnwrap(jan2Store.airlineAccounts().first { $0.id == air.id }?.validityEvents)
        XCTAssertEqual(accountEvents.map(\.localDate), [CivilDate(year: 2027, month: 6, day: 30)])
        // Sidebar `.benefits` badge excludes `.pointsMilesAccount`.
        XCTAssertEqual(jan2Store.sidebarBadgeCount(for: .benefits), 0)

        // 2. Deactivated / deleted card participations stop emitting occurrences & pending actions when holdings context is present.
        let inactiveCard = HoldingRecord(id: "card-closed", kind: .card, institution: "招商银行", name: "旧卡", cardType: .credit, active: false)
        let activeCard = HoldingRecord(id: "card-open", kind: .card, institution: "招商银行", name: "新卡", cardType: .credit, active: true)
        let offer = try offerRepo.insertOffer(.init(
            id: "offer-drop", issuer: "招商银行", title: "周五抢券", benefit: "¥20",
            category: .directDiscount, deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            publishedAt: "2026-12-01T00:00:00Z"
        ))
        let closedPart = ParticipationRecord(
            offerId: offer.id, periodKey: "2026-12", subjectHoldingId: inactiveCard.id,
            trackingEnabled: true, reminderLevel: .mustGrab
        )
        let dec20 = ISO8601Timestamp.date(from: "2026-12-20T09:00:00+08:00")!
        let dec31 = ISO8601Timestamp.date(from: "2026-12-31T23:59:59+08:00")!
        let expanded = CalendarPlanner.expandTrackedOccurrences(
            offers: [offer], participations: [closedPart], holdings: [inactiveCard, activeCard],
            from: dec20, to: dec31, localTimeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        XCTAssertTrue(expanded.isEmpty)

        // 3. LocalSearchEngine invalidates date-dependent `annualFeeLabel` across annual-fee cycle rollover.
        var feeMeta = HoldingMetadata()
        feeMeta.annualFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            waiver: AnnualFeeWaiverRule(kind: .spendCount, targetMinorUnits: 1200),
            billingDate: CivilDate(year: 2026, month: 12, day: 25),
            waivedForBillingDate: CivilDate(year: 2026, month: 12, day: 25)
        )
        let feeCard = HoldingRecord(
            id: "card-fee", kind: .card, institution: "招商银行", name: "经典白金卡",
            cardType: .credit, metadataJSON: CoreJSON.encode(feeMeta), active: true
        )
        let engine = LocalSearchEngine()
        engine.rebuildWorkspace(
            offers: [], participations: [], entitlements: [], holdings: [feeCard],
            asOf: CivilDate(year: 2026, month: 12, day: 20)
        )
        XCTAssertEqual(engine.searchWorkspace(query: "已免年费").holdings.map(\.holding.id), ["card-fee"])
        XCTAssertTrue(engine.searchWorkspace(query: "未免年费").holdings.isEmpty)

        engine.rebuildWorkspace(
            offers: [], participations: [], entitlements: [], holdings: [feeCard],
            asOf: CivilDate(year: 2026, month: 12, day: 26)
        )
        XCTAssertEqual(engine.searchWorkspace(query: "未免年费").holdings.map(\.holding.id), ["card-fee"])
        XCTAssertTrue(engine.searchWorkspace(query: "已免年费").holdings.isEmpty)
    }

    func testKeepAliveExpiryTriggersImmediateSilentReauthAndUndoSourceFlagRefreshesStats() async throws {
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.sys.blind.\(UUID().uuidString)")!
        let client = FlippingAirlineClient()
        let notif = SlowBlockingNotificationClient()
        var silentAttempts = 0

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            airlineClient: client,
            silentReauthExecutor: { issuer, _, _, _ in
                silentAttempts += 1
                client.lock.withLock { client.succeedAfterReauth = true }
                let fresh = AirlineAuthSessionCredential(
                    issuerName: issuer,
                    cookies: [StoredHTTPCookie(name: "sid", value: "v2", domain: "ffp.airchina.com.cn")],
                    endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")]
                )
                return .succeeded(credential: fresh, liveSnapshot: nil)
            },
            notificationClient: notif,
            chatDBURL: root.appendingPathComponent("missing.db"),
            defaults: defaults,
            useSystemKeychain: false
        )
        let runtime = try XCTUnwrap(store.runtime)
        let holding = try store.createManualHolding(
            kind: .membership, institution: "中国国航", name: "凤凰知音",
            network: nil, tier: nil, cardType: nil, last4: "9876", region: "中国内地"
        )
        let account = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "airchina").first { $0.holding?.id == holding.id })
        let initialCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "sid", value: "v1", domain: "ffp.airchina.com.cn")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")],
            lastDirectRefreshAt: Date()
        )
        let fallback = ParsedMileageSnapshot(
            issuerName: "中国国航", programName: "凤凰知音", availableBalance: 20_000, expiryBatchesVerified: true
        )
        _ = await runtime.saveAirlineCredentialAndRefresh(
            initialCred, fallbackSnapshot: fallback, entitlementId: account.id, deferBackgroundRefresh: false
        )
        try await runtime.saveAirlineLoginAccount(
            AirlineLoginAccountCredential(issuerName: "中国国航", username: "u", password: "p"),
            entitlementId: account.id
        )

        // Keep-alive detects `.expired` and immediately invokes silent re-auth instead of waiting 12 hours.
        await runtime.keepAliveShortSessionAirlines()
        XCTAssertEqual(silentAttempts, 1)
        store.reload()
        let recovered = try XCTUnwrap(store.entitlementDetail(entitlementId: account.id, contextHoldingId: nil)?.entitlement)
        XCTAssertFalse(recovered.airlineMetadata.sessionNeedsReauth)
        XCTAssertEqual(recovered.valueDisplay, "30000里程")

        // Undo of `.sourceErrorFlag` immediately updates `sourceHealthStats` and evicts stale `sourceRecord(id:)`.
        let diskDB = try DatabaseContainer(databaseURL: root.appendingPathComponent("library.sqlite"))
        let sourceRepo = SourceRepository(container: diskDB)
        _ = try sourceRepo.captureSource(SourceRecord(
            id: "src-flag-undo", kind: .messages, streamKey: "bank",
            receivedAt: "2026-12-30T08:00:00Z", rawText: "测试短信"
        ))
        store.reload(includeSourceStats: true)
        _ = try store.flagSourceError(id: "src-flag-undo", category: .falseNegative, note: "漏抓")
        store.refreshSourceHealthStats()
        XCTAssertEqual(store.sourceHealthStats.smsFlaggedCount, 1)
        _ = try store.clearSourceError(id: "src-flag-undo")
        store.refreshSourceHealthStats()
        XCTAssertEqual(store.sourceHealthStats.smsFlaggedCount, 0)
        let undoToken = try XCTUnwrap(store.activeToast?.undoToken)
        XCTAssertTrue(store.performUndo(undoToken))
        XCTAssertEqual(store.sourceHealthStats.smsFlaggedCount, 1)
        XCTAssertEqual(store.sourceRecord(id: "src-flag-undo")?.errorCategory, .falseNegative)
    }
}
