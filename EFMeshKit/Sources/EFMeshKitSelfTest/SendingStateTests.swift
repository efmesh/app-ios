import Foundation
import EFMeshKit
import MeshtasticProtos

/// W9-SENT (docs/PRODUCT.md item 6): a bubble says "sending…" from the hand-over until the radio takes the text (its
/// QueueStatus for that packet id, or our own radio's Routing reply, the answers the pacing already waits for), then
/// "sent". With neither within the pacing fallback (3.0 s; old firmware may send no QueueStatus) it says "sent" anyway.
/// Same as Android (core BroadcastDeliveryTest).
func sendingStateTests() async {
    section("\"sending…\" until the radio takes a text (W9-SENT)")
    func connected(_ r: FakeRadio, fallback: TimeInterval, textRetry: TimeInterval? = nil) async throws -> RadioSession {
        let s = RadioSession(transport: r)
        await s.setPacing(text: 0.03, position: 0.05, textFallback: fallback, textRetry: textRetry)
        try await within(5, "connect") { try await s.connect() }
        return s
    }
    func shown(_ s: RadioSession, _ text: String) async -> ChatMessage? { await s.messages.first { $0.outgoing && $0.text == text } }

    eq(Delivery.sending.words, "sending\u{2026}", "the words while the radio hasn't taken it")
    eq(Delivery.sent.words, "sent", "then sent")
    eq(await RadioSession(transport: FakeRadio.fresh28()).textFallback, 3.0, "the fallback is the pacing fallback, 3.0 s")

    do {
        let r = FakeRadio.fresh28(); r.ackTexts = false; let s = try await connected(r, fallback: 20)
        _ = try await s.sendText("took it", channel: 1); await settle(0.4)
        eq(await shown(s, "took it")?.delivery, .sent, "QueueStatus for the id: sent (no Routing, fallback far away)")
        await s.disconnect()
    } catch { check(false, "queue status", "\(error)") }

    do {
        let r = FakeRadio.fresh28(); r.sendQueueStatus = false; let s = try await connected(r, fallback: 20)
        let m = try await s.sendText("routed", channel: 1)
        eq(m.delivery, .sending, "handed over, nothing back yet: sending")
        await settle(0.8)
        eq(await shown(s, "routed")?.delivery, .heard, "no QueueStatus: our radio's Routing reply is the answer")
        await s.disconnect()
    } catch { check(false, "routing", "\(error)") }

    do {
        let r = FakeRadio.fresh28(); r.sendQueueStatus = false; r.ackTexts = false; let s = try await connected(r, fallback: 1.0)
        let m = try await s.sendText("old fw", channel: 1)
        eq(m.delivery, .sending, "old firmware: sending at the hand-over")
        await settle(0.5)
        eq(await shown(s, "old fw")?.delivery, .sending, "still sending before the fallback")
        await settle(0.9)
        eq(await shown(s, "old fw")?.delivery, .sent, "neither answer within the fallback: sent anyway")
        await s.disconnect()
    } catch { check(false, "fallback", "\(error)") }

    do {
        let r = FakeRadio.fresh28(); r.ackTexts = false; r.queueRes = 1; let s = try await connected(r, fallback: 20)
        _ = try await s.sendText("full", channel: 1); await settle(0.4)
        eq(await shown(s, "full")?.delivery, .notSent, "a refusing QueueStatus: not sent")
        eq(await shown(s, "full")?.failure, "the radio's send queue is full", "with the reason")
        await s.disconnect()
    } catch { check(false, "queue refused", "\(error)") }

    do {
        let r = FakeRadio.fresh28(); r.textLimit = 0.6; r.ackTexts = false; let s = try await connected(r, fallback: 20, textRetry: 0.9)
        _ = try await s.sendText("one", channel: 1); let first = try await s.sendText("two", channel: 1).packetID
        await settle(0.4)
        let m = await shown(s, "two")
        check(m?.packetID != first && m?.delivery == .sending, "refused for the rate limit: the resend shows sending again", "\(String(describing: m))")
        await settle(1.2)
        eq(await shown(s, "two")?.delivery, .sent, "the resend is taken: sent")
        await s.disconnect()
    } catch { check(false, "resend", "\(error)") }

    do {
        let r = FakeRadio.fresh28(); r.holdText = { $0 == "held" }; let s = try await connected(r, fallback: 0.2)
        Task { _ = try? await s.sendText("held", channel: 1) }
        await settle(0.6)
        eq(await shown(s, "held")?.delivery, .sending, "a hand-over the radio hasn't finished stays sending (demo hook)")
        await s.disconnect()
    } catch { check(false, "held", "\(error)") }
}
