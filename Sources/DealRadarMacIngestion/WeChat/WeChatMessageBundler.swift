import DealRadarCore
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
    /// Optional preceding same-sender text messages carried over from an earlier live poll tick
    /// (within 180s) so a follow-up bare QR image or structured card inherits its parent offer context
    /// without colliding `primaryMessageID` or `allSourceMessageIDs` with already-logged messages.
    public let contextMessages: [WeChatDecodedMessage]
    public let createTime: Date
    public let maxSortSeq: Int64
    public let maxCreateTime: Int64
    public let maxServerID: Int64

    public init(messages: [WeChatDecodedMessage], contextMessages: [WeChatDecodedMessage] = []) {
        precondition(!messages.isEmpty, "WeChatMessageBundle requires at least one message")
        let ordered = messages.sorted { lhs, rhs in
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        let orderedContext = contextMessages.sorted { lhs, rhs in
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        let first = ordered[0]
        self.messages = ordered
        self.contextMessages = orderedContext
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
        let allForDisplay = contextMessages + messages
        if allForDisplay.count == 1 {
            return allForDisplay[0].formattedForAI
        }
        var lines: [String] = []
        let sourceTag: String = switch talkerCategory {
        case .subscription: "【微信订阅号：\(talkerDisplayName)】"
        case .group: "【微信群：\(talkerDisplayName)】"
        case .direct: "【微信：\(talkerDisplayName)】"
        }
        let senderHint = (!senderDisplayName.isEmpty && senderDisplayName != talkerDisplayName)
            ? "（同发送者连续消息：\(senderDisplayName)，共 \(allForDisplay.count) 条）"
            : "（连续消息共 \(allForDisplay.count) 条）"
        lines.append("\(sourceTag)\(senderHint)")

        for (idx, msg) in allForDisplay.enumerated() {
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

    /// Canonical channel profile separating official subscription pushes from noisy group chats.
    public var channelProfile: ChannelProfile {
        switch talkerCategory {
        case .subscription: .wechatSubscription
        case .group, .direct: .wechatGroup
        }
    }

    /// Converts this WeChat bundle into a typed `NormalizedMessageDocument` preserving structured
    /// articles, forwarded link cards, and quoted group replies for zero-LLM multi-card splitting.
    public func toNormalizedDocument(analyzedImages: [AnalyzedPosterImage] = []) -> NormalizedMessageDocument {
        let header: String = switch talkerCategory {
        case .subscription: "【微信订阅号：\(talkerDisplayName)】"
        case .group: "【微信群：\(talkerDisplayName)】"
        case .direct: "【微信：\(talkerDisplayName)】"
        }

        let allMessages = contextMessages + messages
        var blocks: [DocumentBlock] = []
        blocks.reserveCapacity(allMessages.count)

        for msg in allMessages {
            let title = msg.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = msg.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = msg.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = msg.cardURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceApp = (msg.sourceAppName != talkerDisplayName) ? msg.sourceAppName : nil

            if let quoted = msg.quotedSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !quoted.isEmpty {
                let reply = !text.isEmpty ? text : title
                blocks.append(.wechatGroupQuote(quoted: quoted, reply: reply))
            } else if msg.msgType == 49 && (!title.isEmpty || (url?.isEmpty == false)) {
                if talkerCategory == .subscription {
                    blocks.append(.wechatArticle(title: title, summary: summary, url: url, sourceApp: sourceApp))
                } else {
                    blocks.append(.wechatLinkCard(title: title, summary: summary, url: url, sourceApp: sourceApp))
                }
            } else if !text.isEmpty || !title.isEmpty || !summary.isEmpty {
                let body = [title, summary, text]
                    .filter { !$0.isEmpty }
                    .reduce(into: [String]()) { acc, item in
                        if !acc.contains(item) { acc.append(item) }
                    }
                    .joined(separator: "\n")
                if !body.isEmpty {
                    blocks.append(.plainText(body: body))
                }
            }
        }

        return NormalizedMessageDocument(
            channelHeader: header,
            sender: talkerDisplayName,
            receivedAt: createTime,
            sourceKind: .wechat,
            channelProfile: channelProfile,
            sourceMessageID: primaryMessageID,
            blocks: blocks,
            analyzedImages: analyzedImages
        )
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

    public static func senderContextKey(talker: String, senderUsername: String) -> String {
        let senderKey = senderUsername.isEmpty ? "__unknown__" : senderUsername
        return "\(talker)::\(senderKey)"
    }

    public static func isPureGroupTextMessage(_ msg: WeChatDecodedMessage) -> Bool {
        msg.talkerCategory == .group
            && msg.imageMD5 == nil
            && msg.decodedImagePath == nil
            && (msg.cardURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && !msg.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isGroupImageOrStructuredCard(_ msg: WeChatDecodedMessage) -> Bool {
        guard msg.talkerCategory == .group else { return false }
        let hasImage = (msg.imageMD5 != nil || msg.decodedImagePath != nil)
        let hasCardURL = !(msg.cardURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasImage || hasCardURL
    }

    /// Updates a bounded cross-poll sender context memory (TTL `maxAgeSeconds`, max 2 texts/sender, max 200 senders)
    /// with pure text messages from the latest poll tick so follow-up QR codes or rich cards arriving in a later tick
    /// still inherit their parent offer description.
    public static func updatePriorTextMemory(
        _ memory: inout [String: [WeChatDecodedMessage]],
        with newMessages: [WeChatDecodedMessage],
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = defaultMaxInterMessageGap
    ) {
        for msg in newMessages where isPureGroupTextMessage(msg) {
            let key = senderContextKey(talker: msg.talker, senderUsername: msg.senderUsername)
            var list = memory[key] ?? []
            if !list.contains(where: { $0.sourceMessageID == msg.sourceMessageID }) {
                list.append(msg)
            }
            list = list
                .filter { now.timeIntervalSince($0.createTime) <= maxAgeSeconds }
                .sorted { lhs, rhs in
                    if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
                    return lhs.sortSeq < rhs.sortSeq
                }
            if list.count > 2 {
                list = Array(list.suffix(2))
            }
            memory[key] = list
        }

        // Prune expired senders and cap map size.
        for key in Array(memory.keys) {
            let kept = (memory[key] ?? []).filter { now.timeIntervalSince($0.createTime) <= maxAgeSeconds }
            if kept.isEmpty {
                memory.removeValue(forKey: key)
            } else {
                memory[key] = kept
            }
        }
        if memory.count > 200 {
            let oldestKeys = memory
                .sorted { ($0.value.last?.createTime ?? .distantPast) < ($1.value.last?.createTime ?? .distantPast) }
                .prefix(memory.count - 200)
                .map(\.key)
            for key in oldestKeys {
                memory.removeValue(forKey: key)
            }
        }
    }

    public static func bundle(
        _ messages: [WeChatDecodedMessage],
        priorTextBySender: [String: [WeChatDecodedMessage]] = [:],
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
            guard let list = openByKey.removeValue(forKey: key), !list.isEmpty else { return }
            let context: [WeChatDecodedMessage]
            if let first = list.first,
               isGroupImageOrStructuredCard(first),
               let prior = priorTextBySender[key], !prior.isEmpty {
                let inBundleIDs = Set(list.map(\.sourceMessageID))
                context = Array(
                    prior.filter {
                        !inBundleIDs.contains($0.sourceMessageID)
                            && first.createTime.timeIntervalSince($0.createTime) >= 0
                            && first.createTime.timeIntervalSince($0.createTime) <= maxInterMessageGap
                    }.suffix(2)
                )
            } else {
                context = []
            }
            finishedBundles.append(WeChatMessageBundle(messages: list, contextMessages: context))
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

    /// Returns true when WeChat group images should pass through the zero-LLM local Vision OCR/QR
    /// 2-case pre-filter before `AttachmentStore` ingestion and VLM inference.
    /// Enabled for on-device Apple AI, hybrid `routeImagesToLocalAI`, and local/LAN OpenAI-compatible
    /// servers (such as oMLX / vLLM) so memes and payment receipts never burn local GPU/VLM cycles or disk space.
    public static func shouldRunLocalGroupImagePreFilter(
        talkerCategory: WeChatChatCategory,
        settings: AppSettings
    ) -> Bool {
        guard talkerCategory == .group else { return false }
        if settings.aiEngineMode == .appleOnDevice || settings.cloudVisionStrategy == .routeImagesToLocalAI {
            return true
        }
        return settings.aiEngineMode == .cloudAPI && settings.isLocalOrLANEndpoint
    }

    /// Lightweight bundling tailored for 3B on-device Apple AI:
    /// - Keeps standalone text messages 1-by-1 for crisp focus.
    /// - Attaches preceding 1-2 same-sender text messages (within `maxInterMessageGap`, including cross-poll
    ///   `priorTextBySender`) onto BOTH image messages (QR/posters) AND WeChat structured link/mini-program cards.
    /// - Absorbs same-batch text messages once attached to a follow-up image/card so the text isn't extracted twice.
    public static func bundleForOnDeviceAI(
        _ messages: [WeChatDecodedMessage],
        priorTextBySender: [String: [WeChatDecodedMessage]] = [:],
        maxInterMessageGap: TimeInterval = defaultMaxInterMessageGap
    ) -> [WeChatMessageBundle] {
        guard !messages.isEmpty else { return [] }
        let sorted = messages.sorted { lhs, rhs in
            if lhs.talker != rhs.talker { return lhs.talker < rhs.talker }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        var recentBatchTextBySender: [String: [WeChatDecodedMessage]] = [:]
        var standaloneBundleIndexByMsgID: [String: Int] = [:]
        var absorbedStandaloneIndices = Set<Int>()
        var bundles: [WeChatMessageBundle] = []

        for msg in sorted {
            let key = senderContextKey(talker: msg.talker, senderUsername: msg.senderUsername)
            if isGroupImageOrStructuredCard(msg) {
                let batchPrior = Array(
                    (recentBatchTextBySender[key] ?? []).filter {
                        let delta = msg.createTime.timeIntervalSince($0.createTime)
                        return delta >= 0 && delta <= maxInterMessageGap
                    }.suffix(2)
                )
                let batchIDs = Set(batchPrior.map(\.sourceMessageID))
                let remainingContextSlots = max(0, 2 - batchPrior.count)
                let crossPollContext: [WeChatDecodedMessage] = remainingContextSlots > 0
                    ? Array(
                        (priorTextBySender[key] ?? []).filter {
                            let delta = msg.createTime.timeIntervalSince($0.createTime)
                            return !batchIDs.contains($0.sourceMessageID)
                                && $0.sourceMessageID != msg.sourceMessageID
                                && delta >= 0
                                && delta <= maxInterMessageGap
                        }.suffix(remainingContextSlots)
                    )
                    : []

                // Absorb standalone same-batch text bundles that are now part of this image/card bundle
                // so we emit 1 unified bundle (with both description + QR/card entry) instead of 2 competing extractions.
                for textMsg in batchPrior {
                    if let idx = standaloneBundleIndexByMsgID.removeValue(forKey: textMsg.sourceMessageID) {
                        absorbedStandaloneIndices.insert(idx)
                    }
                }
                recentBatchTextBySender[key]?.removeAll { batchIDs.contains($0.sourceMessageID) }

                bundles.append(WeChatMessageBundle(
                    messages: batchPrior + [msg],
                    contextMessages: crossPollContext
                ))
            } else {
                let newIndex = bundles.count
                bundles.append(WeChatMessageBundle(messages: [msg]))
                if isPureGroupTextMessage(msg) {
                    standaloneBundleIndexByMsgID[msg.sourceMessageID] = newIndex
                    recentBatchTextBySender[key, default: []].append(msg)
                    if (recentBatchTextBySender[key]?.count ?? 0) > 4 {
                        recentBatchTextBySender[key]?.removeFirst()
                    }
                }
            }
        }

        guard !absorbedStandaloneIndices.isEmpty else { return bundles }
        return bundles.enumerated().compactMap { idx, bundle in
            absorbedStandaloneIndices.contains(idx) ? nil : bundle
        }
    }
}
