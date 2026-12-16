import Foundation

/// Structured separation of cumulative totals, strictly-subsequent comparable deltas,
/// incomparable deltas, remaining gaps, and goal achievement from `participations.logs_json`.
public struct ProgressSummary: Equatable, Sendable {
    public let latestTotal: ProgressSnapshot?
    public let appliedDeltas: [ProgressSnapshot]
    public let incomparableDeltas: [ProgressSnapshot]
    public let effectiveTotal: ScaledQuantity?
    public let latestRemainingGap: ProgressSnapshot?
    public let latestAchievement: ProgressSnapshot?
    public let isAchieved: Bool
    public let headline: ProgressSnapshot?

    public init(
        latestTotal: ProgressSnapshot?,
        appliedDeltas: [ProgressSnapshot],
        incomparableDeltas: [ProgressSnapshot],
        effectiveTotal: ScaledQuantity?,
        latestRemainingGap: ProgressSnapshot?,
        latestAchievement: ProgressSnapshot?,
        isAchieved: Bool,
        headline: ProgressSnapshot?
    ) {
        self.latestTotal = latestTotal
        self.appliedDeltas = appliedDeltas
        self.incomparableDeltas = incomparableDeltas
        self.effectiveTotal = effectiveTotal
        self.latestRemainingGap = latestRemainingGap
        self.latestAchievement = latestAchievement
        self.isAchieved = isAchieved
        self.headline = headline
    }
}

/// Deterministic progress snapshot headline selection and signed-sum entitlement balance calculation.
public enum BalanceCalculator {
    // MARK: - Progress Snapshots (participations.logs_json)

