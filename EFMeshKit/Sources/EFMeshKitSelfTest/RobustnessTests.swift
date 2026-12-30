import Foundation
import EFMeshKit
import MeshtasticProtos

/// CODE-REVIEW-IOS H3, M1, L10, L12: the Bluetooth drain state, timers from an earlier connection, packet id 0.
func robustnessTests() async {
    section("Bluetooth drain state (H3, L12)")
    var d = DrainState()
    check(d.want(), "first FromNum starts a read")
    check(!d.want(), "second FromNum while reading waits")
    d.reset() // didDisconnect while that read was in flight
    check(d.want(), "after a drop the next link reads at once (H3)")
    check(!d.readDone(), "empty read ends the drain")
    check(d.want(), "next FromNum reads again")
    check(!d.want(), "FromNum during a read is remembered")
    check(d.readDone(), "a failed or empty read with a FromNum waiting reads again (L12)")
    check(!d.readDone(), "then stops")
    await packetIDZeroTests()
    await staleConfigTimerTests()
}

func packetIDZeroTests() async {
    section("packet id 0 (L10)")
    let radio = FakeRadio.fresh28()
    let s = RadioSession(transport: radio)
    do {
        try await within(5, "connect") { try await s.connect() }
        // L10: two different texts with packet id 0 from one sender are two messages.
        radio.pushPacket(textPacket("first", from: stranger, channel: 0, id: 0))
        radio.pushPacket(textPacket("second", from: stranger, channel: 0, id: 0))
        await settle()
        eq(await s.messages.filter { $0.packetID == 0 }.map(\.text), ["first", "second"], "id-0 texts not merged (L10)")
        await s.disconnect()
    } catch { check(false, "id 0 flow", "\(error)") }
}

/// M1: the first connect's 30 s config timers must not fail the download of a later reconnect.
func staleConfigTimerTests() async {
    section("stale config timers (M1)")
    let radio = FakeRadio.fresh28()
    let s = RadioSession(transport: radio)
    await s.setConfigTimeout(2.0)
    do {
        try await within(5, "connect") { try await s.connect() } // t=0: stage timers due at t=2
        radio.configDelay = 1.6                                       // the restarted radio is slow to answer
        let stream = await s.events()
        radio.simulateRestart()                                      // reconnect starts at t~1, stage 1 ends t~2.6
        _ = try await within(10, "ready again after the drop") {
            var dropped = false
            for await e in stream {
                guard case .connection(let c) = e else { continue }
                if c != .ready { dropped = true } else if dropped { return true }
            }
            return false
        }
        check(true, "reconnect download survives the first connect's timers")
        eq(await s.status, .ready, "ready after the slow restart")
        await s.disconnect()
    } catch { check(false, "reconnect after a slow restart", "\(error)") }
}
