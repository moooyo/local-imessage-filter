import Foundation

public enum DealDomain: String, Codable, CaseIterable, Identifiable, Sendable {
    case bank = "bank"
    case cardNetwork = "card_network"
    case payment = "payment"
    case airline = "airline"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bank: "银行"
        case .cardNetwork: "卡组织"
        case .payment: "支付平台"
        case .airline: "航司"
        }
    }

    public var symbolName: String {
        switch self {
        case .bank: "building.columns"
        case .cardNetwork: "creditcard"
        case .payment: "wallet.bifold"
        case .airline: "airplane"
        }
    }

    public static func fromModelOutput(_ raw: String) -> DealDomain? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.contains("卡组织") || normalized == "card_network" || normalized == "cardnetwork" {
            return .cardNetwork
        }
        if normalized.contains("银行") || normalized == "bank" {
            return .bank
        }
        if normalized.contains("支付") || normalized == "payment" {
            return .payment
        }
        if normalized.contains("航司") || normalized.contains("航空") || normalized == "airline" {
            return .airline
        }
        return nil
    }
}

public enum OfferKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case campaign = "campaign"
    case reward = "reward"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .campaign: "活动"
        case .reward: "奖励"
        }
    }

    public var symbolName: String {
        switch self {
        case .campaign: "flag.2.crossed"
        case .reward: "gift"
        }
    }

    public static func fromModelOutput(_ raw: String) -> OfferKind {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.contains("campaign") || lowered.contains("活动") {
            return .campaign
        }
        return .reward
    }
}
