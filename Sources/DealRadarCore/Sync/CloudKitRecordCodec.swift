import CloudKit
import Foundation

/// Bidirectional `CKRecord` mapper for the 5 synced entity tables and 1 immutable `Attachment` (`CKAsset`).
/// Device-local `sources`, `local_revision`, and Keychain credentials never enter CloudKit.
public enum CloudKitRecordCodec {
    public static let zoneID = CKRecordZone.ID(
        zoneName: "RewardsFilterZone",
        ownerName: CKCurrentUserDefaultName
    )

    public enum RecordType {
        public static let offer = "Offer"
        public static let holding = "Holding"
        public static let participation = "Participation"
        public static let entitlement = "Entitlement"
        public static let userProfile = "UserProfile"
        public static let attachment = "Attachment"
    }

    public struct PayloadTooLarge: Error, Sendable, Equatable {
        public let recordType: String
        public let recordID: String
        public let estimatedBytes: Int
    }

    /// A local policy, not a wire-size measurement. Leave headroom for service metadata.
    /// The codec emits strings, integers and separate CKAssets; never truncate history to fit.
    public static func checkPayloadBudget(_ record: CKRecord) throws {
        var bytes = 0
        for key in record.allKeys() {
            bytes += key.utf8.count
            switch record[key] {
            case let text as String: bytes += text.utf8.count
            case let data as Data: bytes += data.count
            case is CKAsset: break
            default: bytes += 8
            }
        }
        guard bytes <= 900 * 1024 else {
            throw PayloadTooLarge(recordType: record.recordType, recordID: record.recordID.recordName, estimatedBytes: bytes)
        }
    }

    // MARK: - System Fields Encoding

