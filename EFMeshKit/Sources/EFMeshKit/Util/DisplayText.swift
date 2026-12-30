import Foundation

/// Text from other people's radios (names, squad names in links, message previews) as it may be shown.
public enum DisplayText {
    /// Characters that change how the text around them reads without being visible: bidi overrides and
    /// isolates (an RLO in a name can make "Maya: meet at gate 2" read differently), zero-width characters, and
    /// C0/C1 controls. Newlines and tabs become spaces.
    static func isHidden(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x00...0x1F, 0x7F...0x9F: return true           // C0, DEL, C1
        case 0x200B...0x200F: return true                     // zero-width space/joiners, LRM, RLM
        case 0x202A...0x202E: return true                     // LRE, RLE, PDF, LRO, RLO
        case 0x2060...0x2064, 0x2066...0x2069: return true    // word joiner, invisible operators, isolates
        case 0x061C, 0xFEFF: return true                      // Arabic letter mark, BOM / ZWNBSP
        default: return false
        }
    }

    /// Strip hidden characters, fold runs of whitespace to one space, trim, and clip to `maxBytes` of UTF-8 at a
    /// character boundary. ZWJ (U+200D) inside an emoji sequence is kept so family/flag emoji still render.
    public static func clean(_ s: String, maxBytes: Int? = nil) -> String {
        var out = String.UnicodeScalarView()
        let scalars = Array(s.unicodeScalars)
        for (i, u) in scalars.enumerated() {
            if u.value == 0x200D, i > 0, i + 1 < scalars.count,
               scalars[i - 1].properties.isEmoji, scalars[i + 1].properties.isEmoji, !isHidden(scalars[i - 1]) {
                out.append(u); continue
            }
            if u == "\n" || u == "\t" || u == "\r" { out.append(" "); continue }
            if isHidden(u) { continue }
            out.append(u)
        }
        var t = String(out).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if let maxBytes, t.utf8.count > maxBytes { t = TextLimits.clip(t, bytes: maxBytes) }
        return t
    }
}

/// What the connection log may say when someone shares it.
public enum RadioLog {
    /// The firmware logs message text (TextMessageModule "Received text msg ... msg=..."): drop what follows
    /// `msg=` and any line that quotes a text payload.
    public static func redacted(_ lines: [String]) -> [String] {
        lines.map { l in
            if let r = l.range(of: "msg=", options: .caseInsensitive) { return String(l[..<r.upperBound]) + "(text left out)" }
            if l.range(of: "text msg", options: .caseInsensitive) != nil || l.range(of: "payload", options: .caseInsensitive) != nil {
                return "(a radio log line about a message, left out)"
            }
            return l
        }
    }
}
