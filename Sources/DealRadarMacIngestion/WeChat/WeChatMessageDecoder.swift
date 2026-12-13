import DealRadarCore
import Foundation

/// Decodes raw WeChat 4.x `Msg_<md5>` rows (Zstd decompression, group `wxid:\n` prefix stripping,
/// Protobuf image MD5 extraction, App card XML, Quote XML, Merged-Forward XML, and Subscription `<mmreader>` multi-article XML).
public enum WeChatMessageDecoder {
    public static let msgTypeText: UInt32 = 1
    public static let msgTypeImage: UInt32 = 3
    public static let msgTypeVoice: UInt32 = 34
    public static let msgTypeVideo: UInt32 = 43
    public static let msgTypeEmoji: UInt32 = 47
    public static let msgTypeLocation: UInt32 = 48
    public static let msgTypeApp: UInt32 = 49
    public static let msgTypeSystem: UInt32 = 10000
    public static let msgTypeRevoke: UInt32 = 10002

    /// Decompresses a WeChat `TEXT`/`BLOB` column (`WCDB_CT == 4` or Zstd magic `28 B5 2F FD`) into UTF-8 text.
    public static func decodeContentString(_ rawData: Data?, wcdbCT: Int64? = nil) -> String {
        guard let rawData, !rawData.isEmpty else { return "" }
        let shouldDecompress = (wcdbCT == 4) || WeChatZstd.isZstdCompressed(rawData)
        if shouldDecompress, let decompressed = WeChatZstd.decompress(rawData) {
            return String(decoding: decompressed, as: UTF8.self)
        }
        return String(decoding: rawData, as: UTF8.self)
    }

    /// Splits a group chat message prefixed with `<sender_wxid>:\n<body...>`.
    public static func stripGroupSenderPrefix(
        from text: String,
        talker: String,
        fallbackSender: String
    ) -> (sender: String, body: String) {
        guard talker.hasSuffix("@chatroom"),
              let range = text.range(of: ":\n") else {
            return (fallbackSender, text)
        }
        let prefix = String(text[..<range.lowerBound])
        // Guard against XML or multi-line prose falsely matching `:\n`.
        if !prefix.isEmpty && prefix.count <= 64 && !prefix.contains(" ") && !prefix.contains("<") && !prefix.contains("\n") {
            let body = String(text[range.upperBound...])
            return (prefix, body)
        }
        return (fallbackSender, text)
    }

    /// Extracts the 32-char lowercase image MD5 from `packed_info_data` Protobuf (`PackedInfoProto` Field 3 -> Field 4),
    /// with a fallback scanning XML `<img md5="...">` when present.
    public static func extractImageMD5(packedInfoData: Data?, rawXML: String = "") -> String? {
        if let packedInfoData, !packedInfoData.isEmpty {
            if let field3 = readProtobufLengthDelimitedField(in: packedInfoData, targetFieldNumber: 3),
               let field4 = readProtobufLengthDelimitedField(in: field3, targetFieldNumber: 4),
               let md5 = String(data: field4, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               md5.count == 32, md5.allSatisfy(\.isHexDigit) {
                return md5
            }
            // Heuristic marker fallback (`\x12\x22\x0a\x20` + 32 hex bytes) used by `message_resource.db`.
            let marker: [UInt8] = [0x12, 0x22, 0x0A, 0x20]
            if let range = packedInfoData.range(of: Data(marker)),
               packedInfoData.distance(from: range.upperBound, to: packedInfoData.endIndex) >= 32 {
                let slice = packedInfoData[range.upperBound..<packedInfoData.index(range.upperBound, offsetBy: 32)]
                if let md5 = String(data: slice, encoding: .utf8)?.lowercased(),
                   md5.count == 32, md5.allSatisfy(\.isHexDigit) {
                    return md5
                }
            }
        }
        if !rawXML.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"\bmd5\s*=\s*["']([0-9a-fA-F]{32})["']"#),
           let m = regex.firstMatch(in: rawXML, range: NSRange(rawXML.startIndex..<rawXML.endIndex, in: rawXML)),
           let r = Range(m.range(at: 1), in: rawXML) {
            return String(rawXML[r]).lowercased()
        }
        return nil
    }

