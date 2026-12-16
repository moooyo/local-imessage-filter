import Foundation

/// Deterministic progress snapshot headline selection and signed-sum entitlement balance calculation.
public enum BalanceCalculator {
    // MARK: - Progress Snapshots (participations.logs_json)

    /// Selects the active headline `ProgressSnapshot` from `logs` (ignoring soft-deleted entries).
    /// Rules:
    /// - Effective day is `cutoffDate`, falling back to `createdAt`'s civil date for user-confirmed origins
    ///   (`.manualMac`, `.manualIphone`, `.screenshot`).
    /// - Undated or older/same-day official snapshots never displace a user-confirmed snapshot.
    public static func headlineProgressSnapshot(from logs: [ProgressSnapshot]) -> ProgressSnapshot? {
        var best: (snapshot: ProgressSnapshot, day: CivilDate?, createdKey: String)?
        for snapshot in logs where snapshot.deletedAt == nil {
            let candidate = (
                snapshot: snapshot,
                day: snapshot.cutoffDate ?? (snapshot.origin.isUserConfirmed ? ISO8601Timestamp.civilDate(from: snapshot.createdAt) : nil),
                createdKey: FieldClock.key(snapshot.createdAt)
            )
            if let current = best {
                if compareProgressAscending(current, candidate) { best = candidate }
            } else {
                best = candidate
            }
        }
        return best?.snapshot
    }

    public static func isGoalAchieved(from logs: [ProgressSnapshot]) -> Bool {
        logs.contains { $0.deletedAt == nil && $0.isAchieved }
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

    /// Computes total remaining balance across an array of entitlements without double-counting shared pools
    /// (deduplicates by `entitlement.id`).
    public static func deduplicatedTotalBalance(
        for entitlements: [EntitlementRecord],
        unit: MeasureUnit
    ) -> ScaledQuantity {
        var seen = Set<String>()
        var sum: Int64 = 0
        for item in entitlements where item.deletedAt == nil {
            guard seen.insert(item.id).inserted else { continue }
            if let bal = remainingBalance(from: item.logs), bal.unit == unit {
                sum += bal.minorUnits
            }
        }
        return ScaledQuantity(minorUnits: sum, unit: unit)
    }
}