    public static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    public static func makeBaseRecord(
        recordType: String,
        recordName: String,
        systemFields: Data?,
        zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID
    ) -> CKRecord {
        if let systemFields,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            unarchiver.requiresSecureCoding = true
            defer { unarchiver.finishDecoding() }
            if let restored = CKRecord(coder: unarchiver),
               restored.recordType == recordType,
               restored.recordID.recordName == recordName {
                return restored
            }
        }
        let rid = CKRecord.ID(recordName: recordName, zoneID: zoneID)
        return CKRecord(recordType: recordType, recordID: rid)
    }

    // MARK: - Offer

    public static func encode(_ offer: OfferRecord, zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID) -> CKRecord {
        let r = makeBaseRecord(recordType: RecordType.offer, recordName: offer.id, systemFields: offer.ckSystemFields, zoneID: zoneID)
        r["issuer"] = offer.issuer as CKRecordValue
        r["canonical_issuer"] = offer.canonicalIssuer as CKRecordValue
        r["entity_keys_json"] = offer.entityKeysJSON as CKRecordValue
        r["title"] = offer.title as CKRecordValue
        r["benefit"] = offer.benefit as CKRecordValue
        r["category"] = offer.category.rawValue as CKRecordValue
        r["audience"] = offer.audience.rawValue as CKRecordValue
        r["cadence"] = offer.cadence as CKRecordValue?
        r["deadline"] = offer.deadline as CKRecordValue?
        r["path"] = offer.path as CKRecordValue?
        r["fit_json"] = offer.fitJSON as CKRecordValue?
        r["fit_override"] = offer.fitOverride?.rawValue as CKRecordValue?
        r["planning_json"] = offer.planningJSON as CKRecordValue?
        r["entries_json"] = offer.entriesJSON as CKRecordValue
        r["attachments_json"] = offer.attachmentsJSON as CKRecordValue
        r["evidence_json"] = offer.evidenceJSON as CKRecordValue
        r["user_notes"] = offer.userNotes as CKRecordValue?
        r["ai_summary_markdown"] = offer.aiSummaryMarkdown as CKRecordValue?
        r["split_from_ids_json"] = offer.splitFromIdsJSON as CKRecordValue
        r["split_from_source_ids_json"] = offer.splitFromSourceIdsJSON as CKRecordValue
        r["source_ids_json"] = offer.sourceIdsJSON as CKRecordValue
        r["follow_override"] = offer.followOverride?.rawValue as CKRecordValue?
        r["is_favorite"] = (offer.isFavorite ? 1 : 0) as CKRecordValue
        r["tracked_at"] = offer.trackedAt as CKRecordValue?
        r["published_at"] = offer.publishedAt as CKRecordValue
        r["deleted_at"] = offer.deletedAt as CKRecordValue?
        r["created_at"] = offer.createdAt as CKRecordValue
        r["ai_updated_at"] = offer.aiUpdatedAt as CKRecordValue
        r["user_field_ts_json"] = offer.userFieldTsJSON as CKRecordValue
        return r
    }

    public static func decodeOffer(from r: CKRecord) -> OfferRecord? {
        guard r.recordType == RecordType.offer,
              let issuer = r["issuer"] as? String,
              let title = r["title"] as? String,
              let benefit = r["benefit"] as? String,
              let catRaw = r["category"] as? String,
              let category = OfferCategory(rawValue: catRaw) else {
            return nil
        }
        let audience = (r["audience"] as? String).flatMap(AudienceScope.init(rawValue:)) ?? .unknown
        let now = ISO8601Timestamp.string()
        var rec = OfferRecord(
            id: r.recordID.recordName,
            issuer: issuer,
            canonicalIssuer: (r["canonical_issuer"] as? String) ?? IssuerRegistry.canonicalName(for: issuer),
            title: title,
            benefit: benefit,
            category: category,
            audience: audience,
            cadence: r["cadence"] as? String,
            deadline: r["deadline"] as? String,
            path: r["path"] as? String,
            fitOverride: (r["fit_override"] as? String).flatMap(FitOverride.init(rawValue:)),
            userNotes: r["user_notes"] as? String,
            aiSummaryMarkdown: r["ai_summary_markdown"] as? String,
            followOverride: (r["follow_override"] as? String).flatMap(FollowOverride.init(rawValue:)),
            isFavorite: ((r["is_favorite"] as? Int64) ?? (r["is_favorite"] as? Int).map(Int64.init) ?? 0) != 0,
            trackedAt: r["tracked_at"] as? String,
            publishedAt: (r["published_at"] as? String) ?? now,
            deletedAt: r["deleted_at"] as? String,
            ckSystemFields: encodeSystemFields(of: r),
            syncDirty: false,
            localRevision: 0,
            createdAt: (r["created_at"] as? String) ?? now,
            aiUpdatedAt: (r["ai_updated_at"] as? String) ?? now
        )
        rec.entityKeysJSON = (r["entity_keys_json"] as? String) ?? "[]"
        rec.fitJSON = r["fit_json"] as? String
        rec.planningJSON = r["planning_json"] as? String
        rec.entriesJSON = (r["entries_json"] as? String) ?? "[]"
        rec.attachmentsJSON = (r["attachments_json"] as? String) ?? "[]"
        rec.evidenceJSON = (r["evidence_json"] as? String) ?? "[]"
        rec.splitFromIdsJSON = (r["split_from_ids_json"] as? String) ?? "[]"
        rec.splitFromSourceIdsJSON = (r["split_from_source_ids_json"] as? String) ?? "[]"
        rec.sourceIdsJSON = (r["source_ids_json"] as? String) ?? "[]"
        rec.userFieldTsJSON = (r["user_field_ts_json"] as? String) ?? "{}"
        return rec
    }

    // MARK: - Holding

    public static func encode(_ holding: HoldingRecord, zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID) -> CKRecord {
        let r = makeBaseRecord(recordType: RecordType.holding, recordName: holding.id, systemFields: holding.ckSystemFields, zoneID: zoneID)
        r["kind"] = holding.kind.rawValue as CKRecordValue
        r["institution"] = holding.institution as CKRecordValue
        r["canonical_institution"] = holding.canonicalInstitution as CKRecordValue
        r["name"] = holding.name as CKRecordValue
        r["network"] = holding.network?.rawValue as CKRecordValue?
        r["tier"] = holding.tier?.rawValue as CKRecordValue?
        r["card_type"] = holding.cardType?.rawValue as CKRecordValue?
        r["last4"] = holding.last4 as CKRecordValue?
        r["region"] = holding.region as CKRecordValue?
        r["metadata_json"] = holding.metadataJSON as CKRecordValue
        r["active"] = (holding.active ? 1 : 0) as CKRecordValue
        r["created_at"] = holding.createdAt as CKRecordValue
        r["updated_at"] = holding.updatedAt as CKRecordValue
        r["user_field_ts_json"] = holding.userFieldTsJSON as CKRecordValue
        return r
    }

    public static func decodeHolding(from r: CKRecord) -> HoldingRecord? {
        guard r.recordType == RecordType.holding,
              let kindRaw = r["kind"] as? String,
              let kind = HoldingKind(rawValue: kindRaw),
              let inst = r["institution"] as? String,
              let name = r["name"] as? String else {
            return nil
        }
        let now = ISO8601Timestamp.string()
        var holding = HoldingRecord(
            id: r.recordID.recordName,
            kind: kind,
            institution: inst,
            canonicalInstitution: (r["canonical_institution"] as? String) ?? IssuerRegistry.canonicalName(for: inst),
            name: name,
            network: (r["network"] as? String).flatMap(CardNetwork.init(rawValue:)),
            tier: (r["tier"] as? String).flatMap(CardTier.init(rawValue:)),
            cardType: (r["card_type"] as? String).flatMap(CardType.init(rawValue:)),
            last4: r["last4"] as? String,
            region: r["region"] as? String,
            metadataJSON: (r["metadata_json"] as? String) ?? "{}",
            active: ((r["active"] as? Int64) ?? (r["active"] as? Int).map(Int64.init) ?? 1) != 0,
            ckSystemFields: encodeSystemFields(of: r),
            syncDirty: false,
            localRevision: 0,
            createdAt: (r["created_at"] as? String) ?? now,
            updatedAt: (r["updated_at"] as? String) ?? now
        )
        holding.userFieldTsJSON = (r["user_field_ts_json"] as? String) ?? "{}"
        return holding
    }

    // MARK: - Participation

    public static func encode(_ part: ParticipationRecord, zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID) -> CKRecord {
        let r = makeBaseRecord(recordType: RecordType.participation, recordName: part.id, systemFields: part.ckSystemFields, zoneID: zoneID)
        r["offer_id"] = part.offerId as CKRecordValue
        r["period_key"] = part.periodKey as CKRecordValue
        r["subject_holding_id"] = part.subjectHoldingId as CKRecordValue?
        r["enrollment_state"] = part.enrollmentState.rawValue as CKRecordValue
        r["tracking_enabled"] = (part.trackingEnabled ? 1 : 0) as CKRecordValue
        r["reminder_level"] = part.reminderLevel.rawValue as CKRecordValue
        r["occurrence_states_json"] = part.occurrenceStatesJSON as CKRecordValue
        r["personal_reminders_json"] = part.personalRemindersJSON as CKRecordValue
        r["quota_use_ids_json"] = part.quotaUseIdsJSON as CKRecordValue
        r["logs_json"] = part.logsJSON as CKRecordValue
        r["source_ids_json"] = part.sourceIdsJSON as CKRecordValue
        r["created_at"] = part.createdAt as CKRecordValue
        r["ai_updated_at"] = part.aiUpdatedAt as CKRecordValue
        r["user_field_ts_json"] = part.userFieldTsJSON as CKRecordValue
        return r
    }

    public static func decodeParticipation(from r: CKRecord) -> ParticipationRecord? {
        guard r.recordType == RecordType.participation,
              let offerId = r["offer_id"] as? String,
              let periodKey = r["period_key"] as? String else {
            return nil
        }
        let now = ISO8601Timestamp.string()
        var rec = ParticipationRecord(
            id: r.recordID.recordName,
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: r["subject_holding_id"] as? String,
            enrollmentState: (r["enrollment_state"] as? String).flatMap(EnrollmentState.init(rawValue:)) ?? .notEnrolled,
            trackingEnabled: ((r["tracking_enabled"] as? Int64) ?? (r["tracking_enabled"] as? Int).map(Int64.init) ?? 0) != 0,
            reminderLevel: (r["reminder_level"] as? String).flatMap(ReminderLevel.init(rawValue:)) ?? .off,
            ckSystemFields: encodeSystemFields(of: r),
            syncDirty: false,
            localRevision: 0,
            createdAt: (r["created_at"] as? String) ?? now,
            aiUpdatedAt: (r["ai_updated_at"] as? String) ?? now
        )
        rec.occurrenceStatesJSON = (r["occurrence_states_json"] as? String) ?? "{}"
        rec.personalRemindersJSON = (r["personal_reminders_json"] as? String) ?? "[]"
        rec.quotaUseIdsJSON = (r["quota_use_ids_json"] as? String) ?? "[]"
        rec.logsJSON = (r["logs_json"] as? String) ?? "[]"
        rec.sourceIdsJSON = (r["source_ids_json"] as? String) ?? "[]"
        rec.userFieldTsJSON = (r["user_field_ts_json"] as? String) ?? "{}"
        return rec
    }

    // MARK: - Entitlement

    public static func encode(_ ent: EntitlementRecord, zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID) -> CKRecord {
        let r = makeBaseRecord(recordType: RecordType.entitlement, recordName: ent.id, systemFields: ent.ckSystemFields, zoneID: zoneID)
        r["origin_key"] = ent.originKey as CKRecordValue?
        r["family"] = ent.family.rawValue as CKRecordValue
        r["issuer"] = ent.issuer as CKRecordValue
        r["canonical_issuer"] = ent.canonicalIssuer as CKRecordValue
        r["title"] = ent.title as CKRecordValue
        r["value_display"] = ent.valueDisplay as CKRecordValue
        r["credential_code"] = ent.credentialCode as CKRecordValue?
        r["entry_url"] = ent.entryURL as CKRecordValue?
        r["attachments_json"] = ent.attachmentsJSON as CKRecordValue
        r["linked_holding_ids_json"] = ent.linkedHoldingIdsJSON as CKRecordValue
        r["linked_offer_id"] = ent.linkedOfferId as CKRecordValue?
        r["linked_participation_id"] = ent.linkedParticipationId as CKRecordValue?
        r["period_key"] = ent.periodKey as CKRecordValue?
        r["issuance_batch_id"] = ent.issuanceBatchId as CKRecordValue?
        r["expected_payout_deadline"] = ent.expectedPayoutDeadline as CKRecordValue?
        r["expires_at"] = ent.expiresAt as CKRecordValue?
        r["buckets_json"] = ent.bucketsJSON as CKRecordValue
        r["metadata_json"] = ent.metadataJSON as CKRecordValue
        r["logs_json"] = ent.logsJSON as CKRecordValue
        r["state"] = ent.state.rawValue as CKRecordValue
        r["muted"] = (ent.muted ? 1 : 0) as CKRecordValue
        r["source_ids_json"] = ent.sourceIdsJSON as CKRecordValue
        r["deleted_at"] = ent.deletedAt as CKRecordValue?
        r["created_at"] = ent.createdAt as CKRecordValue
        r["system_updated_at"] = ent.systemUpdatedAt as CKRecordValue
        r["user_field_ts_json"] = ent.userFieldTsJSON as CKRecordValue
        return r
    }

    public static func decodeEntitlement(from r: CKRecord) -> EntitlementRecord? {
        guard r.recordType == RecordType.entitlement,
              let famRaw = r["family"] as? String,
              let family = WalletFamily(rawValue: famRaw),
              let issuer = r["issuer"] as? String,
              let title = r["title"] as? String,
              let valueDisplay = r["value_display"] as? String else {
            return nil
        }
        let now = ISO8601Timestamp.string()
        var rec = EntitlementRecord(
            id: r.recordID.recordName,
            originKey: r["origin_key"] as? String,
            family: family,
            issuer: issuer,
            canonicalIssuer: (r["canonical_issuer"] as? String) ?? IssuerRegistry.canonicalName(for: issuer),
            title: title,
            valueDisplay: valueDisplay,
            credentialCode: r["credential_code"] as? String,
            entryURL: r["entry_url"] as? String,
            linkedOfferId: r["linked_offer_id"] as? String,
            linkedParticipationId: r["linked_participation_id"] as? String,
            periodKey: r["period_key"] as? String,
            issuanceBatchId: r["issuance_batch_id"] as? String,
            expiresAt: r["expires_at"] as? String,
            expectedPayoutDeadline: r["expected_payout_deadline"] as? String,
            state: (r["state"] as? String).flatMap(EntitlementState.init(rawValue:)) ?? .available,
            muted: ((r["muted"] as? Int64) ?? (r["muted"] as? Int).map(Int64.init) ?? 0) != 0,
            deletedAt: r["deleted_at"] as? String,
            ckSystemFields: encodeSystemFields(of: r),
            syncDirty: false,
            localRevision: 0,
            createdAt: (r["created_at"] as? String) ?? now,
            systemUpdatedAt: (r["system_updated_at"] as? String) ?? now
        )
        rec.attachmentsJSON = (r["attachments_json"] as? String) ?? "[]"
        rec.linkedHoldingIdsJSON = (r["linked_holding_ids_json"] as? String) ?? "[]"
        rec.bucketsJSON = (r["buckets_json"] as? String) ?? "[]"
        rec.metadataJSON = (r["metadata_json"] as? String) ?? "{}"
        rec.logsJSON = (r["logs_json"] as? String) ?? "[]"
        rec.sourceIdsJSON = (r["source_ids_json"] as? String) ?? "[]"
        rec.userFieldTsJSON = (r["user_field_ts_json"] as? String) ?? "{}"
        return rec
    }

    // MARK: - UserProfile

    public static func encode(_ profile: UserProfileRecord, zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID) -> CKRecord {
        let r = makeBaseRecord(recordType: RecordType.userProfile, recordName: profile.id, systemFields: profile.ckSystemFields, zoneID: zoneID)
        r["catalog_initialized"] = (profile.catalogInitialized ? 1 : 0) as CKRecordValue
        r["interest_rules_json"] = profile.interestRulesJSON as CKRecordValue
        r["primary_reminder_device"] = profile.primaryReminderDevice.rawValue as CKRecordValue
        r["quiet_start_hour"] = profile.quietStartHour as CKRecordValue
        r["daytime_reminder_hour"] = profile.daytimeReminderHour as CKRecordValue
        r["quiet_end_hour"] = profile.quietEndHour as CKRecordValue
        r["user_field_ts_json"] = profile.userFieldTsJSON as CKRecordValue
        r["updated_at"] = profile.updatedAt as CKRecordValue
        return r
    }

    public static func decodeUserProfile(from r: CKRecord) -> UserProfileRecord? {
        guard r.recordType == RecordType.userProfile else { return nil }
        let now = ISO8601Timestamp.string()
        var rec = UserProfileRecord(
            id: r.recordID.recordName,
            catalogInitialized: ((r["catalog_initialized"] as? Int64) ?? (r["catalog_initialized"] as? Int).map(Int64.init) ?? 0) != 0,
            primaryReminderDevice: (r["primary_reminder_device"] as? String).flatMap(PrimaryReminderDevice.init(rawValue:)) ?? .auto,
            quietStartHour: (r["quiet_start_hour"] as? Int) ?? (r["quiet_start_hour"] as? Int64).map(Int.init) ?? 23,
            quietEndHour: (r["quiet_end_hour"] as? Int) ?? (r["quiet_end_hour"] as? Int64).map(Int.init) ?? 8,
            daytimeReminderHour: (r["daytime_reminder_hour"] as? NSNumber)?.intValue ?? 10,
            ckSystemFields: encodeSystemFields(of: r),
            syncDirty: false,
            localRevision: 0,
            updatedAt: (r["updated_at"] as? String) ?? now
        )
        rec.interestRulesJSON = (r["interest_rules_json"] as? String) ?? "[]"
        rec.userFieldTsJSON = (r["user_field_ts_json"] as? String) ?? "{}"
        return rec
    }

    // MARK: - Immutable Content-Addressed Attachment (CKAsset)

    public static func encodeAttachment(
        sha256: String,
        ext: String,
        fileURL: URL,
        zoneID: CKRecordZone.ID = CloudKitRecordCodec.zoneID
    ) -> CKRecord {
        let rid = CKRecord.ID(recordName: "att:\(sha256.lowercased())", zoneID: zoneID)
        let r = CKRecord(recordType: RecordType.attachment, recordID: rid)
        r["sha256"] = sha256.lowercased() as CKRecordValue
        r["ext"] = ext.lowercased() as CKRecordValue
        r["asset"] = CKAsset(fileURL: fileURL)
        return r
    }

    public static func decodeAttachmentAsset(from r: CKRecord) -> (sha256: String, ext: String, assetFileURL: URL)? {
        guard r.recordType == RecordType.attachment,
              let sha = r["sha256"] as? String,
              let ext = r["ext"] as? String,
              let asset = r["asset"] as? CKAsset,
              let url = asset.fileURL else {
            return nil
        }
        return (sha.lowercased(), ext.lowercased(), url)
    }

    public static func tableName(for recordType: String) -> String? {
        switch recordType {
        case RecordType.offer: return OfferRecord.databaseTableName
        case RecordType.holding: return HoldingRecord.databaseTableName
        case RecordType.participation: return ParticipationRecord.databaseTableName
        case RecordType.entitlement: return EntitlementRecord.databaseTableName
        case RecordType.userProfile: return UserProfileRecord.databaseTableName
        default: return nil
        }
    }
}
