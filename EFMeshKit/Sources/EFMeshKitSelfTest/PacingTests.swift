import Foundation
import EFMeshKit
import MeshtasticProtos

/// spec/PROTOCOL.md "Phone API rate limits" (EF sim APPS-RESULTS bug 4), the same cases as Android 86da2d1: the radio
/// counts its 2 s / 10 s limit from when it processes a packet, so the next one goes after the radio's answer for the
/// previous one (or a fallback without one), and a RATE_LIMIT_EXCEEDED refusal is sent once more, never twice.
func pacingTests() async {
    section("pacing from the radio's answer (bug 4)")

    func connected(_ r: FakeRadio, _ setup: (RadioSession) async -> Void) async throws -> RadioSession {
        let s = RadioSession(transport: r)
        await setup(s)
        try await within(5, "connect") { try await s.connect() }
        return s
    }
    func gaps(_ t: [Date]) -> [Double] { zip(t, t.dropFirst()).map { $1.timeIntervalSince($0) } }

    // The first text is processed 0.3 s late; spacing from the hand-over (0.45 s) would put the second 0.15 s after it
    // at the radio (refused). Spaced from the radio's own answer (its QueueStatus) it lands >= 0.45 s after.
    do {
        let r = FakeRadio.fresh28(); r.textLimit = 0.4; r.textDelays = [0.3]
        let s = try await connected(r) { await $0.setPacing(text: 0.45, position: 0.05, textFallback: 3, textRetry: 5) }
        async let a = s.sendText("one", channel: 0)
        try? await Task.sleep(nanoseconds: 20_000_000)
        async let b = s.sendText("two", channel: 0)
        _ = try await (a, b)
        try? await Task.sleep(nanoseconds: 800_000_000)
        eq(r.rateLimited, 0, "no text refused when the radio is slow to process")
        eq(r.sentTexts.map(\.text), ["one", "two"], "both texts on air, in order")
        check(gaps(r.textTimes).allSatisfy { $0 >= 0.4 }, "radio-side gap >= its limit", "\(gaps(r.textTimes))")
        await s.disconnect()
    } catch { check(false, "paced from the answer", "\(error)") }

    // A radio that never answers (no QueueStatus, no ack): the next text goes the fallback after the hand-over.
    do {
        let r = FakeRadio.fresh28(); r.sendQueueStatus = false; r.ackTexts = false
        let s = try await connected(r) { await $0.setPacing(text: 0.03, position: 0.05, textFallback: 0.6) }
        async let a = s.sendText("one", channel: 0)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let b = s.sendText("two", channel: 0)
        _ = try await (a, b)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let g = gaps(r.textTimes).first ?? 0
        check(g >= 0.55 && g <= 1.5, "no answer: the fallback gap", "\(g)")
        await s.disconnect()
    } catch { check(false, "fallback gap", "\(error)") }

    // Refused with RATE_LIMIT_EXCEEDED (nothing went on air): sent once more after the retry wait, same text, new id,
    // one bubble.
    do {
        let r = FakeRadio.fresh28(); r.textLimit = 1.0
        let s = try await connected(r) { await $0.setPacing(text: 0.03, position: 0.05, textFallback: 0.1, textRetry: 1.2) }
        _ = try await s.sendText("one", channel: 0)
        let m2 = try await s.sendText("two", channel: 0)
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        eq(r.sentTexts.map(\.text), ["one", "two"], "the refused text went through on the resend")
        let sent = r.textPackets.filter { $0.text == "two" }
        eq(sent.count, 2, "two hand-overs of the refused text")
        if sent.count == 2 {
            eq(sent[0].id, m2.packetID, "first try has the bubble's id")
            check(sent[1].id != m2.packetID, "the resend has a new id")
            check(sent[0].channel == sent[1].channel && sent[0].to == sent[1].to, "same channel and addressee")
        }
        let shown = await s.messages.filter { $0.outgoing && $0.text == "two" }
        eq(shown.count, 1, "one bubble, not two")
        eq(shown.first?.packetID, sent.last?.id, "the bubble follows the resend")
        eq(shown.first?.id, m2.id, "and keeps its identity in the chat")
        eq(shown.first?.delivery, .heard, "heard after the resend")
        await s.disconnect()
    } catch { check(false, "resend once", "\(error)") }

    // Refused again: "not sent" (a broadcast), and no third try.
    do {
        let r = FakeRadio.fresh28(); r.textLimit = 5
        let s = try await connected(r) { await $0.setPacing(text: 0.03, position: 0.05, textFallback: 0.1, textRetry: 0.3) }
        _ = try await s.sendText("one", channel: 0)
        _ = try await s.sendText("two", channel: 0)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        eq(r.rateLimited, 2, "refused twice")
        eq(r.textPackets.filter { $0.text == "two" }.count, 2, "never a third try")
        eq(r.sentTexts.map(\.text), ["one"], "only the first on air")
        let shown = await s.messages.filter { $0.outgoing && $0.text == "two" }
        eq(shown.count, 1, "still one bubble")
        eq(shown.first?.delivery, .notSent, "not sent")
        eq(shown.first?.failure, "the radio was busy; send it again", "in plain words")
        await s.disconnect()
    } catch { check(false, "refused twice", "\(error)") }

    // Positions: paced from the radio's answer too.
    func squad(_ s: RadioSession) async throws {
        try await s.apply([Squad.write(index: 1, squad: SquadInfo(name: "Owls", keyBytes: Squad.generateKey()))], transaction: false)
    }
    let spot = RadioPosition(latitude: 42.5, longitude: -86.3)
    do {
        let r = FakeRadio.fresh28(); r.positionLimit = 0.4; r.positionDelays = [0.3]
        let s = try await connected(r) { await $0.setPacing(text: 0.05, position: 0.45, positionFallback: 3, positionRetry: 5) }
        try await squad(s)
        try await s.broadcastPosition(spot, channel: 1)
        try await s.broadcastPosition(spot, channel: 1)
        try? await Task.sleep(nanoseconds: 300_000_000)
        eq(r.rateLimited, 0, "no position refused when the radio is slow to process")
        eq(r.positions.count, 2, "both positions taken")
        check(gaps(r.positionTimes).allSatisfy { $0 >= 0.4 }, "radio-side position gap >= its limit", "\(gaps(r.positionTimes))")
        await s.disconnect()
    } catch { check(false, "positions paced from the answer", "\(error)") }

    // A refused position is sent once more (same position, new id), then dropped if refused again.
    do {
        let r = FakeRadio.fresh28(); r.positionLimit = 1.0
        let s = try await connected(r) { await $0.setPacing(text: 0.05, position: 0.03, positionFallback: 0.1, positionRetry: 1.2) }
        try await squad(s)
        try await s.broadcastPosition(spot, channel: 1)
        try await s.broadcastPosition(spot, channel: 1)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        eq(r.rateLimited, 1, "one position refused")
        eq(r.positions.count, 2, "taken on the resend")
        let sent = r.positionPackets
        eq(sent.count, 3, "three hand-overs")
        if sent.count == 3 {
            eq(sent[1].payload, sent[2].payload, "same position resent")
            eq(sent[2].channel, 1, "same channel")
            check(sent[1].id != sent[2].id, "new id")
        }
        await s.disconnect()
        let r2 = FakeRadio.fresh28(); r2.positionLimit = 5
        let s2 = try await connected(r2) { await $0.setPacing(text: 0.05, position: 0.03, positionFallback: 0.1, positionRetry: 0.3) }
        try await squad(s2)
        try await s2.broadcastPosition(spot, channel: 1)
        try await s2.broadcastPosition(spot, channel: 1)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        eq(r2.rateLimited, 2, "refused twice")
        eq(r2.positionPackets.count, 3, "no third try")
        eq(r2.positions.count, 1, "dropped")
        await s2.disconnect()
    } catch { check(false, "position resend", "\(error)") }
}
