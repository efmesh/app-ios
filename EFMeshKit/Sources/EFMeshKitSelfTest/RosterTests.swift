import Foundation
import EFMeshKit
import MeshtasticProtos

/// Squad membership by "last heard on the squad" (TROUBLESHOOT-AUDIT P1 / G3), as packet sequences.
func rosterTests() async {
    section("squad roster (packet sequences)")
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    let exact = RadioPosition(latitude: 43.5225, longitude: -86.3667, precisionBits: 32, time: t0)
    let rough = RadioPosition(latitude: 43.5300, longitude: -86.3700, precisionBits: 19, time: t0.addingTimeInterval(60))
    let sky: UInt32 = 0x0BAD_F00D, ash: UInt32 = 0x0000_A5A5, stranger: UInt32 = 0x0000_5555
    var u = User(); u.longName = "Sky"; u.shortName = "SK"

    var r = SquadRoster()
    r.heard(sky, onSquad: true, at: t0)
    eq(r.current(now: t0).count, 0, "no squad tied yet: nobody counts")
    r.follow(squadID: "Owls#1")
    r.heard(sky, onSquad: true, position: exact, user: u, at: t0)
    r.heard(stranger, onSquad: false, position: rough, at: t0)
    eq(r.current(now: t0).map(\.num), [sky], "only the squad channel makes a member")
    // Later packets via forest-chat and the default chat: still a member, exact spot kept.
    r.heard(sky, onSquad: false, position: rough, at: t0.addingTimeInterval(60))
    var nodeinfo = User(); nodeinfo.longName = "Sky Blue"; nodeinfo.shortName = "SB"
    r.heard(sky, onSquad: false, user: nodeinfo, at: t0.addingTimeInterval(120))
    let m = r.current(now: t0.addingTimeInterval(130)).first
    eq(m?.num, sky, "member after a rough copy and a name broadcast")
    eq(m?.squadPosition?.precisionBits, 32, "exact squad spot not replaced by the rough copy")
    eq(m?.squadPosition?.latitude, 43.5225, "exact squad latitude kept")
    eq(m?.squadPositionAt, t0, "squad spot keeps its own age")
    eq(m?.lastHeard, t0.addingTimeInterval(120), "last heard counts every channel")
    eq(m?.lastHeardOnSquad, t0, "last heard on squad only counts the squad")
    eq(m?.longName, "Sky Blue", "name from the name broadcast")

    // A newer exact squad position replaces it; an older one (late, out of order) doesn't.
    let newer = RadioPosition(latitude: 43.5230, longitude: -86.3660, precisionBits: 32, time: t0.addingTimeInterval(300))
    r.heard(sky, onSquad: true, position: newer, at: t0.addingTimeInterval(300))
    eq(r.members[sky]?.squadPosition?.latitude, 43.5230, "newer exact squad spot taken")
    let older = RadioPosition(latitude: 43.0, longitude: -86.0, precisionBits: 32, time: t0.addingTimeInterval(10))
    r.heard(sky, onSquad: true, position: older, at: t0.addingTimeInterval(310))
    eq(r.members[sky]?.squadPosition?.latitude, 43.5230, "older squad spot arriving late ignored")
    // A rough position on the squad channel (precision turned down) is not an exact spot.
    let squadRough = RadioPosition(latitude: 44.0, longitude: -86.0, precisionBits: 19, time: t0.addingTimeInterval(400))
    r.heard(sky, onSquad: true, position: squadRough, at: t0.addingTimeInterval(400))
    eq(r.members[sky]?.squadPosition?.latitude, 43.5230, "19-bit position on the squad not taken as exact")
    eq(r.members[sky]?.lastHeardOnSquad, t0.addingTimeInterval(400), "but it still counts as heard on the squad")
    // Precision 0 (older firmware, not set) counts as exact.
    var r0 = SquadRoster(); r0.follow(squadID: "A#1")
    r0.heard(ash, onSquad: true, position: RadioPosition(latitude: 1, longitude: 2, precisionBits: 0, time: t0), at: t0)
    check(r0.members[ash]?.squadPosition != nil, "precision 0 on the squad = exact")

    // Festival window: a friend off overnight stays; after the window they drop.
    let day = 24 * 3600.0
    check(r.isMember(sky, now: t0.addingTimeInterval(400 + 1 * day)), "member a day later")
    check(r.isMember(sky, now: t0.addingTimeInterval(400 + 6.9 * day)), "member 6.9 days later")
    check(!r.isMember(sky, now: t0.addingTimeInterval(400 + 7.1 * day)), "not a member after the 7-day window")
    // Being heard on forest-chat only doesn't renew membership.
    var rw = r
    rw.heard(sky, onSquad: false, at: t0.addingTimeInterval(6 * day))
    check(!rw.isMember(sky, now: t0.addingTimeInterval(400 + 7.1 * day)), "forest-chat packets don't renew membership")
    var rp = r; rp.prune(now: t0.addingTimeInterval(8 * day))
    eq(rp.members.count, 0, "prune drops members past the window")

    // Another squad: a new roster. No squad (mid-download): kept.
    var rs = r
    rs.follow(squadID: nil)
    eq(rs.members.count, 1, "no squad on the radio: roster kept")
    rs.follow(squadID: "Owls#1")
    eq(rs.members.count, 1, "same squad: kept")
    rs.follow(squadID: "owls#1")
    eq(rs.members.count, 0, "another squad (capitals differ): starts empty")

    // Order: most recently heard first.
    var ro = SquadRoster(); ro.follow(squadID: "S#1")
    ro.heard(ash, onSquad: true, at: t0)
    ro.heard(sky, onSquad: true, at: t0.addingTimeInterval(5))
    ro.heard(ash, onSquad: false, at: t0.addingTimeInterval(10))
    eq(ro.current(now: t0.addingTimeInterval(20)).map(\.num), [ash, sky], "most recently heard (any channel) first")

    // Persisted: JSON round trip.
    let data = try? JSONEncoder().encode(r)
    let back = data.flatMap { try? JSONDecoder().decode(SquadRoster.self, from: $0) }
    eq(back, r, "roster survives a JSON round trip")

    // The squad identity: name and key, capitals count; never the key in the clear.
    var c1 = Channel(); c1.settings.name = "Owls"; c1.settings.psk = Data(repeating: 7, count: 32)
    var c2 = c1; c2.settings.name = "owls"
    var c3 = c1; c3.settings.psk = Data(repeating: 8, count: 32)
    check(SquadRoster.id(of: c1) != SquadRoster.id(of: c2), "squad id: capitals count")
    check(SquadRoster.id(of: c1) != SquadRoster.id(of: c3), "squad id: key counts")
    check(!SquadRoster.id(of: c1).contains(B64.encode(c1.settings.psk)), "squad id doesn't hold the key")

    await rosterSessionTest()
}

