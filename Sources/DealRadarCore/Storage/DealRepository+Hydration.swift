import Foundation
import GRDB

/// Lossless relational hydration and persistence helpers mapping between `DealItem`
/// and the normalized GRDB tables (zero `payload BLOB` columns).
internal enum DealRelationalMapper {

    private static let jsonEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let jsonDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Hydrate DealItem(s) from Normalized Tables (Batched, Zero N+1)

    static func hydrateDeal(
        id: UUID,
        in db: Database,
        attachments: AttachmentStore
    ) throws -> DealItem? {
        guard let row = try DealRow.filter(DealRow.CodingKeys.id == id.uuidString).fetchOne(db) else {
            return nil
        }
        return try hydrateDeals(rows: [row], in: db, attachments: attachments).first
    }

    static func hydrateDeals(
        rows: [DealRow],
        in db: Database,
        attachments: AttachmentStore
    ) throws -> [DealItem] {
        guard !rows.isEmpty else { return [] }
        let idStrings = rows.map { $0.id.uuidString }

        // Batch-fetch all child tables in constant number of SQL queries (zero N+1).
        let rulesByDealID: [UUID: CampaignRuleRow] = Dictionary(
            uniqueKeysWithValues: try CampaignRuleRow
                .filter(idStrings.contains(CampaignRuleRow.CodingKeys.dealID))
                .fetchAll(db)
                .map { ($0.dealID, $0) }
        )

        let tiersByDealID = Dictionary(
            grouping: try CampaignTierRow
                .filter(idStrings.contains(CampaignTierRow.CodingKeys.dealID) && CampaignTierRow.CodingKeys.isDeleted == false)
                .order(CampaignTierRow.CodingKeys.sortOrder.asc, CampaignTierRow.CodingKeys.targetValue.asc)
                .fetchAll(db),
            by: \.dealID
        )

        let cyclesByDealID = Dictionary(
            grouping: try CampaignCycleRow
                .filter(idStrings.contains(CampaignCycleRow.CodingKeys.dealID) && CampaignCycleRow.CodingKeys.isDeleted == false)
                .order(CampaignCycleRow.CodingKeys.completedAt.desc)
                .fetchAll(db),
            by: \.dealID
        )

        let eventsByDealID = Dictionary(
            grouping: try CampaignProgressEventRow
                .filter(idStrings.contains(CampaignProgressEventRow.CodingKeys.dealID))
                .order(CampaignProgressEventRow.CodingKeys.effectiveAt.desc, CampaignProgressEventRow.CodingKeys.hlcTimestamp.desc)
                .fetchAll(db),
            by: \.dealID
        )

        let actionsByDealID = Dictionary(
            grouping: try ActionEntryRow
                .filter(idStrings.contains(ActionEntryRow.CodingKeys.dealID) && ActionEntryRow.CodingKeys.isDeleted == false)
                .order(ActionEntryRow.CodingKeys.sortOrder.asc)
                .fetchAll(db),
            by: \.dealID
        )

        let sourcesByDealID = Dictionary(
            grouping: try AssociatedSourceRow
                .filter(idStrings.contains(AssociatedSourceRow.CodingKeys.dealID))
                .order(AssociatedSourceRow.CodingKeys.receivedAt.desc)
                .fetchAll(db),
            by: \.dealID
        )

        let linksByCampaignID = Dictionary(
            grouping: try DealLinkRow
                .filter(idStrings.contains(DealLinkRow.CodingKeys.campaignDealID))
                .fetchAll(db),
            by: \.campaignDealID
        )

        let dealAttRows = try DealAttachmentRow
            .filter(idStrings.contains(DealAttachmentRow.CodingKeys.dealID) && DealAttachmentRow.CodingKeys.isDeleted == false)
            .order(DealAttachmentRow.CodingKeys.sortOrder.asc)
            .fetchAll(db)
        let dealAttsByDealID = Dictionary(grouping: dealAttRows, by: \.dealID)

        // Resolve file extensions for content-addressed SHA-256 keys in one query.
        var allSHAs = Set(dealAttRows.map(\.attachmentSHA256).filter(Self.isSHA256Hex))
        for list in actionsByDealID.values {
            for a in list {
                if let sha = a.attachmentSHA256, Self.isSHA256Hex(sha) {
                    allSHAs.insert(sha)
                }
            }
        }
        let extBySHA: [String: String]
        if allSHAs.isEmpty {
            extBySHA = [:]
        } else {
            let attRows = try AttachmentRow
                .filter(allSHAs.contains(AttachmentRow.CodingKeys.sha256))
                .fetchAll(db)
            extBySHA = Dictionary(uniqueKeysWithValues: attRows.map { ($0.sha256, $0.fileExt) })
        }

        func resolveAttachmentPath(_ key: String) -> String {
            if Self.isSHA256Hex(key) {
                let ext = extBySHA[key] ?? "jpg"
                return attachments.fileURL(for: key, fileExt: ext).path
            }
            return key
        }

        return rows.map { row in
            let offerKind = OfferKind(rawValue: row.offerKind) ?? .reward
            let domain = DealDomain(rawValue: row.domain) ?? .bank
            let sourceKind = SourceKind(rawValue: row.sourceKind) ?? .messages
            let lifecycle = DealLifecycle(offerKind: offerKind, rawValue: row.lifecycleState)
                ?? DealLifecycle.defaultLifecycle(for: offerKind)

            let conditions: [String] = (try? jsonDecoder.decode([String].self, from: Data(row.conditionsJSON.utf8)))
                ?? (row.conditions.isEmpty ? [] : row.conditions.components(separatedBy: "\n").filter { !$0.isEmpty })

            let actionEntries: [ActionEntry] = (actionsByDealID[row.id] ?? []).map { a in
                ActionEntry(
                    id: a.id,
                    kind: ActionEntryKind(rawValue: a.kind) ?? .steps,
                    label: a.label,
                    value: a.value,
                    isShortURL: a.isShortURL,
                    verifiedInSource: a.verifiedInSource,
                    imagePath: a.attachmentSHA256.map(resolveAttachmentPath)
                )
            }

            let associatedSources: [AssociatedSource] = (sourcesByDealID[row.id] ?? []).map { s in
                AssociatedSource(
                    id: s.id,
                    sourceKind: SourceKind(rawValue: s.sourceKind) ?? .messages,
                    sender: s.sender,
                    sourceMessageID: s.sourceMessageID,
                    rawText: s.rawText,
                    receivedAt: s.receivedAt
                )
            }

            let imagePaths: [String] = (dealAttsByDealID[row.id] ?? []).map {
                resolveAttachmentPath($0.attachmentSHA256)
            }

            let campaign: CampaignDetails?
            if offerKind == .campaign {
                let rule = rulesByDealID[row.id]
                let recurrence = rule.flatMap { CampaignRecurrence(rawValue: $0.recurrence) } ?? .oneTime
                let unit = rule.flatMap { ProgressUnit(rawValue: $0.progressUnit) } ?? .checklist
                let tz = rule?.timezoneID ?? CampaignCalendar.defaultTimeZoneID
                let periodKey = rule?.activePeriodKey ?? CampaignCalendar.periodKey(for: recurrence, date: row.discoveredAt, timeZoneID: tz)

                let tiers: [CampaignTier] = (tiersByDealID[row.id] ?? []).map { t in
                    CampaignTier(id: t.id, targetValue: t.targetValue, rewardDescription: t.rewardDescription)
                }

                let cycles: [CampaignCycleRecord] = (cyclesByDealID[row.id] ?? []).map { c in
                    CampaignCycleRecord(
                        id: c.id,
                        periodKey: c.periodKey,
                        completedAt: c.completedAt,
                        finalValue: c.finalValue,
                        targetValue: c.targetValue,
                        lifecycleAtClose: CampaignLifecycle(rawValue: c.lifecycleAtClose) ?? .inProgress,
                        earnedValueCNY: c.earnedValueCNY,
                        earnedSummary: c.earnedSummary,
                        note: c.note
                    )
                }

                let progressEvents: [CampaignProgressEvent] = (eventsByDealID[row.id] ?? []).compactMap { e in
                    guard let kind = ProgressEventKind(rawValue: e.kind),
                          let origin = ProgressEventOrigin(rawValue: e.origin) else {
                        return nil
                    }
                    return CampaignProgressEvent(
                        id: e.id,
                        dealID: e.dealID,
                        periodKey: e.periodKey,
                        kind: kind,
                        effectiveAt: e.effectiveAt,
                        asOf: e.asOf,
                        signedDelta: e.signedDelta,
                        authoritativeValue: e.authoritativeValue,
                        origin: origin,
                        transactionEventID: e.transactionEventID,
                        note: e.note,
                        sourceLabel: e.sourceLabel,
                        isExcluded: e.isExcluded,
                        createdAt: e.createdAt,
                        hlcTimestamp: e.hlcTimestamp
                    )
                }

                let autoRules: CampaignAutoMatchRules? = rule?.autoMatchRulesJSON.flatMap {
                    try? jsonDecoder.decode(CampaignAutoMatchRules.self, from: Data($0.utf8))
                }

                let linkedRewardIDs = (linksByCampaignID[row.id] ?? []).map(\.rewardDealID)

                campaign = CampaignDetails(
                    recurrence: recurrence,
                    recurrenceNote: rule?.recurrenceNote ?? "",
                    timezoneID: tz,
                    progressUnit: unit,
                    verifiedValue: rule?.verifiedValue ?? 0,
                    verifiedAsOf: rule?.verifiedAsOf,
                    estimatedDelta: rule?.estimatedDelta ?? 0,
                    currentValue: rule?.currentValue ?? 0,
                    targetValue: rule?.targetValue ?? 0,
                    tiers: tiers,
                    rewardDescription: rule?.rewardDescription ?? row.benefitSummary,
                    payoutTiming: rule?.payoutTiming ?? "",
                    expectedPayoutDate: rule?.expectedPayoutAt,
                    periodKey: periodKey,
                    progressEvents: progressEvents,
                    linkedRewardDealIDs: linkedRewardIDs,
                    completedCycles: cycles,
                    autoMatchRules: autoRules
                )
            } else {
                campaign = nil
            }

            let ruleSpec: OfferRuleSpec? = row.ruleSpecJSON.flatMap {
                try? jsonDecoder.decode(OfferRuleSpec.self, from: Data($0.utf8))
            }

            return DealItem(
                id: row.id,
                offerKind: offerKind,
                campaign: campaign,
                issuerName: row.issuerName,
                domain: domain,
                title: row.title,
                benefitSummary: row.benefitSummary,
                regionScope: row.regionScope,
                conditions: conditions,
                startTime: row.startTime,
                expireTime: row.expireTime,
                rawTimeText: row.rawTimeText,
                actionEntries: actionEntries,
                confidence: row.confidence,
                needsReview: row.needsReview,
                aiReason: row.aiReason,
                lifecycle: lifecycle,
                lifecycleChangedAt: row.lifecycleChangedAt,
                restoreEpoch: row.restoreEpoch,
                isRead: row.isRead,
                sourceKind: sourceKind,
                sender: row.sender,
                sourceMessageID: row.sourceMessageID,
                contentHash: row.contentHash,
                rawText: row.rawText,
                imageFilePaths: imagePaths,
                ocrText: row.ocrText,
                discoveredAt: row.discoveredAt,
                updatedAt: row.updatedAt,
                hlcTimestamp: row.hlcTimestamp,
                isDeleted: row.isDeleted,
                deletedAt: row.deletedAt,
                mergedIntoID: row.mergedIntoID,
                userEdited: row.userEdited,
                associatedSources: associatedSources,
                ruleSpec: ruleSpec,
                enrollmentCompleted: row.enrollmentCompleted
            )
        }
    }

