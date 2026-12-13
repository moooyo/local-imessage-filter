import Foundation
import GRDB

extension DealRepository {
    // MARK: - Scan Logs (Normalized + Attachment Ref-Counted)

    public func upsertScanLog(_ entry: ScanLogEntry) async throws {
        try await upsertScanLogs([entry])
    }

    /// Upserts a failed `ScanLogEntry` while collapsing any prior `.failed` row for the same `sourceMessageID`
    /// so automatic watcher retries never flood `scan_logs` with duplicate failure rows.
    public func upsertDeduplicatedFailedScanLog(_ entry: ScanLogEntry) async throws {
        if let msgID = entry.sourceMessageID, !msgID.isEmpty, entry.outcome == .failed {
            try await dbPool.write { db in
                try db.execute(
                    sql: "DELETE FROM scan_logs WHERE outcome = 'failed' AND source_message_id = ? AND id != ?",
                    arguments: [msgID, entry.id.uuidString]
                )
            }
        }
        try await upsertScanLogs([entry])
    }

    public func upsertScanLogs(_ entries: [ScanLogEntry]) async throws {
        guard !entries.isEmpty else { return }
        try await dbPool.write { db in
            for entry in entries {
                let traceJSON: String = {
                    guard !entry.validationTrace.isEmpty,
                          let data = try? JSONEncoder().encode(entry.validationTrace),
                          let str = String(data: data, encoding: .utf8) else {
                        return "[]"
                    }
                    return str
                }()
                let row = ScanLogRow(
                    id: entry.id,
                    timestamp: entry.timestamp,
                    messageDate: entry.messageDate,
                    sourceKind: entry.sourceKind.rawValue,
                    sender: entry.sender,
                    sourceMessageID: entry.sourceMessageID,
                    contentHash: entry.contentHash,
                    snippet: entry.snippet,
                    rawText: entry.rawText,
                    outcome: entry.outcome.rawValue,
                    aiReason: entry.aiReason,
                    errorMessage: entry.errorMessage,
                    providerName: entry.providerName,
                    linkedDealID: entry.linkedDealID,
                    stateAction: entry.stateAction?.rawValue,
                    routingTier: entry.routingTier?.rawValue,
                    auditTraceJSON: traceJSON
                )
                // Only link deal_id if the deal row exists so FK never fails.
                var safeRow = row
                if let linkedID = entry.linkedDealID {
                    let exists = try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM deals WHERE id = ?)",
                        arguments: [linkedID.uuidString]
                    ) ?? false
                    if !exists { safeRow.linkedDealID = nil }
                }
                try safeRow.save(db)

                try db.execute(sql: "DELETE FROM scan_log_attachments WHERE scan_log_id = ?", arguments: [entry.id.uuidString])
                for (idx, path) in entry.imageFilePaths.enumerated() {
                    if let sha = DealRelationalMapper.extractSHA256Key(from: path),
                       try AttachmentRow.filter(AttachmentRow.CodingKeys.sha256 == sha).fetchCount(db) > 0 {
                        try ScanLogAttachmentRow(scanLogID: entry.id, attachmentSHA256: sha, sortOrder: idx).save(db)
                    }
                }
            }
        }
        broadcast(.scanLogsChanged)
    }

    public func loadAllScanLogs(limit: Int = 500) async throws -> [ScanLogEntry] {
        try await loadScanLogs(channel: .all, outcome: nil, sender: nil, searchQuery: "", limit: limit)
    }

    public func loadScanLogs(ids: [UUID]) async throws -> [ScanLogEntry] {
        guard !ids.isEmpty else { return [] }
        let attachments = self.attachments
        let idStrings = ids.map(\.uuidString)
        return try await dbPool.read { db in
            let rows = try ScanLogRow
                .filter(idStrings.contains(ScanLogRow.CodingKeys.id))
                .order(ScanLogRow.CodingKeys.timestamp.desc)
                .fetchAll(db)
            return try Self.hydrateScanLogs(rows: rows, in: db, attachments: attachments)
        }
    }

    /// SQL-pushed filtered scan log query so high-volume channels (e.g. 25,000+ WeChat logs)
    /// never crowd out SMS or manual logs in the display window.
    public func loadScanLogs(
        channel: ScanLogChannelFilter = .all,
        outcome: ScanOutcome? = nil,
        sender: String? = nil,
        searchQuery: String = "",
        limit: Int = 500
    ) async throws -> [ScanLogEntry] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            var whereClauses: [String] = []
            var params: [String: (any DatabaseValueConvertible)?] = [:]

            switch channel {
            case .all:
                break
            case .wechat:
                whereClauses.append("source_kind = 'wechat'")
            case .messages:
                whereClauses.append("source_kind = 'messages'")
            case .manual:
                whereClauses.append("source_kind IN ('manualPaste', 'manualImage', 'snippetRescan')")
            }

            if let outcome {
                whereClauses.append("outcome = :outcome")
                params["outcome"] = outcome.rawValue
            }

            if let sender = sender?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
                whereClauses.append("sender = :sender")
                params["sender"] = sender
            }

            let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSearch.isEmpty {
                whereClauses.append("""
                (
                    sender LIKE :likePattern ESCAPE '\\' OR
                    snippet LIKE :likePattern ESCAPE '\\' OR
                    raw_text LIKE :likePattern ESCAPE '\\' OR
                    ai_reason LIKE :likePattern ESCAPE '\\' OR
                    COALESCE(error_message, '') LIKE :likePattern ESCAPE '\\'
                )
                """)
                params["likePattern"] = SchemaMigrations.escapedLikePattern(for: trimmedSearch)
            }

            let whereSQL = whereClauses.isEmpty ? "" : "WHERE \(whereClauses.joined(separator: " AND "))"
            params["limit"] = max(1, limit)
            let sql = """
            SELECT *
            FROM scan_logs
            \(whereSQL)
            ORDER BY COALESCE(message_date, timestamp) DESC, timestamp DESC
            LIMIT :limit
            """
            let rows = try ScanLogRow.fetchAll(db, sql: sql, arguments: StatementArguments(params))
            return try Self.hydrateScanLogs(rows: rows, in: db, attachments: attachments)
        }
    }

    /// Returns distinct non-empty senders for the selected scan log channel, ordered by frequency.
    public func loadScanLogSenders(
        channel: ScanLogChannelFilter = .all,
        failedOnly: Bool = false
    ) async throws -> [String] {
        try await dbPool.read { db in
            var whereClauses: [String] = ["length(trim(sender)) > 0"]
            switch channel {
            case .all:
                break
            case .wechat:
                whereClauses.append("source_kind = 'wechat'")
            case .messages:
                whereClauses.append("source_kind = 'messages'")
            case .manual:
                whereClauses.append("source_kind IN ('manualPaste', 'manualImage', 'snippetRescan')")
            }
            if failedOnly {
                whereClauses.append("outcome = 'failed'")
            }
            let sql = """
            SELECT sender
            FROM scan_logs
            WHERE \(whereClauses.joined(separator: " AND "))
            GROUP BY sender
            ORDER BY COUNT(*) DESC, sender ASC
            LIMIT 80
            """
            return try String.fetchAll(db, sql: sql)
        }
    }

    /// Single-pass conditional aggregate for per-channel scan log counts.
    public func loadScanLogChannelCounts(failedOnly: Bool = false) async throws -> ScanLogChannelCounts {
        try await dbPool.read { db in
            let whereSQL = failedOnly ? "WHERE outcome = 'failed'" : ""
            let row = try Row.fetchOne(
                db,
                sql: """
                SELECT
                    COUNT(*) AS all_count,
                    COALESCE(SUM(CASE WHEN source_kind = 'wechat' THEN 1 ELSE 0 END), 0) AS wechat_count,
                    COALESCE(SUM(CASE WHEN source_kind = 'messages' THEN 1 ELSE 0 END), 0) AS messages_count,
                    COALESCE(SUM(CASE WHEN source_kind IN ('manualPaste', 'manualImage', 'snippetRescan') THEN 1 ELSE 0 END), 0) AS manual_count
                FROM scan_logs
                \(whereSQL)
                """
            )
            guard let row else { return .zero }
            return ScanLogChannelCounts(
                all: row["all_count"] ?? 0,
                wechat: row["wechat_count"] ?? 0,
                messages: row["messages_count"] ?? 0,
                manual: row["manual_count"] ?? 0
            )
        }
    }

    public func loadFailedScanLogs(
        channel: ScanLogChannelFilter = .all,
        sender: String? = nil,
        searchQuery: String = ""
    ) async throws -> [ScanLogEntry] {
        try await loadScanLogs(
            channel: channel,
            outcome: .failed,
            sender: sender,
            searchQuery: searchQuery,
            limit: 500
        )
    }

    public func countFailedScanLogs() async -> Int {
        (try? await dbPool.read { db in
            try ScanLogRow
                .filter(ScanLogRow.CodingKeys.outcome == ScanOutcome.failed.rawValue)
                .fetchCount(db)
        }) ?? 0
    }

    public func loadProcessedNonFailedKeys() async -> (messageIDs: Set<String>, contentHashes: Set<String>) {
        (try? await dbPool.read { db in
            let msgIDs = try String.fetchAll(
                db,
                sql: "SELECT source_message_id FROM scan_logs WHERE outcome != 'failed' AND source_message_id IS NOT NULL"
            )
            let hashes = try String.fetchAll(
                db,
                sql: "SELECT content_hash FROM scan_logs WHERE outcome != 'failed' AND content_hash != ''"
            )
            return (Set(msgIDs), Set(hashes))
        }) ?? ([], [])
    }

    private static func hydrateScanLogs(
        rows: [ScanLogRow],
        in db: Database,
        attachments: AttachmentStore
    ) throws -> [ScanLogEntry] {
        guard !rows.isEmpty else { return [] }
        let ids = rows.map { $0.id.uuidString }
        let attRows = try ScanLogAttachmentRow
            .filter(ids.contains(ScanLogAttachmentRow.CodingKeys.scanLogID))
            .order(ScanLogAttachmentRow.CodingKeys.sortOrder.asc)
            .fetchAll(db)
        let byLog = Dictionary(grouping: attRows, by: \.scanLogID)
        return rows.map { row in
            let paths = (byLog[row.id] ?? []).map { attachments.fileURL(for: $0.attachmentSHA256).path }
            let trace: [RuleAuditEvent] = {
                guard row.auditTraceJSON != "[]",
                      let data = row.auditTraceJSON.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([RuleAuditEvent].self, from: data) else {
                    return []
                }
                return decoded
            }()
            return ScanLogEntry(
                id: row.id,
                timestamp: row.timestamp,
                messageDate: row.messageDate,
                sourceKind: SourceKind(rawValue: row.sourceKind) ?? .messages,
                sender: row.sender,
                sourceMessageID: row.sourceMessageID,
                contentHash: row.contentHash,
                snippet: row.snippet,
                rawText: row.rawText,
                imageFilePaths: paths,
                outcome: ScanOutcome(rawValue: row.outcome) ?? .notDeal,
                aiReason: row.aiReason,
                errorMessage: row.errorMessage,
                providerName: row.providerName,
                linkedDealID: row.linkedDealID,
                stateAction: row.stateAction.flatMap { OfferDecisionActionKind(rawValue: $0) },
                routingTier: row.routingTier.flatMap { RoutingTier(rawValue: $0) },
                validationTrace: trace
            )
        }
    }

    // MARK: - AI Calibration Feedback (`ai_feedback_records`)

    public func recordAIFeedback(_ record: AIFeedbackRecord) async throws {
        try await dbPool.write { db in
            var safeDealID = record.dealID
            if let did = safeDealID {
                let exists = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM deals WHERE id = ?)", arguments: [did.uuidString]) ?? false
                if !exists { safeDealID = nil }
            }
            let row = AIFeedbackRow(
                id: record.id,
                dealID: safeDealID,
                snippet: record.snippet,
                normalizedText: record.normalizedText,
                isDeal: record.isDeal,
                issuerName: record.issuerName,
                domain: record.domain.rawValue,
                offerKind: record.offerKind.rawValue,
                correctionKind: record.correctionKind.rawValue,
                failedStage: record.failedStage?.rawValue,
                offendingRuleID: record.offendingRuleID,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
            try row.save(db)
        }
    }

    /// Loads recent AI feedback records (newest first) for offline evaluation harvesting & semantic recall.
    public func loadAIFeedbackRecords(limit: Int = 200) async throws -> [AIFeedbackRecord] {
        guard limit > 0 else { return [] }
        return try await dbPool.read { db in
            let rows = try AIFeedbackRow
                .order(AIFeedbackRow.CodingKeys.updatedAt.desc)
                .limit(limit)
                .fetchAll(db)
            return rows.map { row in
                AIFeedbackRecord(
                    id: row.id,
                    dealID: row.dealID,
                    snippet: row.snippet,
                    normalizedText: row.normalizedText,
                    isDeal: row.isDeal,
                    issuerName: row.issuerName,
                    domain: DealDomain(rawValue: row.domain) ?? .bank,
                    offerKind: OfferKind(rawValue: row.offerKind) ?? .reward,
                    correctionKind: AIFeedbackCorrectionKind(rawValue: row.correctionKind) ?? .editedMetadata,
                    failedStage: row.failedStage.flatMap { AIFeedbackFailedStage(rawValue: $0) },
                    offendingRuleID: row.offendingRuleID,
                    createdAt: row.createdAt,
                    updatedAt: row.updatedAt
                )
            }
        }
    }

    /// Aggregates `offending_rule_id` counts across False-Negative rescue records (M4 Medium Loop).
    public func loadOffendingRuleRescueCounts(minCount: Int = 1) async throws -> [(ruleID: String, count: Int)] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT offending_rule_id, COUNT(*) AS rescue_count
                FROM ai_feedback_records
                WHERE offending_rule_id IS NOT NULL
                  AND offending_rule_id != ''
                  AND correction_kind IN ('rescued_false_negative', 'promoted_from_log')
                GROUP BY offending_rule_id
                HAVING COUNT(*) >= ?
                ORDER BY rescue_count DESC, offending_rule_id ASC
                """,
                arguments: [max(1, minCount)]
            )
            return rows.compactMap { row -> (String, Int)? in
                guard let id: String = row["offending_rule_id"],
                      let cnt: Int = row["rescue_count"] else { return nil }
                return (id, cnt)
            }
        }
    }

    public func retrieveFeedbackExamples(for probeText: String, limit: Int = 2) async throws -> [UserFeedbackExample] {
        try await SemanticFeedbackStore(repository: self).retrieveExamples(for: probeText, limit: limit)
    }

    // MARK: - Cascade Routing Disagreement Telemetry (`cascade_disagreements`)

    public func recordCascadeDisagreement(_ record: CascadeDisagreementRecord) async throws {
        try await dbPool.write { db in
            try CascadeDisagreementRow(from: record).insert(db)
            // Keep latest 500 disagreement records bounded so local telemetry never grows unbounded.
            try db.execute(sql: """
                DELETE FROM cascade_disagreements
                WHERE id NOT IN (
                    SELECT id FROM cascade_disagreements
                    ORDER BY timestamp DESC
                    LIMIT 500
                )
            """)
        }
    }

    public func loadCascadeDisagreements(limit: Int = 50) async throws -> [CascadeDisagreementRecord] {
        try await dbPool.read { db in
            let rows = try CascadeDisagreementRow
                .order(CascadeDisagreementRow.CodingKeys.timestamp.desc)
                .limit(max(1, limit))
                .fetchAll(db)
            return rows.map(\.asDomainRecord)
        }
    }

    public func countCascadeDisagreements() async -> Int {
        (try? await dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cascade_disagreements") ?? 0
        }) ?? 0
    }

    public func clearCascadeDisagreements() async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM cascade_disagreements")
        }
    }
}
