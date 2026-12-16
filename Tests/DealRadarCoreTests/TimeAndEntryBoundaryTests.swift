import Foundation
import Testing
@testable import DealRadarCore

@Suite("Unified clock ordering and multi-source entry boundaries")
struct TimeAndEntryBoundaryTests {
    // Same instant in 4 wire representations: 2026-12-01 00:00:00 UTC
    let wholeZ = "2026-12-01T00:00:00Z"
    let milliZ = "2026-12-01T00:00:00.000Z"
    let plus08 = "2026-12-01T08:00:00+08:00"
    let minus05 = "2026-11-30T19:00:00-05:00"

    // Strictly later instants
    let halfSecZ = "2026-12-01T00:00:00.500Z"
    let plusOneHourZ = "2026-12-01T01:00:00Z"
    let plusTwoHoursOffset = "2026-12-01T10:00:00+08:00"

    @Test func fieldClockNormalizesOffsetsWholeSecondsAndTies() {
        for rep in [wholeZ, milliZ, plus08, minus05] {
            #expect(FieldClock.key(rep) == milliZ)
        }
        #expect(FieldClock.key(halfSecZ) > FieldClock.key(wholeZ))
        #expect(FieldClock.key(plusOneHourZ) > FieldClock.key(plus08))
        #expect(FieldClock.key(plusTwoHoursOffset) > FieldClock.key(plusOneHourZ))

        // Whole-second vs fractional-second ('.' < 'Z' in ASCII must not invert order)
        #expect(FieldClock.earliest(wholeZ, halfSecZ) == wholeZ)
        #expect(FieldClock.earliest(halfSecZ, wholeZ) == wholeZ)
        #expect(FieldClock.latest(wholeZ, halfSecZ) == halfSecZ)
        #expect(FieldClock.latest(halfSecZ, wholeZ) == halfSecZ)

        // Offset representing earlier instant than UTC string
        #expect(FieldClock.earliest(plus08, plusOneHourZ) == plus08)
        #expect(FieldClock.earliest(plusOneHourZ, plus08) == plus08)
        #expect(FieldClock.latest(plus08, plusOneHourZ) == plusOneHourZ)
        #expect(FieldClock.latest(plusOneHourZ, plus08) == plusOneHourZ)

        // Sequence earliest across mixed representations
        #expect(FieldClock.earliest([plusTwoHoursOffset, halfSecZ, plusOneHourZ, plus08]) == plus08)
        #expect(FieldClock.earliest([String]()) == nil)

        // Equal-instant ties are commutative across all representation pairs
        let ties = [wholeZ, milliZ, plus08, minus05]
        for a in ties {
            for b in ties {
                #expect(FieldClock.earliest(a, b) == FieldClock.earliest(b, a))
                #expect(FieldClock.latest(a, b) == FieldClock.latest(b, a))
                #expect(FieldClock.latest(Optional(a), Optional(b)) == FieldClock.latest(Optional(b), Optional(a)))
                #expect(FieldClock.pick("left", "right", at: a, b) == FieldClock.pick("right", "left", at: b, a))
            }
        }

        // Sequential tick advances strictly past offset/whole-second predecessor
        let advancedFromOffset = FieldClock.next(wholeZ, after: plus08)
        #expect(FieldClock.key(advancedFromOffset) > FieldClock.key(plus08))
        let advancedFromWhole = FieldClock.next(minus05, after: wholeZ)
        #expect(FieldClock.key(advancedFromWhole) > FieldClock.key(wholeZ))
    }

    @Test func lateIntermediateVersionCannotReplaceNewerTerms() {
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for start in [wholeZ, milliZ, plus08, minus05] {
            let versions = [start, halfSecZ, "2026-12-01T00:00:00.900Z"].enumerated().map { i, stamp in
                OfferRecord(id: "offer", issuer: "Bank", title: "v\(i)", benefit: "10", category: .taskCampaign, aiUpdatedAt: stamp)
            }
            for order in orders {
                let merged = order.dropFirst().reduce(versions[order[0]]) {
                    SyncMergeRules.mergeOffer(local: $0, remote: versions[$1])
                }
                #expect(merged.title == "v2" && merged.aiUpdatedAt == versions[2].aiUpdatedAt)
            }
        }
    }

