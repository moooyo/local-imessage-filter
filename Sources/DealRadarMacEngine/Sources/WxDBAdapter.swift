import DealRadarCore
import Foundation

public enum WxDBAvailability: Equatable, Sendable {
    case unavailable(reason: String)
}

/// Minimal placeholder port reserved for future user-selected WeChat group & official-account
/// ingestion via the external `wx-db` API (no direct WeChat SQLCipher access in Rewards Filter).
public final class WxDBAdapter: SourceAdapter, Sendable {
    public let streamKey: String = "wxdb:unconfigured"

    public init() {}

    public func checkAvailability() -> WxDBAvailability {
        .unavailable(reason: "wx-db upstream API integration is not yet configured")
    }

    public func pollLive(limit: Int, selectionGeneration: Int64) async throws -> SourcePageResult {
        SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
    }

    public func stepBackfill(pageSize: Int, selectionGeneration: Int64) async throws -> SourcePageResult {
        SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
    }
}