    /// Evaluates active progress logs while keeping cumulative totals, incremental deltas,
    /// remaining-gap notices, and achievement notices strictly separated:
    /// - Effective day is `cutoffDate`, falling back to `createdAt`'s civil date for user-confirmed origins
    ///   (`.manualMac`, `.manualIphone`, `.screenshot`).
    /// - Undated or older/same-day official snapshots never displace a user-confirmed snapshot.
    /// - Independent `.delta` entries are deduplicated by `mergeKey` and added to `latestTotal` ONLY when
    ///   both have known effective days, matching units, distinct sources, and `deltaDay > totalDay`.
    /// - Deltas with `deltaDay < totalDay` are superseded by `latestTotal`; same-day, undated, unit-mismatched,
    ///   or baseline-less deltas are preserved in `incomparableDeltas` and never treated as cumulative totals.
    public static func progressSummary(from logs: [ProgressSnapshot]) -> ProgressSummary {
        let active = SyncMergeRules.mergeProgressLogs(logs, []).filter { $0.deletedAt == nil }
        guard !active.isEmpty else {
            return ProgressSummary(
                latestTotal: nil,
                appliedDeltas: [],
                incomparableDeltas: [],
                effectiveTotal: nil,
                latestRemainingGap: nil,
                latestAchievement: nil,
                isAchieved: false,
                headline: nil
            )
        }

        let totals = active.filter { $0.progressKind == .total }
        let deltas = active.filter { $0.progressKind == .delta }
        let gaps = active.filter { $0.progressKind == .remainingGap }
        let achievements = active.filter { $0.progressKind == .achieved }
        let nonDeltas = active.filter { $0.progressKind != .delta }

        let latestTotal = selectLatestSnapshot(from: totals)
        let latestRemainingGap = selectLatestSnapshot(from: gaps)
        let latestAchievement = selectLatestSnapshot(from: achievements)
        let achieved = active.contains { $0.isAchieved || $0.progressKind == .achieved }

        var appliedDeltas: [ProgressSnapshot] = []
        var incomparableDeltas: [ProgressSnapshot] = []

        let orderedDeltas = deltas.sorted { lhs, rhs in
            compareProgressAscending(progressRank(for: lhs), progressRank(for: rhs))
        }

        if let baseline = latestTotal {
            let baselineDay = effectiveProgressDay(for: baseline)
            let baselineValue = baseline.value
            for delta in orderedDeltas {
                // Same-source dominance: a delta emitted by the same source as the baseline total is already covered.
                if let baseSrc = baseline.sourceId, !baseSrc.isEmpty, delta.sourceId == baseSrc {
                    continue
                }
                guard let baseVal = baselineValue,
                      let deltaVal = delta.value,
                      deltaVal.unit == baseVal.unit,
                      let totalDay = baselineDay,
                      let deltaDay = effectiveProgressDay(for: delta) else {
                    incomparableDeltas.append(delta)
                    continue
                }
                if deltaDay > totalDay {
                    appliedDeltas.append(delta)
                } else if deltaDay == totalDay {
                    incomparableDeltas.append(delta)
                }
                // deltaDay < totalDay is superseded by the newer confirmed cumulative total.
            }
        } else {
            incomparableDeltas = orderedDeltas
        }

        let effectiveTotal: ScaledQuantity?
        if let baseVal = latestTotal?.value {
            let deltaSum = appliedDeltas.compactMap(\.value?.minorUnits).reduce(Int64(0), +)
            effectiveTotal = ScaledQuantity(minorUnits: baseVal.minorUnits + deltaSum, unit: baseVal.unit)
        } else {
            effectiveTotal = nil
        }

        // Non-delta observations (totals, remaining gaps, achievements) compete by cutoffDate / user dominance;
        // incremental deltas never displace a non-delta snapshot and never pose as cumulative totals.
        let headline: ProgressSnapshot?
        if let bestNonDelta = selectLatestSnapshot(from: nonDeltas) {
            if bestNonDelta.progressKind == .total, !appliedDeltas.isEmpty, let effectiveTotal {
                let latestCutoff = ([bestNonDelta.cutoffDate] + appliedDeltas.map(\.cutoffDate))
                    .compactMap { $0 }
                    .max()
                headline = ProgressSnapshot(
                    id: bestNonDelta.id,
                    originKey: bestNonDelta.originKey,
                    label: "累计 \(effectiveTotal.formattedString)",
                    value: effectiveTotal,
                    progressKind: .total,
                    isRemainingGap: false,
                    isAchieved: bestNonDelta.isAchieved,
                    cutoffDate: latestCutoff,
                    origin: bestNonDelta.origin,
                    sourceId: bestNonDelta.sourceId,
                    sourceBlock: bestNonDelta.sourceBlock,
                    createdAt: bestNonDelta.createdAt,
                    deletedAt: nil
                )
            } else {
                headline = bestNonDelta
            }
        } else {
            // Only deltas exist: preserve `.delta` progressKind so callers never mistake it for a cumulative total.
            headline = selectLatestSnapshot(from: deltas)
        }

        return ProgressSummary(
            latestTotal: latestTotal,
            appliedDeltas: appliedDeltas,
            incomparableDeltas: incomparableDeltas,
            effectiveTotal: effectiveTotal,
            latestRemainingGap: latestRemainingGap,
            latestAchievement: latestAchievement,
            isAchieved: achieved,
            headline: headline
        )
    }

    /// Selects the active headline `ProgressSnapshot` from `logs` (ignoring soft-deleted entries).
    /// Non-delta snapshots compete by cutoff date and user-confirmation dominance; strictly-subsequent
    /// comparable `.delta` adjustments fold once into a dominant `.total`, while deltas never displace
    /// cumulative totals or pose as totals.
    public static func headlineProgressSnapshot(from logs: [ProgressSnapshot]) -> ProgressSnapshot? {
        progressSummary(from: logs).headline
    }

    public static func isGoalAchieved(from logs: [ProgressSnapshot]) -> Bool {
        logs.contains { $0.deletedAt == nil && ($0.isAchieved || $0.progressKind == .achieved) }
    }

    private static func effectiveProgressDay(for snapshot: ProgressSnapshot) -> CivilDate? {
        snapshot.cutoffDate ?? (snapshot.origin.isUserConfirmed ? ISO8601Timestamp.civilDate(from: snapshot.createdAt) : nil)
    }

    private static func progressRank(for snapshot: ProgressSnapshot) -> (snapshot: ProgressSnapshot, day: CivilDate?, createdKey: String) {
        (snapshot: snapshot, day: effectiveProgressDay(for: snapshot), createdKey: FieldClock.key(snapshot.createdAt))
    }

