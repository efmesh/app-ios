import Foundation
import EFMeshKit
import MeshtasticProtos
import SwiftProtobuf

// The shared EF vectors (efmesh-app spec/vectors, generated from efmesh-setup itself). Copied
// byte-identical into EFMeshKit/Vectors; see spec/VECTORS.md for the format.

let defaultVectorDir: String = {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Vectors").path
}()

func load(_ dir: String, _ name: String) -> JSONValue? {
    guard let d = FileManager.default.contents(atPath: "\(dir)/\(name)") else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: d)
}

func proto<M: SwiftProtobuf.Message>(_ v: JSONValue?, _ t: M.Type) throws -> M {
    guard let v else { return M() }
    return try M(jsonString: v.description)
}

/// A vector snapshot -> EFSnapshot (missing section = defaults; channel element i = index i).
func snapshot(_ j: JSONValue) throws -> EFSnapshot {
    var s = EFSnapshot()
    s.firmwareVersion = j["firmwareVersion"]?.string
    s.hwModel = j["hwModel"]?.int
    s.hasWifi = j["hasWifi"]?.bool
    s.lora = try proto(j["lora"], Config.LoRaConfig.self)
    s.device = try proto(j["device"], Config.DeviceConfig.self)
    s.position = try proto(j["position"], Config.PositionConfig.self)
    s.display = try proto(j["display"], Config.DisplayConfig.self)
    s.network = try proto(j["network"], Config.NetworkConfig.self)
    s.telemetry = try proto(j["telemetry"], ModuleConfig.TelemetryConfig.self)
    s.mqtt = try proto(j["mqtt"], ModuleConfig.MQTTConfig.self)
    s.storeForward = try proto(j["storeForward"], ModuleConfig.StoreForwardConfig.self)
    s.neighborInfo = try proto(j["neighborInfo"], ModuleConfig.NeighborInfoConfig.self)
    s.externalNotification = try proto(j["externalNotification"], ModuleConfig.ExternalNotificationConfig.self)
    for (i, c) in (j["channels"]?.array ?? []).enumerated() {
        if case .null = c { continue }
        var ch = try proto(c, Channel.self)
        if c["index"] == nil { ch.index = Int32(i) }
        s.channels[Int(ch.index)] = ch
    }
    return s
}

func b64(_ v: JSONValue?) -> Data? { v?.string.flatMap { try? B64.decode($0) } }