    // MARK: - Persist Normalized DealItem (Zero INSERT OR REPLACE, Ledger Protected)

    static func writeDealNormalized(
        _ deal: DealItem,
        preserveExistingLedger: Bool,
        hlc: String,
        markSyncDirty: Bool,
        in db: Database
    ) throws {
        let conditionsJSON: String = (try? jsonEncoder.encode(deal.conditions))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let conditionsPlain = deal.conditions.joined(separator: "\n")

        let compiledRuleSpec = deal.ruleSpec ?? OfferConditionCompiler.compile(from: deal, receivedAt: deal.discoveredAt)
        let ruleSpecJSON: String? = (try? jsonEncoder.encode(compiledRuleSpec))
            .flatMap { String(data: $0, encoding: .utf8) }

        var dealRow = DealRow(
            ftsRowID: nil,
            id: deal.id,
            offerKind: deal.offerKind.rawValue,
            domain: deal.domain.rawValue,
            issuerName: deal.issuerName,
            title: deal.title,
            benefitSummary: deal.benefitSummary,
            regionScope: RegionExtractor.normalize(deal.regionScope),
            conditionsJSON: conditionsJSON,
            conditions: conditionsPlain,
            actionValues: "",
            startTime: deal.startTime,
            expireTime: deal.expireTime,
            rawTimeText: deal.rawTimeText,
            lifecycleState: deal.lifecycle.rawColumnValue,
            lifecycleChangedAt: deal.lifecycleChangedAt,
            restoreEpoch: deal.restoreEpoch,
            confidence: deal.confidence,
            needsReview: deal.needsReview,
            aiReason: deal.aiReason,
            isRead: deal.isRead,
            userEdited: deal.userEdited,
            sourceKind: deal.sourceKind.rawValue,
            sender: deal.sender,
            sourceMessageID: deal.sourceMessageID,
            contentHash: deal.contentHash,
            rawText: deal.rawText,
            ocrText: deal.ocrText,
            discoveredAt: deal.discoveredAt,
            updatedAt: deal.updatedAt,
            hlcTimestamp: hlc,
            isDeleted: deal.isDeleted,
            deletedAt: deal.deletedAt,
            mergedIntoID: deal.mergedIntoID,
            ruleSpecJSON: ruleSpecJSON,
            enrollmentCompleted: deal.enrollmentCompleted
        )
        // Strict safe upsert preserving fts_rowid and preventing ON DELETE CASCADE wipes.
        try dealRow.upsertPreservingRowID(in: db)

        // Sync action_entries (triggers maintain deals.action_values & deals_fts automatically).
        let incomingActionIDs = Set(deal.actionEntries.map { $0.id.uuidString })
        let existingActionIDs = try String.fetchAll(
            db,
            sql: "SELECT id FROM action_entries WHERE deal_id = ?",
            arguments: [deal.id.uuidString]
        )
        for oldID in existingActionIDs where !incomingActionIDs.contains(oldID) {
            try db.execute(
                sql: "UPDATE action_entries SET is_deleted = 1, attachment_sha256 = NULL, hlc_timestamp = ? WHERE id = ?",
                arguments: [hlc, oldID]
            )
        }
        for (idx, entry) in deal.actionEntries.enumerated() {
            let attSHA: String? = entry.imagePath.flatMap { path in
                let candidate = Self.extractSHA256Key(from: path)
                if let candidate, (try? AttachmentRow.filter(AttachmentRow.CodingKeys.sha256 == candidate).fetchCount(db)) ?? 0 > 0 {
                    return candidate
                }
                return nil
            }
            let row = ActionEntryRow(
                id: entry.id,
                dealID: deal.id,
                kind: entry.kind.rawValue,
                label: entry.label,
                value: entry.value,
                isShortURL: entry.isShortURL,
                verifiedInSource: entry.verifiedInSource,
                attachmentSHA256: attSHA,
                sortOrder: idx,
                isDeleted: false,
                hlcTimestamp: hlc
            )
            try row.save(db)
        }

        // Sync associated_sources (append-only union).
        for src in deal.associatedSources {
            let row = AssociatedSourceRow(
                id: src.id,
                dealID: deal.id,
                sourceKind: src.sourceKind.rawValue,
                sender: src.sender,
                sourceMessageID: src.sourceMessageID,
                contentHash: "",
                rawText: src.rawText,
                receivedAt: src.receivedAt,
                hlcTimestamp: hlc
            )
            try row.save(db)
        }

        // Sync deal_attachments (CRDT-tombstoned join; preserves SHA-256 keys or local paths cleanly).
        let incomingAttKeys = deal.imageFilePaths.map(Self.portableAttachmentKey(from:)).filter { !$0.isEmpty }
        let incomingAttSet = Set(incomingAttKeys)
        let existingAttKeys = try String.fetchAll(
            db,
            sql: "SELECT attachment_sha256 FROM deal_attachments WHERE deal_id = ? AND is_deleted = 0",
            arguments: [deal.id.uuidString]
        )
        for oldKey in existingAttKeys where !incomingAttSet.contains(oldKey) {
            try db.execute(
                sql: "UPDATE deal_attachments SET is_deleted = 1, hlc_timestamp = ? WHERE deal_id = ? AND attachment_sha256 = ?",
                arguments: [hlc, deal.id.uuidString, oldKey]
            )
        }
        for (idx, key) in incomingAttKeys.enumerated() {
            let row = DealAttachmentRow(
                dealID: deal.id,
                attachmentSHA256: key,
                sortOrder: idx,
                isDeleted: false,
                hlcTimestamp: hlc
            )
            try row.save(db)
        }

        // Sync campaign tables when offer_kind == 'campaign'.
        if deal.offerKind == .campaign, let c = deal.campaign {
            let autoRulesJSON: String? = c.autoMatchRules.flatMap {
                (try? jsonEncoder.encode($0)).flatMap { String(data: $0, encoding: .utf8) }
            }

            // Determine whether existing ledger rows should be preserved (protecting concurrent delta writes!).
            let existingEventCount = try CampaignProgressEventRow
                .filter(CampaignProgressEventRow.CodingKeys.dealID == deal.id.uuidString)
                .fetchCount(db)
            let shouldWriteEvents = !preserveExistingLedger || existingEventCount == 0

            if shouldWriteEvents {
                for ev in c.progressEvents {
                    let evRow = CampaignProgressEventRow(
                        id: ev.id,
                        dealID: deal.id,
                        periodKey: ev.periodKey,
                        kind: ev.kind.rawValue,
                        effectiveAt: ev.effectiveAt,
                        asOf: ev.asOf,
                        signedDelta: ev.signedDelta,
                        authoritativeValue: ev.authoritativeValue,
                        origin: ev.origin.rawValue,
                        transactionEventID: ev.transactionEventID,
                        note: ev.note,
                        sourceLabel: ev.sourceLabel,
                        isExcluded: ev.isExcluded,
                        createdAt: ev.createdAt,
                        hlcTimestamp: ev.hlcTimestamp
                    )
                    try evRow.save(db)
                }
            }

            let existingCycleCount = try CampaignCycleRow
                .filter(CampaignCycleRow.CodingKeys.dealID == deal.id.uuidString)
                .fetchCount(db)
            let shouldWriteCycles = !preserveExistingLedger || existingCycleCount == 0
            if shouldWriteCycles {
                for cycle in c.completedCycles {
                    let cycleRow = CampaignCycleRow(
                        id: cycle.id,
                        dealID: deal.id,
                        periodKey: cycle.periodKey,
                        completedAt: cycle.completedAt,
                        finalValue: cycle.finalValue,
                        targetValue: cycle.targetValue,
                        lifecycleAtClose: cycle.lifecycleAtClose.rawValue,
                        earnedValueCNY: cycle.earnedValueCNY,
                        earnedSummary: cycle.earnedSummary,
                        note: cycle.note,
                        isDeleted: false,
                        hlcTimestamp: hlc
                    )
                    // Avoid UNIQUE(deal_id, period_key) collision by updating matching period row if IDs differ.
                    if let existingCycleID = try String.fetchOne(
                        db,
                        sql: "SELECT id FROM campaign_cycles WHERE deal_id = ? AND period_key = ?",
                        arguments: [deal.id.uuidString, cycle.periodKey]
                    ), existingCycleID != cycle.id.uuidString {
                        try db.execute(
                            sql: """
                            UPDATE campaign_cycles
                            SET completed_at = ?, final_value = ?, target_value = ?,
                                lifecycle_at_close = ?, earned_value_cny = ?, earned_summary = ?,
                                note = ?, is_deleted = 0, hlc_timestamp = ?
                            WHERE id = ?
                            """,
                            arguments: [
                                cycle.completedAt.timeIntervalSince1970,
                                cycle.finalValue,
                                cycle.targetValue,
                                cycle.lifecycleAtClose.rawValue,
                                cycle.earnedValueCNY,
                                cycle.earnedSummary,
                                cycle.note,
                                hlc,
                                existingCycleID
                            ]
                        )
                    } else {
                        try cycleRow.save(db)
                    }
                }
            }

            // Sync campaign_tiers
            let incomingTierIDs = Set(c.tiers.map { $0.id.uuidString })
            let existingTierIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM campaign_tiers WHERE deal_id = ?",
                arguments: [deal.id.uuidString]
            )
            for oldID in existingTierIDs where !incomingTierIDs.contains(oldID) {
                try db.execute(
                    sql: "UPDATE campaign_tiers SET is_deleted = 1, hlc_timestamp = ? WHERE id = ?",
                    arguments: [hlc, oldID]
                )
            }
            for (idx, tier) in c.tiers.enumerated() where tier.targetValue > 0 {
                let tierRow = CampaignTierRow(
                    id: tier.id,
                    dealID: deal.id,
                    targetValue: tier.targetValue,
                    rewardDescription: tier.rewardDescription,
                    sortOrder: idx,
                    isDeleted: false,
                    hlcTimestamp: hlc
                )
                try tierRow.save(db)
            }

            // Sync deal_links (only for reward IDs that exist in `deals` to respect FK integrity).
            for rewardID in c.linkedRewardDealIDs where rewardID != deal.id {
                let rewardExists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM deals WHERE id = ?)",
                    arguments: [rewardID.uuidString]
                ) ?? false
                if rewardExists {
                    let linkRow = DealLinkRow(
                        campaignDealID: deal.id,
                        rewardDealID: rewardID,
                        createdAt: deal.updatedAt,
                        hlcTimestamp: hlc
                    )
                    try linkRow.save(db)
                }
            }

            // Recompute cached progress projection from persisted events when events exist.
            let persistedEvents = try fetchProgressEvents(forDealID: deal.id, in: db)
            let verifiedVal: Double
            let verifiedAsOf: Date?
            let estDelta: Double
            let currVal: Double
            if !persistedEvents.isEmpty {
                let derived = CampaignProgressLedger.derive(
                    events: persistedEvents,
                    periodKey: c.periodKey,
                    targetValue: c.targetValue,
                    tiers: c.tiers,
                    unit: c.progressUnit
                )
                verifiedVal = derived.verifiedValue
                verifiedAsOf = derived.verifiedAsOf
                estDelta = derived.estimatedDelta
                currVal = derived.currentValue
            } else {
                verifiedVal = c.verifiedValue
                verifiedAsOf = c.verifiedAsOf
                estDelta = c.estimatedDelta
                currVal = c.currentValue
            }

            let ruleRow = CampaignRuleRow(
                dealID: deal.id,
                recurrence: c.recurrence.rawValue,
                recurrenceNote: c.recurrenceNote,
                timezoneID: c.timezoneID,
                progressUnit: c.progressUnit.rawValue,
                targetValue: max(0, c.targetValue),
                activePeriodKey: c.periodKey,
                verifiedValue: max(0, verifiedVal),
                verifiedAsOf: verifiedAsOf,
                estimatedDelta: estDelta,
                currentValue: max(0, currVal),
                rewardDescription: c.rewardDescription,
                payoutTiming: c.payoutTiming,
                expectedPayoutAt: c.expectedPayoutDate,
                autoMatchRulesJSON: autoRulesJSON,
                hlcTimestamp: hlc
            )
            try ruleRow.save(db)
        } else {
            try db.execute(sql: "DELETE FROM campaign_rules WHERE deal_id = ?", arguments: [deal.id.uuidString])
        }

        // Upsert deal_sync_state preserving existing CloudKit system fields & synced manifest.
        try db.execute(
            sql: """
            INSERT INTO deal_sync_state (deal_id, sync_dirty)
            VALUES (?, ?)
            ON CONFLICT(deal_id) DO UPDATE SET
                sync_dirty = CASE WHEN excluded.sync_dirty = 1 THEN 1 ELSE deal_sync_state.sync_dirty END
            """,
            arguments: [deal.id.uuidString, markSyncDirty ? 1 : 0]
        )
    }

    static func fetchProgressEvents(forDealID dealID: UUID, in db: Database) throws -> [CampaignProgressEvent] {
        let rows = try CampaignProgressEventRow
            .filter(CampaignProgressEventRow.CodingKeys.dealID == dealID.uuidString)
            .order(CampaignProgressEventRow.CodingKeys.effectiveAt.desc, CampaignProgressEventRow.CodingKeys.hlcTimestamp.desc)
            .fetchAll(db)
        return rows.compactMap { e in
            guard let kind = ProgressEventKind(rawValue: e.kind),
                  let origin = ProgressEventOrigin(rawValue: e.origin) else { return nil }
            return CampaignProgressEvent(
                id: e.id,
                dealID: e.dealID,
                periodKey: e.periodKey,
                kind: kind,
                effectiveAt: e.effectiveAt,
                asOf: e.asOf,
                signedDelta: e.signedDelta,
                authoritativeValue: e.authoritativeValue,
                origin: origin,
                transactionEventID: e.transactionEventID,
                note: e.note,
                sourceLabel: e.sourceLabel,
                isExcluded: e.isExcluded,
                createdAt: e.createdAt,
                hlcTimestamp: e.hlcTimestamp
            )
        }
    }

    static func isSHA256Hex(_ s: String) -> Bool {
        s.count == 64 && s.unicodeScalars.allSatisfy {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
        }
    }

    static func extractSHA256Key(from rawPathOrKey: String) -> String? {
        if isSHA256Hex(rawPathOrKey) { return rawPathOrKey }
        let stem = URL(fileURLWithPath: rawPathOrKey).deletingPathExtension().lastPathComponent
        return isSHA256Hex(stem) ? stem : nil
    }

    static func portableAttachmentKey(from rawPathOrKey: String) -> String {
        extractSHA256Key(from: rawPathOrKey) ?? rawPathOrKey
    }
}
