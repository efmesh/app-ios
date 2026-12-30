import Foundation
import EFMeshKit
import MeshtasticProtos

/// spec/PROTOCOL.md "Delivery states" (W9-BCAST): a squad or forest-chat text is "sent", then "heard by another radio"
/// (implicit ack) or, when the radio gives up with no repeat, "no radio nearby repeated this"; never "not delivered".
/// A real refusal is "not sent" with the reason. Direct messages keep delivered / not delivered. Same as Android.
func broadcastDeliveryTests() async {
    section("squad and forest-chat delivery states (W9-BCAST)")
    func connected(_ r: FakeRadio, deliveryTimeout: TimeInterval = 120, textRetry: TimeInterval? = nil) async throws -> RadioSession {
        let s = RadioSession(transport: r)
        await s.setPacing(text: 0.03, position: 0.05, deliveryTimeout: deliveryTimeout, textFallback: 0.1, textRetry: textRetry)
        try await within(5, "connect") { try await s.connect() }
        return s
    }
    func shown(_ s: RadioSession, _ text: String) async -> ChatMessage? { await s.messages.first { $0.outgoing && $0.text == text } }

    // Words (the bubble's line and the link).
    eq(Delivery.sent.words, "sent", "sent")
    eq(Delivery.heard.words, "heard by another radio", "heard by another radio")
    eq(Delivery.notRepeated.words, "sent", "no radio repeated it: still \"sent\" (Lead decision after UX-4)")
    eq(Delivery.notRepeated.quietNote, "no radio nearby repeated this", "the quiet note under it")
    eq(Delivery.notSent.words, "not sent", "not sent")
    eq(Delivery.delivered.words, "delivered", "DM delivered kept")
    eq(Delivery.notDelivered.words, "not delivered", "DM not delivered (no \"yet\", PRODUCT.md)")
    eq(Delivery.whyLink, "Why?", "the small link")
    check(Delivery.notSent.isFailure && Delivery.notDelivered.isFailure, "real failures are red with Send again")
    check(![Delivery.notRepeated, .heard, .sent, .sending, .delivered].contains(where: \.isFailure), "not repeated is quiet, not a failure")

    // The shared table.
    func eqState(_ a: (Delivery, String?), _ d: Delivery, _ w: String?, _ what: String) { eq(a.0, d, what); eq(a.1, w, what + " (words)") }
    eqState(RadioSession.answered(direct: false, fromAddressee: false, error: .none), .heard, nil, "broadcast ack = heard")
    eqState(RadioSession.answered(direct: true, fromAddressee: false, error: .none), .sent, nil, "DM ack from our radio = still sent")
    eqState(RadioSession.answered(direct: true, fromAddressee: true, error: .none), .delivered, nil, "DM ack from the addressee = delivered")
    eqState(RadioSession.answered(direct: false, fromAddressee: false, error: .maxRetransmit), .notRepeated, nil, "broadcast gave up = not repeated")
    eqState(RadioSession.answered(direct: true, fromAddressee: false, error: .maxRetransmit), .notDelivered, "no radio answered", "DM gave up = not delivered")
    eqState(RadioSession.answered(direct: false, fromAddressee: false, error: .noChannel), .notSent, "the radio couldn't send it", "broadcast refused = not sent")

    do {
        let r = FakeRadio.fresh28(); let s = try await connected(r)
        _ = try await s.sendText("squad hi", channel: 1); await settle(0.6)
        eq(await shown(s, "squad hi")?.delivery, .heard, "a repeated broadcast is heard by another radio")
        await s.disconnect()
    } catch { check(false, "heard", "\(error)") }

    for e in [Routing.Error.maxRetransmit, .timeout] {
        do {
            let r = FakeRadio.fresh28(); r.failText = { _ in e }; let s = try await connected(r)
            _ = try await s.sendText("anyone?", channel: 1); await settle(0.6)
            let m = await shown(s, "anyone?")
            eq(m?.delivery, .notRepeated, "\(e): nobody repeated it, never not delivered")
            eq(m?.failure, nil, "\(e): no failure reason")
            await s.disconnect()
        } catch { check(false, "not repeated \(e)", "\(error)") }
    }

    do {
        let r = FakeRadio.fresh28(); r.ackTexts = false; let s = try await connected(r, deliveryTimeout: 0.4)
        let m = try await s.sendText("quiet", channel: 1); await settle(0.8)
        eq(await shown(s, "quiet")?.delivery, .notRepeated, "no answer at all: not repeated")
        var rr = Routing(); rr.errorReason = .none
        var p = MeshPacket(); p.id = randomPacketID(); p.from = r.myNum; p.to = r.myNum
        var d = DataMessage(); d.portnum = .routingApp; d.payload = (try? rr.serializedData()) ?? Data(); d.requestID = m.packetID
        p.decoded = d
        r.pushPacket(p); await settle()
        eq(await shown(s, "quiet")?.delivery, .heard, "a late repeat still turns it heard")
        await s.disconnect()
    } catch { check(false, "no answer", "\(error)") }

    for (e, words) in [(Routing.Error.noChannel, "the radio couldn't send it"), (.tooLarge, "the message is too long"),
                       (.dutyCycleLimit, "the radio has used its sending time; try again in a bit")] {
        do {
            let r = FakeRadio.fresh28(); r.failText = { _ in e }; let s = try await connected(r)
            _ = try await s.sendText("x", channel: 1); await settle(0.6)
            eq(await shown(s, "x")?.delivery, .notSent, "\(e): a real refusal is not sent")
            eq(await shown(s, "x")?.failure, words, "\(e): with the reason")
            await s.disconnect()
        } catch { check(false, "not sent \(e)", "\(error)") }
    }

    do {
        let r = FakeRadio.fresh28(); r.textLimit = 5; let s = try await connected(r, textRetry: 0.3)
        _ = try await s.sendText("one", channel: 1); _ = try await s.sendText("two", channel: 1)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        eq(await shown(s, "two")?.delivery, .notSent, "refused twice for the rate limit: not sent")
        eq(await shown(s, "two")?.failure, "the radio was busy; send it again", "with the reason")
        await s.disconnect()
    } catch { check(false, "rate limit", "\(error)") }

    do {
        let r = squadRadio()
        r.peers = [FakeRadio.Peer(num: 0x0BAD_BEEF, longName: "Sky", shortName: "SKY", position: nil, channel: 1, minutesAgo: 1)]
        let s = try await connected(r)
        _ = try await s.sendDirect("dm ok", to: 0x0BAD_BEEF); await settle(0.6)
        eq(await shown(s, "dm ok")?.delivery, .delivered, "DM keeps delivered")
        r.failText = { $0 == "dm gone" ? .maxRetransmit : nil }
        _ = try await s.sendDirect("dm gone", to: 0x0BAD_BEEF); await settle(0.6)
        eq(await shown(s, "dm gone")?.delivery, .notDelivered, "DM keeps not delivered")
        eq(await shown(s, "dm gone")?.failure, "no radio answered", "with the reason")
        await s.disconnect()
    } catch { check(false, "DM", "\(error)") }
}
