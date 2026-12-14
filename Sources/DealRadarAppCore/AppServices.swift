import DealRadarCore
import DealRadarSync
import DealRadarWebIngestion
import Foundation

/// Cross-platform composition container shared by macOS (`DealStore`) and iOS (`IOSDealStore`).
/// Wires `DealRepository`, `OfferAIPipeline`, `UnifiedSyncCoordinator`, `IngestionEngine` (with WebKit
/// bare-URL enrichment), `MileageOperationsService` (with airline Direct API client), and
/// `DealMutationCoordinator` in one canonical place.
public final class DealRadarAppServices: Sendable {
    public let repository: DealRepository
    public let aiPipeline: any OfferAIPipeline
    public let notifications: NotificationService
    public let syncCoordinator: UnifiedSyncCoordinator
    public let ingestionEngine: IngestionEngine
    public let mileageService: MileageOperationsService
    public let mutationCoordinator: DealMutationCoordinator

    public init(
        repository: DealRepository,
        aiPipeline: any OfferAIPipeline,
        notifications: NotificationService = NotificationService(),
        urlMetadataFetcher: (any URLMetadataFetcher)? = LiveURLMetadataFetcher(),
        airlineDirectClient: (any AirlineMileageDirectClient)? = LiveAirlineMileageDirectClient(),
        webDAVTransport: any WebDAVTransport = URLSessionWebDAVTransport()
    ) {
        self.repository = repository
        self.aiPipeline = aiPipeline
        self.notifications = notifications
        self.syncCoordinator = UnifiedSyncCoordinator(
            repository: repository,
            webDAVTransport: webDAVTransport
        )
        self.ingestionEngine = IngestionEngine(
            repository: repository,
            aiPipeline: aiPipeline,
            urlMetadataFetcher: urlMetadataFetcher
        )
        self.mileageService = MileageOperationsService(
            repository: repository,
            aiPipeline: aiPipeline,
            directClient: airlineDirectClient
        )
        self.mutationCoordinator = DealMutationCoordinator(repository: repository)
    }

    /// Runs attachment reference-count garbage collection and returns a user-facing summary message.
    public func runAttachmentGarbageCollection(graceInterval: TimeInterval = 60) async -> String {
        do {
            let report = try await repository.attachments.runGarbageCollection(graceInterval: graceInterval)
            let cleaned = report.deletedFileCount + report.deletedOrphanFileCount
            if cleaned > 0 || report.deletedRowCount > 0 {
                return "已清理 \(cleaned) 个孤立附件文件（\(report.deletedRowCount) 条索引）"
            }
            return "附件缓存已很干净，无孤立文件"
        } catch {
            return "清理附件失败：\(error.localizedDescription)"
        }
    }
}
