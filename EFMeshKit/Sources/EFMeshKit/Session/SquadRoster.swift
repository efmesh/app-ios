import Foundation
import MeshtasticProtos

/// Who is in the squad, by what we have heard on the squad channel (TROUBLESHOOT-AUDIT P1, gap G3).
///
/// A radio counts as a squad member when ANY packet from it came on the squad channel within the festival
/// window, not by the channel of its last packet: a friend's name broadcast, health report or forest-chat rough
/// copy must not make them drop out of the squad. Their exact squad position is kept apart from rough positions,
/// with the time it was heard, so the map keeps the exact dot (and its age) when later packets come via
/// forest-chat. Persisted by the app (Codable), one roster per squad: joining another squad starts its own, and going
/// back to an earlier squad brings its friends back (PARITY-REVIEW B29, as Android).
public struct SquadRoster: Codable, Sendable, Equatable {
    /// How long a radio stays a squad member after it was last heard on the squad: a festival week
    /// (early arrival to the last day), so a friend whose radio was off overnight is still listed.
    public static let festivalWindow: TimeInterval = 7 * 24 * 3600

    public struct Member: Codable, Sendable, Equatable {
        public var num: UInt32
        /// Last packet of any kind on the squad channel.
        public var lastHeardOnSquad: Date
        /// Last packet on any channel (for "last heard" and "heard recently").
        public var lastHeard: Date
        public var longName: String
        public var shortName: String
        /// The newest exact position heard on the squad channel, and when it was heard.
        public var squadPosition: RadioPosition?
        public var squadPositionAt: Date?
    }

    /// Which squad (name + key fingerprint, never the key itself). Empty = not tied to a squad yet.
    public private(set) var squadID: String
    public private(set) var members: [UInt32: Member]

    /// The other squads this phone was in, each with its members, so going back to one keeps its friends (B29).
    private var kept: [String: [UInt32: Member]] = [:]
    /// Most other squads kept (the oldest-heard one goes first).
    public static let maxKeptSquads = 8
    public var keptSquads: Int { kept.count }

    public init(squadID: String = "", members: [UInt32: Member] = [:]) {
        self.squadID = squadID; self.members = members
    }

    enum CodingKeys: String, CodingKey { case squadID, members, kept }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        squadID = try c.decode(String.self, forKey: .squadID)
        members = try c.decode([UInt32: Member].self, forKey: .members)
        kept = try c.decodeIfPresent([String: [UInt32: Member]].self, forKey: .kept) ?? [:] // older builds: none
    }

    /// The identity of a squad channel: its name and a fingerprint of its key (FNV-1a 64, not a secret).
    public static func id(of ch: Channel) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in ch.settings.psk { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return ch.settings.name + "#" + String(h, radix: 16)
    }

    /// Tie the roster to the squad now on the radio. Another squad: start empty. No squad: keep it (a radio
    /// mid-download or a different radio with no squad must not wipe what we knew).
    public mutating func follow(squadID id: String?) {
        guard let id, !id.isEmpty, id != squadID else { return }
        if !squadID.isEmpty, !members.isEmpty { kept[squadID] = members }
        squadID = id
        members = kept.removeValue(forKey: id) ?? [:]
        while kept.count > Self.maxKeptSquads, let oldest = kept.min(by: {
            ($0.value.values.map(\.lastHeard).max() ?? .distantPast) < ($1.value.values.map(\.lastHeard).max() ?? .distantPast)
        })?.key { kept.removeValue(forKey: oldest) }
    }

    /// One packet (or a node-database record) from `num`. `onSquad`: it came on the squad channel.
    /// `position`: a position it carried, if any. Positions only count as the squad position when they came on
    /// the squad channel and are exact (precision 32, or 0 = not set by older firmware); a newer-or-equal exact
    /// squad position is never replaced by an older one or by a rough copy.
    public mutating func heard(_ num: UInt32, onSquad: Bool, position: RadioPosition? = nil, user: User? = nil, at date: Date) {
        if var m = members[num] {
            m.lastHeard = max(m.lastHeard, date)
            if onSquad { m.lastHeardOnSquad = max(m.lastHeardOnSquad, date) }
            if let user { m.longName = user.longName; m.shortName = user.shortName }
            if onSquad, let p = position, Self.isExact(p) { Self.offer(p, at: date, to: &m) }
            members[num] = m
        } else {
            // Only the squad channel makes someone a member.
            guard onSquad, !squadID.isEmpty else { return }
            var m = Member(num: num, lastHeardOnSquad: date, lastHeard: date, longName: user?.longName ?? "", shortName: user?.shortName ?? "")
            if let p = position, Self.isExact(p) { Self.offer(p, at: date, to: &m) }
            members[num] = m
        }
    }

    /// A name update from any channel (names are public): kept for members only.
    public mutating func named(_ num: UInt32, _ user: User) {
        guard var m = members[num] else { return }
        m.longName = user.longName; m.shortName = user.shortName
        members[num] = m
    }

    static func isExact(_ p: RadioPosition) -> Bool { p.precisionBits == 32 || p.precisionBits == 0 }

    private static func offer(_ p: RadioPosition, at date: Date, to m: inout Member) {
        let t = p.time ?? date
        if let old = m.squadPosition, let oldAt = old.time ?? m.squadPositionAt, oldAt > t { return }
        m.squadPosition = p
        m.squadPositionAt = date
    }

    /// Members heard on the squad within the window, most recently heard first.
    public func current(now: Date = Date(), window: TimeInterval = SquadRoster.festivalWindow) -> [Member] {
        members.values.filter { now.timeIntervalSince($0.lastHeardOnSquad) <= window }
            .sorted { $0.lastHeard != $1.lastHeard ? $0.lastHeard > $1.lastHeard : $0.num < $1.num }
    }

    public func isMember(_ num: UInt32, now: Date = Date()) -> Bool {
        members[num].map { now.timeIntervalSince($0.lastHeardOnSquad) <= Self.festivalWindow } ?? false
    }

    /// Drop members older than the window (keeps the stored roster small).
    public mutating func prune(now: Date = Date()) {
        members = members.filter { now.timeIntervalSince($0.value.lastHeardOnSquad) <= Self.festivalWindow }
    }
}


