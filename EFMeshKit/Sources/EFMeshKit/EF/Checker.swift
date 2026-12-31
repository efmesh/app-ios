// Port of efmesh-setup src/checker.js (the single source of truth for EF settings). Same rules, same
// ids, same words, same order. Fixes keep the JS shape (JSONValue): a string action ("reflash",
// "channel0", "squad-step") or an object overlay that planWrites turns into admin writes.
import Foundation
import MeshtasticProtos

public enum Severity: String, Sendable, Codable, Comparable {
    case red, yellow, info
    var rank: Int { switch self { case .red: 0; case .yellow: 1; case .info: 2 } }
    public static func < (a: Severity, b: Severity) -> Bool { a.rank < b.rank }
}

public struct Finding: Sendable, Hashable, Identifiable {
    public let sev: Severity
    public let id: String
    public let text: String
    public let fix: JSONValue?
    public init(sev: Severity, id: String, text: String, fix: JSONValue? = nil) { self.sev = sev; self.id = id; self.text = text; self.fix = fix }
}

public enum ChannelKind: String, Sendable {
    case disabled, primary
    case forestChat = "forest-chat"
    case weather
    case publicOther = "public-other"
    case squadPlaceholder = "squad-placeholder"
    case squad

    public var isSquadish: Bool { self == .squad || self == .squadPlaceholder }
    public var isPublic: Bool { [.primary, .forestChat, .weather, .publicOther].contains(self) }
}

public enum EF {
    public static let buildVersion = "2.8.4" // set at the May 15 freeze
    public static let floor = "2.7.0"
    public static let preset = Config.LoRaConfig.ModemPreset.mediumFast
    public static let region = Config.LoRaConfig.RegionCode.us
    public static let forestChatKeyB64 = "oU03W9b8s0vpL0IjhBIIHZtuW/sHui3QDhmlaOLflkk="
    public static let publicNames = ["", "MediumFast", "forest-chat", "Weather"]
    /// Most precise position allowed on a public channel: the forest-chat cell, 19 bits (~90 x 65 m).
    public static let publicPrecisionMax: UInt32 = Squad.forestChatPrecision
    static let badRoles: [Config.DeviceConfig.Role] = [.router, .repeater, .routerClient, .routerLate]

