import Foundation
import EFMeshKit
import MeshtasticProtos

// Ported from efmesh-setup test/*.test.js (framing, squad, checker, profile) plus Kit-only checks.

func ch(_ index: Int, _ role: Channel.Role, _ name: String, _ psk: Data, _ prec: UInt32 = 0, uplink: Bool = false, downlink: Bool = false) -> Channel {
    var c = Channel()
    c.index = Int32(index); c.role = role
    c.settings.name = name; c.settings.psk = psk; c.settings.moduleSettings.positionPrecision = prec
    c.settings.uplinkEnabled = uplink; c.settings.downlinkEnabled = downlink
    return c
}
let fcKey = try! B64.decode(EF.forestChatKeyB64)
let phKey = try! B64.decode(Squad.placeholderKeyB64)
let wxKey = try! B64.decode("Ww==")

func good() -> EFSnapshot {
    var s = EFSnapshot()
    s.firmwareVersion = "2.8.4.abc"
    s.lora.usePreset = true; s.lora.modemPreset = EF.preset; s.lora.region = EF.region; s.lora.configOkToMqtt = true
    s.device.role = .client
    s.telemetry.deviceTelemetryEnabled = true
    s.mqtt.proxyToClientEnabled = true
    for c in [ch(0, .primary, "", Data([1])), ch(1, .secondary, "Owls", Squad.generateKey(), 32),
              ch(2, .secondary, "forest-chat", fcKey, 19, uplink: true), ch(3, .secondary, "Weather", wxKey)] { s.channels[Int(c.index)] = c }
    return s
}
func ids(_ s: EFSnapshot, sharing: Bool = true) -> [String] { EF.check(s, sharingOptIn: sharing).map(\.id) }
func fix(_ s: EFSnapshot, _ id: String, sharing: Bool = true) -> Finding? { EF.check(s, sharingOptIn: sharing).first { $0.id == id } }
func mk(_ index: Int, _ name: String, _ pskLen: Int, _ prec: UInt32) -> Channel {
    ch(index, index == 0 ? .primary : .secondary, name, pskLen == 1 ? Data([1]) : Data(repeating: 7, count: pskLen), prec)
}
func base(_ chans: [Channel]) -> EFSnapshot {
    var s = EFSnapshot()
    s.firmwareVersion = "2.8.4.abc"; s.lora.modemPreset = .mediumFast; s.lora.region = .us
    for c in chans { s.channels[Int(c.index)] = c }
    return s
}
let chanFix = { (i: Int, p: Int) -> JSONValue in .object(["channel": .number(Double(i)), "positionPrecision": .number(Double(p))]) }

func unitFraming() {
    section("framing")
    let payload = Data([1, 2, 3, 0x94, 0xC3, 9])
    let f = try! StreamFraming.encode(payload)
    eq(Array(f.prefix(4)), [0x94, 0xC3, 0, 6], "header")
    var logs: [String] = []
    var dec = FrameDecoder(onText: { logs.append($0) })
    var got: [Data] = []
    let stream = Data("boot log\n".utf8) + f + f
    for b in stream { got += dec.push(Data([b])) } // one byte at a time
    eq(got, [payload, payload], "byte-by-byte decode")
    eq(logs.joined(), "boot log\n", "log text passed through")
    var d2 = FrameDecoder()
    let bogus = Data([0x94, 0xC3, 0xFF, 0xFF]) + f
    eq(d2.push(bogus), [payload], "false header resync")
    check((try? StreamFraming.encode(Data(count: 513))) == nil, "refuses > 512 bytes")
}

