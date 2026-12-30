import Foundation
import EFMeshKit
import MeshtasticProtos

/// Wait for an event matching `pred` on a session's stream.
func waitFor(_ s: RadioSession, _ seconds: Double, _ what: String, _ pred: @escaping @Sendable (SessionEvent) -> Bool) async throws {
    let stream = await s.events()
    _ = try await within(seconds, what) {
        for await e in stream where pred(e) { return true }
        return false
    }
}

func sessionTests() async {
    section("session (fake radio)")
    let radio = FakeRadio.fresh28()
    radio.peers = [FakeRadio.Peer(num: 0x0BAD_F00D, longName: "Sky", shortName: "SK", position: RadioPosition(latitude: 43.5225, longitude: -86.3667), channel: 1, minutesAgo: 2)]
    radio.autoReply = { text, _ in text == "ping" ? "pong" : nil }
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05)
    do {
        try await within(5, "connect") { try await s.connect() }
        let st = await s.state
        check(st.configComplete, "config downloaded")
        eq(st.myNodeNum, radio.myNum, "my node number")
        eq(st.channels.count, 8, "8 channel slots")
        eq(st.config.lora.modemPreset, .longTurbo, "lora config read")
        eq(st.firmwareVersion, "2.8.4.abc", "metadata read")
        eq(st.nodes[0x0BAD_F00D]?.user.longName, "Sky", "peer known")
        check(await s.hasPasskey, "session passkey fetched")
        eq(await s.status, .ready, "ready")

        try await s.setOwner(longName: "Sunny Fox", shortName: TextLimits.autoShortName("Sunny Fox"))
        eq(radio.owner.longName, "Sunny Fox", "owner written")
        eq(radio.owner.shortName, "SF", "short name written")
        eq(try await s.readOwner().longName, "Sunny Fox", "owner read back")
        let ownerWrite = radio.adminWrites.last
        check(ownerWrite?.sessionPasskey == Data([9, 8, 7, 6, 5, 4, 3, 2]), "admin write carries the passkey")

        // EF setup in one transaction: the radio restarts, the session reconnects by itself.
        let sq = SquadInfo(name: "Owls", keyBytes: Squad.generateKey())
        let plan = try Profile.planEfSetup(EFSnapshot(await s.state), squad: sq)
        let back = Task {
            let stream = await s.events()
            _ = try await within(15, "reconnect after restart") {
                var dropped = false
                for await e in stream {
                    guard case .connection(let c) = e else { continue }
                    if c != .ready { dropped = true } else if dropped { return true }
                }
                return false
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        try await s.apply(plan.writes)
        try await back.value
        eq(radio.commits, 1, "one save and restart")
        let after = EFSnapshot(await s.state)
        eq(EF.check(after).filter { $0.sev != .info }.map(\.id), [], "checker clean after setup + reconnect")
        eq(after.channels[1]?.settings.name, "Owls", "squad in slot 1 on the radio")

        // Text to the squad: sent, then heard by another radio (it repeated it), then a reply.
        let reply = Task { try await waitFor(s, 5, "reply") { if case .message(let m) = $0, !m.outgoing, m.text == "pong" { return true }; return false } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let m = try await s.sendText("ping", channel: 1)
        check(m.delivery == .sending || m.delivery == .sent, "sending until the radio takes it (W9-SENT), then sent", "\(m.delivery)")
        try await reply.value
        let mm = await s.messages.first { $0.packetID == m.packetID }
        eq(mm?.delivery, .heard, "heard by another radio")
        eq(await s.conversation(channel: 1).map(\.text), ["ping", "pong"], "squad conversation")
        // Direct message to an unknown radio: not delivered yet.
        let dm = try await s.sendDirect("hi", to: 0x1234_5678) // on the squad slot (B2)
        try? await Task.sleep(nanoseconds: 600_000_000)
        eq(await s.messages.first { $0.packetID == dm.packetID }?.delivery, .notDelivered, "unreachable DM not delivered")
        do { _ = try await s.sendText(String(repeating: "x", count: 201), channel: 1); check(false, "too long refused") } catch { check(true, "too long refused") }

        // Phone position goes to our own radio; straight broadcast only to an exact squad.
        try await s.sendPhonePosition(RadioPosition(latitude: 43.52, longitude: -86.36))
        try? await Task.sleep(nanoseconds: 100_000_000)
        eq(radio.myPosition?.latitudeI, 435_200_000, "phone position reached the radio")
        do { try await s.broadcastPosition(RadioPosition(latitude: 43.52, longitude: -86.36), channel: 2); check(false, "no exact position to forest-chat") }
        catch { check(true, "no exact position to forest-chat") }
        try await s.broadcastPosition(RadioPosition(latitude: 43.52, longitude: -86.36), channel: 1)

        // Incoming text from a peer.
        let inc = Task { try await waitFor(s, 3, "incoming") { if case .message(let m) = $0, m.text == "where r u" { return true }; return false } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        radio.peerSays("where r u", from: 0x0BAD_F00D, channel: 1)
        try await inc.value
        check(true, "incoming text")
        await s.disconnect()
        eq(await s.status, .disconnected(reason: nil), "disconnected")
    } catch {
        check(false, "session flow", "\(error)")
    }
}

/// PROTOCOL.md addendum (EF firmware sim): hop_limit 3 on every packet; one nonce-1 heartbeat after a
/// rename's restart, and never otherwise.
func protocolRuleTests() async {
    section("protocol rules (fake radio)")
    let radio = squadRadio() // a squad, so a DM has its slot (B2)
    radio.restartOnOwner = true
    radio.peers = [FakeRadio.Peer(num: 0x0BAD_F00D, longName: "Sky", shortName: "SK", position: nil, channel: 0, minutesAgo: 1)]
    let s = RadioSession(transport: radio)
    await s.setRenameRetryAfter(1.0)
    await s.setPacing(text: 0.05, position: 0.05)
    do {
        try await within(5, "connect") { try await s.connect() }
        _ = try await s.sendText("hi", channel: 0)
        _ = try await s.sendDirect("dm", to: 0x0BAD_F00D)
        try await s.sendPhonePosition(RadioPosition(latitude: 43.52, longitude: -86.36))
        check(!radio.heartbeatNonces.contains(1), "no nonce-1 heartbeat before a rename")
        let back = Task {
            let stream = await s.events()
            _ = try await within(15, "reconnect after rename restart") {
                var dropped = false
                for await e in stream {
                    guard case .connection(let c) = e else { continue }
                    if c != .ready { dropped = true } else if dropped { return true }
                }
                return false
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        try await s.setOwner(longName: "Night Owl", shortName: "NO")
        try await back.value
        try? await Task.sleep(nanoseconds: 200_000_000)
        eq(radio.heartbeatNonces.filter { $0 == 1 }.count, 1, "exactly one nonce-1 heartbeat after the rename restart")
        if let i = radio.heartbeatNonces.firstIndex(of: 1) {
            check(i == radio.heartbeatNonces.count - 1 || !radio.heartbeatNonces[..<i].contains(1), "nonce-1 heartbeat came after the fresh download")
        }
        await s.sendHeartbeat(); await s.sendHeartbeat()
        eq(radio.heartbeatNonces.filter { $0 == 1 }.count, 1, "ordinary heartbeats never use nonce 1")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        eq(radio.heartbeatNonces.filter { $0 == 1 }.count, 2, "one retry after the wait (still connected)")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        eq(radio.heartbeatNonces.filter { $0 == 1 }.count, 2, "then no more nonce-1 heartbeats")
        _ = try await s.sendText("after", channel: 0)
        let hops = radio.packetHopLimits
        check(!hops.isEmpty && hops.allSatisfy { $0 == 3 }, "hop_limit 3 on every packet sent", "\(hops)")
        await s.disconnect()
    } catch {
        check(false, "protocol rule flow", "\(error)")
        await s.disconnect()
    }
}

/// sim/ef APPS-RESULTS bugs 1 and 3: admin writes wait for the radio's answer; a refused write is reported, not
/// "saved"; texts and positions are spaced for the radio's phone limits instead of being refused.
func writeAnswerTests() async {
    section("admin answers + pacing (fake radio)")
    func mqtt(_ pw: String) -> AdminMessage {
        var q = ModuleConfig.MQTTConfig(); q.enabled = true; q.address = EFMQTT.address; q.username = EFMQTT.username; q.password = pw; q.root = EFMQTT.root
        var m = ModuleConfig(); m.mqtt = q
        return RadioSession.write(setModuleConfig: m)
    }
    func refusal(_ op: () async throws -> Void) async -> WriteRefused? {
        do { try await op(); return nil } catch let e as WriteRefused { return e } catch { return nil }
    }

    eq(EFMQTT.testPlaceholder, "EF-TEST-NOT-REAL", "placeholder")
    check(EFMQTT.testPlaceholder.utf8.count <= EFMQTT.maxPasswordBytes, "placeholder fits the radio (<= 31 bytes)")
    check(EFMQTT.address.utf8.count <= EFMQTT.maxAddressBytes && EFMQTT.username.utf8.count <= EFMQTT.maxUsernameBytes
          && EFMQTT.root.utf8.count <= EFMQTT.maxRootBytes, "address, username, root fit")
    check(EFMQTT.fitsRadio(password: "abcd-efgh-jkmn-pqrs-tuvw"), "a new_password()-length release password fits (24 bytes)")
    check(!EFMQTT.fitsRadio(password: String(repeating: "x", count: 32)) && !EFMQTT.fitsRadio(password: String(repeating: "é", count: 16)),
          "32 bytes refused (bytes, not characters)")
    eq(RadioSession.sectionName(mqtt("x")), "the Forest gateway (MQTT) settings", "section words: MQTT")
    var c0 = Channel(); c0.index = 0
    eq(RadioSession.sectionName(RadioSession.write(setChannel: c0)), "the default chat", "section words: default chat")

    let radio = FakeRadio.fresh28()
    radio.restartOnCommit = false
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.3, position: 0.4, adminAckTimeout: 2)
    do {
        try await within(5, "connect") { try await s.connect() }
        // The bug-1 write: 38 bytes. The radio refuses the whole MQTT write; the app must say so.
        let e = await refusal { try await s.apply([mqtt("EF-TEST-PLACEHOLDER-NOT-THE-REAL-LOGIN")]) }
        eq(e?.sections ?? [], ["the Forest gateway (MQTT) settings"], "38-byte MQTT write reported not saved")
        check(e?.description.hasPrefix("Your radio didn't take the Forest gateway (MQTT) settings, so that wasn't saved.") == true, "plain words", e?.description ?? "")
        check(e.map { !$0.description.contains("noResponse") && !$0.description.contains("Error") } ?? false, "no protobuf words")
        eq(radio.commits, 1, "the edit is still committed (radio not left mid-edit)")
        check(await s.state.moduleConfig.mqtt.address != EFMQTT.address, "our copy keeps what the radio has")
        try await s.apply([mqtt(EFMQTT.testPlaceholder)])
        eq(await s.state.moduleConfig.mqtt.password, EFMQTT.testPlaceholder, "16-byte placeholder taken")

        // First run with one section refused: the rest saved in the one commit, the failure names it.
        radio.refuse = { a in if case .setModuleConfig(let m) = a.payloadVariant, case .mqtt = m.payloadVariant { return .badRequest }; return nil }
        let plan = try Profile.planEfSetup(EFSnapshot(await s.state), squad: SquadInfo(name: "Owls", keyBytes: Squad.generateKey()))
        let e2 = await refusal { try await s.apply(plan.writes) }
        check(e2?.description.contains("Everything else was.") == true, "partial save says the rest was saved", e2?.description ?? "")
        eq(radio.channels[1]?.settings.name, "Owls", "the rest is on the radio")
        eq(await s.state.channels[1]?.settings.name, "Owls", "and in our copy")

        // Lone writes: a refused channel and a refused name fail; a silent radio is "didn't confirm".
        radio.refuse = { _ in .notAuthorized }
        let ch = await s.state.channels[1]!
        eq(await refusal { try await s.setChannel(ch) }?.sections ?? [], ["the Owls chat"], "refused channel write")
        eq(await refusal { try await s.setOwner(longName: "Misty Fox", shortName: "MF") }?.description ?? "",
           "Your radio didn't take the new name. Try again.", "refused name")
        radio.refuse = nil; radio.ackAdmin = false
        eq(await refusal { try await s.setChannel(ch) }?.description ?? "",
           "Your radio didn't confirm the save. Check it's still connected and try again.", "silent radio: not confirmed")
        radio.ackAdmin = true

        // Two quick Sends: both go out, spaced, none refused (without pacing the radio refuses the second).
        radio.textLimit = 0.25
        async let a1 = s.sendText("one", channel: 0)
        try? await Task.sleep(nanoseconds: 20_000_000)
        async let a2 = s.sendText("two", channel: 0)
        try? await Task.sleep(nanoseconds: 20_000_000)
        async let a3 = s.sendText("three", channel: 0)
        _ = try await (a1, a2, a3)
        try? await Task.sleep(nanoseconds: 500_000_000)
        eq(radio.sentTexts.suffix(3).map(\.text), ["one", "two", "three"], "texts in order")
        eq(radio.rateLimited, 0, "no text refused")
        let tt = radio.textTimes.suffix(3)
        check(zip(tt, tt.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 0.25 }, "texts spaced >= the radio's limit")

        // Positions: shares and phone fixes share the slot; phone fixes waiting for it collapse to the newest.
        radio.positionLimit = 0.35
        var sq = await s.state.channels[1]!; sq.settings.moduleSettings.positionPrecision = 32
        try await s.setChannel(sq)
        try await s.broadcastPosition(RadioPosition(latitude: 43.5, longitude: -86.3), channel: 1)
        async let f1 = s.sendPhonePosition(RadioPosition(latitude: 43.501, longitude: -86.3))
        try? await Task.sleep(nanoseconds: 30_000_000)
        async let f2 = s.sendPhonePosition(RadioPosition(latitude: 43.502, longitude: -86.3))
        try? await Task.sleep(nanoseconds: 30_000_000)
        async let f3 = s.sendPhonePosition(RadioPosition(latitude: 43.503, longitude: -86.3))
        let fs = try await [f1, f2, f3]
        try? await Task.sleep(nanoseconds: 200_000_000)
        eq(fs, [true, false, false], "one phone fix sent, the others folded into it")
        eq(radio.positions.count, 2, "share + one phone fix")
        eq(radio.positions.last?.position.latitudeI, 435_030_000, "the newest fix was sent")
        eq(radio.rateLimited, 0, "no position dropped by the radio")
        let pt = radio.positionTimes
        check(zip(pt, pt.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 0.35 }, "positions spaced >= the radio's limit")
        await s.disconnect()
    } catch {
        check(false, "admin answers + pacing flow", "\(error)")
        await s.disconnect()
    }

    // Control: without pacing the radio refuses the second quick text.
    let r2 = FakeRadio.fresh28(); r2.textLimit = 2
    let s2 = RadioSession(transport: r2)
    await s2.setPacing(text: 0, position: 0)
    do {
        try await within(5, "connect") { try await s2.connect() }
        _ = try await s2.sendText("one", channel: 0)
        let m2 = try await s2.sendText("two", channel: 0)
        try? await Task.sleep(nanoseconds: 200_000_000)
        eq(await s2.messages.first { $0.id == m2.id }?.delivery, .notSent, "unpaced second text refused by the radio (twice: the resend too): not sent")
        eq(await s2.messages.first { $0.id == m2.id }?.failure, "the radio was busy; send it again", "in plain words")
        await s2.disconnect()
    } catch { check(false, "unpaced control", "\(error)"); await s2.disconnect() }
}