    @Test func syncMergeUnifiesClocksAcrossEntitiesAndConvergesBothWays() {
        // 1. Offer clocks (publishedAt, createdAt, aiUpdatedAt, unlock vs lock)
        let offerA = OfferRecord(
            id: "o1",
            issuer: "Bank",
            title: "LockedOld",
            benefit: "10",
            category: .taskCampaign,
            publishedAt: plus08,
            createdAt: wholeZ,
            aiUpdatedAt: wholeZ,
            userFieldTs: ["title": plus08, "benefit": wholeZ]
        )
        let offerB = OfferRecord(
            id: "o1",
            issuer: "Bank",
            title: "UnlockedFresh",
            benefit: "20",
            category: .taskCampaign,
            publishedAt: plusOneHourZ,
            createdAt: halfSecZ,
            aiUpdatedAt: halfSecZ,
            userFieldTs: ["unlock:title": wholeZ, "benefit": halfSecZ]
        )
        let offerAB = SyncMergeRules.mergeOffer(local: offerA, remote: offerB)
        let offerBA = SyncMergeRules.mergeOffer(local: offerB, remote: offerA)
        #expect(offerAB == offerBA)
        #expect(offerAB.publishedAt == plus08)
        #expect(offerAB.createdAt == wholeZ)
        #expect(offerAB.aiUpdatedAt == halfSecZ)
        #expect(!offerAB.isFieldProtected("title") && offerAB.title == "UnlockedFresh")
        #expect(offerAB.benefit == "20")

        // 2. Participation clocks + personal reminder tombstones + progress log sorting/tombstones
        let partA = ParticipationRecord(
            id: "p1",
            offerId: "o1",
            periodKey: "2026-12",
            personalReminders: [
                PersonalReminderTime(id: "r1", fireAt: plusOneHourZ, updatedAt: wholeZ, deletedAt: wholeZ)
            ],
            logs: [
                ProgressSnapshot(id: "log-half", label: "Half", origin: .official, createdAt: halfSecZ, deletedAt: halfSecZ),
                ProgressSnapshot(id: "log-late", label: "Late", origin: .official, createdAt: plusOneHourZ)
            ],
            createdAt: plusOneHourZ,
            aiUpdatedAt: wholeZ
        )
        let partB = ParticipationRecord(
            id: "p1",
            offerId: "o1",
            periodKey: "2026-12",
            personalReminders: [
                PersonalReminderTime(id: "r1", fireAt: plusOneHourZ, updatedAt: halfSecZ, deletedAt: halfSecZ)
            ],
            logs: [
                ProgressSnapshot(id: "log-half", label: "Half", origin: .official, createdAt: halfSecZ, deletedAt: wholeZ),
                ProgressSnapshot(id: "log-early", label: "Early", origin: .official, createdAt: plus08)
            ],
            createdAt: plus08,
            aiUpdatedAt: halfSecZ
        )
        let partAB = SyncMergeRules.mergeParticipation(local: partA, remote: partB)
        let partBA = SyncMergeRules.mergeParticipation(local: partB, remote: partA)
        #expect(partAB == partBA)
        #expect(partAB.createdAt == plus08)
        #expect(partAB.aiUpdatedAt == halfSecZ)
        #expect(partAB.personalReminders.first?.deletedAt == halfSecZ)
        #expect(partAB.logs.map(\.id) == ["log-early", "log-half", "log-late"])
        #expect(partAB.logs.first { $0.id == "log-half" }?.deletedAt == halfSecZ)

        // 3. Entitlement & airline clocks + ledger tombstones
        var metaA = AirlineMetadata(qualifyingMiles: .init(minorUnits: 1000, unit: .miles), lastRefreshedAt: wholeZ)
        metaA.calibratedAt = plus08
        metaA.redeemableVerifiedAt = wholeZ
        var metaB = AirlineMetadata(qualifyingMiles: .init(minorUnits: 2000, unit: .miles), lastRefreshedAt: halfSecZ)
        metaB.redeemableVerifiedAt = halfSecZ

        let entA = EntitlementRecord(
            id: "e1",
            family: .pointsMilesAccount,
            issuer: "Air",
            title: "Miles",
            valueDisplay: "1000",
            airlineMetadata: metaA,
            logs: [
                EntitlementLogEntry(id: "el1", kind: .grant, deltaMinorUnits: 100, unit: .miles,
                                    effectiveAt: plus08, origin: .official, createdAt: wholeZ, deletedAt: wholeZ)
            ],
            createdAt: halfSecZ,
            systemUpdatedAt: wholeZ
        )
        let entB = EntitlementRecord(
            id: "e1",
            family: .pointsMilesAccount,
            issuer: "Air",
            title: "Miles",
            valueDisplay: "2000",
            airlineMetadata: metaB,
            logs: [
                EntitlementLogEntry(id: "el1", kind: .grant, deltaMinorUnits: 100, unit: .miles,
                                    effectiveAt: plus08, origin: .official, createdAt: wholeZ, deletedAt: halfSecZ)
            ],
            createdAt: wholeZ,
            systemUpdatedAt: halfSecZ
        )
        let entAB = SyncMergeRules.mergeEntitlement(local: entA, remote: entB)
        let entBA = SyncMergeRules.mergeEntitlement(local: entB, remote: entA)
        #expect(entAB == entBA)
        #expect(entAB.createdAt == wholeZ)
        #expect(entAB.systemUpdatedAt == halfSecZ)
        #expect(entAB.airlineMetadata.qualifyingMiles?.minorUnits == 2000)
        #expect(entAB.airlineMetadata.redeemableVerifiedAt == halfSecZ)
        #expect(!entAB.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(entAB.logs.first?.deletedAt == halfSecZ)

        // 4. Holding & UserProfile clocks
        let holdA = HoldingRecord(id: "h1", kind: .card, institution: "Bank", name: "Card", createdAt: halfSecZ, updatedAt: wholeZ)
        let holdB = HoldingRecord(id: "h1", kind: .card, institution: "Bank", name: "Card", createdAt: plus08, updatedAt: halfSecZ)
        let holdAB = SyncMergeRules.mergeHolding(local: holdA, remote: holdB)
        let holdBA = SyncMergeRules.mergeHolding(local: holdB, remote: holdA)
        #expect(holdAB == holdBA)
        #expect(holdAB.createdAt == plus08)
        #expect(holdAB.updatedAt == halfSecZ)

        let profA = UserProfileRecord(quietStartHour: 22, updatedAt: wholeZ)
        let profB = UserProfileRecord(quietStartHour: 23, updatedAt: halfSecZ)
        let profAB = SyncMergeRules.mergeUserProfile(local: profA, remote: profB)
        let profBA = SyncMergeRules.mergeUserProfile(local: profB, remote: profA)
        #expect(profAB == profBA)
        #expect(profAB.quietStartHour == 23)
        #expect(profAB.updatedAt == halfSecZ)
    }

