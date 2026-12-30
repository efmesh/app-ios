import Foundation
import EFMeshKit
import MeshtasticProtos

/// PARITY-REVIEW (efmesh-app docs) section 5, iOS list: the Kit side of each fix, same rules as Android.
func squadRadio(squad: Bool = true) -> FakeRadio {
    let radio = FakeRadio.fresh28()
    if squad {
        var sq = Channel(); sq.index = 1; sq.role = .secondary
        sq.settings.name = "Owls"; sq.settings.psk = Data(repeating: 3, count: 32); sq.settings.moduleSettings.positionPrecision = 32
        radio.channels[1] = sq
    }
    var fc = Channel(); fc.index = 2; fc.role = .secondary
    fc.settings.name = "forest-chat"; fc.settings.psk = (try? B64.decode(EF.forestChatKeyB64)) ?? Data(); fc.settings.moduleSettings.positionPrecision = 19
    radio.channels[2] = fc
    return radio
}

func parityTests() async {
    section("direct messages on the squad slot (B2, Lead decision)")
    let friend: UInt32 = 0x0BAD_F00D
    do {
        let radio = squadRadio()
        let s = RadioSession(transport: radio)
        await s.setPacing(text: 0.05, position: 0.05)
        try await within(5, "connect") { try await s.connect() }
        eq(await s.state.dmChannel, 1, "DM slot = the squad's slot")
        let m = try await s.sendDirect("hi", to: friend)
        eq(m.channel, 1, "the DM is stored on the squad slot")
        await settle(0.2)
        eq(radio.sentTexts.last.map { [$0.channel, $0.to] }, [1, friend], "the radio got it on the squad slot, to the friend")
        var refused = false
        do { _ = try await s.sendText("hi", channel: 0, to: friend) } catch { refused = true }
        check(refused, "a DM on slot 0 (the public default key) is refused")
        eq(radio.sentTexts.count, 1, "nothing more sent")
        await s.disconnect()
    } catch { check(false, "DM on squad slot", "\(error)") }
    do {
        let radio = squadRadio(squad: false)
        let s = RadioSession(transport: radio)
        await s.setPacing(text: 0.05, position: 0.05)
        try await within(5, "connect") { try await s.connect() }
        eq(await s.state.dmChannel, nil, "no squad: no DM slot")
        var why = ""
        do { _ = try await s.sendDirect("hi", to: friend) } catch { why = "\(error)" }
        eq(why, RadioSession.noSquadForDM, "no squad: no DM, in plain words")
        eq(radio.sentTexts.count, 0, "nothing sent without a squad")
        await s.disconnect()
    } catch { check(false, "DM without squad", "\(error)") }
}

func routing(_ radio: FakeRadio, for id: UInt32, from: UInt32, _ err: Routing.Error = .none) {
    var r = Routing(); r.errorReason = err
    var p = MeshPacket(); p.id = randomPacketID(); p.from = from; p.to = radio.myNum
    var d = DataMessage(); d.portnum = .routingApp; d.payload = (try? r.serializedData()) ?? Data(); d.requestID = id
    p.decoded = d
    radio.pushPacket(p)
}

func deliveredByTests() async {
    section("who can mark a text delivered (B16)")
    let radio = squadRadio()
    radio.ackTexts = false
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05, deliveryTimeout: 30)
    let stranger: UInt32 = 0x0BAD_0001, friend: UInt32 = 0x0BAD_F00D
    do {
        try await within(5, "connect") { try await s.connect() }
        let b = try await s.sendText("hello squad", channel: 1)
        routing(radio, for: b.packetID, from: stranger); await settle(0.2)
        eq(await s.messages.first { $0.packetID == b.packetID }?.delivery, .sent, "a stranger's ack never marks a broadcast delivered")
        routing(radio, for: b.packetID, from: stranger, .maxRetransmit); await settle(0.2)
        eq(await s.messages.first { $0.packetID == b.packetID }?.delivery, .sent, "nor a stranger's error not delivered")
        routing(radio, for: b.packetID, from: radio.myNum); await settle(0.2)
        eq(await s.messages.first { $0.packetID == b.packetID }?.delivery, .heard, "our own radio's ack: a broadcast heard by another radio")
        let dm = try await s.sendDirect("psst", to: friend)
        routing(radio, for: dm.packetID, from: stranger); await settle(0.2)
        eq(await s.messages.first { $0.packetID == dm.packetID }?.delivery, .sent, "a stranger's ack never delivers a DM")
        routing(radio, for: dm.packetID, from: friend); await settle(0.2)
        eq(await s.messages.first { $0.packetID == dm.packetID }?.delivery, .delivered, "the addressee's ack delivers a DM")
        await s.disconnect()
    } catch { check(false, "delivered by", "\(error)") }
}