    public static func parseVersion(_ v: String?) -> [Int]? {
        guard let v, let m = v.range(of: #"^(\d+)\.(\d+)\.(\d+)"#, options: .regularExpression) else { return nil }
        return v[m].split(separator: ".").prefix(3).compactMap { Int($0) }
    }

    /// nil when either side isn't a version (JS NaN: every comparison false).
    public static func cmpVersion(_ a: String?, _ b: String?) -> Int? {
        guard let x = parseVersion(a), let y = parseVersion(b) else { return nil }
        for i in 0..<3 where x[i] != y[i] { return x[i] - y[i] }
        return 0
    }

    /// EF builds carry ".ef<yy>" in the version string (e.g. 2.8.4.ef27-cf1f92e).
    public static func isEfBuild(_ v: String?) -> Bool {
        guard let v else { return false }
        return v.range(of: #"\.ef\d{2}\b"#, options: .regularExpression) != nil
    }

    /// The node is set up to join Wi-Fi (camp gateway): it reaches the EF server directly.
    public static func wifiSet(_ s: EFSnapshot) -> Bool { s.network.wifiEnabled && !s.network.wifiSsid.isEmpty }

    /// No Wi-Fi (nRF52 boards): the node reaches MQTT only through the phone app's client proxy.
    public static func noWifi(_ s: EFSnapshot) -> Bool {
        if s.hasWifi == false { return true }
        if s.hasWifi == true { return false }
        let d = EFDevices.forHwModel(s.hwModel ?? 0)
        return !d.isEmpty && d.allSatisfy { $0.arch == "nrf52" }
    }

    // Meshtastic's well-known default key, expanded (firmware defaultpsk). Firmware that stores the expanded
    // 16-byte form instead of the 1-byte index AQ== (the EF build does) is still on the public default key.
    // Index n (1..10) = this key with the last byte + (n - 1). Port of efmesh-setup checker.js.
    private static let defaultPSK: [UInt8] = [0xd4, 0xf1, 0xbb, 0x3a, 0x20, 0x29, 0x07, 0x59, 0xf0, 0xbc, 0xff, 0xab, 0xcf, 0x4e, 0x69, 0x01]
    private static func expandedIndex(_ psk: Data) -> Int {
        let b = [UInt8](psk)
        guard b.count == 16, b.prefix(15).elementsEqual(defaultPSK.prefix(15)), (1...10).contains(b[15]) else { return 0 }
        return Int(b[15])
    }
    /** A public key: none, a 1-byte default index, or an expanded default-family key. */
    public static func isPublicKey(_ psk: Data) -> Bool { psk.count <= 1 || expandedIndex(psk) > 0 }
    /** Exactly the default primary key: AQ== or its expanded form. */
    public static func isDefaultKey(_ psk: Data) -> Bool { (psk.count == 1 && psk.first == 1) || expandedIndex(psk) == 1 }

    public static func classify(_ ch: Channel) -> ChannelKind {
        let psk = ch.settings.psk
        let name = ch.settings.name
        switch ch.role {
        case .disabled: return .disabled
        case .primary: return .primary
        default: break
        }
        // By key, not name: the forest-chat and sample-squad keys are printed on public QRs.
        if B64.encode(psk) == forestChatKeyB64 { return .forestChat }
        if name == "Weather" && isPublicKey(psk) { return .weather }
        if isPublicKey(psk) { return .publicOther }
        if B64.encode(psk) == Squad.placeholderKeyB64 { return .squadPlaceholder }
        return .squad
    }

    // MARK: check

    private struct K { let c: Channel; let kind: ChannelKind; let prec: UInt32; var index: Int { Int(c.index) } }

    private static func obj(_ pairs: [String: JSONValue]) -> JSONValue { .object(pairs) }
    private static func chanFix(_ i: Int, _ field: String, _ v: JSONValue) -> JSONValue { .object(["channel": .number(Double(i)), field: v]) }

    public static func check(_ snap: EFSnapshot, sharingOptIn: Bool = true) -> [Finding] {
        var out: [Finding] = []
        func F(_ sev: Severity, _ id: String, _ text: String, _ fix: JSONValue?) { out.append(Finding(sev: sev, id: id, text: text, fix: fix)) }
        let v = snap.firmwareVersion
        let vs = v ?? "undefined"
        if let c = cmpVersion(v, "3.0.0"), c >= 0 { F(.red, "fw-3x", "Your node is on \(vs). 3.x may not talk to most of the Forest mesh.", "reflash") }
        else if let c = cmpVersion(v, floor), c < 0 { F(.red, "fw-old", "Your node is on \(vs). Below 2.7 your squad may not get your position and newer nodes may not hear you.", "reflash") }
        else if let c = cmpVersion(v, buildVersion), c < 0 { F(.yellow, "fw-behind", "Your node is on \(vs); the EF build is \(buildVersion). Updating fixes bugs and saves battery.", "reflash") }

        let l = snap.lora
        if !l.usePreset || l.modemPreset != preset {
            F(.red, "preset", "Your radio isn't on MediumFast, so it can't hear the Forest mesh. (New 2.8 nodes often start on LongTurbo.)",
              obj(["lora": obj(["usePreset": true, "modemPreset": .number(Double(preset.rawValue))])]))
        }
        if l.region != region { F(.red, "region", "Region isn't set to US.", obj(["lora": obj(["region": .number(Double(region.rawValue))])])) }

        let chans = snap.channelList.filter { $0.role != .disabled }
        let kinds = chans.map { K(c: $0, kind: classify($0), prec: $0.settings.moduleSettings.positionPrecision) }
        let prim = kinds.first { $0.kind == .primary }
        let primOK: Bool = {
            guard let p = prim else { return false }
            let psk = p.c.settings.psk
            return ["", "MediumFast"].contains(p.c.settings.name) && isDefaultKey(psk)
        }()
        if !primOK { F(.red, "primary", "Channel 0 must be the default: blank name (or exactly \"MediumFast\") with key AQ==. \"Primary\" as a name won't connect.", "channel0") }

        // Firmware sends the periodic position only to the FIRST channel with precision != 0 (F1), and in
        // 2.8.4+ answers position requests there too (F14).
        let first = kinds.filter { $0.prec != 0 }.sorted { $0.index < $1.index }.first
        let exactSquad = kinds.first { $0.kind == .squad && $0.prec == 32 }
        func nm(_ k: K) -> String { k.c.settings.name.isEmpty ? "channel 0" : k.c.settings.name }
        if let first {
            if first.kind == .squadPlaceholder {
                // Red below (pos-placeholder-N) for ANY placeholder with position on.
            } else if first.kind == .forestChat, let ex = exactSquad, ex.index > first.index {
                F(.yellow, "pos-squad-after-forest", "Your automatic position goes to forest-chat (approximate) instead of \(nm(ex)) (exact), because \(nm(ex)) sits lower in your channel list. Move \(nm(ex)) up.",
                  obj(["swapChannels": .array([.number(Double(first.index)), .number(Double(ex.index))])]))
            } else if first.kind == .forestChat && first.prec <= publicPrecisionMax && exactSquad == nil {
                // By design: no exact squad yet, so the coarse forest-chat copy is the only automatic position.
            } else if !first.kind.isSquadish {
                F(.red, "pos-first", "Your automatic position goes to \(nm(first)) (public), not your squad.", chanFix(first.index, "positionPrecision", 0))
            } else if first.kind == .squad && first.prec != 32, let ex = exactSquad {
                F(.yellow, "pos-squad-order", "Your automatic position goes to \(nm(first)) (approximate), not \(nm(ex)) (exact). Move \(nm(ex)) above \(nm(first)), or turn off position on \(nm(first)).",
                  chanFix(first.index, "positionPrecision", 0))
            }
        }
        for k in kinds {
            let pub = k.kind.isPublic
            let name = k.c.settings.name
            if pub && k.prec > publicPrecisionMax {
                F(.red, "pos-public-\(k.index)", "\(name.isEmpty ? "Channel 0" : name) would share your exact location with anyone who asks.",
                  chanFix(k.index, "positionPrecision", .number(Double(k.kind == .forestChat ? Squad.forestChatPrecision : 0))))
            }
            if !pub && k.c.settings.uplinkEnabled {
                F(.red, "uplink-\(k.index)", "\(name) is private but set to upload to MQTT.", chanFix(k.index, "uplinkEnabled", false))
            }
            if k.c.settings.downlinkEnabled {
                F(.red, "downlink-\(k.index)", "\(name.isEmpty ? "Channel 0" : name) has MQTT downlink on. EF uses uplink only.", chanFix(k.index, "downlinkEnabled", false))
            }
            if k.kind == .squadPlaceholder {
                F(.yellow, "placeholder", "You're still on the sample squad key, so anyone else who skipped this step can see you. Make a new squad (30 seconds)?", "squad-step")
            }
            if k.kind == .squadPlaceholder && k.prec != 0 {
                F(.red, "pos-placeholder-\(k.index)", "\(nm(k)) is the sample squad: its key is printed on the public QR, so anyone can read the position it shares. Fix turns position off there.",
                  chanFix(k.index, "positionPrecision", 0))
            }
            if k.kind == .squad && k.prec != 32 {
                F(.info, "squad-prec-\(k.index)", "\(name): turn on precise position so your squad can find you.", chanFix(k.index, "positionPrecision", 32))
            }
        }
        // EF build only: every channel with position on gets its own copy every 30 min.
        if isEfBuild(v) {
            let best = kinds.filter { $0.prec != 0 }.sorted { $0.prec != $1.prec ? $0.prec > $1.prec : $0.index < $1.index }.first
            for k in kinds where k.index != best?.index && k.kind == .squad && k.prec > publicPrecisionMax {
                F(.info, "ef-copy-\(k.index)", "\(nm(k)) also gets a copy of your exact position every 30 minutes. Fine if you trust everyone on \(nm(k)); otherwise lower its precision.",
                  chanFix(k.index, "positionPrecision", .number(Double(publicPrecisionMax))))
            }
        }
        if !kinds.contains(where: { $0.kind.isSquadish }) { F(.info, "no-squad", "No squad yet. Make one, or join your friends'.", "squad-step") }

        if badRoles.contains(snap.device.role) {
            F(.red, "role", "Attendee nodes must be Client, not Router or Repeater.", obj(["device": obj(["role": .number(Double(Config.DeviceConfig.Role.client.rawValue))])]))
        }
        if snap.storeForward.enabled { F(.red, "sf", "Store & Forward floods the festival mesh. Turn it off.", obj(["storeForward": obj(["enabled": false])])) }
        if !snap.telemetry.deviceTelemetryEnabled {
            F(.yellow, "telemetry", "Device health reports are off (2.8 turns them off on upgrade). They help us spot dead zones.",
              obj(["telemetry": obj(["deviceTelemetryEnabled": true, "deviceUpdateInterval": 3600])]))
        }
        if sharingOptIn && !l.configOkToMqtt {
            F(.info, "mqtt-consent", "Mesh-health sharing is off. That's fine. Turn it on to help the busy map.", obj(["lora": obj(["configOkToMqtt": true])]))
        }
        let mq = snap.mqtt
        if sharingOptIn && !wifiSet(snap) && !mq.proxyToClientEnabled {
            F(.yellow, "mqtt-proxy", "Your node can't reach the EF server without your phone. Fix turns on MQTT via phone (it uses a little phone data while the app is connected).",
              obj(["mqtt": obj(["proxyToClientEnabled": true])]))
        }
        if sharingOptIn && wifiSet(snap) && mq.proxyToClientEnabled {
            F(.yellow, "mqtt-proxy-wifi", "Your node is on Wi-Fi but set to send MQTT through your phone, so it sends nothing when the phone isn't connected. Fix turns MQTT via phone off so it sends over Wi-Fi.",
              obj(["mqtt": obj(["proxyToClientEnabled": false])]))
        }
        if !sharingOptIn && (l.configOkToMqtt || mq.enabled || mq.proxyToClientEnabled) {
            F(.yellow, "mqtt-optout", "You chose not to share, but your node is still set to share with MQTT. Fix turns it off.",
              obj(["lora": obj(["configOkToMqtt": false]), "mqtt": obj(["enabled": false, "proxyToClientEnabled": false])]))
        }
        if !sharingOptIn {
            for k in kinds where k.kind == .forestChat && k.prec != 0 {
                F(.yellow, "optout-forest-pos-\(k.index)", "You chose not to share, but forest-chat still sends your rough area (about 90 m) to anyone with that public channel. Fix turns forest-chat position off.",
                  chanFix(k.index, "positionPrecision", 0))
            }
        }
        // Stable sort, like JS Array.prototype.sort.
        return out.enumerated().sorted { $0.element.sev != $1.element.sev ? $0.element.sev < $1.element.sev : $0.offset < $1.offset }.map(\.element)
    }
}

extension JSONValue {
    static func number(_ i: Int) -> JSONValue { .number(Double(i)) }
}