    @Test func equalInstantClockTiesConvergeAcrossWireFormats() {
        let leftOffer = OfferRecord(
            id: "tie-offer",
            issuer: "Bank",
            title: "Alpha",
            benefit: "10",
            category: .directDiscount,
            publishedAt: plus08,
            createdAt: wholeZ,
            aiUpdatedAt: minus05,
            userFieldTs: ["title": plus08]
        )
        let rightOffer = OfferRecord(
            id: "tie-offer",
            issuer: "Bank",
            title: "Beta",
            benefit: "10",
            category: .directDiscount,
            publishedAt: wholeZ,
            createdAt: milliZ,
            aiUpdatedAt: milliZ,
            userFieldTs: ["title": wholeZ]
        )
        let mergedLR = SyncMergeRules.mergeOffer(local: leftOffer, remote: rightOffer)
        let mergedRL = SyncMergeRules.mergeOffer(local: rightOffer, remote: leftOffer)
        #expect(mergedLR == mergedRL)
        #expect(SyncMergeRules.mergeOffer(local: mergedLR, remote: leftOffer) == mergedLR)
        #expect(SyncMergeRules.mergeOffer(local: mergedLR, remote: rightOffer) == mergedLR)

        let log1 = ProgressSnapshot(id: "a", label: "A", origin: .official, createdAt: plus08)
        let log2 = ProgressSnapshot(id: "b", label: "B", origin: .official, createdAt: wholeZ)
        #expect(SyncMergeRules.mergeProgressLogs([log1], [log2]) == SyncMergeRules.mergeProgressLogs([log2], [log1]))
        #expect(SyncMergeRules.mergeProgressLogs([log1], [log2]).map(\.id) == ["a", "b"])
    }

