import Foundation
import CoreLocation
import EFMeshKit

/// The bundled venue map package (efmesh-app map/package): styles with efmap:// swapped for the bundle
/// folder, the manifest, and the places for search.
enum MapPackage {
    static var folder: URL? { Bundle.main.url(forResource: "MapPackage", withExtension: nil) }

    static var manifest: [String: Any] {
        guard let f = folder, let d = try? Data(contentsOf: f.appendingPathComponent("manifest.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    static var center: CLLocationCoordinate2D {
        let c = manifest["center"] as? [Double] ?? [-86.3665, 43.5205]
        return CLLocationCoordinate2D(latitude: c[1], longitude: c[0])
    }
    static var defaultZoom: Double { (manifest["zoom"] as? [String: Double])?["default"] ?? 14.6 }
    static var bounds: (w: Double, s: Double, e: Double, n: Double) {
        let b = manifest["bounds_wsen"] as? [Double] ?? [-86.395, 43.508, -86.34, 43.556]
        return (b[0], b[1], b[2], b[3])
    }
    static var attribution: String {
        manifest["attribution"] as? String ?? "© OpenStreetMap contributors (ODbL). Fonts: Noto Sans (SIL OFL 1.1)."
    }
    /// The festival year the bundled styles show (style metadata "efmap:year", map/LAYERS.md).
    static var year: String {
        guard let f = folder, let d = try? Data(contentsOf: f.appendingPathComponent("style-day.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let m = o["metadata"] as? [String: Any] else { return "" }
        if let y = m["efmap:year"] as? String { return y }
        if let y = m["efmap:year"] as? Int { return String(y) }
        return ""
    }
    /// "Map: 2026 layout": the year is the site plan's (PARITY-REVIEW S35, as Android).
    static var yearWords: String { year.isEmpty ? "Map: draft" : "Map: \(year) layout" }

    /// A style with its efmap:// URLs pointing into the bundle, written to a temp file for MapLibre.
    static func styleURL(night: Bool) -> URL? {
        guard let f = folder else { return nil }
        let name = night ? "style-night.json" : "style-day.json"
        guard var s = try? String(contentsOf: f.appendingPathComponent(name), encoding: .utf8) else { return nil }
        s = s.replacingOccurrences(of: "efmap://", with: f.absoluteString.hasSuffix("/") ? f.absoluteString : f.absoluteString + "/")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("efmesh-\(name)")
        try? s.write(to: out, atomically: true, encoding: .utf8)
        return out
    }
}

/// A named place on the map (for search and the place card).
struct Place: Identifiable, Hashable {
    var id: String { "\(kind):\(name):\(coordinate.latitude),\(coordinate.longitude)" }
    let name: String
    let kind: String
    let coordinate: CLLocationCoordinate2D
    let note: String?
    /// The layer group it is drawn in ("toilets"), from the search index.
    var group: String = ""

    static func == (a: Place, b: Place) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var kindWords: String { MapLayers.kindWords(kind) }

    /// The search index for the bundled year (map/LAYERS.md "Search").
    static let all: [Place] = {
        guard let f = MapPackage.folder, !MapPackage.year.isEmpty,
              let d = try? Data(contentsOf: f.appendingPathComponent("years/\(MapPackage.year)/search-index.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let items = o["entries"] as? [[String: Any]] else { return [] }
        return items.compactMap { i in
            guard let n = i["name"] as? String, let c = i["lonlat"] as? [Double], c.count == 2 else { return nil }
            return Place(name: PlaceNames.clean(n), kind: i["category"] as? String ?? "place",
                         coordinate: CLLocationCoordinate2D(latitude: c[1], longitude: c[0]), note: nil,
                         group: i["group"] as? String ?? "")
        }
    }()

    static func nearest(_ kinds: [String], to l: CLLocation) -> Place? {
        all.filter { kinds.contains($0.kind) }.min { a, b in
            l.distance(from: CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude))
                < l.distance(from: CLLocation(latitude: b.coordinate.latitude, longitude: b.coordinate.longitude))
        }
    }

    static func centroid(_ g: [String: Any]) -> CLLocationCoordinate2D? {
        if g["type"] as? String == "Point", let c = g["coordinates"] as? [Double] { return .init(latitude: c[1], longitude: c[0]) }
        if g["type"] as? String == "Polygon", let rings = g["coordinates"] as? [[[Double]]], let r = rings.first, !r.isEmpty {
            let lat = r.map { $0[1] }.reduce(0, +) / Double(r.count), lon = r.map { $0[0] }.reduce(0, +) / Double(r.count)
            return .init(latitude: lat, longitude: lon)
        }
        return nil
    }

    /// Matches by name or kind, what a place is before what it is called ("water": drinking water before Waterpark
    /// Shuttle stop, UX-4 W4-12, PlaceSearch), nearest first within each (repeated names such as Restrooms: the
    /// closest one on top).
    static func search(_ q: String, near: CLLocation? = nil) -> [Place] {
        let t = q.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return near == nil ? all.sorted { $0.name < $1.name } : byDistance(all, near!) }
        // EFMeshKit.PlaceSearch: the app's search screen is also called PlaceSearch.
        let tiered: [(Place, Int)] = all.compactMap { (p: Place) -> (Place, Int)? in
            guard let tier = EFMeshKit.PlaceSearch.tier(name: p.name, kind: p.kindWords, query: t) else { return nil }
            return (p, tier)
        }
        guard let near else {
            return tiered.sorted { (a: (Place, Int), b: (Place, Int)) -> Bool in a.1 != b.1 ? a.1 < b.1 : a.0.name < b.0.name }.map { $0.0 }
        }
        func d(_ p: Place) -> Double { near.distance(from: CLLocation(latitude: p.coordinate.latitude, longitude: p.coordinate.longitude)) }
        let withDistance: [(Place, Int, Double)] = tiered.map { (x: (Place, Int)) -> (Place, Int, Double) in (x.0, x.1, d(x.0)) }
        return withDistance.sorted { (a: (Place, Int, Double), b: (Place, Int, Double)) -> Bool in a.1 != b.1 ? a.1 < b.1 : a.2 < b.2 }.map { $0.0 }
    }

    private static func byDistance(_ ps: [Place], _ near: CLLocation) -> [Place] {
        ps.map { ($0, near.distance(from: CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude))) }
            .sorted { $0.1 < $1.1 }.map { $0.0 }
    }
}

/// One search row: the nearest place of a name, and how many more share it (UX review 3 NEW-7).
struct SearchRow: Identifiable {
    let place: Place
    let more: Int
    var id: String { place.id }
    static func rows(_ q: String, near: CLLocation?) -> [SearchRow] {
        PlaceNames.fold(Place.search(q, near: near), name: \.name, kind: \.kind).map { SearchRow(place: $0.item, more: $0.more) }
    }
}

/// The layer chips. Each chip shows or hides a layer group: every style layer whose id starts with
/// `efm-<group>-` (map/LAYERS.md, a stable API), or named live layers for Squad.
struct LayerChip: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    /// Layer id prefix of the group ("efm-water-"), nil for live layers.
    let prefix: String?
    let layerIDs: [String]
}

enum MapLayers {
    static func group(_ g: String, _ title: String, _ icon: String) -> LayerChip {
        LayerChip(id: g, title: title, icon: icon, prefix: "efm-\(g)-", layerIDs: [])
    }
    static let chips: [LayerChip] = [
        group("stages", "Stages", "music.mic"),
        group("water", "Water", "drop.fill"),
        group("medical", "Medical", "cross.case.fill"),
        group("toilets", "Toilets", "toilet.fill"),
        group("food", "Food", "fork.knife"),
        group("info", "Info", "info.circle.fill"),
        group("camping", "Camping", "tent.fill"),
        group("art", "Art", "paintpalette.fill"),
        group("gates", "Gates", "door.left.hand.open"),
        group("transport", "Transport", "bus.fill"),
        LayerChip(id: "squad", title: "Squad", icon: "person.3.fill", prefix: nil, layerIDs: ["squad-dot", "squad-initial", "squad-label"]),
    ]

    static let squadLayerIDs: Set<String> = ["squad-dot", "squad-initial", "squad-label"]
    /// Tappable festival places: every efm- layer.
    static let placePrefix = "efm-"

    /// What a place kind is called: the shared table (efmesh-app map/package/place-kinds.json, in the map package)
    /// both apps read (PARITY-REVIEW S34), else its fallback rule.
    static let kinds: PlaceKinds? = {
        guard let f = MapPackage.folder, let d = try? Data(contentsOf: f.appendingPathComponent("place-kinds.json")) else { return nil }
        return PlaceKinds(json: d)
    }()

    static func kindWords(_ k: String) -> String { kinds?.words(k) ?? PlaceKinds.fallback(k) }
}
