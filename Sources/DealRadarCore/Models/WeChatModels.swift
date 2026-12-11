import Foundation

public enum WeChatChatCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case group = "group"
    case subscription = "subscription"
    case direct = "direct"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .group: "微信群"
        case .subscription: "订阅号 / 服务号"
        case .direct: "联系人"
        }
    }

    public var symbolName: String {
        switch self {
        case .group: "person.3"
        case .subscription: "newspaper"
        case .direct: "person.circle"
        }
    }
}

/// User-selected WeChat group, official/subscription account, or contact to monitor for deals.
public struct WeChatMonitoredTarget: Identifiable, Codable, Hashable, Sendable {
    public var id: String { username }
    public var username: String
    public var displayName: String
    public var category: WeChatChatCategory

    public init(username: String, displayName: String, category: WeChatChatCategory) {
        self.username = username
        self.displayName = displayName
        self.category = category
    }
}

/// Session/contact row presented inside the macOS WeChat Group & Subscription Picker UI.
public struct WeChatSessionSummary: Identifiable, Hashable, Sendable {
    public var id: String { username }
    public var username: String
    public var displayName: String
    public var remark: String
    public var nickName: String
    public var alias: String
    public var category: WeChatChatCategory
    public var avatarURL: String?
    public var lastActivityAt: Date?
    public var lastSummary: String

    public init(
        username: String,
        displayName: String,
        remark: String = "",
        nickName: String = "",
        alias: String = "",
        category: WeChatChatCategory,
        avatarURL: String? = nil,
        lastActivityAt: Date? = nil,
        lastSummary: String = ""
    ) {
        self.username = username
        self.displayName = displayName
        self.remark = remark
        self.nickName = nickName
        self.alias = alias
        self.category = category
        self.avatarURL = avatarURL
        self.lastActivityAt = lastActivityAt
        self.lastSummary = lastSummary
    }
}

/// Discovered local macOS WeChat 4.x (`xwechat_files`) account folder.
public struct WeChatAccountCandidate: Identifiable, Hashable, Sendable {
    public var id: String
    public var baseWxid: String
    public var directoryURL: URL
    public var dbStorageURL: URL
    public var isMostRecent: Bool

    public init(
        id: String,
        baseWxid: String,
        directoryURL: URL,
        dbStorageURL: URL,
        isMostRecent: Bool = false
    ) {
        self.id = id
        self.baseWxid = baseWxid
        self.directoryURL = directoryURL
        self.dbStorageURL = dbStorageURL
        self.isMostRecent = isMostRecent
    }
}

/// User-supplied WeChat decryption credentials and monitored target whitelist.
/// Stored both locally in Keychain AND end-to-end encrypted in the user's private CloudKit zone
/// (`encryptedValues["encryptedWeChatConfigJSON"]`) so keys and selections survive reinstalls and sync across Macs.
public struct WeChatSyncConfig: Codable, Equatable, Sendable {
    public var accountID: String
    public var customDataDirectoryPath: String
    /// 64-character hex SQLCipher raw database key (32 raw bytes).
    public var dbKeyHex: String
    /// Optional V2 image AES-128 key: either 16 ASCII characters (e.g. MD5 prefix) or 32 hex characters.
    public var imageV2Key: String
    /// Optional 2-character hex XOR key (1 byte); leave empty for automatic thumbnail voting.
    public var imageXorKeyHex: String
    public var monitoringEnabled: Bool
    public var monitoredTargets: [WeChatMonitoredTarget]
    public var updatedAt: Date
    public var hlcTimestamp: String?

    public init(
        accountID: String = "",
        customDataDirectoryPath: String = "",
        dbKeyHex: String = "",
        imageV2Key: String = "",
        imageXorKeyHex: String = "",
        monitoringEnabled: Bool = false,
        monitoredTargets: [WeChatMonitoredTarget] = [],
        updatedAt: Date = Date(),
        hlcTimestamp: String? = nil
    ) {
        self.accountID = accountID
        self.customDataDirectoryPath = customDataDirectoryPath
        self.dbKeyHex = dbKeyHex
        self.imageV2Key = imageV2Key
        self.imageXorKeyHex = imageXorKeyHex
        self.monitoringEnabled = monitoringEnabled
        self.monitoredTargets = monitoredTargets
        self.updatedAt = CampaignProgressEvent.truncateToWholeSecond(updatedAt)
        self.hlcTimestamp = hlcTimestamp
    }

    public var hasValidDBKey: Bool {
        let cleaned = dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count == 64 && cleaned.allSatisfy(\.isHexDigit)
    }

    public var monitoredUsernames: Set<String> {
        Set(monitoredTargets.map(\.username))
    }
}

