import Foundation
import MeshtasticProtos
import SwiftProtobuf

/// What the EF rules look at: the same shape as efmesh-setup's snapshot (client.js readSnapshot),
/// typed. Built from a live RadioState, or decoded from a test vector.
public struct EFSnapshot: Sendable {
    public var firmwareVersion: String?
    public var hwModel: Int?
    /// From DeviceMetadata.hasWifi; nil when the radio didn't say (then the board list decides).
    public var hasWifi: Bool?
    public var lora = Config.LoRaConfig()
    public var device = Config.DeviceConfig()
    public var position = Config.PositionConfig()
    public var display = Config.DisplayConfig()
    public var network = Config.NetworkConfig()
    public var telemetry = ModuleConfig.TelemetryConfig()
    public var mqtt = ModuleConfig.MQTTConfig()
    public var storeForward = ModuleConfig.StoreForwardConfig()
    public var neighborInfo = ModuleConfig.NeighborInfoConfig()
    public var externalNotification = ModuleConfig.ExternalNotificationConfig()
    /// Slots by index; a missing slot is like the JS sparse array hole.
    public var channels: [Int: Channel] = [:]

    public init() {}

    public init(_ s: RadioState) {
        firmwareVersion = s.firmwareVersion
        hwModel = s.hwModel.map { $0.rawValue }
        hasWifi = s.metadata.map(\.hasWifi_p)
        lora = s.config.lora
        device = s.config.device
        position = s.config.position
        display = s.config.display
        network = s.config.network
        telemetry = s.moduleConfig.telemetry
        mqtt = s.moduleConfig.mqtt
        storeForward = s.moduleConfig.storeForward
        neighborInfo = s.moduleConfig.neighborInfo
        externalNotification = s.moduleConfig.externalNotification
        channels = s.channels
    }

    /// Channels in index order (JS `snap.channels` without holes).
    public var channelList: [Channel] { channels.keys.sorted().compactMap { channels[$0] } }
}

// MARK: JSON overlay (the JS `{ ...current, ...fix }` on a protobuf section)

enum ProtoJSON {
    static let enc: JSONEncodingOptions = {
        var o = JSONEncodingOptions()
        o.alwaysPrintEnumsAsInts = true
        return o
    }()

    static func object<M: SwiftProtobuf.Message>(_ m: M) -> [String: JSONValue] {
        guard let s = try? m.jsonString(options: enc), let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o.mapValues(JSONValue.init(any:))
    }

    static func message<M: SwiftProtobuf.Message>(_ o: [String: JSONValue], as: M.Type) throws -> M {
        let d = try JSONSerialization.data(withJSONObject: o.mapValues(\.any))
        var opts = JSONDecodingOptions()
        opts.ignoreUnknownFields = true
        return try M(jsonUTF8Data: d, options: opts)
    }

    /// Overlay `vals` on `m`: the fields named are replaced, the rest kept.
    static func overlay<M: SwiftProtobuf.Message>(_ m: M, _ vals: [String: JSONValue]) -> M {
        var o = object(m)
        for (k, v) in vals { o[k] = v }
        return (try? message(o, as: M.self)) ?? m
    }
}