    /// Decodes a single raw database row into 0, 1, or N logical `WeChatDecodedMessage` items.
    /// Subscription multi-article pushes (`<mmreader><category><item>`) expand into 1 item per article
    /// so every headline and secondary bank/airline promo article is evaluated independently.
    public static func decodeRow(
        talker: String,
        talkerDisplayName: String,
        talkerCategory: WeChatChatCategory,
        sortSeq: Int64,
        serverID: Int64,
        localType: Int64,
        senderFromName2Id: String,
        createTimeUnix: Int64,
        messageContentData: Data?,
        compressContentData: Data?,
        wcdbCT: Int64?,
        packedInfoData: Data?,
        resolveSenderDisplayName: (String) -> String = { $0 }
    ) -> [WeChatDecodedMessage] {
        let uLocal = UInt64(bitPattern: localType)
        let msgType = UInt32(uLocal & 0xFFFF_FFFF)
        let subType = UInt32((uLocal >> 32) & 0xFFFF_FFFF)

        // Skip non-deal noise types early (voice, video, stickers, location, system revokes).
        guard msgType == msgTypeText || msgType == msgTypeImage || msgType == msgTypeApp else {
            return []
        }

        let createTime = Date(timeIntervalSince1970: TimeInterval(createTimeUnix))
        let rawContent = decodeContentString(messageContentData, wcdbCT: wcdbCT)
        let (senderUsername, strippedBody) = stripGroupSenderPrefix(
            from: rawContent,
            talker: talker,
            fallbackSender: senderFromName2Id
        )
        let senderDisplay = senderUsername.isEmpty ? talkerDisplayName : resolveSenderDisplayName(senderUsername)
        let stableServerKey = serverID > 0 ? String(serverID) : "seq_\(sortSeq)"
        let baseMessageID = "wx:\(talker):\(stableServerKey)"

        if msgType == msgTypeText {
            let trimmed = strippedBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            return [
                WeChatDecodedMessage(
                    sourceMessageID: baseMessageID,
                    talker: talker,
                    talkerDisplayName: talkerDisplayName,
                    talkerCategory: talkerCategory,
                    senderUsername: senderUsername,
                    senderDisplayName: senderDisplay,
                    sortSeq: sortSeq,
                    serverID: serverID,
                    createTime: createTime,
                    msgType: msgType,
                    subType: subType,
                    textContent: trimmed
                )
            ]
        }

        if msgType == msgTypeImage {
            let md5 = extractImageMD5(packedInfoData: packedInfoData, rawXML: strippedBody)
            guard md5 != nil else { return [] }
            return [
                WeChatDecodedMessage(
                    sourceMessageID: baseMessageID,
                    talker: talker,
                    talkerDisplayName: talkerDisplayName,
                    talkerCategory: talkerCategory,
                    senderUsername: senderUsername,
                    senderDisplayName: senderDisplay,
                    sortSeq: sortSeq,
                    serverID: serverID,
                    createTime: createTime,
                    msgType: msgType,
                    subType: subType,
                    imageMD5: md5
                )
            ]
        }

        // msgType == 49 (App / Card / Mini-Program / Quote / Merged Forward / Subscription Multi-Article)
        // Prefer `compress_content` XML when present (never stripped of group prefix).
        let xmlPayload: String = {
            if let compressContentData, !compressContentData.isEmpty {
                let decoded = decodeContentString(compressContentData, wcdbCT: nil)
                if !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return decoded
                }
            }
            return strippedBody
        }()
        guard !xmlPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        // Skip pat (62), transfers (2000), red envelopes (2001/2003), and pure file/audio shares that aren't promo cards.
        if subType == 62 || subType == 2000 || subType == 2001 || subType == 2003 || subType == 3 || subType == 8 {
            return []
        }