extension RadioState {
    /// The squad: the first enabled private channel (exact position), as the app shows it.
    public var squadChannel: Channel? { channelList.first { $0.role != .disabled && EF.classify($0) == .squad } }

    /// The slot a direct message goes out on: the squad's (Lead decision after PARITY-REVIEW B2, spec/PROTOCOL.md
    /// "Direct messages"). The radio uses PKI when both radios have keys; before they have swapped them it falls back
    /// to this channel's key, which is then the squad's secret, never the public default key everyone has (slot 0).
    /// No squad: no direct messages (nil).
    public var dmChannel: UInt32? { squadChannel?.slot }

    /// Squad members as NodeInfo for the screens: the radio's own record where it has one (names, battery),
    /// with the exact squad position in place of whatever position came last, and last heard on any channel.
    public func squadMembers(now: Date = Date()) -> [NodeInfo] {
        roster.current(now: now).compactMap { m in
            if m.num == myNodeNum { return nil }
            var n = nodes[m.num] ?? { var x = NodeInfo(); x.num = m.num; return x }()
            if n.user.longName.isEmpty && n.user.shortName.isEmpty {
                n.user.longName = m.longName; n.user.shortName = m.shortName
            }
            n.lastHeard = max(n.lastHeard, Safe.epoch(m.lastHeard))
            if let p = m.squadPosition, var q = p.protobuf() {
                q.precisionBits = 32
                q.time = Safe.epoch(p.time ?? m.squadPositionAt ?? m.lastHeardOnSquad)
                n.position = q
            } else {
                // No exact squad spot yet: no dot rather than a rough copy passed off as the squad's.
                n.clearPosition()
            }
            return n
        }
    }

    /// Update the roster from one packet heard by the radio.
    mutating func rosterHeard(_ p: MeshPacket, decoded d: DataMessage, at date: Date) {
        guard p.from != myNodeNum, p.from != 0 else { return }
        roster.follow(squadID: squadChannel.map(SquadRoster.id(of:)))
        let onSquad = squadChannel?.slot.map { $0 == p.channel } ?? false
        var pos: RadioPosition?
        var user: User?
        switch d.portnum {
        case .positionApp: pos = (try? Position(serializedBytes: d.payload)).flatMap(RadioPosition.init)
        case .nodeinfoApp: user = try? User(serializedBytes: d.payload)
        default: break
        }
        if user == nil, let u = nodes[p.from]?.user, !u.longName.isEmpty || !u.shortName.isEmpty { user = u }
        roster.heard(p.from, onSquad: onSquad, position: pos, user: user, at: date)
    }

    /// Seed from the radio's node database: its `channel` is the channel the node was last heard on.
    mutating func rosterFromNodeDB(_ n: NodeInfo) {
        guard n.num != myNodeNum, n.lastHeard > 0, let sq = squadChannel, let slot = sq.slot, n.channel == slot else { return }
        roster.follow(squadID: SquadRoster.id(of: sq))
        let at = Date(timeIntervalSince1970: TimeInterval(n.lastHeard))
        roster.heard(n.num, onSquad: true, position: n.radioPosition, user: n.user, at: at)
    }
}
