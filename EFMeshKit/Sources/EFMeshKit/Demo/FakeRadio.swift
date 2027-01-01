import Foundation
import MeshtasticProtos
import SwiftProtobuf

/// An in-memory radio for tests and the app's demo mode. It answers the config download, applies
/// admin writes (one "restart" per committed edit, which drops the link like a real radio), acks
/// texts, and can play other radios talking. Nothing is transmitted anywhere.
public final class FakeRadio: RadioTransport, @unchecked Sendable {
    public var label: String { "demo radio" }

    public struct Peer: Sendable {
        public var num: UInt32
        public var longName: String
        public var shortName: String
        public var position: RadioPosition?
        public var channel: UInt32
        public var minutesAgo: Double
        /// false: the radio has no code (public key) for this peer in its node list yet.
        public var hasCode: Bool
        public init(num: UInt32, longName: String, shortName: String, position: RadioPosition?, channel: UInt32, minutesAgo: Double,
                    hasCode: Bool = true) {
            self.num = num; self.longName = longName; self.shortName = shortName; self.position = position
            self.channel = channel; self.minutesAgo = minutesAgo; self.hasCode = hasCode
        }
    }

    private let lock = NSLock()
    public var myNum: UInt32 = 0x1A2B_3C4D
    public var owner = User()
    public var metadata = DeviceMetadata()
    public var config = LocalConfig()
    public var moduleConfig = LocalModuleConfig()
    public var channels: [Int: Channel] = [:]
    public var peers: [Peer] = []
    public var myPosition: Position?
    /// Committed edit transactions (each one a "restart").
    public private(set) var commits = 0
    /// Every heartbeat nonce and every packet hop limit the app sent (protocol checks).
    public private(set) var heartbeatNonces: [UInt32] = []
    public private(set) var packetHopLimits: [UInt32] = []
    /// Restart after set_owner, as 2.8.4 does (~7 s on real hardware; at once here).
    public var restartOnOwner = false
    public private(set) var sentTexts: [(channel: UInt32, to: UInt32, text: String)] = []
    public private(set) var adminWrites: [AdminMessage] = []
    /// Drop the link on commit, like a real radio restarting.
    public var restartOnCommit = true
    /// Peer replies to a text: (text, channel) -> optional reply from the first peer on that channel.
    public var autoReply: ((String, UInt32) -> String?)?
    let passkey = Data([9, 8, 7, 6, 5, 4, 3, 2])
    /// Tests: refuse a write with this Routing error (nil = take it), as a radio does with a write it can't use.
    public var refuse: ((AdminMessage) -> Routing.Error?)?
    public private(set) var refusedWrites: [AdminMessage] = []
    /// Answer admin writes at all (tests of a silent radio).
    public var ackAdmin = true
    /// Tests of a dead link: say nothing at all (no answers, no heartbeat replies).
    public var silent = false
    /// The demo and most tests replay a made-up past ("12 min ago"): the session then keeps the packets' own times.
    /// false = a live radio (the session dates what arrives by the phone's clock, B17).
    public var timesArePlayback = true
    /// The firmware's phone limits (PhoneAPI): 0 = off (default, and the demo), else a text sooner than this after
    /// the last is refused with RATE_LIMIT_EXCEEDED and a position is dropped.
    public var textLimit: TimeInterval = 0
    public var positionLimit: TimeInterval = 0
    public private(set) var rateLimited = 0
    public private(set) var textTimes: [Date] = []
    public private(set) var positionTimes: [Date] = []
    public private(set) var positions: [(to: UInt32, channel: UInt32, position: Position)] = []
    /// MQTT client proxy messages the phone handed this radio (downlink).
    public private(set) var proxyIn: [MqttClientProxyMessage] = []
    private var cont: AsyncStream<TransportEvent>.Continuation?
    private var editing = false

    public init() {}

