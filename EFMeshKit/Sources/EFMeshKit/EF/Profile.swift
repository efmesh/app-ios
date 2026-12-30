// Port of efmesh-setup src/profile.js (planEfSetup, EF_PROFILE), client.js planWrites and mqtt.js.
import Foundation
import MeshtasticProtos
import SwiftProtobuf

/// The EF MQTT gateway preset (EF-3: every node is a gateway, shared write-only login). The password is
/// never in source: a release build sets `EFMQTT.password` at launch from a value injected at build
/// time (Info.plist key EFMQTTPassword, from outside the repo). Tests and local builds get the
/// placeholder below, and say so.
public enum EFMQTT {
    public static let testPlaceholder = "EF-TEST-NOT-REAL"
    public static let address = "mqtt.efmesh.com"
    public static let username = "efgw"
    public static let root = "msh/EF"
    nonisolated(unsafe) public static var password: String = testPlaceholder
    public static var isTestBuild: Bool { password == testPlaceholder }

    /// The radio keeps these strings in fixed buffers (pinned Meshtastic protobufs, meshtastic/module_config.options:
    /// `*MQTTConfig.address max_size:64`, `username max_size:64`, `password max_size:32`, `root max_size:32`, NUL
    /// included). One byte over and the radio rejects the WHOLE MQTT write (efmesh-setup src/mqtt.js MQTT_MAX_BYTES).
    public static let maxAddressBytes = 63
    public static let maxUsernameBytes = 63
    public static let maxPasswordBytes = 31
    public static let maxRootBytes = 31
    public static func fitsRadio(password pw: String) -> Bool { pw.utf8.count <= maxPasswordBytes }

    static var values: [String: JSONValue] {
        ["address": .string(address), "username": .string(username), "password": .string(password), "root": .string(root),
         "enabled": true, "tlsEnabled": true, "encryptionEnabled": true, "jsonEnabled": false, "mapReportingEnabled": false]
    }
}

public struct ProfileRow: Sendable {
    public let id: String
    public let section: String
    public let values: [String: JSONValue]
    /// Plain words for "what will change" (the setup page's `what`).
    public let what: String
    public let why: String
}

public struct LayoutRow: Sendable, Hashable {
    public let name: String
    public let label: String
    public let position: String
}

public struct EFSetupPlan: Sendable {
    public let writes: [AdminMessage]
    public let layout: [LayoutRow]
    public let kept: [String]
    public let dropped: [String]
    public let gateway: Bool
}

public enum Profile {
    typealias R = Config.DeviceConfig.Role

    public static let rows: [ProfileRow] = [
        ProfileRow(id: "preset", section: "lora",
                   values: ["usePreset": true, "modemPreset": .number(EF.preset.rawValue), "region": .number(EF.region.rawValue), "hopLimit": 3, "txEnabled": true, "channelNum": 0],
                   what: "Preset: Medium Range - Fast. Region: United States. Max hops: 3. Frequency slot: 0.", why: "Same as 2026. Everyone at Forest is on it."),
        ProfileRow(id: "role", section: "device",
                   values: ["role": .number(R.client.rawValue), "rebroadcastMode": .number(Config.DeviceConfig.RebroadcastMode.all.rawValue)],
                   what: "Role: Client.", why: "Router and Repeater flood a crowded mesh."),
        ProfileRow(id: "position", section: "position",
                   values: ["positionBroadcastSecs": 3600, "positionBroadcastSmartEnabled": true, "broadcastSmartMinimumIntervalSecs": 300, "broadcastSmartMinimumDistance": 200, "gpsUpdateInterval": 30],
                   what: "Smart position: on. Minimum interval: 5 minutes. Minimum distance: 200 m (about 650 ft). Broadcast interval: 1 hour. GPS update: 30 seconds.",
                   why: "Updates your squad when you move, and saves battery when you don't."),
        ProfileRow(id: "telemetry", section: "telemetry", values: ["deviceTelemetryEnabled": true, "deviceUpdateInterval": 3600],
                   what: "Device metrics: on, every 60 minutes.", why: "Battery and health for the network pages. Firmware 2.8 turns it off when you update."),
        ProfileRow(id: "neighbor", section: "neighborInfo", values: ["enabled": true, "updateInterval": 14400, "transmitOverLora": false],
                   what: "On, every 4 hours. Transmit over LoRa: off.", why: "Shows which nodes hear which, without using airtime."),
        ProfileRow(id: "notify", section: "externalNotification", values: ["enabled": false],
                   what: "Off.", why: "Saves battery. Hundreds of nodes means hundreds of beeps."),
        ProfileRow(id: "display", section: "display",
                   values: ["units": .number(Config.DisplayConfig.DisplayUnits.imperial.rawValue), "screenOnSecs": 30, "autoScreenCarouselSecs": 0, "wakeOnTapOrMotion": false],
                   what: "Units: Imperial. Screen on: 30 seconds. Carousel: off. Wake on tap or motion: off.", why: "Feet and miles, and a screen that sleeps to save battery."),
        ProfileRow(id: "sf", section: "storeForward", values: ["enabled": false], what: "Off.", why: "It floods a festival mesh."),
    ]