/// Persistent per-talker synchronization watermark stored in DealRadar's local GRDB database
/// to guarantee zero-gap incremental recovery across WeChat restarts and DealRadar restarts.
public struct WeChatSyncCursor: Codable, Hashable, Sendable {
    public var accountID: String
    public var talker: String
    public var lastSortSeq: Int64
    public var lastCreateTime: Int64
    public var lastServerID: Int64
    /// Floor Unix timestamp established when monitoring was first enabled on this talker,
    /// preventing 72-hour gap lookbacks from pulling pre-monitoring chat history into AI.
    public var baselineCreateTime: Int64
    public var updatedAt: Date

    public init(
        accountID: String,
        talker: String,
        lastSortSeq: Int64 = 0,
        lastCreateTime: Int64 = 0,
        lastServerID: Int64 = 0,
        baselineCreateTime: Int64 = 0,
        updatedAt: Date = Date()
    ) {
        self.accountID = accountID
        self.talker = talker
        self.lastSortSeq = lastSortSeq
        self.lastCreateTime = lastCreateTime
        self.lastServerID = lastServerID
        self.baselineCreateTime = baselineCreateTime
        self.updatedAt = updatedAt
    }
}

/// One logical decoded WeChat message (or one expanded `<mmreader>` article from a subscription push)
/// ready for DealRadar's AI triage, multimodal extraction, and cross-source deduplication pipeline.
public struct WeChatDecodedMessage: Identifiable, Hashable, Sendable {
    public var id: String { sourceMessageID }
    /// Deterministic idempotency key: `wx:<talker>:<serverID>` (or `wx:<talker>:<serverID>:item_<idx>` for multi-article pushes).
    public var sourceMessageID: String
    public var talker: String
    public var talkerDisplayName: String
    public var talkerCategory: WeChatChatCategory
    public var senderUsername: String
    public var senderDisplayName: String
    public var sortSeq: Int64
    public var serverID: Int64
    public var createTime: Date
    public var msgType: UInt32
    public var subType: UInt32
    public var title: String
    public var summary: String
    public var textContent: String
    public var cardURL: String?
    public var sourceAppName: String?
    public var imageMD5: String?
    public var quotedSummary: String?
    public var decodedImagePath: String?

    public init(
        sourceMessageID: String,
        talker: String,
        talkerDisplayName: String,
        talkerCategory: WeChatChatCategory,
        senderUsername: String = "",
        senderDisplayName: String = "",
        sortSeq: Int64,
        serverID: Int64,
        createTime: Date,
        msgType: UInt32,
        subType: UInt32 = 0,
        title: String = "",
        summary: String = "",
        textContent: String = "",
        cardURL: String? = nil,
        sourceAppName: String? = nil,
        imageMD5: String? = nil,
        quotedSummary: String? = nil,
        decodedImagePath: String? = nil
    ) {
        self.sourceMessageID = sourceMessageID
        self.talker = talker
        self.talkerDisplayName = talkerDisplayName
        self.talkerCategory = talkerCategory
        self.senderUsername = senderUsername
        self.senderDisplayName = senderDisplayName
        self.sortSeq = sortSeq
        self.serverID = serverID
        self.createTime = createTime
        self.msgType = msgType
        self.subType = subType
        self.title = title
        self.summary = summary
        self.textContent = textContent
        self.cardURL = cardURL
        self.sourceAppName = sourceAppName
        self.imageMD5 = imageMD5
        self.quotedSummary = quotedSummary
        self.decodedImagePath = decodedImagePath
    }

    /// Formats the decoded message cleanly for DealRadar's AI analyzer & deduplication pipeline.
    public var formattedForAI: String {
        var parts: [String] = []
        let sourceTag: String = switch talkerCategory {
        case .subscription: "【微信订阅号：\(talkerDisplayName)】"
        case .group: "【微信群：\(talkerDisplayName)】"
        case .direct: "【微信：\(talkerDisplayName)】"
        }
        parts.append(sourceTag)

        if let app = sourceAppName, !app.isEmpty, app != talkerDisplayName {
            parts.append("来源：\(app)")
        }
        if !title.isEmpty {
            parts.append("标题：\(title)")
        }
        if !summary.isEmpty && summary != title {
            parts.append("摘要：\(summary)")
        }
        if !textContent.isEmpty && textContent != title && textContent != summary {
            parts.append(textContent)
        }
        if let quoted = quotedSummary, !quoted.isEmpty {
            parts.append("引用内容：\(quoted)")
        }
        if let url = cardURL, !url.isEmpty {
            parts.append("链接：\(url)")
        }
        return parts.joined(separator: "\n")
    }

    public var hasAnalyzableContent: Bool {
        if decodedImagePath != nil { return true }
        let meaningful = [title, summary, textContent, cardURL ?? ""]
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !meaningful.isEmpty
    }
}
