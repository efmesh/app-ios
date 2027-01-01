import Foundation
import MeshtasticProtos
import SwiftProtobuf

public enum ConnectionStatus: Sendable, Equatable {
    case idle
    case connecting
    case downloading
    case ready
    case reconnecting(attempt: Int)
    case disconnected(reason: String?)

    public var isReady: Bool { self == .ready }
}

public enum SessionEvent: Sendable {
    case connection(ConnectionStatus)
    case state(RadioState)
    case message(ChatMessage)
    case log(String)
}

public struct SessionError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ d: String) { description = d }
}

/// The radio refused (or never answered) an admin write. `description` is a whole plain sentence for the
/// setup screen, naming what wasn't saved; `sections` are those names.
public struct WriteRefused: Error, CustomStringConvertible, Sendable {
    public let sections: [String]
    public let description: String
}

/// One conversation with one radio over any transport: the config download into a RadioState,
/// texts with delivery state, admin writes (owner, channels, config) with the session passkey,
/// the phone's position, heartbeats and reconnects.
public actor RadioSession {
    public static let broadcast: UInt32 = 0xFFFF_FFFF

    public let transport: RadioTransport
    public private(set) var state = RadioState()
    public private(set) var messages: [ChatMessage] = []
    public private(set) var status: ConnectionStatus = .idle
    /// How the last connect or reconnect failed (nil after a good connect): "Why can't I talk?" (P2).
    public private(set) var lastLinkFailure: LinkFailure?
    /// When a working link last dropped (nil while connected).
    public private(set) var lostAt: Date?

    /// Reconnect by itself after the link drops (not after `disconnect()`).
    public var autoReconnect = true
    public var heartbeatInterval: TimeInterval = 30
    /// No FromRadio for this long while connected = dead link (reconnect).
    public var deadLinkAfter: TimeInterval = RadioSession.defaultDeadLinkAfter
    /// spec/PROTOCOL.md section 5: no word from the radio for 60 s = dead link, checked about every second (B12).
    public static let defaultDeadLinkAfter: TimeInterval = 60
    /// Tests: a shorter dead-link time.
    public func setLinkWatch(deadAfter: TimeInterval) { deadLinkAfter = deadAfter }

    /// Wait before reconnect `attempt` (1, 2, ...): 2 s doubling to 5 min, ±20 % jitter (Lead decision, as Android
    /// and the phone uplink). The loop starts again at 1 after every good connect.
    public static func reconnectDelay(attempt: Int) -> TimeInterval {
        let base = min(300, 2 * pow(2, Double(min(max(attempt, 1), 20) - 1)))
        return min(300, max(1, base * Double.random(in: 0.8...1.2)))
    }
    public var configTimeout: TimeInterval = 30
    /// How long the radio may take to answer an admin write (it acks each one, or refuses it with a Routing error).
    public var adminAckTimeout: TimeInterval = 8
    /// The firmware takes one text per 2 s from the phone (PhoneAPI TWO_SECONDS_MS) and refuses the rest; a little margin.
    /// spec/PROTOCOL.md "Phone API rate limits": the radio counts its limit from when it processes a packet (up to
    /// ~0.4 s after the hand-over, EF sim bug 4), so the next text goes this long after the radio's first answer for
    /// the previous one (its QueueStatus for that id, or a Routing reply from our own radio) ...
    public var textGap: TimeInterval = 2.2
    /// ... or this long after the previous hand-over when no answer comes ...
    public var textFallback: TimeInterval = 3.0
    /// ... and a text refused with RATE_LIMIT_EXCEEDED is sent once more this much later (new id, same bubble).
    public var textRetry: TimeInterval = 2.5
    /// ... and one position per 10 s (TEN_SECONDS_MS; phone fixes and channel shares share it: same port).
    public var positionGap: TimeInterval = 10.2
    public var positionFallback: TimeInterval = 11.0
    public var positionRetry: TimeInterval = 10.5
    /// A sent text with no answer from any radio this long after it left becomes "not delivered" ("no answer yet"; a
    /// squad or forest-chat text: "no radio nearby repeated this"), as Android (core RadioSession ackTimeoutMs). A later
    /// ack still turns it "delivered" / "heard by another radio".
    public var deliveryTimeout: TimeInterval = 120
    /// A DM to a radio whose code (public key) we don't have: ask for its NodeInfo first and wait this long for the code
    /// (spec/PROTOCOL.md "The first direct message to a radio whose code we don't have", as Android keyWaitMs). Radios
    /// refuse or drop a DM that isn't PKI-encrypted (2.7.15+ / 2.7.26+).
    public var keyWait: TimeInterval = 10
    /// At most one NodeInfo request per radio in this long; a DM inside it waits for the same answer.
    public var keyRequestGap: TimeInterval = 60
    /// Tests: the code swap's wait and request gap.
    public func setKeyWait(_ wait: TimeInterval, requestGap: TimeInterval? = nil) {
        keyWait = wait
        if let requestGap { keyRequestGap = requestGap }
    }
    /// Tests: the gaps after an answer; the fallbacks and retries default to the same values.
    public func setPacing(text: TimeInterval, position: TimeInterval, adminAckTimeout: TimeInterval? = nil, deliveryTimeout: TimeInterval? = nil,
                          textFallback: TimeInterval? = nil, textRetry: TimeInterval? = nil,
                          positionFallback: TimeInterval? = nil, positionRetry: TimeInterval? = nil) {
        textGap = text; positionGap = position
        self.textFallback = textFallback ?? text; self.textRetry = textRetry ?? text
        self.positionFallback = positionFallback ?? position; self.positionRetry = positionRetry ?? position
        if let adminAckTimeout { self.adminAckTimeout = adminAckTimeout }
        if let deliveryTimeout { self.deliveryTimeout = deliveryTimeout }
    }
    public func setConfigTimeout(_ t: TimeInterval) { configTimeout = t }
    /// Most messages kept (oldest dropped first): a festival week of busy chats must not grow without bound.
    public static let maxMessages = 2000

    private var subscribers: [UUID: AsyncStream<SessionEvent>.Continuation] = [:]
    private var pump: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    /// The download stage waiting for its config_complete_id. `gen` is the connection attempt it belongs to: the
    /// nonces are always 69420/69421, so a stale timer or answer from an earlier attempt must not end a later one.
    private var configWait: (nonce: UInt32, gen: Int, k: CheckedContinuation<Void, Error>)?
    private var configTimer: Task<Void, Never>?
    /// The owner as our own radio sent it in the config download (or answered our get_owner_request). Renames
    /// start from this, never from a packet: a stranger's User must never reach our radio (is_licensed!).
    private var radioOwner: User?
    private var adminWaits: [UInt32: CheckedContinuation<AdminMessage, Error>] = [:]
    /// Admin writes waiting for the radio's answer, and the answers that came (NONE = taken).
    private var trackedWrites: Set<UInt32> = []
    private var writeAnswers: [UInt32: Routing.Error] = [:]
    /// The next free send slot per kind (reserved in call order, so actor re-entry can't reorder or bunch them).
    /// Sends of one kind run one after another in call order (each waits for the one before it).
    private var paceTails: [Pace: Task<Void, Never>] = [:]
    /// The last packet of each kind handed over, and when.
    private var lastHanded: [Pace: (id: UInt32, at: Date)] = [:]
    /// Packets handed over and waiting for the radio's first answer naming them; the time it came.
    private var paceWaiting: Set<UInt32> = []
    private var paceAnswered: [UInt32: Date] = [:]
    /// Ids of texts that already are the one resend: refused again = not sent (a DM: not delivered), never a third try.
    private var resentTexts: Set<UInt32> = []
    /// Ids of DM bubbles that already had their one code swap (NodeInfo request + wait): refused again = not delivered.
    private var keySwapped: Set<UInt32> = []
    /// When we last asked each radio for its NodeInfo, and when each radio's NodeInfo last came over the air.
    private var keyAskedAt: [UInt32: Date] = [:]
    private var nodeInfoAt: [UInt32: Date] = [:]
    /// Positions handed over, for the one resend after RATE_LIMIT_EXCEEDED (newest few only).
    private var sentPositions: [UInt32: (to: UInt32, channel: UInt32, q: Position, resend: Bool, fixGen: Int?)] = [:]
    /// Bumped by every phone fix handed over: an older one is never resent.
    private var phoneFixGen = 0
    /// The newest phone fix waiting for its slot (a newer one replaces it: only the newest matters).
    private var pendingPhoneFix: RadioPosition?
    private var passkey = Data()
    private var passkeyAt = Date.distantPast
    private var userClosed = false
    private var heartbeatNonce: UInt32 = 1
    private var lastFromRadio = Date()
    private var generation = 0

    public init(transport: RadioTransport) {
        self.transport = transport
    }

    // MARK: events

    /// A new stream of everything that happens from now on (starts with the current status and state).
    public func events() -> AsyncStream<SessionEvent> {
        let (s, k) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .bufferingNewest(500))
        let id = UUID()
        subscribers[id] = k
        k.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        k.yield(.connection(status))
        if state.configComplete { k.yield(.state(state)) }
        return s
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    /// MQTT client proxy messages the radio hands the phone to publish (FromRadio.mqttClientProxyMessage). Nothing is
    /// published here: PhoneUplink decides. A slow reader loses the oldest.
    private var proxySubscribers: [UUID: AsyncStream<MqttClientProxyMessage>.Continuation] = [:]
    public func proxyFromRadio() -> AsyncStream<MqttClientProxyMessage> {
        let (s, k) = AsyncStream<MqttClientProxyMessage>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let id = UUID()
        proxySubscribers[id] = k
        k.onTermination = { [weak self] _ in Task { await self?.unsubscribeProxy(id) } }
        return s
    }
    private func unsubscribeProxy(_ id: UUID) { proxySubscribers[id] = nil }

    /// A broker message for the radio (ToRadio.mqttClientProxyMessage). The radio drops proxy messages before its
    /// config_complete (PhoneAPI), so this sends only while ready; false otherwise.
    public func sendProxyToRadio(_ m: MqttClientProxyMessage) async -> Bool {
        guard status == .ready else { return false }
        do { try await sendToRadio { $0.mqttClientProxyMessage = m }; return true } catch { return false }
    }
    private func emit(_ e: SessionEvent) { for k in subscribers.values { k.yield(e) } }
    private func setStatus(_ s: ConnectionStatus) { status = s; emit(.connection(s)) }

    // MARK: connect

    /// Connect and download the radio's config. Throws if the radio can't be reached or doesn't
    /// finish sending its config in time.
    public func connect() async throws {
        userClosed = false
        reconnectTask?.cancel(); reconnectTask = nil
        setStatus(.connecting)
        do {
            try await openAndDownload(firstConnect: true)
        } catch {
            lastLinkFailure = LinkFailure.classify(error)
            setStatus(.disconnected(reason: "\(error)"))
            throw error
        }
    }

    private func openAndDownload(firstConnect: Bool = false) async throws {
        generation += 1
        let gen = generation
        pump?.cancel()
        configTimer?.cancel(); configTimer = nil
        // The person's own tap waits a bounded time; background reconnects may wait for the radio as long as it takes.
        let stream = try await transport.open(firstConnect: firstConnect)
        pump = Task { [weak self] in
            for await e in stream {
                guard let self else { return }
                await self.handle(e, generation: gen)
            }
        }
        setStatus(.downloading)
        try await downloadConfig()
        try? await refreshPasskey()
        startHeartbeat()
        lastLinkFailure = nil
        lostAt = nil
        setStatus(.ready)
    }

    /// Hang up for good (no reconnect).
    public func disconnect() async {
        userClosed = true
        reconnectTask?.cancel(); reconnectTask = nil
        heartbeat?.cancel(); heartbeat = nil
        if status != .idle, case .disconnected = status {} else {
            try? await sendToRadio { $0.disconnect = true }
        }
        await transport.close()
        pump?.cancel(); pump = nil
        failWaiters("disconnected")
        setStatus(.disconnected(reason: nil))
    }

    /// The firmware's two download stages (spec/PROTOCOL.md section 2): 69420 = config only
    /// (my info, metadata, channels, config, module config), 69421 = the node database.
    public static let configOnlyNonce: UInt32 = 69420
    public static let nodesOnlyNonce: UInt32 = 69421

    private func downloadConfig() async throws {
        let roster = state.roster
        state = RadioState()
        state.roster = roster
        radioOwner = nil
        try await heartbeatNow()
        try await stage(Self.configOnlyNonce)
        try await heartbeatNow()
        try await stage(Self.nodesOnlyNonce)
        state.configComplete = true
        state.followSquad()
        emit(.state(state))
        if renamePending { try await announceRename() }
    }

    public static let hopLimit: UInt32 = 3

    /// The app put a set_owner inside a settings save: announce the name after the restart.
    public func markRenamed() { renamePending = true }

    /// The squad roster saved by the app last time (before connecting).
    public func seedRoster(_ r: SquadRoster) { var r = r; r.prune(); state.roster = r }

    private func announceRenameIfStillPending() async {
        guard renamePending, status == .ready else { return }
        try? await announceRename()
    }
    /// A rename waits for the restart it causes; then ONE nonce-1 heartbeat makes the radio broadcast its
    /// new NodeInfo (else others see the old name for up to 30 min). Never sent otherwise: it goes on air.
    private var renamePending = false

    /// The firmware drops a nonce-1 request within 60 s of its last NodeInfo, so ONE retry follows after
    /// this many seconds if we're still connected (Lead's rule, 2026-12-26). Then never again.
    public private(set) var renameRetryAfter: Double = 65
    public func setRenameRetryAfter(_ s: Double) { renameRetryAfter = s }
    private var renameAnnounceID = 0

    private func announceRename() async throws {
        renamePending = false
        try await sendNonceOne()
        renameAnnounceID += 1
        let id = renameAnnounceID
        let delay = renameRetryAfter
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            await self?.retryRenameAnnounce(id)
        }
    }

    private func retryRenameAnnounce(_ id: Int) async {
        guard id == renameAnnounceID, status == .ready, !renamePending else { return }
        try? await sendNonceOne()
    }

    private func sendNonceOne() async throws {
        var h = Heartbeat()
        h.nonce = 1
        try await sendToRadio { $0.heartbeat = h }
        emit(.log("asked the radio to announce its new name"))
    }

    private func stage(_ nonce: UInt32) async throws {
        let timeout = configTimeout
        let gen = generation
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            if let old = configWait { configWait = nil; old.k.resume(throwing: SessionError("superseded")) }
            configWait = (nonce, gen, k)
            configTimer?.cancel()
            configTimer = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                if Task.isCancelled { return }
                self.finishConfigWait(nonce, gen: gen, error: SessionError("The radio didn't finish sending its settings."))
            }
            Task {
                do { try await self.sendToRadio { $0.wantConfigID = nonce } }
                catch { self.finishConfigWait(nonce, gen: gen, error: error) }
            }
        }
    }

    /// Heartbeat with a fresh nonce (never 1, never the same twice in a row: BLE drops a repeated write).
    /// Send one heartbeat now (tests; the session sends them by itself every 30 s).
    public func sendHeartbeat() async { try? await heartbeatNow() }

    private func heartbeatNow() async throws {
        heartbeatNonce = heartbeatNonce >= 0x7fff_0000 ? 2 : heartbeatNonce + 1
        var h = Heartbeat()
        h.nonce = heartbeatNonce
        try await sendToRadio { $0.heartbeat = h }
    }

    private func finishConfigWait(_ nonce: UInt32, gen: Int, error: Error?) {
        guard let w = configWait, w.nonce == nonce, w.gen == gen else { return }
        configWait = nil
        configTimer?.cancel(); configTimer = nil
        if let error { w.k.resume(throwing: error) } else { w.k.resume() }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        let every = heartbeatInterval
        lastFromRadio = Date()
        // One tick a second: the dead-link check every tick (B12), a heartbeat every `every` seconds.
        heartbeat = Task { [weak self] in
            var sinceBeat: TimeInterval = 0
            while !Task.isCancelled {
                let tick = min(1.0, every)
                try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
                if Task.isCancelled { return }
                guard let self else { return }
                if await self.linkLooksDead() {
                    await self.emitLog("no word from the radio for a while: reconnecting")
                    await self.transport.close()
                    return
                }
                sinceBeat += tick
                if sinceBeat >= every { sinceBeat = 0; try? await self.heartbeatNow() }
            }
        }
    }

    private func linkLooksDead() -> Bool { Date().timeIntervalSince(lastFromRadio) > deadLinkAfter }
    private func emitLog(_ t: String) { emit(.log(t)) }

    // MARK: incoming

    private func handle(_ e: TransportEvent, generation gen: Int) {
        guard gen == generation else { return }
        switch e {
        case .log(let t): emit(.log(t))
        case .closed(let reason): linkLost(reason)
        case .fromRadio(let bytes):
            guard let m = try? FromRadio(serializedBytes: bytes) else { emit(.log("undecodable FromRadio (\(bytes.count) bytes)")); return }
            handle(m)
        }
    }

    private func handle(_ m: FromRadio) {
        state.lastActivity = Date()
        lastFromRadio = Date()
        switch m.payloadVariant {
        case .myInfo(let v): state.myInfo = v
        case .metadata(let v): state.metadata = v
        case .nodeInfo(let v):
            state.nodes[v.num] = v; state.rosterFromNodeDB(v)
            if v.num == state.myNodeNum, v.hasUser { radioOwner = v.user }
        case .channel(let v): if !state.put(channel: v) { emit(.log("ignored a channel with slot \(v.index)")) }
        case .config(let v): state.apply(config: v)
        case .moduleConfig(let v): state.apply(moduleConfig: v)
        case .configCompleteID(let n):
            finishConfigWait(n, gen: generation, error: nil)
            return
        case .packet(let p): handle(packet: p)
        case .queueStatus(let q):
            answered(q.meshPacketID) // sent once PhoneAPI processed it, taken or refused
            if q.meshPacketID != 0, q.res != 0 { markFailed(q.meshPacketID, nobodyRepeated: false, failure: "the radio's send queue is full") }
            else if q.meshPacketID != 0 { markDelivery(q.meshPacketID, .sent) } // the radio took it: "sending…" becomes "sent"
        case .rebooted:
            emit(.log("radio restarted"))
            // Session state is gone on the radio: download again on a fresh link.
            if state.configComplete && configWait == nil { Task { await self.transport.close() } }
        case .logRecord(let r): emit(.log(r.message))
        case .mqttClientProxyMessage(let q): for k in proxySubscribers.values { k.yield(q) }
        default: break
        }
        if state.configComplete { emit(.state(state)) }
    }

    private func handle(packet raw: MeshPacket) {
        let p = transport.timesArePlayback ? raw : Self.stampedNow(raw)
        guard case .decoded(let d) = p.payloadVariant else { return }
        let from = p.from
        let now = Date()
        state.touchNode(from, channel: p.channel, at: now)
        if p.hasRxTime, p.rxTime > (state.nodes[from]?.lastHeard ?? 0) { state.nodes[from]?.lastHeard = p.rxTime }
        let heardAt = p.hasRxTime && p.rxTime > 0 ? min(now, Date(timeIntervalSince1970: TimeInterval(p.rxTime))) : now
        state.rosterHeard(p, decoded: d, at: heardAt)
        switch d.portnum {
        case .textMessageApp:
            guard from != state.myNodeNum else { return }
            let text = String(decoding: d.payload, as: UTF8.self)
            let msg = ChatMessage(packetID: p.id, from: from, to: p.to, channel: p.channel, text: text,
                                  date: p.hasRxTime && p.rxTime > 0 ? Date(timeIntervalSince1970: TimeInterval(p.rxTime)) : Date(),
                                  outgoing: false, delivery: .delivered)
            // Packet id 0 isn't a real id (some senders leave it unset): never merge two of those.
            if p.id == 0 || !messages.contains(where: { $0.id == msg.id }) {
                append(msg)
                emit(.message(msg))
            }
        case .routingApp:
            guard let r = try? Routing(serializedBytes: d.payload), d.requestID != 0 else { return }
            let err: Routing.Error
            if case .errorReason(let e) = r.variant { err = e } else { err = .none }
            if trackedWrites.contains(d.requestID) { writeAnswers[d.requestID] = err }
            let own = from == 0 || from == state.myNodeNum
            if own { answered(d.requestID) }
            if own, err == .rateLimitExceeded, let pos = sentPositions.removeValue(forKey: d.requestID) {
                resendPosition(pos)
                return
            }
            if let i = messages.firstIndex(where: { $0.outgoing && $0.packetID == d.requestID }) {
                let m = messages[i]
                // Refused by our own radio's phone limit: nothing went on air, so one resend can't duplicate it.
                if own, err == .rateLimitExceeded, resendText(at: i) { return }
                // Only our own radio (it heard a repeat, or gave up) or, for a DM, the addressee may answer for a text:
                // packet ids are visible on the air, so anyone else's Routing reply could fake "delivered" (B16).
                guard own || (m.isDirect && from == m.to) else { return }
                // A DM refused for a missing code: swap codes (NodeInfo request) and send once more, once per bubble.
                if m.isDirect, Self.missingCode(err), resendAfterKeySwap(at: i) { return }
                // Broadcast: our radio heard another radio repeat it ("heard by another radio"), or gave up hearing none
                // ("no radio nearby repeated this"). Direct: only the addressee's ack counts.
                let (state, why) = Self.answered(direct: m.isDirect, fromAddressee: m.isDirect && from == m.to, error: err)
                markDelivery(d.requestID, state, failure: why)
            }
        case .positionApp:
            if var pos = try? Position(serializedBytes: d.payload), pos.hasLatitudeI {
                // A position without its own time gets the time it arrived, so its age is known (busy levels, spec/BUSY.md).
                if pos.time == 0, p.hasRxTime { pos.time = p.rxTime }
                state.nodes[from]?.position = pos
            }
        case .nodeinfoApp:
            // Our own name comes from our radio's config download, never from a packet over the air.
            guard from != state.myNodeNum else { return }
            if let u = try? User(serializedBytes: d.payload) { state.nodes[from]?.user = u }
            if from != 0 { nodeInfoAt[from] = Date() }
        case .telemetryApp:
            if let t = try? Telemetry(serializedBytes: d.payload), case .deviceMetrics(let dm) = t.variant {
                state.nodes[from]?.deviceMetrics = dm
            }
        case .adminApp:
            // Only our own radio's answer to a request we're waiting for (CODE-REVIEW-IOS H1). The radio hands the
            // phone every broadcast it hears, and anyone with a shared channel key (forest-chat and the default key
            // are public) can broadcast an AdminMessage: it must never change our passkey, squad key, config or name.
            guard from == 0 || from == state.myNodeNum, d.requestID != 0,
                  let k = adminWaits.removeValue(forKey: d.requestID) else {
                emit(.log("ignored an admin message that wasn't our radio's answer"))
                return
            }
            guard let a = try? AdminMessage(serializedBytes: d.payload) else {
                k.resume(throwing: SessionError("The radio's answer couldn't be read.")); return
            }
            if !a.sessionPasskey.isEmpty { passkey = a.sessionPasskey; passkeyAt = Date() }
            switch a.payloadVariant {
            case .getOwnerResponse(let u):
                radioOwner = u
                if let me = state.myNodeNum { state.nodes[me]?.user = u }
            case .getChannelResponse(let c): state.put(channel: c)
            case .getConfigResponse(let c): state.apply(config: c)
            case .getModuleConfigResponse(let c): state.apply(moduleConfig: c)
            case .getDeviceMetadataResponse(let md): state.metadata = md
            default: break
            }
            k.resume(returning: a)
        default: break
        }
    }

    static func words(for e: Routing.Error) -> String {
        switch e {
        case .maxRetransmit, .timeout: return "no radio answered"
        case .noResponse: return "no answer"
        case .noRoute, .gotNak: return "no way to reach them right now"
        case .dutyCycleLimit: return "the radio has used its sending time; try again in a bit"
        case .tooLarge: return "the message is too long"
        case .rateLimitExceeded: return "the radio was busy; send it again"
        // TROUBLESHOOT-AUDIT P7 (G10): direct message before the two radios swapped keys.
        // W10-DMKEY: pkiSendFailPublicKey is our own radio refusing to send without their key (2.7.26+, EF 2.8).
        case .pkiUnknownPubkey, .pkiFailed, .pkiSendFailPublicKey: return "your radios haven't swapped codes yet. Wait a minute and send again, or use your squad chat"
        default: return "the radio couldn't send it"
        }
    }

    /// A DM refused because one of the two radios lacks the other's code (public key).
    public static func missingCode(_ e: Routing.Error) -> Bool { e == .pkiSendFailPublicKey || e == .pkiUnknownPubkey || e == .pkiFailed }

    /// The radio gave up waiting: on a broadcast that only means nobody repeated it.
    public static func gaveUp(_ e: Routing.Error) -> Bool { e == .maxRetransmit || e == .timeout }

    /// What a text's bubble becomes when the radio answers for it with `error` (spec/PROTOCOL.md "Delivery states"; the
    /// same table as Android). `fromAddressee`: the answer came from a DM's addressee, not our own radio.
    public static func answered(direct: Bool, fromAddressee: Bool, error e: Routing.Error) -> (Delivery, String?) {
        if e == .none { return (!direct ? .heard : fromAddressee ? .delivered : .sent, nil) }
        return failed(direct: direct, nobodyRepeated: gaveUp(e), failure: words(for: e))
    }

    /// A text that didn't get through: a DM is "not delivered"; a broadcast nobody repeated is quiet, one the radio
    /// refused is "not sent".
    public static func failed(direct: Bool, nobodyRepeated: Bool, failure: String?) -> (Delivery, String?) {
        if direct { return (.notDelivered, failure) }
        return nobodyRepeated ? (.notRepeated, nil) : (.notSent, failure)
    }

    private func markFailed(_ packetID: UInt32, nobodyRepeated: Bool, failure: String?) {
        guard let m = messages.first(where: { $0.outgoing && $0.packetID == packetID }) else { return }
        let (d, why) = Self.failed(direct: m.isDirect, nobodyRepeated: nobodyRepeated, failure: failure)
        markDelivery(packetID, d, failure: why)
    }

    private func markDelivery(_ packetID: UInt32, _ d: Delivery, failure: String? = nil) {
        guard let i = messages.firstIndex(where: { $0.outgoing && $0.packetID == packetID }) else { return }
        // Never go backwards (a late "sent" after "delivered").
        let rank: [Delivery: Int] = [.sending: 0, .sent: 1, .notDelivered: 2, .notRepeated: 2, .notSent: 2, .delivered: 3, .heard: 3]
        if rank[d]! < rank[messages[i].delivery]! { return }
        messages[i].delivery = d
        messages[i].failure = failure
        emit(.message(messages[i]))
    }

    /// A live packet dated by the phone's clock (PARITY-REVIEW B17, B32): rx_time and a position's time become "now",
    /// so a radio with a wrong clock can't reorder the chat, expire a meeting point or make a spot look fresh or old.
    static func stampedNow(_ p: MeshPacket, now: Date = Date()) -> MeshPacket {
        var q = p
        let t = UInt32(now.timeIntervalSince1970)
        q.rxTime = t
        if case .decoded(var d) = q.payloadVariant, d.portnum == .positionApp, var pos = try? Position(serializedBytes: d.payload) {
            pos.time = t
            if let b = try? pos.serializedData() { d.payload = b; q.decoded = d }
        }
        return q
    }

    private func linkLost(_ reason: String?) {
        heartbeat?.cancel(); heartbeat = nil
        if status == .ready { lostAt = Date() }
        if let reason, !userClosed { let k = LinkFailure.classify(reason: reason); if k != .other { lastLinkFailure = k } }
        failWaiters(reason ?? "the radio disconnected")
        if userClosed { return }
        setStatus(.disconnected(reason: reason))
        configTimer?.cancel(); configTimer = nil
        guard autoReconnect, reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in await self?.reconnectLoop() }
    }

    /// Keep trying to reach the radio in the background (after a failed first connect).
    public func startReconnecting() {
        guard autoReconnect, !userClosed, reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in await self?.reconnectLoop() }
    }

    private func reconnectLoop() async {
        var attempt = 0
        while !Task.isCancelled && !userClosed {
            attempt += 1
            setStatus(.reconnecting(attempt: attempt))
            let delay = Self.reconnectDelay(attempt: attempt)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            if Task.isCancelled || userClosed { break }
            do {
                try await openAndDownload()
                reconnectTask = nil
                return
            } catch {
                lastLinkFailure = LinkFailure.classify(error)
                emit(.log("reconnect \(attempt) failed: \(error)"))
            }
        }
        reconnectTask = nil
    }

    private func failWaiters(_ reason: String) {
        configTimer?.cancel(); configTimer = nil
        if let w = configWait { configWait = nil; w.k.resume(throwing: SessionError(reason)) }
        let a = adminWaits; adminWaits = [:]
        a.values.forEach { $0.resume(throwing: SessionError(reason)) }
    }

    // MARK: outgoing

    private func sendToRadio(_ fill: (inout ToRadio) -> Void) async throws {
        var t = ToRadio()
        fill(&t)
        // PROTOCOL.md addendum: every MeshPacket we send carries hop_limit 3 (0 = sent 0-hop, nobody relays).
        if case .packet(var p) = t.payloadVariant, p.hopLimit == 0 { p.hopLimit = Self.hopLimit; t.packet = p }
        try await transport.send(try t.serializedData())
    }

    private func requireMe() throws -> UInt32 {
        guard state.configComplete, let me = state.myNodeNum else { throw SessionError("Not connected to a radio.") }
        return me
    }

    /// Why a direct message didn't go: there is no squad channel to carry it (B2). Android's words.
    public static let noSquadForDM = "Direct messages go through your squad's chat. Start or join a squad first."

    /// A direct message to one radio, on the squad's slot (`RadioState.dmChannel`); no squad, no DM.
    @discardableResult
    public func sendDirect(_ text: String, to: UInt32) async throws -> ChatMessage {
        _ = try requireMe()
        guard let ch = state.dmChannel else { throw SessionError(Self.noSquadForDM) }
        return try await sendText(text, channel: ch, to: to)
    }

    /// Send a text to a channel (to = broadcast) or one radio. Returns the message as stored. A message to one radio
    /// goes only on the squad's slot (never slot 0 and its public key): see `sendDirect`.
    @discardableResult
    public func sendText(_ text: String, channel: UInt32, to: UInt32 = RadioSession.broadcast) async throws -> ChatMessage {
        let me = try requireMe()
        if to != Self.broadcast {
            guard let dm = state.dmChannel else { throw SessionError(Self.noSquadForDM) }
            guard channel == dm else { throw SessionError("Direct messages go only on your squad's slot.") }
        }
        guard TextLimits.bytes(text) <= TextLimits.messageBytes else { throw SessionError("That message is too long.") }
        guard !text.isEmpty else { throw SessionError("Nothing to send.") }
        var p = MeshPacket()
        p.id = randomPacketID()
        p.to = to
        p.channel = channel
        p.wantAck = true
        var d = DataMessage()
        d.portnum = .textMessageApp
        d.payload = Data(text.utf8)
        p.decoded = d
        let msg = ChatMessage(packetID: p.id, from: me, to: to, channel: channel, text: text, date: Date(), outgoing: true, delivery: .sending)
        append(msg)
        emit(.message(msg))
        // A DM to a radio whose code we don't have: ask for it first (still "sending…"), then send either way.
        if to != Self.broadcast, !hasCode(to) {
            keySwapped.insert(p.id)
            if keySwapped.count > 64, let any = keySwapped.first(where: { $0 != p.id }) { keySwapped.remove(any) }
            do { _ = try await swapCodes(to, channel: channel) } catch {
                markFailed(p.id, nobodyRepeated: false, failure: "not connected to your radio")
                throw error
            }
        }
        // Shown at once as "sending…"; handed to the radio in its slot (two quick Sends both go out, in order). It stays
        // "sending…" until the radio takes it (its QueueStatus or Routing answer naming the id), then "sent".
        do {
            let packet = p
            _ = try await paced(.text, id: p.id) { try await self.sendPacket(packet) }
            handedOver(p.id)
        } catch {
            markFailed(p.id, nobodyRepeated: false, failure: "not connected to your radio")
            throw error
        }
        return messages.first(where: { $0.packetID == p.id }) ?? msg
    }

    private func sendPacket(_ p: MeshPacket) async throws { try await sendToRadio { $0.packet = p } }

    /// We have `num`'s code: a 32-byte public key in the node list.
    public func hasCode(_ num: UInt32) -> Bool { state.nodes[num]?.user.publicKey.count == 32 }

    /// Ask `to` for its NodeInfo on `channel` (our own User as payload, so it gets our code too) unless we asked it within
    /// `keyRequestGap`, then wait up to `keyWait` for its code; `fresh`: for its answer to that request (it got our
    /// code), even when we have its code already. True = it came.
    private func swapCodes(_ to: UInt32, channel: UInt32, fresh: Bool = false) async throws -> Bool {
        let now = Date()
        var askedAt = now
        if let last = keyAskedAt[to], now.timeIntervalSince(last) < keyRequestGap { askedAt = last } else {
            keyAskedAt[to] = now
            var me = radioOwner ?? state.myNodeNum.flatMap { state.nodes[$0]?.user } ?? User()
            if me.id.isEmpty, let n = state.myNodeNum { me.id = String(format: "!%08x", n) }
            var p = MeshPacket()
            p.id = randomPacketID(); p.to = to; p.channel = channel; p.wantAck = false
            var d = DataMessage(); d.portnum = .nodeinfoApp; d.wantResponse = true; d.payload = (try? me.serializedData()) ?? Data()
            p.decoded = d
            emit(.log(String(format: "asking !%08x for its code before a direct message", to)))
            try await sendPacket(p)
        }
        let deadline = Date().addingTimeInterval(keyWait)
        while Date() < deadline {
            if hasCode(to), !fresh || (nodeInfoAt[to].map { $0 >= askedAt } ?? false) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }

    /// DM messages[i] was refused for a missing code: if its bubble hasn't had its swap yet, swap codes and send the same
    /// text once more under a new id the bubble takes over. False = it already had its swap (not delivered).
    private func resendAfterKeySwap(at i: Int) -> Bool {
        let m = messages[i]
        if keySwapped.contains(m.packetID) { return false }
        let id = randomPacketID()
        keySwapped.insert(id)
        if keySwapped.count > 64, let any = keySwapped.first(where: { $0 != id }) { keySwapped.remove(any) }
        if resentTexts.remove(m.packetID) != nil { resentTexts.insert(id) } // the rate-limit resend stays used
        messages[i].packetID = id
        messages[i].delivery = .sending
        messages[i].failure = nil
        emit(.message(messages[i]))
        emit(.log("a direct message needs the radios to swap codes first; asking, then sending it once more"))
        var p = MeshPacket()
        p.id = id; p.to = m.to; p.channel = m.channel; p.wantAck = true
        var d = DataMessage(); d.portnum = .textMessageApp; d.payload = Data(m.text.utf8); p.decoded = d
        let packet = p
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.swapCodes(m.to, channel: m.channel, fresh: true)
                _ = try await self.paced(.text, id: id) { try await self.sendPacket(packet) }
                await self.handedOver(id)
            } catch { await self.markFailed(id, nobodyRepeated: false, failure: "not connected to your radio") }
        }
        return true
    }

    /// Text `id` went to the radio: with no QueueStatus or Routing answer within the pacing fallback (`textFallback`; old
    /// firmware may send no QueueStatus) it shows "sent" anyway (markDelivery never goes backwards); then the ack watch.
    private func handedOver(_ id: UInt32) {
        let wait = textFallback
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            await self?.markDelivery(id, .sent)
        }
        watchAck(id)
    }

    private func watchAck(_ id: UInt32) {
        let wait = deliveryTimeout
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            await self?.noAnswer(id)
        }
    }

    /// Our radio refused messages[i] with RATE_LIMIT_EXCEEDED: send the same text once more after `textRetry`
    /// (through the pace, so it keeps its slot) under a new packet id the bubble takes over. False = this already was
    /// the resend.
    private func resendText(at i: Int) -> Bool {
        let m = messages[i]
        if resentTexts.remove(m.packetID) != nil { return false }
        let id = randomPacketID()
        resentTexts.insert(id)
        if resentTexts.count > 64, let any = resentTexts.first { resentTexts.remove(any) }
        if keySwapped.remove(m.packetID) != nil { keySwapped.insert(id) } // the code swap stays used
        messages[i].packetID = id
        messages[i].delivery = .sending
        messages[i].failure = nil
        emit(.message(messages[i]))
        emit(.log("the radio refused a text (too soon after the last); sending it once more"))
        var p = MeshPacket()
        p.id = id; p.to = m.to; p.channel = m.channel; p.wantAck = true
        var d = DataMessage(); d.portnum = .textMessageApp; d.payload = Data(m.text.utf8); p.decoded = d
        let wait = textRetry, packet = p
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            guard let self else { return }
            do { _ = try await self.paced(.text, id: id) { try await self.sendPacket(packet) }; await self.handedOver(id) }
            catch { await self.markFailed(id, nobodyRepeated: false, failure: "not connected to your radio") }
        }
        return true
    }

    /// Still "sent" (or "sending…") when the delivery timeout passes: nobody answered.
    private func noAnswer(_ id: UInt32) {
        guard let m = messages.first(where: { $0.outgoing && $0.packetID == id }), m.delivery == .sent || m.delivery == .sending else { return }
        // A DM: "not delivered" ("no answer yet"). A broadcast: nobody repeated it.
        markFailed(id, nobodyRepeated: true, failure: "no answer yet")
    }

    private func append(_ m: ChatMessage) {
        messages.append(m)
        if messages.count > Self.maxMessages { messages.removeFirst(messages.count - Self.maxMessages) }
    }

    /// Messages in a conversation: a channel's broadcast chat, or the direct chat with one radio.
    public func conversation(channel: UInt32) -> [ChatMessage] { messages.filter { !$0.isDirect && $0.channel == channel } }
    public func conversation(with node: UInt32) -> [ChatMessage] {
        messages.filter { $0.isDirect && ($0.from == node || $0.to == node) }
    }

    private enum Pace { case text, position }

    /// Hand over one packet of a kind in call order: `gap` after the radio's first answer for the previous one of that
    /// kind, or `fallback` after its hand-over if none came. `skip` (checked once the slot comes) drops it; false then.
    private func paced(_ k: Pace, id: UInt32, skip: @escaping @Sendable () async -> Bool = { false },
                       _ send: @escaping @Sendable () async throws -> Void) async throws -> Bool {
        let prev = paceTails[k]
        let mine = Task { () -> Result<Bool, Error> in
            await prev?.value
            do { return .success(try await self.slot(k, id: id, skip: skip, send)) } catch { return .failure(error) }
        }
        paceTails[k] = Task { _ = await mine.value }
        return try await mine.value.get()
    }

    private func slot(_ k: Pace, id: UInt32, skip: @Sendable () async -> Bool, _ send: @Sendable () async throws -> Void) async throws -> Bool {
        let (gap, fallback) = k == .text ? (textGap, textFallback) : (positionGap, positionFallback)
        if let last = lastHanded[k] {
            let deadline = last.at.addingTimeInterval(fallback)
            while Date() < deadline, paceAnswered[last.id] == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
            let target = paceAnswered[last.id].map { $0.addingTimeInterval(gap) } ?? deadline
            paceAnswered[last.id] = nil; paceWaiting.remove(last.id)
            let wait = target.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
        if await skip() { return false }
        paceWaiting.insert(id) // before the send: the answer can beat its return
        do { try await send() } catch { paceWaiting.remove(id); throw error }
        lastHanded[k] = (id, Date())
        return true
    }

    /// The radio answered for a packet we handed over (it has processed it): the pacing clock starts here.
    private func answered(_ id: UInt32) {
        guard id != 0, paceWaiting.remove(id) != nil else { return }
        paceAnswered[id] = Date()
    }

    // MARK: admin

    private func adminPacket(_ a: AdminMessage, me: UInt32, wantResponse: Bool = true) -> MeshPacket {
        var a = a
        if !passkey.isEmpty { a.sessionPasskey = passkey }
        var p = MeshPacket()
        p.id = randomPacketID()
        p.to = me
        p.from = me
        p.wantAck = true
        var d = DataMessage()
        d.portnum = .adminApp
        d.payload = (try? a.serializedData()) ?? Data()
        // Requests want their response. Writes only want the ack (want_ack): the radio answers each one with a
        // Routing packet, NONE when taken, an error when refused (as Android sends them).
        d.wantResponse = wantResponse
        p.decoded = d
        return p
    }

    /// Send one admin write that the radio must answer; returns its packet id (see `answers`).
    private func trackedWrite(_ a: AdminMessage) async throws -> UInt32 {
        let me = try requireMe()
        let p = adminPacket(a, me: me, wantResponse: false)
        trackedWrites.insert(p.id)
        do { try await sendToRadio { $0.packet = p } }
        catch { trackedWrites.remove(p.id); throw error }
        return p.id
    }

    /// The radio's answer to each tracked write, waiting at most `adminAckTimeout` in all; nil = no answer.
    private func answers(_ ids: [UInt32]) async -> [Routing.Error?] {
        let end = Date().addingTimeInterval(adminAckTimeout)
        // Stops early when the link drops (a restart): what hasn't been answered by then never will be.
        while Date() < end, status == .ready, !ids.allSatisfy({ writeAnswers[$0] != nil }) {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return ids.map { id in trackedWrites.remove(id); return writeAnswers.removeValue(forKey: id) }
    }

    /// What a write changes, in words a person knows.
    public static func sectionName(_ w: AdminMessage) -> String {
        switch w.payloadVariant {
        case .setModuleConfig(let m):
            switch m.payloadVariant {
            case .mqtt: return "the Forest gateway (MQTT) settings"
            case .telemetry: return "the battery report settings"
            case .neighborInfo: return "the signal report settings"
            case .storeForward: return "the message store settings"
            case .externalNotification: return "the buzzer settings"
            default: return "a module setting"
            }
        case .setConfig(let c):
            switch c.payloadVariant {
            case .lora: return "the radio (LoRa) settings"
            case .device: return "the device settings"
            case .position: return "the position settings"
            case .display: return "the display settings"
            case .network: return "the Wi-Fi settings"
            default: return "a radio setting"
            }
        case .setChannel(let c):
            if c.settings.name.isEmpty { return c.index == 0 ? "the default chat" : "chat \(c.index)" }
            return "the \(c.settings.name) chat"
        case .setOwner: return "your name"
        default: return "a setting"
        }
    }

    /// Send an admin message to our own radio and wait for its reply (requests) or its ack (writes).
    @discardableResult
    public func admin(_ a: AdminMessage, expectReply: Bool = false, timeout: TimeInterval = 8) async throws -> AdminMessage? {
        let me = try requireMe()
        let p = adminPacket(a, me: me)
        if expectReply {
            return try await withCheckedThrowingContinuation { (k: CheckedContinuation<AdminMessage, Error>) in
                adminWaits[p.id] = k
                Task {
                    do { try await self.sendToRadio { $0.packet = p } } catch { self.failAdmin(p.id, error) }
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                    self.failAdmin(p.id, SessionError("The radio didn't answer."))
                }
            }
        }
        try await sendToRadio { $0.packet = p }
        return nil
    }

    private func failAdmin(_ id: UInt32, _ e: Error) {
        adminWaits.removeValue(forKey: id)?.resume(throwing: e)
    }

    /// Ask for the session passkey (any admin reply carries it); valid about 5 minutes on the radio.
    public func refreshPasskey() async throws {
        var a = AdminMessage()
        a.getDeviceMetadataRequest = true
        _ = try await admin(a, expectReply: true)
    }

    private func freshPasskey() async {
        if Date().timeIntervalSince(passkeyAt) > 240 { try? await refreshPasskey() }
    }

    public var hasPasskey: Bool { !passkey.isEmpty }

    /// Long and short name on the radio.
    public func setOwner(longName: String, shortName: String) async throws {
        let me = try requireMe()
        await freshPasskey()
        let a = ownerWrite(longName: longName, shortName: shortName)
        let u = a.setOwner
        renamePending = true
        // On its own the radio saves the name and restarts: no answer in time is fine, a refusal isn't.
        let answer: Routing.Error?
        do { answer = await answers([try await trackedWrite(a)]).first ?? nil }
        catch { renamePending = false; throw error }
        if let answer, answer != .none {
            renamePending = false
            emit(.log("radio refused the name (\(answer))"))
            throw WriteRefused(sections: ["your name"], description: "Your radio didn't take the new name. Try again.")
        }
        state.nodes[me, default: { var n = NodeInfo(); n.num = me; return n }()].user.longName = u.longName
        state.nodes[me]?.user.shortName = u.shortName
        emit(.state(state))
        // If the radio doesn't restart (some firmware, the demo radio), announce once it's clearly not going to.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            await self?.announceRenameIfStillPending()
        }
    }

    /// The set_owner write for a rename: only the two name fields, plus the radio's own is_licensed and
    /// is_unmessagable as it sent them in the config download (the firmware copies those from any set_owner, so
    /// they must be the radio's values, never a stranger's: licensed mode strips every channel key).
    public func ownerWrite(longName: String, shortName: String) -> AdminMessage {
        var u = User()
        u.longName = TextLimits.clip(longName.trimmingCharacters(in: .whitespacesAndNewlines), bytes: TextLimits.longNameBytes)
        u.shortName = TextLimits.clip(shortName.trimmingCharacters(in: .whitespacesAndNewlines), bytes: TextLimits.shortNameBytes)
        if let o = radioOwner {
            u.isLicensed = o.isLicensed
            if o.hasIsUnmessagable { u.isUnmessagable = o.isUnmessagable }
        }
        var a = AdminMessage()
        a.setOwner = u
        return a
    }

    public func setChannel(_ c: Channel) async throws {
        try await apply([Self.write(setChannel: c)], transaction: false)
    }

    public func setConfig(_ c: Config) async throws {
        try await apply([Self.write(setConfig: c)], transaction: false)
    }

    public func setModuleConfig(_ m: ModuleConfig) async throws {
        try await apply([Self.write(setModuleConfig: m)], transaction: false)
    }

    public static func write(setChannel c: Channel) -> AdminMessage { var a = AdminMessage(); a.setChannel = c; return a }
    public static func write(setConfig c: Config) -> AdminMessage { var a = AdminMessage(); a.setConfig = c; return a }
    public static func write(setModuleConfig m: ModuleConfig) -> AdminMessage { var a = AdminMessage(); a.setModuleConfig = m; return a }

    /// Apply admin writes. With `transaction`, inside one edit (the radio saves and restarts once at
    /// the end, which drops the link: the session reconnects by itself).
    ///
    /// Every write is answered by the radio before the commit (a Routing ack, or a refusal: e.g. a string longer
    /// than its buffer, then it drops that whole section). A refusal throws `WriteRefused` naming what wasn't
    /// saved; the edit is still committed so the radio isn't left mid-edit, and our copy keeps only what it took.
    /// The commit may go unanswered (the radio restarts).
    public func apply(_ writes: [AdminMessage], transaction: Bool = true) async throws {
        _ = try requireMe()
        await freshPasskey()
        var begin: UInt32?
        if transaction { var b = AdminMessage(); b.beginEditSettings = true; begin = try await trackedWrite(b) }
        var ids: [UInt32] = []
        do { for w in writes { ids.append(try await trackedWrite(w)) } }
        catch {
            for id in ids + (begin.map { [$0] } ?? []) { trackedWrites.remove(id); writeAnswers[id] = nil }
            throw error
        }
        var got = await answers((begin.map { [$0] } ?? []) + ids)
        if begin != nil { got.removeFirst() }
        var commitAnswer: Routing.Error? = Routing.Error.none
        if transaction {
            var c = AdminMessage(); c.commitEditSettings = true
            commitAnswer = await answers([try await trackedWrite(c)]).first ?? nil
        }
        var taken = 0
        for (i, w) in writes.enumerated() where got[i] == Routing.Error.none { mirror(w); taken += 1 }
        emit(.state(state))
        if let c = commitAnswer, c != .none {
            throw WriteRefused(sections: writes.map(Self.sectionName), description: "Your radio didn't save the changes. Try again.")
        }
        let refused = writes.indices.filter { got[$0] != nil && got[$0] != Routing.Error.none }
        if refused.contains(where: { Self.sectionName(writes[$0]) == "your name" }) { renamePending = false }
        if !refused.isEmpty {
            let what = refused.map { Self.sectionName(writes[$0]) }
            emit(.log("radio refused: " + refused.map { "\(Self.sectionName(writes[$0])) (\(got[$0]!))" }.joined(separator: ", ")))
            throw WriteRefused(sections: what, description: "Your radio didn't take \(what.joined(separator: " and ")), so \(what.count == 1 ? "that wasn't" : "those weren't") saved."
                + (taken > 0 ? " Everything else was." : "") + " Try again; if it keeps happening, update the radio's firmware.")
        }
        let silent = writes.indices.filter { got[$0] == nil }
        if !silent.isEmpty {
            emit(.log("no answer for: " + silent.map { Self.sectionName(writes[$0]) }.joined(separator: ", ")))
            throw WriteRefused(sections: silent.map { Self.sectionName(writes[$0]) },
                               description: "Your radio didn't confirm the save. Check it's still connected and try again.")
        }
    }

    /// Keep our copy in step with a write we just sent.
    private func mirror(_ w: AdminMessage) {
        switch w.payloadVariant {
        case .setChannel(let c): state.put(channel: c)
        case .setConfig(let c): state.apply(config: c)
        case .setModuleConfig(let m): state.apply(moduleConfig: m)
        case .setOwner(let u):
            if let me = state.myNodeNum { state.nodes[me]?.user.longName = u.longName; state.nodes[me]?.user.shortName = u.shortName }
        default: break
        }
    }

    /// Read one channel slot back from the radio.
    public func readChannel(_ index: Int) async throws -> Channel {
        var a = AdminMessage()
        a.getChannelRequest = UInt32(index + 1) // the request is index + 1
        guard let r = try await admin(a, expectReply: true), case .getChannelResponse(let c) = r.payloadVariant else {
            throw SessionError("The radio didn't send the channel.")
        }
        return c
    }

    public func readOwner() async throws -> User {
        var a = AdminMessage()
        a.getOwnerRequest = true
        guard let r = try await admin(a, expectReply: true), case .getOwnerResponse(let u) = r.payloadVariant else {
            throw SessionError("The radio didn't send its name.")
        }
        return u
    }

    // MARK: position

    /// Give the radio the phone's position (for radios without GPS). It goes to our own radio only;
    /// the radio then shares it by its channel settings (exact to the squad, coarse elsewhere), so the
    /// app never weakens those settings.
    ///
    /// Held for the radio's 10 s position slot; a newer fix arriving meanwhile replaces this one (returns false:
    /// the waiting call sends the newest).
    @discardableResult
    public func sendPhonePosition(_ pos: RadioPosition) async throws -> Bool {
        let me = try requireMe()
        let waiting = pendingPhoneFix != nil
        pendingPhoneFix = pos
        if waiting { return false }
        let id = randomPacketID()
        return try await paced(.position, id: id, skip: { await self.pendingPhoneFix == nil }) {
            try await self.handOverNewestPhoneFix(id: id, to: me)
        }
    }

    /// Send our position straight to a channel. Only allowed on a channel set to exact position
    /// (the squad), so a public channel never gets more than its settings allow.
    public func broadcastPosition(_ pos: RadioPosition, channel: UInt32) async throws {
        _ = try requireMe()
        guard let c = state.channels[Int(channel)], c.settings.moduleSettings.positionPrecision == 32 else {
            throw SessionError("Position goes straight only to a squad set to share exact position.")
        }
        guard let q = positionMessage(pos) else { throw SessionError("That isn't a real place.") }
        let id = randomPacketID()
        // Same 10 s slot as the phone fixes: held, never refused.
        _ = try await paced(.position, id: id) { try await self.handOverPosition(q, id: id, to: Self.broadcast, channel: channel, resend: false, fixGen: nil) }
    }

    private func handOverNewestPhoneFix(id: UInt32, to me: UInt32) async throws {
        guard let newest = pendingPhoneFix else { return }
        pendingPhoneFix = nil
        guard let q = positionMessage(newest) else { throw SessionError("That isn't a real place.") }
        phoneFixGen += 1
        try await handOverPosition(q, id: id, to: me, channel: 0, resend: false, fixGen: phoneFixGen)
    }

    private func positionMessage(_ pos: RadioPosition) -> Position? {
        guard var q = pos.protobuf() else { return nil }
        q.time = Safe.epoch(pos.time ?? Date())
        q.locationSource = .locExternal
        q.precisionBits = 32
        return q
    }

    /// One position packet, remembered for the one resend after RATE_LIMIT_EXCEEDED.
    private func handOverPosition(_ q: Position, id: UInt32, to: UInt32, channel: UInt32, resend: Bool, fixGen: Int?) async throws {
        var p = MeshPacket()
        p.id = id
        p.to = to
        p.channel = channel
        p.priority = .background
        var d = DataMessage()
        d.portnum = .positionApp
        d.payload = try q.serializedData()
        p.decoded = d
        sentPositions[id] = (to, channel, q, resend, fixGen)
        if sentPositions.count > 16, let old = sentPositions.keys.first(where: { $0 != id }) { sentPositions[old] = nil }
        do { try await sendToRadio { $0.packet = p } } catch { sentPositions[id] = nil; throw error }
        if let me = state.myNodeNum { state.nodes[me]?.position = q }
    }

    /// Refused with RATE_LIMIT_EXCEEDED: once more after `positionRetry`, same position, new id; refused again = dropped.
    /// A phone fix is resent only while no newer one went over.
    private func resendPosition(_ s: (to: UInt32, channel: UInt32, q: Position, resend: Bool, fixGen: Int?)) {
        if s.resend { return }
        if let g = s.fixGen, g != phoneFixGen { return }
        emit(.log("the radio refused a position (too soon after the last); sending it once more"))
        let wait = positionRetry
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            guard let self else { return }
            let id = randomPacketID()
            _ = try? await self.paced(.position, id: id, skip: { await self.fixIsOld(s.fixGen) }) {
                try await self.handOverPosition(s.q, id: id, to: s.to, channel: s.channel, resend: true, fixGen: s.fixGen)
            }
        }
    }

    private func fixIsOld(_ g: Int?) -> Bool { g.map { $0 != phoneFixGen } ?? false }
}