    static let configSections = ["lora", "device", "position", "display"]
    static let moduleSections = ["telemetry", "storeForward", "mqtt", "neighborInfo", "externalNotification"]

    public struct PlanError: Error, CustomStringConvertible { public let description: String }

    // MARK: planWrites (client.js)

    /// Turn checker fixes into admin writes. Meshtastic replaces a whole section on set, so each write
    /// starts from the node's current section and overlays only the fixed fields.
    public static func planWrites(_ snap: EFSnapshot, _ fixes: [JSONValue]) throws -> [AdminMessage] {
        var cfgOrder: [String] = [], modOrder: [String] = []
        var cfg: [String: [String: JSONValue]] = [:], mod: [String: [String: JSONValue]] = [:]
        var chans: [Int: Channel] = [:]
        for f in fixes {
            guard let o = f.object else { continue }
            // Sections in a fixed order within one fix (JS: key insertion order; no EF fix has two
            // sections of the same kind).
            for sec in configSections where o[sec] != nil {
                guard let vals = o[sec]?.object else { continue }
                if cfg[sec] == nil { cfgOrder.append(sec); cfg[sec] = try configObject(snap, sec) }
                for (k, v) in vals { cfg[sec]![k] = v }
            }
            for sec in moduleSections where o[sec] != nil {
                guard let vals = o[sec]?.object else { continue }
                if mod[sec] == nil { modOrder.append(sec); mod[sec] = try moduleObject(snap, sec) }
                for (k, v) in vals { mod[sec]![k] = v }
            }
            if let sw = o["swapChannels"]?.array, sw.count == 2, let a = sw[0].int, let b = sw[1].int {
                // Swap two secondary slots (never slot 0): each slot keeps its index, takes the other's settings.
                if a == 0 || b == 0 { throw PlanError(description: "refusing to move the primary channel") }
                guard let ca = chans[a] ?? snap.channels[a], let cb = chans[b] ?? snap.channels[b] else { throw PlanError(description: "no such channel") }
                var na = ca, nb = cb
                na.role = cb.role; na.settings = cb.settings
                nb.role = ca.role; nb.settings = ca.settings
                chans[a] = na; chans[b] = nb
            }
            if let ci = o["channel"]?.int {
                guard var cur = chans[ci] ?? snap.channels[ci] else { throw PlanError(description: "no channel \(ci)") }
                var rest = o
                rest["channel"] = nil
                let prec = rest.removeValue(forKey: "positionPrecision")
                if !rest.isEmpty { cur.settings = try overlay(cur.settings, rest) }
                if let p = prec?.number, let bits = UInt32(exactly: p.rounded()) { cur.settings.moduleSettings.positionPrecision = bits }
                chans[ci] = cur
            }
        }
        var writes: [AdminMessage] = []
        for sec in cfgOrder { writes.append(RadioSession.write(setConfig: try config(sec, cfg[sec]!))) }
        for sec in modOrder { writes.append(RadioSession.write(setModuleConfig: try module(sec, mod[sec]!))) }
        for i in chans.keys.sorted() { writes.append(RadioSession.write(setChannel: chans[i]!)) }
        return writes
    }

    static func overlay<M: SwiftProtobuf.Message>(_ m: M, _ vals: [String: JSONValue]) throws -> M {
        var o = ProtoJSON.object(m)
        for (k, v) in vals { o[k] = v }
        do { return try ProtoJSON.message(o, as: M.self) }
        catch { throw PlanError(description: "can't apply \(JSONValue.object(vals)) to \(M.protoMessageName): \(error)") }
    }

    static func configObject(_ s: EFSnapshot, _ sec: String) throws -> [String: JSONValue] {
        switch sec {
        case "lora": return ProtoJSON.object(s.lora)
        case "device": return ProtoJSON.object(s.device)
        case "position": return ProtoJSON.object(s.position)
        case "display": return ProtoJSON.object(s.display)
        default: throw PlanError(description: "unknown config section \(sec)")
        }
    }

