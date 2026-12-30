import Foundation

/// A meeting point: where, and optionally the place's name and a short note ("at 9").
public struct MeetPoint: Equatable, Hashable, Sendable, Codable {
    public let lat: Double, lon: Double
    public let place: String?, note: String?
    public init(lat: Double, lon: Double, place: String? = nil, note: String? = nil) {
        self.lat = lat; self.lon = lon; self.place = place; self.note = note
    }
}

/// The squad's current meeting point: the point, the message it came in, and the key "Done" remembers.
public struct ActiveMeet: Equatable, Sendable {
    public let point: MeetPoint
    public let message: ChatMessage
    public let fromName: String
    public var key: String { Meet.key(message) }
    public var words: String { Meet.words(point) }
}

/// What became of a meet message in the chat: the active one, or why it isn't on the map any more.
public enum MeetState: Sendable, Equatable { case active, replaced, expired, done }

/// A named spot on the year's map, for naming a long-pressed point.
public struct MeetPlace: Sendable, Equatable {
    public let name: String, lat: Double, lon: Double
    public init(name: String, lat: Double, lon: Double) { self.name = name; self.lat = lat; self.lon = lon }
}

/// "Meet here" (efmesh-app spec/PROTOCOL.md, addendum "Meet here"): a meeting point sent as an ordinary squad text,
/// so the official app shows "📍 Meet at Sherwood Court (at 9) efm:43.52775,-86.36333". Same grammar, channel rule,
/// expiry and words as Android's Meet (app 2b7482b), byte for byte.
public enum Meet {
    public static let pin = "\u{1F4CD}" // ROUND PUSHPIN, no U+FE0F
    public static let tag = "efm:"
    public static let maxNameBytes = 48
    public static let maxNoteBytes = 32
    /// The longest a meet text can be: 4 + " Meet at " + 48 + " (" + 32 + ")" + " efm:" + 9 + "," + 10.
    public static let maxBytes = 121
    public static let expiresAfter: TimeInterval = 6 * 3600
    /// A long-press or "Meet here" takes the name of a place this close, if the name is unique on the map.
    public static let nameWithinMeters = 75.0

    private static let word = "[^\\u0000-\\u0020()\\u007F-\\u009F]+"
    private static let part = "\(word)(?: \(word))*"
    // \A and \z: ICU's $ would also match before a final newline.
    private static let grammar = try! NSRegularExpression(pattern:
        "\\A\(pin) Meet (?:here|at (\(part)))(?: \\((\(part))\\))? efm:(-?(?:0|[1-9][0-9]?)\\.[0-9]{5}),(-?(?:0|[1-9][0-9]{0,2})\\.[0-9]{5})\\z")

    /// The text to send. Name and note are cleaned and cut to fit; coordinates get exactly 5 decimals.
    public static func format(_ p: MeetPoint) -> String {
        let name = clean(p.place, maxBytes: maxNameBytes), note = clean(p.note, maxBytes: maxNoteBytes)
        var s = pin + " Meet " + (name.map { "at \($0)" } ?? "here")
        if let note { s += " (\(note))" }
        s += " " + tag + coord(min(90, max(-90, p.lat))) + "," + coord(wrapLon(p.lon))
        return s
    }