    /// A fresh 2.8 radio out of the box: LongTurbo, telemetry off, the default channel only.
    public static func fresh28(longName: String = "Meshtastic 3c4d", shortName: String = "3c4d", firmware: String = "2.8.4.abc", hw: HardwareModel = .meshTrackerX1) -> FakeRadio {
        let r = FakeRadio()
        r.owner.id = String(format: "!%08x", r.myNum)
        r.owner.longName = longName
        r.owner.shortName = shortName
        r.owner.hwModel = hw
        r.metadata.firmwareVersion = firmware
        r.metadata.hwModel = hw
        r.metadata.hasWifi_p = false
        r.config.lora.usePreset = true
        r.config.lora.modemPreset = .longTurbo
        r.config.lora.region = .us
        r.config.lora.hopLimit = 3
        r.config.lora.txEnabled = true
        r.config.device.role = .client
        r.moduleConfig.telemetry.deviceTelemetryEnabled = false
        var c0 = Channel(); c0.index = 0; c0.role = .primary
        c0.settings.psk = Data([1]); c0.settings.moduleSettings.positionPrecision = 0
        r.channels[0] = c0
        for i in 1..<8 { var c = Channel(); c.index = Int32(i); c.role = .disabled; r.channels[i] = c }
        return r
    }

    // MARK: RadioTransport

    public func open() async throws -> AsyncStream<TransportEvent> {
        let (s, k) = AsyncStream<TransportEvent>.makeStream()
        lock.withLock { cont = k }
        return s
    }

    public func close() async {
        let k = lock.withLock { () -> AsyncStream<TransportEvent>.Continuation? in let k = cont; cont = nil; return k }
        k?.yield(.closed(reason: "closed by the app")); k?.finish()
    }

    private func emit(_ f: FromRadio) {
        let k = lock.withLock { silent ? nil : cont }
        if let d = try? f.serializedData() { k?.yield(.fromRadio(d)) }
    }

    private func emit(_ fill: (inout FromRadio) -> Void) { var f = FromRadio(); fill(&f); emit(f) }