func linkTimingTests() async {
    section("dead link at 60 s checked each second, backoff 2 s to 5 min (B12, B14)")
    eq(RadioSession.defaultDeadLinkAfter, 60, "dead link after 60 s (spec section 5)")
    for (a, base) in [(1, 2.0), (2, 4.0), (3, 8.0), (8, 256.0), (9, 300.0), (30, 300.0)] {
        let d = RadioSession.reconnectDelay(attempt: a)
        check(d >= base * 0.8 - 1e-9 && d <= min(300, base * 1.2) + 1e-9, "reconnect \(a): \(base) s ±20 %", "\(d)")
    }
    check(RadioSession.reconnectDelay(attempt: 30) <= 300, "never over 5 min")
    let radio = FakeRadio.fresh28()
    let s = RadioSession(transport: radio)
    do {
        try await within(5, "connect") { try await s.connect() }
        await s.setLinkWatch(deadAfter: 1.0)
        radio.silent = true
        let saw = Task { () -> Bool in
            let st = await s.events()
            return (try? await within(4, "noticed") { for await e in st { if case .connection(let c) = e, c != .ready { return true } }; return false }) ?? false
        }
        check(await saw.value, "a silent radio is noticed within seconds, not on the next 30 s heartbeat")
        radio.silent = false
        await s.disconnect()
    } catch { check(false, "dead link", "\(error)") }

    section("received times from the phone's clock (B17, B32)")
    let r2 = squadRadio()
    r2.timesArePlayback = false
    r2.peers = [FakeRadio.Peer(num: 0x0BAD_F00D, longName: "Sky", shortName: "SK", position: nil, channel: 1, minutesAgo: 1)]
    let s2 = RadioSession(transport: r2)
    await s2.setPacing(text: 0.05, position: 0.05)
    do {
        try await within(5, "connect") { try await s2.connect() }
        r2.peerSays("from a radio with a bad clock", from: 0x0BAD_F00D, channel: 1, minutesAgo: 400)
        r2.peerPosition(RadioPosition(latitude: 43.52, longitude: -86.36), from: 0x0BAD_F00D, channel: 1, minutesAgo: 400)
        await settle(0.3)
        let m = await s2.messages.last
        check(m.map { abs($0.date.timeIntervalSinceNow) < 10 } ?? false, "a text is dated when it arrived, not by the sender's rx_time")
        let t = await s2.state.nodes[0x0BAD_F00D]?.position.time ?? 0
        check(abs(Double(t) - Date().timeIntervalSince1970) < 10, "a live position is dated when it arrived", "\(t)")
        await s2.disconnect()
    } catch { check(false, "arrival time", "\(error)") }
}

func rosterPerSquadTests() {
    section("squad roster kept per squad (B29)")
    var r = SquadRoster()
    r.follow(squadID: "Owls#1")
    r.heard(0x0BAD_F00D, onSquad: true, at: Date())
    r.follow(squadID: "Foxes#2")
    eq(r.members.count, 0, "another squad starts empty")
    r.heard(0x0C0F_FEE5, onSquad: true, at: Date())
    r.follow(squadID: "Owls#1")
    eq(Array(r.members.keys), [0x0BAD_F00D], "back to the first squad: its friends come back")
    r.follow(squadID: "Foxes#2")
    eq(Array(r.members.keys), [0x0C0F_FEE5], "and the second squad's")
    for i in 0..<12 { r.follow(squadID: "S\(i)#x"); r.heard(UInt32(100 + i), onSquad: true, at: Date()) }
    check(r.keptSquads <= SquadRoster.maxKeptSquads, "at most \(SquadRoster.maxKeptSquads) other squads kept", "\(r.keptSquads)")
    let old = #"{"squadID":"Owls#1","members":[]}"# // UInt32 keys: JSON array
    check((try? JSONDecoder().decode(SquadRoster.self, from: Data(old.utf8))) != nil, "a roster file from an older build still reads")
    if let d = try? JSONEncoder().encode(r), let back = try? JSONDecoder().decode(SquadRoster.self, from: d) { eq(back, r, "round trip with kept squads") }
    else { check(false, "round trip") }
}

