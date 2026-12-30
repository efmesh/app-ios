import Foundation
import EFMeshKit
import MeshtasticProtos

/// Integration against two meshtasticd nodes (efmesh-app sim/), over TCP. Nothing transmits on air:
/// meshtasticd's simulated radio only.
func simTests(_ a: (String, UInt16), _ b: (String, UInt16)) async {
    section("sim: two meshtasticd nodes over TCP")
    let A = RadioSession(transport: TCPTransport(host: a.0, port: a.1))
    let B = RadioSession(transport: TCPTransport(host: b.0, port: b.1))
    do {
        try await within(40, "connect A") { try await A.connect() }
        try await within(40, "connect B") { try await B.connect() }
        let sa = await A.state, sb = await B.state
        check(sa.configComplete && sb.configComplete, "both configs downloaded")
        guard let na = sa.myNodeNum, let nb = sb.myNodeNum else { check(false, "node numbers"); return }
        print("  A=!\(String(na, radix: 16)) fw \(sa.firmwareVersion ?? "?") channels \(sa.channels.count) nodes \(sa.nodes.count)")
        print("  B=!\(String(nb, radix: 16)) fw \(sb.firmwareVersion ?? "?") channels \(sb.channels.count) nodes \(sb.nodes.count)")
        eq(sa.channels.count, 8, "A: 8 channel slots")
        check(sa.firmwareVersion != nil, "A: firmware version")
        print("  A EF check: \(EF.check(EFSnapshot(sa)).map { "\($0.sev.rawValue):\($0.id)" }.joined(separator: " "))")

        // Name
        let stamp = String(Int(Date().timeIntervalSince1970) % 10000)
        // Does a heartbeat get an answer? (The session's dead-link watchdog relies on traffic.)
        let before = await A.state.lastActivity ?? .distantPast
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        await A.sendHeartbeat()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let after = await A.state.lastActivity ?? .distantPast
        print("  heartbeat answered: \(after > before)")

        // set_owner restarts 2.8.4 about 7 s later: wait for the drop and the automatic reconnect.
        try await A.setOwner(longName: "EF Test A \(stamp)", shortName: "EFTA")
        let dropped = (try? await waitFor(A, 15, "A restarts") { if case .connection(let c) = $0, c != .ready { return true }; return false }) != nil
        print("  A restarted after set_owner: \(dropped)")
        if dropped { try await waitFor(A, 60, "A back") { if case .connection(.ready) = $0 { return true }; return false } }
        eq(await A.state.longName, "EF Test A \(stamp)", "A: new name in the fresh download")
        // The nonce-1 heartbeat after the restart makes A announce itself: B should see the new name soon.
        let newName = "EF Test A \(stamp)"
        let t0 = Date()
        let seen = (try? await waitFor(B, 90, "B sees A's new name") { e in
            if case .state(let st) = e, st.nodes[na]?.user.longName == newName { return true }
            return false
        }) != nil
        print("  B saw the new name: \(seen) after \(Int(Date().timeIntervalSince(t0))) s")
        check(seen, "B sees A's new name (nonce-1 heartbeat after rename)")
        let owner = try await within(10, "read owner") { try await A.readOwner() }
        eq(owner.longName, "EF Test A \(stamp)", "A: name set and read back")
        eq(owner.shortName, "EFTA", "A: short name")

        // Squad on both (same key), in each node's free slot
        let sq = SquadInfo(name: "Owls\(stamp)", keyBytes: Squad.generateKey())
        guard let ia = Squad.pickSlot(EFSnapshot(sa)), let ib = Squad.pickSlot(EFSnapshot(sb)) else { check(false, "free slots"); return }
        try await A.apply([Squad.write(index: ia, squad: sq)], transaction: false)
        try await B.apply([Squad.write(index: ib, squad: sq)], transaction: false)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let ca = try await within(10, "read A squad") { try await A.readChannel(ia) }
        let cb = try await within(10, "read B squad") { try await B.readChannel(ib) }
        check(ca.settings.name == sq.name && ca.settings.psk == sq.keyBytes && ca.role == .secondary, "A: squad stored in slot \(ia)")
        check(cb.settings.name == sq.name && cb.settings.psk == sq.keyBytes, "B: squad stored in slot \(ib)")
        eq(ca.settings.moduleSettings.positionPrecision, 32, "A: squad exact position")

        // Text A -> B on the squad
        let text = "hello squad \(stamp)"
        let got = Task { try await waitFor(B, 30, "B hears A") { if case .message(let m) = $0, m.text == text, m.from == na { return true }; return false } }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let sent = try await A.sendText(text, channel: UInt32(ia))
        do { try await got.value; check(true, "text A->B arrived") } catch { check(false, "text A->B arrived", "\(error)") }
        let rx = await B.messages.first { $0.text == text }
        eq(rx.map { Int($0.channel) }, ib, "B got it on its squad slot")
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let d = await A.messages.first { $0.packetID == sent.packetID }?.delivery
        print("  A's delivery state: \(d?.words ?? "?")")
        check(d == .delivered || d == .sent, "A: delivery state sent/delivered", "\(String(describing: d))")

        // Position A -> B on the squad
        let pos = RadioPosition(latitude: 43.5225, longitude: -86.3667, altitude: 230)
        let gotPos = Task {
            try await waitFor(B, 30, "B gets A's position") { e in
                if case .state(let st) = e, let p = st.nodes[na]?.radioPosition, abs(p.latitude - 43.5225) < 1e-5 { return true }
                return false
            }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        try await A.broadcastPosition(pos, channel: UInt32(ia))
        do { try await gotPos.value; check(true, "position A->B arrived") } catch { check(false, "position A->B arrived", "\(error)") }
        if let p = await B.state.nodes[na]?.radioPosition { print("  B sees A at \(p.latitude), \(p.longitude) (\(p.precisionBits) bits)") }

        // Clean up: take the test squad off both nodes again.
        var off = Channel(); off.index = Int32(ia); off.role = .disabled
        try? await A.apply([RadioSession.write(setChannel: off)], transaction: false)
        off.index = Int32(ib)
        try? await B.apply([RadioSession.write(setChannel: off)], transaction: false)
        await A.disconnect(); await B.disconnect()
    } catch {
        check(false, "sim flow", "\(error)")
        await A.disconnect(); await B.disconnect()
    }
}
