import Foundation

/// Trust model governing how a channel's `sender` field may be used for institution grounding.
public enum ChannelSenderTrust: String, Codable, Equatable, Hashable, Sendable {
    /// Carrier/official SMS shortcodes (`95555`, `95533`, etc.) are authoritative issuer anchors.
    case shortcode
    /// WeChat Official Account / Subscription display names (`招商银行信用卡`, `中国国航`) are trusted issuer priors.
    case officialAccountName
    /// WeChat group names (`羊毛交流群`, `薅羊毛小分队`) are strictly untrusted and must never be attributed as issuers.
    case untrustedGroupName
    /// User-entered manual notes / share source labels are informational only.
    case userNote
}

/// First-class channel profile separating structural & noise assumptions across SMS, WeChat groups,
/// WeChat Official Accounts / Subscriptions, and manual imports while feeding one unified Offer Kernel.
public enum ChannelProfile: String, Codable, CaseIterable, Hashable, Sendable {
    /// Official or gateway SMS / iMessage (`chat.db`): short text, trusted shortcodes & `【】` signatures,
    /// zero meme/brag-screenshot noise, zero OCR cleanup bloat.
    case sms = "sms"
    /// WeChat group chat (`@chatroom`): informal shorthand, burst text + follow-up QR/screenshots,
    /// memes/brag receipts/chatter/scalpers, untrusted group name.
    case wechatGroup = "wechat_group"
    /// WeChat Official Account / Subscription push (`gh_*` / structured XML articles): clean multi-article
    /// cards, trusted official account name as issuer prior, zero OTP/txn/group-chatter/meme noise.
    case wechatSubscription = "wechat_subscription"
    /// User-initiated manual paste, image drop, iOS Share Extension, or snippet rescan.
    case manual = "manual"

    /// All four profiles as a `Set` for `PolicyRule.applicableChannels` defaults.
    public static let allProfiles: Set<ChannelProfile> = Set(allCases)

    public var displayName: String {
        switch self {
        case .sms: "短信 / 信息"
        case .wechatGroup: "微信群"
        case .wechatSubscription: "微信订阅号"
        case .manual: "手动 / 分享录入"
        }
    }

    /// How `sender` should be treated during deterministic institution grounding and validation.
    public var senderTrust: ChannelSenderTrust {
        switch self {
        case .sms: .shortcode
        case .wechatSubscription: .officialAccountName
        case .wechatGroup: .untrustedGroupName
        case .manual: .userNote
        }
    }

    /// Only WeChat group chats run the 2-case local meme/payment-receipt image pre-filter.
    public var enablesGroupNoisePreFilter: Bool {
        self == .wechatGroup
    }

    /// Only WeChat groups (and manual pastes that may originate from group chats) carry colloquial
    /// chatter, personal brag screenshots, and gray-market scalper/social-boost spam rules.
    public var enablesGroupChatterAndSpamRules: Bool {
        self == .wechatGroup || self == .manual
    }

    /// Pure SMS messages skip screenshot/status-bar/OCR-typo cleanup instructions to save ~20–25% prompt tokens.
    public var enablesOCRCleanupPrompt: Bool {
        self != .sms
    }

    /// Official subscription articles do not deliver OTP verification codes, anonymous SMS phishing,
    /// or real-time card-swipe transaction alerts.
    public var enablesOTPAndPhishingRules: Bool {
        self != .wechatSubscription
    }

    /// Pure settled card-swipe/payment-success/balance alerts can arrive via SMS, WeChat Pay/bank official
    /// accounts, groups, or manual pastes, so the <1ms transaction short-circuit stays active across channels.
    public var enablesPureTransactionShortCircuit: Bool {
        true
    }

    /// Infers the canonical `ChannelProfile` when a caller only supplies coarse `SourceKind` / metadata
    /// (e.g. offline evaluation JSONL fixtures or legacy envelopes).
    public static func infer(
        sourceKind: SourceKind,
        sourceMessageID: String? = nil,
        talkerCategory: WeChatChatCategory? = nil,
        text: String = ""
    ) -> ChannelProfile {
        switch sourceKind {
        case .messages:
            return .sms
        case .manualPaste, .manualImage, .snippetRescan:
            return .manual
        case .wechat:
            if let talkerCategory {
                switch talkerCategory {
                case .subscription: return .wechatSubscription
                case .group, .direct: return .wechatGroup
                }
            }
            if let msgID = sourceMessageID {
                if msgID.contains("@chatroom") { return .wechatGroup }
                if msgID.contains("gh_") { return .wechatSubscription }
            }
            if text.contains("【微信订阅号") || text.contains("【微信公众号") {
                return .wechatSubscription
            }
            if text.contains("【微信群") {
                return .wechatGroup
            }
            return .wechatGroup
        }
    }
}
