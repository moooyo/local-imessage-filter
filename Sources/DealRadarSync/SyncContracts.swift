import DealRadarCore
import Foundation

/// Identifies a concrete remote synchronization backend orchestrated by `UnifiedSyncCoordinator`.
public enum SyncBackendKind: String, Codable, CaseIterable, Hashable, Sendable {
    case cloudKit = "cloudkit"
    case webDAV = "webdav"

    public var displayName: String {
        switch self {
        case .cloudKit: "iCloud 私有同步"
        case .webDAV: "NAS WebDAV 同步"
        }
    }
}

/// Unified sync lifecycle status shared across CloudKit, WebDAV, macOS, and iOS.
public enum SyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case succeeded(Date)
    case unavailable(String)
    case failed(String)
}

/// Common backend contract implemented by `CloudKitSyncCoordinator` and `WebDAVSyncCoordinator`
/// so `UnifiedSyncCoordinator` can drive any active transport through one repository subscriber
/// and one status/callback pipeline.
public protocol SyncBackend: AnyObject, Sendable {
    var kind: SyncBackendKind { get }
    var status: SyncStatus { get }
    var isActive: Bool { get }

    var onStatusChanged: (@Sendable (SyncStatus) -> Void)? { get set }
    var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)? { get set }
    var onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? { get set }

    /// Processes a non-remote local mutation broadcast by the shared `DealRepository.changes()` stream.
    func handleLocalChange(_ change: RepositoryChange) async

    /// Triggers an immediate sync cycle on this backend.
    func syncNow() async

    /// Stops background scheduling and resets status to `.idle`.
    func stop()
}

/// Shared post-sync maintenance, cross-device dedup reconciliation, and portable deal stripping
/// used by both CloudKit and WebDAV sync backends.
public enum SyncMaintenance {
    public static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Strips machine-specific local filesystem paths from a `DealItem` before uploading over the wire.
    /// Attachments are exchanged strictly via content-addressed SHA-256 manifests.
    public static func stripLocalPaths(from deal: DealItem) -> DealItem {
        var portable = deal
        portable.imageFilePaths = []
        portable.actionEntries = portable.actionEntries.map { entry in
            var copy = entry
            copy.imagePath = nil
            return copy
        }
        return portable
    }

    /// Runs post-pull semantic cross-device deduplication and invokes `onRemoteDealsApplied` if any deals changed.
    @discardableResult
    public static func reconcilePulledDeals(
        repository: DealRepository,
        appliedDeals: [DealItem],
        onDedupProducedDirtyDeals: (@Sendable () async -> Void)? = nil,
        onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
    ) async -> [DealItem] {
        guard !appliedDeals.isEmpty else { return [] }
        var combined = appliedDeals
        if let mergeDirectives = try? await repository.applyCrossDeviceDedup(), !mergeDirectives.isEmpty {
            await onDedupProducedDirtyDeals?()
            combined.append(contentsOf: mergeDirectives.map(\.winner))
            combined.append(contentsOf: mergeDirectives.map(\.loserTombstone))
        }
        onRemoteDealsApplied?(combined)
        return combined
    }

    /// Purges synced tombstones older than `retentionDays` (default 30) and runs attachment ref-count GC.
    public static func runPostSyncMaintenance(
        repository: DealRepository,
        tombstoneRetentionDays: Int = 30
    ) async {
        let cutoff = Date().addingTimeInterval(-Double(tombstoneRetentionDays) * 86_400)
        _ = try? await repository.purgeSyncedTombstones(olderThan: cutoff)
        _ = try? await repository.attachments.runGarbageCollection()
    }
}
