import Foundation
import EFMeshKit
import MeshtasticProtos

/// "Why can't I talk?" diagnosis (TROUBLESHOOT-AUDIT P2-P7).
func talkTests() {
    section("why can't I talk (diagnosis)")
    let now = Date(timeIntervalSince1970: 1_780_000_000)

    // P2: phone-side causes, apart from each other and from the radio.
    func link(_ connected: Bool = false, off: Bool = false, denied: Bool = false, failure: LinkFailure? = nil,
              searching: Double? = nil, lost: Double? = nil, battery: Int? = nil) -> PhoneLink {
        TalkDiagnosis.phoneLink(connected: connected, bluetoothOff: off, bluetoothNotAllowed: denied, failure: failure,
                                searchingSince: searching.map { now.addingTimeInterval(-$0) }, lostAt: lost.map { now.addingTimeInterval(-$0) },
                                lastBattery: battery, now: now)
    }
    eq(link(true, off: true), .connected, "connected wins")
    eq(link(off: true), .bluetoothOff, "Bluetooth off")
    eq(link(denied: true), .bluetoothNotAllowed, "Bluetooth not allowed")
    eq(link(off: true, denied: true), .bluetoothOff, "off first (as Android)")
    eq(link(failure: .pairing), .stalePairing, "pairing error = stale pairing")
    eq(link(failure: .notFound), .radioNotFound, "radio not found")
    eq(link(searching: 25), .radioNotFound, "remembered radio not seen for 20 s")
    eq(link(searching: 10), .notConnected, "still searching (10 s): not yet 'not showing up'")
    eq(link(searching: 25, lost: 300, battery: 40), .lost(since: now.addingTimeInterval(-300), battery: 40), "was connected: lost N min ago, battery")
    eq(link(failure: .pairing, lost: 300), .stalePairing, "pairing before lost")
    eq(link(lost: 60, battery: 101), .lost(since: now.addingTimeInterval(-60), battery: nil), "battery 101 (plugged in) not shown")
    eq(TalkDiagnosis.phoneLink(connected: false, bluetoothOff: false, bluetoothNotAllowed: false, failure: .other, searchingSince: nil,
                               failedAttempts: 2, lostAt: nil, lastBattery: nil, now: now), .radioNotFound, "2 failed tries: not showing up")
    eq(link(), .notConnected, "never connected")
    eq(LinkFailure.classify(NSError(domain: "CBErrorDomain", code: 14)), .pairing, "CBError peer removed pairing = pairing")
    eq(LinkFailure.classify(NSError(domain: "CBATTErrorDomain", code: 15)), .pairing, "ATT insufficient encryption = pairing")
    eq(LinkFailure.classify(NSError(domain: "CBErrorDomain", code: 6)), .other, "connection timeout = other")
    eq(LinkFailure.classify(TransportError("x", kind: .notFound)), .notFound, "transport kind kept")
    eq(LinkFailure.classify(reason: "pairing failed: Encryption is insufficient."), .pairing, "pairing from the reason words")
    eq(LinkFailure.classify(reason: "radio disconnected"), .other, "a plain drop is not a pairing problem")
    let off = TalkDiagnosis.steps(TalkInputs(link: .bluetoothOff, state: RadioState(), findings: [], phoneLocationAllowed: true, now: now))
    eq(off, [.link(.bluetoothOff)], "not connected: only the link step")
    eq(off.first?.level, .bad, "link step bad")

    // A good EF radio with a squad, two friends.
    let sky: UInt32 = 0x0BAD_F00D, ash: UInt32 = 0x0000_A5A5, rob: UInt32 = 0x0000_0B0B, me: UInt32 = 0x1A2B_3C4D
    func radio(squadPrecision: UInt32 = 32, squadName: String = "Owls") -> RadioState {
        var s = RadioState()
        var my = MyNodeInfo(); my.myNodeNum = me; s.myInfo = my
        var mine = NodeInfo(); mine.num = me; mine.user.longName = "Sunny Fox"; s.nodes[me] = mine
        s.config.lora.usePreset = true; s.config.lora.modemPreset = .mediumFast; s.config.lora.region = .us
        s.config.lora.hopLimit = 3; s.config.lora.txEnabled = true
        s.config.device.role = .client
        s.config.position.gpsMode = .enabled
        var c0 = Channel(); c0.index = 0; c0.role = .primary; c0.settings.psk = Data([1]); s.channels[0] = c0
        var c1 = Channel(); c1.index = 1; c1.role = .secondary; c1.settings.name = squadName
        c1.settings.psk = Data(repeating: 7, count: 32); c1.settings.moduleSettings.positionPrecision = squadPrecision; s.channels[1] = c1
        var c2 = Channel(); c2.index = 2; c2.role = .secondary; c2.settings.name = "forest-chat"
        c2.settings.psk = (try? B64.decode(EF.forestChatKeyB64)) ?? Data(); c2.settings.moduleSettings.positionPrecision = 19; s.channels[2] = c2
        for i in 3..<8 { var c = Channel(); c.index = Int32(i); c.role = .disabled; s.channels[i] = c }
        s.configComplete = true
        s.followSquad()
        return s
    }
    func hear(_ s: inout RadioState, _ num: UInt32, _ name: String, minutesAgo: Double, onSquad: Bool, battery: UInt32? = nil) {
        var n = s.nodes[num] ?? NodeInfo(); n.num = num; n.user.longName = name
        n.lastHeard = UInt32(now.addingTimeInterval(-minutesAgo * 60).timeIntervalSince1970)
        if let battery { n.deviceMetrics.batteryLevel = battery }
        s.nodes[num] = n
        s.roster.heard(num, onSquad: onSquad, at: now.addingTimeInterval(-minutesAgo * 60))
    }
    func run(_ s: RadioState, findings: [Finding]? = nil, messages: [ChatMessage] = [], location: Bool = true) -> [TalkStep] {
        TalkDiagnosis.steps(TalkInputs(link: .connected, state: s, findings: findings ?? EF.check(EFSnapshot(s)), messages: messages,
                                       phoneLocationAllowed: location, now: now))
    }
    func step(_ steps: [TalkStep], _ id: String) -> TalkStep? { steps.first { $0.id == id } }

    func ids(_ st: [TalkStep]) -> [String] { st.map(\.id) }

    var good = radio()
    hear(&good, sky, "Sky", minutesAgo: 5, onSquad: true)
    let g = run(good)
    eq(ids(g), ["conn", "net", "squad", "heard"], "good radio: connected, settings, squad, heard")
    eq(step(g, "net"), .settingsGood, "Forest settings fine")
    eq(step(g, "squad"), .inSquad(name: "Owls"), "in the squad")
    eq(step(g, "heard"), .squadHeard(count: 1), "one from the squad heard")
    check(g.allSatisfy { $0.level == .good }, "all good")

    // G3 through the diagnosis: Sky's last packet came on forest-chat; still heard on the squad 10 min ago.
    var g3 = radio()
    hear(&g3, sky, "Sky", minutesAgo: 10, onSquad: true)
    hear(&g3, sky, "Sky", minutesAgo: 1, onSquad: false)
    eq(step(run(g3), "heard"), .squadHeard(count: 1), "member whose last packet came via forest-chat still counts")

    // P3: every checker finding that stops talking, named; firmware apart.
    var bad = radio()
    bad.config.lora.modemPreset = .longFast
    bad.config.lora.region = .eu868
    bad.config.device.role = .router
    bad.channels[0]?.settings.name = "Primary"
    hear(&bad, sky, "Sky", minutesAgo: 1, onSquad: true)
    let b = run(bad)
    eq(step(b, "net"), .radioSettings([.preset, .region, .primary, .role]), "preset, region, primary, role named")
    check(step(b, "heard") == nil, "can't hear: no range/squad guess")
    var cfgOnly = radio(); cfgOnly.config.lora.txEnabled = false; cfgOnly.config.power.isPowerSaving = true
    hear(&cfgOnly, sky, "Sky", minutesAgo: 1, onSquad: true)
    eq(step(run(cfgOnly), "net"), .settingsGood, "settings the checker doesn't have yet aren't guessed (efmesh-setup first)")
    var oldFw = radio(); oldFw.metadata = { var m = DeviceMetadata(); m.firmwareVersion = "2.6.11.abc"; return m }()
    let of = run(oldFw)
    eq(step(of, "fw"), .firmware(tooNew: false), "fw-old: its own firmware step")
    check(step(of, "net") == nil, "fw-old: no 'on the Forest settings' line")
    var newFw = radio(); newFw.metadata = { var m = DeviceMetadata(); m.firmwareVersion = "3.0.1.abc"; return m }()
    eq(step(run(newFw), "fw"), .firmware(tooNew: true), "fw-3x: too new")
    var both = newFw; both.config.lora.region = .eu868
    eq(ids(run(both)).prefix(3), ["conn", "net", "fw"], "settings then firmware")

    // Squad steps.
    var none = radio(); none.channels[1]?.role = .disabled; none.followSquad()
    let nn = run(none)
    eq(step(nn, "squad"), .noSquad, "no squad")
    check(step(nn, "heard") == nil, "no squad: no heard step")
    var sample = radio(); sample.channels[1]?.settings.psk = (try? B64.decode(Squad.placeholderKeyB64)) ?? Data(); sample.channels[1]?.settings.name = "chgme-squad"
    let sm = run(sample)
    check(sm.contains(.sampleSquad), "sample squad flagged")
    check(!sm.contains(.noSquad), "sample squad: not also 'no squad'")
    check(step(sm, "seen") == nil && step(sm, "gps") == nil, "sample squad: no location steps")

    // P4: range vs wrong squad vs quiet members.
    eq(step(run(radio()), "heard"), .nobodyHeard, "no other radio heard: out of range")
    var others = radio()
    hear(&others, rob, "Rob", minutesAgo: 3, onSquad: false)
    hear(&others, 0x0C0C, "Cy", minutesAgo: 10, onSquad: false)
    hear(&others, 0x0D0D, "Dee", minutesAgo: 20, onSquad: false)
    let code = TalkDiagnosis.squadCheckCode(name: "Owls", key: Data(repeating: 7, count: 32))
    eq(step(run(others), "heard"), .wrongSquad(radiosNearby: 2, squad: "Owls", checkCode: code), "2 radios in 15 min, none from the squad: maybe a different squad")
    var oldSquad = others
    hear(&oldSquad, sky, "Sky", minutesAgo: 45, onSquad: true)
    hear(&oldSquad, sky, "Sky", minutesAgo: 2, onSquad: false)
    eq(step(run(oldSquad), "heard"), .wrongSquad(radiosNearby: 3, squad: "Owls", checkCode: code), "squad member heard only on forest-chat lately: squad-mismatch hint (squad channel 45 min ago)")
    var stale = radio()
    hear(&stale, sky, "Sky", minutesAgo: 20, onSquad: true)
    eq(step(run(stale), "heard"), .nobodyHeard, "squad heard 20 min ago but nobody in 15 min: range first (as Android)")
    var quiet = radio()
    hear(&quiet, sky, "Sky", minutesAgo: 2, onSquad: true)
    hear(&quiet, ash, "Ash", minutesAgo: 50, onSquad: true, battery: 12)
    hear(&quiet, rob, "Rob", minutesAgo: 300, onSquad: true)
    hear(&quiet, 0x0E0E, "Eve", minutesAgo: 100, onSquad: true)
    hear(&quiet, 0x0F0F, "Flo", minutesAgo: 200, onSquad: true)
    let q = run(quiet)
    eq(step(q, "heard"), .squadHeard(count: 1), "Sky heard recently")
    let qm = q.compactMap { if case .quietMember(let m) = $0 { return m } else { return nil } }
    eq(qm.map(\.name), ["Rob", "Flo", "Eve"], "quiet members oldest first, max 3")
    eq(qm.first?.lastHeard, now.addingTimeInterval(-300 * 60), "quiet member: last heard on the squad")
    var q2 = radio()
    hear(&q2, sky, "Sky", minutesAgo: 2, onSquad: true)
    hear(&q2, ash, "Ash", minutesAgo: 50, onSquad: true, battery: 12)
    q2.nodes[ash]?.deviceMetrics.batteryLevel = 12
    let qa = run(q2).compactMap { if case .quietMember(let m) = $0 { return m } else { return nil } }
    eq(qa.first?.battery, 12, "quiet member's last battery")

    // Squad check code: name and key, capitals count; Android formula (SHA-256 of name + key, 2 bytes, hex).
    eq(TalkDiagnosis.squadCheckCode(name: "", key: Data()), "E3B0", "check code of nothing = SHA-256('') e3b0...")
    check(TalkDiagnosis.squadCheckCode(name: "Owls", key: Data(repeating: 7, count: 32)) != TalkDiagnosis.squadCheckCode(name: "owls", key: Data(repeating: 7, count: 32)), "check code: capitals count")
    eq(TalkDiagnosis.squadCheckCode(name: "abc", key: Data()), "BA78", "check code of 'abc' = ba78...")
    eq(code.count, 4, "4 hex characters")

    // P5: they can't see me.
    var posFirst = radio()
    posFirst.channels[0]?.settings.moduleSettings.positionPrecision = 32
    eq(step(run(posFirst), "seen"), .locationGoesElsewhere(chat: "the radio default chat"), "pos-first: location goes to the default chat")
    var after = radio()
    after.channels[1]?.settings.name = "Bats"; after.channels[1]?.settings.psk = Data(repeating: 9, count: 32)
    after.channels[1]?.settings.moduleSettings.positionPrecision = 0
    after.channels[3] = { var c = Channel(); c.index = 3; c.role = .secondary; c.settings.name = "Owls"; c.settings.psk = Data(repeating: 7, count: 32); c.settings.moduleSettings.positionPrecision = 32; return c }()
    check(EF.check(EFSnapshot(after)).contains { $0.id == "pos-squad-after-forest" }, "(fixture: checker says pos-squad-after-forest)")
    eq(step(run(after), "seen"), .locationGoesElsewhere(chat: "forest-chat"), "squad after forest-chat: location goes to forest-chat")
    let offPos = radio(squadPrecision: 0)
    eq(step(run(offPos), "seen"), .locationOff, "squad sharing off")
    var noGPS = radio(); noGPS.config.position.gpsMode = .notPresent
    eq(step(run(noGPS, location: false), "gps"), .noLocationSource, "no GPS and no phone location")
    check(step(run(noGPS, location: true), "gps") == nil, "no GPS but phone location allowed: fine")
    var fixedPos = noGPS; fixedPos.config.position.fixedPosition = true
    check(step(run(fixedPos, location: false), "gps") == nil, "fixed position: fine")
    var noGPSoff = radio(squadPrecision: 0); noGPSoff.config.position.gpsMode = .disabled
    check(step(run(noGPSoff, location: false), "gps") == nil, "sharing off: no GPS line")

    // Undelivered, battery.
    let msgs = [
        ChatMessage(packetID: 1, from: me, to: ChatMessage.broadcast, channel: 1, text: "a", date: now, outgoing: true, delivery: .notDelivered, failure: "no radio answered"),
        ChatMessage(packetID: 2, from: me, to: sky, channel: 0, text: "b", date: now, outgoing: true, delivery: .notDelivered),
        ChatMessage(packetID: 3, from: me, to: ChatMessage.broadcast, channel: 1, text: "c", date: now, outgoing: true, delivery: .delivered),
    ]
    eq(step(run(good, messages: msgs), "fail"), .undelivered(count: 2), "2 undelivered")
    // A squad text nobody repeated (W9-BCAST): its own quiet step, never counted as undelivered.
    let unrepeatedMsgs = [ChatMessage(packetID: 4, from: me, to: ChatMessage.broadcast, channel: 1, text: "d", date: now, outgoing: true, delivery: .notRepeated)]
    eq(step(run(good, messages: unrepeatedMsgs), "repeat"), .unrepeated(count: 1), "1 not repeated")
    eq(step(run(good, messages: unrepeatedMsgs), "repeat")?.level, .info, "not repeated is info, not a warning")
    check(step(run(good, messages: unrepeatedMsgs), "fail") == nil, "not repeated is not undelivered")
    var low = good; low.nodes[me]?.deviceMetrics.batteryLevel = 15
    eq(step(run(low), "bat"), .lowBattery(percent: 15), "low battery")
    var plugged = good; plugged.nodes[me]?.deviceMetrics.batteryLevel = 101
    check(step(run(plugged), "bat") == nil, "plugged in (101) is not low")

    eq(TalkStep.radioSettings([.preset]).level, .bad, "settings problem is bad")
    eq(TalkStep.wrongSquad(radiosNearby: 3, squad: "x", checkCode: "0000").level, .warn, "wrong squad is a warning")
    eq(Routing.Error.pkiUnknownPubkey.rawValue, 35, "(error 35 = PKI unknown pubkey)")
}
