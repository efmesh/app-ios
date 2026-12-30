import Foundation

/// A text's delivery state (spec/PROTOCOL.md "Delivery states"). Direct messages: sent, delivered (the addressee's own
/// radio acked) or notDelivered. Squad and forest-chat texts (broadcasts) have no addressee to ack them: heard (our radio
/// heard another radio repeat it), notRepeated (the radio gave up hearing no repeat; friends nearby may still have it) or
/// notSent (the radio refused it), never notDelivered. Same states and words as Android.
public enum Delivery: String, Sendable, Codable {
    case sending, sent, delivered, notDelivered, heard, notRepeated, notSent

    /// The status a person sees: at most five phrases (Lead decision after UX-4, Android PlainWords.delivery): sending…,
    /// sent, heard by another radio, delivered (DMs), not sent / not delivered (with the reason under it). A squad text no
    /// radio repeated is "sent": it went out, and friends close by may have it; the detail is `quietNote`, small text.
    public var words: String {
        switch self {
        case .sending: return "sending\u{2026}" // from the hand-over until the radio takes it (W9-SENT)
        case .sent, .notRepeated: return "sent"
        case .delivered: return "delivered"
        case .notDelivered: return "not delivered"
        case .heard: return "heard by another radio"
        case .notSent: return "not sent"
        }
    }

    /// The quiet line under a "sent" squad text that no other radio repeated, with "Why?" beside it (not a status).
    public var quietNote: String? { self == .notRepeated ? "no radio nearby repeated this" : nil }

    /// Every status phrase there is: the Lead's five (not sent and not delivered count as one).
    public static let statusPhrases = ["sending\u{2026}", "sent", "heard by another radio", "delivered", "not sent", "not delivered"]

    /// Red, with the reason and Send again: a DM not delivered, or a squad/forest-chat text the radio refused.
    public var isFailure: Bool { self == .notDelivered || self == .notSent }

    /// The small link beside the quiet "no radio nearby repeated this", to Why can't my squad hear or see me.
    public static let whyLink = "Why?"
}

public struct ChatMessage: Identifiable, Sendable, Hashable, Codable {
    public static let broadcast: UInt32 = 0xFFFF_FFFF

    /// Stays the same when a refused text is sent once more under a new packet id (one bubble).
    public var id: String { "\(from)-\(firstPacketID ?? packetID)" }
    /// The packet id now: a resend after RATE_LIMIT_EXCEEDED gives the bubble a new one.
    public internal(set) var packetID: UInt32
    public let firstPacketID: UInt32?
    public let from: UInt32
    public let to: UInt32
    public let channel: UInt32
    public let text: String
    public let date: Date
    public let outgoing: Bool
    public var delivery: Delivery
    public var failure: String?

    public var isDirect: Bool { to != Self.broadcast }

    public init(packetID: UInt32, from: UInt32, to: UInt32, channel: UInt32, text: String, date: Date, outgoing: Bool, delivery: Delivery, failure: String? = nil) {
        self.packetID = packetID; self.firstPacketID = packetID; self.from = from; self.to = to; self.channel = channel; self.text = text
        self.date = date; self.outgoing = outgoing; self.delivery = delivery; self.failure = failure
    }
}

/// Text limits. Meshtastic apps cap a text at 200 bytes of UTF-8.
public enum TextLimits {
    public static let messageBytes = 200
    /// mesh.options allows 39, but 2.8.4 firmware cuts the long name to 24 bytes (spec/PROTOCOL.md).
    public static let longNameBytes = 24
    public static let shortNameBytes = 4

    public static func bytes(_ s: String) -> Int { s.utf8.count }

    /// Cut to at most `max` UTF-8 bytes without splitting a character.
    public static func clip(_ s: String, bytes max: Int) -> String {
        var out = ""
        for ch in s {
            if (out + String(ch)).utf8.count > max { break }
            out.append(ch)
        }
        return out
    }

    /// The short name made from a long name: initials of up to four words, else the first letters.
    public static func autoShortName(_ longName: String) -> String {
        let words = longName.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).filter { !$0.isEmpty }
        let raw: String
        if words.count >= 2 { raw = words.prefix(4).compactMap { $0.first.map(String.init) }.joined() }
        else { raw = String(longName.trimmingCharacters(in: .whitespaces).prefix(4)) }
        return clip(raw, bytes: shortNameBytes)
    }
}

/// How much chat the app keeps in memory (PARITY-REVIEW B18, Android's numbers): 500 per conversation, 5000 in all,
/// oldest first, and over the total the chats that aren't the squad's lose theirs first.
public enum ChatHistory {
    public static let perConversation = 500
    public static let total = 5000

    /// `messages` in arrival order; `me` = our radio (a DM's conversation is the other radio).
    public static func capped(_ messages: [ChatMessage], squadSlot: UInt32?, me: UInt32?,
                              perConversation: Int = perConversation, total: Int = total) -> [ChatMessage] {
        func key(_ m: ChatMessage) -> String {
            m.isDirect ? "dm:\(m.from == me ? m.to : m.from)" : "ch:\(m.channel)"
        }
        var count: [String: Int] = [:]
        for m in messages { count[key(m), default: 0] += 1 }
        var drop = Set<Int>()
        var over = count.mapValues { max(0, $0 - perConversation) }
        for (i, m) in messages.enumerated() { let k = key(m); if over[k, default: 0] > 0 { over[k]! -= 1; drop.insert(i) } }
        var extra = messages.count - drop.count - total
        if extra > 0 {
            for (i, m) in messages.enumerated() where extra > 0 && !drop.contains(i) && !(!m.isDirect && m.channel == squadSlot) {
                drop.insert(i); extra -= 1
            }
            for i in messages.indices where extra > 0 && !drop.contains(i) { drop.insert(i); extra -= 1 }
        }
        return drop.isEmpty ? messages : messages.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }
}
