import Foundation
import MeshtasticProtos

/// Everything the radio told us, typed. Filled by the want_config download and kept current by
/// packets and admin replies afterwards.
public struct RadioState: Sendable {
    public var myInfo: MyNodeInfo?
    public var metadata: DeviceMetadata?
    /// Every radio this one knows, by node number (includes our own).
    public var nodes: [UInt32: NodeInfo] = [:]
    /// Channel slots 0-7 as the radio reported them (missing = never reported).
    public var channels: [Int: Channel] = [:]
    public var config = LocalConfig()
    public var moduleConfig = LocalModuleConfig()
    /// Set when the config download finished.
    public var configComplete = false
    /// When a packet or node update last arrived from the radio.
    public var lastActivity: Date?
    /// Who is in the squad by what was heard on the squad channel (kept across reconnects; the app persists it).
    public var roster = SquadRoster()

    public init() {}

    /// Tie the roster to the squad now on the radio (joining another squad starts a new one).
    public mutating func followSquad() {
        if configComplete || channels.count >= 8 { roster.follow(squadID: squadChannel.map(SquadRoster.id(of:))) }
    }

    /// Put a channel in its slot. A channel with an index outside 0...7 is dropped (a hostile or broken packet;
    /// as a key it would sort first and become the squad, and later UInt32(index) conversions would trap).
    @discardableResult
    mutating func put(channel c: Channel) -> Bool {
        guard c.slot != nil else { return false }
        channels[Int(c.index)] = c
        followSquad()
        return true
    }

    public var myNodeNum: UInt32? { myInfo.map(\.myNodeNum) }
    public var me: NodeInfo? { myNodeNum.flatMap { nodes[$0] } }
    public var firmwareVersion: String? { metadata?.firmwareVersion }
    public var hwModel: HardwareModel? {
        if let m = metadata?.hwModel, m != .unset { return m }
        if let u = me?.user, u.hwModel != .unset { return u.hwModel }
        return nil
    }
    public var longName: String { me?.user.longName ?? "" }
    public var shortName: String { me?.user.shortName ?? "" }

    /// Channels in slot order (only those reported).
    public var channelList: [Channel] { channels.keys.sorted().compactMap { channels[$0] } }

    /// Other radios, most recently heard first.
    public var otherNodes: [NodeInfo] {
        nodes.values.filter { $0.num != myNodeNum }.sorted { $0.lastHeard > $1.lastHeard }
    }

    mutating func apply(config c: Config) {
        switch c.payloadVariant {
        case .device(let v): config.device = v
        case .position(let v): config.position = v
        case .power(let v): config.power = v
        case .network(let v): config.network = v
        case .display(let v): config.display = v
        case .lora(let v): config.lora = v
        case .bluetooth(let v): config.bluetooth = v
        case .security(let v): config.security = v
        default: break
        }
    }

    mutating func apply(moduleConfig m: ModuleConfig) {
        switch m.payloadVariant {
        case .mqtt(let v): moduleConfig.mqtt = v
        case .serial(let v): moduleConfig.serial = v
        case .externalNotification(let v): moduleConfig.externalNotification = v
        case .storeForward(let v): moduleConfig.storeForward = v
        case .rangeTest(let v): moduleConfig.rangeTest = v
        case .telemetry(let v): moduleConfig.telemetry = v
        case .cannedMessage(let v): moduleConfig.cannedMessage = v
        case .audio(let v): moduleConfig.audio = v
        case .remoteHardware(let v): moduleConfig.remoteHardware = v
        case .neighborInfo(let v): moduleConfig.neighborInfo = v
        case .ambientLighting(let v): moduleConfig.ambientLighting = v
        case .detectionSensor(let v): moduleConfig.detectionSensor = v
        case .paxcounter(let v): moduleConfig.paxcounter = v
        default: break
        }
    }

    mutating func touchNode(_ num: UInt32, channel: UInt32? = nil, at date: Date = Date()) {
        var n = nodes[num] ?? { var x = NodeInfo(); x.num = num; return x }()
        n.lastHeard = Safe.epoch(date)
        if let channel { n.channel = channel }
        nodes[num] = n
    }
}

