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
        let nextLogical = prev.logical < UInt16.max ? prev.logical + 1 : UInt16.max
        return HybridLogicalClock(physicalMs: prev.physicalMs, logical: nextLogical, nodeID: nodeID)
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
        let nextLogical: UInt16
        if maxMs == localMs && maxMs == clampedRemoteMs {
            nextLogical = min(UInt16.max, max(localLogical, remote.logical) + 1)
        } else if maxMs == localMs {
            nextLogical = min(UInt16.max, localLogical + 1)
        } else if maxMs == clampedRemoteMs {
            nextLogical = min(UInt16.max, remote.logical + 1)
        } else {
            nextLogical = 0
        }
        return HybridLogicalClock(physicalMs: maxMs, logical: nextLogical, nodeID: nodeID)
    }
}
