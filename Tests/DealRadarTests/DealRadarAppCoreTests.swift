import DealRadarAI
import DealRadarAppCore
import DealRadarCore
import DealRadarSync
import Foundation
import Testing

@Suite("DealRadar Cross-Platform AppCore Tests")
struct DealRadarAppCoreTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-appcore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(
            databaseURL: dir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: dir.appendingPathComponent("Attachments", isDirectory: true)
        )
        return (repo, dir)
    }

    @Test("DealRadarAppCore stays strictly cross-platform (zero AppKit / UIKit imports)")
    func appCoreHasZeroPlatformUIKitOrAppKitImports() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appCoreDir = repoRoot.appendingPathComponent("Sources/DealRadarAppCore", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: appCoreDir, includingPropertiesForKeys: nil))
        var swiftCount = 0
        while let url = enumerator.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            swiftCount += 1
            let src = try String(contentsOf: url, encoding: .utf8)
            #expect(!src.contains("import AppKit"), "Unexpected `import AppKit` in \(url.lastPathComponent)")
            #expect(!src.contains("import UIKit"), "Unexpected `import UIKit` in \(url.lastPathComponent)")
        }
        #expect(swiftCount >= 4)
    }

    @Test("MileageWorkspaceStore, AppSyncStore, and ToastController run end-to-end on @MainActor")
    @MainActor
    func mileageAndSyncStoresOperateEndToEnd() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct StubDirectClient: AirlineMileageDirectClient {
            func directAPIEndpointCount(for credential: AirlineAuthSessionCredential) -> Int { 3 }
            func isDueForScheduledRefresh(credential: AirlineAuthSessionCredential, intervalHours: Int, now: Date) -> Bool { true }
            func refreshDirectly(for account: MileageAccount, credentialOverride: AirlineAuthSessionCredential?) async -> AirlineDirectAPIRefreshOutcome {
                .success(
                    snapshot: ParsedMileageSnapshot(
                        availableBalance: 91_200,
                        qualifyingSegments: 18,
                        summaryNote: "Stub refresh"
                    ),
                    endpointCount: 3,
                    elapsedMs: 35
                )
            }
        }

        let services = DealRadarAppServices(
            repository: repo,
            aiPipeline: OfferIntelligenceEngine(),
            urlMetadataFetcher: nil,
            airlineDirectClient: StubDirectClient()
        )
        let toast = ToastController()
        let mileageStore = MileageWorkspaceStore(
            services: services,
            platformPrefix: "Test",
            onToast: { msg in toast.show(msg) }
        )
        let syncStore = AppSyncStore(
            coordinator: services.syncCoordinator,
            onToast: { msg, dur in toast.show(msg, duration: dur) }
        )

        let saved = try await repo.upsertMileageAccount(MileageAccount(
            issuerName: "中国国航",
            programName: "凤凰知音",
            verifiedBalance: 60_000,
            verifiedAsOf: Date().addingTimeInterval(-3600)
        ))
        mileageStore.accounts = [saved]
        #expect(mileageStore.totalTrackedMiles == 60_000)

        let ok = await mileageStore.silentRefreshAccount(saved.id)
        #expect(ok == true)
        #expect(mileageStore.recentAPIMileageGainByAccountID[saved.id] == 31_200)
        #expect(toast.message != nil)

        // Invalid WebDAV URL sets status cleanly to `.unavailable` without throwing.
        syncStore.startWebDAVIfConfigured(config: WebDAVSyncConfig(baseURL: "not a url", username: "", password: "", passphrase: ""))
        if case .unavailable = syncStore.webDAVStatus {
            // expected
        } else {
            Issue.record("Expected `.unavailable` for invalid WebDAV URL")
        }
        syncStore.stopWebDAV()
        #expect(syncStore.webDAVStatus == .idle)

        let gcSummary = await services.runAttachmentGarbageCollection(graceInterval: 60)
        #expect(gcSummary.contains("附件缓存已很干净"))
    }
}
