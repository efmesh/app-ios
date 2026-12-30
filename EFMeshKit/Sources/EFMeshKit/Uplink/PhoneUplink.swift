import Foundation
import MeshtasticProtos
import SwiftProtobuf

/// The phone uplink: Meshtastic's MQTT client proxy (spec/PROTOCOL.md section 7), a port of Android's PhoneUplink
/// (core e797058). The radio hands the phone each MQTT message it would publish over Wi-Fi; this publishes it to
/// EF Mesh's broker as given (topic, payload, retained), and hands broker messages for subscribed topics back.
///
/// Runs only when allowed (build setting UPLINK_AVAILABLE && the person's setting), the radio is ready, its MQTT
/// and "MQTT via phone" are on, it is not set up on Wi-Fi, and its MQTT points at EF Mesh's broker. Then:
/// - needs the radio's MQTT encryption on;
/// - publishes only topics under the radio's root for its own uplink channels in EF's public set (by name and key; never
///   a squad, never PKI/DMs), each envelope checked against its topic and channel hash, plus map reports if on;
/// - subscribes to `<root>/2/e/<channel>/+` for each downlink channel (never PKI), and to nothing when downlink is off
///   everywhere (the EF profile: uplink only); broker messages outside those subscriptions are dropped;
/// - reconnects with exponential backoff (2 s .. 5 min, jittered); while offline keeps at most `maxQueue` messages for
///   at most `maxAge`, then drops them (the next report comes anyway);
/// - downlink: empty payloads dropped, hop_limit 0 so broker traffic is not re-flooded over the air, one message to
///   the radio at a time and at most `maxDownlinkQueue` waiting.
public actor PhoneUplink {
    public enum OffReason: String, Sendable {
        /// The app's setting ("Share network health through my phone") or the build setting is off.
        case settingOff
        /// No radio, or it hasn't finished sending its settings (the radio drops proxy messages before that).
        case noRadio
        /// The radio is set up on Wi-Fi: it sends over its own Wi-Fi (efmesh-setup checker wifiSet).
        case radioOnWifi
        /// MQTT or "MQTT via phone" (proxy_to_client_enabled) is off on the radio.
        case radioProxyOff
        /// The radio's MQTT points somewhere other than EF Mesh's broker: the app only ever talks to that one.
        case notEFBroker
        /// The radio's MQTT encryption is off: it would hand over readable packets (PARITY-REVIEW B7).
        case radioNotEncrypted
    }

    public enum Status: Sendable, Equatable {
        case off(OffReason)
        case connecting
        case connected
        case waiting(reason: String, retryIn: TimeInterval)
    }

    public struct Run: Sendable, Equatable {
        public let endpoint: MQTTEndpoint
        public let root: String
        public let uplinkChannels: Set<String>
        public let mapReports: Bool
        public let subscriptions: [String]
        /// The channel hash each uplink channel's packets carry (Channels::generateHash), checked in every envelope.
        public let channelHashes: [String: Int]
        public init(endpoint: MQTTEndpoint, root: String, uplinkChannels: Set<String>, mapReports: Bool, subscriptions: [String],
                    channelHashes: [String: Int] = [:]) {
            self.endpoint = endpoint; self.root = root; self.uplinkChannels = uplinkChannels; self.mapReports = mapReports
            self.subscriptions = subscriptions; self.channelHashes = channelHashes
        }
    }

    /// What the uplink should do for one radio state; equal values mean "keep the connection you have".
    public enum Plan: Sendable, Equatable {
        case off(OffReason)
        case run(Run)
    }

    /// Counters for tests and the log. Never message contents.
    public struct Stats: Sendable, Equatable {
        public var fromRadio = 0, published = 0
        /// Topics the app won't publish (not an uplink channel of this radio, a squad, a DM).
        public var refused = 0
        /// Dropped because there was no broker connection for too long, or the queue was full.
        public var droppedOffline = 0
        public var toRadio = 0, droppedDownlink = 0, connects = 0
    }

    public static let tlsPort: UInt16 = 8883
    public static let plainPort: UInt16 = 1883

    private let session: RadioSession
    private let connector: MQTTConnector
    private let endpointFor: @Sendable (ModuleConfig.MQTTConfig) -> MQTTEndpoint?
    private let login: @Sendable () -> (String, String)
    private let clock: @Sendable () -> Date
    private let maxQueue: Int, maxAge: TimeInterval, minBackoff: TimeInterval, maxBackoff: TimeInterval, stable: TimeInterval
    private let maxDownlinkQueue: Int
    private let log: @Sendable (String) -> Void

    public private(set) var status: Status = .off(.noRadio) { didSet { if status != oldValue { onStatus?(status) } } }
    public private(set) var stats = Stats()
    private var onStatus: (@Sendable (Status) -> Void)?

    private var allowed: Bool
    private var radioReady = false
    private var snapshot = EFSnapshot()
    private var plan: Plan = .off(.noRadio)
    private var queue: [(msg: MqttClientProxyMessage, at: Date)] = []
    private var wakeK: CheckedContinuation<Void, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var runTask: Task<Void, Never>?
    private var generation = 0

    public init(session: RadioSession, allowed: Bool, connector: MQTTConnector = NWMQTTConnector(),
                endpointFor: @escaping @Sendable (ModuleConfig.MQTTConfig) -> MQTTEndpoint? = { PhoneUplink.efEndpoint($0) },
                login: @escaping @Sendable () -> (String, String) = { (EFMQTT.username, EFMQTT.password) },
                clock: @escaping @Sendable () -> Date = { Date() },
                maxQueue: Int = 32, maxAge: TimeInterval = 60, minBackoff: TimeInterval = 2, maxBackoff: TimeInterval = 300,
                stable: TimeInterval = 30, maxDownlinkQueue: Int = 4, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.session = session; self.allowed = allowed; self.connector = connector; self.endpointFor = endpointFor
        self.login = login; self.clock = clock; self.maxQueue = maxQueue; self.maxAge = maxAge
        self.minBackoff = minBackoff; self.maxBackoff = maxBackoff; self.stable = stable
        self.maxDownlinkQueue = maxDownlinkQueue; self.log = log
    }

    public func setOnStatus(_ f: (@Sendable (Status) -> Void)?) { onStatus = f; f?(status) }

    public func start() async {
        guard tasks.isEmpty else { return }
        let events = await session.events()
        let proxy = await session.proxyFromRadio()
        tasks.append(Task { [weak self] in
            for await e in events {
                guard let self else { return }
                await self.sessionEvent(e)
            }
        })
        tasks.append(Task { [weak self] in
            for await m in proxy {
                guard let self else { return }
                await self.fromRadio(m)
            }
        })
    }

    public func stop() {
        tasks.forEach { $0.cancel() }; tasks = []
        stopRun()
        status = .off(.noRadio)
    }

    public func setAllowed(_ a: Bool) { allowed = a; replan() }

    private func sessionEvent(_ e: SessionEvent) {
        switch e {
        case .connection(let c): radioReady = c == .ready
        case .state(let s): snapshot = EFSnapshot(s); if !s.configComplete { radioReady = false }
        default: return
        }
        replan()
    }

    private func replan() {
        let p = Self.decide(allowed: allowed, radioReady: radioReady, snapshot, endpointFor: endpointFor)
        guard p != plan else { return }
        plan = p
        stopRun()
        switch p {
        case .off(let why):
            status = .off(why)
            if !queue.isEmpty { stats.droppedOffline += queue.count; queue = [] }
        case .run(let r):
            generation += 1
            let gen = generation
            runTask = Task { [weak self] in await self?.run(r, gen) }
        }
    }

    private func stopRun() {
        generation += 1
        runTask?.cancel(); runTask = nil
        wake()
    }

    private func wake() { if let k = wakeK { wakeK = nil; k.resume() } }

    private func fromRadio(_ m: MqttClientProxyMessage) {
        stats.fromRadio += 1
        guard case .run(let r) = plan else { stats.droppedOffline += 1; return }
        let body: Data
        switch m.payloadVariant {
        case .text(let t): body = Data(t.utf8)
        case .data(let d): body = d
        case nil: body = Data()
        }
        guard Self.mayPublish(m.topic, payload: body, r) else { stats.refused += 1; log("phone uplink: not publishing \(Self.topicKind(m.topic))"); return }
        let now = clock()
        while let f = queue.first, now.timeIntervalSince(f.at) > maxAge { queue.removeFirst(); stats.droppedOffline += 1 }
        queue.append((m, now))
        while queue.count > maxQueue { queue.removeFirst(); stats.droppedOffline += 1 }
        wake()
    }

    private func live(_ gen: Int) -> Bool { gen == generation && !Task.isCancelled }

    private func run(_ p: Run, _ gen: Int) async {
        var attempt = 0
        while live(gen) {
            attempt += 1
            status = .connecting
            let started = clock()
            var reason: String
            do {
                let who = login()
                let link = try await connector.connect(p.endpoint, clientID: MQTTWire.randomClientID(), username: who.0, password: who.1)
                guard live(gen) else { link.close(); return }
                stats.connects += 1
                status = .connected
                log("phone uplink: connected to \(p.endpoint)")
                reason = await serve(link, p, gen)
                link.close()
            } catch {
                reason = (error as? MQTTError)?.description ?? "\(error)"
            }
            guard live(gen) else { return }
            if clock().timeIntervalSince(started) >= stable { attempt = 1 }
            let base = min(maxBackoff, minBackoff * pow(2, Double(min(attempt, 20) - 1)))
            let wait = min(maxBackoff, max(minBackoff / 2, base * Double.random(in: 0.8...1.2)))
            status = .waiting(reason: reason, retryIn: wait)
            log("phone uplink: \(reason); again in \(Int(wait)) s")
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        }
    }

    /// Publish the queue and pass downlink to the radio until the connection ends. Returns why it ended.
    private func serve(_ link: MQTTLink, _ p: Run, _ gen: Int) async -> String {
        let session = self.session
        let (down, downK) = AsyncStream<MqttClientProxyMessage>.makeStream(bufferingPolicy: .bufferingOldest(maxDownlinkQueue))
        let toRadio = Task { [weak self] in
            for await m in down {
                let ok = await session.sendProxyToRadio(m)
                await self?.count(toRadio: ok)
            }
        }
        let fromBroker = Task { [weak self] in
            for await msg in link.incoming {
                // Only what we subscribed to (nothing at all in the EF profile), whatever the broker sends (B9).
                guard PhoneUplink.matchesAny(msg.topic, p.subscriptions), let m = PhoneUplink.forRadio(msg) else { await self?.count(toRadio: false); continue }
                if case .dropped = downK.yield(m) { await self?.count(toRadio: false) }
            }
        }
        let closed = Task { [weak self] in
            _ = await link.waitClosed()
            await self?.wake()
        }
        defer { fromBroker.cancel(); toRadio.cancel(); closed.cancel(); downK.finish() }
        do { try await link.subscribe(p.subscriptions) } catch { return (error as? MQTTError)?.description ?? "\(error)" }
        while live(gen) {
            let now = clock()
            while let f = queue.first, now.timeIntervalSince(f.at) > maxAge { queue.removeFirst(); stats.droppedOffline += 1 }
            guard !queue.isEmpty else {
                if link.isClosed { break }
                await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in wakeK = k }
                continue
            }
            let next = queue.removeFirst()
            let payload: Data
            switch next.msg.payloadVariant {
            case .text(let t): payload = Data(t.utf8)
            case .data(let d): payload = d
            case nil: payload = Data()
            }
            do { try await link.publish(topic: next.msg.topic, payload: payload, retained: next.msg.retained) }
            catch {
                queue.insert(next, at: 0) // kept (until too old) for the next connection
                return (error as? MQTTError)?.description ?? "\(error)"
            }
            stats.published += 1
        }
        if !live(gen) { return "stopped" }
        return await link.waitClosed() ?? "closed"
    }

    private func count(toRadio ok: Bool) { if ok { stats.toRadio += 1 } else { stats.droppedDownlink += 1 } }

    // MARK: pure rules (tests and the UI share them)

    /// host[:port] from the radio's address (a port in the address overrides the default).
    public static func hostPort(_ address: String, tls: Bool) -> (String, UInt16) {
        let a = address.trimmingCharacters(in: .whitespaces)
        if let i = a.lastIndex(of: ":"), i != a.startIndex, a.firstIndex(of: ":") == i, let port = UInt16(a[a.index(after: i)...]) {
            return (String(a[..<i]), port)
        }
        return (a, tls ? tlsPort : plainPort)
    }

    /// EF Mesh's broker, always over TLS with the system trust store; nil for any other broker.
    public static func efEndpoint(_ c: ModuleConfig.MQTTConfig) -> MQTTEndpoint? {
        let (host, port) = hostPort(c.address, tls: true)
        guard host.lowercased() == EFMQTT.address.lowercased() else { return nil }
        // Always TLS: an address of "...:1883" would have the phone try TLS on the plain port and back off for ever
        // (CODE-REVIEW-IOS L7), so the plain port means the TLS one.
        return MQTTEndpoint(host: EFMQTT.address, port: port == plainPort ? tlsPort : port, tls: true)
    }

    /// DisplayFormatters::getModemPresetDisplayName (long names), as Android.
    static let presetNames: [Config.LoRaConfig.ModemPreset: String] = [
        .shortTurbo: "ShortTurbo", .shortSlow: "ShortSlow", .shortFast: "ShortFast", .mediumSlow: "MediumSlow", .mediumFast: "MediumFast",
        .longSlow: "LongSlow", .longFast: "LongFast", .longTurbo: "LongTurbo", .longModerate: "LongMod", .liteFast: "LiteFast", .liteSlow: "LiteSlow",
    ]

    /// The name the firmware puts in the topic for a channel (Channels::getName: a blank name is the preset's).
    public static func globalID(_ ch: Channel, _ snap: EFSnapshot) -> String {
        if !ch.settings.name.isEmpty { return ch.settings.name }
        if !snap.lora.usePreset { return "Custom" }
        return presetNames[snap.lora.modemPreset] ?? "Invalid"
    }

    /// The only channels the phone ever carries: EF's public set, matched by name AND key (the setup profile's blank
    /// default channel, forest-chat and Weather). A private primary, any other public-looking channel and every squad are
    /// never uplinked, whatever their uplink flag (Lead decision after PARITY-REVIEW B10, Android's rule).
    static let efPublic: [(names: Set<String>, key: Data)] = [
        (["", "MediumFast"], Data([1])),
        (["forest-chat"], (try? B64.decode(Squad.forestChatKeyB64)) ?? Data([0xff])),
        (["Weather"], Data([0x5b])),
    ]

    public static func isEFPublic(_ c: Channel) -> Bool {
        c.role != .disabled && efPublic.contains { $0.names.contains(c.settings.name) && c.settings.psk == $0.key }
    }

    private static let defaultPSK: [UInt8] = [0xd4, 0xf1, 0xbb, 0x3a, 0x20, 0x29, 0x07, 0x59, 0xf0, 0xbc, 0xff, 0xab, 0xcf, 0x4e, 0x69, 0x01]

    /// The firmware's channel hash (Channels::generateHash): xor of the topic name's bytes and the expanded key's bytes.
    public static func channelHash(_ name: String, _ psk: Data) -> Int {
        var key: [UInt8]
        let p = [UInt8](psk)
        switch p.count {
        case 0: key = []
        case 1:
            let i = Int(p[0])
            if i == 0 { key = [] } else { key = defaultPSK; key[15] = UInt8(truncatingIfNeeded: Int(key[15]) + i - 1) }
        case 2..<16: key = p + [UInt8](repeating: 0, count: 16 - p.count)
        case 17..<32: key = p + [UInt8](repeating: 0, count: 32 - p.count)
        default: key = p
        }
        var h = 0
        for b in name.utf8 { h ^= Int(b) }
        for b in key { h ^= Int(b) }
        return h
    }

    /// MQTT topic filter match (+ one level, # the rest).
    public static func matches(_ topic: String, _ filter: String) -> Bool {
        let t = topic.split(separator: "/", omittingEmptySubsequences: false)
        let f = filter.split(separator: "/", omittingEmptySubsequences: false)
        for i in f.indices {
            if f[i] == "#" { return true }
            if i >= t.count { return false }
            if f[i] != "+" && f[i] != t[i] { return false }
        }
        return t.count == f.count
    }

    public static func matchesAny(_ topic: String, _ filters: [String]) -> Bool { filters.contains { matches(topic, $0) } }

    /// The one decision: run (and with what) or stay off (and why).
    public static func decide(allowed: Bool, radioReady: Bool, _ snap: EFSnapshot,
                              endpointFor: (ModuleConfig.MQTTConfig) -> MQTTEndpoint? = { efEndpoint($0) }) -> Plan {
        if !allowed { return .off(.settingOff) }
        if !radioReady { return .off(.noRadio) }
        if EF.wifiSet(snap) { return .off(.radioOnWifi) }
        let mq = snap.mqtt
        if !mq.enabled || !mq.proxyToClientEnabled { return .off(.radioProxyOff) }
        let root = mq.root.isEmpty ? "msh" : mq.root
        guard let ep = endpointFor(mq), root == EFMQTT.root else { return .off(.notEFBroker) }
        if !mq.encryptionEnabled { return .off(.radioNotEncrypted) }
        let live = snap.channelList.filter { $0.role != .disabled }
        // Decided from the radio's channel settings (name and key), never from a topic. A name shared with a private
        // channel makes the topic ambiguous (L6); "PKI" is the DM topic.
        let privateNames = Set(live.filter { !isEFPublic($0) }.map { globalID($0, snap) })
        let pub = live.filter { $0.settings.uplinkEnabled && isEFPublic($0) }
            .filter { let g = globalID($0, snap); return !privateNames.contains(g) && g != "PKI" }
        var hashes: [String: Int] = [:]
        for c in pub { let g = globalID(c, snap); hashes[g] = channelHash(g, c.settings.psk) }
        var down: [String] = []
        for c in live where c.settings.downlinkEnabled { let g = globalID(c, snap); if g != "PKI" && !down.contains(g) { down.append(g) } }
        // Subscribe only to the radio's own downlink channels (none in the EF profile), never the PKI (DM) topic
        // (spec/PROTOCOL.md "Phone uplink gates").
        let subs = down.map { "\(root)/2/e/\($0)/+" }
        return .run(Run(endpoint: ep, root: root, uplinkChannels: Set(hashes.keys), mapReports: mq.mapReportingEnabled,
                        subscriptions: subs, channelHashes: hashes))
    }

    /// `mayPublish` on the topic, and for `<root>/2/e/` the envelope inside too (PARITY-REVIEW B8): its channel_id and
    /// gateway_id match the topic, the packet is encrypted with that channel's key (the hash matches) and is not a PKI DM.
    public static func mayPublish(_ topic: String, payload: Data, _ p: Run) -> Bool {
        guard mayPublish(topic, p) else { return false }
        let e = "\(p.root)/2/e/"
        guard topic.hasPrefix(e) else { return true } // map report (topic checked above)
        let rest = topic.dropFirst(e.count).split(separator: "/", omittingEmptySubsequences: false)
        guard rest.count == 2, let env = try? ServiceEnvelope(serializedBytes: payload), env.hasPacket,
              env.channelID == String(rest[0]), env.gatewayID == String(rest[1]) else { return false }
        let pkt = env.packet
        guard !pkt.pkiEncrypted, case .encrypted? = pkt.payloadVariant else { return false }
        return p.channelHashes[String(rest[0])] == Int(pkt.channel)
    }

    /// `<root>/2/e/<uplink channel>/<!gateway>` or, with map reports on, `<root>/2/map/...`. Nothing else.
    public static func mayPublish(_ topic: String, _ p: Run) -> Bool {
        if topic.contains("+") || topic.contains("#") { return false }
        let e = "\(p.root)/2/e/"
        if topic.hasPrefix(e) {
            let rest = topic.dropFirst(e.count).split(separator: "/", omittingEmptySubsequences: false)
            return rest.count == 2 && p.uplinkChannels.contains(String(rest[0])) && !rest[1].isEmpty
        }
        return p.mapReports && topic.hasPrefix("\(p.root)/2/map/")
    }

    /// For the log: what kind of topic was refused, without the node id.
    public static func topicKind(_ topic: String) -> String {
        topic.split(separator: "/", omittingEmptySubsequences: false).prefix(4).joined(separator: "/")
    }

    /// A broker message as the radio wants it, or nil to drop (empty, not an envelope). hop_limit 0: no re-flood.
    public static func forRadio(_ msg: MQTTIncoming) -> MqttClientProxyMessage? {
        guard !msg.payload.isEmpty, var env = try? ServiceEnvelope(serializedBytes: msg.payload), env.hasPacket else { return nil }
        env.packet.hopLimit = 0
        var m = MqttClientProxyMessage()
        m.topic = msg.topic
        m.data = (try? env.serializedData()) ?? Data()
        m.retained = msg.retained
        return m
    }
}