/// The same rules through a RadioSession: node database seed, live packets, reconnect, seed from storage.
func rosterSessionTest() async {
    section("squad roster (session)")
    let radio = FakeRadio.fresh28()
    var sq = Channel(); sq.index = 1; sq.role = .secondary
    sq.settings.name = "Owls"; sq.settings.psk = Data(repeating: 3, count: 32); sq.settings.moduleSettings.positionPrecision = 32
    radio.channels[1] = sq
    var fc = Channel(); fc.index = 2; fc.role = .secondary
    fc.settings.name = "forest-chat"; fc.settings.psk = (try? B64.decode(EF.forestChatKeyB64)) ?? Data(); fc.settings.moduleSettings.positionPrecision = 19
    radio.channels[2] = fc
    let sky: UInt32 = 0x0BAD_F00D, ash: UInt32 = 0x0000_A5A5, rob: UInt32 = 0x0000_0B0B
    let spot = RadioPosition(latitude: 43.5225, longitude: -86.3667)
    radio.peers = [
        FakeRadio.Peer(num: sky, longName: "Sky", shortName: "SK", position: spot, channel: 1, minutesAgo: 2),
        FakeRadio.Peer(num: rob, longName: "Rob", shortName: "RB", position: nil, channel: 2, minutesAgo: 1),
    ]
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05)
    do {
        try await within(5, "connect") { try await s.connect() }
        var st = await s.state
        eq(st.squadMembers().map(\.num), [sky], "node database: last heard on the squad = member; forest-chat only = not")
        eq(st.squadMembers().first?.radioPosition?.precisionBits, 32, "node database exact spot kept")

        // Sky's next packets come via forest-chat (rough copy) and the default chat (name broadcast).
        radio.peerPosition(RadioPosition(latitude: 43.6, longitude: -86.4, precisionBits: 19), from: sky, channel: 2)
        radio.peerAnnounces(longName: "Sky", shortName: "SK", from: sky, channel: 0)
        // Ash is heard on the squad for the first time with an exact spot, then a rough copy.
        radio.peerPosition(RadioPosition(latitude: 43.51, longitude: -86.36, precisionBits: 32), from: ash, channel: 1)
        radio.peerPosition(RadioPosition(latitude: 43.70, longitude: -86.50, precisionBits: 19), from: ash, channel: 2)
        try? await Task.sleep(nanoseconds: 200_000_000)
        st = await s.state
        let members = st.squadMembers()
        eq(Set(members.map(\.num)), [sky, ash], "Sky stays a member after packets on other channels; Ash joins")
        eq(st.nodes[sky]?.channel, 0, "(the radio's own record says the last packet came on channel 0)")
        let skyM = members.first { $0.num == sky }
        eq(skyM?.radioPosition?.latitude, 43.5225, "map dot = Sky's exact squad spot, not the rough copy")
        eq(st.nodes[sky]?.radioPosition?.precisionBits, 19, "(the radio's own record holds the rough copy)")
        let ashM = members.first { $0.num == ash }
        eq(ashM?.radioPosition.map { ($0.latitude * 100).rounded() / 100 }, 43.51, "Ash's dot is the squad spot")
        check(skyM?.lastHeardDate.map { Date().timeIntervalSince($0) < 30 } ?? false, "Sky last heard now (any channel)")
        check(skyM.flatMap { $0.radioPosition?.time }.map { Date().timeIntervalSince($0) > 60 } ?? false, "Sky's spot keeps its age (2 min)")

        // Reconnect (radio restart): the roster stays.
        await s.disconnect()
        let s2 = RadioSession(transport: radio)
        await s2.seedRoster(st.roster)
        radio.peers = []
        try await within(5, "reconnect") { try await s2.connect() }
        eq(Set((await s2.state).squadMembers().map(\.num)), [sky, ash], "seeded roster kept across a new session with an empty node list")
        eq((await s2.state).squadMembers().first { $0.num == ash }?.user.longName, "", "Ash had no name yet")

        // Joining another squad starts a new roster.
        var other = sq; other.settings.name = "Bats"; other.settings.psk = Data(repeating: 4, count: 32)
        try await s2.apply([RadioSession.write(setChannel: other)], transaction: false)
        eq((await s2.state).squadMembers().count, 0, "another squad: the old members are gone")
        await s2.disconnect()
    } catch {
        check(false, "roster session", "\(error)")
    }
}
