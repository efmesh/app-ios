import Foundation

// Small pure rules the app screens use, kept here so the self-test checks them (UX review 3).

extension TextLimits {
    /// What the name step saves: the typed name and its short name, or nil for an empty field, so the radio
    /// keeps the name it has. A suggestion is never saved unless the person picked it (UX-3 NEW-1).
    public static func nameToSave(long: String, short: String) -> (long: String, short: String)? {
        let l = clip(long.trimmingCharacters(in: .whitespacesAndNewlines), bytes: longNameBytes)
        if l.isEmpty { return nil }
        let s = clip(short.trimmingCharacters(in: .whitespacesAndNewlines), bytes: shortNameBytes)
        return (l, s.isEmpty ? autoShortName(l) : s)
    }
}

/// Place names from the festival map (map/package search index).
public enum PlaceNames {
    /// Without the source map's legend number: "9. Bell's Brewery" -> "Bell's Brewery" (UX-3 NEW-7).
    public static func clean(_ name: String) -> String {
        guard let r = name.range(of: #"^\s*\d{1,3}\.\s+"#, options: .regularExpression) else { return name }
        let rest = String(name[r.upperBound...])
        return rest.isEmpty ? name : rest
    }

    /// Search rows: places with the same name and kind fold into one row, the first (nearest when sorted by
    /// distance), with how many more share it ("Water Station · nearest 210 ft (6 more)", UX-3 NEW-7).
    public static func fold<T>(_ items: [T], name: (T) -> String, kind: (T) -> String) -> [(item: T, more: Int)] {
        func key(_ t: T) -> String { name(t).trimmingCharacters(in: .whitespaces).lowercased() + "\u{0}" + kind(t) }
        var counts: [String: Int] = [:]
        for t in items { counts[key(t), default: 0] += 1 }
        var seen = Set<String>()
        return items.compactMap { t in seen.insert(key(t)).inserted ? (t, counts[key(t)]! - 1) : nil }
    }
}

/// The GPS accuracy circle round "you" (map/INTEGRATION.md 4, UX F28).
public enum AccuracyCircle {
    /// Below this the circle hides under the dot, so it is neither drawn nor explained (same as Android).
    public static let minMeters = 15.0
    /// The one caption the map package asks for.
    public static let caption = "You are somewhere in this circle."
    /// The caption with its size, so the circle is explained once, the same way on the map and on your dot's card:
    /// "You are somewhere in this circle (about 90 ft)." (UX-4 W4-15). `distance` is already in plain words.
    public static func caption(distance: String?) -> String {
        guard let distance, !distance.isEmpty else { return caption }
        return "You are somewhere in this circle (about \(distance))."
    }
    public static func shows(_ meters: Double?) -> Bool { (meters ?? 0) > minMeters }
}

/// Map search ranking (Android searchPlaces, UX-4 W4-12): what a place is beats what it is called, so "water" lists
/// drinking water before "Waterpark Shuttle stop". Nearest first within each group.
public enum PlaceSearch {
    /// Lowercased, accents off ("Café" matches "cafe").
    public static func norm(_ t: String) -> String { t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }

    static func words(_ t: String) -> [Substring] { t.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) }

    /// 0: a word of the kind starts with the query; 1: the name starts with it; 2: a word of the name does;
    /// 3: name or kind merely contain it; nil: no match.
    public static func tier(name: String, kind: String, query: String) -> Int? {
        let n = norm(query.trimmingCharacters(in: .whitespaces))
        if n.isEmpty { return nil }
        let nm = norm(name), k = norm(kind)
        if words(k).contains(where: { $0.hasPrefix(n) }) { return 0 }
        if nm.hasPrefix(n) { return 1 }
        if words(nm).contains(where: { $0.hasPrefix(n) }) { return 2 }
        if nm.contains(n) || k.contains(n) { return 3 }
        return nil
    }
}

/// The radio list on "Which one does your radio's screen show?" (Android namedFirst, UX-4 W4-11).
public enum RadioListOrder {
    /// "Very close" on the list (rssi above this).
    public static let veryClose = -60
    /// Named radios go first when the closest radio is a named one held right by the phone: a borrowed radio usually
    /// has a name, and below the codes it is under the fold on a small phone. Arguments are the signal strengths.
    public static func namedFirst(own: [Int], named: [Int]) -> Bool {
        guard let best = named.max() else { return false }
        return best > veryClose && best > (own.max() ?? Int.min)
    }
}
