import Foundation
import EFMeshKit

/// "Meet here" wire format (efmesh-app spec/PROTOCOL.md addendum), channel rule, expiry and replace: the same cases as
/// Android's MeetTest.
func meetTests() {
    section("meet here (wire format)")
    func P(_ lat: Double, _ lon: Double, _ place: String? = nil, _ note: String? = nil) -> MeetPoint {
        MeetPoint(lat: lat, lon: lon, place: place, note: note)
    }
    eq(Meet.format(P(43.527753, -86.363327, "Sherwood Court", "at 9")), "📍 Meet at Sherwood Court (at 9) efm:43.52775,-86.36333", "spec example 1")
    eq(Meet.format(P(43.522282, -86.364371, "Ranch Arena")), "📍 Meet at Ranch Arena efm:43.52228,-86.36437", "spec example 2")
    eq(Meet.format(P(43.5208, -86.3668, nil, "at 9")), "📍 Meet here (at 9) efm:43.52080,-86.36680", "spec example 3")
    eq(Meet.format(P(43.5208, -86.3668)), "📍 Meet here efm:43.52080,-86.36680", "spec example 4")
    eq(Array(Meet.format(P(0, 0)).utf8.prefix(4)), [0xF0, 0x9F, 0x93, 0x8D], "pin is U+1F4CD, 4 bytes, no variation selector")

    for p in [P(43.52775, -86.36333, "Sherwood Court", "at 9"), P(43.52228, -86.36437, "Ranch Arena"),
              P(43.5208, -86.3668, nil, "after the set"), P(-33.86785, 151.20732, "Café Größe", "um 9 ☀️"),
              P(0, 0), P(90, 180, "N"), P(-90, -180, nil, "x")] {
        let t = Meet.format(p)
        eq(Meet.parse(t), p, "round trip: \(t)")
        eq(Meet.parse(t).map(Meet.format), t, "format(parse) again: \(t)")
    }

    eq(Meet.format(P(43.5, -86.000006)), "📍 Meet here efm:43.50000,-86.00001", "five decimals, rounded")
    eq(Meet.format(P(-0.000001, -0.000004)), "📍 Meet here efm:0.00000,0.00000", "no -0.00000")

    eq(Meet.format(P(43.52, -86.36, "Center Stage (Wander Whirled)")), "📍 Meet at Center Stage, Wander Whirled efm:43.52000,-86.36000", "brackets become a comma")
    eq(Meet.clean("Good Life Entrance (venue, middle)", maxBytes: Meet.maxNameBytes), "Good Life Entrance, venue, middle", "clean: bracket with comma")
    eq(Meet.clean("  at\n 9  EFM: ", maxBytes: Meet.maxNoteBytes), "at 9", "clean: spaces, newline, tag")
    eq(Meet.clean("   ", maxBytes: Meet.maxNoteBytes), nil, "clean: blank -> nil")
    eq(Meet.clean("Ranch\u{202E}Arena\u{200B}", maxBytes: Meet.maxNameBytes), "RanchArena", "clean: bidi override and zero-width removed (B37)")
    eq(Meet.clean("e\u{200B}fm:1,2 here", maxBytes: Meet.maxNoteBytes), "1,2 here", "clean: a hidden character can't hide the efm: tag")
    eq(Meet.clean("()", maxBytes: Meet.maxNoteBytes), nil, "clean: brackets only -> nil")
    let long = Meet.clean(String(repeating: "🌲", count: 20), maxBytes: Meet.maxNameBytes)
    eq(long?.utf8.count, 48, "cut at 48 bytes")
    eq(long, String(repeating: "🌲", count: 12), "cut at a character boundary")
    let worst = Meet.format(P(-89.99999, -179.99999, String(repeating: "é", count: 40), String(repeating: "ü", count: 40)))
    eq(worst.utf8.count, Meet.maxBytes, "longest meet text is 121 bytes")
    check(Meet.parse(worst) != nil, "longest meet text parses")
    check(worst.utf8.count <= TextLimits.messageBytes, "fits the text limit")

    section("meet here (malformed = ordinary text)")
    let a49 = String(repeating: "a", count: 49), b33 = String(repeating: "b", count: 33)
    let bad = [
        "Meet at Sherwood Court efm:43.52775,-86.36333",
        "📍\u{FE0F} Meet here efm:43.52775,-86.36333",
        "📍 Meet at Sherwood Court efm:43.5277,-86.36333",
        "📍 Meet at Sherwood Court efm:43.527753,-86.363327",
        "📍 Meet at Sherwood Court efm:91.00000,-86.36333",
        "📍 Meet at Sherwood Court efm:43.52775,-181.00000",
        "📍 Meet at Sherwood Court efm:+43.52775,-86.36333",
        "📍 Meet at Sherwood Court efm:043.52775,-86.36333",
        "📍 Meet at Sherwood Court efm:43,52775,-86,36333",
        "📍 Meet at Sherwood Court efm:43.52775, -86.36333",
        "📍 Meet at Sherwood Court efm:43.52775,-86.36333 ",
        " 📍 Meet at Sherwood Court efm:43.52775,-86.36333",
        "📍 Meet at Sherwood Court efm:43.52775,-86.36333 efm:1.00000,1.00000",
        "📍 Meet at  Sherwood Court efm:43.52775,-86.36333",
        "📍 Meet at efm:43.52775,-86.36333",
        "📍 Meet at Sherwood Court () efm:43.52775,-86.36333",
        "📍 Meet at Sherwood (Court) (at 9) efm:43.52775,-86.36333",
        "📍 Meet at Efm:x efm:43.52775,-86.36333",
        "📍 Meet at \(a49) efm:43.52775,-86.36333",
        "📍 Meet here (\(b33)) efm:43.52775,-86.36333",
        "📍 meet here efm:43.52775,-86.36333",
        "📍 Meet there efm:43.52775,-86.36333",
        "📍 Meet here\nefm:43.52775,-86.36333",
        "📍 Meet here efm:43.52775,-86.36333\n",
        "📍 Meet here",
        "Meet at the Ranch Arena after?",
        "",
    ]
    for t in bad { check(Meet.parse(t) == nil, "should not parse: \(t.debugDescription)") }
    eq(Meet.display("Meet at the Ranch Arena after?"), "Meet at the Ranch Arena after?", "ordinary text shows as sent")

    section("meet here (squad rule, newest, expiry, done)")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let me: UInt32 = 0x1111, alex: UInt32 = 0x22, sq: UInt32 = 1, forest: UInt32 = 2
    let names: [UInt32: String] = [alex: "Alex", 0x33: "Sam", 0x44: "Kai"]
    func who(_ m: ChatMessage) -> String { m.outgoing || m.from == me ? "You" : (names[m.from] ?? "?") }
    func msg(_ id: UInt32, _ from: UInt32, _ text: String, ago: TimeInterval, channel: UInt32 = sq, to: UInt32 = ChatMessage.broadcast, mine: Bool = false) -> ChatMessage {
        ChatMessage(packetID: id, from: from, to: to, channel: channel, text: text, date: now.addingTimeInterval(-ago), outgoing: mine, delivery: .delivered)
    }
    func active(_ ms: [ChatMessage], squad: UInt32? = sq, at: Date = now, done: Set<String> = []) -> ActiveMeet? {
        Meet.active(ms, squadIndex: squad, now: at, done: done, name: who)
    }
    let t = Meet.format(P(43.52775, -86.36333, "Sherwood Court"))
    check(active([msg(1, alex, t, ago: 60, channel: forest)]) == nil, "forest-chat never counts")
    check(active([msg(2, alex, t, ago: 60, channel: 0)]) == nil, "radio default chat never counts")
    check(active([msg(3, alex, t, ago: 60, to: me)]) == nil, "a direct message never counts, even on the squad's slot")
    check(active([msg(4, alex, t, ago: 60, channel: 0)], squad: nil) == nil, "no squad: nothing counts")
    let a1 = active([msg(5, alex, t, ago: 60)])
    eq(a1?.point.place, "Sherwood Court", "squad chat counts")
    eq(a1?.fromName, "Alex", "with the sender's name")
    eq(active([msg(6, me, t, ago: 60, mine: true)])?.fromName, "You", "my own counts, from You")
    let fm = msg(7, alex, t, ago: 0, channel: forest)
    eq(Meet.shown(fm, squadIndex: sq), t, "outside the squad chat the text stays as sent")

    let ma = msg(1, alex, Meet.format(P(43.52775, -86.36333, "Sherwood Court")), ago: 50 * 60)
    let mb = msg(2, 0x33, Meet.format(P(43.52228, -86.36437, "Ranch Arena", "at 9")), ago: 10 * 60)
    let chat = msg(3, 0x44, "On my way", ago: 5 * 60)
    let r = [ma, mb, chat]
    eq(active(r)?.point.place, "Ranch Arena", "newest wins")
    eq(Meet.state(ma, in: r, squadIndex: sq, now: now, done: []), .replaced, "older is replaced")
    eq(Meet.state(mb, in: r, squadIndex: sq, now: now, done: []), .active, "newest is active")
    eq(Meet.state(chat, in: r, squadIndex: sq, now: now, done: []), nil, "ordinary text has no meet state")
    eq(active([mb, ma])?.point.place, "Ranch Arena", "receive time decides, not list order")
    check(active(r, at: mb.date.addingTimeInterval(Meet.expiresAfter - 0.001)) != nil, "still on just before 6 h")
    check(active(r, at: mb.date.addingTimeInterval(Meet.expiresAfter)) == nil, "expires at 6 h")
    eq(Meet.state(mb, in: r, squadIndex: sq, now: mb.date.addingTimeInterval(Meet.expiresAfter), done: []), .expired, "expired state")
    check(active(r, at: mb.date.addingTimeInterval(7 * 3600)) == nil, "an expired newer one doesn't bring the older back")
    let broken = msg(4, 0x44, "📍 Meet here efm:43.5,-86.3", ago: 60)
    eq(active([ma, mb, broken])?.point.place, "Ranch Arena", "a malformed newer meet replaces nothing")

    let ra = [ma]
    let done: Set<String> = [active(ra)!.key]
    check(active(ra, done: done) == nil, "Done hides it")
    eq(Meet.state(ma, in: ra, squadIndex: sq, now: now, done: done), .done, "done state")
    let nb = msg(2, 0x33, Meet.format(P(43.52228, -86.36437, "Ranch Arena")), ago: 60)
    eq(active([ma, nb], done: done)?.point.place, "Ranch Arena", "a newer one shows again after Done")
    eq(Meet.stateWords(.replaced), "Replaced by a newer meeting point.", "replaced words")
    eq(Meet.stateWords(.expired), "Over: more than 6 hours ago.", "expired words")
    eq(Meet.stateWords(.done), "Done. Not on your map any more.", "done words")
    eq(Meet.stateWords(.active), nil, "active: no line")

    section("meet here (words, notification, naming)")
    let mt = Meet.format(P(43.52775, -86.36333, "Sherwood Court", "at 9"))
    let m9 = msg(9, alex, mt, ago: 30)
    eq(Meet.shown(m9, squadIndex: sq), "Meet at Sherwood Court (at 9)", "chat list words")
    let alert = MessageAlerts.plan([m9], myNum: me, squadIndex: sq, squadName: "Glowworms", demo: false) { names[$0] ?? "?" }.first
    eq(alert?.lines, [.init(who: "Alex", text: "Meet at Sherwood Court (at 9)")], "notification line")
    eq(alert?.body, "Alex: Meet at Sherwood Court (at 9)", "notification text")
    let dm = msg(10, alex, mt, ago: 20, channel: 0, to: me)
    eq(MessageAlerts.plan([dm], myNum: me, squadIndex: sq, squadName: "Glowworms", demo: false) { names[$0] ?? "?" }.first?.body, mt,
       "a direct message stays as sent")
    eq(Meet.display(Meet.format(P(1, 2))), "Meet here", "no name: Meet here")
    eq(Meet.question(squad: "Glowworms", place: "Sherwood Court"), "Send to Glowworms: Meet at Sherwood Court?", "question with a place")
    eq(Meet.question(squad: "Glowworms", place: nil), "Send to Glowworms: Meet at this spot?", "question without one")

    let places = [MeetPlace(name: "Sherwood Court", lat: 43.52775, lon: -86.36333),
                  MeetPlace(name: "Restrooms", lat: 43.5200, lon: -86.3600), MeetPlace(name: "Restrooms", lat: 43.5250, lon: -86.3650)]
    eq(Meet.nearestName(places, lat: 43.52775 + 0.0002, lon: -86.36333), "Sherwood Court", "a nearby unique name")
    check(Meet.nearestName(places, lat: 43.5200, lon: -86.3600) != "Restrooms", "repeated names never name a spot")
    eq(Meet.nearestName([MeetPlace(name: "Lonely", lat: 43.0, lon: -86.0)], lat: 43.01, lon: -86.0), nil, "far from everything: no name")
}