    @Test func sameLinkMultiSourceMergeIsOrderIndependentAndRestoresPerSourceAttributesOnSplit() throws {
        let sms = OfferEntry(
            label: "短信链接",
            kind: .url,
            value: "HTTPS://Promo.Bank.Invalid/Enroll/",
            purpose: .lookup,
            fromPoster: false,
            sourceId: "src-a"
        )
        let poster = OfferEntry(
            label: "海报报名二维码",
            kind: .url,
            value: "https://promo.bank.invalid/Enroll",
            purpose: .enrollment,
            fromPoster: true,
            sourceId: "src-b",
            previewTitle: "官方活动页",
            previewImageHash: "img-b"
        )
        let normalizedSMS = OfferEntry(
            label: "短信链接",
            kind: .url,
            value: "https://promo.bank.invalid/Enroll",
            purpose: .lookup,
            fromPoster: false,
            sourceId: "src-a"
        )

        let forward = EntryNormalizer.mergeAndSort([sms, poster])
        let reverse = EntryNormalizer.mergeAndSort([poster, sms])
        #expect(forward == reverse)
        #expect(CoreJSON.encode(forward) == CoreJSON.encode(reverse))

        let combined = try #require(forward.first)
        #expect(forward.count == 1)
        #expect(combined.label == "海报报名二维码")
        #expect(combined.purpose == .enrollment)
        #expect(combined.fromPoster)
        #expect(combined.sourceId == "src-b")
        #expect(combined.sourceIDs == ["src-a", "src-b"])
        #expect(combined.previewTitle == "官方活动页")

        // Round-trip through JSON preserves multi-source provenance
        let decoded = CoreJSON.decode(OfferEntry.self, from: CoreJSON.encode(combined), default: sms)
        #expect(decoded == combined)

        // Splitting out poster restores SMS label, non-poster flag, purpose, and clears poster-only preview
        let onlySMS = try #require(decoded.removingSources(["src-b"]))
        let onlyPoster = try #require(decoded.keepingSources(["src-b"]))
        #expect(onlySMS == normalizedSMS)
        #expect(onlyPoster == poster)
        #expect(decoded.removingSources(["src-a", "src-b"]) == nil)
        #expect(decoded.keepingSources(["src-missing"]) == nil)
    }

    @Test func threeSourceRemergeAndAllSixTwoStepSplitPermutationsRestoreExactSources() throws {
        let url = "https://promo.bank.invalid/shared"
        let s1 = OfferEntry(
            label: "短信通知",
            kind: .url,
            value: url,
            purpose: .lookup,
            fromPoster: false,
            sourceId: "s1"
        )
        let s2 = OfferEntry(
            label: "海报主二维码",
            kind: .url,
            value: url,
            purpose: .enrollment,
            fromPoster: true,
            sourceId: "s2",
            previewTitle: "官方报名"
        )
        let s3 = OfferEntry(
            label: "社群领券链接",
            kind: .url,
            value: url,
            purpose: .claim,
            fromPoster: false,
            sourceId: "s3",
            previewDescription: "社群补充"
        )
        let byID = ["s1": s1, "s2": s2, "s3": s3]

        let permutations: [[OfferEntry]] = [
            [s1, s2, s3], [s1, s3, s2],
            [s2, s1, s3], [s2, s3, s1],
            [s3, s1, s2], [s3, s2, s1]
        ]
        let canonical = try #require(EntryNormalizer.mergeAndSort(permutations[0]).first)
        for perm in permutations {
            #expect(EntryNormalizer.mergeAndSort(perm) == [canonical])
        }

        // Re-merging already-merged multi-source entries must never lose attributions
        let ab = EntryNormalizer.mergeAndSort([s1, s2])
        let bc = EntryNormalizer.mergeAndSort([s2, s3])
        let ac = EntryNormalizer.mergeAndSort([s1, s3])
        #expect(EntryNormalizer.mergeAndSort(ab + [s3]) == [canonical])
        #expect(EntryNormalizer.mergeAndSort([s1] + bc) == [canonical])
        #expect(EntryNormalizer.mergeAndSort(ab + bc) == [canonical])
        #expect(EntryNormalizer.mergeAndSort(bc + ac) == [canonical])
        #expect(canonical.sourceId == "s2")
        #expect(canonical.sourceIDs == ["s1", "s2", "s3"])

        // Six two-step split orders: remove first, then remove second, leaving third
        let splitOrders: [(String, String, String)] = [
            ("s1", "s2", "s3"), ("s1", "s3", "s2"),
            ("s2", "s1", "s3"), ("s2", "s3", "s1"),
            ("s3", "s1", "s2"), ("s3", "s2", "s1")
        ]
        for (first, second, third) in splitOrders {
            let extractedFirst = try #require(canonical.keepingSources([first]))
            #expect(extractedFirst == byID[first])

            let afterFirst = try #require(canonical.removingSources([first]))
            #expect(afterFirst.sourceIDs == [second, third])
            let expectedPair = try #require(EntryNormalizer.mergeAndSort([byID[second]!, byID[third]!]).first)
            #expect(afterFirst == expectedPair)

            let extractedSecond = try #require(afterFirst.keepingSources([second]))
            #expect(extractedSecond == byID[second])

            let remainingThird = try #require(afterFirst.removingSources([second]))
            #expect(remainingThird == byID[third])
        }
    }