func unitSquad() {
    section("squad")
    let k = Squad.generateKey()
    eq(k.count, 32, "256-bit key")
    check(Squad.generateKey() != k, "keys differ")
    check(Squad.checkName("Owls").ok, "Owls ok")
    check(!Squad.checkName("").ok, "empty name")
    check(!Squad.checkName("twelve chars").ok, "12 bytes too long")
    check(Squad.checkName("eleven char").ok, "11 bytes ok")
    check(!Squad.checkName("forest-chat").ok, "public name")
    check(!Squad.checkName("LongFast").ok, "public name, any case")
    eq(Squad.checkName("chgme-squad").warnings.count, 1, "sample name warning")
    eq(Squad.checkName("owls", previouslyTyped: "Owls").warnings, ["Capitals don't match what you typed before. Squad names must match exactly, capitals included."], "capitals warning")
    check(!Squad.checkName("🦉🦉🦉").ok, "emoji count as bytes")
    check(Squad.checkKey(B64.encode(k)).ok, "own key ok")
    check(Squad.checkKey(B64.encodeURL(k)).ok, "url-safe unpadded ok")
    check(!Squad.checkKey("AQ==").ok, "default key refused")
    check(!Squad.checkKey(Squad.placeholderKeyB64).ok, "sample key refused")
    check(!Squad.checkKey("not base64!").ok, "junk refused")
    check(!Squad.checkKey("").ok, "empty refused")
    let k16 = Squad.checkKey(B64.encode(Data(repeating: 5, count: 16)))
    check(k16.ok && k16.warnings.count == 1, "128-bit ok with warning")
    eq(Squad.checkKey(B64.encode(Data(repeating: 5, count: 20))).errors, ["Keys are 16 or 32 bytes; this one is 20."], "odd length")

    let sq = SquadInfo(name: "Owls", keyBytes: k)
    let inv = Squad.inviteURL(sq)
    check(inv.hasPrefix("https://meshtastic.org/e/?add=true#"), "invite is add-mode", inv)
    let p = try! Squad.parseChannelURL(inv)
    check(p.add, "parse add flag")
    eq(p.set.settings.count, 1, "one channel")
    eq(p.set.settings[0].name, "Owls", "name")
    eq(p.set.settings[0].psk, k, "key")
    eq(p.set.settings[0].moduleSettings.positionPrecision, 32, "exact position")
    check(!p.set.hasLoraConfig, "no lora config in add mode")
    let r = Squad.squadsFromLink("join us: \(inv) see you")
    check(r.ok && r.squads == [sq] && r.add == true, "squadsFromLink invite", "\(r)")

    let full = Squad.efSetupURL(squad: sq)
    let fp = try! Squad.parseChannelURL(full)
    check(!fp.add, "full setup is replace mode")
    eq(fp.set.settings.map(\.name), ["", "Owls", "forest-chat", "Weather"], "full setup order")
    eq(fp.set.settings.map { $0.moduleSettings.positionPrecision }, [0, 32, 19, 0], "full setup precision")
    check(fp.set.loraConfig.configOkToMqtt && fp.set.loraConfig.modemPreset == .mediumFast && fp.set.loraConfig.hopLimit == 3, "full setup lora")
    let fr = Squad.squadsFromLink(full)
    check(fr.ok && fr.squads == [sq], "squadsFromLink full setup gives only the squad")
    let pub = Squad.squadsFromLink(Squad.efSetupURL())
    eq(pub.errors, ["That's the sample squad from the public EF QR, not a real squad. Ask your friend for their own squad QR."], "public QR has no squad")
    eq(Squad.efSetupURL().count > 40, true, "public QR url")
    check(!Squad.squadsFromLink("https://example.com/x").ok, "not a meshtastic link")
    eq(Squad.squadsFromLink("https://meshtastic.org/e/#AAAA").errors, ["That link looks cut off. Copy the whole thing, or scan the QR again."], "cut-off link")

    // slot rules (squadslot.test.js)
    var s = base([mk(0, "", 1, 0), mk(1, "a", 32, 0), ch(2, .secondary, "chgme-squad", phKey)])
    eq(Squad.pickSlot(s), 2, "placeholder slot wins")
    s.channels[2] = nil
    eq(Squad.pickSlot(s), 2, "first free slot")
    for i in 2..<8 { s.channels[i] = mk(i, "c\(i)", 32, 0) }
    check(Squad.pickSlot(s) == nil, "all slots used")
    eq(Squad.shareCandidates(s).count, 7, "share candidates are real squads only")
}