func vectorTests(_ dir: String) {
    section("vectors: rules")
    guard let rules = load(dir, "rules.json"), let checker = load(dir, "checker.json"),
          let profile = load(dir, "profile.json"), let squad = load(dir, "squad.json") else {
        check(false, "vector files load", dir); return
    }
    let c = rules["constants"]!
    eq(c["EF"]?["buildVersion"]?.string, EF.buildVersion, "buildVersion")
    eq(c["EF"]?["floor"]?.string, EF.floor, "floor")
    eq(c["EF"]?["preset"]?.int, EF.preset.rawValue, "preset")
    eq(c["EF"]?["region"]?.int, EF.region.rawValue, "region")
    eq(c["EF"]?["forestChatKeyB64"]?.string, EF.forestChatKeyB64, "forest-chat key")
    eq(c["EF"]?["publicNames"]?.array?.compactMap(\.string), EF.publicNames, "EF public names")
    eq(c["EF"]?["publicPrecisionMax"]?.int, Int(EF.publicPrecisionMax), "public precision max")
    eq(c["PUBLIC_NAMES"]?.array?.compactMap(\.string), Squad.publicNames, "PUBLIC_NAMES")
    eq(c["NAME_MAX_BYTES"]?.int, Squad.nameMaxBytes, "NAME_MAX_BYTES")
    eq(c["PLACEHOLDER_NAME"]?.string, Squad.placeholderName, "PLACEHOLDER_NAME")
    eq(c["PLACEHOLDER_KEY_B64"]?.string, Squad.placeholderKeyB64, "PLACEHOLDER_KEY_B64")
    eq(c["FOREST_CHAT_KEY_B64"]?.string, Squad.forestChatKeyB64, "FOREST_CHAT_KEY_B64")
    eq(c["FOREST_CHAT_PRECISION"]?.int, Int(Squad.forestChatPrecision), "FOREST_CHAT_PRECISION")
    eq(c["URL_PREFIX"]?.string, Squad.urlPrefix, "URL_PREFIX")
    for v in rules["classify"]?.array ?? [] {
        let ch = try! proto(v["channel"], Channel.self)
        eq(EF.classify(ch).rawValue, v["expect"]?.string ?? "?", "classify \(v["channel"]?["settings"]?["name"]?.string ?? "")")
    }
    func sign(_ x: Int?) -> JSONValue { x.map { .number(Double($0 == 0 ? 0 : ($0 < 0 ? -1 : 1))) } ?? .null }
    for v in rules["versions"]?.array ?? [] {
        let ver = v["version"]?.string
        let e = v["expect"]!
        let parsed: JSONValue = EF.parseVersion(ver).map { .array($0.map { .number(Double($0)) }) } ?? .null
        eq(parsed, e["parsed"] ?? .null, "parse \(ver ?? "nil")")
        eq(sign(EF.cmpVersion(ver, EF.buildVersion)), e["vsBuild"] ?? .null, "vs build \(ver ?? "nil")")
        eq(sign(EF.cmpVersion(ver, EF.floor)), e["vsFloor"] ?? .null, "vs floor \(ver ?? "nil")")
        eq(sign(EF.cmpVersion(ver, "3.0.0")), e["vs3"] ?? .null, "vs 3 \(ver ?? "nil")")
        eq(EF.isEfBuild(ver), e["isEfBuild"]?.bool ?? false, "isEfBuild \(ver ?? "nil")")
    }
    for v in rules["wifi"]?.array ?? [] {
        let s = try! snapshot(v["snapshot"]!)
        eq(EF.wifiSet(s), v["expect"]?["wifiSet"]?.bool ?? false, "wifiSet \(v["snapshot"]!)")
        eq(EF.noWifi(s), v["expect"]?["noWifi"]?.bool ?? false, "noWifi \(v["snapshot"]!)")
    }

    section("vectors: checker")
    let known = Set(checker["findingIds"]?.array?.compactMap(\.string) ?? [])
    var seen = Set<String>()
    for v in checker["cases"]?.array ?? [] {
        let name = v["name"]?.string ?? "?"
        guard let s = try? snapshot(v["snapshot"]!) else { check(false, "snapshot \(name)"); continue }
        let opt = v["options"]?["sharingOptIn"]?.bool ?? true
        let got = EF.check(s, sharingOptIn: opt)
        let want = v["expect"]?["findings"]?.array ?? []
        let g = got.map { "\($0.sev.rawValue) \($0.id) \($0.fix?.description ?? "null")" }
        let w = want.map { "\($0["sev"]?.string ?? "") \($0["id"]?.string ?? "") \(($0["fix"] ?? .null).description)" }
        check(g == w, "case \(name)", "\ngot  \(g)\nwant \(w)")
        for f in got { seen.insert(f.id.replacingOccurrences(of: #"-\d+$"#, with: "", options: .regularExpression)) }
    }
    eq(seen, known, "every finding id produced")

    section("vectors: profile")
    for row in profile["profileTable"]?.array ?? [] {
        let mine = Profile.rows.first { $0.id == row["id"]?.string }
        check(mine != nil && mine!.section == row["section"]?.string && JSONValue.object(mine!.values) == row["values"], "profile row \(row["id"]?.string ?? "?")")
    }
    for v in profile["cases"]?.array ?? [] {
        let name = v["name"]?.string ?? "?"
        guard let s = try? snapshot(v["snapshot"]!) else { check(false, "snapshot \(name)"); continue }
        let o = v["options"]
        let sq = o?["squad"].flatMap { j -> SquadInfo? in
            guard let n = j["name"]?.string, let k = b64(j["keyBytes"]) else { return nil }
            return SquadInfo(name: n, keyBytes: k)
        }
        let sharing = o?["sharing"]?.bool ?? true
        guard let plan = try? Profile.planEfSetup(s, squad: sq, sharing: sharing) else { check(false, "plan \(name)"); continue }
        let e = v["expect"]!
        let want = (e["writes"]?.array ?? []).compactMap { b64($0["adminB64"]).flatMap { try? AdminMessage(serializedBytes: $0) } }
        eq(plan.writes.count, want.count, "\(name): write count")
        for (i, (a, b)) in zip(plan.writes, want).enumerated() {
            check(a == b, "\(name): write \(i)", "\ngot  \((try? a.jsonString()) ?? "")\nwant \((try? b.jsonString()) ?? "")")
        }
        let layout = plan.layout.map { JSONValue.object(["name": .string($0.name), "label": .string($0.label), "position": .string($0.position)]) }
        eq(JSONValue.array(layout), e["layout"] ?? .null, "\(name): layout")
        eq(plan.kept, e["kept"]?.array?.compactMap(\.string) ?? [], "\(name): kept")
        eq(plan.dropped, e["dropped"]?.array?.compactMap(\.string) ?? [], "\(name): dropped")
        eq(plan.gateway, e["gateway"]?.bool ?? false, "\(name): gateway")
        let after = EF.check(Profile.applying(plan.writes, to: s), sharingOptIn: sharing).map(\.id)
        eq(after, e["findingsAfter"]?.array?.compactMap(\.string) ?? [], "\(name): findings after")
    }

    section("vectors: squad")
    for v in squad["names"]?.array ?? [] {
        let r = Squad.checkName(v["name"]?.string, previouslyTyped: v["options"]?["previouslyTyped"]?.string)
        let e = v["expect"]!
        check(r.ok == e["ok"]?.bool && r.errors.count == e["errors"]?.array?.count && r.warnings.count == e["warnings"]?.array?.count,
              "name \(v["name"]?.description ?? "")", "got \(r)")
    }
    for v in squad["keys"]?.array ?? [] {
        let r = Squad.checkKey(v["text"]?.string)
        let e = v["expect"]!
        check(r.ok == e["ok"]?.bool && r.errors.count == e["errors"]?.array?.count && r.warnings.count == e["warnings"]?.array?.count,
              "key \(v["text"]?.description ?? "")", "got \(r)")
        if let want = e["bytes"]?.string { eq(r.bytes.map(B64.encode), want, "key bytes \(want)") }
    }
    for v in squad["inviteUrls"]?.array ?? [] {
        let sq = SquadInfo(name: v["name"]?.string ?? "", keyBytes: b64(v["keyBytes"]) ?? Data())
        eq(Squad.inviteURL(sq), v["expect"]?["url"]?.string ?? "", "invite \(sq.name)")
    }
    for v in squad["setupUrls"]?.array ?? [] {
        let i = v["input"]
        let sq: SquadInfo? = b64(i?["squadKey"]).map { SquadInfo(name: i?["squadName"]?.string ?? Squad.placeholderName, keyBytes: $0) }
        // A name with no key is not a case the app makes (the QR then carries the sample key).
        if sq == nil, i?["squadName"] != nil { continue }
        eq(Squad.efSetupURL(squad: sq), v["expect"]?["url"]?.string ?? "", "setup url \(i?.description ?? "")")
    }
    for v in squad["links"]?.array ?? [] {
        let r = Squad.squadsFromLink(v["text"]?.string)
        let e = v["expect"]!
        let squads = (e["squads"]?.array ?? []).map { SquadInfo(name: $0["name"]?.string ?? "", keyBytes: b64($0["keyBytes"]) ?? Data()) }
        let addOK = e["add"] == nil || e["add"] == .null ? r.add == nil || !r.ok : r.add == e["add"]?.bool
        check(r.ok == e["ok"]?.bool && r.squads == squads && r.errors.count == e["errors"]?.array?.count && addOK,
              "link \(String((v["text"]?.string ?? "").prefix(50)))", "got \(r) want \(e)")
    }
    for v in squad["slots"]?.array ?? [] {
        let s = try! snapshot(v["snapshot"]!)
        let e = v["expect"]!
        eq(Squad.pickSlot(s), e["slot"]?.int, "slot \(v["name"]?.string ?? "")")
        eq(Squad.shareCandidates(s).map { Int($0.index) }, e["shareCandidates"]?.array?.compactMap(\.int) ?? [], "share \(v["name"]?.string ?? "")")
    }
    for v in squad["squadWrites"]?.array ?? [] {
        let w = Squad.write(index: v["index"]?.int ?? 0, squad: SquadInfo(name: v["name"]?.string ?? "", keyBytes: b64(v["keyBytes"]) ?? Data()))
        let want = b64(v["expect"]?["adminB64"]).flatMap { try? AdminMessage(serializedBytes: $0) }
        check(w == want, "squad write \(v["index"]?.int ?? -1)")
    }
}
