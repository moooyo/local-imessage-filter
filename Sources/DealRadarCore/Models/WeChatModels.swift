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

/// Per-WeChat-installation decryption credentials keyed by `accountID` (the `xwechat_files/<account>` directory name,
/// whose 4-char hash suffix is unique per Mac installation so Mac A and Mac B never clobber each other's SQLCipher keys).
public struct WeChatAccountCredentials: Codable, Equatable, Sendable {
    public var dbKeyHex: String
    public var imageV2Key: String
    public var imageXorKeyHex: String
    public var updatedAt: Date

    public init(
        dbKeyHex: String = "",
        imageV2Key: String = "",
        imageXorKeyHex: String = "",
        updatedAt: Date = Date()
    ) {
        self.dbKeyHex = dbKeyHex
        self.imageV2Key = imageV2Key
        self.imageXorKeyHex = imageXorKeyHex
        self.updatedAt = CampaignProgressEvent.truncateToWholeSecond(updatedAt)
    }

    public var hasValidDBKey: Bool {
        let cleaned = dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count == 64 && cleaned.allSatisfy(\.isHexDigit)
    }
}

/// User-supplied WeChat decryption credentials and monitored target whitelist.
/// Stored locally in device-local Keychain (`ThisDeviceOnly`) AND end-to-end encrypted in the user's private
/// CloudKit zone (`encryptedValues["encryptedWeChatConfigJSON"]`) across macOS devices only.
public struct WeChatSyncConfig: Codable, Equatable, Sendable {
    public var accountID: String
    public var customDataDirectoryPath: String
    /// Active account's 64-character hex SQLCipher raw database key (32 raw bytes).
    public var dbKeyHex: String
    /// Active account's optional V2 image AES-128 key (16 ASCII chars or 32 hex chars).
    public var imageV2Key: String
    /// Active account's optional 2-character hex XOR key (1 byte).
    public var imageXorKeyHex: String
    /// Per-account credentials map so multiple Macs (distinct `xwechat_files/<account>` suffixes) coexist without clobbering.
    public var credentialsByAccountID: [String: WeChatAccountCredentials]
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
        credentialsByAccountID: [String: WeChatAccountCredentials] = [:],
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
        var creds = credentialsByAccountID
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAccount.isEmpty && creds[trimmedAccount] == nil && (!dbKeyHex.isEmpty || !imageV2Key.isEmpty || !imageXorKeyHex.isEmpty) {
            creds[trimmedAccount] = WeChatAccountCredentials(
                dbKeyHex: dbKeyHex,
                imageV2Key: imageV2Key,
                imageXorKeyHex: imageXorKeyHex,
                updatedAt: updatedAt
            )
        }
        self.credentialsByAccountID = creds
        self.monitoringEnabled = monitoringEnabled
        self.monitoredTargets = monitoredTargets
        self.updatedAt = CampaignProgressEvent.truncateToWholeSecond(updatedAt)
        self.hlcTimestamp = hlcTimestamp
    }

    /// Resolves credentials for a specific local `accountID`.
    /// When `targetAccountID` matches the active `accountID` (or `accountID` is empty), live top-level
    /// editor fields (`dbKeyHex`, `imageV2Key`, `imageXorKeyHex`) take precedence so in-flight edits
    /// (e.g. clicking "Test Key" before saving) are always tested directly.
    public func credentials(for targetAccountID: String? = nil) -> WeChatAccountCredentials {
        let activeKey = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedKey = (targetAccountID ?? activeKey).trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedKey.isEmpty && requestedKey != activeKey,
           let specific = credentialsByAccountID[requestedKey] {
            return specific
        }
        if !dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !imageV2Key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !imageXorKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return WeChatAccountCredentials(
                dbKeyHex: dbKeyHex,
                imageV2Key: imageV2Key,
                imageXorKeyHex: imageXorKeyHex,
                updatedAt: updatedAt
            )
        }
        if !requestedKey.isEmpty, let specific = credentialsByAccountID[requestedKey] {
            return specific
        }
        return WeChatAccountCredentials(
            dbKeyHex: dbKeyHex,
            imageV2Key: imageV2Key,
            imageXorKeyHex: imageXorKeyHex,
            updatedAt: updatedAt
        )
    }

    /// Synchronizes top-level key fields into `credentialsByAccountID[accountID]` before saving.
    public mutating func syncActiveCredentialsIntoMap(now: Date = Date()) {
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { return }
        credentialsByAccountID[trimmedAccount] = WeChatAccountCredentials(
            dbKeyHex: dbKeyHex,
            imageV2Key: imageV2Key,
            imageXorKeyHex: imageXorKeyHex,
            updatedAt: now
        )
    }

    /// Loads `credentialsByAccountID[newAccountID]` (if present) into top-level editor fields when switching accounts.
    public mutating func applyCredentialsForAccount(_ newAccountID: String) {
        accountID = newAccountID
        if let creds = credentialsByAccountID[newAccountID] {
            dbKeyHex = creds.dbKeyHex
            imageV2Key = creds.imageV2Key
            imageXorKeyHex = creds.imageXorKeyHex
        }
    }

    public var hasValidDBKey: Bool {
        let creds = credentials(for: accountID)
        if creds.hasValidDBKey { return true }
        let cleaned = dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count == 64 && cleaned.allSatisfy(\.isHexDigit)
    }

    public func hasValidDBKey(for targetAccountID: String) -> Bool {
        credentials(for: targetAccountID).hasValidDBKey
    }

    public var monitoredUsernames: Set<String> {
        Set(monitoredTargets.map(\.username))
    }

    /// Returns a copy with all secret key material scrubbed (safe for non-Keychain metadata storage).
    public func strippingSecrets() -> WeChatSyncConfig {
        var copy = self
        copy.dbKeyHex = ""
        copy.imageV2Key = ""
        copy.imageXorKeyHex = ""
        copy.credentialsByAccountID = [:]
        return copy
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

    /// Formats the decoded message cleanly for DealRadar's AI analyzer (includes source context).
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

    /// Talker-agnostic canonical payload used for Level-1 `contentHash` deduplication so identical
    /// posters, cards, or promotional messages forwarded across multiple groups hash identically.
    public var canonicalContentForHash: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if !summary.isEmpty && summary != title { parts.append(summary) }
        if !textContent.isEmpty && textContent != title && textContent != summary { parts.append(textContent) }
        if let quoted = quotedSummary, !quoted.isEmpty { parts.append(quoted) }
        if let url = cardURL, !url.isEmpty { parts.append(url) }
        return parts.joined(separator: "\n")
    }

    public var hasAnalyzableContent: Bool {
        if decodedImagePath != nil || imageMD5 != nil { return true }
        let meaningful = [title, summary, textContent, cardURL ?? ""]
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !meaningful.isEmpty
    }
}