        // 1. Subscription / Official Account multi-article push (`<mmreader><category><item>...`).
        let mmArticles = extractMMReaderArticles(from: xmlPayload)
        if !mmArticles.isEmpty {
            let publisherBlock = extractRawTag("publisher", in: xmlPayload) ?? ""
            let publisher = extractTag("name", in: publisherBlock)
                ?? extractTag("sourcedisplayname", in: xmlPayload)
                ?? talkerDisplayName
            return mmArticles.enumerated().map { idx, article in
                WeChatDecodedMessage(
                    sourceMessageID: mmArticles.count == 1 ? baseMessageID : "\(baseMessageID):item_\(idx)",
                    talker: talker,
                    talkerDisplayName: talkerDisplayName,
                    talkerCategory: .subscription,
                    senderUsername: senderUsername,
                    senderDisplayName: publisher,
                    sortSeq: sortSeq,
                    serverID: serverID,
                    createTime: createTime,
                    msgType: msgType,
                    subType: subType,
                    title: article.title,
                    summary: article.digest,
                    cardURL: article.url,
                    sourceAppName: publisher
                )
            }
        }

        // 2. Quote / reply (`subType == 57`): combine reply text + quoted message/card context.
        // Use `extractRawTag` on `<refermsg>` so escaped inner `<content>` is NOT prematurely unescaped before tag slicing.
        if subType == 57 {
            let replyText = extractTag("title", in: xmlPayload) ?? ""
            let referBlock = extractRawTag("refermsg", in: xmlPayload) ?? ""
            let referDisplay = extractTag("displayname", in: referBlock) ?? ""
            let referRawContent = extractTag("content", in: referBlock) ?? ""
            let referSummary: String = {
                if referRawContent.contains("<appmsg") {
                    let t = extractTag("title", in: referRawContent) ?? ""
                    let d = extractTag("des", in: referRawContent) ?? ""
                    let u = extractTag("url", in: referRawContent) ?? ""
                    return [t, d, u].filter { !$0.isEmpty }.joined(separator: " ")
                }
                if referRawContent.contains("<img") { return "[图片]" }
                return referRawContent.trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            let combinedQuote = referDisplay.isEmpty ? referSummary : "\(referDisplay)：\(referSummary)"
            guard !replyText.isEmpty || !referSummary.isEmpty else { return [] }
            let referURL = referRawContent.contains("<appmsg") ? extractTag("url", in: referRawContent) : nil
            return [
                WeChatDecodedMessage(
                    sourceMessageID: baseMessageID,
                    talker: talker,
                    talkerDisplayName: talkerDisplayName,
                    talkerCategory: talkerCategory,
                    senderUsername: senderUsername,
                    senderDisplayName: senderDisplay,
                    sortSeq: sortSeq,
                    serverID: serverID,
                    createTime: createTime,
                    msgType: msgType,
                    subType: subType,
                    textContent: replyText,
                    cardURL: referURL,
                    quotedSummary: combinedQuote.isEmpty ? nil : combinedQuote
                )
            ]
        }

        // 3. Merged forward (`subType == 19`): extract title, summary, and nested record items.
        if subType == 19 {
            let title = extractTag("title", in: xmlPayload) ?? ""
            let des = extractTag("des", in: xmlPayload) ?? ""
            let recordXML = extractTag("recorditem", in: xmlPayload) ?? ""
            let nestedDescriptions = extractAllTags("datadesc", in: recordXML)
                .filter { !$0.isEmpty }
                .prefix(8)
                .joined(separator: "\n")
            let nestedLinks = extractAllTags("link", in: recordXML)
                .first(where: { $0.hasPrefix("http") })
            guard !title.isEmpty || !des.isEmpty || !nestedDescriptions.isEmpty else { return [] }
            return [
                WeChatDecodedMessage(
                    sourceMessageID: baseMessageID,
                    talker: talker,
                    talkerDisplayName: talkerDisplayName,
                    talkerCategory: talkerCategory,
                    senderUsername: senderUsername,
                    senderDisplayName: senderDisplay,
                    sortSeq: sortSeq,
                    serverID: serverID,
                    createTime: createTime,
                    msgType: msgType,
                    subType: subType,
                    title: title,
                    summary: des,
                    textContent: nestedDescriptions,
                    cardURL: nestedLinks
                )
            ]
        }

        // 4. Standard Link / Mini-Program / Channel / Generic Card (`subType` 4, 5, 7, 33, 36, 51, 92, etc.).
        let title = extractTag("title", in: xmlPayload) ?? ""
        let des = extractTag("des", in: xmlPayload) ?? ""
        let url = extractTag("url", in: xmlPayload)
        let weappBlock = extractRawTag("weappinfo", in: xmlPayload)
        let sourceApp = extractTag("sourcedisplayname", in: xmlPayload)
            ?? (weappBlock.flatMap { extractTag("sourcedisplayname", in: $0) })
            ?? (weappBlock.flatMap { extractRawTag("weappiconurl", in: $0) == nil ? nil : extractTag("username", in: $0) })

        guard !title.isEmpty || !des.isEmpty || (url != nil && !(url?.isEmpty ?? true)) else {
            return []
        }

        return [
            WeChatDecodedMessage(
                sourceMessageID: baseMessageID,
                talker: talker,
                talkerDisplayName: talkerDisplayName,
                talkerCategory: talkerCategory,
                senderUsername: senderUsername,
                senderDisplayName: senderDisplay,
                sortSeq: sortSeq,
                serverID: serverID,
                createTime: createTime,
                msgType: msgType,
                subType: subType,
                title: title,
                summary: des,
                cardURL: (url?.isEmpty == false) ? url : nil,
                sourceAppName: sourceApp
            )
        ]
    }

