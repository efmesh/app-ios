import Foundation
import EFMeshKit
import MeshtasticProtos

/// "How busy are the stages?" (efmesh-app spec/BUSY.md): the shared vectors (EFMeshKit/Vectors/busy.json, byte-identical
/// to spec/vectors/busy.json), the real map package's busy files and the words, same checks as Android's BusyTest.
func busyTests() {
    section("stage busy estimate (spec/BUSY.md)")
    guard let d = FileManager.default.contents(atPath: "\(defaultVectorDir)/busy.json"),
          let v = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let bo = v["busy"] as? [String: Any], let areas = BusyAreas.parse(bo),
          let cases = v["cases"] as? [[String: Any]], let margins = v["margins"] as? [[String: Any]] else {
        check(false, "Vectors/busy.json readable"); return
    }
    check(cases.count >= 25, "at least 25 shared cases", "\(cases.count)")
    func int64(_ x: Any?) -> Int64? { (x as? NSNumber)?.int64Value }
    func dbl(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }
    for c in cases {
        let name = c["name"] as? String ?? "?"
        let radios = (c["nodes"] as? [[String: Any]] ?? []).map { n in
            BusyRadio(lat: dbl(n["lat"]), lon: dbl(n["lon"]), precisionBits: (n["precisionBits"] as? NSNumber)?.intValue ?? 0,
                      heardMs: int64(n["heardMs"]), positionMs: int64(n["positionMs"]), role: (n["role"] as? NSNumber)?.intValue ?? 0)
        }
        let got = Busy.estimate(areas, radios: radios, nowMs: int64(c["nowMs"]) ?? 0)
        let want = c["expect"] as? [String: Any] ?? [:]
        eq(got.anyHeard, want["anyHeard"] as? Bool ?? !got.anyHeard, "\(name): anyHeard")
        let ws = (want["stages"] as? [[String: Any]] ?? []).map { "\($0["id"] as? String ?? "")=\($0["level"] as? String ?? "")" }
        eq(got.levels.map { "\($0.stage.id)=\($0.level.rawValue)" }, ws, "\(name): levels")
    }
    for m in margins {
        let pb = (m["precisionBits"] as? NSNumber)?.intValue ?? -1
        let got = Busy.marginM(precisionBits: pb, lat: dbl(m["lat"]) ?? 0, rule: areas.rule)
        if let want = dbl(m["marginM"]) { check(got != nil && abs(got! - want) < 0.01, "margin at \(pb) bits", "got \(String(describing: got)), want \(want)") }
        else { check(got == nil, "\(pb) bits is too rough", "got \(String(describing: got))") }
    }

    // A node list entry: the later of last heard and the position time, its role and its precision.
    var n = NodeInfo(); n.num = 1; n.lastHeard = 3
    var p = Position(); p.latitudeI = 435200000; p.longitudeI = -863700000; p.precisionBits = 19; p.time = 5
    n.position = p; var u = User(); u.role = .router; n.user = u
    eq(Busy.radio(n), BusyRadio(lat: 43.52, lon: -86.37, precisionBits: 19, heardMs: 5000, positionMs: 5000, role: 2), "node list entry -> radio")
    n.lastHeard = 9
    eq(Busy.radio(n), BusyRadio(lat: 43.52, lon: -86.37, precisionBits: 19, heardMs: 9000, positionMs: 5000, role: 2), "heard since: position keeps its age")
    eq(Busy.radio(NodeInfo()).heardMs, nil, "never heard: no time")

    // The card's states.
    eq(BusyView.of(nil, nodes: [], connected: true, now: Date()), .noStages, "no busy file: no stages")
    eq(BusyView.of(BusyAreas(year: 2027, placeholder: true, rule: areas.rule, stages: []), nodes: [], connected: true, now: Date()), .noStages, "2027: no stages yet")
    eq(BusyView.of(areas, nodes: [], connected: false, now: Date()), .notConnected, "not connected, nothing heard")
    eq(BusyView.of(areas, nodes: [], connected: true, now: Date()), .nothingHeard(areas.rule), "connected, nothing heard")
    let now = Date(timeIntervalSince1970: 1_783_000_000)
    let crowd = busyCrowd(areas, ["t-square": 30], now: now)
    if case let .levels(r, _, placeholder, oldData, carried) = BusyView.of(areas, nodes: crowd, connected: false, now: now) {
        eq(r.level(of: "t-square"), .busy, "30 radios at the square: busy")
        eq(r.level(of: "t-little"), .few, "none at the little stage: not sure")
        check(oldData && placeholder && carried == nil, "old data + placeholder flags, not carried")
    } else { check(false, "levels with a crowd") }

    // The real package: every 2026 stage, none yet for 2027 (read from the efmesh-app checkout next to this repo).
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("efmesh-app")
    if let d26 = FileManager.default.contents(atPath: root.appendingPathComponent("map/package/years/2026/busy.json").path), let y26 = BusyAreas.parse(data: d26),
       let d27 = FileManager.default.contents(atPath: root.appendingPathComponent("map/package/years/2027/busy.json").path), let y27 = BusyAreas.parse(data: d27) {
        eq(y26.stages.count, 11, "2026: 11 stages")
        check(y26.placeholder, "2026 levels marked placeholder")
        eq(y27.stages, y26.stages, "2027 carries the 2026 stages")
        check(y27.carried && y27.stagesFrom == 2026 && !y26.carried, "2027 marked as the 2026 layout")
        if case let .levels(_, _, _, _, from) = BusyView.of(y27, nodes: busyCrowd(y27, ["2026-tripolee": 30], now: now), connected: true, now: now) {
            eq(from, 2026, "card caveat: 2026 layout")
        } else { check(false, "2027 levels") }
    } else { check(false, "map package busy files readable") }

    // Same words as spec/BUSY.md (and so as Android).
    if let md = try? String(contentsOf: root.appendingPathComponent("spec/BUSY.md"), encoding: .utf8) {
        let words = [BusyWords.button, BusyWords.buttonSpoken, BusyWords.title, BusyWords.subtitle, BusyWords.footnote(areas.rule), BusyWords.tuning,
                     BusyWords.noStages, BusyWords.carried(2026), BusyWords.notConnected, BusyWords.nothingHeard(areas.rule), BusyWords.oldData, BusyWords.fewDetail,
                     BusyWords.placeAbout] + BusyLevel.allCases.map(\.words)
        for w in words { check(md.contains(w), "in spec/BUSY.md: \(w)") }
    } else { check(false, "spec/BUSY.md readable") }

    // The report holds levels only: never who, never how many.
    let r = Busy.estimate(areas, nodes: busyCrowd(areas, ["t-square": 12], now: now), now: now)
    eq(Mirror(reflecting: r).children.compactMap(\.label).sorted(), ["anyHeard", "levels"], "report fields")
}

/// count radios at the middle of each stage's area (exact positions, heard a minute ago): fixtures for tests and screenshots.
func busyCrowd(_ areas: BusyAreas, _ count: [String: Int], now: Date) -> [NodeInfo] {
    var num: UInt32 = 0x5000_0001
    var out: [NodeInfo] = []
    for s in areas.stages {
        let ring = s.area.dropLast()
        let lat = ring.map(\.lat).reduce(0, +) / Double(ring.count), lon = ring.map(\.lon).reduce(0, +) / Double(ring.count)
        for i in 0..<(count[s.id] ?? 0) {
            var n = NodeInfo(); n.num = num; num += 1
            var p = Position(); p.latitudeI = Int32((lat + Double(i) * 1e-6) * 1e7); p.longitudeI = Int32(lon * 1e7); p.precisionBits = 32
            p.time = UInt32(now.timeIntervalSince1970 - 60)
            n.position = p; n.lastHeard = UInt32(now.timeIntervalSince1970 - 60)
            var u = User(); u.longName = "Radio \(i)"; n.user = u
            out.append(n)
        }
    }
    return out
}
