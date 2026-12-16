import Foundation

/// Expected business values, not the local upload counter, guard an open editor.
public enum WriteConflict: Error, Equatable, Sendable {
    case stale(String)
    case inactive
    case invalidQuantity
}

/// Keep sequential edits strictly ordered even in the same clock tick. Concurrent edits
/// from separate devices may still tie; resolve those by canonical field bytes.
enum FieldClock {
    static func next(_ now: String, after previous: String?) -> String {
        guard let previous, key(now) <= key(previous),
              let prior = ISO8601Timestamp.date(from: previous), ISO8601Timestamp.date(from: now) != nil else { return now }
        return ISO8601Timestamp.string(from: prior.addingTimeInterval(0.001))
    }

    // The common UTC wire forms need no date formatter. Normalize offset and variable-fraction inputs as instants.
    static func key(_ stamp: String?) -> String {
        guard let stamp else { return "" }
        if stamp.hasSuffix("Z") {
            if stamp.utf8.count == 20 { return String(stamp.dropLast()) + ".000Z" }
            if stamp.utf8.count == 24 { return stamp }
        }
        guard let instant = ISO8601Timestamp.date(from: stamp) else { return stamp }
        return ISO8601Timestamp.string(from: instant)
    }

    static func pick<T: Encodable & Equatable>(_ a: T, _ b: T, at left: String?, _ right: String?) -> T {
        if a == b { return a }
        let l = key(left), r = key(right)
        if l != r { return r > l ? b : a }
        return CoreJSON.encode(a).utf8.lexicographicallyPrecedes(CoreJSON.encode(b).utf8) ? b : a
    }

    static func earliest(_ a: String, _ b: String) -> String {
        if a == b { return a }
        let l = key(a), r = key(b)
        if l != r { return l < r ? a : b }
        return a.utf8.lexicographicallyPrecedes(b.utf8) ? a : b
    }

    static func earliest<S: Sequence>(_ stamps: S) -> String? where S.Element == String {
        stamps.reduce(nil) { current, next in
            current.map { earliest($0, next) } ?? next
        }
    }

    static func latest(_ a: String, _ b: String) -> String {
        pick(a, b, at: a, b)
    }

    static func latest(_ a: String?, _ b: String?) -> String? {
        switch (a, b) {
        case (nil, nil): return nil
        case (let x?, nil), (nil, let x?): return x
        case (let x?, let y?): return latest(x, y)
        }
    }
}

/// A user stamp takes precedence over system refreshes, but never locks unrelated fields.
struct FieldMerge {
    let left: [String: String]
    let right: [String: String]
    let leftSystem: String
    let rightSystem: String

    func callAsFunction<T: Encodable & Equatable>(_ key: String, _ a: T, _ b: T) -> T {
        if left[key] == nil && right[key] == nil {
            return FieldClock.pick(a, b, at: leftSystem, rightSystem)
        }
        return FieldClock.pick(a, b, at: left[key], right[key])
    }
}

extension HoldingRecord {
    /// A draft is compared with its original snapshot, never with the refreshed row as a whole.
    mutating func applyChanges(from draft: Self, basedOn base: Self, now: String) throws {
        guard id == base.id, id == draft.id else { throw WriteConflict.stale("holding") }
        var stamps = userFieldTimestamps
        func apply<T: Equatable>(_ key: String, _ path: WritableKeyPath<Self, T>) throws {
            let value = draft[keyPath: path]
            guard value != base[keyPath: path], value != self[keyPath: path] else { return }
            guard self[keyPath: path] == base[keyPath: path] else { throw WriteConflict.stale(key) }
            self[keyPath: path] = value
            stamps[key] = FieldClock.next(now, after: stamps[key])
        }
        try apply("kind", \.kind)
        try apply("institution", \.institution)
        try apply("name", \.name)
        try apply("network", \.network)
        try apply("tier", \.tier)
        try apply("card_type", \.cardType)
        try apply("last4", \.last4)
        try apply("region", \.region)
        try apply("metadata_json", \.metadataJSON)
        try apply("active", \.active)
        canonicalInstitution = IssuerRegistry.canonicalName(for: institution)
        userFieldTimestamps = stamps
    }
}
