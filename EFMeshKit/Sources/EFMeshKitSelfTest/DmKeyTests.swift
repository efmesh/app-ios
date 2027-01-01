import Foundation
import EFMeshKit
import MeshtasticProtos

/// spec/PROTOCOL.md "The first direct message to a radio whose code we don't have" (W10-DMKEY): radios from 2.7.26 (and
/// the EF build) refuse a DM when they have no public key for the addressee (PKI_SEND_FAIL_PUBLIC_KEY). The app asks for
/// the addressee's NodeInfo first, waits for the code, then sends; a refusal gets one swap and one resend per bubble;
/// after that the bubble is "not delivered" with the swapped-codes words and Send again. Same as Android DmKeyTest.
func dmKeyTests() async {
    section("first DM to a radio whose code we don't have (W10-DMKEY)")
    let friend: UInt32 = 0x0BAD_BEEF
    let codes = "your radios haven't swapped codes yet. Wait a minute and send again, or use your squad chat"
    func radio(hasCode: Bool, radioHasCode: Bool? = nil) -> FakeRadio {
        let r = squadRadio()
        r.peers = [FakeRadio.Peer(num: friend, longName: "Sky", shortName: "SKY", position: nil, channel: 1, minutesAgo: 1, hasCode: hasCode)]
        if !(radioHasCode ?? hasCode) { r.noCodeFor = [friend] }
        return r
    }
    func connected(_ r: FakeRadio, keyWait: TimeInterval = 3) async throws -> RadioSession {
        let s = RadioSession(transport: r)
        await s.setPacing(text: 0.03, position: 0.05, textFallback: 0.1, textRetry: 0.05)
        await s.setKeyWait(keyWait)
        try await within(5, "connect") { try await s.connect() }
        return s
    }
    func shown(_ s: RadioSession, _ text: String) async -> ChatMessage? { await s.messages.first { $0.outgoing && $0.text == text } }
    func waitFor(_ s: RadioSession, _ text: String, _ d: Delivery, _ secs: Double = 5) async {
        let end = Date().addingTimeInterval(secs)
        while Date() < end, await shown(s, text)?.delivery != d { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    // Words and the table.
    eq(RadioSession.answered(direct: true, fromAddressee: false, error: .pkiSendFailPublicKey).1, codes, "39 has the swapped-codes words")
    eq(RadioSession.answered(direct: true, fromAddressee: false, error: .pkiSendFailPublicKey).0, .notDelivered, "39 on a DM: not delivered")
    eq(RadioSession.answered(direct: true, fromAddressee: true, error: .pkiUnknownPubkey).1, codes, "35 keeps its words")
    check(RadioSession.missingCode(.pkiSendFailPublicKey) && RadioSession.missingCode(.pkiFailed) && RadioSession.missingCode(.pkiUnknownPubkey),
          "34, 35 and 39 are a missing code")
    check(!RadioSession.missingCode(.noRoute), "no route is not")

    do {
        let r = radio(hasCode: false); let s = try await connected(r)
        check(!(await s.hasCode(friend)), "no code for the friend after the download")
        _ = try await s.sendDirect("first dm", to: friend)
        await waitFor(s, "first dm", .delivered)
        eq(await shown(s, "first dm")?.delivery, .delivered, "the first DM to a radio without its code is delivered")
        eq(r.nodeInfoRequests.count, 1, "one NodeInfo request")
        if let q = r.nodeInfoRequests.first, case .decoded(let d) = q.payloadVariant {
            eq(q.to, friend, "asked the friend"); eq(q.channel, 1, "on the DM's slot (the squad)")
            check(d.wantResponse && !q.wantAck, "want_response, no want_ack"); eq(q.hopLimit, RadioSession.hopLimit, "hop limit 3")
            eq((try? User(serializedBytes: d.payload))?.longName, "Meshtastic 3c4d", "our own User, so they get our code too")
        } else { check(false, "the request") }
        eq(r.textPackets.count, 1, "the text went once, after the request"); eq(r.refusedNoCode, 0, "never refused")
        check(await s.hasCode(friend), "their code is known now")
        await s.disconnect()
    } catch { check(false, "first dm", "\(error)") }

    do {
        let r = radio(hasCode: false); r.nodeInfoReplyDelay = 0.6; let s = try await connected(r)
        let t = Task { try await s.sendDirect("wait for it", to: friend) }
        await settle(0.3)
        eq(await shown(s, "wait for it")?.delivery, .sending, "while waiting for the code the bubble is sending…")
        eq(r.textPackets.count, 0, "no text yet")
        _ = try await t.value
        await waitFor(s, "wait for it", .delivered)
        eq(await shown(s, "wait for it")?.delivery, .delivered, "then delivered")
        await s.disconnect()
    } catch { check(false, "sending while waiting", "\(error)") }

    do {
        let r = radio(hasCode: false); r.nodeInfoReplyDelay = nil; let s = try await connected(r, keyWait: 0.3)
        _ = try await s.sendDirect("nobody home", to: friend)
        await waitFor(s, "nobody home", .notDelivered)
        let m = await shown(s, "nobody home")
        eq(m?.delivery, .notDelivered, "the code never came: not delivered")
        eq(m?.failure, codes, "with the swapped-codes words")
        await settle(0.5)
        eq(r.nodeInfoRequests.count, 1, "one request"); eq(r.refusedNoCode, 1, "one refused send, no second try")
        await s.disconnect()
    } catch { check(false, "no code ever", "\(error)") }

    do {
        // The node list has the friend's code but the radio lost it (or the list is stale): the radio refuses (39).
        let r = radio(hasCode: true, radioHasCode: false); let s = try await connected(r)
        check(await s.hasCode(friend), "the app thinks it has the code")
        let m = try await s.sendDirect("stale key", to: friend)
        await waitFor(s, "stale key", .delivered)
        eq(await shown(s, "stale key")?.delivery, .delivered, "refused once, swapped, sent once more: delivered")
        eq(r.refusedNoCode, 1, "one refusal"); eq(r.nodeInfoRequests.count, 1, "one request"); eq(r.sentTexts.count, 1, "one accepted send")
        eq(await s.messages.filter { $0.outgoing && $0.text == "stale key" }.count, 1, "one bubble")
        check(await shown(s, "stale key")?.packetID != m.packetID, "the resend has a new id")
        await s.disconnect()
    } catch { check(false, "stale key", "\(error)") }

    do {
        // PKI_UNKNOWN_PUBKEY: the addressee couldn't read it (it lacks our code). One swap (it gets our User), one resend.
        let r = radio(hasCode: true); r.nodeInfoReplyDelay = 0.4
        var failOnce = true
        r.failText = { _ in if failOnce { failOnce = false; return .pkiUnknownPubkey }; return nil }
        let s = try await connected(r)
        _ = try await s.sendDirect("who are you", to: friend)
        await settle(0.5)
        eq(r.textPackets.count, 1, "the resend waits for their answer")
        await waitFor(s, "who are you", .delivered)
        eq(await shown(s, "who are you")?.delivery, .delivered, "35 then a swap: delivered")
        eq(r.textPackets.count, 2, "two sends"); eq(r.nodeInfoRequests.count, 1, "one request")
        await s.disconnect()
    } catch { check(false, "35 swap", "\(error)") }

    do {
        let r = radio(hasCode: true); r.failText = { _ in .pkiUnknownPubkey }
        let s = try await connected(r)
        _ = try await s.sendDirect("still no", to: friend)
        await waitFor(s, "still no", .notDelivered)
        eq(await shown(s, "still no")?.failure, codes, "never more than one swap per bubble: not delivered, plain words")
        await settle(0.5)
        eq(r.textPackets.count, 2, "two sends"); eq(r.nodeInfoRequests.count, 1, "one request")
        await s.disconnect()
    } catch { check(false, "one swap per bubble", "\(error)") }

    do {
        let r = radio(hasCode: true); let s = try await connected(r)
        _ = try await s.sendDirect("known", to: friend)
        await waitFor(s, "known", .delivered)
        eq(await shown(s, "known")?.delivery, .delivered, "known code: delivered")
        eq(r.nodeInfoRequests.count, 0, "a radio with a known code is not asked")
        _ = try await s.sendText("squad hi", channel: 1); await settle(0.5)
        eq(r.nodeInfoRequests.count, 0, "broadcasts never ask")
        await s.disconnect()
    } catch { check(false, "known code", "\(error)") }

    do {
        let r = radio(hasCode: false); r.nodeInfoReplyDelay = nil; let s = try await connected(r, keyWait: 0.3)
        _ = try await s.sendDirect("one", to: friend)
        _ = try await s.sendDirect("two", to: friend)
        await waitFor(s, "two", .notDelivered)
        eq(r.nodeInfoRequests.count, 1, "one request per radio per minute")
        await s.disconnect()
    } catch { check(false, "request gap", "\(error)") }
}
