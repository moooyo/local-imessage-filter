import DealRadarCore
import Foundation

public struct SourcePageResult: Sendable {
    public let capturedSources: [SourceRecord]
    public let rawRowCount: Int
    public let reachedEnd: Bool

    public init(capturedSources: [SourceRecord], rawRowCount: Int, reachedEnd: Bool) {
        self.capturedSources = capturedSources
        self.rawRowCount = rawRowCount
        self.reachedEnd = reachedEnd
    }
}

/// Dual-cursor incremental + historical backfill paging contract for Mac source adapters.
public protocol SourceAdapter: Sendable {
    var streamKey: String { get }

    /// Polls new live items strictly ahead of the high-water cursor.
    func pollLive(limit: Int, selectionGeneration: Int64) async throws -> SourcePageResult

    /// Steps one resumable page backward through historical backfill toward the oldest available item.
    func stepBackfill(pageSize: Int, selectionGeneration: Int64) async throws -> SourcePageResult
}