func historyCapTests() {
    section("chat history capped (B18)")
    var id: UInt32 = 0
    func m(_ ch: UInt32, to: UInt32 = ChatMessage.broadcast, from: UInt32 = 5) -> ChatMessage {
        id += 1
        return ChatMessage(packetID: id, from: from, to: to, channel: ch, text: "t\(id)", date: Date(), outgoing: false, delivery: .delivered)
    }
    let many = (0..<8).map { _ in m(1) } + (0..<3).map { _ in m(2) }
    let c = ChatHistory.capped(many, squadSlot: 1, me: 9, perConversation: 5, total: 100)
    eq(c.filter { $0.channel == 1 }.count, 5, "per conversation: oldest dropped")
    eq(c.filter { $0.channel == 1 }.first?.packetID, 4, "the newest 5 kept")
    let t = ChatHistory.capped(many, squadSlot: 1, me: 9, perConversation: 50, total: 9)
    eq(t.count, 9, "total cap")
    eq(t.filter { $0.channel == 2 }.count, 1, "over the total, non-squad chats lose theirs first")
    eq(t.filter { $0.channel == 1 }.count, 8, "the squad chat kept whole")
    let dms = (0..<4).map { _ in m(1, to: 9, from: 7) } + (0..<4).map { _ in m(1, to: 7, from: 9) }
    eq(ChatHistory.capped(dms, squadSlot: 1, me: 9, perConversation: 5, total: 100).count, 5, "both sides of a DM are one conversation")
    eq(ChatHistory.perConversation, 500, "500 per conversation")
    eq(ChatHistory.total, 5000, "5000 in all")
}

/// The shared tables, read from the efmesh-app checkout next to this repo (as the app's build does).
func sharedTableTests() {
    section("shared tables from efmesh-app (S11, S34)")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("efmesh-app")
    let namesURL = root.appendingPathComponent("spec/name-suggestions.json")
    let kindsURL = root.appendingPathComponent("map/package/place-kinds.json")
    guard let nd = FileManager.default.contents(atPath: namesURL.path), let names = NameSuggestions(json: nd),
          let o = try? JSONSerialization.jsonObject(with: nd) as? [String: Any], let vectors = o["vectors"] as? [[String: Any]] else {
        check(false, "spec/name-suggestions.json readable", namesURL.path); return
    }
    check(!vectors.isEmpty, "name vectors present")
    for v in vectors {
        if let n = (v["node"] as? NSNumber)?.uint32Value, let want = v["suggestion"] as? String {
            eq(names.suggest(node: n), want, "suggestion for node \(n)")
        }
    }
    guard let kd = FileManager.default.contents(atPath: kindsURL.path), let kinds = PlaceKinds(json: kd) else {
        check(false, "map/package/place-kinds.json readable", kindsURL.path); return
    }
    for (k, w) in [("medical", "Medical help"), ("harm_reduction", "Harm reduction (End Overdose)"), ("water", "Drinking water"),
                   ("pod", "Showers, water and toilets"), ("activation", "Sponsor activation"), ("shuttle", "Shuttle and rideshare"),
                   ("art", "Art"), ("entrance", "Entrance"), ("stage_area", "In front of a stage"), ("venue", "Festival grounds")] {
        eq(kinds.words(k), w, "place kind \(k) (review keep column)")
    }
    eq(kinds.words("dog_park"), "Dog park", "unknown kind: the table's fallback")
    eq(NameSuggestions(json: Data("{}".utf8)), nil, "not the table: nil")
}

