import CryptoKit
import DealRadarCore
import Foundation
import GRDB
import SQLite3
import Testing

@Suite("DealRadar Phase 4A WeChat Local SQLCipher, WAL, Image & XML Decoder Tests")
struct DealRadarPhase4AWeChatDecoderTests {

    /// Configures a real SQLite database with 4096-byte pages and an 80-byte page reserve (matching SQLCipher 4).
    private func prepareSQLCipherLayoutSQLite(at url: URL, setup: (Database) throws -> Void) throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: url.path)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA page_size = 4096; PRAGMA journal_mode = DELETE;")
            var reserve: Int32 = Int32(WeChatSQLCipherDecryptor.reserveSize)
            _ = sqlite3_file_control(db.sqliteConnection, "main", SQLITE_FCNTL_RESERVE_BYTES, &reserve)
            try db.execute(sql: "VACUUM;")
        }
        try queue.write(setup)
        return queue
    }

    @Test("SQLCipher 4 page decryption, wrong-key HMAC rejection, and atomic WAL patching round-trip on a real SQLite DB")
    func testSQLCipherPageAndWALRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-sqlcipher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Build a real 4096-byte-page SQLite DB with 80-byte page reserve (exact SQLCipher 4 layout).
        let plainURL = dir.appendingPathComponent("plain.db")
        let queue = try prepareSQLCipherLayoutSQLite(at: plainURL) { db in
            try db.execute(sql: "CREATE TABLE items (id INTEGER PRIMARY KEY, body TEXT NOT NULL);")
            try db.execute(sql: "INSERT INTO items (id, body) VALUES (1, '招行12月刷卡达标返88元');")
        }

        // Encrypt every 4096-byte page using exact SQLCipher 4 layout (256k PBKDF2-HMAC-SHA512 + HMAC-SHA512 + AES-256-CBC).
        let rawKeyHex = String(repeating: "a1", count: 32)
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: rawKeyHex)
        let salt = Data((0..<16).map { UInt8($0 + 1) })
        let keys = try WeChatSQLCipherDecryptor.deriveKeys(rawKey: rawKey, salt: salt)

        let plainBytes = try Data(contentsOf: plainURL)
        #expect(plainBytes.count % 4096 == 0)
        let pageCount = plainBytes.count / 4096

        var encryptedDB = Data(capacity: plainBytes.count)
        for p in 0..<pageCount {
            let page = plainBytes.subdata(in: (p * 4096)..<((p + 1) * 4096))
            let iv = Data((0..<16).map { UInt8(($0 + p * 7) & 0xFF) })
            let encPage = try WeChatSQLCipherDecryptor.encryptPage(page, pageIndex: p, salt: salt, keys: keys, iv: iv)
            encryptedDB.append(encPage)
        }
        let encURL = dir.appendingPathComponent("encrypted.db")
        try encryptedDB.write(to: encURL)

        // Wrong key MUST fail HMAC verification cleanly.
        let wrongKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: String(repeating: "b2", count: 32))
        let badOutURL = dir.appendingPathComponent("bad.db")
        #expect(throws: WeChatDecryptError.hmacVerificationFailed(pageIndex: 0)) {
            _ = try WeChatSQLCipherDecryptor.decryptDatabaseFile(sourceURL: encURL, destinationURL: badOutURL, rawKey: wrongKey)
        }

        // Correct key decrypts cleanly into a readable SQLite DB.
        let decURL = dir.appendingPathComponent("decrypted.db")
        let readSalt = try WeChatSQLCipherDecryptor.decryptDatabaseFile(sourceURL: encURL, destinationURL: decURL, rawKey: rawKey)
        #expect(readSalt == salt)

        let decQueue = try DatabaseQueue(path: decURL.path)
        let body1 = try decQueue.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM items WHERE id = 1")
        }
        #expect(body1 == "招行12月刷卡达标返88元")

        // 2. Now mutate the plaintext DB to get updated pages, synthesize a SQLCipher WAL containing those frames,
        //    and verify atomic WAL patching updates `decURL` without full DB re-decrypt!
        try queue.write { db in
            try db.execute(sql: "INSERT INTO items (id, body) VALUES (2, '国航飞满4航段赠5000里程');")
        }
        let updatedPlainBytes = try Data(contentsOf: plainURL)
        let updatedPages = updatedPlainBytes.count / 4096

        let walSalt1: UInt32 = 0x11223344
        let walSalt2: UInt32 = 0x55667788
        var wal = Data()
        func appendBE(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { wal.append(contentsOf: $0) }
        }
        // 32-byte WAL header
        appendBE(0x377F_0682) // magic LE
        appendBE(3007000)     // format
        appendBE(4096)        // page size
        appendBE(0)           // checkpoint seq
        appendBE(walSalt1)
        appendBE(walSalt2)
        appendBE(0)           // cksum1
        appendBE(0)           // cksum2

        for p in 0..<updatedPages {
            let page = updatedPlainBytes.subdata(in: (p * 4096)..<((p + 1) * 4096))
            let iv = Data((0..<16).map { UInt8(($0 + p * 13 + 3) & 0xFF) })
            let encPage = try WeChatSQLCipherDecryptor.encryptPage(page, pageIndex: p, salt: salt, keys: keys, iv: iv)
            // 24-byte frame header
            appendBE(UInt32(p + 1)) // 1-indexed page number
            appendBE(p == updatedPages - 1 ? UInt32(updatedPages) : 0) // commitSize > 0 on last frame
            appendBE(walSalt1)
            appendBE(walSalt2)
            appendBE(0)
            appendBE(0)
            wal.append(encPage)
        }
        let walURL = dir.appendingPathComponent("encrypted.db-wal")
        try wal.write(to: walURL)

        let framesApplied = try WeChatSQLCipherDecryptor.patchWAL(
            walURL: walURL,
            intoDecryptedDB: decURL,
            dbSalt: salt,
            rawKey: rawKey
        )
        #expect(framesApplied == updatedPages)

        let patchedQueue = try DatabaseQueue(path: decURL.path)
        let body2 = try patchedQueue.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM items WHERE id = 2")
        }
        #expect(body2 == "国航飞满4航段赠5000里程")
    }

    @Test("WeChatImageDecoder decodes V2 AES-128-ECB+XOR .dat, legacy XOR .dat, and WXGF embedded PNG")
    func testWeChatImageDatAndWXGFDecoding() throws {
        // Synthetic valid-header JPEG payload (96 bytes ending with FF D9)
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        jpeg.append(Data(repeating: 0x42, count: 84))
        jpeg.append(contentsOf: [0xFF, 0xD9])

        // 1. V2 .dat with 16-char ASCII key & XOR tail
        let v2Key = try #require(WeChatImageDecoder.parseV2AESKey("0123456789abcdef"))
        let xorKey: UInt8 = 0x5A
        let v2Dat = try #require(WeChatImageDecoder.encodeTestV2Dat(plaintext: jpeg, aesKey: v2Key, xorKey: xorKey))
        let decodedV2 = try #require(WeChatImageDecoder.decodeDat(v2Dat, v2AESKey: v2Key, xorKey: xorKey))
        #expect(decodedV2.format == .jpg)
        #expect(decodedV2.data == jpeg)

        // 2. Legacy pure-XOR .dat
        let pureXor = Data(jpeg.map { $0 ^ 0x37 })
        let decodedXor = try #require(WeChatImageDecoder.decodeDat(pureXor))
        #expect(decodedXor.format == .jpg)
        #expect(decodedXor.data == jpeg)

        // 3. WXGF container wrapping an embedded PNG
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(Data(repeating: 0x11, count: 32))
        var wxgf = Data("wxgf".utf8)
        wxgf.append(Data(repeating: 0x00, count: 20))
        wxgf.append(png)
        let wxgfXor = Data(wxgf.map { $0 ^ 0x22 })
        let decodedWXGF = try #require(WeChatImageDecoder.decodeDat(wxgfXor))
        #expect(decodedWXGF.format == .png)
        #expect(decodedWXGF.data == png)
    }

    @Test("WeChatMessageDecoder expands subscription <mmreader> multi-article pushes, parses link/quote cards, and extracts protobuf image MD5")
    func testMessageCardSubscriptionAndProtobufDecoding() throws {
        // 1. Subscription multi-article XML (`<mmreader><category><item>` x 2)
        let subXML = """
        <msg>
          <appmsg>
            <mmreader>
              <publisher><name>招商银行信用卡</name></publisher>
              <category>
                <item>
                  <title><![CDATA[12月十元风暴回归！刷卡满2万领88元立减金]]></title>
                  <digest><![CDATA[限时报名，累计消费达标即领]]></digest>
                  <url><![CDATA[https://mp.weixin.qq.com/s?__biz=MzA1&mid=1001&idx=1&chksm=abc&scene=126]]></url>
                </item>
                <item>
                  <title><![CDATA[次条：周五星巴克满60减15]]></title>
                  <digest><![CDATA[每周五上午10点开抢]]></digest>
                  <url><![CDATA[https://mp.weixin.qq.com/s?__biz=MzA1&mid=1001&idx=2&chksm=def]]></url>
                </item>
              </category>
            </mmreader>
          </appmsg>
        </msg>
        """
        let subLocalType = Int64(bitPattern: (UInt64(5) << 32) | UInt64(49))
        let articles = WeChatMessageDecoder.decodeRow(
            talker: "gh_cmb_credit",
            talkerDisplayName: "招商银行信用卡",
            talkerCategory: .subscription,
            sortSeq: 1733900000001,
            serverID: 99001,
            localType: subLocalType,
            senderFromName2Id: "gh_cmb_credit",
            createTimeUnix: 1733900000,
            messageContentData: Data(subXML.utf8),
            compressContentData: nil,
            wcdbCT: nil,
            packedInfoData: nil
        )
        #expect(articles.count == 2)
        #expect(articles[0].sourceMessageID == "wx:gh_cmb_credit:99001:item_0")
        #expect(articles[1].sourceMessageID == "wx:gh_cmb_credit:99001:item_1")
        #expect(articles[0].title.contains("十元风暴"))
        #expect(articles[1].title.contains("星巴克"))
        #expect(articles[0].cardURL?.contains("mid=1001&idx=1") == true)

        // 2. Group chat quote card (subType = 57) with group sender prefix
        let quoteXML = """
        wxid_alice:
        <msg><appmsg><title>这个国航活动我刚报名了</title><refermsg><displayname>Bob</displayname><type>49</type><content>&lt;appmsg&gt;&lt;title&gt;国航飞满4航段赠5000里程&lt;/title&gt;&lt;url&gt;https://mp.weixin.qq.com/s/ca_promo&lt;/url&gt;&lt;/appmsg&gt;</content></refermsg></appmsg></msg>
        """
        let quoteType = Int64(bitPattern: (UInt64(57) << 32) | UInt64(49))
        let quoted = WeChatMessageDecoder.decodeRow(
            talker: "12345@chatroom",
            talkerDisplayName: "常旅客羊毛群",
            talkerCategory: .group,
            sortSeq: 1733900000002,
            serverID: 99002,
            localType: quoteType,
            senderFromName2Id: "",
            createTimeUnix: 1733900010,
            messageContentData: Data(quoteXML.utf8),
            compressContentData: nil,
            wcdbCT: nil,
            packedInfoData: nil
        )
        #expect(quoted.count == 1)
        #expect(quoted[0].senderUsername == "wxid_alice")
        #expect(quoted[0].textContent == "这个国航活动我刚报名了")
        #expect(quoted[0].quotedSummary?.contains("国航飞满4航段赠5000里程") == true)
        #expect(quoted[0].cardURL == "https://mp.weixin.qq.com/s/ca_promo")

        // 3. Protobuf `packed_info_data` image MD5 extraction (Field 3 -> Field 4)
        let md5Str = "0123456789abcdef0123456789abcdef"
        var inner = Data()
        inner.append(contentsOf: [0x22, 0x20]) // field 4, wireType 2 (len 32)
        inner.append(Data(md5Str.utf8))
        var packed = Data()
        packed.append(contentsOf: [0x1A, UInt8(inner.count)]) // field 3, wireType 2
        packed.append(inner)
        #expect(WeChatMessageDecoder.extractImageMD5(packedInfoData: packed) == md5Str)
    }

    @Test("WeChatDatabaseReader reads contacts, sessions, groups/subscriptions, and afterSortSeq messages from a synthetic encrypted WeChat directory")
    func testEndToEndEncryptedWeChatDatabaseReader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wx-e2e-\(UUID().uuidString)")
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let accountDir = root.appendingPathComponent("xwechat_files/wxid_demo123_ab12", isDirectory: true)
        let dbStorage = accountDir.appendingPathComponent("db_storage", isDirectory: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("contact"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("session"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("message"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let rawKeyHex = String(repeating: "c3", count: 32)
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: rawKeyHex)

        func writeEncryptedDB(to url: URL, saltSeed: UInt8, setup: (Database) throws -> Void) throws {
            let tmpPlain = root.appendingPathComponent("tmp-\(UUID().uuidString).db")
            _ = try prepareSQLCipherLayoutSQLite(at: tmpPlain, setup: setup)
            let plainData = try Data(contentsOf: tmpPlain)
            let salt = Data((0..<16).map { UInt8(($0 + Int(saltSeed)) & 0xFF) })
            let keys = try WeChatSQLCipherDecryptor.deriveKeys(rawKey: rawKey, salt: salt)
            var enc = Data(capacity: plainData.count)
            for p in 0..<(plainData.count / 4096) {
                let page = plainData.subdata(in: (p * 4096)..<((p + 1) * 4096))
                let iv = Data((0..<16).map { UInt8(($0 + p + Int(saltSeed)) & 0xFF) })
                enc.append(try WeChatSQLCipherDecryptor.encryptPage(page, pageIndex: p, salt: salt, keys: keys, iv: iv))
            }
            try enc.write(to: url)
        }

        try writeEncryptedDB(to: dbStorage.appendingPathComponent("contact/contact.db"), saltSeed: 1) { db in
            try db.execute(sql: "CREATE TABLE contact (username TEXT PRIMARY KEY, remark TEXT, nick_name TEXT, alias TEXT, verify_flag INTEGER DEFAULT 0);")
            try db.execute(sql: "INSERT INTO contact VALUES ('12345@chatroom', '信用卡羊毛群', '默认群名', '', 0);")
            try db.execute(sql: "INSERT INTO contact VALUES ('gh_airchina', '', '中国国航凤凰知音', 'airchina', 24);")
        }
        try writeEncryptedDB(to: dbStorage.appendingPathComponent("session/session.db"), saltSeed: 2) { db in
            try db.execute(sql: "CREATE TABLE SessionTable (username TEXT PRIMARY KEY, sort_timestamp INTEGER, summary BLOB);")
            try db.execute(sql: "INSERT INTO SessionTable VALUES ('12345@chatroom', 1786000500, '最新活动来了');")
            try db.execute(sql: "INSERT INTO SessionTable VALUES ('gh_airchina', 1786000400, '国航里程加赠');")
        }

        let groupTable = "Msg_\(WeChatImageDecoder.md5Hex("12345@chatroom"))"
        try writeEncryptedDB(to: dbStorage.appendingPathComponent("message/message_0.db"), saltSeed: 3) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id (rowid, user_name) VALUES (1, 'wxid_member1');")
            try db.execute(sql: """
                CREATE TABLE [\(groupTable)] (
                    sort_seq INTEGER, server_id INTEGER, local_type INTEGER,
                    real_sender_id INTEGER, create_time INTEGER,
                    message_content BLOB, compress_content BLOB,
                    WCDB_CT_message_content INTEGER, packed_info_data BLOB
                );
                """)
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (100, 5001, 1, 1, 1786000100, 'wxid_member1:\n建行消费满3000返50元立减金', NULL, 0, NULL);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (200, 5002, 1, 1, 1786000200, 'wxid_member1:\n招行周三5折券快领', NULL, 0, NULL);")
        }

        let reader = WeChatDatabaseReader(cacheRootURL: cacheDir)
        let config = WeChatSyncConfig(
            accountID: "wxid_demo123_ab12",
            customDataDirectoryPath: root.appendingPathComponent("xwechat_files").path,
            dbKeyHex: rawKeyHex
        )

        let summary = try await reader.testConnection(config: config)
        #expect(summary.groupCount == 1)
        #expect(summary.subscriptionCount == 1)
        #expect(summary.messageShardCount == 1)

        let account = try WeChatDatabaseReader.resolveAccount(config: config)
        let target = WeChatMonitoredTarget(username: "12345@chatroom", displayName: "信用卡羊毛群", category: .group)
        let after100 = try await reader.fetchMessagesAfter(
            target: target,
            afterSortSeq: 100,
            account: account,
            config: config,
            rawKey: rawKey
        )
        #expect(after100.count == 1)
        #expect(after100[0].serverID == 5002)
        #expect(after100[0].textContent == "招行周三5折券快领")
    }
}
