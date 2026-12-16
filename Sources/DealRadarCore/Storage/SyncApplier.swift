import Foundation
import GRDB

// MARK: - Pure Field-Level LWW + Set-Union Conflict Merge Rules

/// Pure field and collection policies; transport metadata is handled by the importer.
public enum SyncMergeRules {
    /// Merges two `OfferRecord` copies (local vs. remote) using per-field `user_field_ts_json` LWW,
    /// deterministic set union on embedded arrays, and `ai_updated_at` on AI-owned fields.
    public static func mergeOffer(local: OfferRecord, remote: OfferRecord) -> OfferRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        var mergedTS = mergeTimestamps(localTS, remoteTS)
        for (marker, stamp) in mergedTS where marker.hasPrefix("unlock:") {
            let key = String(marker.dropFirst("unlock:".count))
            if FieldClock.key(mergedTS[key]) <= FieldClock.key(stamp) {
                mergedTS.removeValue(forKey: key)
            } else {
                mergedTS.removeValue(forKey: marker)
            }
        }

        func pickUserOrAI<T: Encodable & Equatable>(_ key: String, _ lv: T, _ rv: T) -> T {
            if mergedTS[key] != nil { return FieldClock.pick(lv, rv, at: localTS[key], remoteTS[key]) }
            // An older protected copy must not supply a value after the lock was released.
            if (localTS[key] != nil) != (remoteTS[key] != nil) {
                return localTS[key] != nil ? rv : lv
            }
            let marker = "unlock:" + key
            if FieldClock.key(localTS[marker]) != FieldClock.key(remoteTS[marker]) {
                return FieldClock.pick(lv, rv, at: localTS[marker], remoteTS[marker])
            }
            return FieldClock.pick(lv, rv, at: local.aiUpdatedAt, remote.aiUpdatedAt)
        }

        func pickUserOnly<T: Encodable & Equatable>(_ key: String, _ lv: T, _ rv: T) -> T {
            FieldClock.pick(lv, rv, at: localTS[key], remoteTS[key])
        }

        var merged = local
        merged.issuer = pickUserOrAI("issuer", local.issuer, remote.issuer)
        merged.canonicalIssuer = IssuerRegistry.canonicalName(for: merged.issuer)
        merged.title = pickUserOrAI("title", local.title, remote.title)
        merged.benefit = pickUserOrAI("benefit", local.benefit, remote.benefit)
        merged.category = pickUserOrAI("category", local.category, remote.category)
        merged.audience = pickUserOrAI("audience", local.audience, remote.audience)
        merged.cadence = pickUserOrAI("cadence", local.cadence, remote.cadence)
        merged.deadline = pickUserOrAI("deadline", local.deadline, remote.deadline)
        merged.path = pickUserOrAI("path", local.path, remote.path)
        merged.providerKeysJSON = pickUserOrAI("provider_keys_json", local.providerKeysJSON, remote.providerKeysJSON)

