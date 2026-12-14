import DealRadarCore
import DealRadarDomain
import DealRadarSync
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Thread-safe in-memory WebDAV server mock for deterministic end-to-end two-device sync tests.
private final class InMemoryWebDAVTransport: WebDAVTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var directories: Set<String> = []
    private var files: [String: Data] = [:]
    private var putCountByPath: [String: Int] = [:]

    func allStoredFiles() -> [String: Data] {
        lock.withLock { files }
    }

    func putCount(for path: String) -> Int {
        lock.withLock { putCountByPath[path] ?? 0 }
    }

    func ensureDirectory(relativePath: String, config: WebDAVSyncConfig) async throws {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        lock.withLock { _ = directories.insert(cleaned) }
    }

    func head(relativePath: String, config: WebDAVSyncConfig) async throws -> Bool {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return lock.withLock { files[cleaned] != nil }
    }

    func get(relativePath: String, config: WebDAVSyncConfig) async throws -> Data? {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return lock.withLock { files[cleaned] }
    }

    func put(relativePath: String, data: Data, contentType: String, config: WebDAVSyncConfig) async throws {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        lock.withLock {
            files[cleaned] = data
            putCountByPath[cleaned, default: 0] += 1
        }
    }

    func delete(relativePath: String, config: WebDAVSyncConfig) async throws {
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        lock.withLock { _ = files.removeValue(forKey: cleaned) }
    }
}

@Suite("DealRadar NAS WebDAV E2EE Bidirectional Sync Tests")
struct DealRadarWebDAVSyncTests {
    private func makeTempRepo(prefix: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-webdav-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(databaseURL: dir.appendingPathComponent("dealradar.sqlite"))
        return (repo, dir)
    }

    private func makeTestPNGData() throws -> Data {
        let qr = try #require(QRCodeRenderer.generateCGImage(from: "webdav-e2ee-test", dimension: 120))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, qr, nil)
        #expect(CGImageDestinationFinalize(dest) == true)
        return out as Data
    }

    @Test("SyncEnvelopeCrypto PBKDF2 + AES-256-GCM round-trips, rejects wrong passphrase, and detects tampering")
    func testSyncEnvelopeCryptoSecurity() throws {
        let (header, key) = try SyncEnvelopeCrypto.makeVaultHeader(passphrase: "my-strong-nas-passphrase", iterations: 10_000)
        let unlocked = try SyncEnvelopeCrypto.unlockVault(header: header, passphrase: "my-strong-nas-passphrase")

        let secret = Data("招商银行周三5折券码 SECRET-9988".utf8)
        let ciphertext = try SyncEnvelopeCrypto.encrypt(secret, using: key)
        #expect(ciphertext.range(of: Data("SECRET-9988".utf8)) == nil)

        let decrypted = try SyncEnvelopeCrypto.decrypt(ciphertext, using: unlocked)
        #expect(decrypted == secret)

        // Wrong passphrase must fail cleanly with passphraseMismatch
        #expect(throws: WebDAVSyncError.self) {
            _ = try SyncEnvelopeCrypto.unlockVault(header: header, passphrase: "wrong-passphrase")
        }

