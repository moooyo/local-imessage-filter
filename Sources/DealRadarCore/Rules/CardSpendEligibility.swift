import Foundation

/// Only transaction descriptions are evidence. A provider mentioned in a promotional footer is not.
struct SpendChannelEvidence: Hashable, Sendable {
    enum Method: String, Codable, Hashable, Sendable { case weChat, alipay, quickPass, online, offline, unknown }
    static let primaryOnlineOrOverseas = "主卡境内线上或境外万事达清算"
    private static let posWordRegex = try! NSRegularExpression(pattern: #"(?<![A-Z0-9])POS(?![A-Z0-9])"#)
    let method: Method
    let overseas: Bool
    let domestic: Bool
    let masterCardClearing: Bool
    let primary: Bool?

    init(transaction: String, merchant: String?, explicitMethod: Method? = nil) {
        let text = (transaction + " " + (merchant ?? "")).uppercased()
        func has(_ tokens: String...) -> Bool { tokens.contains(where: text.contains) }
        func hasPOSWord() -> Bool {
            let ns = text as NSString
            return Self.posWordRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
        }
        overseas = has("境外", "海外", "跨境")
        domestic = has("境内", "境內", "国内")
        masterCardClearing = has("万事达清算", "万事达卡清算", "MASTERCARD清算", "万事达通道")
        primary = has("附属卡", "附卡", "副卡") ? false : (has("主卡尾号", "主卡消费", "主卡交易") ? true : nil)
        if let explicitMethod { method = explicitMethod }
        else if has("财付通", "微信支付", "微信快捷") { method = .weChat }
        else if has("支付宝") { method = .alipay }
        else if has("云闪付") { method = .quickPass }
        else if hasPOSWord() || has("线下", "实体刷卡", "刷卡机") { method = .offline }
        else if has("线上", "网络支付", "网付", "网上支付", "快捷支付", "网上消费", "网上交易") { method = .online }
        else { method = .unknown }
    }

    func matches(_ channel: String?, card: HoldingRecord) -> Bool {
        let online = method == .weChat || method == .alipay || method == .online
        // Match complete supported rules, never infer eligibility from one word of a restriction.
        switch channel?.filter({ !$0.isWhitespace }) ?? "" {
        case "", "不限", "不限渠道", "全渠道", "单卡自然月入账，主附卡分算": return true
        case "线上", "线上消费", "线上支付": return online
        case "境内线上", "境内线上消费": return domestic && !overseas && online
        case "线下", "线下消费", "POS": return method == .offline
        case "微信支付", "微信": return method == .weChat
        case "支付宝": return method == .alipay
        case "云闪付": return method == .quickPass
        case Self.primaryOnlineOrOverseas:
            let confirmed = card.holdingMetadata.isPrimaryCard
            guard primary != false, confirmed != false, primary == true || confirmed == true else { return false }
            if overseas { return !domestic && masterCardClearing && card.network == .mastercard }
            // A domestic wallet can also be used abroad. The transaction must establish its region.
            return domestic && online
        default: return false
        }
    }
}

extension ParticipationRecord {
    func acceptsAutoSpend(_ notice: ParsedCardSpendNotice, offer: OfferRecord, card: HoldingRecord,
                          asOf today: CivilDate) -> Bool {
        let day = notice.occurredDay
        guard trackingEnabled, subjectHoldingId == card.id, !offer.trackingState.isExplicitlyStopped,
              let rules = offer.planningRules, rules.isAutoSpendProgressEnabled,
              day <= today, acceptsSpend(on: day, offer: offer),
              notice.channel.matches(rules.paymentChannel, card: card) else { return false }
        let zone = CalendarPlanner.governingTimeZone(for: offer)
        if let weekdays = rules.validWeekdays, !weekdays.isEmpty {
            guard let date = day.date(in: zone.identifier) else { return false }
            let weekday = ISO8601Timestamp.gregorianCalendar(for: zone).component(.weekday, from: date)
            guard weekdays.contains((weekday + 5) % 7 + 1) else { return false }
        }
        if let cutoff = CalendarPlanner.offerValidityCutoff(for: offer) {
            let latest = notice.hasExactTimeOfDay ? ISO8601Timestamp.date(from: notice.occurredTimestamp)
                : day.addingDays(1).date(in: zone.identifier, hour: 0)?.addingTimeInterval(-1)
            guard let latest, latest < cutoff else { return false }
        }
        let effectiveMode = rules.enrollmentMode ?? .unknown
        guard effectiveMode != .none && effectiveMode != .auto else { return true }
        guard let confirmed = confirmedSignupAt else { return false }
        if notice.hasExactTimeOfDay {
            return FieldClock.key(notice.occurredTimestamp) >= FieldClock.key(confirmed)
        }
        guard let start = day.date(in: zone.identifier, hour: 0), let signup = ISO8601Timestamp.date(from: confirmed) else { return false }
        return start >= signup
    }

    var confirmedSignupAt: String? {
        if enrollmentState == .enrolled { return enrollmentConfirmedAt }
        guard !enrollmentLocked, enrollmentState != .skipped else { return nil }
        return occurrenceStates.compactMap { key, state in
            key.hasPrefix(OccurrenceKind.enrollmentWindow.rawValue + ":") && state.status == .enrolled ? state.updatedAt : nil
        }.min { FieldClock.key($0) < FieldClock.key($1) }
    }
}

public extension OfferPlanningRules {
    var autoSpendRequiresPrimaryCard: Bool {
        paymentChannel?.filter({ !$0.isWhitespace }) == SpendChannelEvidence.primaryOnlineOrOverseas
    }
}
