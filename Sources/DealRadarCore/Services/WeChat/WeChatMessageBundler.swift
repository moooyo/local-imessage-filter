import Foundation

/// A coherent conversational unit formed by grouping consecutive WeChat messages from the same sender
/// in a group/direct chat (e.g., promo text + follow-up screenshot/QR code + participation path note).
/// Subscription/official account articles always stay 1-per-bundle.
public struct WeChatMessageBundle: Identifiable, Hashable, Sendable {
    public var id: String { primaryMessageID }
    public let primaryMessageID: String
    public let allSourceMessageIDs: [String]
    public let talker: String
    public let talkerDisplayName: String
    public let talkerCategory: WeChatChatCategory
    public let senderUsername: String
    public let senderDisplayName: String
    public let messages: [WeChatDecodedMessage]
    public let createTime: Date
    public let maxSortSeq: Int64
    public let maxCreateTime: Int64
    public let maxServerID: Int64

    public init(messages: [WeChatDecodedMessage]) {
        precondition(!messages.isEmpty, "WeChatMessageBundle requires at least one message")
        let ordered = messages.sorted { lhs, rhs in
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        let first = ordered[0]
        self.messages = ordered
        self.primaryMessageID = first.sourceMessageID
        self.allSourceMessageIDs = ordered.map(\.sourceMessageID)
        self.talker = first.talker
        self.talkerDisplayName = first.talkerDisplayName
        self.talkerCategory = first.talkerCategory
        self.senderUsername = first.senderUsername
        self.senderDisplayName = first.senderDisplayName
        self.createTime = first.createTime
        self.maxSortSeq = ordered.map(\.sortSeq).max() ?? first.sortSeq
        self.maxCreateTime = ordered.map { Int64($0.createTime.timeIntervalSince1970) }.max()
            ?? Int64(first.createTime.timeIntervalSince1970)
        self.maxServerID = ordered.map(\.serverID).max() ?? first.serverID
    }

    public var imageMessages: [WeChatDecodedMessage] {
        messages.filter { $0.imageMD5 != nil || $0.decodedImagePath != nil }
    }

    public var hasImages: Bool {
        !imageMessages.isEmpty
    }

    public var hasAnalyzableContent: Bool {
        messages.contains(where: \.hasAnalyzableContent)
    }

    /// Combined chronological text formatted cleanly for DealRadar's AI analyzer.
    public var formattedForAI: String {
        if messages.count == 1 {
            return messages[0].formattedForAI
        }
        var lines: [String] = []
        let sourceTag: String = switch talkerCategory {
        case .subscription: "【微信订阅号：\(talkerDisplayName)】"
        case .group: "【微信群：\(talkerDisplayName)】"
        case .direct: "【微信：\(talkerDisplayName)】"
        }
        let senderHint = (!senderDisplayName.isEmpty && senderDisplayName != talkerDisplayName)
            ? "（同发送者连续消息：\(senderDisplayName)，共 \(messages.count) 条）"
            : "（连续消息共 \(messages.count) 条）"
        lines.append("\(sourceTag)\(senderHint)")

        for (idx, msg) in messages.enumerated() {
            var segParts: [String] = []
            if let app = msg.sourceAppName, !app.isEmpty, app != talkerDisplayName {
                segParts.append("来源：\(app)")
            }
            if !msg.title.isEmpty {
                segParts.append("标题：\(msg.title)")
            }
            if !msg.summary.isEmpty && msg.summary != msg.title {
                segParts.append("摘要：\(msg.summary)")
            }
            if !msg.textContent.isEmpty && msg.textContent != msg.title && msg.textContent != msg.summary {
                segParts.append(msg.textContent)
            }
            if let quoted = msg.quotedSummary, !quoted.isEmpty {
                segParts.append("引用内容：\(quoted)")
            }
            if let url = msg.cardURL, !url.isEmpty {
                segParts.append("链接：\(url)")
            }
            if msg.imageMD5 != nil || msg.decodedImagePath != nil {
                segParts.append("[附图片]")
            }
            if !segParts.isEmpty {
                lines.append("[\(idx + 1)] " + segParts.joined(separator: " | "))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Talker-agnostic canonical payload across all constituent messages for Level-1 `contentHash` dedup.
    public var canonicalContentForHash: String {
        if messages.count == 1 {
            return messages[0].canonicalContentForHash
        }
        return messages
            .map(\.canonicalContentForHash)
            .filter { !$0.isEmpty }
            .joined(separator: "\n---\n")
    }
}

/// Groups consecutive WeChat messages from the same sender in group/direct chats into unified multimodal bundles
/// (e.g. promo description + follow-up screenshot/QR code + participation path), resilient against interleaved
/// chatter from other group members while keeping distinct rich URL cards and subscription articles separate.
public enum WeChatMessageBundler {
    public static let defaultMaxInterMessageGap: TimeInterval = 180
    public static let defaultMaxBundleSpan: TimeInterval = 300
    public static let defaultMaxMessagesPerBundle = 6
    public static let defaultMaxImagesPerBundle = 4

    public static func bundle(
        _ messages: [WeChatDecodedMessage],
        maxInterMessageGap: TimeInterval = defaultMaxInterMessageGap,
        maxBundleSpan: TimeInterval = defaultMaxBundleSpan,
        maxMessagesPerBundle: Int = defaultMaxMessagesPerBundle,
        maxImagesPerBundle: Int = defaultMaxImagesPerBundle
    ) -> [WeChatMessageBundle] {
        guard !messages.isEmpty else { return [] }

        let sorted = messages.sorted { lhs, rhs in
            if lhs.talker != rhs.talker { return lhs.talker < rhs.talker }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }

        var finishedBundles: [WeChatMessageBundle] = []
        // Open in-progress bundle per `(talker, senderKey)` so interleaved messages from OTHER group members
        // never break the same sender's text -> screenshot -> path sequence!
        var openByKey: [String: [WeChatDecodedMessage]] = [:]

        func flushKey(_ key: String) {
            if let list = openByKey.removeValue(forKey: key), !list.isEmpty {
                finishedBundles.append(WeChatMessageBundle(messages: list))
            }
        }

        for msg in sorted {
            // Subscription/official account articles are self-contained pushes — never bundle across articles.
            if msg.talkerCategory == .subscription {
                finishedBundles.append(WeChatMessageBundle(messages: [msg]))
                continue
            }

            let senderKey = msg.senderUsername.isEmpty ? "__unknown__" : msg.senderUsername
            let key = "\(msg.talker)::\(senderKey)"

            guard var current = openByKey[key], let first = current.first, let last = current.last else {
                openByKey[key] = [msg]
                continue
            }

            let interGap = abs(msg.createTime.timeIntervalSince(last.createTime))
            let totalSpan = abs(msg.createTime.timeIntervalSince(first.createTime))
            let currentImageCount = current.filter { $0.imageMD5 != nil || $0.decodedImagePath != nil }.count
            let nextHasImage = (msg.imageMD5 != nil || msg.decodedImagePath != nil)

            let distinctRichCardConflict: Bool = {
                guard let newURL = normalizedCardURL(msg.cardURL) else { return false }
                let existingURLs = Set(current.compactMap { normalizedCardURL($0.cardURL) })
                return !existingURLs.isEmpty && !existingURLs.contains(newURL)
            }()

            let canMerge = interGap <= maxInterMessageGap
                && totalSpan <= maxBundleSpan
                && current.count < maxMessagesPerBundle
                && (!nextHasImage || currentImageCount < maxImagesPerBundle)
                && !distinctRichCardConflict

            if canMerge {
                current.append(msg)
                openByKey[key] = current
            } else {
                flushKey(key)
                openByKey[key] = [msg]
            }
        }

        for key in openByKey.keys.sorted() {
            flushKey(key)
        }

        return finishedBundles.sorted { lhs, rhs in
            if lhs.talker == rhs.talker && lhs.maxSortSeq != rhs.maxSortSeq {
                return lhs.maxSortSeq < rhs.maxSortSeq
            }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.primaryMessageID < rhs.primaryMessageID
        }
    }

    private static func normalizedCardURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return DeduplicationService.canonicalLinkToken(trimmed)
    }

    // MARK: - On-Device 3B Bundling & Deterministic 2-Case Image Relevance Filter

    public enum ImageRelevanceKind: Equatable, Sendable {
        /// Image contains a readable QR code (may be an entry path paired with preceding sender messages).
        case qrCode
        /// Image OCR strongly indicates an activity/offer poster (not a personal payment/repayment receipt).
        case promoPoster
        /// Non-actionable meme, chat screenshot, or payment/repayment receipt — skip AI cleanly.
        case noise
    }

    private static let promoOCRKeywords: [String] = [
        "立减", "满减", "返现", "立减金", "消费券", "优惠券", "刷卡金", "抽奖",
        "里程", "积分", "活动期", "有效期", "达标", "领券", "福利", "专享",
        "好礼", "免费领", "回馈", "返利", "满", "减"
    ]

    private static let receiptOCRKeywords: [String] = [
        "交易详情", "账单详情", "支付成功", "付款成功", "还款成功",
        "转账成功", "交易单号", "商户单号", "当前状态", "收款方", "账单分期"
    ]

    /// Fast deterministic 2-case gate for WeChat group images:
    /// 1) Contains a QR code (`!qrPayloads.isEmpty`) -> `.qrCode`
    /// 2) OCR matches a real promo/activity poster (not a payment/repayment receipt) -> `.promoPoster`
    /// Everything else (memes, bill/repayment screenshots, random photos) -> `.noise`.
    public static func classifyImageRelevance(ocrText: String, qrPayloads: [String]) -> ImageRelevanceKind {
        if !qrPayloads.isEmpty {
            return .qrCode
        }
        let cleaned = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .noise }
        let strongPromoHits = promoOCRKeywords.dropLast(2).filter { cleaned.contains($0) }.count
        let isReceipt = receiptOCRKeywords.contains { cleaned.contains($0) }
        if strongPromoHits >= 2 && !(isReceipt && strongPromoHits < 4) {
            return .promoPoster
        }
        return .noise
    }

    /// Lightweight bundling tailored for 3B on-device Apple AI:
    /// keeps text messages 1-by-1 for crisp focus, and only attaches preceding 1-2 same-sender text messages
    /// within `maxInterMessageGap` onto image messages so QR-code entry images inherit their parent deal context.
    public static func bundleForOnDeviceAI(
        _ messages: [WeChatDecodedMessage],
        maxInterMessageGap: TimeInterval = defaultMaxInterMessageGap
    ) -> [WeChatMessageBundle] {
        guard !messages.isEmpty else { return [] }
        let sorted = messages.sorted { lhs, rhs in
            if lhs.talker != rhs.talker { return lhs.talker < rhs.talker }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        var recentTextBySender: [String: [WeChatDecodedMessage]] = [:]
        var bundles: [WeChatMessageBundle] = []
        for msg in sorted {
            let key = "\(msg.talker)::\(msg.senderUsername)"
            if msg.talkerCategory == .group && (msg.imageMD5 != nil || msg.decodedImagePath != nil) {
                let prior = (recentTextBySender[key] ?? []).filter {
                    let delta = msg.createTime.timeIntervalSince($0.createTime)
                    return delta >= 0 && delta <= maxInterMessageGap
                }.suffix(2)
                if prior.isEmpty {
                    bundles.append(WeChatMessageBundle(messages: [msg]))
                } else {
                    bundles.append(WeChatMessageBundle(messages: Array(prior) + [msg]))
                }
            } else {
                bundles.append(WeChatMessageBundle(messages: [msg]))
                if msg.imageMD5 == nil && msg.decodedImagePath == nil {
                    recentTextBySender[key, default: []].append(msg)
                    if (recentTextBySender[key]?.count ?? 0) > 4 {
                        recentTextBySender[key]?.removeFirst()
                    }
                }
            }
        }
        return bundles
    }
}
