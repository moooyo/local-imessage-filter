import Foundation

/// Expected business values guard an open editor against concurrent local writes.
public enum WriteConflict: Error, Equatable, Sendable {
    case stale(String)
    case inactive
    case invalidQuantity
}

/// Keeps sequential local edits strictly ordered even within the same millisecond tick
/// and normalizes ISO-8601 instant comparisons across offsets and fractional seconds.
enum FieldClock {
    static func next(_ now: String, after previous: String?) -> String {
        guard let previous, key(now) <= key(previous),
              let prior = ISO8601Timestamp.date(from: previous), ISO8601Timestamp.date(from: now) != nil else { return now }
        return ISO8601Timestamp.string(from: prior.addingTimeInterval(0.001))
    }

    // The common UTC wire forms need no date formatter. Normalize offset and variable-fraction inputs as instants.
    static func key(_ stamp: String?) -> String {
        guard let stamp else { return "" }
        if stamp.hasSuffix("Z") {
            if stamp.utf8.count == 20 { return String(stamp.dropLast()) + ".000Z" }
            if stamp.utf8.count == 24 { return stamp }
        }
        guard let instant = ISO8601Timestamp.date(from: stamp) else { return stamp }
        return ISO8601Timestamp.string(from: instant)
    }

    static func pick<T: Encodable & Equatable>(_ a: T, _ b: T, at left: String?, _ right: String?) -> T {
        if a == b { return a }
        let l = key(left), r = key(right)
        if l != r { return r > l ? b : a }
        return CoreJSON.encode(a).utf8.lexicographicallyPrecedes(CoreJSON.encode(b).utf8) ? b : a
    }

    static func earliest(_ a: String, _ b: String) -> String {
        if a == b { return a }
        let l = key(a), r = key(b)
        if l != r { return l < r ? a : b }
        return a.utf8.lexicographicallyPrecedes(b.utf8) ? a : b
    }

    static func earliest<S: Sequence>(_ stamps: S) -> String? where S.Element == String {
        stamps.reduce(nil) { current, next in
            current.map { earliest($0, next) } ?? next
        }
    }

    static func latest(_ a: String, _ b: String) -> String {
        pick(a, b, at: a, b)
    }

    static func latest(_ a: String?, _ b: String?) -> String? {
        switch (a, b) {
        case (nil, nil): return nil
        case (let x?, nil), (nil, let x?): return x
        case (let x?, let y?): return latest(x, y)
        }
    }
}

/// Local idempotent set-union helpers for embedded arrays (logs, attachments, evidence).
public enum LocalMerge {
    public static func mergeProgressLogs(_ a: [ProgressSnapshot], _ b: [ProgressSnapshot]) -> [ProgressSnapshot] {
        var byKey: [String: ProgressSnapshot] = [:]
        for item in a + b {
            let key = item.mergeKey
            if let existing = byKey[key] {
                var value = FieldClock.pick(existing, item, at: existing.createdAt, item.createdAt)
                if existing.origin == .official, item.origin == .official,
                   existing.sourceId == item.sourceId,
                   existing.progressKind == item.progressKind || existing.value == nil || item.value == nil {
                    if existing.value == nil, item.value != nil { value = item }
                    if item.value == nil, existing.value != nil { value = existing }
                    value = ProgressSnapshot(
                        id: value.id, originKey: value.originKey, label: value.label,
                        value: value.value ?? existing.value ?? item.value, progressKind: value.progressKind,
                        cutoffDate: value.cutoffDate ?? existing.cutoffDate ?? item.cutoffDate, origin: value.origin,
                        sourceId: value.sourceId, sourceBlock: value.sourceBlock, createdAt: value.createdAt
                    )
                }
                value.deletedAt = FieldClock.latest(existing.deletedAt, item.deletedAt)
                byKey[key] = value
            } else {
                byKey[key] = item
            }
        }
        return byKey.values.sorted {
            let left = FieldClock.key($0.createdAt), right = FieldClock.key($1.createdAt)
            if left != right { return left < right }
            return $0.id < $1.id
        }
    }

    public static func mergeEntitlementLogs(_ a: [EntitlementLogEntry], _ b: [EntitlementLogEntry]) -> [EntitlementLogEntry] {
        var byKey: [String: EntitlementLogEntry] = [:]
        for item in a + b {
            let key = item.mergeKey
            if let existing = byKey[key] {
                var value = FieldClock.pick(existing, item, at: existing.createdAt, item.createdAt)
                value.deletedAt = FieldClock.latest(existing.deletedAt, item.deletedAt)
                byKey[key] = value
            } else {
                byKey[key] = item
            }
        }
        return byKey.values.sorted(by: EntitlementLogEntry.chronological)
    }

    public static func mergeAttachments(_ a: [AttachmentRef], _ b: [AttachmentRef]) -> [AttachmentRef] {
        var byHash: [String: AttachmentRef] = [:]
        for item in a + b {
            if let old = byHash[item.sha256] {
                let sources = old.sourceIDs.union(item.sourceIDs)
                let first = old.attributed(to: sources) ?? old
                let second = item.attributed(to: sources) ?? item
                if (old.caption == nil) != (item.caption == nil) {
                    byHash[item.sha256] = old.caption == nil ? second : first
                } else {
                    byHash[item.sha256] = FieldClock.pick(first, second, at: nil, nil)
                }
            } else {
                byHash[item.sha256] = item
            }
        }
        return byHash.values.sorted { $0.sha256 < $1.sha256 }
    }

