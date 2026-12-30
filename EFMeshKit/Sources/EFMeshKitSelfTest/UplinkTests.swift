import Foundation
import EFMeshKit
import MeshtasticProtos

/// The phone uplink (MQTT client proxy) against FakeRadio and FakeBroker, both local (the broker on 127.0.0.1).
/// No internet broker, ever: every endpoint here is loopback. Same cases as Android's PhoneUplinkTest.
func uplinkTests() async {
    section("phone uplink (decision)")
    let squadKey = Data(repeating: 7, count: 32)
    func efMQTT() -> ModuleConfig.MQTTConfig {
        var m = ModuleConfig.MQTTConfig()
        m.enabled = true; m.proxyToClientEnabled = true; m.address = EFMQTT.address; m.username = EFMQTT.username
        m.password = EFMQTT.testPlaceholder; m.root = EFMQTT.root; m.tlsEnabled = true; m.encryptionEnabled = true
        return m
    }
    func ch(_ i: Int, _ name: String, _ psk: Data, _ prec: UInt32, uplink: Bool = false, downlink: Bool = false) -> Channel {
        var c = Channel(); c.index = Int32(i); c.role = i == 0 ? .primary : .secondary
        c.settings.name = name; c.settings.psk = psk; c.settings.moduleSettings.positionPrecision = prec
        c.settings.uplinkEnabled = uplink; c.settings.downlinkEnabled = downlink
        return c
    }
    let fcKey = (try? B64.decode(EF.forestChatKeyB64)) ?? Data()
    /// EF layout: primary blank (uplink), squad slot 1 (never uplink), forest-chat slot 2 (uplink).
    func efNode(_ mqtt: ModuleConfig.MQTTConfig? = nil, squadUplink: Bool = false, downlink: Bool = false, wifi: Bool = false) -> EFSnapshot {
        var s = EFSnapshot()
        s.lora.usePreset = true; s.lora.modemPreset = .mediumFast; s.lora.region = .us
        s.mqtt = mqtt ?? efMQTT()
        s.channels = [0: ch(0, "", Data([1]), 0, uplink: true, downlink: downlink), 1: ch(1, "Owls", squadKey, 32, uplink: squadUplink),
                      2: ch(2, "forest-chat", fcKey, 19, uplink: true)]
        for i in 3..<8 { var c = Channel(); c.index = Int32(i); c.role = .disabled; s.channels[i] = c }
        if wifi { s.network.wifiEnabled = true; s.network.wifiSsid = "camp" }
        return s
    }
    func run(_ p: PhoneUplink.Plan) -> PhoneUplink.Run? { if case .run(let r) = p { return r } else { return nil } }

    let ef = efNode()
    eq(PhoneUplink.decide(allowed: false, radioReady: true, ef), .off(.settingOff), "setting off")
    eq(PhoneUplink.decide(allowed: true, radioReady: false, ef), .off(.noRadio), "no radio")
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(wifi: true)), .off(.radioOnWifi), "radio on Wi-Fi")
    var noSsid = ef; noSsid.network.wifiEnabled = true
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, noSsid)) != nil, "Wi-Fi on but no network name: phone still carries it (wifiSet)")
    var m1 = efMQTT(); m1.proxyToClientEnabled = false
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(m1)), .off(.radioProxyOff), "MQTT via phone off")
    var m2 = efMQTT(); m2.enabled = false
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(m2)), .off(.radioProxyOff), "MQTT off")
    var m3 = efMQTT(); m3.address = "mqtt.meshtastic.org"
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(m3)), .off(.notEFBroker), "another broker: off")
    var m4 = efMQTT(); m4.root = "msh/US"
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(m4)), .off(.notEFBroker), "another root: off")
    let r = run(PhoneUplink.decide(allowed: true, radioReady: true, ef))
    eq(r?.endpoint, MQTTEndpoint(host: EFMQTT.address, port: 8883, tls: true), "EF broker over TLS on 8883")
    eq(r?.uplinkChannels, ["MediumFast", "forest-chat"], "uplink channels: blank primary = the preset's name, like the firmware")
    eq(r?.subscriptions, [], "EF profile: downlink off everywhere, so nothing to subscribe")
    let rs = run(PhoneUplink.decide(allowed: true, radioReady: true, efNode(squadUplink: true)))
    check(rs.map { !$0.uplinkChannels.contains("Owls") } ?? false, "squad never an uplink channel, even if flagged")
    check(rs.map { !PhoneUplink.mayPublish("msh/EF/2/e/Owls/!1234abcd", $0) } ?? false, "squad topic never published")
    // A primary with its own secret key is private: never uplinked (Android review M4).
    var privPrimary = ef; privPrimary.channels[0] = ch(0, "Camp", squadKey, 0, uplink: true)
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, privPrimary)).map { !$0.uplinkChannels.contains("Camp") } ?? false,
          "private primary never an uplink channel")
    // A public channel named like the squad: the shared topic name is refused (L6).
    var twin = ef; twin.channels[3] = ch(3, "Owls", Data([1]), 0, uplink: true)
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, twin)).map { !$0.uplinkChannels.contains("Owls") } ?? false,
          "public channel with the squad's name not uplinked")
    eq(run(PhoneUplink.decide(allowed: true, radioReady: true, efNode(downlink: true)))?.subscriptions,
       ["msh/EF/2/e/MediumFast/+"], "downlink subscribes per downlink channel, never the PKI (DM) topic")
    if let r {
        check(PhoneUplink.mayPublish("msh/EF/2/e/forest-chat/!1234abcd", r), "forest-chat topic published")
        check(PhoneUplink.mayPublish("msh/EF/2/e/MediumFast/!1234abcd", r), "primary topic published")
        for t in ["msh/EF/2/e/PKI/!1234abcd", "msh/EF/2/e/Weather/!1234abcd", "msh/EF/2/map/", "msh/EF/2/json/forest-chat/!1234abcd",
                  "msh/US/2/e/forest-chat/!1234abcd", "msh/EF/2/e/forest-chat/+", "msh/EF/2/e/forest-chat/#", "msh/EF/2/e/forest-chat/a/b", "msh/EF/2/e/forest-chat/"] {
            check(!PhoneUplink.mayPublish(t, r), "not published: \(t)")
        }
    }
    var mm = efMQTT(); mm.mapReportingEnabled = true
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, efNode(mm))).map { PhoneUplink.mayPublish("msh/EF/2/map/", $0) } ?? false, "map reports when on")
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, efNode(mm))).map { PhoneUplink.mayPublish("msh/EF/2/map/", payload: Data("{\"json\":1}".utf8), $0) } ?? false, "map report (text variant) published as given")
    check(PhoneUplink.hostPort("mqtt.efmesh.com", tls: true) == ("mqtt.efmesh.com", 8883), "host, TLS port")
    check(PhoneUplink.hostPort("mqtt.efmesh.com", tls: false) == ("mqtt.efmesh.com", 1883), "host, plain port")
    check(PhoneUplink.hostPort("mqtt.efmesh.com:8443", tls: true) == ("mqtt.efmesh.com", 8443), "port in the address")
    var m5 = efMQTT(); m5.address = "MQTT.efmesh.com:8443"; m5.tlsEnabled = false
    eq(PhoneUplink.efEndpoint(m5), MQTTEndpoint(host: EFMQTT.address, port: 8443, tls: true), "EF broker: any case, TLS always")
    var m7 = efMQTT(); m7.address = "mqtt.efmesh.com:1883"
    eq(PhoneUplink.efEndpoint(m7)?.port, 8883, "plain port in the address still means TLS on 8883 (L7)")
    var m6 = efMQTT(); m6.address = "mqtt.efmesh.com.example.net"
    eq(PhoneUplink.efEndpoint(m6), nil, "look-alike host refused")

    var env = ServiceEnvelope(); env.channelID = "MediumFast"; env.gatewayID = "!0badbeef"
    env.packet.from = 0x0BAD_BEEF; env.packet.hopLimit = 3; env.packet.hopStart = 3; env.packet.id = 42
    let envData = (try? env.serializedData()) ?? Data()
    let fr = PhoneUplink.forRadio(MQTTIncoming(topic: "msh/EF/2/e/MediumFast/!0badbeef", payload: envData, retained: false))
    let back: ServiceEnvelope? = { if case .data(let d)? = fr?.payloadVariant { return try? ServiceEnvelope(serializedBytes: d) } else { return nil } }()
    eq(back?.packet.hopLimit, 0, "downlink: hop_limit 0")
    eq(back?.packet.hopStart, 3, "downlink: hop_start kept")
    eq(back?.packet.id, 42, "downlink: packet kept")
    check(PhoneUplink.forRadio(MQTTIncoming(topic: "t", payload: Data(), retained: false)) == nil, "empty payload dropped")
    check(PhoneUplink.forRadio(MQTTIncoming(topic: "t", payload: Data("not an envelope".utf8), retained: false)) == nil, "not an envelope dropped")
    let a = MQTTWire.randomClientID(), b2 = MQTTWire.randomClientID()
    check(a != b2 && a.count == 19 && a.hasPrefix("efmesh-"), "client ids random, nothing naming the person")

    section("phone uplink (gates: encryption, envelope, EF set)")
    /// What the firmware publishes on `<root>/2/e/<channel>/<gw>`: a ServiceEnvelope with the encrypted packet.
    let keys: [String: Data] = ["MediumFast": Data([1]), "forest-chat": fcKey, "Owls": squadKey, "Weather": Data([0x5b])]
    func sealed(_ topic: String, id: UInt32 = 1, channelID: String? = nil, hash: UInt32? = nil, pki: Bool = false, decoded: Bool = false) -> Data {
        let parts = topic.split(separator: "/").map(String.init)
        let chan = parts.count > 4 ? parts[4] : "", gw = parts.count > 5 ? parts[5] : ""
        var e = ServiceEnvelope(); e.channelID = channelID ?? chan; e.gatewayID = gw
        e.packet.from = 0x1234_abcd; e.packet.to = 0xffff_ffff; e.packet.id = id; e.packet.pkiEncrypted = pki
        e.packet.channel = hash ?? keys[chan].map { UInt32(PhoneUplink.channelHash(chan, $0)) } ?? 0
        if decoded { e.packet.decoded.portnum = .textMessageApp; e.packet.decoded.payload = Data("hi".utf8) }
        else { e.packet.encrypted = Data([9, 9, 9, UInt8(truncatingIfNeeded: id)]) }
        return (try? e.serializedData()) ?? Data()
    }
    eq(PhoneUplink.channelHash("LongFast", Data([1])), 8, "channel hash as the firmware: LongFast default key")
    eq(PhoneUplink.channelHash("MediumFast", Data([1])), 31, "channel hash as the firmware: MediumFast default key")
    var noEnc = efMQTT(); noEnc.encryptionEnabled = false
    eq(PhoneUplink.decide(allowed: true, radioReady: true, efNode(noEnc)), .off(.radioNotEncrypted), "radio's MQTT encryption off: nothing carried (B7)")
    if let r = run(PhoneUplink.decide(allowed: true, radioReady: true, ef)) {
        let t = "msh/EF/2/e/forest-chat/!1234abcd"
        check(PhoneUplink.mayPublish(t, payload: sealed(t), r), "envelope matching its topic and channel hash: published")
        check(!PhoneUplink.mayPublish(t, payload: sealed(t, channelID: "Owls"), r), "envelope channel_id differs from the topic: refused")
        check(!PhoneUplink.mayPublish(t, payload: sealed(t, hash: UInt32(PhoneUplink.channelHash("Owls", squadKey))), r), "squad's hash under forest-chat's topic: refused")
        check(!PhoneUplink.mayPublish(t, payload: sealed(t, pki: true), r), "a PKI DM: refused")
        check(!PhoneUplink.mayPublish(t, payload: sealed(t, decoded: true), r), "a decoded (readable) packet: refused")
        check(!PhoneUplink.mayPublish(t, payload: Data([1, 2, 3]), r), "not an envelope: refused")
        check(!PhoneUplink.mayPublish(t, payload: sealed("msh/EF/2/e/forest-chat/!99999999"), r), "gateway differs from the topic: refused")
        let p = "msh/EF/2/e/MediumFast/!1234abcd"
        check(PhoneUplink.mayPublish(p, payload: sealed(p), r), "primary envelope published")
    } else { check(false, "EF node runs") }
    // Only the EF public set, by name AND key (Lead decision after PARITY-REVIEW B10).
    var set = ef
    set.channels[3] = ch(3, "Weather", Data([0x5b]), 0, uplink: true)
    set.channels[4] = ch(4, "PKI", Data([1]), 0, uplink: true)
    set.channels[5] = ch(5, "camp", Data([1]), 0, uplink: true)
    if let r = run(PhoneUplink.decide(allowed: true, radioReady: true, set)) {
        eq(r.uplinkChannels, ["MediumFast", "forest-chat", "Weather"], "only the EF public set by name and key")
        let k = "msh/EF/2/e/PKI/!1234abcd"
        check(!PhoneUplink.mayPublish(k, payload: sealed(k, hash: UInt32(PhoneUplink.channelHash("PKI", Data([1])))), r), "a channel named PKI never published")
    } else { check(false, "EF set runs") }
    var fake = ef; fake.channels[2] = ch(2, "forest-chat", Data(repeating: 3, count: 32), 19, uplink: true)
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, fake)).map { !$0.uplinkChannels.contains("forest-chat") } ?? false, "forest-chat by name only (other key): not carried")
    var clash = ef; clash.channels[3] = ch(3, "forest-chat", Data(repeating: 4, count: 32), 0)
    check(run(PhoneUplink.decide(allowed: true, radioReady: true, clash)).map { !$0.uplinkChannels.contains("forest-chat") } ?? false, "public name shared with a private channel: not carried")
    check(PhoneUplink.matches("msh/EF/2/e/MediumFast/!1", "msh/EF/2/e/MediumFast/+"), "topic filter +")
    check(!PhoneUplink.matches("msh/EF/2/e/forest-chat/!1", "msh/EF/2/e/MediumFast/+"), "topic filter: other channel")
    check(PhoneUplink.matches("a/b/c", "a/#"), "topic filter #")
    check(!PhoneUplink.matches("a/b/c", "a/+"), "topic filter: + is one level")

    section("phone uplink (fake broker on 127.0.0.1)")
    func until(_ s: Double = 5, _ cond: @escaping () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if await cond() { return true }; try? await Task.sleep(nanoseconds: 20_000_000) }
        return await cond()
    }
    func proxy(_ topic: String, data: Data? = nil, text: String? = nil, retained: Bool = false) -> MqttClientProxyMessage {
        var m = MqttClientProxyMessage(); m.topic = topic; m.retained = retained
        if let text { m.text = text } else { m.data = data ?? Data([1, 2, 3]) }
        return m
    }

    // The wire.
    do {
        let br = try FakeBroker()
        let link = try await NWMQTTConnector().connect(MQTTEndpoint(host: "127.0.0.1", port: br.port, tls: false), clientID: "efmesh-test", username: "efgw", password: "pw")
        try await link.publish(topic: "msh/EF/2/e/forest-chat/!1", payload: Data([9, 8, 7]), retained: true)
        try await link.subscribe(["a/+", "b/#"])
        check(await until { br.published.count == 1 && br.subscriptions.count == 2 }, "broker got the publish and both subscriptions")
        eq(br.logins.first?.username, "efgw", "login user")
        eq(br.logins.first?.password, "pw", "login password")
        eq(br.published.first?.topic, "msh/EF/2/e/forest-chat/!1", "topic as given")
        eq(br.published.first?.payload, Data([9, 8, 7]), "payload as given")
        eq(br.published.first?.retained, true, "retained flag")
        eq(br.subscriptions, ["a/+", "b/#"], "subscriptions")
        br.push("a/x", Data((0..<300).map { UInt8($0 & 0xff) })) // > 127 bytes: two-byte remaining length
        let got = try await within(3, "incoming") { () async -> MQTTIncoming? in
            for await m in link.incoming { return m }
            return nil
        }
        eq(got?.topic, "a/x", "incoming topic")
        eq(got?.payload.count, 300, "incoming 300 bytes")
        link.close()
        check(await until { link.isClosed }, "closed")
        br.close()
    } catch { check(false, "MQTT wire", "\(error)") }

    do {
        let br = try FakeBroker(); br.connackCode = 5
        do {
            _ = try await NWMQTTConnector().connect(MQTTEndpoint(host: "127.0.0.1", port: br.port, tls: false), clientID: "x", username: "efgw", password: "wrong")
            check(false, "refused login should throw")
        } catch let e as MQTTError { eq(e.refusedCode, 5, "refused login reported with its code") }
        br.close()
    } catch { check(false, "refused login", "\(error)") }

    do {
        // TLS really is TLS: a plain listener (no certificate) never gets a login.
        let br = try FakeBroker()
        do {
            _ = try await NWMQTTConnector(connectTimeout: 3).connect(MQTTEndpoint(host: "127.0.0.1", port: br.port, tls: true), clientID: "x", username: "efgw", password: "pw")
            check(false, "TLS to a plain listener should fail")
        } catch { check(true, "TLS to a plain listener fails") }
        eq(br.logins.count, 0, "no login sent without a TLS handshake")
        br.close()
    } catch { check(false, "tls", "\(error)") }

    // Through a session and the uplink.
    struct Rig { let radio: FakeRadio; let session: RadioSession; let uplink: PhoneUplink; let broker: FakeBroker }
    func fakeRadio(_ node: EFSnapshot) -> FakeRadio {
        let fr = FakeRadio.fresh28()
        fr.config.lora.modemPreset = node.lora.modemPreset
        fr.moduleConfig.mqtt = node.mqtt
        fr.config.network = node.network
        fr.channels = node.channels
        return fr
    }
    func rig(_ node: EFSnapshot = efNode(), allowed: Bool = true, broker: FakeBroker? = nil, maxQueue: Int = 32, maxAge: TimeInterval = 60,
             clock: @escaping @Sendable () -> Date = { Date() }) async throws -> Rig {
        let br = try broker ?? FakeBroker()
        let radio = fakeRadio(node)
        let s = RadioSession(transport: radio)
        await s.setPacing(text: 0.05, position: 0.05)
        try await within(5, "connect") { try await s.connect() }
        let port = br.port
        // Every test endpoint is loopback: the EF address in the radio's settings maps to the fake broker here.
        let u = PhoneUplink(session: s, allowed: allowed, connector: NWMQTTConnector(keepAlive: 5),
                            endpointFor: { c in PhoneUplink.efEndpoint(c).map { _ in MQTTEndpoint(host: "127.0.0.1", port: port, tls: false) } },
                            login: { ("efgw", "test-login") }, clock: clock, maxQueue: maxQueue, maxAge: maxAge,
                            minBackoff: 0.1, maxBackoff: 0.4, stable: 60)
        await u.start()
        return Rig(radio: radio, session: s, uplink: u, broker: br)
    }

    do {
        let g = try await rig()
        check(await until { await g.uplink.status == .connected }, "uplink connected")
        let fcT = "msh/EF/2/e/forest-chat/!1234abcd", pT = "msh/EF/2/e/MediumFast/!1234abcd"
        g.radio.pushProxy(proxy(fcT, data: sealed(fcT)))
        g.radio.pushProxy(proxy(pT, data: sealed(pT, id: 2), retained: true))
        g.radio.pushProxy(proxy(pT, text: "{\"json\":1}"))                          // not an envelope: never
        g.radio.pushProxy(proxy("msh/EF/2/e/Owls/!1234abcd", data: sealed("msh/EF/2/e/Owls/!1234abcd")))      // squad: never
        g.radio.pushProxy(proxy("msh/EF/2/e/PKI/!1234abcd", data: sealed("msh/EF/2/e/PKI/!1234abcd", pki: true)))       // a DM: never
        check(await until { let st = await g.uplink.stats; return g.broker.published.count == 2 && st.refused == 3 }, "2 published, 3 refused")
        try? await Task.sleep(nanoseconds: 200_000_000)
        let pub = g.broker.published
        eq(pub.count, 2, "nothing else published")
        eq(pub.first?.topic, fcT, "forest-chat topic as given")
        eq(pub.first?.payload, sealed(fcT), "data payload as given")
        eq(pub.first?.retained, false, "not retained")
        eq(pub.last?.topic, pT, "primary topic as given")
        eq(pub.last?.retained, true, "retained kept")
        eq(g.broker.logins.first?.username, "efgw", "gateway login")
        check(g.broker.logins.first.map { $0.clientID.range(of: "^efmesh-[0-9a-f]{12}$", options: .regularExpression) != nil } ?? false, "random client id")
        eq(g.broker.subscriptions, [], "EF profile: no SUBSCRIBE at all")
        g.broker.push("msh/EF/2/e/MediumFast/!0badbeef", envData) // nothing subscribed: never reaches the radio (B9)
        check(await until { await g.uplink.stats.droppedDownlink == 1 }, "broker message outside our subscriptions dropped")
        try? await Task.sleep(nanoseconds: 200_000_000)
        check(g.radio.proxyIn.isEmpty, "nothing from the broker to the radio")
        await g.uplink.stop(); await g.session.disconnect(); g.broker.close()
    } catch { check(false, "publish as given", "\(error)") }

    do {
        let g = try await rig(allowed: false)
        try? await Task.sleep(nanoseconds: 400_000_000)
        g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd")))
        try? await Task.sleep(nanoseconds: 300_000_000)
        eq(g.broker.connections, 0, "setting off: no connection")
        eq(await g.uplink.status, .off(.settingOff), "status: off (setting)")
        await g.uplink.setAllowed(true)
        check(await until { await g.uplink.status == .connected }, "turned on: connects")
        g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd")))
        check(await until { g.broker.published.count == 1 }, "turned on: publishes")
        await g.uplink.setAllowed(false)
        check(await until { await g.uplink.status == .off(.settingOff) }, "turned off again")
        g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd")))
        try? await Task.sleep(nanoseconds: 400_000_000)
        eq(g.broker.published.count, 1, "turned off: nothing more sent")
        await g.uplink.stop(); await g.session.disconnect(); g.broker.close()
    } catch { check(false, "setting off", "\(error)") }

    do {
        let g = try await rig(efNode(wifi: true))
        try? await Task.sleep(nanoseconds: 500_000_000)
        eq(await g.uplink.status, .off(.radioOnWifi), "radio on Wi-Fi: off")
        eq(g.broker.connections, 0, "radio on Wi-Fi: no connection")
        await g.uplink.stop(); await g.session.disconnect(); g.broker.close()
    } catch { check(false, "radio on wifi", "\(error)") }

    do {
        // Another broker in the radio's settings: the connector must never be asked.
        final class Refuse: MQTTConnector, @unchecked Sendable {
            var asked = 0
            func connect(_ e: MQTTEndpoint, clientID: String, username: String?, password: String?) async throws -> MQTTLink {
                asked += 1; throw MQTTError("must not connect")
            }
        }
        var m = efMQTT(); m.address = "mqtt.meshtastic.org"
        let radio = fakeRadio(efNode(m))
        let s = RadioSession(transport: radio)
        try await within(5, "connect") { try await s.connect() }
        let c = Refuse()
        let u = PhoneUplink(session: s, allowed: true, connector: c)
        await u.start()
        try? await Task.sleep(nanoseconds: 400_000_000)
        eq(await u.status, .off(.notEFBroker), "another broker: off")
        eq(c.asked, 0, "another broker: never contacted")
        await u.stop(); await s.disconnect()
    } catch { check(false, "other broker", "\(error)") }

    do {
        let g = try await rig(efNode(downlink: true))
        check(await until { g.broker.subscriptions.count == 1 }, "downlink: subscribed")
        eq(g.broker.subscriptions, ["msh/EF/2/e/MediumFast/+"], "downlink subscriptions")
        g.broker.push("msh/EF/2/e/forest-chat/!0badbeef", envData) // not subscribed: dropped (B9)
        g.broker.push("msh/EF/2/e/MediumFast/!0badbeef", envData)
        g.broker.push("msh/EF/2/e/MediumFast/!0badbeef", Data()) // empty: dropped
        check(await until { !g.radio.proxyIn.isEmpty }, "downlink reached the radio")
        try? await Task.sleep(nanoseconds: 300_000_000)
        eq(g.radio.proxyIn.count, 1, "one message to the radio")
        let m = g.radio.proxyIn.first
        eq(m?.topic, "msh/EF/2/e/MediumFast/!0badbeef", "downlink topic")
        let e: ServiceEnvelope? = { if case .data(let d)? = m?.payloadVariant { return try? ServiceEnvelope(serializedBytes: d) } else { return nil } }()
        eq(e?.packet.hopLimit, 0, "downlink hop_limit 0 on the radio")
        eq(await g.uplink.stats.droppedDownlink, 2, "empty and unsubscribed downlink dropped")
        await g.uplink.stop(); await g.session.disconnect(); g.broker.close()
    } catch { check(false, "downlink", "\(error)") }

    do {
        let g = try await rig()
        check(await until { await g.uplink.status == .connected }, "connected before the drop")
        final class Seen: @unchecked Sendable { let l = NSLock(); var waiting = false }
        let seen = Seen()
        await g.uplink.setOnStatus { st in if case .waiting = st { seen.l.withLock { seen.waiting = true } } }
        g.broker.dropAll()
        check(await until { seen.l.withLock { seen.waiting } }, "after the drop: waiting (backoff)")
        check(await until { let st = await g.uplink.status; return g.broker.connections == 2 && st == .connected }, "reconnected")
        g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd")))
        check(await until { g.broker.published.count == 1 }, "publishes after reconnecting")
        eq(await g.uplink.stats.connects, 2, "2 connects")
        await g.uplink.stop(); await g.session.disconnect(); g.broker.close()
    } catch { check(false, "reconnect", "\(error)") }

    do {
        // No broker listening: the uplink keeps trying (backoff) and keeps at most maxQueue messages, for maxAge.
        let dead = try FakeBroker(); dead.close()
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
        let clk = Clock()
        let g = try await rig(broker: dead, maxQueue: 5, maxAge: 10, clock: { clk.now })
        check(await until { if case .waiting = await g.uplink.status { return true } else { return false } }, "no broker: waiting")
        for i in 0..<12 { g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd", id: UInt32(i)))) }
        check(await until { await g.uplink.stats.fromRadio == 12 }, "12 handed over")
        eq(await g.uplink.stats.droppedOffline, 7, "12 in, 5 kept: 7 dropped")
        clk.now = clk.now.addingTimeInterval(11) // the 5 kept are now too old: the next message pushes them out
        g.radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd", id: 99)))
        check(await until { await g.uplink.stats.droppedOffline == 12 }, "aged out: 12 dropped")
        await g.uplink.stop(); await g.session.disconnect()
    } catch { check(false, "offline queue", "\(error)") }

    do {
        // Start against a closed port, then a broker appears on that port.
        let probe = try FakeBroker(); let port = probe.port; probe.close()
        let radio = fakeRadio(efNode())
        let s = RadioSession(transport: radio)
        try await within(5, "connect") { try await s.connect() }
        let u = PhoneUplink(session: s, allowed: true, connector: NWMQTTConnector(),
                            endpointFor: { _ in MQTTEndpoint(host: "127.0.0.1", port: port, tls: false) },
                            login: { ("efgw", "x") }, minBackoff: 0.1, maxBackoff: 0.2)
        await u.start()
        check(await until { if case .waiting = await u.status { return true } else { return false } }, "closed port: waiting")
        for i in 0..<3 { radio.pushProxy(proxy("msh/EF/2/e/forest-chat/!1234abcd", data: sealed("msh/EF/2/e/forest-chat/!1234abcd", id: UInt32(i)))) }
        check(await until { await u.stats.fromRadio == 3 }, "3 queued")
        let later = try FakeBroker(port: port) // the broker comes back
        check(await until(8) { later.published.count == 3 }, "queued messages go out once connected")
        eq(later.published.map { (try? ServiceEnvelope(serializedBytes: $0.payload))?.packet.id ?? 255 }, [0, 1, 2], "in order")
        await u.stop(); await s.disconnect(); later.close()
    } catch { check(false, "queued then connected", "\(error)") }
}