    // MARK: - XML Helpers (CDATA + Entity Unescape + `<mmreader>` Multi-Article Extraction)

    public struct MMReaderArticle: Equatable, Sendable {
        public let title: String
        public let digest: String
        public let url: String?
    }

    public static func extractMMReaderArticles(from xml: String) -> [MMReaderArticle] {
        guard let mmreader = extractRawTag("mmreader", in: xml) else { return [] }
        let scope = extractRawTag("category", in: mmreader) ?? mmreader
        let items = extractAllRawTags("item", in: scope)
        var articles: [MMReaderArticle] = []
        for item in items {
            let title = extractTag("title", in: item) ?? ""
            let digest = extractTag("digest", in: item) ?? extractTag("summary", in: item) ?? ""
            let url = extractTag("url", in: item)
            guard !title.isEmpty || !digest.isEmpty else { continue }
            articles.append(MMReaderArticle(title: title, digest: digest, url: (url?.isEmpty == false) ? url : nil))
        }
        return articles
    }

    /// Extracts raw inner XML of a structural container tag, supporting XML attributes (e.g. `<category type="20">`)
    /// and treating self-closing empty tags (e.g. `<title/>`) as nil rather than matching a later nested tag.
    public static func extractRawTag(_ tag: String, in xml: String) -> String? {
        let pattern = "<\(NSRegularExpression.escapedPattern(for: tag))(?:\\s[^>]*)?(/?)>"
        guard let openRegex = try? NSRegularExpression(pattern: pattern),
              let openMatch = openRegex.firstMatch(in: xml, range: NSRange(xml.startIndex..<xml.endIndex, in: xml)),
              let fullOpenRange = Range(openMatch.range, in: xml) else {
            return nil
        }
        // Self-closing tag like `<title/>` -> explicitly empty!
        if let slashRange = Range(openMatch.range(at: 1), in: xml), !xml[slashRange].isEmpty {
            return nil
        }
        let closeToken = "</\(tag)>"
        guard let endRange = xml.range(of: closeToken, range: fullOpenRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let raw = String(xml[fullOpenRange.upperBound..<endRange.lowerBound])
        return raw.isEmpty ? nil : raw
    }

    /// Extracts all raw inner XML blocks for a repeated structural container tag (e.g. `<item>`).
    public static func extractAllRawTags(_ tag: String, in xml: String) -> [String] {
        let pattern = "<\(NSRegularExpression.escapedPattern(for: tag))(?:\\s[^>]*)?(/?)>"
        guard let openRegex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let closeToken = "</\(tag)>"
        var results: [String] = []
        var cursor = xml.startIndex
        while cursor < xml.endIndex {
            let nsSearch = NSRange(cursor..<xml.endIndex, in: xml)
            guard let openMatch = openRegex.firstMatch(in: xml, range: nsSearch),
                  let fullOpenRange = Range(openMatch.range, in: xml) else {
                break
            }
            if let slashRange = Range(openMatch.range(at: 1), in: xml), !xml[slashRange].isEmpty {
                cursor = fullOpenRange.upperBound
                continue
            }
            guard let endRange = xml.range(of: closeToken, range: fullOpenRange.upperBound..<xml.endIndex) else {
                break
            }
            let raw = String(xml[fullOpenRange.upperBound..<endRange.lowerBound])
            if !raw.isEmpty {
                results.append(raw)
            }
            cursor = endRange.upperBound
        }
        return results
    }

    public static func extractTag(_ tag: String, in xml: String) -> String? {
        guard let raw = extractRawTag(tag, in: xml) else { return nil }
        let cleaned = unescapeXML(stripCDATA(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.lowercased() == "null" { return nil }
        return cleaned
    }

    public static func extractAllTags(_ tag: String, in xml: String) -> [String] {
        extractAllRawTags(tag, in: xml).compactMap { raw in
            let cleaned = unescapeXML(stripCDATA(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
            return (!cleaned.isEmpty && cleaned.lowercased() != "null") ? cleaned : nil
        }
    }

    private static func stripCDATA(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<![CDATA[") && trimmed.hasSuffix("]]>") {
            return String(trimmed.dropFirst(9).dropLast(3))
        }
        return raw
    }

    private static func unescapeXML(_ raw: String) -> String {
        var result = raw
        // Decode numeric entities (`&#39;`, `&#x26;`, `&#10;`) before named entities.
        if result.contains("&#"),
           let numRegex = try? NSRegularExpression(pattern: #"&#(x[0-9A-Fa-f]+|\d+);"#) {
            let matches = numRegex.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let fullR = Range(match.range, in: result),
                      let valR = Range(match.range(at: 1), in: result) else { continue }
                let token = String(result[valR])
                let scalarVal: UInt32? = token.hasPrefix("x") || token.hasPrefix("X")
                    ? UInt32(token.dropFirst(), radix: 16)
                    : UInt32(token, radix: 10)
                if let scalarVal, let scalar = UnicodeScalar(scalarVal) {
                    result.replaceSubrange(fullR, with: String(Character(scalar)))
                }
            }
        }
        // Replace `&amp;` LAST so double-escaped `&amp;lt;` becomes `&lt;` instead of `<`.
        return result
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Minimal Protobuf Wire Reader (for `packed_info_data` Image MD5)

    private static func readProtobufLengthDelimitedField(in data: Data, targetFieldNumber: Int) -> Data? {
        var idx = data.startIndex
        while idx < data.endIndex {
            guard let (tag, nextIdx) = readVarint(in: data, from: idx) else { return nil }
            idx = nextIdx
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x7)
            switch wireType {
            case 0: // varint
                guard let (_, afterVarint) = readVarint(in: data, from: idx) else { return nil }
                idx = afterVarint
            case 1: // 64-bit
                guard data.distance(from: idx, to: data.endIndex) >= 8 else { return nil }
                idx = data.index(idx, offsetBy: 8)
            case 2: // length-delimited
                guard let (len, afterLen) = readVarint(in: data, from: idx) else { return nil }
                let count = Int(len)
                guard count >= 0, data.distance(from: afterLen, to: data.endIndex) >= count else { return nil }
                let end = data.index(afterLen, offsetBy: count)
                if fieldNumber == targetFieldNumber {
                    return data.subdata(in: afterLen..<end)
                }
                idx = end
            case 5: // 32-bit
                guard data.distance(from: idx, to: data.endIndex) >= 4 else { return nil }
                idx = data.index(idx, offsetBy: 4)
            default:
                return nil
            }
        }
        return nil
    }

    private static func readVarint(in data: Data, from start: Data.Index) -> (UInt64, Data.Index)? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var idx = start
        while idx < data.endIndex && shift < 64 {
            let byte = data[idx]
            idx = data.index(after: idx)
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return (result, idx)
            }
            shift += 7
        }
        return nil
    }
}
