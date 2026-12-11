import DealRadarCore
import Foundation
import Testing

@Suite("DealRadar Phase 1B Lifecycle, Calendar & Event-Sourced Progress Ledger Tests")
struct DealRadarPhase1BLedgerTests {

    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    // MARK: - 1. Property-Based CRDT Algebraic Laws (500 Randomized Seeds)

    @Test("CampaignProgressLedger satisfies commutativity, associativity, and idempotency across 500 randomized 3-node seeds")
    func progressLedgerPropertyBasedCRDTConvergence() {
        let dealID = UUID()
        let baseEpoch: TimeInterval = 1_785_600_000 // 2026-08-01
        let tiers = [
            CampaignTier(targetValue: 5_000, rewardDescription: "20元"),
            CampaignTier(targetValue: 10_000, rewardDescription: "50元")
        ]

        for seed in UInt64(1)...500 {
            var rng = SeededRNG(state: seed &* 0x9E3779B97F4A7C15)
            // Generate a shared pool of events, then distribute subsets & concurrent isExcluded toggles across 3 nodes.
            let poolSize = Int(rng.next() % 10) + 4
            var sharedPool: [CampaignProgressEvent] = []
            for idx in 0..<poolSize {
                let offset = Double(rng.next() % 200_000)
                let ts = Date(timeIntervalSince1970: baseEpoch + offset)
                let node = ["mac", "ios", "ipad"][idx % 3]
                let hlc = HybridLogicalClock(date: ts, logical: UInt16(idx), nodeID: node).encodedString
                if rng.next() % 4 == 0 {
                    let val = Double(rng.next() % 12_000)
                    sharedPool.append(.checkpoint(
                        dealID: dealID,
                        periodKey: "2026-08",
                        authoritativeValue: val,
                        asOf: ts,
                        origin: .screenshotCheckpoint,
                        hlcTimestamp: hlc
                    ))
                } else {
                    let rawMagnitude = Double((rng.next() % 1_500) + 1)
                    let signed = (rng.next() % 3 == 0) ? -rawMagnitude : rawMagnitude
                    sharedPool.append(.delta(
                        dealID: dealID,
                        periodKey: "2026-08",
                        signedDelta: signed,
                        effectiveAt: ts,
                        origin: signed < 0 ? .transactionReversalDelta : .autoTransactionDelta,
                        hlcTimestamp: hlc
                    ))
                }
            }

            func makeReplica(node: String) -> [CampaignProgressEvent] {
                var bag: [CampaignProgressEvent] = []
                for event in sharedPool where rng.next() % 3 != 0 {
                    var copy = event
                    if rng.next() % 5 == 0 {
                        copy.isExcluded = !copy.isExcluded
                        let bump = Date(timeIntervalSince1970: baseEpoch + 250_000 + Double(rng.next() % 500))
                        copy.hlcTimestamp = HybridLogicalClock(
                            date: bump,
                            logical: UInt16(rng.next() % 10),
                            nodeID: node
                        ).encodedString
                    }
                    bag.append(copy)
                }
                return bag
            }

            let a = makeReplica(node: "mac")
            let b = makeReplica(node: "ios")
            let c = makeReplica(node: "ipad")

            // Commutativity: derive(merge(A, B)) == derive(merge(B, A))
            let ab = CampaignProgressLedger.mergeEventSets(a, b)
            let ba = CampaignProgressLedger.mergeEventSets(b, a)
            #expect(ab == ba)
            let derivedAB = CampaignProgressLedger.derive(events: ab, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            let derivedBA = CampaignProgressLedger.derive(events: ba, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            #expect(derivedAB == derivedBA)

            // Associativity: derive(merge(merge(A, B), C)) == derive(merge(A, merge(B, C)))
            let ab_c = CampaignProgressLedger.mergeEventSets(ab, c)
            let a_bc = CampaignProgressLedger.mergeEventSets(a, CampaignProgressLedger.mergeEventSets(b, c))
            #expect(ab_c == a_bc)
            let derivedABC1 = CampaignProgressLedger.derive(events: ab_c, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            let derivedABC2 = CampaignProgressLedger.derive(events: a_bc, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            #expect(derivedABC1 == derivedABC2)

            // Idempotency: derive(merge(A, A)) == derive(A)
            let aa = CampaignProgressLedger.mergeEventSets(a, a)
            let derivedA = CampaignProgressLedger.derive(events: a, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            let derivedAA = CampaignProgressLedger.derive(events: aa, periodKey: "2026-08", targetValue: 10_000, tiers: tiers, unit: .cny)
            #expect(derivedAA == derivedA)
        }
    }

    // MARK: - 2. Whole-Second Truncation ISO-8601 Convergence

    @Test("Whole-second event truncation prevents sub-second checkpoint/delta cutoff drift across ISO-8601 CloudKit JSON sync")
    func wholeSecondTruncationInvarianceAcrossISO8601() throws {
        let dealID = UUID()
        let cpRaw = Date(timeIntervalSince1970: 1_786_000_000.200)
        let deltaRaw = Date(timeIntervalSince1970: 1_786_000_000.800)

        let cp = CampaignProgressEvent.checkpoint(
            dealID: dealID,
            periodKey: "2026-08",
            authoritativeValue: 1_000,
            asOf: cpRaw,
            origin: .screenshotCheckpoint,
            hlcTimestamp: "0000000001-0000-mac"
        )
        let delta = CampaignProgressEvent.delta(
            dealID: dealID,
            periodKey: "2026-08",
            signedDelta: 250,
            effectiveAt: deltaRaw,
            origin: .autoTransactionDelta,
            hlcTimestamp: "0000000002-0000-mac"
        )

        let localDerived = CampaignProgressLedger.derive(events: [cp, delta], periodKey: "2026-08", targetValue: 5_000, tiers: [], unit: .cny)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let roundTripped = try decoder.decode([CampaignProgressEvent].self, from: encoder.encode([cp, delta]))
        let remoteDerived = CampaignProgressLedger.derive(events: roundTripped, periodKey: "2026-08", targetValue: 5_000, tiers: [], unit: .cny)

        #expect(localDerived == remoteDerived)
        #expect(cp.effectiveAt == delta.effectiveAt)
        #expect(localDerived.currentValue == 1_000)
    }

    // MARK: - 3. Middle-Entry Exclusion, Checkpoint Fallback, Re-Inclusion & Post-Hoc Cutoff Replacement

    @Test("Middle-entry exclusion, checkpoint exclusion fallback, re-inclusion, and atomic cutoff replacement work cleanly")
    func exclusionFallbackAndCutoffReplacement() {
        let dealID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_786_000_000)
        let t2 = t1.addingTimeInterval(3600)
        let t3 = t1.addingTimeInterval(7200)
        let t4 = t1.addingTimeInterval(10800)

        let d1 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 500, effectiveAt: t1, origin: .autoTransactionDelta, hlcTimestamp: "0000000001-0000-mac")
        var d2 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 300, effectiveAt: t2, origin: .autoTransactionDelta, hlcTimestamp: "0000000002-0000-mac")
        let d3 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 200, effectiveAt: t3, origin: .autoTransactionDelta, hlcTimestamp: "0000000003-0000-mac")

        let before = CampaignProgressLedger.derive(events: [d1, d2, d3], periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        #expect(before.currentValue == 1_000)

        // Exclude middle entry d2 -> sum cleanly drops to 700.
        d2.isExcluded = true
        d2.hlcTimestamp = "0000000004-0000-mac"
        let afterExclude = CampaignProgressLedger.derive(events: [d1, d2, d3], periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        #expect(afterExclude.currentValue == 700)

        // Re-include d2 with newer HLC -> merges back to 1000 against a peer holding the old exclusion.
        var d2Reincluded = d2
        d2Reincluded.isExcluded = false
        d2Reincluded.hlcTimestamp = "0000000005-0000-ios"
        let mergedEvents = CampaignProgressLedger.mergeEventSets([d1, d2, d3], [d1, d2Reincluded, d3])
        let afterReinclude = CampaignProgressLedger.derive(events: mergedEvents, periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        #expect(afterReinclude.currentValue == 1_000)

        // Checkpoint exclusion falls back to prior checkpoint + deltas after prior checkpoint.
        let cp1 = CampaignProgressEvent.checkpoint(dealID: dealID, periodKey: "2026-08", authoritativeValue: 600, asOf: t1, origin: .screenshotCheckpoint, hlcTimestamp: "0000000006-0000-mac")
        var cp2 = CampaignProgressEvent.checkpoint(dealID: dealID, periodKey: "2026-08", authoritativeValue: 1_500, asOf: t4, origin: .screenshotCheckpoint, hlcTimestamp: "0000000007-0000-mac")
        let withCP2 = CampaignProgressLedger.derive(events: [d1, d2Reincluded, d3, cp1, cp2], periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        #expect(withCP2.currentValue == 1_500)

        cp2.isExcluded = true
        cp2.hlcTimestamp = "0000000008-0000-mac"
        let fallbackToCP1 = CampaignProgressLedger.derive(events: [d1, d2Reincluded, d3, cp1, cp2], periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        // cp1 (600 at t1) supersedes d1 (t1), keeps d2 (+300 at t2) and d3 (+200 at t3) -> 1100!
        #expect(fallbackToCP1.verifiedValue == 600)
        #expect(fallbackToCP1.estimatedDelta == 500)
        #expect(fallbackToCP1.currentValue == 1_100)

        // Post-hoc settlement lag adjustment: replace cp2's cutoff from t4 back to t2 so d3 (+200) counts on top!
        var mutableEvents = [d1, d2Reincluded, d3, cp1, CampaignProgressEvent.checkpoint(dealID: dealID, periodKey: "2026-08", authoritativeValue: 1_500, asOf: t4, origin: .screenshotCheckpoint, hlcTimestamp: "0000000009-0000-mac")]
        let targetCPID = mutableEvents.last!.id
        let replaced = CampaignProgressLedger.replaceCheckpointCutoff(
            events: &mutableEvents,
            oldEventID: targetCPID,
            newAsOf: t2,
            hlcExclude: "0000000010-0000-mac",
            hlcNew: "0000000011-0000-mac"
        )
        #expect(replaced != nil)
        let afterCutoffAdjust = CampaignProgressLedger.derive(events: mutableEvents, periodKey: "2026-08", targetValue: 2_000, tiers: [], unit: .cny)
        #expect(afterCutoffAdjust.verifiedValue == 1_500)
        #expect(afterCutoffAdjust.estimatedDelta == 200)
        #expect(afterCutoffAdjust.currentValue == 1_700)
    }

    // MARK: - 4. Bank Screenshot Reconciliation & Pending Match Superseding

    @Test("Screenshot checkpoint supersedes prior SMS deltas and pending matches while adding post-checkpoint deltas")
    func screenshotReconciliationWithoutDoubleCounting() {
        let dealID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_786_100_000)
        let t2 = t1.addingTimeInterval(3600)
        let t3 = t1.addingTimeInterval(7200)
        let t4 = t1.addingTimeInterval(10800)
        let t5 = t1.addingTimeInterval(14400)

        let d1 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 500, effectiveAt: t1, origin: .autoTransactionDelta, hlcTimestamp: "0000000001-0000-mac")
        let d2 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 300, effectiveAt: t2, origin: .autoTransactionDelta, hlcTimestamp: "0000000002-0000-mac")
        let cp = CampaignProgressEvent.checkpoint(dealID: dealID, periodKey: "2026-08", authoritativeValue: 1_250, asOf: t4, origin: .screenshotCheckpoint, hlcTimestamp: "0000000003-0000-ios")
        let d3 = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 120, effectiveAt: t5, origin: .autoTransactionDelta, hlcTimestamp: "0000000004-0000-mac")

        var pendingMatches = [
            TransactionMatchRecord(transactionID: UUID(), dealID: dealID, periodKey: "2026-08", deltaValue: 200, unit: .cny, status: .pendingConfirm, matchedAt: t3),
            TransactionMatchRecord(transactionID: UUID(), dealID: dealID, periodKey: "2026-08", deltaValue: 120, unit: .cny, status: .pendingConfirm, matchedAt: t5)
        ]

        let supersededMatchIDs = TransactionCampaignMatcher.supersedePendingMatches(
            in: &pendingMatches,
            dealID: dealID,
            periodKey: "2026-08",
            asOf: t4
        )
        #expect(supersededMatchIDs == [pendingMatches[0].id])
        #expect(pendingMatches[0].status == .superseded)
        #expect(pendingMatches[1].status == .pendingConfirm)

        let derivedAtT4 = CampaignProgressLedger.derive(events: [d1, d2, cp], periodKey: "2026-08", targetValue: 5_000, tiers: [], unit: .cny)
        #expect(derivedAtT4.verifiedValue == 1_250)
        #expect(derivedAtT4.estimatedDelta == 0)
        #expect(derivedAtT4.currentValue == 1_250)
        #expect(derivedAtT4.supersededDeltaIDs == Set([d1.id, d2.id]))
        #expect(derivedAtT4.formattedBreakdown(unit: .cny) == "银行核对 ¥1250")

        let derivedAtT5 = CampaignProgressLedger.derive(events: [d1, d2, cp, d3], periodKey: "2026-08", targetValue: 5_000, tiers: [], unit: .cny)
        #expect(derivedAtT5.verifiedValue == 1_250)
        #expect(derivedAtT5.estimatedDelta == 120)
        #expect(derivedAtT5.currentValue == 1_370)
        #expect(derivedAtT5.postCheckpointDeltaIDs == Set([d3.id]))
        #expect(derivedAtT5.formattedBreakdown(unit: .cny) == "银行核对 ¥1250 + 短信估算 ¥120")
    }

    // MARK: - 5. Refunds & Downward Corrections Across CloudKit Sync

    @Test("Refunds and downward manual checkpoints survive SyncMergeService without max() clobbering")
    func refundsAndDownwardCorrectionsSurviveSync() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_786_200_000)
        let t1 = t0.addingTimeInterval(300)
        let h0 = HybridLogicalClock(date: t0, logical: 1, nodeID: "mac").encodedString
        let h1 = HybridLogicalClock(date: t1, logical: 1, nodeID: "mac").encodedString

        let spend = CampaignProgressEvent.delta(dealID: id, periodKey: "2026-08", signedDelta: 1_000, effectiveAt: t0, origin: .autoTransactionDelta, hlcTimestamp: h0)
        let refund = CampaignProgressEvent.delta(dealID: id, periodKey: "2026-08", signedDelta: -400, effectiveAt: t1, origin: .transactionReversalDelta, hlcTimestamp: h1)

        // iPhone still holds pre-refund state (¥1,000, awaitingPayout).
        let iphoneStale = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 1_000, periodKey: "2026-08", progressEvents: [spend]),
            issuerName: "招商银行",
            domain: .bank,
            title: "满1000返30",
            lifecycle: .campaign(.awaitingPayout),
            hlcTimestamp: h0
        )
        // Mac received -¥400 refund (¥600, rolled back to inProgress).
        let macRefunded = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 1_000, periodKey: "2026-08", progressEvents: [spend, refund]),
            issuerName: "招商银行",
            domain: .bank,
            title: "满1000返30",
            lifecycle: .campaign(.inProgress),
            hlcTimestamp: h1
        )

        let merged1 = SyncMergeService.merge(local: iphoneStale, remote: macRefunded)
        let merged2 = SyncMergeService.merge(local: macRefunded, remote: iphoneStale)
        #expect(merged1 == merged2)
        #expect(merged1.campaign?.currentValue == 600)
        #expect(merged1.campaignLifecycle == .inProgress)

        // Manual downward checkpoint (5000 -> 500) survives sync against peer holding 5000.
        let typoCP = CampaignProgressEvent.checkpoint(dealID: id, periodKey: "2026-08", authoritativeValue: 5_000, asOf: t0, origin: .manualCheckpoint, hlcTimestamp: h0)
        let fixCP = CampaignProgressEvent.checkpoint(dealID: id, periodKey: "2026-08", authoritativeValue: 500, asOf: t1, origin: .manualCheckpoint, hlcTimestamp: h1)

        let peerHigh = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 10_000, periodKey: "2026-08", progressEvents: [typoCP]),
            issuerName: "招商银行",
            domain: .bank,
            title: "满1万返50",
            lifecycle: .campaign(.inProgress),
            hlcTimestamp: h0
        )
        let peerFixed = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 10_000, periodKey: "2026-08", progressEvents: [typoCP, fixCP]),
            issuerName: "招商银行",
            domain: .bank,
            title: "满1万返50",
            lifecycle: .campaign(.inProgress),
            hlcTimestamp: h1
        )
        let mergedFix = SyncMergeService.merge(local: peerHigh, remote: peerFixed)
        #expect(mergedFix.campaign?.currentValue == 500)

        // Completed campaign NEVER auto-rolls back on refund!
        var iphoneCompleted = iphoneStale
        iphoneCompleted.lifecycle = .campaign(.completed)
        let mergedCompleted = SyncMergeService.merge(local: iphoneCompleted, remote: macRefunded)
        #expect(mergedCompleted.campaign?.currentValue == 600)
        #expect(mergedCompleted.campaignLifecycle == .completed)
    }

    // MARK: - 6. Cross-Timezone CampaignCalendar, Lazy Rollover & Cross-Month Completion Notice

    @Test("CampaignCalendar produces deterministic ISO keys across timezones, lazy rollover converges offline, and delayed completion routes to prior cycle")
    func calendarRolloverAndCrossMonthCompletionNotice() throws {
        // Dec 31, 2026 23:30 Asia/Shanghai == Dec 31, 2026 07:30 America/Los_Angeles -> both must yield identical Asia/Shanghai ISO keys!
        var shanghaiCal = Calendar(identifier: .iso8601)
        shanghaiCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let dec31Night = try #require(shanghaiCal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 30)))
        #expect(CampaignCalendar.periodKey(for: .daily, date: dec31Night) == "2026-12-31")
        #expect(CampaignCalendar.periodKey(for: .monthly, date: dec31Night) == "2026-12")
        #expect(CampaignCalendar.periodKey(for: .weekly, date: dec31Night) == "2026-W53")

        // Independent offline rollovers on Mac and iPhone produce identical deterministic cycle IDs and merge with zero duplicates.
        let dealID = UUID()
        let aug15 = try #require(shanghaiCal.date(from: DateComponents(year: 2026, month: 8, day: 15, hour: 12)))
        let sep02 = try #require(shanghaiCal.date(from: DateComponents(year: 2026, month: 9, day: 2, hour: 10)))
        let augSpend = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-08", signedDelta: 15_000, effectiveAt: aug15, origin: .autoTransactionDelta, hlcTimestamp: "0000000001-0000-mac")
        let sepEarlySpend = CampaignProgressEvent.delta(dealID: dealID, periodKey: "2026-09", signedDelta: 1_200, effectiveAt: sep02, origin: .autoTransactionDelta, hlcTimestamp: "0000000002-0000-mac")

        var macDeal = DealItem(
            id: dealID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "50元微信立减金",
                periodKey: "2026-08",
                progressEvents: [augSpend, sepEarlySpend]
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷",
            lifecycle: .campaign(.inProgress),
            discoveredAt: aug15,
            hlcTimestamp: "0000000002-0000-mac"
        )
        var iphoneDeal = macDeal
        iphoneDeal.campaign?.progressEvents = [augSpend] // iPhone hasn't seen Sep delta yet

        #expect(CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&macDeal, now: sep02) == true)
        #expect(CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&iphoneDeal, now: sep02) == true)

        // Mac preserved its pre-existing Sep delta (¥1,200); both generated the exact same cycle ID for 2026-08!
        #expect(macDeal.campaign?.periodKey == "2026-09")
        #expect(macDeal.campaign?.currentValue == 1_200)
        #expect(macDeal.campaign?.completedCycles.count == 1)
        #expect(macDeal.campaign?.completedCycles.first?.id == iphoneDeal.campaign?.completedCycles.first?.id)
        #expect(macDeal.restoreEpoch == 0)

        let mergedRollover = SyncMergeService.merge(local: macDeal, remote: iphoneDeal)
        #expect(mergedRollover.campaign?.completedCycles.count == 1)
        #expect(mergedRollover.campaign?.periodKey == "2026-09")
        #expect(mergedRollover.campaign?.currentValue == 1_200)

        // Delayed completion SMS arriving on Sep 3 when Sep progress is 0 completes archived 2026-08 cycle instead of 2026-09!
        let sepZeroCampaign = iphoneDeal
        #expect(sepZeroCampaign.campaign?.currentValue == 0)
        #expect(sepZeroCampaign.campaign?.completedCycles.first?.lifecycleAtClose == .inProgress)

        let sep03 = try #require(shanghaiCal.date(from: DateComponents(year: 2026, month: 9, day: 3, hour: 9)))
        var deals = [sepZeroCampaign]
        let rewardSMS = DealItem(
            offerKind: .reward,
            issuerName: "兴业银行",
            domain: .bank,
            title: "50元微信立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "兑换码", value: "CIBSEP03")],
            rawText: "【兴业银行】恭喜您在兴业月月刷活动已达标，赠您50元立减金",
            discoveredAt: sep03
        )
        let updated = DealIngestionPipeline.autoCompleteMatchingCampaign(
            for: rewardSMS,
            completionHint: "兴业月月刷",
            isCompletionNotice: true,
            deals: &deals,
            now: sep03
        )
        #expect(updated?.id == dealID)
        // New period (2026-09) remains cleanly inProgress with ¥0, while prior archived cycle (2026-08) became .completed!
        #expect(deals[0].campaignLifecycle == .inProgress)
        #expect(deals[0].campaign?.currentValue == 0)
        #expect(deals[0].campaign?.completedCycles.first?.periodKey == "2026-08")
        #expect(deals[0].campaign?.completedCycles.first?.lifecycleAtClose == .completed)
        #expect(deals[0].campaign?.linkedRewardDealIDs.contains(rewardSMS.id) == true)
    }

    // MARK: - 7. Derived Expiration, RestoreEpoch & CrossDeviceDedup Ledger Re-Parenting

    @Test("Derived expiration never mutates lifecycle, restoreEpoch beats older terminal state, and CrossDeviceDedup migrates loser progress events")
    func lifecycleDerivedExpiryRestoreEpochAndDedupMigration() {
        let t0 = Date(timeIntervalSince1970: 1_786_000_000)
        let day31 = t0.addingTimeInterval(31 * 86_400)
        let day46 = t0.addingTimeInterval(46 * 86_400)

        // Undated reward expires after 30d unless userEdited; undated recurring campaign expires after 45d.
        let undatedReward = DealItem(issuerName: "招商银行", title: "无截止券", lifecycle: .reward(.available), discoveredAt: t0)
        #expect(undatedReward.isEffectivelyExpired(now: t0.addingTimeInterval(10 * 86_400)) == false)
        #expect(undatedReward.isEffectivelyExpired(now: day31) == true)
        #expect(undatedReward.lifecycle == .reward(.available)) // Pure derivation — never persisted!

        let undatedRecurring = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 5_000),
            issuerName: "招商银行",
            title: "月月刷",
            discoveredAt: t0
        )
        #expect(undatedRecurring.isEffectivelyExpired(now: day31) == false)
        #expect(undatedRecurring.isEffectivelyExpired(now: day46) == true)

        // Explicit restoreEpoch beats older remote .redeemed even if HLCs are close.
        let sharedID = UUID()
        let remoteRedeemed = DealItem(
            id: sharedID,
            issuerName: "招商银行",
            title: "美食券",
            lifecycle: .reward(.redeemed),
            restoreEpoch: 0,
            hlcTimestamp: HybridLogicalClock(date: t0.addingTimeInterval(10), logical: 0, nodeID: "ios").encodedString
        )
        let localRestored = DealItem(
            id: sharedID,
            issuerName: "招商银行",
            title: "美食券",
            lifecycle: .reward(.available),
            restoreEpoch: 1,
            hlcTimestamp: HybridLogicalClock(date: t0, logical: 0, nodeID: "mac").encodedString
        )
        let mergedRestore = SyncMergeService.merge(local: localRestored, remote: remoteRedeemed)
        #expect(mergedRestore.lifecycle == .reward(.available))
        #expect(mergedRestore.restoreEpoch == 1)

        // CrossDeviceDedupService re-parents loser campaign progress events to winner's UUID and preserves full derived sum.
        let idA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let evA = CampaignProgressEvent.delta(dealID: idA, periodKey: "2026-08", signedDelta: 3_000, effectiveAt: t0, origin: .autoTransactionDelta, hlcTimestamp: "0000000001-0000-mac")
        let evB = CampaignProgressEvent.delta(dealID: idB, periodKey: "2026-08", signedDelta: 2_500, effectiveAt: t0.addingTimeInterval(60), origin: .manualDelta, hlcTimestamp: "0000000002-0000-ios")

        let macCamp = DealItem(
            id: idA,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 10_000, periodKey: "2026-08", progressEvents: [evA]),
            issuerName: "招商银行",
            title: "招行八月消费挑战",
            expireTime: t0.addingTimeInterval(15 * 86_400),
            discoveredAt: t0
        )
        let iosCamp = DealItem(
            id: idB,
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, targetValue: 10_000, periodKey: "2026-08", progressEvents: [evB]),
            issuerName: "招商银行",
            title: "招行八月消费挑战",
            expireTime: t0.addingTimeInterval(15 * 86_400),
            discoveredAt: t0.addingTimeInterval(120)
        )

        let directives = CrossDeviceDedupService.findMergeDirectives(in: [macCamp, iosCamp], now: t0.addingTimeInterval(180), nodeID: "mac")
        #expect(directives.count == 1)
        #expect(directives[0].winner.id == idA)
        #expect(directives[0].winner.campaign?.currentValue == 5_500)
        #expect(directives[0].winner.campaign?.progressEvents.count == 2)
        #expect(directives[0].winner.campaign?.progressEvents.allSatisfy { $0.dealID == idA } == true)
    }
}