func unitChecker() {
    section("checker")
    eq(EF.cmpVersion("2.7.26.x", "2.8.4").map { $0 < 0 }, true, "version compare")
    eq(EF.cmpVersion("2.8.4.1", "2.8.4"), 0, "version equal")
    eq(EF.check(good()).map(\.id), [], "ideal EF node has no findings")
    var s = good(); s.lora.modemPreset = .longTurbo
    check(ids(s).contains("preset"), "LongTurbo red")
    eq(fix(s, "preset")?.fix, .object(["lora": .object(["usePreset": true, "modemPreset": 4])]), "preset fix shape")
    s = good(); s.firmwareVersion = "2.6.11"; check(ids(s).contains("fw-old"), "fw-old")
    s.firmwareVersion = "2.7.26"; check(ids(s).contains("fw-behind"), "fw-behind")
    s.firmwareVersion = "3.0.1"; check(ids(s).contains("fw-3x"), "fw-3x")
    s.firmwareVersion = nil; check(!ids(s).contains { $0.hasPrefix("fw-") }, "unknown version: no fw finding")
    s = good(); s.channels[2]!.settings.moduleSettings.positionPrecision = 32
    let f = fix(s, "pos-public-2"); eq(f?.sev, .red, "precise forest-chat red"); eq(f?.fix?["positionPrecision"], 19, "fix to 19")
    for p: UInt32 in [17, 18, 19] { var x = good(); x.channels[2]!.settings.moduleSettings.positionPrecision = p; check(!ids(x).contains { $0.hasPrefix("pos-") }, "forest-chat \(p) fine") }
    for p: UInt32 in [20, 24, 32] { var x = good(); x.channels[2]!.settings.moduleSettings.positionPrecision = p; check(ids(x).contains("pos-public-2"), "forest-chat \(p) red") }
    s = good(); s.channels[1] = nil
    check(!ids(s).contains { $0.hasPrefix("pos-") }, "forest-chat alone by design", ids(s).joined(separator: ","))
    for idx in [0, 3] {
        var x = good(); x.channels[idx]!.settings.moduleSettings.positionPrecision = 32
        let ff = fix(x, "pos-public-\(idx)"); check(ff != nil, "exact on \(idx) red"); eq(ff?.fix?["positionPrecision"], 0, "fix to off \(idx)")
    }
    s = good(); s.channels[0]!.settings.moduleSettings.positionPrecision = 13; check(ids(s).contains("pos-first"), "public first steals position")
    s = good(); s.channels[1]!.settings.uplinkEnabled = true; s.channels[3]!.settings.downlinkEnabled = true
    check(ids(s).contains("uplink-1") && ids(s).contains("downlink-3"), "private uplink + downlink red")
    s = good(); s.channels[1]!.settings.psk = phKey; s.channels[0]!.settings.name = "Primary"
    check(ids(s).contains("placeholder") && ids(s).contains("primary"), "placeholder + Primary name")
    s = good(); s.telemetry.deviceTelemetryEnabled = false; s.device.role = .router; s.storeForward.enabled = true
    check(["telemetry", "role", "sf"].allSatisfy(ids(s).contains), "telemetry/role/sf")
    s = good(); s.lora.configOkToMqtt = false
    for c in [ch(0, .primary, "", Data([1])), ch(1, .secondary, "chgme-squad", phKey), ch(2, .secondary, "forest-chat", fcKey), ch(3, .secondary, "Weather", wxKey)] { s.channels[Int(c.index)] = c }
    let i = ids(s)
    check(i.contains("placeholder") && i.contains("mqtt-consent"), "public QR as loaded")
    check(!i.contains { $0.hasPrefix("squad-prec") || $0.hasPrefix("pos-placeholder") }, "no precise tip on sample key")

    let o = EF.check(base([mk(0, "", 1, 0), mk(1, "Fireflies", 32, 15), mk(2, "Family", 32, 32)]))
    check(o.contains { $0.id == "pos-squad-order" } && !o.contains { $0.id == "pos-first" }, "coarse squad first")
    check(o.first { $0.id == "pos-squad-order" }?.text.range(of: "Fireflies.*Family", options: .regularExpression) != nil, "order text names both")
    eq(EF.check(base([mk(0, "", 1, 14), mk(1, "Family", 32, 32)])).first { $0.id == "pos-first" }?.sev, .red, "public primary first")
    var ph = base([mk(0, "", 1, 0), mk(1, "chgme-squad", 32, 32)]); ph.channels[1]!.settings.psk = phKey
    eq(fix(ph, "pos-placeholder-1")?.fix, chanFix(1, 0), "placeholder with position red")
    var below = base([mk(0, "", 1, 0), mk(1, "Owls", 32, 32), mk(2, "forest-chat", 32, 19), mk(3, "chgme-squad", 32, 32)])
    below.channels[2]!.settings.psk = fcKey; below.channels[3]!.settings.psk = phKey
    for p: UInt32 in [32, 19, 13, 1] {
        below.channels[3]!.settings.moduleSettings.positionPrecision = p
        eq(fix(below, "pos-placeholder-3")?.fix, chanFix(3, 0), "placeholder below squad \(p)")
        check(!ids(below).contains("squad-prec-3"), "no tip \(p)")
    }
    for name in ["forest-chat", "fc"] { for p: UInt32 in [20, 24, 32] {
        var fc = mk(3, name, 32, p); fc.settings.psk = fcKey
        let x = base([mk(0, "", 1, 0), mk(1, "Owls", 32, 32), mk(2, "Weather", 1, 0), fc])
        eq(fix(x, "pos-public-3")?.fix, chanFix(3, 19), "forest-chat \(name)/\(p) to 19")
    } }
    func efc(_ fw: String) -> [Finding] { var x = base([mk(0, "", 1, 0), mk(1, "Owls", 32, 32), mk(2, "Family", 32, 32), mk(3, "Pals", 32, 14)]); x.firmwareVersion = fw; return EF.check(x) }
    let ef = efc("2.8.4.ef27-cf1f92e")
    eq(ef.first { $0.id == "ef-copy-2" }?.fix, chanFix(2, 19), "EF build copy tip")
    check(!ef.contains { $0.id == "ef-copy-1" || $0.id == "ef-copy-3" }, "only the second exact")
    check(!efc("2.8.4.abc").contains { $0.id.hasPrefix("ef-copy") }, "stock: no copy tip")

    var fc = mk(1, "forest-chat", 32, 17); fc.settings.psk = fcKey
    let sw = base([mk(0, "", 1, 0), fc, mk(2, "Weather", 1, 0), mk(3, "Owls", 32, 32)])
    let swf = fix(sw, "pos-squad-after-forest")
    check(swf != nil, "squad after forest-chat")
    if let swf, let w = try? Profile.planWrites(sw, [swf.fix!]) {
        var byIdx: [Int: String] = [:]
        for a in w { if case .setChannel(let c) = a.payloadVariant { byIdx[Int(c.index)] = c.settings.name } }
        eq(byIdx, [1: "Owls", 3: "forest-chat"], "swap writes")
    } else { check(false, "swap plan") }
    check((try? Profile.planWrites(sw, [.object(["swapChannels": .array([0, 3])])])) == nil, "never moves the primary")

    var oo = base([mk(0, "", 1, 0), mk(1, "Owls", 32, 32)])
    oo.lora.configOkToMqtt = true; oo.mqtt.enabled = true; oo.mqtt.proxyToClientEnabled = true; oo.mqtt.address = "mqtt.efmesh.com"
    if let of = fix(oo, "mqtt-optout", sharing: false), let w = try? Profile.planWrites(oo, [of.fix!]) {
        let m = w.compactMap { a -> ModuleConfig.MQTTConfig? in if case .setModuleConfig(let x) = a.payloadVariant, case .mqtt(let q) = x.payloadVariant { return q }; return nil }.first
        check(m?.enabled == false && m?.proxyToClientEnabled == false && m?.address == "mqtt.efmesh.com", "opt-out keeps address, turns off")
        let l = w.compactMap { a -> Config.LoRaConfig? in if case .setConfig(let x) = a.payloadVariant, case .lora(let q) = x.payloadVariant { return q }; return nil }.first
        check(l?.configOkToMqtt == false && l?.modemPreset == .mediumFast, "opt-out lora overlay keeps the rest")
    } else { check(false, "mqtt-optout") }
    var o2 = oo; o2.lora.configOkToMqtt = false; o2.mqtt = .init()
    check(!ids(o2, sharing: false).contains("mqtt-optout"), "opted out and off: clean")
    var o3 = good(); o3.lora.configOkToMqtt = false
    eq(fix(o3, "optout-forest-pos-2", sharing: false)?.fix, chanFix(2, 0), "opt-out forest-chat position off")
    check(!ids(o3).contains("optout-forest-pos-2"), "opted in: 19 bits by design")
    var w1 = good(); w1.network.wifiEnabled = true; w1.network.wifiSsid = "camp"
    check(ids(w1).contains("mqtt-proxy-wifi"), "wifi node with proxy on")
    w1.mqtt.proxyToClientEnabled = false
    check(!ids(w1).contains("mqtt-proxy"), "wifi node without proxy is fine")
    var nw = EFSnapshot(); nw.hwModel = 9; check(EF.noWifi(nw), "RAK is nRF52, no Wi-Fi")
    nw.hwModel = 43; check(!EF.noWifi(nw), "Heltec V3 has Wi-Fi")
    // severity order
    var bad = good(); bad.lora.configOkToMqtt = false; bad.telemetry.deviceTelemetryEnabled = false; bad.lora.region = .eu868
    let sevs = EF.check(bad).map(\.sev)
    eq(sevs, sevs.sorted(), "red > yellow > info")
}