        // Split AI fit_json vs. user-owned fit_override & planning_json
        merged.fitJSON = FieldClock.pick(local.fitJSON, remote.fitJSON, at: local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.fitOverride = pickUserOnly("fit_override", local.fitOverride, remote.fitOverride)
        merged.planningJSON = pickUserOrAI("planning_json", local.planningJSON, remote.planningJSON)

        // Pure user-owned metadata fields
        merged.userNotes = pickUserOnly("user_notes", local.userNotes, remote.userNotes)
        merged.isDismissed = pickUserOnly("is_dismissed", local.isDismissed, remote.isDismissed)
        merged.isFavorite = pickUserOnly("is_favorite", local.isFavorite, remote.isFavorite)
        merged.deletedAt = pickUserOnly("deleted_at", local.deletedAt, remote.deletedAt)

        // Pure AI-owned summary
        merged.aiSummaryMarkdown = FieldClock.pick(local.aiSummaryMarkdown, remote.aiSummaryMarkdown,
                                                   at: local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.entityKeys = Array(Set(local.entityKeys + remote.entityKeys)).sorted()
        merged.splitFromIds = Array(Set(local.splitFromIds + remote.splitFromIds)).sorted()
        let removed = Set(local.splitFromSourceIds + remote.splitFromSourceIds)
        merged.splitFromSourceIds = removed.sorted()
        merged.sourceIds = Set(local.sourceIds + remote.sourceIds).subtracting(removed).sorted()
        let entries = (local.entries + remote.entries).compactMap { $0.removingSources(removed) }
        merged.entries = EntryNormalizer.mergeAndSort(entries)
        merged.attachments = mergeAttachments(local.attachments, remote.attachments).compactMap {
            $0.attributed(to: $0.sourceIDs.subtracting(removed))
        }

        merged.publishedAt = FieldClock.earliest(local.publishedAt, remote.publishedAt)
        merged.createdAt = FieldClock.earliest(local.createdAt, remote.createdAt)
        merged.aiUpdatedAt = FieldClock.latest(local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        if let fit = merged.fitPredicate {
            let fitSourceIssuer: String?
            if merged.fitJSON == remote.fitJSON && merged.fitJSON != local.fitJSON {
                fitSourceIssuer = remote.issuer
            } else if merged.fitJSON == local.fitJSON && merged.fitJSON != remote.fitJSON {
                fitSourceIssuer = local.issuer
            } else {
                fitSourceIssuer = nil
            }
            let allowUnlockedReconcile = mergedTS["unlock:issuer"] != nil && fitSourceIssuer != nil
            let (reconciled, wasReconciled) = OfferVisibility.reconciledFitPredicate(
                fit,
                for: merged,
                previousIssuer: fitSourceIssuer,
                requireIssuerLock: !allowUnlockedReconcile
            )
            if wasReconciled {
                merged.fitPredicate = reconciled
            }
        }
        merged.evidence = mergeEvidence(merged.supportedEvidence(from: local), merged.supportedEvidence(from: remote))
            .filter { !removed.contains($0.sourceId) }
        merged.applyCanonicalTrackingState(
            joinedAt: FieldClock.latest(local.effectiveTrackingJoinedAt, remote.effectiveTrackingJoinedAt),
            stoppedAt: FieldClock.latest(local.effectiveTrackingStoppedAt, remote.effectiveTrackingStoppedAt),
            autoTrackedAt: FieldClock.latest(local.effectiveAutoTrackedAt, remote.effectiveAutoTrackedAt),
            autoTrackClearedAt: FieldClock.latest(local.autoTrackClearedAt, remote.autoTrackClearedAt)
        )
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeParticipation(local: ParticipationRecord, remote: ParticipationRecord) -> ParticipationRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)

        let pickUserOrAI = FieldMerge(left: localTS, right: remoteTS, leftSystem: local.aiUpdatedAt, rightSystem: remote.aiUpdatedAt)
        var merged = local
        if localTS["enrollment_state"] != nil || remoteTS["enrollment_state"] != nil {
            merged.enrollmentState = FieldClock.pick(
                local.enrollmentState,
                remote.enrollmentState,
                at: localTS["enrollment_state"],
                remoteTS["enrollment_state"]
            )
        } else if mergedTS["enrollment_evidence"] != nil {
            merged.enrollmentState = FieldClock.pick(local.enrollmentState, remote.enrollmentState,
                at: localTS["enrollment_evidence"], remoteTS["enrollment_evidence"])
        } else if local.enrollmentState == .notEnrolled || remote.enrollmentState == .notEnrolled {
            // Without an explicit user decision, `.notEnrolled` is an unconfirmed default
            // (such as tapping Track offline) and must not overwrite a confirmed official enrollment.
            merged.enrollmentState = local.enrollmentState == .notEnrolled ? remote.enrollmentState : local.enrollmentState
        } else {
            merged.enrollmentState = FieldClock.pick(
                local.enrollmentState,
                remote.enrollmentState,
                at: local.aiUpdatedAt,
                remote.aiUpdatedAt
            )
        }
        if localTS["tracking_enabled"] != nil || remoteTS["tracking_enabled"] != nil {
            let leftKey = FieldClock.key(localTS["tracking_enabled"])
            let rightKey = FieldClock.key(remoteTS["tracking_enabled"])
            if leftKey != rightKey {
                merged.trackingEnabled = rightKey > leftKey ? remote.trackingEnabled : local.trackingEnabled
            } else {
                // On an exact timestamp tie, stop (false) wins over join (true).
                merged.trackingEnabled = local.trackingEnabled && remote.trackingEnabled
            }
        } else if mergedTS["auto_tracked_at"] != nil || mergedTS["auto_track_cleared_at"] != nil {
            merged.trackingEnabled = FieldClock.key(mergedTS["auto_tracked_at"]) > FieldClock.key(mergedTS["auto_track_cleared_at"])
        } else {
            merged.trackingEnabled = local.trackingEnabled || remote.trackingEnabled
        }
        merged.reminderLevel = pickUserOrAI("reminder_level", local.reminderLevel, remote.reminderLevel)
        merged.occurrenceStates = local.occurrenceStates.merging(remote.occurrenceStates) { a, b in
            FieldClock.pick(a, b, at: a.updatedAt, b.updatedAt)
        }
        var reminders: [String: PersonalReminderTime] = [:]
        for item in local.personalReminders + remote.personalReminders {
            if let old = reminders[item.id] {
                var value = FieldClock.pick(old, item, at: old.updatedAt, item.updatedAt)
                value.deletedAt = FieldClock.latest(old.deletedAt, item.deletedAt)
                reminders[item.id] = value
            } else {
                reminders[item.id] = item
            }
        }
        merged.personalReminders = reminders.values.sorted { $0.id < $1.id }
        merged.quotaUseIds = local.quotaUseIds + remote.quotaUseIds
        merged.logs = mergeProgressLogs(local.logs, remote.logs)
        let left = Set(local.sourceIds), right = Set(remote.sourceIds)
        let progressSources = Set(merged.logs.compactMap(\.sourceId))
        merged.sourceIds = left.union(right).filter { id in
            let key = "enrollment_source:" + id
            guard mergedTS[key] != nil, !progressSources.contains(id) else { return true }
            let l = FieldClock.key(localTS[key]), r = FieldClock.key(remoteTS[key])
            if l == r { return left.contains(id) && right.contains(id) }
            return l > r ? left.contains(id) : right.contains(id)
        }.sorted()
        merged.createdAt = FieldClock.earliest(local.createdAt, remote.createdAt)
        merged.aiUpdatedAt = FieldClock.latest(local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeEntitlement(local: EntitlementRecord, remote: EntitlementRecord) -> EntitlementRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        var mergedTS = mergeTimestamps(localTS, remoteTS)

        let pickUserOrSys = FieldMerge(left: localTS, right: remoteTS, leftSystem: local.systemUpdatedAt, rightSystem: remote.systemUpdatedAt)
        var merged = local
        merged.originKey = local.originKey ?? remote.originKey
        merged.issuer = pickUserOrSys("issuer", local.issuer, remote.issuer)
        merged.canonicalIssuer = IssuerRegistry.canonicalName(for: merged.issuer)
        merged.title = pickUserOrSys("title", local.title, remote.title)
        merged.valueDisplay = pickUserOrSys("value_display", local.valueDisplay, remote.valueDisplay)
        merged.credentialCode = pickUserOrSys("credential_code", local.credentialCode, remote.credentialCode)
        merged.entryURL = pickUserOrSys("entry_url", local.entryURL, remote.entryURL)
        merged.expectedPayoutDeadline = pickUserOrSys("expected_payout_deadline", local.expectedPayoutDeadline, remote.expectedPayoutDeadline)
        merged.expiresAt = pickUserOrSys("expires_at", local.expiresAt, remote.expiresAt)
        merged.state = pickUserOrSys("state", local.state, remote.state)
        merged.muted = pickUserOrSys("muted", local.muted, remote.muted)
        merged.deletedAt = pickUserOrSys("deleted_at", local.deletedAt, remote.deletedAt)

        if local.family == .pointsMilesAccount {
            mergeAirline(local, remote, into: &merged)
        } else {
            merged.bucketsJSON = FieldClock.pick(local.bucketsJSON, remote.bucketsJSON, at: local.systemUpdatedAt, remote.systemUpdatedAt)
            merged.metadataJSON = FieldClock.pick(local.metadataJSON, remote.metadataJSON, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        }

        if merged.family == .voucherInstance {
            // Select the whole pairing, not a lexicographic winner per code (which can duplicate a code).
            let a = local.rewardMetadata, b = remote.rewardMetadata
            if a.pairingDecisionID != b.pairingDecisionID {
                let choice = pickUserOrSys("voucher_pairing", a.pairingDecisionID, b.pairingDecisionID)
                let chosen = choice == a.pairingDecisionID ? local : remote
                merged.credentialCode = chosen.credentialCode
                merged.rewardMetadata.pairingDecisionID = choice
                merged.rewardMetadata.pairing = chosen.rewardMetadata.pairing
            } else if let group = a.pairing ?? b.pairing, merged.credentialCode == nil {
                let codes = Set((a.pairing?.codes ?? []) + (b.pairing?.codes ?? []))
                merged.rewardMetadata.pairing = .init(entitlementIDs: group.entitlementIDs, codes: codes.sorted())
            }
        }

        // Set unions
        merged.attachments = mergeAttachments(local.attachments, remote.attachments)
        let left = Set(local.linkedHoldingIds), right = Set(remote.linkedHoldingIds)
        let candidateLinks = left.union(right).filter { id in
            let key = "link:" + id
            let l = localTS[key], r = remoteTS[key]
            if l == nil && r == nil { return true }
            if FieldClock.key(l) == FieldClock.key(r) { return left.contains(id) && right.contains(id) }
            return FieldClock.key(l) > FieldClock.key(r) ? left.contains(id) : right.contains(id)
        }.sorted()
        if merged.family == .allowancePool {
            mergeAllowancePoolEligibility(
                local: local,
                remote: remote,
                localTS: localTS,
                remoteTS: remoteTS,
                allMentionedLinks: left.union(right),
                candidateLinks: candidateLinks,
                mergedTS: &mergedTS,
                into: &merged
            )
        } else {
            merged.linkedHoldingIds = candidateLinks
        }
        merged.ledger = mergeEntitlementLogs(local.ledger, remote.ledger)
        merged.reconcileVoucherState()
        WalletRepository.reconcileAirlineCalibrationMetadata(&merged)
        merged.sourceIds = Array(Set(local.sourceIds + remote.sourceIds)).sorted()

        merged.linkedOfferId = FieldClock.pick(local.linkedOfferId, remote.linkedOfferId, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.linkedParticipationId = FieldClock.pick(local.linkedParticipationId, remote.linkedParticipationId, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.periodKey = FieldClock.pick(local.periodKey, remote.periodKey, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.issuanceBatchId = FieldClock.pick(local.issuanceBatchId, remote.issuanceBatchId, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.createdAt = FieldClock.earliest(local.createdAt, remote.createdAt)
        merged.systemUpdatedAt = FieldClock.latest(local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    private static func mergeAllowancePoolEligibility(
        local: EntitlementRecord,
        remote: EntitlementRecord,
        localTS: [String: String],
        remoteTS: [String: String],
        allMentionedLinks: Set<String>,
        candidateLinks: [String],
        mergedTS: inout [String: String],
        into merged: inout EntitlementRecord
    ) {
        let key = "allowance_eligibility"
        let resolved: AllowancePoolEligibility?
        if localTS[key] != nil || remoteTS[key] != nil {
            resolved = FieldClock.pick(
                local.allowancePoolEligibility,
                remote.allowancePoolEligibility,
                at: localTS[key],
                remoteTS[key]
            )
        } else if !candidateLinks.isEmpty {
            resolved = .limitedToLinkedHoldings
        } else if let le = local.rewardMetadata.allowanceEligibility,
                  let re = remote.rewardMetadata.allowanceEligibility {
            resolved = FieldClock.pick(le, re, at: local.systemUpdatedAt, remote.systemUpdatedAt)
        } else if local.allowancePoolEligibility == .limitedToLinkedHoldings
            || remote.allowancePoolEligibility == .limitedToLinkedHoldings {
            resolved = .limitedToLinkedHoldings
        } else {
            resolved = local.rewardMetadata.allowanceEligibility ?? remote.rewardMetadata.allowanceEligibility
        }

        if resolved == .unrestricted {
            merged.linkedHoldingIds = []
            if let winningTS = mergedTS[key] {
                for id in allMentionedLinks {
                    let linkKey = "link:" + id
                    mergedTS[linkKey] = FieldClock.latest(mergedTS[linkKey], winningTS)
                }
            }
        } else {
            merged.linkedHoldingIds = candidateLinks
        }

        var meta = merged.rewardMetadata
        if meta.allowanceEligibility != resolved {
            meta.allowanceEligibility = resolved
            merged.rewardMetadata = meta
        }
    }

    /// The official snapshot, batch verification and manual calibration have separate clocks.
    /// A phone calibration must not promote the phone's stale status or qualifying figures,
    /// and a balance-only refresh must not overwrite newer verified redeemable buckets.
    private static func mergeAirline(_ local: EntitlementRecord, _ remote: EntitlementRecord, into result: inout EntitlementRecord) {
        let a = local.airlineMetadata, b = remote.airlineMetadata
        let left = FieldClock.latest(a.observationAt, a.lastRefreshedAt)
        let right = FieldClock.latest(b.observationAt, b.lastRefreshedAt)
        var metadata = FieldClock.pick(a, b, at: left, right)
        metadata.calibratedAt = FieldClock.latest(a.calibratedAt, b.calibratedAt)
        metadata.redeemableVerifiedAt = FieldClock.latest(a.redeemableVerifiedAt, b.redeemableVerifiedAt)
        metadata.redeemableInvalidatedAt = FieldClock.latest(a.redeemableInvalidatedAt, b.redeemableInvalidatedAt)
        if let invalidated = FieldClock.latest(metadata.calibratedAt, metadata.redeemableInvalidatedAt) {
            metadata.redeemableBatchesPendingVerification = FieldClock.key(invalidated) >= FieldClock.key(metadata.redeemableVerifiedAt)
        }
        result.airlineMetadata = metadata
        let qualBuckets = FieldClock.pick(
            local.buckets.filter { $0.kind != .redeemableExpiry },
            remote.buckets.filter { $0.kind != .redeemableExpiry },
            at: left,
            right
        )
        let hasVerifiedClock = a.redeemableVerifiedAt != nil || b.redeemableVerifiedAt != nil
        let redeemBuckets = FieldClock.pick(
            local.buckets.filter { $0.kind == .redeemableExpiry },
            remote.buckets.filter { $0.kind == .redeemableExpiry },
            at: hasVerifiedClock ? a.redeemableVerifiedAt : left,
            hasVerifiedClock ? b.redeemableVerifiedAt : right
        )
        result.buckets = qualBuckets + redeemBuckets
    }

    public static func mergeHolding(local: HoldingRecord, remote: HoldingRecord) -> HoldingRecord {
        let left = local.userFieldTimestamps, right = remote.userFieldTimestamps
        func pick<T: Encodable & Equatable>(_ key: String, _ a: T, _ b: T) -> T {
            FieldClock.pick(a, b, at: left[key], right[key])
        }
        var merged = local
        merged.kind = pick("kind", local.kind, remote.kind)
        merged.institution = pick("institution", local.institution, remote.institution)
        merged.canonicalInstitution = IssuerRegistry.canonicalName(for: merged.institution)
        merged.name = pick("name", local.name, remote.name)
        merged.network = pick("network", local.network, remote.network)
        merged.tier = pick("tier", local.tier, remote.tier)
        merged.cardType = pick("card_type", local.cardType, remote.cardType)
        merged.last4 = pick("last4", local.last4, remote.last4)
        merged.region = pick("region", local.region, remote.region)
        merged.metadataJSON = pick("metadata_json", local.metadataJSON, remote.metadataJSON)
        merged.active = pick("active", local.active, remote.active)
        merged.userFieldTimestamps = mergeTimestamps(left, right)
        merged.updatedAt = FieldClock.latest(local.updatedAt, remote.updatedAt)
        merged.createdAt = FieldClock.earliest(local.createdAt, remote.createdAt)
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeUserProfile(local: UserProfileRecord, remote: UserProfileRecord) -> UserProfileRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)

        let pick = FieldMerge(left: localTS, right: remoteTS, leftSystem: local.updatedAt, rightSystem: remote.updatedAt)
        var merged = local
        merged.catalogInitialized = pick("catalog_initialized", local.catalogInitialized, remote.catalogInitialized)
        merged.primaryReminderDevice = pick("primary_reminder_device", local.primaryReminderDevice, remote.primaryReminderDevice)
        merged.quietStartHour = pick("quiet_start_hour", local.quietStartHour, remote.quietStartHour)
        merged.daytimeReminderHour = pick("daytime_reminder_hour", local.daytimeReminderHour, remote.daytimeReminderHour)
        merged.quietEndHour = pick("quiet_end_hour", local.quietEndHour, remote.quietEndHour)
        merged.userFieldTimestamps = mergedTS
        merged.updatedAt = FieldClock.latest(local.updatedAt, remote.updatedAt)
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    // MARK: - Embedded Array Set Unions (Tombstone-Preserving)

    public static func mergeProgressLogs(_ a: [ProgressSnapshot], _ b: [ProgressSnapshot]) -> [ProgressSnapshot] {
        var byKey: [String: ProgressSnapshot] = [:]
        for item in a + b {
            let key = item.mergeKey
            if let existing = byKey[key] {
                var value = FieldClock.pick(existing, item, at: existing.createdAt, item.createdAt)
                // A second observation of an official log is not a second posting. Neither
                // a partial extraction nor an older replica can erase a known value or date.
                if existing.origin == .official, item.origin == .official,
                   existing.sourceId == item.sourceId,
                   existing.progressKind == item.progressKind || existing.value == nil || item.value == nil {
                    if existing.value == nil, item.value != nil { value = item }
                    if item.value == nil, existing.value != nil { value = existing }
                    value = ProgressSnapshot(id: value.id, originKey: value.originKey, label: value.label,
                        value: value.value ?? existing.value ?? item.value, progressKind: value.progressKind,
                        cutoffDate: value.cutoffDate ?? existing.cutoffDate ?? item.cutoffDate, origin: value.origin,
                        sourceId: value.sourceId, sourceBlock: value.sourceBlock, createdAt: value.createdAt)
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
                        providers: (old.supportedProviders ?? []) + (item.supportedProviders ?? []),
                        fitClauses: clauses.sorted { CoreJSON.encode($0) < CoreJSON.encode($1) })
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

    private static func mergeTimestamps(_ a: [String: String], _ b: [String: String]) -> [String: String] {
        var out = a
        for (k, v) in b {
            if let cur = out[k] {
                out[k] = FieldClock.latest(cur, v)
            } else {
                out[k] = v
            }
        }
        return out
    }
}

// MARK: - CloudKit Batch Models & SyncApplier

public struct CloudKitInboundBatch: Sendable {
    public var userProfiles: [UserProfileRecord]
    public var holdings: [HoldingRecord]
    public var offers: [OfferRecord]
    public var participations: [ParticipationRecord]
    public var entitlements: [EntitlementRecord]
    public var deletedRecordIDs: [PendingCKDelete]

    public init(
        userProfiles: [UserProfileRecord] = [],
        holdings: [HoldingRecord] = [],
        offers: [OfferRecord] = [],
        participations: [ParticipationRecord] = [],
        entitlements: [EntitlementRecord] = [],
        deletedRecordIDs: [PendingCKDelete] = []
    ) {
        self.userProfiles = userProfiles
        self.holdings = holdings
        self.offers = offers
        self.participations = participations
        self.entitlements = entitlements
        self.deletedRecordIDs = deletedRecordIDs
    }
}

public struct DirtyRecordsSnapshot: Sendable {
    public let userProfiles: [UserProfileRecord]
    public let holdings: [HoldingRecord]
    public let offers: [OfferRecord]
    public let participations: [ParticipationRecord]
    public let entitlements: [EntitlementRecord]
    public let pendingDeletes: [PendingCKDelete]
}

public struct SyncedRecordAck: Equatable, Hashable, Sendable {
    public let tableName: String
    public let id: String
    public let sentLocalRevision: Int64
    public let ckSystemFields: Data?

    public init(tableName: String, id: String, sentLocalRevision: Int64, ckSystemFields: Data? = nil) {
        self.tableName = tableName
        self.id = id
        self.sentLocalRevision = sentLocalRevision
        self.ckSystemFields = ckSystemFields
    }
}

/// Topological CloudKit inbound importer and race-free `local_revision`-guarded `sync_dirty` outbox.
public final class SyncApplier: Sendable {
    private let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
    }

    public static let remoteDeleteConflictsKVKey = "ck_remote_delete_conflicts"

    private enum MergeMode {
        case inboundRemote
        case serverRecordChanged
    }

    public static func tableName(forRecordType recordType: String) -> String? {
        switch recordType {
        case "Offer": return OfferRecord.databaseTableName
        case "Holding": return HoldingRecord.databaseTableName
        case "Participation": return ParticipationRecord.databaseTableName
        case "Entitlement": return EntitlementRecord.databaseTableName
        case "UserProfile": return UserProfileRecord.databaseTableName
        default: return nil
        }
    }

    /// Imports an inbound CloudKit batch in topological order (`user_profile` -> `holdings` -> `offers` ->
    /// `participations` -> `entitlements`) inside one atomic GRDB transaction.
    /// Clean remote updates keep `sync_dirty = 0`; merged dirty local rows stay `sync_dirty = 1` (and only
    /// increment `local_revision` when the merged payload actually changed, avoiding invalidating a pending ACK
    /// on repeated idempotent replays).
    /// Remote deletions targeting dirty local rows are preserved with durable conflicts in `local_kv`
    /// and blocked from upload instead of silently discarded.
    @discardableResult
    public func applyCloudKitBatch(
        _ batch: CloudKitInboundBatch,
        now: String = ISO8601Timestamp.string()
    ) throws -> CloudKitBatchApplyResult {
        try db.write { db in
            var orphanDeletes: [PendingCKDelete] = []
            var appliedModifications = 0
            // A queued local purge outranks late deliveries. Reuse the outbox only until
            // CloudKit acknowledges the deletion; never retain a permanent purge journal.
            let queued = Set(try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? [])
            func pending(_ type: String, _ id: String) -> Bool {
                queued.contains(PendingCKDelete(recordType: type, recordID: id))
            }

            for remote in batch.userProfiles where !pending("UserProfile", remote.id) {
                _ = try mergeAndPersist(remote, mode: .inboundRemote, in: db, now: now, merge: SyncMergeRules.mergeUserProfile, orphanDeletes: &orphanDeletes)
                appliedModifications += 1
            }
            for remote in batch.holdings where !pending("Holding", remote.id) {
                _ = try mergeAndPersist(remote, mode: .inboundRemote, in: db, now: now, merge: SyncMergeRules.mergeHolding, orphanDeletes: &orphanDeletes)
                appliedModifications += 1
            }
            for remote in batch.offers where !pending("Offer", remote.id) {
                _ = try mergeAndPersist(remote, mode: .inboundRemote, in: db, now: now, merge: SyncMergeRules.mergeOffer, orphanDeletes: &orphanDeletes)
                appliedModifications += 1
            }
            for remote in batch.participations where !pending("Participation", remote.id) {
                _ = try mergeAndPersist(
                    remote,
                    mode: .inboundRemote,
                    in: db,
                    now: now,
                    merge: SyncMergeRules.mergeParticipation,
                    fallbackMatch: Self.matchParticipationScope,
                    orphanDeletes: &orphanDeletes
                )
                appliedModifications += 1
            }
            for remote in batch.entitlements where !pending("Entitlement", remote.id) {
                _ = try mergeAndPersist(
                    remote,
                    mode: .inboundRemote,
                    in: db,
                    now: now,
                    merge: SyncMergeRules.mergeEntitlement,
                    fallbackMatch: Self.matchEntitlementOriginKey,
                    orphanDeletes: &orphanDeletes
                )
                appliedModifications += 1
            }

            let campaigns = Set(batch.offers.map(\.id) + batch.participations.map(\.offerId))
            for id in campaigns.sorted() {
                if let parent = try OfferRecord.fetchOne(db, key: id) {
                    try WalletRepository.reconcileCampaignTracking(parent, in: db, isInbound: true)
                }
            }

            // Remote deletions: preserve dirty local rows with durable conflicts and blocked upload.
            var existingConflicts = try loadRemoteDeleteConflicts(in: db)
            var conflictIndexByKey: [String: Int] = [:]
            for (idx, c) in existingConflicts.enumerated() {
                conflictIndexByKey[Self.conflictKey(tableName: c.tableName, recordID: c.recordID)] = idx
            }
            var conflictsDirty = false
            var newOrUpdatedConflicts: [RemoteDeleteConflict] = []
            var appliedDeletes = 0
            var deletesToClearFromOutbox: [PendingCKDelete] = []

            for del in batch.deletedRecordIDs {
                guard let tableName = Self.tableName(forRecordType: del.recordType) else { continue }
                let cKey = Self.conflictKey(tableName: tableName, recordID: del.recordID)
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT sync_dirty, local_revision FROM \(tableName) WHERE id = ?",
                    arguments: [del.recordID]
                )

                if let row {
                    let isDirty: Bool = row["sync_dirty"]
                    let localRevision: Int64 = row["local_revision"]
                    let alreadyConflicted = conflictIndexByKey[cKey] != nil

                    if isDirty || alreadyConflicted {
                        let conflict = RemoteDeleteConflict(
                            recordType: del.recordType,
                            tableName: tableName,
                            recordID: del.recordID,
                            localRevision: localRevision,
                            detectedAt: now,
                            reason: "remote_deleted_dirty_local_row"
                        )
                        if let existingIdx = conflictIndexByKey[cKey] {
                            existingConflicts[existingIdx] = conflict
                        } else {
                            conflictIndexByKey[cKey] = existingConflicts.count
                            existingConflicts.append(conflict)
                        }
                        conflictsDirty = true
                        newOrUpdatedConflicts.append(conflict)
                        continue
                    }

                    if tableName == HoldingRecord.databaseTableName {
                        try WalletRepository.unlinkDeletedHolding(del.recordID, in: db, now: now, fromRemoteDelete: true)
                    }
                    if tableName == UserProfileRecord.databaseTableName && del.recordID == UserProfileRecord.defaultID {
                        try db.execute(
                            sql: "UPDATE user_profile SET ck_system_fields = NULL WHERE id = ?",
                            arguments: [del.recordID]
                        )
                    } else {
                        try db.execute(sql: "DELETE FROM \(tableName) WHERE id = ?", arguments: [del.recordID])
                        appliedDeletes += 1
                    }
                    deletesToClearFromOutbox.append(del)
                } else {
                    deletesToClearFromOutbox.append(del)
                }
            }

            if conflictsDirty {
                try saveRemoteDeleteConflicts(existingConflicts, in: db, now: now)
            }

            if !deletesToClearFromOutbox.isEmpty {
                let existingPending = try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
                if !existingPending.isEmpty {
                    let clearSet = Set(deletesToClearFromOutbox)
                    let remaining = existingPending.filter { !clearSet.contains($0) }
                    if remaining.count != existingPending.count {
                        try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingCKDeletes, in: db, now: now)
                    }
                }
            }

            let remoteDeletedSet = Set(batch.deletedRecordIDs)
            let orphanDeletesToQueue = orphanDeletes.filter { !remoteDeletedSet.contains($0) }
            if !orphanDeletesToQueue.isEmpty {
                try LocalKVStore.appendPendingCKDeletes(orphanDeletesToQueue, in: db, now: now)
            }

            return CloudKitBatchApplyResult(
                appliedModifications: appliedModifications,
                appliedDeletes: appliedDeletes,
                remoteDeleteConflicts: newOrUpdatedConflicts,
                orphanDeletesQueued: orphanDeletesToQueue
            )
        }
    }

    /// Unified `serverRecordChanged` conflict merge sharing the exact same entity merge rules and
    /// logical-scope / `origin_key` safety nets as `applyCloudKitBatch`.
    public func mergeServerRecordChanged(
        _ remote: ServerRecordConflictInput,
        now: String = ISO8601Timestamp.string()
    ) throws -> ServerRecordConflictResolutionResult {
        try db.write { db in
            var orphanDeletes: [PendingCKDelete] = []
            let output: ServerRecordConflictOutput

            switch remote {
            case .userProfile(let rec):
                output = .userProfile(try mergeAndPersist(rec, mode: .serverRecordChanged, in: db, now: now, merge: SyncMergeRules.mergeUserProfile, orphanDeletes: &orphanDeletes))
            case .holding(let rec):
                output = .holding(try mergeAndPersist(rec, mode: .serverRecordChanged, in: db, now: now, merge: SyncMergeRules.mergeHolding, orphanDeletes: &orphanDeletes))
            case .offer(let rec):
                let parent = try mergeAndPersist(rec, mode: .serverRecordChanged, in: db, now: now, merge: SyncMergeRules.mergeOffer, orphanDeletes: &orphanDeletes)
                try WalletRepository.reconcileCampaignTracking(parent, in: db, isInbound: true)
                output = .offer(try OfferRecord.fetchOne(db, key: parent.id) ?? parent)
            case .participation(let rec):
                let part = try mergeAndPersist(
                    rec, mode: .serverRecordChanged, in: db, now: now, merge: SyncMergeRules.mergeParticipation,
                    fallbackMatch: Self.matchParticipationScope, orphanDeletes: &orphanDeletes
                )
                if let parent = try OfferRecord.fetchOne(db, key: part.offerId) {
                    try WalletRepository.reconcileCampaignTracking(parent, in: db, isInbound: true)
                }
                output = .participation(try ParticipationRecord.fetchOne(db, key: part.id) ?? part)
            case .entitlement(let rec):
                output = .entitlement(try mergeAndPersist(
                    rec,
                    mode: .serverRecordChanged,
                    in: db,
                    now: now,
                    merge: SyncMergeRules.mergeEntitlement,
                    fallbackMatch: Self.matchEntitlementOriginKey,
                    orphanDeletes: &orphanDeletes
                ))
            }

            if !orphanDeletes.isEmpty {
                try LocalKVStore.appendPendingCKDeletes(orphanDeletes, in: db, now: now)
            }

            return ServerRecordConflictResolutionResult(output: output, orphanDeletes: orphanDeletes)
        }
    }

    public func fetchDirtyRecords() throws -> DirtyRecordsSnapshot {
        try db.read { db in
            let conflicts = try loadRemoteDeleteConflicts(in: db)
            let blockedKeys = Set(conflicts.map { Self.conflictKey(tableName: $0.tableName, recordID: $0.recordID) })
            let blockedDeletes = Set(conflicts.map { PendingCKDelete(recordType: $0.recordType, recordID: $0.recordID) })

            func isAllowed(_ table: String, _ id: String) -> Bool {
                !blockedKeys.contains(Self.conflictKey(tableName: table, recordID: id))
            }

            let pendingDeletes = try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []

            return DirtyRecordsSnapshot(
                userProfiles: try UserProfileRecord.filter(Column("sync_dirty") == true).fetchAll(db)
                    .filter { isAllowed(UserProfileRecord.databaseTableName, $0.id) },
                holdings: try HoldingRecord.filter(Column("sync_dirty") == true).fetchAll(db)
                    .filter { isAllowed(HoldingRecord.databaseTableName, $0.id) },
                offers: try OfferRecord.filter(Column("sync_dirty") == true).fetchAll(db)
                    .filter { isAllowed(OfferRecord.databaseTableName, $0.id) },
                participations: try ParticipationRecord.filter(Column("sync_dirty") == true).fetchAll(db)
                    .filter { isAllowed(ParticipationRecord.databaseTableName, $0.id) },
                entitlements: try EntitlementRecord.filter(Column("sync_dirty") == true).fetchAll(db)
                    .filter { isAllowed(EntitlementRecord.databaseTableName, $0.id) },
                pendingDeletes: pendingDeletes.filter { !blockedDeletes.contains($0) }
            )
        }
    }

    public func fetchRemoteDeleteConflicts() throws -> [RemoteDeleteConflict] {
        try db.read { db in
            try loadRemoteDeleteConflicts(in: db)
        }
    }

    public func isUploadBlocked(tableName: String, recordID: String) throws -> Bool {
        try db.read { db in
            let conflicts = try loadRemoteDeleteConflicts(in: db)
            return conflicts.contains { $0.tableName == tableName && $0.recordID == recordID }
        }
    }

    public func isUploadBlocked(recordType: String, recordID: String) throws -> Bool {
        guard let tableName = Self.tableName(forRecordType: recordType) else { return false }
        return try isUploadBlocked(tableName: tableName, recordID: recordID)
    }

    /// Records a durable remote-delete conflict when an outbound save discovers the remote record no longer exists
    /// (e.g., `CKError.unknownItem`) while local dirty changes are still present.
    @discardableResult
    public func recordRemoteDeleteConflictIfDirty(
        recordType: String,
        recordID: String,
        reason: String = "remote_unknown_item_on_save",
        now: String = ISO8601Timestamp.string()
    ) throws -> RemoteDeleteConflict? {
        guard let tableName = Self.tableName(forRecordType: recordType) else { return nil }
        return try db.write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT sync_dirty, local_revision FROM \(tableName) WHERE id = ?",
                arguments: [recordID]
            ) else {
                return nil
            }
            let isDirty: Bool = row["sync_dirty"]
            let localRevision: Int64 = row["local_revision"]
            var conflicts = try loadRemoteDeleteConflicts(in: db)
            let existingIdx = conflicts.firstIndex { $0.tableName == tableName && $0.recordID == recordID }
            guard isDirty || existingIdx != nil else { return nil }

            let conflict = RemoteDeleteConflict(
                recordType: recordType,
                tableName: tableName,
                recordID: recordID,
                localRevision: localRevision,
                detectedAt: now,
                reason: reason
            )
            if let idx = existingIdx {
                conflicts[idx] = conflict
            } else {
                conflicts.append(conflict)
            }
            try saveRemoteDeleteConflicts(conflicts, in: db, now: now)
            return conflict
        }
    }

    /// Race-free CloudKit send acknowledgment: updates `ck_system_fields` and clears `sync_dirty = 0`
    /// ONLY when `local_revision` still matches `sentLocalRevision`, `sync_dirty = 1`, and the row has
    /// no active durable remote-delete conflict.
    @discardableResult
    public func markSyncedIfRevisionMatches(
        acks: [SyncedRecordAck],
        acknowledgedDeletes: [PendingCKDelete] = [],
        now: String = ISO8601Timestamp.string()
    ) throws -> SyncAckApplyResult {
        let allowedTables: Set<String> = ["offers", "holdings", "participations", "entitlements", "user_profile"]
        return try db.write { db in
            let conflicts = try loadRemoteDeleteConflicts(in: db)
            let blockedKeys = Set(conflicts.map { Self.conflictKey(tableName: $0.tableName, recordID: $0.recordID) })
            let blockedDeletes = Set(conflicts.map { PendingCKDelete(recordType: $0.recordType, recordID: $0.recordID) })

            var appliedCount = 0
            var skippedRevisionMismatchCount = 0
            var skippedBlockedConflictCount = 0

            for ack in acks where allowedTables.contains(ack.tableName) {
                if blockedKeys.contains(Self.conflictKey(tableName: ack.tableName, recordID: ack.id)) {
                    skippedBlockedConflictCount += 1
                    continue
                }
                if let sysFields = ack.ckSystemFields {
                    try db.execute(
                        sql: """
                            UPDATE \(ack.tableName)
                            SET ck_system_fields = ?,
                                sync_dirty = 0
                            WHERE id = ? AND local_revision = ? AND sync_dirty = 1
                        """,
                        arguments: [sysFields, ack.id, ack.sentLocalRevision]
                    )
                } else {
                    try db.execute(
                        sql: """
                            UPDATE \(ack.tableName)
                            SET sync_dirty = 0
                            WHERE id = ? AND local_revision = ? AND sync_dirty = 1
                        """,
                        arguments: [ack.id, ack.sentLocalRevision]
                    )
                }
                if db.changesCount > 0 {
                    appliedCount += 1
                } else {
                    skippedRevisionMismatchCount += 1
                }
            }

            var acknowledgedDeleteCount = 0
            if !acknowledgedDeletes.isEmpty {
                let existing = try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
                let allowedAckSet = Set(acknowledgedDeletes.filter { !blockedDeletes.contains($0) })
                let remaining = existing.filter { !allowedAckSet.contains($0) }
                acknowledgedDeleteCount = existing.count - remaining.count
                if remaining.count != existing.count {
                    try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingCKDeletes, in: db, now: now)
                }
            }

            return SyncAckApplyResult(
                appliedCount: appliedCount,
                skippedRevisionMismatchCount: skippedRevisionMismatchCount,
                skippedBlockedConflictCount: skippedBlockedConflictCount,
                acknowledgedDeleteCount: acknowledgedDeleteCount
            )
        }
    }

    // MARK: - Unified Generic Merge & Persist Helper

    private func mergeAndPersist<Record: SyncMergeableRecord>(
        _ remote: Record,
        mode: MergeMode,
        in db: Database,
        now: String,
        merge: (Record, Record) -> Record,
        fallbackMatch: ((Database, Record) throws -> (match: Record, canonicalID: String?, orphanRecordType: String)?)? = nil,
        orphanDeletes: inout [PendingCKDelete]
    ) throws -> Record {
        if mode == .serverRecordChanged {
            let deletes = try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
            if deletes.contains(where: { $0.recordID == remote.id && Self.tableName(forRecordType: $0.recordType) == Record.databaseTableName }) {
                throw WriteConflict.inactive
            }
        }
        if let local = try Record.fetchOne(db, key: remote.id) {
            var merged = merge(local, remote)
            merged.ckSystemFields = remote.ckSystemFields ?? merged.ckSystemFields ?? local.ckSystemFields
            let payloadChanged = !Self.hasEqualPayload(local, merged)
            switch mode {
            case .inboundRemote:
                // A delayed grant can still carry a removed card. Publish the corrected link set,
                // without synthesizing a new scope choice when processing the card deletion.
                let repairsLinks: Bool
                if let peer = remote as? EntitlementRecord, let resolved = merged as? EntitlementRecord {
                    repairsLinks = !Set(peer.linkedHoldingIds).isSubset(of: resolved.linkedHoldingIds)
                } else { repairsLinks = false }
                merged.syncDirty = local.syncDirty || repairsLinks
                merged.localRevision = merged.syncDirty && (payloadChanged || !local.syncDirty)
                    ? local.localRevision + 1 : local.localRevision
            case .serverRecordChanged:
                merged.syncDirty = true
                merged.localRevision = local.localRevision + 1
            }
            try merged.update(db)
            return merged
        } else if let fallback = try fallbackMatch?(db, remote) {
            let winnerID = Self.chooseWinningID(
                localID: fallback.match.id,
                remoteID: remote.id,
                canonicalID: fallback.canonicalID
            )
            var merged = merge(fallback.match, remote)
            merged.id = winnerID

            if winnerID == fallback.match.id {
                // Keep canonical local record's ckSystemFields (not the orphan remote record's system fields).
                merged.ckSystemFields = fallback.match.ckSystemFields
                let payloadChanged = !Self.hasEqualPayload(fallback.match, merged)
                switch mode {
                case .inboundRemote:
                    merged.syncDirty = fallback.match.syncDirty || payloadChanged
                    merged.localRevision = payloadChanged ? fallback.match.localRevision + 1 : fallback.match.localRevision
                case .serverRecordChanged:
                    merged.syncDirty = true
                    merged.localRevision = fallback.match.localRevision + 1
                }
                try merged.update(db)
                if remote.id != fallback.match.id {
                    Self.appendUniqueDelete(
                        PendingCKDelete(recordType: fallback.orphanRecordType, recordID: remote.id),
                        to: &orphanDeletes
                    )
                }
                return merged
            } else {
                // Remote ID wins the deterministic total order: migrate the local row to remote.id
                // so all peers converge on the exact same surviving record instead of deleting each other.
                merged.ckSystemFields = remote.ckSystemFields
                let differsFromRemote = !Self.hasEqualPayload(remote, merged)
                switch mode {
                case .inboundRemote:
                    merged.syncDirty = differsFromRemote || (fallback.match.syncDirty && remote.ckSystemFields == nil)
                    merged.localRevision = merged.syncDirty ? max(1, fallback.match.localRevision + 1) : 0
                case .serverRecordChanged:
                    merged.syncDirty = true
                    merged.localRevision = max(1, fallback.match.localRevision + 1)
                }
                try fallback.match.delete(db)
                try merged.insert(db)
                if Record.databaseTableName == EntitlementRecord.databaseTableName {
                    try ReceiptFact.replaceEntitlementID(fallback.match.id, with: merged.id, in: db)
                }
                if Record.databaseTableName == ParticipationRecord.databaseTableName {
                    try db.execute(sql: "UPDATE receipt_facts SET participation_id = ?, version = version + 1 WHERE participation_id = ?",
                                   arguments: [merged.id, fallback.match.id])
                    try db.execute(
                        sql: """
                            UPDATE entitlements
                            SET linked_participation_id = ?, sync_dirty = 1, local_revision = local_revision + 1
                            WHERE linked_participation_id = ?
                        """,
                        arguments: [merged.id, fallback.match.id]
                    )
                }
                try removeRemoteDeleteConflict(tableName: Record.databaseTableName, recordID: fallback.match.id, in: db, now: now)
                Self.appendUniqueDelete(
                    PendingCKDelete(recordType: fallback.orphanRecordType, recordID: fallback.match.id),
                    to: &orphanDeletes
                )
                return merged
            }
        } else {
            var rec = remote
            switch mode {
            case .inboundRemote:
                rec.syncDirty = false
                rec.localRevision = 0
            case .serverRecordChanged:
                rec.syncDirty = true
                rec.localRevision = 1
            }
            try rec.insert(db)
            return rec
        }
    }

    /// Deterministic total order for duplicate logical-identity records with distinct IDs:
    /// prefer the deterministic UUIDv5 canonical ID if present, otherwise the lexicographically smaller ID.
    private static func chooseWinningID(localID: String, remoteID: String, canonicalID: String?) -> String {
        if let canonicalID {
            if localID == canonicalID { return localID }
            if remoteID == canonicalID { return remoteID }
        }
        return localID < remoteID ? localID : remoteID
    }

    private static func appendUniqueDelete(_ delete: PendingCKDelete, to list: inout [PendingCKDelete]) {
        if !list.contains(delete) {
            list.append(delete)
        }
    }

    private func removeRemoteDeleteConflict(tableName: String, recordID: String, in db: Database, now: String) throws {
        var conflicts = try loadRemoteDeleteConflicts(in: db)
        let originalCount = conflicts.count
        conflicts.removeAll { $0.tableName == tableName && $0.recordID == recordID }
        if conflicts.count != originalCount {
            try saveRemoteDeleteConflicts(conflicts, in: db, now: now)
        }
    }

    private static func hasEqualPayload<Record: SyncMergeableRecord>(_ lhs: Record, _ rhs: Record) -> Bool {
        var a = lhs
        var b = rhs
        a.ckSystemFields = nil
        b.ckSystemFields = nil
        a.syncDirty = false
        b.syncDirty = false
        a.localRevision = 0
        b.localRevision = 0
        return a == b
    }

    private static func matchParticipationScope(
        _ db: Database,
        _ remote: ParticipationRecord
    ) throws -> (match: ParticipationRecord, canonicalID: String?, orphanRecordType: String)? {
        guard let scopeMatch = try ParticipationRecord.fetchOne(
            db,
            sql: """
                SELECT * FROM participations
                WHERE offer_id = ? AND period_key = ? AND COALESCE(subject_holding_id, '') = ?
            """,
            arguments: [remote.offerId, remote.periodKey, remote.subjectHoldingId ?? ""]
        ) else {
            return nil
        }
        let canonical = DeterministicUUID.participationID(
            offerId: remote.offerId,
            periodKey: remote.periodKey,
            subjectHoldingId: remote.subjectHoldingId
        )
        return (scopeMatch, canonical, "Participation")
    }

    private static func matchEntitlementOriginKey(
        _ db: Database,
        _ remote: EntitlementRecord
    ) throws -> (match: EntitlementRecord, canonicalID: String?, orphanRecordType: String)? {
        guard let ok = remote.originKey, !ok.isEmpty,
              let originMatch = try EntitlementRecord.filter(Column("origin_key") == ok).fetchOne(db) else {
            return nil
        }
        let canonical = DeterministicUUID.entitlementID(originKey: ok)
        return (originMatch, canonical, "Entitlement")
    }

    private func loadRemoteDeleteConflicts(in db: Database) throws -> [RemoteDeleteConflict] {
        try LocalKVStore.readCodable([RemoteDeleteConflict].self, key: Self.remoteDeleteConflictsKVKey, in: db) ?? []
    }

    private func saveRemoteDeleteConflicts(_ conflicts: [RemoteDeleteConflict], in db: Database, now: String) throws {
        if conflicts.isEmpty {
            try db.execute(sql: "DELETE FROM local_kv WHERE key = ?", arguments: [Self.remoteDeleteConflictsKVKey])
        } else {
            try LocalKVStore.writeCodable(conflicts, key: Self.remoteDeleteConflictsKVKey, in: db, now: now)
        }
    }

    private static func conflictKey(tableName: String, recordID: String) -> String {
        "\(tableName):\(recordID)"
    }
}

private protocol SyncMergeableRecord: FetchableRecord, MutablePersistableRecord, Equatable {
    var id: String { get set }
    var ckSystemFields: Data? { get set }
    var syncDirty: Bool { get set }
    var localRevision: Int64 { get set }
}

extension UserProfileRecord: SyncMergeableRecord {}
extension HoldingRecord: SyncMergeableRecord {}
extension OfferRecord: SyncMergeableRecord {}
extension ParticipationRecord: SyncMergeableRecord {}
extension EntitlementRecord: SyncMergeableRecord {}

public struct RemoteDeleteConflict: Codable, Equatable, Hashable, Sendable {
    public let recordType: String
    public let tableName: String
    public let recordID: String
    public let localRevision: Int64
    public let detectedAt: String
    public let reason: String

    public init(
        recordType: String,
        tableName: String,
        recordID: String,
        localRevision: Int64,
        detectedAt: String,
        reason: String
    ) {
        self.recordType = recordType
        self.tableName = tableName
        self.recordID = recordID
        self.localRevision = localRevision
        self.detectedAt = detectedAt
        self.reason = reason
    }
}

public struct CloudKitBatchApplyResult: Equatable, Sendable {
    public let appliedModifications: Int
    public let appliedDeletes: Int
    public let remoteDeleteConflicts: [RemoteDeleteConflict]
    public let orphanDeletesQueued: [PendingCKDelete]

    public init(
        appliedModifications: Int = 0,
        appliedDeletes: Int = 0,
        remoteDeleteConflicts: [RemoteDeleteConflict] = [],
        orphanDeletesQueued: [PendingCKDelete] = []
    ) {
        self.appliedModifications = appliedModifications
        self.appliedDeletes = appliedDeletes
        self.remoteDeleteConflicts = remoteDeleteConflicts
        self.orphanDeletesQueued = orphanDeletesQueued
    }
}

public struct SyncAckApplyResult: Equatable, Sendable {
    public let appliedCount: Int
    public let skippedRevisionMismatchCount: Int
    public let skippedBlockedConflictCount: Int
    public let acknowledgedDeleteCount: Int

    public init(
        appliedCount: Int = 0,
        skippedRevisionMismatchCount: Int = 0,
        skippedBlockedConflictCount: Int = 0,
        acknowledgedDeleteCount: Int = 0
    ) {
        self.appliedCount = appliedCount
        self.skippedRevisionMismatchCount = skippedRevisionMismatchCount
        self.skippedBlockedConflictCount = skippedBlockedConflictCount
        self.acknowledgedDeleteCount = acknowledgedDeleteCount
    }
}

public enum ServerRecordConflictInput: Sendable {
    case userProfile(UserProfileRecord)
    case holding(HoldingRecord)
    case offer(OfferRecord)
    case participation(ParticipationRecord)
    case entitlement(EntitlementRecord)
}

public enum ServerRecordConflictOutput: Sendable {
    case userProfile(UserProfileRecord)
    case holding(HoldingRecord)
    case offer(OfferRecord)
    case participation(ParticipationRecord)
    case entitlement(EntitlementRecord)
}

public struct ServerRecordConflictResolutionResult: Sendable {
    public let output: ServerRecordConflictOutput
    public let orphanDeletes: [PendingCKDelete]

    public init(output: ServerRecordConflictOutput, orphanDeletes: [PendingCKDelete] = []) {
        self.output = output
        self.orphanDeletes = orphanDeletes
    }
}
