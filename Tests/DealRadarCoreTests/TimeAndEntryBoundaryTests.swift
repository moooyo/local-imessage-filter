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

    @Test func localMergeUnifiesClocksAndBreaksEqualInstantTiesDeterministically() {
        let logHalfA = ProgressSnapshot(id: "log-half", label: "Half", origin: .official, createdAt: halfSecZ, deletedAt: halfSecZ)
        let logHalfB = ProgressSnapshot(id: "log-half", label: "Half", origin: .official, createdAt: halfSecZ, deletedAt: wholeZ)
        let logEarly = ProgressSnapshot(id: "log-early", label: "Early", origin: .official, createdAt: plus08)
        let logLate = ProgressSnapshot(id: "log-late", label: "Late", origin: .official, createdAt: plusOneHourZ)
        let mergedLogsAB = LocalMerge.mergeProgressLogs([logHalfA, logLate], [logHalfB, logEarly])
        let mergedLogsBA = LocalMerge.mergeProgressLogs([logHalfB, logEarly], [logHalfA, logLate])
        #expect(mergedLogsAB == mergedLogsBA)
        #expect(mergedLogsAB.map(\.id) == ["log-early", "log-half", "log-late"])
        #expect(mergedLogsAB.first { $0.id == "log-half" }?.deletedAt == halfSecZ)

        let tie1 = ProgressSnapshot(id: "a", label: "A", origin: .official, createdAt: plus08)
        let tie2 = ProgressSnapshot(id: "b", label: "B", origin: .official, createdAt: wholeZ)
        #expect(LocalMerge.mergeProgressLogs([tie1], [tie2]) == LocalMerge.mergeProgressLogs([tie2], [tie1]))
        #expect(LocalMerge.mergeProgressLogs([tie1], [tie2]).map(\.id) == ["a", "b"])

        let entLogA = EntitlementLogEntry(id: "el1", kind: .grant, deltaMinorUnits: 100, unit: .miles,
                                          effectiveAt: plus08, origin: .official, createdAt: wholeZ, deletedAt: wholeZ)
        let entLogB = EntitlementLogEntry(id: "el1", kind: .grant, deltaMinorUnits: 100, unit: .miles,
                                          effectiveAt: plus08, origin: .official, createdAt: wholeZ, deletedAt: halfSecZ)
        let mergedEntAB = LocalMerge.mergeEntitlementLogs([entLogA], [entLogB])
        let mergedEntBA = LocalMerge.mergeEntitlementLogs([entLogB], [entLogA])
        #expect(mergedEntAB == mergedEntBA)
        #expect(mergedEntAB.first?.deletedAt == halfSecZ)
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
}