func freshSnap() -> EFSnapshot {
    let r = FakeRadio.fresh28()
    var s = EFSnapshot()
    s.firmwareVersion = r.metadata.firmwareVersion; s.hasWifi = false; s.hwModel = Int(r.metadata.hwModel.rawValue)
    s.lora = r.config.lora; s.device = r.config.device; s.telemetry = r.moduleConfig.telemetry; s.channels = r.channels
    return s
}

func unitProfile() {
    section("profile")
    let snap = freshSnap()
    check(ids(snap).contains("preset"), "fresh node on LongTurbo")
    let key = Squad.generateKey()
    guard let plan = try? Profile.planEfSetup(snap, squad: SquadInfo(name: "Owls", keyBytes: key)) else { check(false, "plan"); return }
    let after = Profile.applying(plan.writes, to: snap)
    let problems = EF.check(after).filter { $0.sev != .info }.map(\.id)
    eq(problems, [], "nothing left to fix after the EF setup")
    eq(after.channelList.filter { $0.role != .disabled }.map(\.settings.name), ["", "Owls", "forest-chat", "Weather"], "channel order")
    eq(after.channels[1]?.settings.psk, key, "squad key")
    eq(after.channelList.filter { $0.role != .disabled }.map { $0.settings.moduleSettings.positionPrecision }, [0, 32, 19, 0], "precision")
    eq(after.channelList.filter { $0.role != .disabled }.map(\.settings.uplinkEnabled), [true, false, true, true], "uplink on public only")
    check(after.lora.modemPreset == .mediumFast && after.lora.usePreset && after.lora.hopLimit == 3 && after.lora.configOkToMqtt, "lora")
    check(after.telemetry.deviceTelemetryEnabled && after.telemetry.deviceUpdateInterval == 3600, "telemetry")
    check(after.neighborInfo.enabled && after.neighborInfo.updateInterval == 14400 && !after.neighborInfo.transmitOverLora, "neighbor info")
    check(!after.externalNotification.enabled, "notifications off")
    check(after.display.units == .imperial && after.display.screenOnSecs == 30, "display")
    check(after.position.positionBroadcastSmartEnabled && after.position.broadcastSmartMinimumIntervalSecs == 300 && after.position.broadcastSmartMinimumDistance == 200 && after.position.gpsUpdateInterval == 30 && after.position.positionBroadcastSecs == 3600, "position")
    check(after.device.role == .client && after.device.rebroadcastMode == .all, "device")
    let m = after.mqtt
    eq([m.enabled ? "1" : "0", m.address, m.username, m.root, m.tlsEnabled ? "1" : "0", m.encryptionEnabled ? "1" : "0", m.jsonEnabled ? "1" : "0", m.mapReportingEnabled ? "1" : "0", m.proxyToClientEnabled ? "1" : "0"],
       ["1", "mqtt.efmesh.com", "efgw", "msh/EF", "1", "1", "0", "0", "1"], "EF MQTT preset, proxy on (no Wi-Fi)")
    eq(m.password, EFMQTT.testPlaceholder, "test build carries the placeholder only")
    // Each profile row lands exactly.
    for row in Profile.rows {
        let w = plan.writes.first { a in
            switch a.payloadVariant {
            case .setConfig(let c): return "\(c.payloadVariant.map { "\($0)" } ?? "")".hasPrefix(row.section + "(")
            case .setModuleConfig(let c): return "\(c.payloadVariant.map { "\($0)" } ?? "")".hasPrefix(row.section + "(")
            default: return false
            }
        }
        check(w != nil, "profile row \(row.id) written")
    }
    // sample squad replaced, other private channel kept, uplink off
    var st = snap
    for c in [ch(0, .primary, "", Data([1]), 32), ch(1, .secondary, "chgme-squad", phKey, 32), ch(2, .secondary, "forest-chat", fcKey, 32),
              ch(3, .secondary, "Weather", wxKey, 32), ch(4, .secondary, "Family", Data(repeating: 7, count: 32), 32, uplink: true)] { st.channels[Int(c.index)] = c }
    let p2 = try! Profile.planEfSetup(st, squad: SquadInfo(name: "Owls", keyBytes: Squad.generateKey()))
    eq(p2.kept, ["Family"], "kept")
    check(p2.dropped.contains { $0.hasPrefix("chgme-squad") }, "sample dropped")
    let a2 = Profile.applying(p2.writes, to: st)
    eq(a2.channelList.filter { $0.role != .disabled }.map(\.settings.name), ["", "Owls", "forest-chat", "Weather", "Family"], "names after")
    eq(a2.channels[4]?.settings.uplinkEnabled, false, "Family uplink off")
    eq(a2.channelList.filter { $0.role != .disabled }.map { $0.settings.moduleSettings.positionPrecision }, [0, 32, 19, 0, 32], "precision after")
    eq(EF.check(a2).filter { $0.sev == .red }.map(\.id), [], "no red after")
    // keeps own squad; same key not duplicated; old slot cleared
    var own = snap
    let k9 = Data(repeating: 9, count: 32)
    own.channels[5] = ch(5, .secondary, "Owls", k9, 0)
    let kp = try! Profile.planEfSetup(own)
    eq(kp.layout[1].name, "Owls", "keeps the node's squad")
    eq(kp.kept, [], "not kept twice")
    let jp = try! Profile.planEfSetup(own, squad: SquadInfo(name: "Owls", keyBytes: k9))
    let slot5 = jp.writes.compactMap { a -> Channel? in if case .setChannel(let c) = a.payloadVariant, c.index == 5 { return c }; return nil }.first
    eq(slot5?.role, .disabled, "old slot cleared")
    // opting out
    var om = snap; om.mqtt.enabled = true; om.mqtt.address = "mqtt.efmesh.com"; om.mqtt.proxyToClientEnabled = true
    let op = try! Profile.planEfSetup(om, sharing: false)
    let oa = Profile.applying(op.writes, to: om)
    check(!oa.lora.configOkToMqtt && !oa.mqtt.enabled && !oa.mqtt.proxyToClientEnabled, "opt-out: sharing off")
    check(oa.channelList.filter { $0.role != .disabled }.allSatisfy { !$0.settings.uplinkEnabled }, "opt-out: no uplink")
    eq(oa.channelList.first { $0.settings.name == "forest-chat" }?.settings.moduleSettings.positionPrecision, 0, "opt-out: forest-chat position off")
    check(!op.gateway, "opt-out: not a gateway")
    // The sharing switch alone (Who can see where I am): the same fields as the plan for that choice.
    let ready = Profile.applying(plan.writes, to: snap)
    let offPlan = Profile.applying(try! Profile.planEfSetup(snap, squad: SquadInfo(name: "Owls", keyBytes: key), sharing: false).writes, to: snap)
    let sw = try! Profile.sharingWrites(ready, on: false)
    check(sw.allSatisfy { a in
        switch a.payloadVariant {
        case .setChannel: return true
        case .setConfig(let c): if case .lora = c.payloadVariant { return true }; return false
        case .setModuleConfig(let c): if case .mqtt = c.payloadVariant { return true }; return false
        default: return false
        }
    }, "sharing off: only LoRa, MQTT and channel writes")
    let so = Profile.applying(sw, to: ready)
    check(!so.lora.configOkToMqtt && !so.mqtt.enabled && !so.mqtt.proxyToClientEnabled, "sharing off: OK to MQTT, MQTT and proxy off")
    eq(so.channelList.map { $0.settings.moduleSettings.positionPrecision }, offPlan.channelList.map { $0.settings.moduleSettings.positionPrecision }, "sharing off: positions as the opt-out plan (forest-chat off)")
    eq(so.channelList.map(\.settings.uplinkEnabled), offPlan.channelList.map(\.settings.uplinkEnabled), "sharing off: uplinks as the opt-out plan")
    eq(EF.check(so, sharingOptIn: false).filter { $0.sev != .info }.map(\.id), [], "sharing off: checker clean for the opt-out")
    check(so.lora.modemPreset == ready.lora.modemPreset && so.telemetry == ready.telemetry, "sharing off: other settings untouched")
    let son = Profile.applying(try! Profile.sharingWrites(so, on: true), to: so)
    check(son.lora.configOkToMqtt && son.mqtt == ready.mqtt, "sharing on again: MQTT as the EF setup")
    eq(son.channelList.map(\.settings.uplinkEnabled), ready.channelList.map(\.settings.uplinkEnabled), "sharing on again: uplinks as the EF setup")
    eq(son.channels[2]?.settings.moduleSettings.positionPrecision, 0, "sharing on again: forest-chat position stays the person's choice")
    eq(EF.check(son).filter { $0.id.hasPrefix("mqtt") || $0.id.hasPrefix("optout") }.map(\.id), [], "sharing on again: no sharing findings")
    eq(try! Profile.sharingWrites(ready, on: true).filter { if case .setChannel = $0.payloadVariant { return true }; return false }.count, 0, "sharing on when already on: no channel writes")
    // Wi-Fi node: proxy off
    var wn = snap; wn.network.wifiEnabled = true; wn.network.wifiSsid = "camp"
    eq(Profile.applying(try! Profile.planEfSetup(wn).writes, to: wn).mqtt.proxyToClientEnabled, false, "Wi-Fi node: proxy off")
}

