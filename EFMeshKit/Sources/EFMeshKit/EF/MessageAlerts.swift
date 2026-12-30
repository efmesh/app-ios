import Foundation

/// What the phone shows for squad messages and direct messages while EF Mesh is in the background (STORE-READINESS
/// 1.2), the same rules and words as Android's MessageAlerts (app d5f1774). Pure, so the self-test covers it.
/// forest-chat and the radio default chat never notify: everyone at the festival is on them. Nor do your own
/// messages or the demo's.
public enum MessageAlerts {
    public enum Conversation: Hashable, Sendable {
        case channel(UInt32)
        case direct(UInt32)
    }

    public struct Alert: Equatable, Sendable {
        public let conversation: Conversation
        /// Stable per conversation ("ch:1", "dm:305419896"): the notification's identifier, so a new message replaces
        /// that conversation's notification instead of adding one, and what a tap opens.
        public let openKey: String
        /// "squad" or "direct": the notification's thread, so iOS groups them like Android's channels.
        public let thread: String
        public let title: String
        /// (who, what) per message, oldest first, at most `maxLines`.
        public let lines: [Line]
        /// All new messages in this conversation (may be more than the lines shown).
        public let count: Int
        public let date: Date

        public struct Line: Equatable, Sendable {
            public let who: String, text: String
            public init(who: String, text: String) { self.who = who; self.text = text }
        }

        /// The notification body: the last lines, "who: what" in a squad chat, just the words from one person.
        public var body: String {
            lines.map { conversation.isDirect ? $0.text : "\($0.who): \($0.text)" }.joined(separator: "\n")
        }
    }

    public static let maxLines = 5
    public static let threadSquad = "squad"
    public static let threadDirect = "direct"

    /// The conversation a message belongs to, if it should notify at all.
    public static func conversation(of m: ChatMessage, myNum: UInt32?, squadIndex: UInt32?, demo: Bool) -> Conversation? {
        if m.outgoing || demo { return nil }
        if let me = myNum, m.from == me { return nil }
        if m.isDirect { return myNum == nil || m.to == myNum ? .direct(m.from) : nil }
        guard let sq = squadIndex else { return nil }
        return m.channel == sq ? .channel(m.channel) : nil
    }

    public static func openKey(_ c: Conversation) -> String {
        switch c { case .channel(let i): return "ch:\(i)"; case .direct(let n): return "dm:\(n)" }
    }

    public static func parseOpenKey(_ k: String?) -> Conversation? {
        guard let parts = k?.split(separator: ":", maxSplits: 1), parts.count == 2, let n = UInt32(parts[1]) else { return nil }
        switch parts[0] { case "ch": return .channel(n); case "dm": return .direct(n); default: return nil }
    }

    /// Who a direct message is from, as the notification says it (PARITY-REVIEW X1, Android M8): a radio that isn't in
    /// the squad is marked, with its short id, so a stranger who named their radio like a squad friend can't pass as
    /// them on the lock screen.
    public static func dmSender(_ num: UInt32, name: (UInt32) -> String, squadMembers: Set<UInt32>) -> String {
        let n = name(num)
        if squadMembers.contains(num) { return n }
        return "\(n) (\(String(String(format: "%08x", num).suffix(4))), not in your squad)"
    }

    /// Direct-message alerts are rate-limited (Android M8): at most one per sender per `perSender` seconds and `perHour`
    /// in all. The rest stay in the conversation (they show with the next alert and in the app); they just don't ring.
    public struct DMLimit: Sendable {
        let perSender: TimeInterval, perHour: Int
        private var lastBySender: [UInt32: TimeInterval] = [:]
        private var recent: [TimeInterval] = []
        public init(perSender: TimeInterval = 60, perHour: Int = 10) { self.perSender = perSender; self.perHour = perHour }
        /// `at`: seconds on any steady clock.
        public mutating func allow(from: UInt32, at now: TimeInterval) -> Bool {
            recent.removeAll { now - $0 >= 3600 }
            if let last = lastBySender[from], now - last < perSender { return false }
            if recent.count >= perHour { return false }
            lastBySender[from] = now; recent.append(now)
            if lastBySender.count > 512 { lastBySender = lastBySender.filter { now - $0.value < perSender } }
            return true
        }
    }

    /// New messages -> one notification per conversation, newest conversation first. `squadMembers` (radio numbers)
    /// decides which direct-message senders are marked "not in your squad".
    public static func plan(_ unseen: [ChatMessage], myNum: UInt32?, squadIndex: UInt32?, squadName: String?,
                            squadMembers: Set<UInt32> = [], demo: Bool, name: (UInt32) -> String) -> [Alert] {
        var groups: [Conversation: [ChatMessage]] = [:]
        for m in unseen {
            if let c = conversation(of: m, myNum: myNum, squadIndex: squadIndex, demo: demo) { groups[c, default: []].append(m) }
        }
        return groups.map { c, msgs in
            let sorted = msgs.sorted { $0.date < $1.date }
            let title: String
            switch c {
            case .direct(let n): title = dmSender(n, name: name, squadMembers: squadMembers)
            case .channel: title = "Squad: \(squadName.flatMap { $0.isEmpty ? nil : $0 } ?? "your squad")"
            }
            return Alert(conversation: c, openKey: openKey(c), thread: c.isDirect ? threadDirect : threadSquad, title: title,
                         lines: sorted.suffix(maxLines).map { Alert.Line(who: name($0.from), text: c.isDirect ? $0.text : Meet.display($0.text)) },
                         count: sorted.count, date: sorted.last?.date ?? .distantPast)
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.openKey < $1.openKey }
    }

    /// "3 new messages from 2 chats", or nil when one conversation needs no summary.
    public static func summary(_ alerts: [Alert]) -> String? {
        guard alerts.count >= 2 else { return nil }
        return "\(alerts.reduce(0) { $0 + $1.count }) new messages from \(alerts.count) chats"
    }

    /// "3 new messages" under a conversation with more than one.
    public static func countLine(_ a: Alert) -> String? { a.count > 1 ? "\(a.count) new messages" : nil }

    // The in-app ask for notification permission, shown the first time someone comes back to EF Mesh after squad or
    // direct messages came in while it was in the background and the phone couldn't show them (Android's moment:
    // less intrusive than one more prompt at the end of setup).
    public static let askTitle = "Get a ping when your squad writes?"
    public static func askText(missed: Int) -> String {
        // One short sentence, so the ask doesn't fill the Chat tab at large text (UX-4 W4-16, Android's words).
        (missed == 1 ? "1 came in" : "\(missed) came in") + " while EF Mesh was closed."
    }
    public static let askAllow = "Turn on notifications"
    public static let askNotNow = "Not now"
    public static let askForGood = "Notifications are off for EF Mesh. Turn them on in Settings, Notifications, EF Mesh."
    public static let askSettings = "Open Settings"
}

extension MessageAlerts.Conversation {
    public var isDirect: Bool { if case .direct = self { return true } else { return false } }
}
