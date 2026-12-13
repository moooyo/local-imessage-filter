import Foundation

/// Hybrid Logical Clock (HLC) providing causally consistent, lexicographically sortable timestamps
/// across Mac and iPhone without relying on synchronized wall clocks.
/// Wire format: `<13-digit-zero-padded-ms>-<4-digit-hex-logical>-<nodeID>`
public struct HybridLogicalClock: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Maximum allowed forward clock skew from a remote peer (24 hours in milliseconds).
    public static let maxForwardDriftMs: Int64 = 24 * 60 * 60 * 1_000

    public let physicalMs: Int64
    public let logical: UInt16
    public let nodeID: String

    public init(physicalMs: Int64, logical: UInt16 = 0, nodeID: String) {
        self.physicalMs = max(0, physicalMs)
        self.logical = logical
        self.nodeID = nodeID
    }

    public init(date: Date = Date(), logical: UInt16 = 0, nodeID: String) {
        self.init(
            physicalMs: Int64((date.timeIntervalSince1970 * 1_000.0).rounded(.towardZero)),
            logical: logical,
            nodeID: nodeID
        )
    }

    public var date: Date {
        Date(timeIntervalSince1970: Double(physicalMs) / 1_000.0)
    }

    /// Lexicographically sortable string representation (`0000000000000-0000-nodeID`).
    public var encodedString: String {
        let msPart = String(format: "%013lld", physicalMs)
        let logPart = String(format: "%04x", logical)
        return "\(msPart)-\(logPart)-\(nodeID)"
    }

    public var description: String { encodedString }

    /// Parses an HLC string produced by `encodedString`.
    public static func parse(_ raw: String) -> HybridLogicalClock? {
        let parts = raw.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let ms = Int64(parts[0]),
              let logical = UInt16(parts[1], radix: 16),
              !parts[2].isEmpty else {
            return nil
        }
        return HybridLogicalClock(physicalMs: ms, logical: logical, nodeID: String(parts[2]))
    }

    public static func < (lhs: HybridLogicalClock, rhs: HybridLogicalClock) -> Bool {
        if lhs.physicalMs != rhs.physicalMs {
            return lhs.physicalMs < rhs.physicalMs
        }
        if lhs.logical != rhs.logical {
            return lhs.logical < rhs.logical
        }
        return lhs.nodeID < rhs.nodeID
    }

    /// Compares two optional encoded HLC strings by parsing them into `HybridLogicalClock` values when possible,
    /// falling back to lexicographical ordering for legacy/unparseable strings. `nil` / empty sorts before non-empty.
    public static func compare(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        let a = lhs.flatMap { $0.isEmpty ? nil : $0 }
        let b = rhs.flatMap { $0.isEmpty ? nil : $0 }
        switch (a, b) {
        case (nil, nil):
            return .orderedSame
        case (nil, .some):
            return .orderedAscending
        case (.some, nil):
            return .orderedDescending
        case let (.some(sa), .some(sb)):
            if let ha = parse(sa), let hb = parse(sb) {
                if ha < hb { return .orderedAscending }
                if ha > hb { return .orderedDescending }
                return .orderedSame
            }
            if sa < sb { return .orderedAscending }
            if sa > sb { return .orderedDescending }
            return .orderedSame
        }
    }

    /// Generates the next local HLC timestamp for a mutation on `nodeID`.
    public static func tick(
        previous: HybridLogicalClock?,
        now: Date = Date(),
        nodeID: String
    ) -> HybridLogicalClock {
        let wallMs = Int64((now.timeIntervalSince1970 * 1_000.0).rounded(.towardZero))
        guard let prev = previous else {
            return HybridLogicalClock(physicalMs: wallMs, logical: 0, nodeID: nodeID)
        }
        if wallMs > prev.physicalMs {
            return HybridLogicalClock(physicalMs: wallMs, logical: 0, nodeID: nodeID)
        }
        let nextLogical32 = UInt32(prev.logical) + 1
        if nextLogical32 > UInt32(UInt16.max) {
            return HybridLogicalClock(physicalMs: prev.physicalMs + 1, logical: 0, nodeID: nodeID)
        }
        return HybridLogicalClock(physicalMs: prev.physicalMs, logical: UInt16(nextLogical32), nodeID: nodeID)
    }

    /// Advances the local HLC upon receiving a remote HLC, clamping excessive future drift.
    public static func receive(
        local: HybridLogicalClock?,
        remote: HybridLogicalClock,
        now: Date = Date(),
        nodeID: String
    ) -> HybridLogicalClock {
        let wallMs = Int64((now.timeIntervalSince1970 * 1_000.0).rounded(.towardZero))
        let clampedRemoteMs = min(remote.physicalMs, wallMs + maxForwardDriftMs)
        let localMs = local?.physicalMs ?? 0
        let localLogical = local?.logical ?? 0

        let maxMs = max(wallMs, max(localMs, clampedRemoteMs))
        let nextLogical32: UInt32
        if maxMs == localMs && maxMs == clampedRemoteMs {
            nextLogical32 = UInt32(max(localLogical, remote.logical)) + 1
        } else if maxMs == localMs {
            nextLogical32 = UInt32(localLogical) + 1
        } else if maxMs == clampedRemoteMs {
            nextLogical32 = UInt32(remote.logical) + 1
        } else {
            nextLogical32 = 0
        }

        if nextLogical32 > UInt32(UInt16.max) {
            return HybridLogicalClock(physicalMs: maxMs + 1, logical: 0, nodeID: nodeID)
        }
        return HybridLogicalClock(physicalMs: maxMs, logical: UInt16(nextLogical32), nodeID: nodeID)
    }
}