    static func moduleObject(_ s: EFSnapshot, _ sec: String) throws -> [String: JSONValue] {
        switch sec {
        case "telemetry": return ProtoJSON.object(s.telemetry)
        case "storeForward": return ProtoJSON.object(s.storeForward)
        case "mqtt": return ProtoJSON.object(s.mqtt)
        case "neighborInfo": return ProtoJSON.object(s.neighborInfo)
        case "externalNotification": return ProtoJSON.object(s.externalNotification)
        default: throw PlanError(description: "unknown module section \(sec)")
        }
    }

    static func decode<M: SwiftProtobuf.Message>(_ o: [String: JSONValue], _ t: M.Type) throws -> M {
        do { return try ProtoJSON.message(o, as: t) }
        catch { throw PlanError(description: "bad \(M.protoMessageName) values \(JSONValue.object(o)): \(error)") }
    }

    static func config(_ sec: String, _ o: [String: JSONValue]) throws -> Config {
        var c = Config()
        switch sec {
        case "lora": c.lora = try decode(o, Config.LoRaConfig.self)
        case "device": c.device = try decode(o, Config.DeviceConfig.self)
        case "position": c.position = try decode(o, Config.PositionConfig.self)
        case "display": c.display = try decode(o, Config.DisplayConfig.self)
        default: throw PlanError(description: "unknown config section \(sec)")
        }
        return c
    }

    static func module(_ sec: String, _ o: [String: JSONValue]) throws -> ModuleConfig {
        var m = ModuleConfig()
        switch sec {
        case "telemetry": m.telemetry = try decode(o, ModuleConfig.TelemetryConfig.self)
        case "storeForward": m.storeForward = try decode(o, ModuleConfig.StoreForwardConfig.self)
        case "mqtt": m.mqtt = try decode(o, ModuleConfig.MQTTConfig.self)
        case "neighborInfo": m.neighborInfo = try decode(o, ModuleConfig.NeighborInfoConfig.self)
        case "externalNotification": m.externalNotification = try decode(o, ModuleConfig.ExternalNotificationConfig.self)
        default: throw PlanError(description: "unknown module section \(sec)")
        }
        return m
    }

    // MARK: planEfSetup (profile.js)

    private static func pub(_ name: String, _ psk: Data, _ prec: UInt32, _ uplink: Bool) -> ChannelSettings {
        var s = Squad.settings(name: name, psk: psk, precision: prec)
        s.uplinkEnabled = uplink
        return s
    }

    /// Plan the one-click EF setup. `squad`: the squad for slot 1 (new or joined), or nil to keep the
    /// node's own first real squad. `sharing`: the opt-out switch (default on).
    /// Layout: 0 public primary (position off), 1 squad (exact, never uploaded), then forest-chat (19 bits;
    /// off when not sharing), Weather (off), then the node's other private channels, uplink off. The
    /// sample squad and duplicate public channels are dropped.
    public static func planEfSetup(_ snap: EFSnapshot, squad: SquadInfo? = nil, sharing: Bool = true) throws -> EFSetupPlan {
        let live = snap.channelList.filter { $0.role != .disabled }
        let real = live.filter { EF.classify($0) == .squad }
        var chosen: (name: String, psk: Data)? = squad.map { ($0.name, $0.keyBytes) }
        if chosen == nil, let r = real.first { chosen = (r.settings.name, r.settings.psk) }
        let others = live.filter { c in
            let k = EF.classify(c)
            if k == .squad { return chosen == nil || c.settings.psk != chosen!.psk }
            return k == .publicOther && c.index != 0
        }
        let gateway = sharing
        var slots: [ChannelSettings] = [pub("", Data([1]), 0, gateway)]
        var labels = [LayoutRow(name: "", label: "Public channel (everyone at Forest)", position: "off")]
        if let ch = chosen {
            slots.append(Squad.settings(name: ch.name, psk: ch.psk, precision: 32))
            labels.append(LayoutRow(name: ch.name, label: "Your squad", position: "exact"))
        }
        let fcPrec: UInt32 = sharing ? Squad.forestChatPrecision : 0
        slots.append(pub("forest-chat", try B64.decode(Squad.forestChatKeyB64), fcPrec, gateway))
        labels.append(LayoutRow(name: "forest-chat", label: "forest-chat (public chat)", position: fcPrec != 0 ? "about 90 m" : "off"))
        slots.append(pub("Weather", try B64.decode("Ww=="), 0, gateway))
        labels.append(LayoutRow(name: "Weather", label: "Weather alerts", position: "off"))

        var kept: [String] = [], dropped: [String] = []
        for c in others {
            let k = EF.classify(c)
            let s = c.settings
            if slots.count >= 8 { dropped.append(s.name.isEmpty ? "channel \(c.index)" : s.name); continue }
            let prec: UInt32 = k == .publicOther ? 0 : s.moduleSettings.positionPrecision
            var n = s
            n.uplinkEnabled = false
            n.downlinkEnabled = false
            var ms = ModuleSettings(); ms.positionPrecision = prec
            n.moduleSettings = ms
            slots.append(n)
            labels.append(LayoutRow(name: s.name, label: k == .squad ? "Your other private channel" : "Other public channel",
                                    position: prec == 32 ? "exact" : prec != 0 ? "approximate" : "off"))
            kept.append(s.name)
        }
        for c in live where EF.classify(c) == .squadPlaceholder {
            dropped.append("\(c.settings.name.isEmpty ? Squad.placeholderName : c.settings.name) (the sample squad)")
        }

        var writes: [AdminMessage] = []
        for i in 0..<8 {
            let wasUsed = snap.channels[i].map { $0.role != .disabled } ?? false
            if i >= slots.count && !wasUsed { continue }
            var c = Channel()
            c.index = Int32(i)
            if i < slots.count {
                c.role = i == 0 ? .primary : .secondary
                c.settings = slots[i]
            } else {
                c.role = .disabled
            }
            writes.append(RadioSession.write(setChannel: c))
        }
        var fixes: [JSONValue] = rows.map { .object([$0.section: .object($0.values)]) }
        fixes.append(.object(["lora": .object(["configOkToMqtt": .bool(sharing)])]))
        if !sharing {
            fixes.append(.object(["mqtt": .object(["enabled": false, "proxyToClientEnabled": false])]))
        } else {
            var m = EFMQTT.values
            m["proxyToClientEnabled"] = .bool(!EF.wifiSet(snap))
            fixes.append(.object(["mqtt": .object(m)]))
        }
        writes.append(contentsOf: try planWrites(snap, fixes))
        return EFSetupPlan(writes: writes, layout: labels, kept: kept, dropped: dropped, gateway: gateway)
    }