    @Test func unattributedEntrySurvivesSplitAlongsideAttributedSource() throws {
        let manual = OfferEntry(
            label: "手工入口",
            kind: .url,
            value: "https://promo.bank.invalid/manual",
            purpose: .lookup,
            fromPoster: false,
            sourceId: nil
        )
        let poster = OfferEntry(
            label: "海报二维码",
            kind: .url,
            value: "https://promo.bank.invalid/manual",
            purpose: .enrollment,
            fromPoster: true,
            sourceId: "src-poster"
        )

        let forward = EntryNormalizer.mergeAndSort([manual, poster])
        let reverse = EntryNormalizer.mergeAndSort([poster, manual])
        #expect(forward == reverse)

        let merged = try #require(forward.first)
        #expect(merged.sourceIDs == ["src-poster"])
        #expect(merged.fromPoster)
        #expect(merged.keepingSources(["src-poster"]) == poster)
        #expect(merged.removingSources(["src-poster"]) == manual)
    }

    @Test func staleReplayAfterSplitPrunesRemovedSourceAttributesInBothSyncOrders() {
        let sms = OfferEntry(
            label: "短信链接",
            kind: .url,
            value: "https://promo.bank.invalid/go",
            purpose: .lookup,
            fromPoster: false,
            sourceId: "a"
        )
        let poster = OfferEntry(
            label: "海报报名二维码",
            kind: .url,
            value: "https://promo.bank.invalid/go",
            purpose: .enrollment,
            fromPoster: true,
            sourceId: "b",
            previewTitle: "海报预览"
        )
        let evidenceA = OfferEvidence(sourceId: "a", kind: .official, note: "SMS", observedAt: wholeZ)
        let evidenceB = OfferEvidence(sourceId: "b", kind: .official, note: "Poster", observedAt: halfSecZ)

        let staleBeforeSplit = OfferRecord(
            id: "shared-offer",
            issuer: "Bank",
            title: "Promo",
            benefit: "50",
            category: .taskCampaign,
            entries: EntryNormalizer.mergeAndSort([sms, poster]),
            evidence: [evidenceA, evidenceB],
            sourceIds: ["a", "b"],
            publishedAt: wholeZ,
            createdAt: wholeZ,
            aiUpdatedAt: halfSecZ
        )
        let afterSplit = OfferRecord(
            id: "shared-offer",
            issuer: "Bank",
            title: "Promo",
            benefit: "50",
            category: .taskCampaign,
            entries: [sms],
            evidence: [evidenceA],
            splitFromSourceIds: ["b"],
            sourceIds: ["a"],
            publishedAt: wholeZ,
            createdAt: wholeZ,
            aiUpdatedAt: halfSecZ
        )

        for (local, remote) in [(afterSplit, staleBeforeSplit), (staleBeforeSplit, afterSplit)] {
            let merged = SyncMergeRules.mergeOffer(local: local, remote: remote)
            #expect(merged.sourceIds == ["a"])
            #expect(merged.splitFromSourceIds == ["b"])
            #expect(merged.entries == [sms])
            #expect(merged.entries.first?.fromPoster == false)
            #expect(merged.entries.first?.label == "短信链接")
            #expect(merged.entries.first?.purpose == .lookup)
        }
    }
}
