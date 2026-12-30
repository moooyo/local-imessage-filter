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

    init(sourceId: String, kind: SourceKind, stream: String?, snapshot: ProgressSnapshot, notice: ParsedCardSpendNotice?) {
        self.sourceId = sourceId
        officialStream = kind == .wxOfficial ? (stream ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : nil
        occurredAt = snapshot.createdAt
        dateOnly = notice.map { !$0.hasExactTimeOfDay } ?? (snapshot.sourceBlock?.hasPrefix("[date-only]") == true)
        merchant = notice?.merchantLabel
        countedAmount = snapshot.value?.unit == .count ? notice.map {
            ScaledQuantity(minorUnits: $0.amountMinorUnits, unit: $0.currency)
        } : nil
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

    func matches(_ other: Self) -> Bool {
        guard officialStream != other.officialStream, countedAmount == other.countedAmount else { return false }
        if let lhs = officialStream, let rhs = other.officialStream, lhs.isEmpty || rhs.isEmpty { return false }
        if let lhs = merchantKey, let rhs = other.merchantKey, lhs != rhs { return false }
        if dateOnly || other.dateOnly { return true }
        guard let lhs = ISO8601Timestamp.date(from: occurredAt), let rhs = ISO8601Timestamp.date(from: other.occurredAt) else { return false }
        return abs(lhs.timeIntervalSince(rhs)) <= 300
    }
}

extension WalletRepository {
    /// Resolve only the affected day/amount groups. Replaying the same evidence in a stable order
    /// prevents a vague or delayed alert from claiming multiple swipes across separate polls.
    static func pairAutoSpend(
        _ proposals: [AutoSpendProposal], participation: inout ParticipationRecord, holdingId: String, in db: Database
    ) throws -> [ProgressSnapshot]? {
        struct Key: Hashable {
            let day: CivilDate
            let delta: ScaledQuantity
        }
        var logs = participation.logs
        var seen = Set(logs.filter(\.isAutoSpendDelta).compactMap(\.sourceId))
        var keys = Set(logs.map(\.mergeKey))
        for log in logs { seen.formUnion((log.spendEvidence ?? []).map(\.sourceId)) }
        var groups: [Key: [AutoSpendEvidence]] = [:]
        var snapshots: [String: ProgressSnapshot] = [:]
        var sourceIds = Set(participation.sourceIds)
        for item in proposals {
            let snap = item.snapshot
            guard let id = snap.sourceId, !id.isEmpty, let value = snap.value,
                  keys.insert(snap.mergeKey).inserted, seen.insert(id).inserted else { continue }
            sourceIds.insert(id)
            snapshots[id] = snap
            let key = Key(day: item.notice.occurredDay, delta: value)
            groups[key, default: []].append(AutoSpendEvidence(
                sourceId: id, kind: item.sourceKind, stream: item.sourceStreamKey, snapshot: snap, notice: item.notice))
        }
        guard !groups.isEmpty else { return nil }
        let newIds = Set(snapshots.keys)
        let affected = logs.filter { log in
            guard log.isAutoSpendDelta, log.deletedAt == nil, log.sourceId != nil,
                  let day = log.cutoffDate, let delta = log.value else { return false }
            return groups[Key(day: day, delta: delta)] != nil
        }
        // A balance can disprove a match, but is never copied into persisted matching metadata.
        let priorIds = affected.flatMap { $0.spendEvidence?.map(\.sourceId) ?? [$0.sourceId].compactMap { $0 } }
        let sources = try SourceRecord.filter(newIds.union(priorIds).contains(Column("id"))).fetchAll(db)
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        for log in affected {
            guard let id = log.sourceId, let day = log.cutoffDate, let delta = log.value else { continue }
            snapshots[id] = log
            let key = Key(day: day, delta: delta)
            if let evidence = log.spendEvidence {
                groups[key, default: []] += evidence
            } else {
                let source = byId[id]
                let sms = log.originKey?.hasPrefix("auto-spend:messages:") == true
                groups[key, default: []].append(AutoSpendEvidence(
                    sourceId: id, kind: sms ? .messages : .wxOfficial, stream: source?.streamKey,
                    snapshot: log, notice: source.flatMap(CardSpendProgressNoticeParser.parse)))
            }
        }
        var applied: [ProgressSnapshot] = []
        var replacements: [String: ProgressSnapshot] = [:]
        for (key, evidence) in groups {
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
            for pair in pairs {
                // Keep an existing representative whenever possible, including its ID and original source block.
                let primary = pair.first { snapshots[$0.sourceId] != nil && !newIds.contains($0.sourceId) }
                    ?? pair.first { snapshots[$0.sourceId] != nil } ?? pair[0]
                let id = primary.sourceId
                let kind: SourceKind = primary.officialStream == nil ? .messages : .wxOfficial
                let prefix = "\(ProgressSnapshot.autoSpendOriginKeyPrefix)\(kind.rawValue):\(holdingId):\(participation.periodKey):"
                // The representative keeps its identity; the best transaction time, not delivery
                // order, determines whether this delta follows a same-day manual calibration.
                let original = snapshots[id]
                let time = pair.min(by: AutoSpendEvidence.preferredTime) ?? primary
                let text = original?.sourceBlock ?? byId[id].map { String($0.rawText.prefix(140)) } ?? ""
                let body = text.hasPrefix("[date-only] ") ? String(text.dropFirst("[date-only] ".count)) : text
                var snapshot = ProgressSnapshot(
                    id: original?.id, originKey: original?.originKey ?? prefix + id,
                    label: original?.label ?? CardSpendProgressNoticeParser.formatAutoSpendLabel(merchant: primary.merchant, delta: key.delta),
                    value: key.delta, progressKind: .delta, cutoffDate: key.day, origin: .official, sourceId: id,
                    sourceBlock: time.dateOnly ? "[date-only] " + body : body, createdAt: time.occurredAt)
                snapshot.spendEvidence = pair
                if newIds.contains(id) || snapshots[id] == nil { applied.append(snapshot) }
                else { replacements[id] = snapshot }
            }
        }
        logs = logs.compactMap { log in
            guard log.isAutoSpendDelta, log.deletedAt == nil, let id = log.sourceId, snapshots[id] != nil else { return log }
            return replacements[id]
        }
        applied.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        participation.logs = logs + applied
        participation.sourceIds = sourceIds.sorted()
        return applied
    }
}