    /// The sharing switch ("Battery and signal reports to EF Mesh") on its own, set exactly as
    /// planEfSetup sets those fields for that choice, nothing else touched:
    /// on: OK to MQTT, the EF MQTT preset (phone proxy unless on Wi-Fi), uplink on the public channels;
    /// off: OK to MQTT off, MQTT and the phone proxy off, uplink off, and forest-chat position off
    /// (the checker's mqtt-optout and optout-forest-pos fixes). Turning it on does not bring forest-chat's
    /// rough position back: that stays the person's own choice.
    public static func sharingWrites(_ snap: EFSnapshot, on: Bool) throws -> [AdminMessage] {
        var fixes: [JSONValue] = [.object(["lora": .object(["configOkToMqtt": .bool(on)])])]
        if on {
            var m = EFMQTT.values
            m["proxyToClientEnabled"] = .bool(!EF.wifiSet(snap))
            fixes.append(.object(["mqtt": .object(m)]))
        } else {
            fixes.append(.object(["mqtt": .object(["enabled": false, "proxyToClientEnabled": false])]))
        }
        for c in snap.channelList where c.role != .disabled {
            let k = EF.classify(c)
            guard k == .primary || k == .forestChat || k == .weather else { continue }
            var f: [String: JSONValue] = ["channel": .number(Double(c.index))]
            if c.settings.uplinkEnabled != on { f["uplinkEnabled"] = .bool(on) }
            if !on && k == .forestChat && c.settings.moduleSettings.positionPrecision != 0 { f["positionPrecision"] = .number(0) }
            if f.count > 1 { fixes.append(.object(f)) }
        }
        return try planWrites(snap, fixes)
    }

    /// The node's state after these writes, as far as we can tell without the radio (used to preview
    /// "what will change" and in tests).
    public static func applying(_ writes: [AdminMessage], to snap: EFSnapshot) -> EFSnapshot {
        var s = snap
        for w in writes {
            switch w.payloadVariant {
            case .setChannel(let c): s.channels[Int(c.index)] = c
            case .setConfig(let c):
                switch c.payloadVariant {
                case .lora(let v): s.lora = v
                case .device(let v): s.device = v
                case .position(let v): s.position = v
                case .display(let v): s.display = v
                case .network(let v): s.network = v
                default: break
                }
            case .setModuleConfig(let m):
                switch m.payloadVariant {
                case .telemetry(let v): s.telemetry = v
                case .mqtt(let v): s.mqtt = v
                case .storeForward(let v): s.storeForward = v
                case .neighborInfo(let v): s.neighborInfo = v
                case .externalNotification(let v): s.externalNotification = v
                default: break
                }
            default: break
            }
        }
        return s
    }
}

extension JSONValue {
    static func number(_ i: Int32) -> JSONValue { .number(Double(i)) }
}