func unitMisc() {
    section("names and limits")
    eq(TextLimits.autoShortName("Sunny Fox"), "SF", "initials")
    eq(TextLimits.autoShortName("Moonbeam"), "Moon", "first letters")
    eq(TextLimits.autoShortName("a b c d e"), "abcd", "four initials max")
    eq(TextLimits.clip("🦉🦉", bytes: 5), "🦉", "clip on character boundary")
    eq(TextLimits.bytes("héllo"), 6, "utf8 bytes")
    eq(Delivery.notDelivered.words, "not delivered", "plain delivery words")

    section("UX review 3 rules")
    check(TextLimits.nameToSave(long: "  ", short: "") == nil, "empty name: nothing saved, the radio keeps its name")
    eq(TextLimits.nameToSave(long: " Alex ", short: "")?.long, "Alex", "typed name trimmed")
    eq(TextLimits.nameToSave(long: "Sunny Owl", short: "")?.short, "SO", "short name made when empty")
    eq(TextLimits.nameToSave(long: "Alex", short: "AXXXX")?.short, "AXXX", "short name clipped to 4")
    eq(TextLimits.nameToSave(long: String(repeating: "a", count: 40), short: "")?.long.utf8.count, TextLimits.longNameBytes, "long name clipped")
    eq(PlaceNames.clean("9. Bell's Brewery"), "Bell's Brewery", "legend number dropped")
    eq(PlaceNames.clean("Tripolee"), "Tripolee", "plain name kept")
    eq(PlaceNames.clean("1999. Party"), "1999. Party", "only 1-3 digit legend numbers")
    eq(PlaceNames.clean("2. "), "2. ", "never an empty name")
    let rows = PlaceNames.fold(["Water Station", "Tripolee", "water station ", "Water Station"], name: { $0 }, kind: { $0 == "Tripolee" ? "stage" : "water" })
    eq(rows.count, 2, "same name and kind fold into one row")
    eq(rows.first?.item, "Water Station", "the first (nearest) one is kept")
    eq(rows.first?.more, 2, "with how many more")
    eq(rows.last?.more, 0, "a unique name has none more")
    let kinds = PlaceNames.fold(["Info", "Info"], name: { $0 }, kind: { _ in "x" })
    eq(kinds.count, 1, "fold on name + kind")
    check(!AccuracyCircle.shows(12), "a 12 m fix: no circle (hides under the dot)")
    check(AccuracyCircle.shows(30), "a 30 m fix: circle and caption")
    check(!AccuracyCircle.shows(nil), "no accuracy: no circle")
    eq(AccuracyCircle.caption, "You are somewhere in this circle.", "the map package's caption")
}