        // Flipping a single byte in ciphertext must fail GCM authentication
        var tampered = ciphertext
        tampered[tampered.count - 1] ^= 0xFF
        #expect(throws: Error.self) {
            _ = try SyncEnvelopeCrypto.decrypt(tampered, using: unlocked)
        }
    }

    @Test("Two-device Mac <-> iPhone E2EE WebDAV sync converges deals, redemptions, mileage, and deduplicated attachments with zero plaintext on NAS")
    func testTwoDeviceEncryptedBidirectionalSync() async throws {
        let (macRepo, macDir) = try makeTempRepo(prefix: "mac")
        let (iosRepo, iosDir) = try makeTempRepo(prefix: "ios")
        defer {
            try? FileManager.default.removeItem(at: macDir)
            try? FileManager.default.removeItem(at: iosDir)
        }

        let nas = InMemoryWebDAVTransport()
        let macSync = WebDAVSyncCoordinator(repository: macRepo, transport: nas)
        let iosSync = WebDAVSyncCoordinator(repository: iosRepo, transport: nas)

        let sharedConfig = WebDAVSyncConfig(
            baseURL: "https://nas.home.arpa:5006/DealRadarSync",
            username: "syncuser",
            password: "nas-password",
            passphrase: "top-secret-e2ee-passphrase"
        )

        // 1. Mac creates a Deal with an attachment + a MileageAccount
        let storedImg = try await macRepo.attachments.ingestImageData(try makeTestPNGData())
        let deal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行机密立减金 CMB-7788",
            benefitSummary: "满 100 减 20",
            expireTime: Date().addingTimeInterval(7 * 86_400),
            lifecycle: .reward(.available),
            imageFilePaths: [storedImg.fileURL.path]
        )
        _ = try await macRepo.upsertLocalDeal(deal, origin: .localIngestion)

        let mileage = MileageAccount(
            issuerName: "中国国航",
            programName: "凤凰知音",
            verifiedBalance: 38_500,
            currentBalance: 38_500,
            qualifyingSegments: 6
        )
        _ = try await macRepo.upsertMileageAccount(mileage)

        // Mac pushes to NAS
        await macSync.syncNow(overrideConfig: sharedConfig)
        if case .succeeded = macSync.status {} else {
            Issue.record("Expected Mac sync to succeed, got \(macSync.status)")
        }

        // Verify NAS holds ONLY encrypted immutable event & attachment payloads (zero plaintext leakage)
        let storedFiles = nas.allStoredFiles()
        #expect(storedFiles["vault.json"] != nil)
        #expect(storedFiles["index.json.enc"] != nil)
        let eventFiles = storedFiles.keys.filter { $0.hasPrefix("events/") && $0.hasSuffix(".enc") }
        #expect(!eventFiles.isEmpty)
        #expect(storedFiles["mileage/\(mileage.id.uuidString).enc"] != nil)
        #expect(storedFiles["attachments/\(storedImg.sha256).enc"] != nil)
        for (path, data) in storedFiles where path != "vault.json" {
            #expect(data.range(of: Data("CMB-7788".utf8)) == nil)
            #expect(data.range(of: Data("招商银行".utf8)) == nil)
        }

        // 2. iPhone with wrong passphrase fails cleanly and pulls nothing
        var wrongConfig = sharedConfig
        wrongConfig.passphrase = "wrong-passphrase"
        await iosSync.syncNow(overrideConfig: wrongConfig)
        if case .failed(let msg) = iosSync.status {
            #expect(msg.contains("口令不匹配"))
        } else {
            Issue.record("Expected wrong passphrase to fail, got \(iosSync.status)")
        }
        #expect(try await iosRepo.loadAllDeals().isEmpty)

        // 3. iPhone with correct passphrase pulls Deal + Image + Mileage
        await iosSync.syncNow(overrideConfig: sharedConfig)
        if case .succeeded = iosSync.status {} else {
            Issue.record("Expected iOS sync to succeed, got \(iosSync.status)")
        }

        let iosDeal = try #require(await iosRepo.loadDeal(id: deal.id))
        #expect(iosDeal.title == "招行机密立减金 CMB-7788")
        #expect(iosDeal.imageFilePaths.count == 1)
        #expect(FileManager.default.fileExists(atPath: iosDeal.imageFilePaths[0]))

        let iosMileage = try #require(await iosRepo.loadMileageAccount(id: mileage.id))
        #expect(abs(iosMileage.currentBalance - 38_500) < 0.001)

        // 4. iPhone marks Deal as redeemed and pushes back — attachment must NOT be re-uploaded (HEAD deduplication)
        _ = try await iosRepo.transitionLifecycle(dealID: deal.id, to: .reward(.redeemed))
        let attPutBefore = nas.putCount(for: "attachments/\(storedImg.sha256).enc")
        #expect(attPutBefore == 1)

        await iosSync.syncNow(overrideConfig: sharedConfig)
        #expect(nas.putCount(for: "attachments/\(storedImg.sha256).enc") == 1)

        // 5. Mac syncs and observes the redemption from iPhone
        await macSync.syncNow(overrideConfig: sharedConfig)
        let macDealAfter = try #require(await macRepo.loadDeal(id: deal.id))
        #expect(macDealAfter.lifecycle == .reward(.redeemed))

        // 6. Plaintext client against encrypted NAS is cleanly rejected with helpful message
        var emptyPassConfig = sharedConfig
        emptyPassConfig.passphrase = ""
        await #expect(throws: WebDAVSyncError.self) {
            _ = try await iosSync.testConnection(config: emptyPassConfig)
        }
    }

    @Test("UnifiedSyncCoordinator multiplexes status & remote deals cleanly and strips local attachment paths from WebDAV envelopes")
    func unifiedSyncCoordinatorAndPortablePathStripping() async throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-unified-sync-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-unified-sync-b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let repoA = try DealRepository(databaseURL: dirA.appendingPathComponent("a.sqlite"), attachmentsDirectoryURL: dirA.appendingPathComponent("Attachments", isDirectory: true))
        let repoB = try DealRepository(databaseURL: dirB.appendingPathComponent("b.sqlite"), attachmentsDirectoryURL: dirB.appendingPathComponent("Attachments", isDirectory: true))
        let nas = InMemoryWebDAVTransport()
        let config = WebDAVSyncConfig(baseURL: "https://nas.local:5006/DealRadar", username: "u", password: "p", passphrase: "")

        let imgData = try makeTestPNGData()
        let stored = try await repoA.attachments.ingestImageData(imgData)
        let deal = DealItem(
            issuerName: "中国银行",
            domain: .bank,
            title: "中行周末满500返30",
            benefitSummary: "满500返30元",
            actionEntries: [ActionEntry(kind: .qrCode, label: "海报", value: "https://boc.cn/q", imagePath: stored.fileURL.path)],
            imageFilePaths: [stored.fileURL.path]
        )
        _ = try await repoA.upsertLocalDeal(deal, origin: .localIngestion)

        let syncA = UnifiedSyncCoordinator(repository: repoA, webDAVTransport: nas)
        let syncB = UnifiedSyncCoordinator(repository: repoB, webDAVTransport: nas)

        final class StatusRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var kinds: [SyncBackendKind] = []
            var receivedDealCount = 0
            func recordKind(_ k: SyncBackendKind) { lock.withLock { kinds.append(k) } }
            func recordDeals(_ n: Int) { lock.withLock { receivedDealCount += n } }
        }
        let rec = StatusRecorder()
        syncB.onStatusChanged = { kind, _ in rec.recordKind(kind) }
        syncB.onRemoteDealsApplied = { _, deals in rec.recordDeals(deals.count) }

        syncA.updateWebDAVConfig(config)
        await syncA.syncWebDAVNow(overrideConfig: config)

        // Verify plaintext WebDAV immutable event JSON contains ZERO machine-specific absolute paths from Mac A.
        let eventKeys = nas.allStoredFiles().keys.filter { $0.hasPrefix("events/") && $0.hasSuffix(".json") }
        #expect(!eventKeys.isEmpty)
        for eventKey in eventKeys {
            let rawWire = try #require(nas.allStoredFiles()[eventKey])
            let wireText = String(decoding: rawWire, as: UTF8.self)
            #expect(!wireText.contains(dirA.path))
        }

        syncB.updateWebDAVConfig(config)
        await syncB.syncWebDAVNow(overrideConfig: config)
        #expect(rec.kinds.contains(.webDAV))
        #expect(rec.receivedDealCount >= 1)

        let syncedOnB = try #require(await repoB.loadDeal(id: deal.id))
        #expect(syncedOnB.imageFilePaths.first?.hasPrefix(repoB.attachmentsDirectoryURL.path) == true)
        #expect(syncedOnB.actionEntries.first?.imagePath?.hasPrefix(repoB.attachmentsDirectoryURL.path) == true)

        syncA.stopAll()
        syncB.stopAll()
        #expect(syncA.status(for: .webDAV) == .idle)
        #expect(syncB.status(for: .cloudKit) == .idle)
    }

    @Test("Stage 3 event-stream WebDAV sync converges concurrent offline Mac modelEpoch replay and iPhone user override without conflict or overwrites")
    func testStage3ConcurrentOfflineEventStreamConvergence() async throws {
        let (macRepo, macDir) = try makeTempRepo(prefix: "es3-mac")
        let (iosRepo, iosDir) = try makeTempRepo(prefix: "es3-ios")
        defer {
            try? FileManager.default.removeItem(at: macDir)
            try? FileManager.default.removeItem(at: iosDir)
        }

        let nas = InMemoryWebDAVTransport()
        let macSync = WebDAVSyncCoordinator(repository: macRepo, transport: nas)
        let iosSync = WebDAVSyncCoordinator(repository: iosRepo, transport: nas)
        let cfg = WebDAVSyncConfig(
            baseURL: "https://nas.home.arpa:5006/DealRadarES3",
            username: "u",
            password: "p",
            passphrase: "stage3-event-sync-passphrase"
        )

        // 1. Mac ingests initial v1 deal and syncs to iPhone
        let v1Deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 10_000,
                rewardDescription: "旧50元"
            ),
            issuerName: "中国工商银行",
            domain: .bank,
            title: "工行旧版标题",
            benefitSummary: "旧摘要",
            sourceKind: .messages,
            sender: "95588",
            rawText: "【中国工商银行】消费满10000返50元"
        )
        let (created, _) = try await macRepo.upsertLocalDeal(v1Deal, origin: .localIngestion)
        await macSync.syncNow(overrideConfig: cfg)
        await iosSync.syncNow(overrideConfig: cfg)

        // 2. Concurrent OFFLINE edits on both devices:
        //    - iPhone user edits title & logs 4000 progress checkpoint
        //    - Mac re-ingests with newer AI modelEpoch: 2 (better benefitSummary & conditions, conflicting title)
        var iosEdited = try #require(await iosRepo.loadDeal(id: created.id))
        iosEdited.title = "iPhone用户精修标题"
        _ = try await iosRepo.upsertLocalDeal(iosEdited, origin: .localUser)
        _ = try await iosRepo.appendProgressCheckpoint(
            dealID: created.id,
            authoritativeValue: 4000,
            note: "工银e生活对账"
        )

        var macV2 = try #require(await macRepo.loadDeal(id: created.id))
        macV2.title = "AI模型v2覆写标题"
        macV2.benefitSummary = "AI模型v2升级摘要：月消费满1万返50元刷卡金"
        macV2.conditions = ["需在工银e生活报名"]
        _ = try await macRepo.reingestDealWithNewerModel(macV2, modelEpoch: 2)

        // 3. Both devices sync via immutable events — ZERO event file overwritten (each putCount == 1)!
        await macSync.syncNow(overrideConfig: cfg)
        await iosSync.syncNow(overrideConfig: cfg)
        await macSync.syncNow(overrideConfig: cfg)

        for path in nas.allStoredFiles().keys where path.hasPrefix("events/") {
            #expect(nas.putCount(for: path) == 1)
        }

        // 4. Both Mac and iPhone converge to the EXACT same materialized state:
        //    - iPhone user's locked title + 4000 progress checkpoint preserved
        //    - Mac AI modelEpoch 2's unlocked benefitSummary & conditions upgraded!
        let macFinal = try #require(await macRepo.loadDeal(id: created.id))
        let iosFinal = try #require(await iosRepo.loadDeal(id: created.id))
        #expect(macFinal.title == "iPhone用户精修标题")
        #expect(iosFinal.title == "iPhone用户精修标题")
        #expect(macFinal.benefitSummary == "AI模型v2升级摘要：月消费满1万返50元刷卡金")
        #expect(iosFinal.benefitSummary == "AI模型v2升级摘要：月消费满1万返50元刷卡金")
        #expect(macFinal.conditions == ["需在工银e生活报名"])
        #expect(iosFinal.conditions == ["需在工银e生活报名"])
        #expect(macFinal.campaign?.currentValue == 4000)
        #expect(iosFinal.campaign?.currentValue == 4000)
    }
}
