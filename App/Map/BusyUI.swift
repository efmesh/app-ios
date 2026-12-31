import SwiftUI
import UIKit
import EFMeshKit

// "How busy are the stages?" (efmesh-app spec/BUSY.md): levels worked out on the phone from the radios it already
// hears (Kit Busy.swift), never counts or who; nothing sent. Mirrors Android screens/BusyUi.kt, same words.

extension MapPackage {
    /// The year's stage areas and levels (years/<year>/busy.json); nil when the package has none.
    static let busyAreas: BusyAreas? = {
        guard let f = folder, !year.isEmpty,
              let d = try? Data(contentsOf: f.appendingPathComponent("years/\(year)/busy.json")) else { return nil }
        return BusyAreas.parse(data: d)
    }()
}

/// The radios the estimate looks at: the node list the phone already holds. EFM_SCREEN=busy / busyplace adds Android's
/// screenshot crowd (one stage of each level) so the shots match screenshots/*/44-map-busy.png.
@MainActor func busyNodes(_ radio: RadioController, now: Date) -> [RadioNode] {
    let nodes = Array(radio.state.nodes.values)
    guard ["busy", "busyplace"].contains(DebugLaunch.screen ?? ""), let a = MapPackage.busyAreas else { return nodes }
    var out = nodes, num: UInt32 = 0x5000_0001
    let counts = ["2026-tripolee": 30, "2026-ranch-arena": 12, "2026-good-life-stage": 60, "2026-sherwood-court": 6, "2026-silent-disco": 3]
    for s in a.stages {
        let ring = s.area.dropLast()
        let lat = ring.map(\.lat).reduce(0, +) / Double(ring.count), lon = ring.map(\.lon).reduce(0, +) / Double(ring.count)
        for i in 0..<(counts[s.id] ?? 0) {
            var n = RadioNode(); n.num = num; num += 1
            n.position.latitudeI = Int32((lat + Double(i) * 1e-6) * 1e7); n.position.longitudeI = Int32(lon * 1e7); n.position.precisionBits = 32
            n.position.time = UInt32(now.timeIntervalSince1970 - 60); n.lastHeard = UInt32(now.timeIntervalSince1970 - 60)
            out.append(n)
        }
    }
    return out
}

extension BusyLevel {
    /// The level's colour. Always shown with its word: colour is extra, never alone.
    func color(_ p: Palette) -> Color {
        switch self {
        case .few: return p.secondary
        case .quiet: return p.good
        case .normal: return p.you
        case .busy: return p.warn
        case .packed: return p.bad
        }
    }
}

/// The level as a pill: a coloured dot and the word.
struct BusyPill: View {
    @Environment(\.palette) var p
    let level: BusyLevel
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(level.color(p)).frame(width: 10, height: 10).accessibilityHidden(true)
            Text(level.words).font(.subheadline.weight(.bold)).foregroundStyle(p.text).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .overlay(Capsule().stroke(level.color(p), lineWidth: 1.5))
    }
}

/// The card: the levels, or why there are none. Tap a stage to see it on the map.
struct BusySheet: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    let onStage: (BusyStage) -> Void

    /// Worked out each time the sheet draws; app.now ticks, so it refreshes while open. No packets.
    var view: BusyView {
        BusyView.of(MapPackage.busyAreas, nodes: busyNodes(radio, now: app.now), connected: radio.isConnected || radio.isDemo, now: app.now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(BusyWords.title).font(.title2.weight(.heavy)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                    Text(BusyWords.subtitle).font(.subheadline).foregroundStyle(p.secondary)
                }
                Spacer()
                CloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    switch view {
                    case .noStages: Text(BusyWords.noStages).font(.title3).foregroundStyle(p.text)
                    case .notConnected: Text(BusyWords.notConnected).font(.title3).foregroundStyle(p.text)
                    case .nothingHeard(let rule): Text(BusyWords.nothingHeard(rule)).font(.title3).foregroundStyle(p.text)
                    case .levels(let report, let rule, let placeholder, let oldData, let carriedFrom):
                        if let y = carriedFrom { Text(BusyWords.carried(y)).font(.subheadline.weight(.semibold)).foregroundStyle(p.text) }
                        if oldData { Text(BusyWords.oldData).font(.subheadline.weight(.semibold)).foregroundStyle(p.warn) }
                        ForEach(report.levels, id: \.stage.id) { row in
                            Button { onStage(row.stage) } label: {
                                HStack {
                                    Text(row.stage.name).font(.body).foregroundStyle(p.text).multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    BusyPill(level: row.level)
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(BusyWords.row(row.stage.name, row.level))
                            .accessibilityHint("Shows it on the map")
                        }
                        if report.levels.contains(where: { $0.level == .few }) {
                            Text("Not sure: " + BusyWords.fewDetail).font(.footnote).foregroundStyle(p.secondary)
                        }
                        Text(BusyWords.footnote(rule)).font(.footnote).foregroundStyle(p.secondary)
                        if placeholder { Text(BusyWords.tuning).font(.footnote).foregroundStyle(p.secondary) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.background.ignoresSafeArea())
    }
}

/// A stage's place card: "How busy: Busy" and "About, from radios near you." (nothing for other places).
struct BusyPlaceLine: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    let place: Place

    var level: BusyLevel? {
        guard place.kind == "stage" || place.kind == "stage_small", let a = MapPackage.busyAreas,
              case .levels(let r, _, _, _, _) = BusyView.of(a, nodes: busyNodes(radio, now: app.now), connected: radio.isConnected || radio.isDemo, now: app.now)
        else { return nil }
        return r.level(named: PlaceNames.clean(place.name)) ?? r.level(named: place.name)
    }

    var body: some View {
        if let l = level {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("How busy:").font(.body).foregroundStyle(p.text)
                    BusyPill(level: l)
                }
                Text(BusyWords.placeDetail(l)).font(.subheadline).foregroundStyle(p.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The levels as map labels under each stage, while the sheet is open (Android BUSY_LAYER). "Not sure" stays in the list only.
struct BusyLabel: Equatable {
    let lat: Double, lon: Double, word: String, colorHex: String
}

enum BusyLabels {
    static func of(_ view: BusyView, night: Bool) -> [BusyLabel] {
        guard case .levels(let r, _, _, _, _) = view else { return [] }
        let p = Palette(night: night)
        return r.levels.filter { $0.level != .few }.map {
            BusyLabel(lat: $0.stage.labelLat, lon: $0.stage.labelLon, word: $0.level.words, colorHex: hex($0.level.color(p)))
        }
    }

    static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    static func geoJSON(_ labels: [BusyLabel]) -> String {
        let feats = labels.map { l in
            #"{"type":"Feature","properties":{"label":"\#(l.word)","color":"\#(l.colorHex)"},"geometry":{"type":"Point","coordinates":[\#(l.lon),\#(l.lat)]}}"#
        }
        return #"{"type":"FeatureCollection","features":[\#(feats.joined(separator: ","))]}"#
    }
}
