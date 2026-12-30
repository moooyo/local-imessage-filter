import Foundation

extension CalendarPlanner {
    // MARK: - Airline Validity Projection (Decision D Single Source of Truth)

    /// Projects verified airline validity events under Decision D:
    /// - Keeps redeemable mile expiry strictly separate from qualification events, even on the same local date.
    /// - Merges same-account, same-local-calendar-date qualifying miles roll-offs, qualifying segments roll-offs,
    ///   and explicit unified qualification evaluation cutoffs into ONE `.qualification` event.
    /// - Suppresses all events on stale expired-login snapshots (`sessionNeedsReauth == true`).
    /// - Suppresses redeemable expiry events on manually calibrated or balance-contradicted snapshots
    ///   (`redeemableBatchesPendingVerification == true` or `hasDisprovedRedeemableExpiryBatches == true`)
    ///   while keeping qualifying events strictly separate and unaffected.
    /// - Never invents dates from missing validity fields or conflates `tierExpiresAt` with a qualification cutoff.
    public static func planAirlineValidityEvents(
        entitlements: [EntitlementRecord],
        localTimeZone: TimeZone = .current,
        asOf referenceInstant: Date? = nil
    ) -> [AirlineValidityEvent] {
        var seenEntitlementIDs = Set<String>()
        var events: [AirlineValidityEvent] = []

        for ent in entitlements {
            guard seenEntitlementIDs.insert(ent.id).inserted else { continue }
            guard isActiveExpirableEntitlement(ent), isAirlineValidityAccount(ent) else { continue }

            let meta = ent.airlineMetadata
            guard !meta.sessionNeedsReauth else { continue }

            let tzID: String
            let accountTZ: TimeZone
            if let configured = meta.accountTimeZone, let resolvedTZ = TimeZone(identifier: configured) {
                tzID = configured
                accountTZ = resolvedTZ
            } else {
                tzID = localTimeZone.identifier
                accountTZ = localTimeZone
            }
            let minLocalDate = referenceInstant.map { civilDate(of: $0, in: accountTZ) }

            let buckets = ent.buckets

            // 1) Redeemable expiry batches (strictly separate from qualifying; optional batchID separates same-day batches)
            if !meta.redeemableBatchesPendingVerification && !ent.hasDisprovedRedeemableExpiryBatches(using: buckets) {
                var redeemGroups: [AirlineEventIdentity: (miles: Int64, buckets: [EntitlementBucket])] = [:]
                for bucket in buckets where bucket.kind == .redeemableExpiry {
                    guard bucket.quantity.minorUnits > 0, let expDate = bucket.expiresAt else { continue }
                    if let minLocalDate, expDate < minLocalDate { continue }
                    let identity = AirlineEventIdentity(
                        entitlementID: ent.id,
                        localDate: expDate,
                        kind: .redeemableExpiry,
                        batchID: bucket.batchID
                    )
                    var cur = redeemGroups[identity] ?? (0, [])
                    cur.miles += bucket.quantity.minorUnits
                    cur.buckets.append(bucket)
                    redeemGroups[identity] = cur
                }

                for (identity, group) in redeemGroups {
                    events.append(
                        AirlineValidityEvent(
                            identity: identity,
                            issuer: ent.issuer,
                            accountTitle: ent.title,
                            programName: meta.programName,
                            timeZoneIdentifier: tzID,
                            isMuted: ent.muted,
                            redeemableMiles: ScaledQuantity(minorUnits: group.miles, unit: .miles),
                            qualifyingMilesRolloff: nil, qualifyingSegmentsRolloff: nil, hasEvaluationCutoff: false,
                            sourceBuckets: group.buckets
                        )
                    )
                }
            }

            // 2) Qualifying rolling roll-offs & explicit unified evaluation cutoff (Decision D: merge by same account + local date)
            struct QualAccumulator {
                var milesMinorUnits: Int64 = 0
                var hasMiles: Bool = false
                var segmentsMinorUnits: Int64 = 0
                var hasSegments: Bool = false
                var hasEvaluationCutoff: Bool = false
                var buckets: [EntitlementBucket] = []
            }
            var qualByDate: [CivilDate: QualAccumulator] = [:]

            for bucket in buckets {
                guard let expDate = bucket.expiresAt else { continue }
                if let minLocalDate, expDate < minLocalDate { continue }
                switch bucket.kind {
                case .redeemableExpiry:
                    continue
                case .qualifyingMilesRolloff:
                    guard bucket.quantity.minorUnits > 0 else { continue }
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.milesMinorUnits += bucket.quantity.minorUnits
                    acc.hasMiles = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                case .qualifyingSegmentsRolloff:
                    guard bucket.quantity.minorUnits > 0 else { continue }
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.segmentsMinorUnits += bucket.quantity.minorUnits
                    acc.hasSegments = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                case .qualifyingEvaluationCutoff:
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.hasEvaluationCutoff = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                }
            }

            if let cutoffDate = meta.qualifyingEvaluationCutoff,
               minLocalDate.map({ cutoffDate >= $0 }) ?? true {
                var acc = qualByDate[cutoffDate] ?? QualAccumulator()
                acc.hasEvaluationCutoff = true
                qualByDate[cutoffDate] = acc
            }

            for (date, acc) in qualByDate {
                guard acc.hasMiles || acc.hasSegments || acc.hasEvaluationCutoff else { continue }
                let identity = AirlineEventIdentity(
                    entitlementID: ent.id,
                    localDate: date,
                    kind: .qualification,
                    batchID: nil
                )
                events.append(
                    AirlineValidityEvent(
                        identity: identity,
                        issuer: ent.issuer,
                        accountTitle: ent.title,
                        programName: meta.programName,
                        timeZoneIdentifier: tzID,
                        isMuted: ent.muted,
                        redeemableMiles: nil,
                        qualifyingMilesRolloff: acc.hasMiles ? ScaledQuantity(minorUnits: acc.milesMinorUnits, unit: .miles) : nil,
                        qualifyingSegmentsRolloff: acc.hasSegments ? ScaledQuantity(minorUnits: acc.segmentsMinorUnits, unit: .count) : nil,
                        hasEvaluationCutoff: acc.hasEvaluationCutoff,
                        sourceBuckets: acc.buckets
                    )
                )
            }
        }

        return events.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if lhs.kind != rhs.kind { return lhs.kind == .redeemableExpiry }
            return lhs.identity.stableID < rhs.identity.stableID
        }
    }
}
