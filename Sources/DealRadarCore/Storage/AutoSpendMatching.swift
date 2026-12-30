import Foundation
import GRDB

/// One report of a transaction. The credited amount and date belong to the enclosing delta.
struct AutoSpendEvidence: Codable, Hashable, Sendable {
    let sourceId: String
    /// All SMS senders form one channel. Each official account is a separate stream.
    let officialStream: String?
    let occurredAt: String
    let dateOnly: Bool
    let merchant: String?
    /// A count-based task credits one swipe, but different swipe amounts still cannot match.
    let countedAmount: ScaledQuantity?
    /// Delivery timestamp of the underlying source notice, used to bound cross-channel date-only matching.
    let receivedAt: String?
    /// Detected payment channel method when explicit (e.g. `.weChat` vs `.alipay`), preventing incompatible wallets from merging.
    let channelMethod: SpendChannelEvidence.Method?

    init(
        sourceId: String,
        kind: SourceKind,
        stream: String?,
        snapshot: ProgressSnapshot,
        notice: ParsedCardSpendNotice?,
        receivedAt: String? = nil
    ) {
        self.sourceId = sourceId
        officialStream = kind == .wxOfficial ? (stream ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : nil
        occurredAt = snapshot.createdAt
        dateOnly = notice.map { !$0.hasExactTimeOfDay } ?? (snapshot.sourceBlock?.hasPrefix("[date-only]") == true)
        merchant = notice?.merchantLabel
        countedAmount = snapshot.value?.unit == .count ? notice.map {
            ScaledQuantity(minorUnits: $0.amountMinorUnits, unit: $0.currency)
        } : nil
        self.receivedAt = receivedAt ?? notice?.receivedAt
        let detectedMethod = notice?.channel.method
        channelMethod = (detectedMethod == .unknown) ? nil : detectedMethod
    }

    private var merchantKey: String? {
        guard let merchant else { return nil }
        let key = merchant.replacingOccurrences(of: #"^(支付宝|财付通|微信支付)[\s\-－]*"#, with: "", options: .regularExpression)
        return key.isEmpty ? nil : key.lowercased()
    }

    var identifiesMerchant: Bool { merchantKey != nil }

    static func preferredTime(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.dateOnly != rhs.dateOnly { return !lhs.dateOnly }
        return (FieldClock.key(lhs.occurredAt), lhs.sourceId) < (FieldClock.key(rhs.occurredAt), rhs.sourceId)
    }

    static func channelsCompatible(_ lhs: SpendChannelEvidence.Method?, _ rhs: SpendChannelEvidence.Method?) -> Bool {
        guard let l = lhs, let r = rhs, l != .unknown, r != .unknown else { return true }
        if l == r { return true }
        if (l == .online && (r == .weChat || r == .alipay || r == .quickPass))
            || (r == .online && (l == .weChat || l == .alipay || l == .quickPass)) {
            return true
        }
        return false
    }

    func matches(_ other: Self) -> Bool {
        guard officialStream != other.officialStream,
              countedAmount == other.countedAmount,
              Self.channelsCompatible(channelMethod, other.channelMethod) else { return false }
        if let lhs = officialStream, let rhs = other.officialStream, lhs.isEmpty || rhs.isEmpty { return false }
        if let lhs = merchantKey, let rhs = other.merchantKey, lhs != rhs { return false }
        guard let lhsTime = ISO8601Timestamp.date(from: occurredAt),
              let rhsTime = ISO8601Timestamp.date(from: other.occurredAt) else { return false }
        if dateOnly || other.dateOnly {
            if abs(lhsTime.timeIntervalSince(rhsTime)) <= 600 {
                return true
            }
            if let lhsRecRaw = receivedAt, let rhsRecRaw = other.receivedAt,
               let lhsRec = ISO8601Timestamp.date(from: lhsRecRaw),
               let rhsRec = ISO8601Timestamp.date(from: rhsRecRaw),
               abs(lhsRec.timeIntervalSince(rhsRec)) <= 600,
               (dateOnly || abs(lhsRec.timeIntervalSince(lhsTime)) <= 3600),
               (other.dateOnly || abs(rhsRec.timeIntervalSince(rhsTime)) <= 3600) {
                return true
            }
            return false
        }
        return abs(lhsTime.timeIntervalSince(rhsTime)) <= 300
    }
}

extension WalletRepository {
    private struct AutoSpendGroupKey: Hashable {
        let day: CivilDate
        let delta: ScaledQuantity
    }

    private static func groupAutoSpendEvidence(
        _ evidence: [AutoSpendEvidence],
        byId: [String: SourceRecord],
        snapshots: [String: ProgressSnapshot]
    ) -> [[AutoSpendEvidence]] {
        var balances: [String: Decimal] = [:]
        for item in evidence {
            let text = byId[item.sourceId]?.rawText ?? snapshots[item.sourceId]?.sourceBlock ?? ""
            if let match = text.firstMatch(of: /可用(?:额度|余额)[：:为\s]*(?:人民币|[¥￥])?([\d,]+(?:\.\d+)?)(?:元|\s|$)/) {
                balances[item.sourceId] = Decimal(string: match.1.replacingOccurrences(of: ",", with: ""))
            }
        }
        // Resolve specific reports before assigning generic ones to the remaining slots.
        let ordered = evidence.sorted {
            let lhs = balances[$0.sourceId] != nil, rhs = balances[$1.sourceId] != nil
            if lhs != rhs { return lhs }
            if $0.identifiesMerchant != $1.identifiesMerchant { return $0.identifiesMerchant }
            return AutoSpendEvidence.preferredTime($0, $1)
        }
        var pairs: [[AutoSpendEvidence]] = []
        for item in ordered {
            let index = pairs.firstIndex { pair in
                pair.allSatisfy { prior in
                    if let lhs = balances[item.sourceId], let rhs = balances[prior.sourceId], lhs != rhs { return false }
                    return item.matches(prior)
                }
            }
            if let index { pairs[index].append(item) } else { pairs.append([item]) }
        }
        return pairs
    }

    /// Resolve only the affected day/amount groups. Replaying the same evidence in a stable order
    /// prevents a vague or delayed alert from claiming multiple swipes across separate polls,
    /// and includes soft-deleted auto-spend tombstones so second-channel notices never resurrect deleted swipes.
    static func pairAutoSpend(
        _ proposals: [AutoSpendProposal], participation: inout ParticipationRecord, holdingId: String, in db: Database
    ) throws -> [ProgressSnapshot]? {
        var logs = participation.logs
        var seen = Set(logs.filter(\.isAutoSpendDelta).compactMap(\.sourceId))
        var keys = Set(logs.map(\.mergeKey))
        for log in logs { seen.formUnion((log.spendEvidence ?? []).map(\.sourceId)) }
        var groups: [AutoSpendGroupKey: [AutoSpendEvidence]] = [:]
        var snapshots: [String: ProgressSnapshot] = [:]
        var sourceIds = Set(participation.sourceIds)
        for item in proposals {
            let snap = item.snapshot
            guard let id = snap.sourceId, !id.isEmpty, let value = snap.value,
                  keys.insert(snap.mergeKey).inserted, seen.insert(id).inserted else { continue }
            sourceIds.insert(id)
            snapshots[id] = snap
            let key = AutoSpendGroupKey(day: item.notice.occurredDay, delta: value)
            groups[key, default: []].append(AutoSpendEvidence(
                sourceId: id, kind: item.sourceKind, stream: item.sourceStreamKey, snapshot: snap, notice: item.notice))
        }
        guard !groups.isEmpty else { return nil }
        let newIds = Set(snapshots.keys)
        // Include soft-deleted (`deletedAt != nil`) auto-spend tombstones so a delayed second-channel notice
        // attaches to the tombstone instead of resurrecting the user-deleted transaction.
        let affected = logs.filter { log in
            guard log.isAutoSpendDelta, log.sourceId != nil,
                  let day = log.cutoffDate, let delta = log.value else { return false }
            return groups[AutoSpendGroupKey(day: day, delta: delta)] != nil
        }
        // A balance can disprove a match, but is never copied into persisted matching metadata.
        let priorIds = affected.flatMap { $0.spendEvidence?.map(\.sourceId) ?? [$0.sourceId].compactMap { $0 } }
        let sources = try SourceRecord.filter(newIds.union(priorIds).contains(Column("id"))).fetchAll(db)
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        for log in affected {
            guard let id = log.sourceId, let day = log.cutoffDate, let delta = log.value else { continue }
            snapshots[id] = log
            let key = AutoSpendGroupKey(day: day, delta: delta)
            if let evidence = log.spendEvidence {
                groups[key, default: []] += evidence
            } else {
                let source = byId[id]
                let sms = log.originKey?.hasPrefix("auto-spend:messages:") == true
                groups[key, default: []].append(AutoSpendEvidence(
                    sourceId: id, kind: sms ? .messages : .wxOfficial, stream: source?.streamKey,
                    snapshot: log, notice: source.flatMap(CardSpendProgressNoticeParser.parse),
                    receivedAt: source?.receivedAt))
            }
        }
        var applied: [ProgressSnapshot] = []
        var replacements: [String: ProgressSnapshot] = [:]
        for (key, evidence) in groups {
            let pairs = groupAutoSpendEvidence(evidence, byId: byId, snapshots: snapshots)
            for pair in pairs {
                // Keep an existing representative whenever possible, including its ID, original source block, and tombstone state.
                let primary = pair.first { snapshots[$0.sourceId] != nil && !newIds.contains($0.sourceId) }
                    ?? pair.first { snapshots[$0.sourceId] != nil } ?? pair[0]
                let id = primary.sourceId
                let kind: SourceKind = primary.officialStream == nil ? .messages : .wxOfficial
                let prefix = "\(ProgressSnapshot.autoSpendOriginKeyPrefix)\(kind.rawValue):\(holdingId):\(participation.periodKey):"
                // The representative keeps its identity; the best transaction time, not delivery
                // order, determines whether this delta follows a same-day manual calibration.
                let original = snapshots[id]
                let deletedAt = pair.compactMap { snapshots[$0.sourceId]?.deletedAt }
                    .reduce(nil as String?) { FieldClock.latest($0, $1) }
                let time = pair.min(by: AutoSpendEvidence.preferredTime) ?? primary
                let text = original?.sourceBlock ?? byId[id].map { String($0.rawText.prefix(140)) } ?? ""
                let body = text.hasPrefix("[date-only] ") ? String(text.dropFirst("[date-only] ".count)) : text
                var snapshot = ProgressSnapshot(
                    id: original?.id, originKey: original?.originKey ?? prefix + id,
                    label: original?.label ?? CardSpendProgressNoticeParser.formatAutoSpendLabel(merchant: primary.merchant, delta: key.delta),
                    value: key.delta, progressKind: .delta, cutoffDate: key.day, origin: .official, sourceId: id,
                    sourceBlock: time.dateOnly ? "[date-only] " + body : body, createdAt: time.occurredAt,
                    deletedAt: deletedAt)
                snapshot.spendEvidence = pair
                if newIds.contains(id) || snapshots[id] == nil {
                    if deletedAt == nil { applied.append(snapshot) }
                } else {
                    replacements[id] = snapshot
                }
            }
        }
        logs = logs.compactMap { log in
            guard log.isAutoSpendDelta, let id = log.sourceId, snapshots[id] != nil else { return log }
            return replacements[id]
        }
        applied.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        participation.logs = logs + applied
        participation.sourceIds = sourceIds.sorted()
        return applied
    }

    /// Deduplicates cross-channel auto-spend snapshots after consolidating two participations during `mergeOffers`,
    /// collapsing snapshots that share `spendEvidence` or match under `AutoSpendEvidence` rules so a single swipe
    /// reported via different channels on each offer is never double-counted.
    static func deduplicateConsolidatedAutoSpend(
        participation: inout ParticipationRecord,
        in db: Database
    ) throws {
        let logs = participation.logs
        let autoLogs = logs.filter { log in
            log.isAutoSpendDelta && log.sourceId != nil && log.cutoffDate != nil && log.value != nil
        }
        guard autoLogs.count > 1 else { return }

        let groupedLogs = Dictionary(grouping: autoLogs) { log in
            AutoSpendGroupKey(day: log.cutoffDate!, delta: log.value!)
        }.filter { $0.value.count > 1 }
        guard !groupedLogs.isEmpty else { return }

        var allSourceIds = Set<String>()
        for group in groupedLogs.values {
            for log in group {
                if let sid = log.sourceId { allSourceIds.insert(sid) }
                for ev in log.spendEvidence ?? [] { allSourceIds.insert(ev.sourceId) }
            }
        }
        let sources = try SourceRecord.filter(allSourceIds.contains(Column("id"))).fetchAll(db)
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })

        var replacedLogIds = Set<String>()
        var deduplicatedSnapshots: [ProgressSnapshot] = []
        var mergedSourceIds = Set(participation.sourceIds)

        for (key, groupLogs) in groupedLogs {
            var evidenceBySourceId: [String: AutoSpendEvidence] = [:]
            var snapshotBySourceId: [String: ProgressSnapshot] = [:]
            var deletedAtBySourceId: [String: String] = [:]
            for log in groupLogs {
                replacedLogIds.insert(log.id)
                guard let sid = log.sourceId else { continue }
                snapshotBySourceId[sid] = log
                if let del = log.deletedAt {
                    deletedAtBySourceId[sid] = FieldClock.latest(deletedAtBySourceId[sid], del)
                }
                let items: [AutoSpendEvidence]
                if let existingEvidence = log.spendEvidence, !existingEvidence.isEmpty {
                    items = existingEvidence
                } else {
                    let source = byId[sid]
                    let sms = log.originKey?.hasPrefix("auto-spend:messages:") == true
                    items = [AutoSpendEvidence(
                        sourceId: sid, kind: sms ? .messages : .wxOfficial, stream: source?.streamKey,
                        snapshot: log, notice: source.flatMap(CardSpendProgressNoticeParser.parse),
                        receivedAt: source?.receivedAt)]
                }
                for item in items {
                    mergedSourceIds.insert(item.sourceId)
                    if let del = log.deletedAt {
                        deletedAtBySourceId[item.sourceId] = FieldClock.latest(deletedAtBySourceId[item.sourceId], del)
                    }
                    if let prior = evidenceBySourceId[item.sourceId] {
                        if AutoSpendEvidence.preferredTime(item, prior) {
                            evidenceBySourceId[item.sourceId] = item
                        }
                    } else {
                        evidenceBySourceId[item.sourceId] = item
                    }
                }
            }

            let pairs = groupAutoSpendEvidence(
                Array(evidenceBySourceId.values),
                byId: byId,
                snapshots: snapshotBySourceId
            )
            for pair in pairs {
                let orderedPair = pair.sorted(by: AutoSpendEvidence.preferredTime)
                let primary = orderedPair.first { snapshotBySourceId[$0.sourceId] != nil } ?? orderedPair[0]
                let id = primary.sourceId
                let original = snapshotBySourceId[id]
                let deletedAt = orderedPair.compactMap { deletedAtBySourceId[$0.sourceId] }
                    .reduce(nil as String?) { FieldClock.latest($0, $1) }
                let time = orderedPair.min(by: AutoSpendEvidence.preferredTime) ?? primary
                let kind: SourceKind = primary.officialStream == nil ? .messages : .wxOfficial
                let holdingScope = participation.subjectHoldingId ?? ""
                let fallbackOriginKey = "\(ProgressSnapshot.autoSpendOriginKeyPrefix)\(kind.rawValue):\(holdingScope):\(participation.periodKey):\(id)"
                let text = original?.sourceBlock ?? byId[id].map { String($0.rawText.prefix(140)) } ?? ""
                let body = text.hasPrefix("[date-only] ") ? String(text.dropFirst("[date-only] ".count)) : text
                var snapshot = ProgressSnapshot(
                    id: original?.id,
                    originKey: original?.originKey ?? fallbackOriginKey,
                    label: original?.label ?? CardSpendProgressNoticeParser.formatAutoSpendLabel(merchant: primary.merchant, delta: key.delta),
                    value: key.delta,
                    progressKind: .delta,
                    cutoffDate: key.day,
                    origin: .official,
                    sourceId: id,
                    sourceBlock: time.dateOnly ? "[date-only] " + body : body,
                    createdAt: time.occurredAt,
                    deletedAt: deletedAt
                )
                snapshot.spendEvidence = orderedPair
                deduplicatedSnapshots.append(snapshot)
            }
        }

        let keptLogs = logs.filter { !replacedLogIds.contains($0.id) }
        participation.logs = (keptLogs + deduplicatedSnapshots).sorted {
            let left = FieldClock.key($0.createdAt), right = FieldClock.key($1.createdAt)
            if left != right { return left < right }
            return $0.id < $1.id
        }
        participation.sourceIds = mergedSourceIds.sorted()
    }
}