    public func send(_ toRadio: Data) async throws {
        let open = lock.withLock { cont != nil }
        guard open else { throw TransportError("not connected") }
        let t = try ToRadio(serializedBytes: toRadio)
        if case .packet(let p) = t.payloadVariant, case .decoded(let d) = p.payloadVariant, d.portnum == .textMessageApp,
           let hold = lock.withLock({ holdText }), hold(String(decoding: d.payload, as: UTF8.self)) {
            while lock.withLock({ cont != nil }) { try? await Task.sleep(nanoseconds: 50_000_000) }
            throw TransportError("not connected")
        }
        switch t.payloadVariant {
        case .wantConfigID(let n):
            if configDelay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + configDelay) { self.sendConfig(nonce: n) } }
            else { sendConfig(nonce: n) }
        case .heartbeat(let h):
            lock.withLock { heartbeatNonces.append(h.nonce) }
            var q = QueueStatus(); q.free = 16; q.maxlen = 16
            emit { $0.queueStatus = q }
        case .packet(let p):
            lock.withLock { packetHopLimits.append(p.hopLimit) }
            if case .decoded(let d) = p.payloadVariant, d.portnum == .textMessageApp || d.portnum == .positionApp {
                // PhoneAPI handles packets one at a time in its loop, possibly a while after the hand-over: the rate
                // limit counts from then (APPS-RESULTS bug 4). A queued delay holds this packet and every one behind it.
                proc.async {
                    let wait: TimeInterval? = self.lock.withLock {
                        if d.portnum == .textMessageApp { return self.textDelays.isEmpty ? nil : self.textDelays.removeFirst() }
                        return self.positionDelays.isEmpty ? nil : self.positionDelays.removeFirst()
                    }
                    if let wait { Thread.sleep(forTimeInterval: wait) }
                    self.handle(p)
                }
            } else {
                handle(p)
            }
        case .mqttClientProxyMessage(let m):
            lock.withLock { proxyIn.append(m) }
        default: break
        }
    }

    // MARK: behaviour

    private func nodeInfo(_ num: UInt32, _ user: User, _ pos: Position?, lastHeard: Date, channel: UInt32) -> NodeInfo {
        var n = NodeInfo()
        n.num = num; n.user = user; n.lastHeard = UInt32(lastHeard.timeIntervalSince1970); n.channel = channel
        if let pos { n.position = pos }
        return n
    }

    static func position(_ p: RadioPosition, at date: Date) -> Position {
        var q = Position()
        q.latitudeI = Int32((p.latitude * 1e7).rounded()); q.longitudeI = Int32((p.longitude * 1e7).rounded())
        q.precisionBits = p.precisionBits; q.time = UInt32(date.timeIntervalSince1970)
        return q
    }

    private func sendConfig(nonce: UInt32) {
        let wantConfig = nonce != RadioSession.nodesOnlyNonce, wantNodes = nonce != RadioSession.configOnlyNonce
        var my = MyNodeInfo(); my.myNodeNum = myNum
        if wantConfig {
            emit { $0.myInfo = my }
            emit { $0.metadata = self.metadata }
        }
        if wantNodes { sendNodes() }
        if wantConfig { sendSettings() }
        emit { $0.configCompleteID = nonce }
    }

    private func sendNodes() {
        emit { $0.nodeInfo = self.nodeInfo(self.myNum, self.owner, self.myPosition, lastHeard: Date(), channel: 0) }
        for p in peers {
            var u = User(); u.id = String(format: "!%08x", p.num); u.longName = p.longName; u.shortName = p.shortName
            if p.hasCode { u.publicKey = Self.code(of: p.num) }
            let when = Date().addingTimeInterval(-p.minutesAgo * 60)
            emit { $0.nodeInfo = self.nodeInfo(p.num, u, p.position.map { Self.position($0, at: when) }, lastHeard: when, channel: p.channel) }
        }
    }

    private func sendSettings() {
        for i in channels.keys.sorted() { emit { $0.channel = self.channels[i]! } }
        let c = config, m = moduleConfig
        let cfgs: [Config] = [
            { var x = Config(); x.device = c.device; return x }(), { var x = Config(); x.position = c.position; return x }(),
            { var x = Config(); x.power = c.power; return x }(), { var x = Config(); x.network = c.network; return x }(),
            { var x = Config(); x.display = c.display; return x }(), { var x = Config(); x.lora = c.lora; return x }(),
            { var x = Config(); x.bluetooth = c.bluetooth; return x }(),
        ]
        for x in cfgs { emit { $0.config = x } }
        let mods: [ModuleConfig] = [
            { var x = ModuleConfig(); x.mqtt = m.mqtt; return x }(), { var x = ModuleConfig(); x.telemetry = m.telemetry; return x }(),
            { var x = ModuleConfig(); x.storeForward = m.storeForward; return x }(), { var x = ModuleConfig(); x.neighborInfo = m.neighborInfo; return x }(),
            { var x = ModuleConfig(); x.externalNotification = m.externalNotification; return x }(),
        ]
        for x in mods { emit { $0.moduleConfig = x } }
    }

    private func reply(to p: MeshPacket, port: PortNum, payload: Data, from: UInt32? = nil) {
        var r = MeshPacket()
        r.id = randomPacketID(); r.from = from ?? myNum; r.to = myNum; r.channel = p.channel
        var d = DataMessage(); d.portnum = port; d.payload = payload; d.requestID = p.id
        r.decoded = d
        emit { $0.packet = r }
    }

    private func ack(_ p: MeshPacket, from: UInt32? = nil, error: Routing.Error = .none) {
        var r = Routing(); r.errorReason = error
        reply(to: p, port: .routingApp, payload: (try? r.serializedData()) ?? Data(), from: from)
    }

    private func handle(_ p: MeshPacket) {
        guard case .decoded(let d) = p.payloadVariant else { return }
        switch d.portnum {
        case .adminApp:
            guard let a = try? AdminMessage(serializedBytes: d.payload) else { return }
            handleAdmin(a, p)
        case .textMessageApp:
            let text = String(decoding: d.payload, as: UTF8.self)
            textPackets.append((p.id, p.channel, p.to, text))
            if textLimit > 0, let last = textTimes.last, Date().timeIntervalSince(last) < textLimit {
                refuseRateLimited(p); return
            }
            if p.to != RadioSession.broadcast, noCodeFor.contains(p.to) { // Router.cpp: "Unknown public key ... refuse legacy DM"
                refusedNoCode += 1
                queueStatus(p)
                ack(p, error: .pkiSendFailPublicKey)
                return
            }
            textTimes.append(Date())
            sentTexts.append((p.channel, p.to, text))
            queueStatus(p, res: queueRes)
            // Someone nearby repeats it (broadcast) or the addressee acks (direct).
            let peer = peers.first { p.to == RadioSession.broadcast ? $0.channel == p.channel : $0.num == p.to }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                if !self.ackTexts || self.silentText?(text) == true {}
                else if let e = self.failText?(text) { self.ack(p, error: e) }
                else if p.to == RadioSession.broadcast { self.ack(p) }
                else if let peer { self.ack(p, from: peer.num) }
                else { self.ack(p, error: .maxRetransmit) }
                if let peer, let r = self.autoReply?(text, p.channel) {
                    var m = MeshPacket(); m.id = randomPacketID(); m.from = peer.num; m.to = p.to == RadioSession.broadcast ? p.to : self.myNum
                    m.channel = p.channel; m.rxTime = UInt32(Date().timeIntervalSince1970)
                    var dd = DataMessage(); dd.portnum = .textMessageApp; dd.payload = Data(r.utf8); m.decoded = dd
                    self.emit { $0.packet = m }
                }
            }
        case .positionApp:
            positionPackets.append((p.id, p.channel, p.to, d.payload))
            if positionLimit > 0, let last = positionTimes.last, Date().timeIntervalSince(last) < positionLimit { refuseRateLimited(p); return }
            positionTimes.append(Date())
            queueStatus(p)
            if let pos = try? Position(serializedBytes: d.payload) {
                positions.append((p.to, p.channel, pos))
                if p.to == myNum { myPosition = pos }
            }
        case .nodeinfoApp:
            queueStatus(p)
            guard p.to != RadioSession.broadcast, p.to != myNum, d.wantResponse else { return }
            nodeInfoRequests.append(p)
            guard let wait = nodeInfoReplyDelay else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + wait) {
                self.noCodeFor.remove(p.to)
                let peer = self.peers.first { $0.num == p.to }
                var u = User(); u.id = String(format: "!%08x", p.to)
                u.longName = peer?.longName ?? String(format: "Radio %04x", p.to & 0xffff); u.shortName = peer?.shortName ?? ""
                u.publicKey = Self.code(of: p.to)
                var m = MeshPacket(); m.id = randomPacketID(); m.from = p.to; m.to = self.myNum; m.channel = p.channel
                var dd = DataMessage(); dd.portnum = .nodeinfoApp; dd.payload = (try? u.serializedData()) ?? Data(); dd.requestID = p.id
                m.decoded = dd
                self.emit { $0.packet = m }
            }
        default: break
        }
    }

    /// A node's code (public key) as the fake radio hands it out: 32 bytes derived from the node number.
    public static func code(of num: UInt32) -> Data { Data((0..<32).map { UInt8(truncatingIfNeeded: num >> (UInt32($0 % 4) * 8)) }) }

    /// The firmware's nanopb buffers (module_config.options max_size, NUL included): a longer string fails the decode
    /// of the whole write ("string overflow", Routing error 8).
    static func overflows(_ a: AdminMessage) -> Bool {
        guard case .setModuleConfig(let m) = a.payloadVariant, case .mqtt(let q) = m.payloadVariant else { return false }
        return q.address.utf8.count > 63 || q.username.utf8.count > 63 || q.password.utf8.count > 31 || q.root.utf8.count > 31
    }

    private func handleAdmin(_ a: AdminMessage, _ p: MeshPacket) {
        if checkPasskey, !a.sessionPasskey.isEmpty, a.sessionPasskey != passkey {
            rejectedForPasskey += 1; refusedWrites.append(a); ack(p, error: .adminBadSessionKey); return
        }
        switch a.payloadVariant {
        case .setOwner, .setChannel, .setConfig, .setModuleConfig:
            let e: Routing.Error? = Self.overflows(a) ? .noResponse : refuse?(a)
            if let e { refusedWrites.append(a); if ackAdmin { ack(p, error: e) }; return }
        default: break
        }
        var r = AdminMessage()
        r.sessionPasskey = passkey
        var answer = true
        switch a.payloadVariant {
        case .getDeviceMetadataRequest: r.getDeviceMetadataResponse = metadata
        case .getOwnerRequest: r.getOwnerResponse = owner
        case .getChannelRequest(let i): r.getChannelResponse = channels[Int(i) - 1] ?? Channel()
        case .setOwner(let u):
            adminWrites.append(a); owner.longName = u.longName; owner.shortName = u.shortName
            if restartOnOwner { ack(p); restart(); return }
            answer = false
        case .setChannel(let c): adminWrites.append(a); channels[Int(c.index)] = c; answer = false
        case .setConfig(let c):
            adminWrites.append(a); answer = false
            switch c.payloadVariant {
            case .lora(let v): config.lora = v
            case .device(let v): config.device = v
            case .position(let v): config.position = v
            case .display(let v): config.display = v
            case .network(let v): config.network = v
            default: break
            }
        case .setModuleConfig(let m):
            adminWrites.append(a); answer = false
            switch m.payloadVariant {
            case .mqtt(let v): moduleConfig.mqtt = v
            case .telemetry(let v): moduleConfig.telemetry = v
            case .storeForward(let v): moduleConfig.storeForward = v
            case .neighborInfo(let v): moduleConfig.neighborInfo = v
            case .externalNotification(let v): moduleConfig.externalNotification = v
            default: break
            }
        case .beginEditSettings: editing = true; answer = false
        case .commitEditSettings:
            editing = false; commits += 1; answer = false
            if restartOnCommit { restart() }
            return
        default: answer = false
        }
        if answer { reply(to: p, port: .adminApp, payload: (try? r.serializedData()) ?? Data()) }
        else if ackAdmin { ack(p) }
    }

    private func restart() {
        emit { $0.rebooted = true }
        let k = lock.withLock { () -> AsyncStream<TransportEvent>.Continuation? in let k = cont; cont = nil; return k }
        k?.yield(.closed(reason: "radio restarted")); k?.finish()
    }

    /// Play a text from a peer.
    public func peerSays(_ text: String, from num: UInt32, channel: UInt32, to: UInt32 = RadioSession.broadcast, minutesAgo: Double = 0) {
        var m = MeshPacket(); m.id = randomPacketID(); m.from = num; m.to = to; m.channel = channel
        m.rxTime = UInt32(Date().addingTimeInterval(-minutesAgo * 60).timeIntervalSince1970)
        var d = DataMessage(); d.portnum = .textMessageApp; d.payload = Data(text.utf8); m.decoded = d
        emit { $0.packet = m }
    }

    /// Play a position from a peer (precision bits as given: 32 exact on the squad, 19 on forest-chat).
    public func peerPosition(_ pos: RadioPosition, from num: UInt32, channel: UInt32, minutesAgo: Double = 0) {
        let when = Date().addingTimeInterval(-minutesAgo * 60)
        var m = MeshPacket(); m.id = randomPacketID(); m.from = num; m.to = RadioSession.broadcast; m.channel = channel
        m.rxTime = UInt32(when.timeIntervalSince1970)
        var d = DataMessage(); d.portnum = .positionApp; d.payload = (try? Self.position(pos, at: when).serializedData()) ?? Data(); m.decoded = d
        emit { $0.packet = m }
    }

    /// Play a name broadcast (NodeInfo) from a peer; the firmware sends these on the radio's default channel.
    public func peerAnnounces(longName: String, shortName: String, from num: UInt32, channel: UInt32) {
        var u = User(); u.id = String(format: "!%08x", num); u.longName = longName; u.shortName = shortName
        var m = MeshPacket(); m.id = randomPacketID(); m.from = num; m.to = RadioSession.broadcast; m.channel = channel
        m.rxTime = UInt32(Date().timeIntervalSince1970)
        var d = DataMessage(); d.portnum = .nodeinfoApp; d.payload = (try? u.serializedData()) ?? Data(); m.decoded = d
        emit { $0.packet = m }
    }

    /// Firmware MeshService / PhoneAPI: a QueueStatus naming each packet once processed (refused ones too).
    private func queueStatus(_ p: MeshPacket, res: Int32 = 0) {
        guard sendQueueStatus else { return }
        var q = QueueStatus(); q.res = res; q.free = 15; q.maxlen = 16; q.meshPacketID = p.id
        emit { $0.queueStatus = q }
    }

    /// PhoneAPI's refusal: a QueueStatus for the packet, then a Routing RATE_LIMIT_EXCEEDED from our own node; nothing
    /// goes on air.
    private func refuseRateLimited(_ p: MeshPacket) {
        rateLimited += 1
        queueStatus(p)
        ack(p, error: .rateLimitExceeded)
    }

    private let proc = DispatchQueue(label: "fake-radio.phoneapi")

    // MARK: test hooks (self-test: hostile or odd input)

    /// Processing delays, one per text / position (then none): the radio looks at the packet this long after the
    /// hand-over, and packets behind it wait too.
    public var textDelays: [TimeInterval] = []
    public var positionDelays: [TimeInterval] = []
    /// false: no QueueStatus per packet (a radio that never answers).
    public var sendQueueStatus = true
    /// QueueStatus.res for text packets: 0 = taken; anything else = the radio's queue refused it.
    public var queueRes: Int32 = 0
    /// A text this returns true for: its hand-over never finishes while connected (a radio busy taking it), so its
    /// bubble stays "sending…" (demo screenshots; W9-SENT).
    public var holdText: ((String) -> Bool)?
    /// Every text and position packet handed over, refused ones included.
    public private(set) var textPackets: [(id: UInt32, channel: UInt32, to: UInt32, text: String)] = []
    public private(set) var positionPackets: [(id: UInt32, channel: UInt32, to: UInt32, payload: Data)] = []

    /// Seconds before the radio answers a want_config (a slow radio, or one still restarting).
    public var configDelay: TimeInterval = 0
    /// false: texts get no Routing answer at all (nobody heard them).
    public var ackTexts = true
    /// A text this returns an error for is answered with that Routing error (e.g. maxRetransmit: "no radio answered").
    public var failText: ((String) -> Routing.Error?)?
    /// A text this returns true for gets no Routing answer at all (it stays "sent").
    public var silentText: ((String) -> Bool)?
    /// true: an admin message carrying the wrong session passkey is refused (ADMIN_BAD_SESSION_KEY), as firmware does.
    public var checkPasskey = false
    public private(set) var rejectedForPasskey = 0

    /// Radios this radio has no code for: a DM to one is refused with PKI_SEND_FAIL_PUBLIC_KEY (Router.cpp, 2.7.26+ and
    /// EF 2.8: "refuse legacy DM"), nothing on air. Its NodeInfo reply (`nodeInfoReplyDelay`) takes it off.
    public var noCodeFor: Set<UInt32> = []
    /// Another radio answers a NodeInfo request (want_response) with its NodeInfo, code included, this much later; nil = never.
    public var nodeInfoReplyDelay: TimeInterval? = 0.04
    /// NodeInfo requests the phone sent to other radios, in order.
    public private(set) var nodeInfoRequests: [MeshPacket] = []
    /// DMs refused for a missing code.
    public private(set) var refusedNoCode = 0

    /// Hand the phone any packet, as if the radio heard it over the air.
    public func pushPacket(_ p: MeshPacket) { emit { $0.packet = p } }
    /// Hand the phone a raw FromRadio.channel (a broken or hostile radio).
    public func pushChannel(_ c: Channel) { emit { $0.channel = c } }
    /// The radio restarts (drops the link).
    public func simulateRestart() { restart() }

    /// Hand the phone an MQTT message to publish, as a radio with "MQTT via phone" does.
    public func pushProxy(_ m: MqttClientProxyMessage) { emit { $0.mqttClientProxyMessage = m } }
}