/// Plain-words position of a radio, decoded.
public struct RadioPosition: Sendable, Hashable, Codable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Int32?
    /// Precision bits as sent (32 = exact; 19 = the forest-chat ~90 m cell).
    public var precisionBits: UInt32
    public var time: Date?

    public init(latitude: Double, longitude: Double, altitude: Int32? = nil, precisionBits: UInt32 = 32, time: Date? = nil) {
        self.latitude = latitude; self.longitude = longitude; self.altitude = altitude
        self.precisionBits = precisionBits; self.time = time
    }

    public static func isOnEarth(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180 && (latitude != 0 || longitude != 0)
    }

    /// The protobuf Position for this spot (nil when it isn't a real place).
    public func protobuf() -> Position? {
        guard RadioPosition.isOnEarth(latitude: latitude, longitude: longitude),
              let la = Safe.e7(latitude), let lo = Safe.e7(longitude) else { return nil }
        var q = Position()
        q.latitudeI = la; q.longitudeI = lo
        if let altitude { q.altitude = altitude }
        q.precisionBits = precisionBits
        if let time { q.time = Safe.epoch(time) }
        return q
    }

    public init?(_ p: Position) {
        guard p.hasLatitudeI, p.hasLongitudeI, p.latitudeI != 0 || p.longitudeI != 0 else { return nil }
        latitude = Double(p.latitudeI) / 1e7
        longitude = Double(p.longitudeI) / 1e7
        // A stranger's latitude_i of 2 147 483 647 is 214.7 degrees: no such place (CLLocation says "0 ft").
        guard RadioPosition.isOnEarth(latitude: latitude, longitude: longitude) else { return nil }
        altitude = p.hasAltitude ? p.altitude : nil
        precisionBits = p.precisionBits
        time = p.time > 0 ? Date(timeIntervalSince1970: TimeInterval(p.time)) : nil
    }
}

extension NodeInfo {
    public var radioPosition: RadioPosition? { hasPosition ? RadioPosition(position) : nil }
    public var lastHeardDate: Date? { lastHeard > 0 ? Date(timeIntervalSince1970: TimeInterval(lastHeard)) : nil }
    /// The name people see: long name, else short name, else the !hex id.
    /// Cleaned of hidden characters (bidi overrides, zero-width, controls) and clipped: names come from strangers.
    public var displayName: String {
        let long = DisplayText.clean(user.longName, maxBytes: NodeInfo.nameShownBytes)
        if !long.isEmpty { return long }
        let short = DisplayText.clean(user.shortName, maxBytes: 8)
        if !short.isEmpty { return short }
        return String(format: "!%08x", num)
    }
    /// mesh.options allows a 39-byte long name; a stranger can send more.
    public static let nameShownBytes = 39
}

/// Names for app code that doesn't import MeshtasticProtos (whose `Group`/`Map` clash with SwiftUI).
public typealias RadioNode = NodeInfo
public typealias RadioChannel = Channel

extension NodeInfo {
    /// First letter for the map dot (A-Z/0-9 so the bundled fonts always have it).
    public var initial: String {
        let src = user.longName.isEmpty ? user.shortName : user.longName
        if let c = src.uppercased().first(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) { return String(c) }
        return "?"
    }
}

import SwiftProtobuf

extension RadioState {
    /// The radio's settings as readable JSON (Advanced, "raw settings"). Channel keys are left out.
    public func settingsJSON() -> String {
        var opts = JSONEncodingOptions()
        opts.preserveProtoFieldNames = false
        func obj(_ m: some SwiftProtobuf.Message) -> Any {
            guard let s = try? m.jsonString(options: opts), let d = s.data(using: .utf8) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: d)) ?? [:]
        }
        var chans: [Any] = []
        for c in channelList where c.role != .disabled {
            var c2 = c
            c2.settings.psk = Data()
            chans.append(obj(c2))
        }
        let all: [String: Any] = [
            "firmware": firmwareVersion ?? "", "config": obj(config), "moduleConfig": obj(moduleConfig),
            "channels(keys hidden)": chans, "owner": me.map { obj($0.user) } ?? [:],
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}
