import SwiftUI
import MapLibre
import CoreLocation
import EFMeshKit

/// A squad member as drawn on the map.
struct MapMember: Equatable {
    let num: UInt32
    let name: String
    let initial: String
    let coordinate: CLLocationCoordinate2D
    let ageText: String
    let stale: Bool
    static func == (a: MapMember, b: MapMember) -> Bool {
        a.num == b.num && a.name == b.name && a.ageText == b.ageText && a.stale == b.stale
            && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
}

/// MapLibre Native showing the bundled venue map, with the `you` and `squad` live layers.
struct VenueMap: UIViewRepresentable {
    let night: Bool
    let you: CLLocation?
    let members: [MapMember]
    let hiddenChips: Set<String>
    /// Set to move the camera there (search result, "center on me").
    let focus: CLLocationCoordinate2D?
    let focusToken: Int
    /// "Show them on the map": every one of these in view (UX review 3 NEW-8).
    var fitAll: [CLLocationCoordinate2D] = []
    var fitToken = 0
    let onMember: (UInt32) -> Void
    let onPlace: (Place) -> Void
    /// "Meet here": the squad's meeting point (or the one waiting on the confirm sheet), drawn as a pin.
    var meetPins: [MeetPin] = []
    /// "How busy?": each stage's level under it while the sheet is open (BusyUI.swift); empty otherwise.
    var busyLabels: [BusyLabel] = []
    /// What VoiceOver hears for the whole map: year, you, the squad, the meeting point (Kit AppWords.mapSummary).
    var meetSummary: String? = nil
    /// Long-press anywhere (Meet here), tap the pin, tap your own dot. Nil = not offered.
    var onLongPress: ((CLLocationCoordinate2D) -> Void)? = nil
    var onTapMeet: (() -> Void)? = nil
    var onTapYou: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let v = MLNMapView(frame: .zero, styleURL: MapPackage.styleURL(night: night))
        v.delegate = context.coordinator
        v.minimumZoomLevel = 12
        v.maximumZoomLevel = 19
        v.showsUserLocation = false
        v.allowsRotating = false
        v.allowsTilting = false
        v.logoView.isHidden = true
        // The attribution is shown as text on the map screen instead (map/INTEGRATION.md).
        v.attributionButton.isHidden = true
        // Keep "centre on" targets clear of the floating controls.
        v.automaticallyAdjustsContentInset = false
        v.contentInset = UIEdgeInsets(top: 170, left: 0, bottom: 60, right: 0)
        v.setCenter(MapPackage.center, zoomLevel: MapPackage.defaultZoom, animated: false)
        v.accessibilityLabel = "Festival map"
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        for g in v.gestureRecognizers ?? [] where g is UITapGestureRecognizer { tap.require(toFail: g) }
        v.addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.5
        v.addGestureRecognizer(press)
        context.coordinator.map = v
        context.coordinator.night = night
        return v
    }