func appWordsTests() {
    section("app words shared with Android (PARITY-REVIEW keep column, Lead decisions)")
    eq(AppWords.composerCounter(bytes: 149), nil, "counter hidden below 150 bytes")
    eq(AppWords.composerCounter(bytes: 150), "50 letters left", "counter from 150 bytes (Lead)")
    eq(AppWords.composerCounter(bytes: 200), "0 letters left", "at the limit")
    eq(AppWords.composerCounter(bytes: 203), "Too long: remove 3", "over the limit")
    eq(AppWords.squadNameCounter(bytes: 4), "7 left", "squad name: left")
    eq(AppWords.squadNameCounter(bytes: 13), "Too long: remove 2", "squad name over: what to do (S13)")
    eq(AppWords.channelTitle(kind: .primary, name: "", index: 0), "Radio default chat (few people use it)", "default chat title (S27)")
    eq(AppWords.channelTitle(kind: .publicOther, name: "", index: 4), "Chat 5", "unnamed channel: Chat N, from 1 (S28)")
    eq(AppWords.channelTitle(kind: .squad, name: "Owls", index: 1), "Squad: Owls", "squad title")
    eq(AppWords.channelTitle(kind: .forestChat, name: "forest-chat", index: 2), "forest-chat (everyone)", "forest-chat title")
    eq(AppWords.whoCanSeeSummary(squad: 32, forest: 19, known: true, connected: true), "Squad: exact spot · Forest: rough area", "who can see, one line (F1)")
    eq(AppWords.whoCanSeeSummary(squad: 0, forest: 0, known: true, connected: false), "Squad: off · Forest: off (when last connected)", "who can see, radio away")
    eq(AppWords.whoCanSeeSummary(squad: nil, forest: nil, known: true, connected: true), "Nothing shared yet", "who can see, no channels")
    eq(AppWords.whoCanSeeSummary(squad: nil, forest: nil, known: false, connected: false), "Connect your radio to see and change this.", "who can see, never read")
    let behind = Finding(sev: .yellow, id: "fw-behind", text: "x"), old = Finding(sev: .red, id: "fw-old", text: "x"), tip = Finding(sev: .info, id: "tip", text: "x")
    check(AppWords.isEFReady([behind, tip]), "Ready with an optional firmware update (B27, Lead)")
    check(!AppWords.isEFReady([old]), "firmware below the floor still blocks Ready")
    check(!AppWords.isEFReady([Finding(sev: .yellow, id: "telemetry", text: "x")]), "another yellow blocks Ready")
    eq(AppWords.forestCheck(known: false, connected: false, ready: false), "Connect your radio to check it", "check: never read (S20)")
    eq(AppWords.forestCheck(known: true, connected: false, ready: true), "Last checked while connected: ready", "check: radio away, never a live Ready")
    eq(AppWords.forestCheck(known: true, connected: true, ready: false), "See what needs changing", "check: live")
    eq(AppWords.a11yWarn, "Worth fixing", "status a11y word (S18)")
    eq(AppWords.mapSummary(year: "2026", youOnMap: true,
                           placed: [.init(name: "Maya", age: "2 min ago", stale: false), .init(name: "Sam", age: "38 min ago", stale: true)],
                           noSpot: ["Kai"], squadHidden: false, meet: "Meeting point: Meet at Ranch Arena, from Kai, 3 min ago."),
       "Festival map, 2026 layout. You are on the map. 2 friends on the map: Maya, 2 min ago, Sam, 38 min ago, may have moved. No location yet from Kai. Meeting point: Meet at Ranch Arena, from Kai, 3 min ago. Find places with the search box or Nearest below; your squad is also on the Squad tab.",
       "map summary for VoiceOver (X7, S43, Android's words)")
    eq(AppWords.mapSummary(year: "", youOnMap: false, placed: [.init(name: "Maya", age: "now", stale: false)], noSpot: [], squadHidden: true, meet: nil),
       "Festival map. Your location isn't on the map. Your squad is hidden on the map. Find places with the search box or Nearest below; your squad is also on the Squad tab.",
       "map summary, squad hidden, no fix")
    eq(AppWords.squadChipAge("2 min ago", stale: false), "2 min ago", "squad strip chip, fresh (X3, Android's words)")
    eq(AppWords.squadChipAge("25 min ago", stale: true), "25 min ago, may have moved", "squad strip chip, stale")
    eq(AppWords.squadChipAge("not heard yet", stale: true, heard: false), "not heard yet", "squad strip chip, never heard")
    eq(AppWords.squadChipLabel(name: "Alex", age: "2 min ago"), "Alex, 2 min ago. Message or find", "squad strip chip VoiceOver label")
    eq(AppWords.squadFold(count: 3), "Squad (3)", "squad strip folded at large text")
    eq(AppWords.squadFoldLabel(count: 3), "Squad, 3. Shows your friends", "squad strip fold VoiceOver label")
}
