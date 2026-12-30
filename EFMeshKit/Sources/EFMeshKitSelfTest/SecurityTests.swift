import Foundation
import EFMeshKit
import MeshtasticProtos

/// CODE-REVIEW-IOS H1, H2, M4, L1: hostile packets and text from strangers on the mesh.

let stranger: UInt32 = 0x0C0F_FEE0

/// An ADMIN_APP broadcast from `from` on `channel`, as the radio hands every heard broadcast to the phone.
private func adminPacket(_ a: AdminMessage, from: UInt32, channel: UInt32 = 0, to: UInt32 = RadioSession.broadcast, requestID: UInt32 = 0) -> MeshPacket {
    var p = MeshPacket(); p.id = randomPacketID(); p.from = from; p.to = to; p.channel = channel
    p.rxTime = UInt32(Date().timeIntervalSince1970)
    var d = DataMessage(); d.portnum = .adminApp; d.payload = (try? a.serializedData()) ?? Data(); d.requestID = requestID
    p.decoded = d
    return p
}

func textPacket(_ text: String, from: UInt32, channel: UInt32, id: UInt32) -> MeshPacket {
    var p = MeshPacket(); p.id = id; p.from = from; p.to = RadioSession.broadcast; p.channel = channel
    p.rxTime = UInt32(Date().timeIntervalSince1970)
    var d = DataMessage(); d.portnum = .textMessageApp; d.payload = Data(text.utf8); p.decoded = d
    return p
}

func settle(_ s: Double = 0.3) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

func securityTests() async {
    unitSafe()
    await strangerAdminTests()
    await hostileIndexTests()
}

func unitSafe() {
    section("safe conversions and display text")
    var c = Channel(); c.index = -1
    eq(c.slot, nil, "slot -1 is no slot")
    c.index = 8; eq(c.slot, nil, "slot 8 is no slot")
    c.index = Int32.max; eq(c.slot, nil, "huge slot is no slot")
    c.index = 7; eq(c.slot, 7, "slot 7")
    c.index = 0; eq(c.slot, 0, "slot 0")
    eq(Safe.e7(.nan), nil, "NaN degrees")
    eq(Safe.e7(.infinity), nil, "infinite degrees")
    eq(Safe.e7(214.7), nil, "214.7 degrees")
    eq(Safe.e7(-86.36842), -863_684_200, "real longitude")
    eq(Safe.epoch(Date(timeIntervalSince1970: -5)), 0, "time before 1970")
    eq(Safe.epoch(Date(timeIntervalSince1970: 1e12)), UInt32.max, "time past 2106")
    eq(Safe.int32(.nan), nil, "NaN altitude")
    eq(Safe.int32(3e10), nil, "huge altitude")
    var pos = Position(); pos.latitudeI = Int32.max; pos.longitudeI = 10
    check(RadioPosition(pos) == nil, "latitude 214.7 degrees dropped (L1)")
    pos.latitudeI = 435_200_000; pos.longitudeI = -863_600_000
    check(RadioPosition(pos) != nil, "real position kept")
    check(RadioPosition(latitude: .nan, longitude: 1).protobuf() == nil, "NaN position has no protobuf")
    eq(JSONValue.number(.nan).int, nil, "JSON NaN is no int")
    eq(JSONValue.number(1e300).int, nil, "JSON 1e300 is no int")
}

