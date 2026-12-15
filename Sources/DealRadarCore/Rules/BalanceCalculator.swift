import Foundation

/// Deterministic progress snapshot headline selection and signed-sum entitlement balance calculation.
public enum BalanceCalculator {
    // MARK: - Progress Snapshots (participations.logs_json)

    /// Selects the active headline `ProgressSnapshot` from `logs` (ignoring soft-deleted entries).
    /// Rules:
    /// - Latest snapshot by `cutoffDate` (falling back to `createdAt`) normally wins.
    /// - An older official `cutoffDate` or an undated official snapshot (`cutoffDate == nil`)
    ///   NEVER displaces a newer `isManualOverride` snapshot (though undated notes stay in the timeline).
    public static func headlineProgressSnapshot(from logs: [ProgressSnapshot]) -> ProgressSnapshot? {
        let active = logs.filter { $0.deletedAt == nil }
        guard !active.isEmpty else { return nil }

        let sorted = active.sorted(by: compareSnapshotsDescending)
        let latestManual = sorted.first(where: { $0.isManualOverride })

        for candidate in sorted {
            if let manual = latestManual, !candidate.isManualOverride {
                // Undated official snapshot never displaces a manual override.
                guard let officialCutoff = candidate.cutoffDate else {
                    continue
                }
                if let manualCutoff = manual.cutoffDate {
                    if officialCutoff <= manualCutoff {
                        continue
                    }
                } else {
                    // Manual override had no explicit cutoffDate -> compare against manual's creation civil date.
                    if let manualDay = ISO8601Timestamp.civilDate(from: manual.createdAt),
                       officialCutoff <= manualDay {
                        continue
                    }
                }
            }
            return candidate
        }
        return latestManual ?? sorted.first
    }

    public static func isGoalAchieved(from logs: [ProgressSnapshot]) -> Bool {
        logs.contains { $0.deletedAt == nil && $0.isAchieved }
    }

    private static func compareSnapshotsDescending(_ lhs: ProgressSnapshot, _ rhs: ProgressSnapshot) -> Bool {
        switch (lhs.cutoffDate, rhs.cutoffDate) {
        case let (l?, r?) where l != r:
            return l > r
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            if lhs.isManualOverride != rhs.isManualOverride { return lhs.isManualOverride }
            return lhs.id > rhs.id
        }
    }

    // MARK: - Entitlement Balances (entitlements.logs_json)

    /// Computes remaining balance from an entitlement's embedded `logs_json` using signed `scale = 2` arithmetic:
    /// 1. Filter out soft-deleted entries (`deletedAt != nil`) and sort ascending by `(effectiveAt, createdAt, id)`.
    /// 2. Pick the latest `balanceCheckpoint` or `calibration` entry as baseline (if any).
    /// 3. Same-source dominance: ignore any `use` or `grant` sharing the baseline's non-nil `sourceId`.
    /// 4. Add signed `deltaMinorUnits` of all strictly subsequent `grant` / `use` entries from other sources.
    public static func remainingBalance(from logs: [EntitlementLogEntry]) -> ScaledQuantity? {
        let active = logs
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt < rhs.effectiveAt }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id < rhs.id
            }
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
