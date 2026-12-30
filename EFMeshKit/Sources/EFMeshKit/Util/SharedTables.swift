import Foundation

/// The tables both apps read from efmesh-app at build time (Lead decision after PARITY-REVIEW S11, S34): the
/// name suggestions (spec/name-suggestions.json, copied by scripts/sync-tables.sh) and the place-kind words
/// (map/package/place-kinds.json, copied with the map package by scripts/sync-map.sh).
public struct NameSuggestions: Sendable, Equatable {
    public let first: [String]
    public let second: [String]

    public init(first: [String], second: [String]) { self.first = first; self.second = second }

    /// nil if the file isn't the shared table (wrong format, an empty list).
    public init?(json: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], (o["format"] as? Int) == 1,
              let f = o["first"] as? [String], let s = o["second"] as? [String], !f.isEmpty, !s.isEmpty else { return nil }
        first = f; second = s
    }

    /// The table's rule: n = the radio's node number (unsigned 32-bit), first[n mod len(first)] + " " +
    /// second[(n div len(first)) mod len(second)].
    public func suggest(node n: UInt32) -> String {
        let a = UInt64(n), f = UInt64(first.count), s = UInt64(second.count)
        return "\(first[Int(a % f)]) \(second[Int((a / f) % s)])"
    }
}

public struct PlaceKinds: Sendable, Equatable {
    public let words: [String: String]
    public let groups: [String: String]

    public init?(json: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], (o["format"] as? Int) == 1,
              let k = o["kinds"] as? [String: [String: String]] else { return nil }
        var w: [String: String] = [:], g: [String: String] = [:]
        for (kind, v) in k { if let x = v["words"] { w[kind] = x }; if let x = v["group"] { g[kind] = x } }
        words = w; groups = g
    }

    /// The table's words for a kind, else its fallback: underscores to spaces, first letter capital.
    public func words(_ kind: String) -> String { words[kind] ?? Self.fallback(kind) }

    public static func fallback(_ kind: String) -> String {
        let s = kind.replacingOccurrences(of: "_", with: " ")
        guard let f = s.first else { return "Place" }
        return f.uppercased() + s.dropFirst()
    }
}