    public static func mergeEvidence(_ a: [OfferEvidence], _ b: [OfferEvidence]) -> [OfferEvidence] {
        var byKey: [String: OfferEvidence] = [:]
        for item in a + b {
            if let old = byKey[item.dedupKey] {
                let winner = FieldClock.pick(old, item, at: old.observedAt, item.observedAt)
                if old.supportedFields == nil && item.supportedFields == nil {
                    byKey[item.dedupKey] = winner
                } else {
                    let clauses = (old.supportedFitClauses ?? []) + (item.supportedFitClauses ?? [])
                    byKey[item.dedupKey] = winner.withSupport(
                        fields: (old.supportedFields ?? []) + (item.supportedFields ?? []),
                        fitClauses: clauses.sorted { CoreJSON.encode($0) < CoreJSON.encode($1) }
                    )
                }
            } else {
                byKey[item.dedupKey] = item
            }
        }
        return byKey.values.sorted {
            let left = FieldClock.key($0.observedAt), right = FieldClock.key($1.observedAt)
            if left != right { return left < right }
            return $0.dedupKey < $1.dedupKey
        }
    }

    /// Consolidates two local participations for the same `(period_key, subject_holding_id)` during `mergeOffers`.
    static func consolidateParticipation(
        _ local: ParticipationRecord,
        _ incoming: ParticipationRecord
    ) -> ParticipationRecord {
        let localTS = local.userFieldTimestamps
        let incomingTS = incoming.userFieldTimestamps
        var mergedTS = localTS
        for (k, v) in incomingTS {
            mergedTS[k] = mergedTS[k].map { FieldClock.latest($0, v) } ?? v
        }

        var merged = local
        if localTS["enrollment_state"] != nil || incomingTS["enrollment_state"] != nil {
            merged.enrollmentState = FieldClock.pick(
                local.enrollmentState, incoming.enrollmentState,
                at: localTS["enrollment_state"], incomingTS["enrollment_state"]
            )
        } else if localTS["enrollment_evidence"] != nil || incomingTS["enrollment_evidence"] != nil {
            merged.enrollmentState = FieldClock.pick(
                local.enrollmentState, incoming.enrollmentState,
                at: localTS["enrollment_evidence"], incomingTS["enrollment_evidence"]
            )
        } else if local.enrollmentState != incoming.enrollmentState,
                  local.enrollmentState == .notEnrolled || incoming.enrollmentState == .notEnrolled {
            merged.enrollmentState = local.enrollmentState == .notEnrolled ? incoming.enrollmentState : local.enrollmentState
        }

        if localTS["tracking_enabled"] != nil || incomingTS["tracking_enabled"] != nil {
            let l = FieldClock.key(localTS["tracking_enabled"]), r = FieldClock.key(incomingTS["tracking_enabled"])
            if l != r {
                merged.trackingEnabled = r > l ? incoming.trackingEnabled : local.trackingEnabled
            } else {
                merged.trackingEnabled = local.trackingEnabled && incoming.trackingEnabled
            }
        } else if mergedTS["auto_tracked_at"] != nil || mergedTS["auto_track_cleared_at"] != nil {
            merged.trackingEnabled = FieldClock.key(mergedTS["auto_tracked_at"]) > FieldClock.key(mergedTS["auto_track_cleared_at"])
        } else {
            merged.trackingEnabled = local.trackingEnabled || incoming.trackingEnabled
        }

        merged.reminderLevel = FieldClock.pick(
            local.reminderLevel, incoming.reminderLevel,
            at: localTS["reminder_level"], incomingTS["reminder_level"]
        )

        var occStates = local.occurrenceStates
        for (k, rVal) in incoming.occurrenceStates {
            if let lVal = occStates[k] {
                occStates[k] = FieldClock.pick(lVal, rVal, at: lVal.updatedAt, rVal.updatedAt)
            } else {
                occStates[k] = rVal
            }
        }
        merged.occurrenceStates = occStates

        var prById: [String: PersonalReminderTime] = [:]
        for item in local.personalReminders + incoming.personalReminders {
            if let old = prById[item.id] {
                var winner = FieldClock.pick(old, item, at: old.updatedAt, item.updatedAt)
                winner.deletedAt = FieldClock.latest(old.deletedAt, item.deletedAt)
                prById[item.id] = winner
            } else {
                prById[item.id] = item
            }
        }
        merged.personalReminders = prById.values.sorted { $0.id < $1.id }
        merged.quotaUseIds = ParticipationRecord.canonicalQuotaIDs(local.quotaUseIds + incoming.quotaUseIds)
        merged.logs = mergeProgressLogs(local.logs, incoming.logs)
        merged.sourceIds = Array(Set(local.sourceIds + incoming.sourceIds)).sorted()
        merged.createdAt = FieldClock.earliest(local.createdAt, incoming.createdAt)
        merged.userFieldTimestamps = mergedTS
        return merged
    }
}

extension HoldingRecord {
    /// A draft is compared with its original snapshot, never with the refreshed row as a whole.
    mutating func applyChanges(from draft: Self, basedOn base: Self, now: String) throws {
        guard id == base.id, id == draft.id else { throw WriteConflict.stale("holding") }
        func apply<T: Equatable>(_ key: String, _ path: WritableKeyPath<Self, T>) throws {
            let value = draft[keyPath: path]
            guard value != base[keyPath: path], value != self[keyPath: path] else { return }
            guard self[keyPath: path] == base[keyPath: path] else { throw WriteConflict.stale(key) }
            self[keyPath: path] = value
        }
        try apply("kind", \.kind)
        try apply("institution", \.institution)
        try apply("name", \.name)
        try apply("network", \.network)
        try apply("tier", \.tier)
        try apply("card_type", \.cardType)
        try apply("last4", \.last4)
        try apply("region", \.region)
        try apply("metadata_json", \.metadataJSON)
        try apply("active", \.active)
        canonicalInstitution = IssuerRegistry.canonicalName(for: institution)
    }
}