    func updateUIView(_ v: MLNMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.night != night {
            c.night = night
            c.loaded = false
            v.styleURL = MapPackage.styleURL(night: night)
        }
        if c.loaded { c.refresh() }
        v.accessibilityLabel = meetSummary ?? "Festival map"
        if focusToken != c.focusToken, let f = focus {
            c.focusToken = focusToken
            v.setCenter(f, zoomLevel: max(v.zoomLevel, 16), animated: true)
        }
        if fitToken != c.fitToken, !fitAll.isEmpty {
            c.fitToken = fitToken
            if fitAll.count == 1 { v.setCenter(fitAll[0], zoomLevel: 16.5, animated: true) }
            else {
                let lats = fitAll.map(\.latitude), lons = fitAll.map(\.longitude)
                let b = MLNCoordinateBounds(sw: .init(latitude: lats.min()!, longitude: lons.min()!),
                                            ne: .init(latitude: lats.max()!, longitude: lons.max()!))
                v.setVisibleCoordinateBounds(b, edgePadding: UIEdgeInsets(top: 40, left: 40, bottom: 40, right: 40), animated: true, completionHandler: nil)
            }
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: VenueMap
        weak var map: MLNMapView?
        var loaded = false
        var night = false
        var focusToken = 0
        var fitToken = 0
        private var lastYou: CLLocation?
        private var lastMembers: [MapMember] = []
        private var lastHidden: Set<String>?
        private var lastPins: [MeetPin]?
        private var lastBusy: [BusyLabel]?
        static let busySource = "busy", busyLayer = "busy-level"
        static let meetSource = "meet", meetLayer = "meet-pin", meetImage = "efm-meet-pin"

        init(_ p: VenueMap) { parent = p; focusToken = p.focusToken; fitToken = p.fitToken }

        func mapView(_ v: MLNMapView, didFinishLoading style: MLNStyle) {
            loaded = true
            // Friend labels move to whichever side keeps them on screen and off each other.
            if let l = style.layer(withIdentifier: "squad-label") as? MLNSymbolStyleLayer {
                l.textVariableAnchor = NSExpression(forConstantValue: ["top", "bottom", "left", "right"])
                l.textRadialOffset = NSExpression(forConstantValue: 1.6)
                l.textJustification = NSExpression(forConstantValue: "auto")
            }
            addBusyLayer(style)
            addMeetLayer(style)
            lastYou = nil; lastMembers = []; lastHidden = nil; lastPins = nil; lastBusy = nil
            refresh(force: true)
        }

        func refresh(force: Bool = false) {
            guard let style = map?.style else { return }
            if force || lastYou?.coordinate.latitude != parent.you?.coordinate.latitude || lastYou?.coordinate.longitude != parent.you?.coordinate.longitude {
                lastYou = parent.you
                set(style, "you", youGeoJSON())
            }
            if force || lastMembers != parent.members {
                lastMembers = parent.members
                set(style, "squad", squadGeoJSON())
            }
            if force || lastPins != parent.meetPins {
                // A new point waiting on the confirm sheet: keep it out from under the sheet.
                if let pend = parent.meetPins.first, pend.label.hasSuffix("?"), lastPins?.first != pend { nudge(to: pend) }
                lastPins = parent.meetPins
                set(style, Self.meetSource, meetGeoJSON())
            }
            if force || lastBusy != parent.busyLabels {
                lastBusy = parent.busyLabels
                set(style, Self.busySource, BusyLabels.geoJSON(parent.busyLabels))
            }
            if force || lastHidden != parent.hiddenChips {
                lastHidden = parent.hiddenChips
                applyChips(style)
            }
        }

        private func set(_ style: MLNStyle, _ id: String, _ json: String) {
            guard let src = style.source(withIdentifier: id) as? MLNShapeSource,
                  let shape = try? MLNShape(data: Data(json.utf8), encoding: String.Encoding.utf8.rawValue) else { return }
            src.shape = shape
        }

        private func youGeoJSON() -> String {
            guard let l = parent.you else { return #"{"type":"FeatureCollection","features":[]}"# }
            let c = l.coordinate
            var feats = [#"{"type":"Feature","properties":{"role":"position"},"geometry":{"type":"Point","coordinates":[\#(c.longitude),\#(c.latitude)]}}"#]
            // Only when wider than the dot (map/INTEGRATION.md 4): the map tab captions it once.
            if AccuracyCircle.shows(l.horizontalAccuracy) {
                feats.append(#"{"type":"Feature","properties":{"role":"accuracy"},"geometry":\#(circle(c, l.horizontalAccuracy))}"#)
            }
            return #"{"type":"FeatureCollection","features":[\#(feats.joined(separator: ","))]}"#
        }

        private func circle(_ c: CLLocationCoordinate2D, _ r: Double) -> String {
            let pts = (0...32).map { i -> String in
                let a = Double(i) / 32 * 2 * .pi
                let dlat = r * cos(a) / 111_320, dlon = r * sin(a) / (111_320 * cos(c.latitude * .pi / 180))
                return "[\(c.longitude + dlon),\(c.latitude + dlat)]"
            }
            return #"{"type":"Polygon","coordinates":[[\#(pts.joined(separator: ","))]]}"#
        }

        private func squadGeoJSON() -> String {
            func esc(_ s: String) -> String {
                let d = (try? JSONSerialization.data(withJSONObject: [s], options: [])) ?? Data("[\"\"]".utf8)
                return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
            }
            let feats = parent.members.map { m in
                #"{"type":"Feature","properties":{"num":\#(m.num),"name":\#(esc(m.name)),"initial":\#(esc(m.initial)),"color":\#(SquadColors.index(m.num)),"age_text":\#(esc(m.ageText)),"stale":\#(m.stale)},"geometry":{"type":"Point","coordinates":[\#(m.coordinate.longitude),\#(m.coordinate.latitude)]}}"#
            }
            return #"{"type":"FeatureCollection","features":[\#(feats.joined(separator: ","))]}"#
        }

        /// The app's busy-label layer (Android addBusyLayer): the level word in its colour, under the stage's own label.
        private func addBusyLayer(_ style: MLNStyle) {
            let src = MLNShapeSource(identifier: Self.busySource, shape: nil, options: nil)
            style.addSource(src)
            let l = MLNSymbolStyleLayer(identifier: Self.busyLayer, source: src)
            l.text = NSExpression(forKeyPath: "label")
            if let font = (style.layer(withIdentifier: "squad-label") as? MLNSymbolStyleLayer)?.textFontNames { l.textFontNames = font }
            l.textFontSize = NSExpression(forConstantValue: 16)
            l.textAnchor = NSExpression(forConstantValue: "top")
            l.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.8)))
            l.textAllowsOverlap = NSExpression(forConstantValue: true)
            l.textColor = NSExpression(format: "CAST(color, 'UIColor')")
            l.textHaloColor = NSExpression(forConstantValue: night ? UIColor(red: 0.04, green: 0.05, blue: 0.05, alpha: 1) : UIColor.white)
            l.textHaloWidth = NSExpression(forConstantValue: 2.5)
            style.addLayer(l)
        }

        /// The app's own meeting-point layer on top of the package's style (the package has no meet layer): a pin image
        /// with its tip on the spot and the label under it.
        private func addMeetLayer(_ style: MLNStyle) {
            style.setImage(MeetPinArt.image(night: night), forName: Self.meetImage)
            let src = MLNShapeSource(identifier: Self.meetSource, shape: nil, options: nil)
            style.addSource(src)
            let l = MLNSymbolStyleLayer(identifier: Self.meetLayer, source: src)
            l.iconImageName = NSExpression(forConstantValue: Self.meetImage)
            l.iconAnchor = NSExpression(forConstantValue: "bottom")
            l.iconAllowsOverlap = NSExpression(forConstantValue: true)
            // Not ignored by placement (as Android 9df1823): the package's place labels under the pin give way to it.
            l.iconIgnoresPlacement = NSExpression(forConstantValue: false)
            l.text = NSExpression(forKeyPath: "label")
            if let font = (style.layer(withIdentifier: "squad-label") as? MLNSymbolStyleLayer)?.textFontNames { l.textFontNames = font }
            l.textFontSize = NSExpression(forConstantValue: 14)
            // Under the tip, or beside it, whichever side is free of friends' labels (they are placed first); if none
            // is, the label gives way and the pin stays (tap it for the card).
            // Narrow (wraps after about 8 letters' width) so on a small phone it stays on screen when the pin is near
            // the edge (SHOTS-IOS-REVIEW leftover: it ran off the right edge); text to the pin's left before its right.
            l.textVariableAnchor = NSExpression(forConstantValue: ["top", "bottom", "right", "left"])
            l.textRadialOffset = NSExpression(forConstantValue: 0.8)
            l.maximumTextWidth = NSExpression(forConstantValue: 8)
            l.textJustification = NSExpression(forConstantValue: "auto")
            l.textAllowsOverlap = NSExpression(forConstantValue: false)
            l.textOptional = NSExpression(forConstantValue: true)
            let (fill, edge) = MeetPinArt.colors(night: night)
            l.textColor = NSExpression(forConstantValue: fill)
            l.textHaloColor = NSExpression(forConstantValue: edge)
            l.textHaloWidth = NSExpression(forConstantValue: 1.6)
            // Under the squad and you layers, over every place layer: friends' dots and labels are drawn on top of the
            // pin (never covered by it), and the place labels are placed after the pin, so they make room for it.
            if let firstLive = style.layers.first(where: { MapLayers.squadLayerIDs.contains($0.identifier) || $0.identifier.hasPrefix("you-") }) {
                style.insertLayer(l, below: firstLive)
            } else {
                style.addLayer(l)
            }
        }

        private func meetGeoJSON() -> String {
            func esc(_ s: String) -> String {
                let d = (try? JSONSerialization.data(withJSONObject: [s], options: [])) ?? Data("[\"\"]".utf8)
                return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
            }
            let feats = parent.meetPins.map { m in
                #"{"type":"Feature","properties":{"label":\#(esc(m.label))},"geometry":{"type":"Point","coordinates":[\#(m.lon),\#(m.lat)]}}"#
            }
            return #"{"type":"FeatureCollection","features":[\#(feats.joined(separator: ","))]}"#
        }

        /// Keep the point waiting on the confirm sheet in view: below the top panel (the pin is drawn above its tip) and
        /// above the sheet (at most the lower ~45% of the screen). If it is outside that band, move the map so it sits
        /// in the middle of it.
        private func nudge(to pin: MeetPin) {
            guard let v = map, v.bounds.height > 0 else { return }
            let h = v.bounds.height
            let pt = v.convert(CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon), toPointTo: v)
            let top = v.contentInset.top + 56, bottom = h * 0.55 - 30
            guard pt.y < top || pt.y > bottom || pt.x < 40 || pt.x > v.bounds.width - 40 else { return }
            let target = CGPoint(x: v.bounds.midX, y: (top + bottom) / 2)
            // setCenter puts the coordinate at the middle of the inset area, not of the view.
            let mid = CGPoint(x: v.bounds.midX + (v.contentInset.left - v.contentInset.right) / 2,
                              y: v.contentInset.top + (h - v.contentInset.top - v.contentInset.bottom) / 2)
            let c = v.convert(CGPoint(x: mid.x + (pt.x - target.x), y: mid.y + (pt.y - target.y)), toCoordinateFrom: v)
            v.setCenter(c, animated: true)
        }

        @objc func pressed(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let v = map, let on = parent.onLongPress else { return }
            on(v.convert(g.location(in: v), toCoordinateFrom: v))
        }

        private func applyChips(_ style: MLNStyle) {
            for chip in MapLayers.chips {
                let visible = !parent.hiddenChips.contains(chip.id)
                if let pre = chip.prefix {
                    for l in style.layers where l.identifier.hasPrefix(pre) { l.isVisible = visible }
                }
                for id in chip.layerIDs { style.layer(withIdentifier: id)?.isVisible = visible }
            }
        }

        // Keep the camera over the map data.
        func mapView(_ v: MLNMapView, shouldChangeFrom old: MLNMapCamera, to new: MLNMapCamera) -> Bool {
            let b = MapPackage.bounds, c = new.centerCoordinate
            return c.longitude >= b.w && c.longitude <= b.e && c.latitude >= b.s && c.latitude <= b.n
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let v = map else { return }
            let pt = g.location(in: v)
            let r = CGRect(x: pt.x - 22, y: pt.y - 22, width: 44, height: 44)
            // The meeting point first, then your own dot, then friends and the festival's places.
            if let on = parent.onTapMeet, !v.visibleFeatures(in: r, styleLayerIdentifiers: [Self.meetLayer]).isEmpty { on(); return }
            if let on = parent.onTapYou, let you = parent.you {
                let yp = v.convert(you.coordinate, toPointTo: v)
                if hypot(yp.x - pt.x, yp.y - pt.y) <= 24 { on(); return }
            }
            if let f = v.visibleFeatures(in: r, styleLayerIdentifiers: MapLayers.squadLayerIDs).first,
               let n = (f.attribute(forKey: "num") as? NSNumber)?.uint32Value {
                parent.onMember(n); return
            }
            let ids = Set((v.style?.layers ?? []).map(\.identifier).filter { $0.hasPrefix(MapLayers.placePrefix) })
            if let f = v.visibleFeatures(in: r, styleLayerIdentifiers: ids).first(where: { $0.attribute(forKey: "name") != nil }),
               let name = f.attribute(forKey: "name") as? String {
                let kind = f.attribute(forKey: "category") as? String ?? "place"
                let place = Place(name: PlaceNames.clean(name), kind: kind, coordinate: f.coordinate, note: nil)
                parent.onPlace(place)
            }
        }
    }
}
