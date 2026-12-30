import Foundation
import EFMeshKit
import MeshtasticProtos

/// M3: a sent squad text nobody answers becomes "no radio nearby repeated this" (W9-BCAST; a DM: "not delivered",
/// "no answer yet"); a late ack still turns it heard.
func deliveryTimeoutTests() async {
    section("no answer = not delivered (M3)")
    let radio = FakeRadio.fresh28()
    radio.ackTexts = false
    let s = RadioSession(transport: radio)
    await s.setPacing(text: 0.05, position: 0.05, deliveryTimeout: 0.5)
    do {
        try await within(5, "connect") { try await s.connect() }
        let m = try await s.sendText("anyone?", channel: 0)
        check(m.delivery == .sending || m.delivery == .sent, "sending, then sent at first (W9-SENT)", "\(m.delivery)")
        await settle(0.2)
        eq(await s.messages.first { $0.packetID == m.packetID }?.delivery, .sent, "still sent before the timeout")
        await settle(0.6)
        let late = await s.messages.first { $0.packetID == m.packetID }
        eq(late?.delivery, .notRepeated, "not repeated after the timeout (a broadcast)")
        eq(late?.failure, nil, "no failure words: nothing failed")
        // Our own radio's answer after all (only it, or a DM's addressee, may mark it delivered: B16).
        var r = Routing(); r.errorReason = .none
        var p = MeshPacket(); p.id = randomPacketID(); p.from = radio.myNum; p.to = radio.myNum
        var d = DataMessage(); d.portnum = .routingApp; d.payload = (try? r.serializedData()) ?? Data(); d.requestID = m.packetID
        p.decoded = d
        radio.pushPacket(p)
        await settle()
        eq(await s.messages.first { $0.packetID == m.packetID }?.delivery, .heard, "a late ack still turns it heard")
        await s.disconnect()
    } catch { check(false, "delivery timeout flow", "\(error)") }
}