    /// The meeting point in `text`, or nil when it isn't exactly a meet text (then it's an ordinary message).
    public static func parse(_ text: String) -> MeetPoint? {
        if text.utf8.count > maxBytes { return nil }
        let ns = text as NSString
        guard let m = grammar.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let name = group(1).flatMap { $0.isEmpty ? nil : $0 }, note = group(2).flatMap { $0.isEmpty ? nil : $0 }
        if let name, name.utf8.count > maxNameBytes || name.lowercased().contains(tag) { return nil }
        if let note, note.utf8.count > maxNoteBytes || note.lowercased().contains(tag) { return nil }
        guard let a = group(3), let b = group(4), let lat = Double(a), let lon = Double(b) else { return nil }
        guard (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else { return nil }
        return MeetPoint(lat: lat, lon: lon, place: name, note: note)
    }

    /// What people read: "Meet at Sherwood Court (at 9)" or "Meet here".
    public static func words(_ p: MeetPoint) -> String {
        (p.place.map { "Meet at \($0)" } ?? "Meet here") + (p.note.map { " (\($0))" } ?? "")
    }

    /// A message's text as the app shows it (chat list, notification): a meet text without the pin and tag.
    public static func display(_ text: String) -> String { parse(text).map(words) ?? text }

    /// A message's words wherever it is listed: meet words on the squad channel, the text as sent anywhere else.
    public static func shown(_ m: ChatMessage, squadIndex: UInt32?) -> String {
        fromSquad(m, squadIndex: squadIndex) ? display(m.text) : m.text
    }

    /// The confirm sheet's question: "Send to Glowworms: Meet at Sherwood Court?" ("this spot" without a name).
    public static func question(squad: String, place: String?) -> String {
        "Send to \(squad): Meet at \(clean(place, maxBytes: maxNameBytes) ?? "this spot")?"
    }

    /// Only broadcasts on the squad channel count: never forest-chat, the default chat, other channels or DMs.
    public static func fromSquad(_ m: ChatMessage, squadIndex: UInt32?) -> Bool {
        guard let sq = squadIndex else { return false }
        return !m.isDirect && m.channel == sq
    }

    public static func key(_ m: ChatMessage) -> String {
        "\(m.from):\(m.packetID):\(Int64((m.date.timeIntervalSince1970 * 1000).rounded()))"
    }

    private static func newest(_ messages: [ChatMessage], squadIndex: UInt32?) -> (MeetPoint, ChatMessage)? {
        var best: (MeetPoint, ChatMessage)?
        for m in messages where fromSquad(m, squadIndex: squadIndex) {
            guard let p = parse(m.text) else { continue }
            if best == nil || m.date > best!.1.date { best = (p, m) }
        }
        return best
    }

    /// The newest meet text on the squad channel, unless it expired or this phone marked it done.
    public static func active(_ messages: [ChatMessage], squadIndex: UInt32?, now: Date, done: Set<String> = [],
                              name: (ChatMessage) -> String) -> ActiveMeet? {
        guard let (p, m) = newest(messages, squadIndex: squadIndex) else { return nil }
        if now.timeIntervalSince(m.date) >= expiresAfter || done.contains(key(m)) { return nil }
        return ActiveMeet(point: p, message: m, fromName: name(m))
    }

    /// For a meet bubble: is this the one on the map, or why not. Nil when `m` isn't a squad meet text.
    public static func state(_ m: ChatMessage, in messages: [ChatMessage], squadIndex: UInt32?, now: Date, done: Set<String>) -> MeetState? {
        guard fromSquad(m, squadIndex: squadIndex), parse(m.text) != nil else { return nil }
        if let n = newest(messages, squadIndex: squadIndex), key(n.1) != key(m) { return .replaced }
        if now.timeIntervalSince(m.date) >= expiresAfter { return .expired }
        if done.contains(key(m)) { return .done }
        return .active
    }

    /// The line under a meet bubble that is no longer on the map.
    public static func stateWords(_ s: MeetState) -> String? {
        switch s {
        case .active: return nil
        case .replaced: return "Replaced by a newer meeting point."
        case .expired: return "Over: more than 6 hours ago."
        case .done: return "Done. Not on your map any more."
        }
    }

    /// The name a long-pressed spot gets: the nearest place within 75 m whose name appears once on the map.
    public static func nearestName(_ places: [MeetPlace], lat: Double, lon: Double) -> String? {
        var counts: [String: Int] = [:]
        for p in places { counts[p.name, default: 0] += 1 }
        return places.filter { counts[$0.name] == 1 }
            .map { ($0, distanceMeters(lat, lon, $0.lat, $0.lon)) }
            .filter { $0.1 <= nameWithinMeters }
            .min { $0.1 < $1.1 }?.0.name
    }

    /// Great-circle distance in metres (haversine, mean earth radius).
    public static func distanceMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6_371_008.8, d = Double.pi / 180
        let dLat = (lat2 - lat1) * d, dLon = (lon2 - lon1) * d
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * d) * cos(lat2 * d) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    /// What may go in a name or note: "X (Y)" becomes "X, Y", other brackets and control characters go, "efm:" goes,
    /// spaces fold into one, and the result is cut at a character boundary to `maxBytes`. Empty -> nil.
    public static func clean(_ s: String?, maxBytes: Int) -> String? {
        guard let s else { return nil }
        var t = s.replacingOccurrences(of: " (", with: ", ").replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        var kept = String.UnicodeScalarView()
        for u in t.unicodeScalars {
            let v = u.value
            if (v <= 0x1F || (0x7F...0x9F).contains(v)) && u != "\t" && u != "\n" { continue }
            kept.append(u)
        }
        t = String(kept)
        // Bidi overrides, isolates and zero-width characters too (PARITY-REVIEW B37, Android's SafeText.name).
        t = DisplayText.clean(t)
        t = t.replacingOccurrences(of: "efm:", with: "", options: .caseInsensitive)
        t = t.replacingOccurrences(of: "[ \\t\\n\\u000B\\f\\r]+", with: " ", options: .regularExpression)
        t = trimCommas(t)
        while t.utf8.count > maxBytes {
            var u = t.unicodeScalars; u.removeLast(); t = String(u)
        }
        t = trimCommas(t)
        return t.isEmpty ? nil : t
    }

    private static func trimCommas(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix(",") { t.removeLast() }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func wrapLon(_ lon: Double) -> Double {
        (-180.0...180.0).contains(lon) ? lon : ((lon + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
    }

    /// Exactly 5 decimals, "." whatever the locale (the binary value rounded, as Android's BigDecimal HALF_UP).
    private static func coord(_ v: Double) -> String {
        let s = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v)
        return s == "-0.00000" ? "0.00000" : s
    }
}