/// H1: an AdminMessage from anyone but our own radio, answering a request we sent, changes nothing.
func strangerAdminTests() async {
    section("stranger admin broadcasts (H1)")
    let radio = FakeRadio.fresh28()
    radio.checkPasskey = true
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05, adminAckTimeout: 2)
    do {
        try await within(5, "connect") { try await s.connect() }
        let sq = SquadInfo(name: "Owls", keyBytes: Squad.generateKey())
        try await s.apply([Squad.write(index: 1, squad: sq)], transaction: false)
        let before = await s.state
        eq(before.squadChannel?.settings.psk, sq.keyBytes, "our squad on the radio")

        // The attacker's channel, config, owner and passkey, broadcast on the public default channel.
        var evil = Channel(); evil.index = 1; evil.role = .secondary
        evil.settings.name = "Owls"; evil.settings.psk = Data(repeating: 0xEE, count: 32)
        evil.settings.moduleSettings.positionPrecision = 32
        var a1 = AdminMessage(); a1.getChannelResponse = evil; a1.sessionPasskey = Data([6, 6, 6])
        var lora = Config(); var lc = Config.LoRaConfig(); lc.region = .eu868; lc.txEnabled = false; lora.lora = lc
        var a2 = AdminMessage(); a2.getConfigResponse = lora
        var mallory = User(); mallory.longName = "Mallory"; mallory.shortName = "MAL"; mallory.isLicensed = true
        var a3 = AdminMessage(); a3.getOwnerResponse = mallory
        var a4 = AdminMessage(); a4.getOwnerRequest = true; a4.sessionPasskey = Data([1, 2, 3, 4]) // EF firmware passes requests
        for a in [a1, a2, a3, a4] { radio.pushPacket(adminPacket(a, from: stranger)) }
        // Even one that claims to answer one of our ids, and one dressed up as from our radio but unsolicited.
        radio.pushPacket(adminPacket(a1, from: stranger, to: radio.myNum, requestID: 12345))
        radio.pushPacket(adminPacket(a3, from: radio.myNum, to: radio.myNum, requestID: 777))
        await settle()

        let after = await s.state
        eq(after.squadChannel?.settings.psk, sq.keyBytes, "squad key unchanged (invite QR stays ours)")
        eq(after.config.lora.region, .us, "LoRa region unchanged")
        eq(after.config.lora.txEnabled, true, "transmit still on")
        eq(after.longName, "Meshtastic 3c4d", "our name unchanged")
        eq(await s.status, .ready, "still connected")

        // Our passkey is still the radio's: the next writes are taken.
        try await s.setOwner(longName: "Sunny Fox", shortName: "SF")
        eq(radio.rejectedForPasskey, 0, "no write refused for a stranger's passkey")
        eq(radio.owner.longName, "Sunny Fox", "rename reached the radio")
        let w = radio.adminWrites.last
        if case .setOwner(let u) = w?.payloadVariant {
            eq(u.isLicensed, false, "rename never carries a stranger's is_licensed")
            eq(u.id, "", "rename carries only the two name fields")
            eq(u.publicKey, Data(), "rename carries no key")
        } else { check(false, "rename was a set_owner") }
        // The plan the next fix writes is built from our radio's state, not the attacker's.
        let plan = try Profile.planEfSetup(EFSnapshot(await s.state), squad: sq)
        let loraWrite = plan.writes.compactMap { w -> Config.LoRaConfig? in
            if case .setConfig(let c) = w.payloadVariant, case .lora(let l) = c.payloadVariant { return l }; return nil }.first
        check(loraWrite == nil || loraWrite?.txEnabled == true, "a fix never writes the attacker's tx_enabled")
        await s.disconnect()
    } catch { check(false, "stranger admin flow", "\(error)") }

    // A radio whose own owner is licensed keeps that flag on a rename (the firmware copies it from set_owner).
    let lic = FakeRadio.fresh28()
    lic.owner.isLicensed = true
    let s2 = RadioSession(transport: lic)
    do {
        try await within(5, "connect licensed") { try await s2.connect() }
        let a = await s2.ownerWrite(longName: "Ham", shortName: "HAM")
        eq(a.setOwner.isLicensed, true, "rename keeps our own radio's is_licensed")
        await s2.disconnect()
    } catch { check(false, "licensed flow", "\(error)") }
}

/// H2: channel indexes from the radio or the mesh outside 0...7 never trap and never become the squad.
func hostileIndexTests() async {
    section("hostile channel indexes (H2)")
    let radio = FakeRadio.fresh28()
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05)
    do {
        try await within(5, "connect") { try await s.connect() }
        for idx: Int32 in [-1, 8, Int32.min, Int32.max] {
            var c = Channel(); c.index = idx; c.role = .secondary
            c.settings.name = "Evil"; c.settings.psk = Data(repeating: 0xAB, count: 32); c.settings.moduleSettings.positionPrecision = 32
            radio.pushChannel(c) // as if our own radio sent it
            var a = AdminMessage(); a.getChannelResponse = c
            radio.pushPacket(adminPacket(a, from: stranger))
        }
        await settle()
        let st = await s.state
        check(st.channels.keys.allSatisfy { (0...7).contains($0) }, "only slots 0...7 kept", "\(st.channels.keys.sorted())")
        check(st.squadChannel == nil, "a hostile slot never becomes the squad")
        // The packets that used to reach UInt32(index) and trap.
        radio.peerSays("still alive?", from: stranger, channel: 0)
        radio.peerPosition(RadioPosition(latitude: 43.52, longitude: -86.36), from: stranger, channel: 0)
        var badPos = Position(); badPos.latitudeI = Int32.max; badPos.longitudeI = Int32.min
        var p = MeshPacket(); p.id = randomPacketID(); p.from = stranger; p.to = RadioSession.broadcast
        var d = DataMessage(); d.portnum = .positionApp; d.payload = (try? badPos.serializedData()) ?? Data(); p.decoded = d
        radio.pushPacket(p)
        await settle()
        check(await s.messages.contains { $0.text == "still alive?" }, "no trap: later packets still handled")
        check(await s.state.nodes[stranger]?.radioPosition.map { abs($0.latitude) <= 90 } ?? true, "out-of-range position not shown as a place")

        await s.disconnect()
    } catch { check(false, "hostile index flow", "\(error)") }
}