    private static func selectLatestSnapshot(from snapshots: [ProgressSnapshot]) -> ProgressSnapshot? {
        var best: (snapshot: ProgressSnapshot, day: CivilDate?, createdKey: String)?
        for snapshot in snapshots {
            let candidate = progressRank(for: snapshot)
            if let current = best {
                if compareProgressAscending(current, candidate) { best = candidate }
            } else {
                best = candidate
            }
        }
        return best?.snapshot
    }

    private static func compareProgressAscending(
        _ lhs: (snapshot: ProgressSnapshot, day: CivilDate?, createdKey: String),
        _ rhs: (snapshot: ProgressSnapshot, day: CivilDate?, createdKey: String)
    ) -> Bool {
        switch (lhs.day, rhs.day) {
        case let (l?, r?) where l != r:
            return l < r
        case (nil, _?):
            return true
        case (_?, nil):
            return false
        default:
            if lhs.snapshot.origin.isUserConfirmed != rhs.snapshot.origin.isUserConfirmed {
                return rhs.snapshot.origin.isUserConfirmed
            }
            if lhs.createdKey != rhs.createdKey {
                return lhs.createdKey < rhs.createdKey
            }
            return lhs.snapshot.id < rhs.snapshot.id
        }
    }

    // MARK: - Entitlement Balances (entitlements.logs_json)

    /// Computes remaining balance from an entitlement's embedded `logs_json` using signed `scale = 2` arithmetic:
    /// 1. Filter out soft-deleted entries (`deletedAt != nil`) and sort ascending by chronological `(effectiveAt, createdAt, id)`.
    /// 2. Pick the latest `balanceCheckpoint` or `calibration` entry as baseline (if any).
    /// 3. Same-source dominance: ignore any `use` or `grant` sharing the baseline's non-nil `sourceId`.
    /// 4. Add signed `deltaMinorUnits` of all strictly subsequent `grant` / `use` entries from other sources.
    public static func remainingBalance(from logs: [EntitlementLogEntry]) -> ScaledQuantity? {
        let active = logs
            .filter { $0.deletedAt == nil }
            .sorted(by: EntitlementLogEntry.chronological)
        guard !active.isEmpty else { return nil }

        if let baselineIdx = active.lastIndex(where: { $0.kind == .balanceCheckpoint || $0.kind == .calibration }) {
            let baseline = active[baselineIdx]
            var total = baseline.deltaMinorUnits
            let unit = baseline.unit

            if baselineIdx + 1 < active.count {
                for entry in active[(baselineIdx + 1)...] {
                    guard entry.kind == .grant || entry.kind == .use else { continue }
                    guard entry.unit == unit else { continue }
                    if let baseSrc = baseline.sourceId, !baseSrc.isEmpty, entry.sourceId == baseSrc {
                        // Same-source dominance: SMS emitting both usage(-1) & checkpoint(5) stays at 5.
                        continue
                    }
                    total += entry.deltaMinorUnits
                }
            }
            return ScaledQuantity(minorUnits: total, unit: unit)
        }

        // No checkpoint yet: pure signed sum of all grants & uses (matching first active entry's unit).
        let unit = active[0].unit
        let sum = active
            .filter { $0.unit == unit && ($0.kind == .grant || $0.kind == .use) }
            .reduce(Int64(0)) { $0 + $1.deltaMinorUnits }
        return ScaledQuantity(minorUnits: sum, unit: unit)
    }

    /// Computes total available remaining balance across an array of entitlements without double-counting
    /// shared pools (deduplicates by `entitlement.id`). Only non-deleted `.available` balance-bearing
    /// families (`.allowancePool`, `.pointsMilesAccount` by default) are summed so discrete voucher usage
    /// logs and expired/used records never corrupt available totals.
    public static func deduplicatedTotalBalance(
        for entitlements: [EntitlementRecord],
        unit: MeasureUnit,
        families: Set<WalletFamily> = [.allowancePool, .pointsMilesAccount]
    ) -> ScaledQuantity {
        var seen = Set<String>()
        var sum: Int64 = 0
        for item in entitlements where item.deletedAt == nil
            && item.state == .available
            && families.contains(item.family)
        {
            guard seen.insert(item.id).inserted else { continue }
            if let bal = remainingBalance(from: item.logs), bal.unit == unit, bal.minorUnits > 0 {
                sum += bal.minorUnits
            }
        }
        return ScaledQuantity(minorUnits: sum, unit: unit)
    }
}
