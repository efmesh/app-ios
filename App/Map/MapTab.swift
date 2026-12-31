import SwiftUI
import CoreLocation
import EFMeshKit

struct MapTab: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @AppStorage("hiddenMapChips") private var hiddenRaw = ""
    @State private var showLayers = DebugLaunch.screen == "layers"
    @State private var showCredits = false
    @State private var showSearch = false
    @State private var place: Place?
    @State private var member: UInt32?
    @State private var focus: CLLocationCoordinate2D?
    @State private var focusToken = 0
    /// Nearest tapped with no location fix: which kinds to find once the phone knows where it is.
    @State private var pendingNearest: [String]?
    /// "Show them on the map" (no location): all of that kind in view.
    @State private var fitAll: [CLLocationCoordinate2D] = []
    @State private var fitToken = 0
    /// The accuracy circle is explained once, until closed (UX F28, map/INTEGRATION.md 4).
    @AppStorage("accuracyCaptionClosed") private var captionClosed = false
    /// Meet here: the confirm sheet (where + note), the meeting point's card, or your own dot's card.
    @State private var panel: MeetPanel?
    /// The squad strip folds into "Squad (3)" at large text; tapping that opens it (as on Android).
    @State private var stripOpen = DebugLaunch.screen == "squadstrip"
    /// "How busy are the stages?" (spec/BUSY.md): EFM_SCREEN=busy opens it for screenshots.
    @State private var showBusy = DebugLaunch.screen == "busy"
    /// The real text size (the controls over the map are capped at xxLarge, this isn't).
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Android folds the strip at font scale 1.3 and up: about xxxLarge here.
    var bigText: Bool { typeSize >= .xxxLarge }

    /// Radio connected and all well: a green dot in the search bar instead of the pill (tap = the same radio sheet), so
    /// the full pill shows only when something is wrong (UX-4 W4-3, Android RadioDot). The demo keeps its pill.
    var radioDot: Bool { AppWords.showsRadioDot(demo: radio.isDemo, ready: radio.status == .ready) }
    /// A card (place, friend, meeting point, your dot, no location) is open: the round buttons step aside (UX-4 W4-3).
    var cardOpen: Bool { place != nil || member != nil || panel != nil || pendingNearest != nil || showBusy }

    /// The levels as labels on the map while the sheet is open (worked out on the phone; app.now refreshes them).
    var busyLabels: [BusyLabel] {
        guard showBusy else { return [] }
        return BusyLabels.of(BusyView.of(MapPackage.busyAreas, nodes: busyNodes(radio, now: app.now),
                                         connected: radio.isConnected || radio.isDemo, now: app.now), night: app.isNight)
    }

    /// The squad's name; nil = no squad, so no Meet here.
    var squadName: String? { app.squadIndex == nil ? nil : radio.squadChannel?.settings.name }

    func askMeet(lat: Double, lon: Double, place named: String?) {
        guard squadName != nil else { return }
        let a = MeetAsk(lat: lat, lon: lon, place: named)
        // One sheet at a time: close a place card or your dot's card first, then ask.
        if place != nil || panel != nil {
            place = nil; panel = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { panel = .ask(a) }
        } else { panel = .ask(a) }
    }

    func askMeetHere(_ c: CLLocationCoordinate2D) {
        askMeet(lat: c.latitude, lon: c.longitude, place: Meet.nearestName(Place.meetPlaces, lat: c.latitude, lon: c.longitude))
    }

    var pins: [MeetPin] {
        var pending: MeetPoint?
        if case .ask(let a) = panel { pending = MeetPoint(lat: a.lat, lon: a.lon, place: a.place) }
        return meetPins(active: app.activeMeet, pending: pending)
    }

    var meetSummary: String? {
        app.activeMeet.map { "Meeting point: \($0.words), from \($0.fromName), \(ageWords($0.message.date, now: app.now))." }
    }

    /// The whole map for VoiceOver (Kit AppWords.mapSummary, PARITY-REVIEW X7).
    var mapSummary: String {
        let placed = members.map { AppWords.MapFriend(name: $0.name, age: $0.ageText, stale: $0.stale) }
        let noSpot = radio.squadMembers.filter { $0.radioPosition == nil }.map(\.displayName)
        return AppWords.mapSummary(year: MapPackage.year, youOnMap: location.location != nil, placed: placed, noSpot: noSpot,
                                   squadHidden: hidden.contains("squad"), meet: meetSummary)
    }

    var hidden: Set<String> { Set(hiddenRaw.split(separator: ",").map(String.init)) }

    var members: [MapMember] {
        radio.squadMembers.compactMap { n in
            guard let pos = n.radioPosition else { return nil }
            // The age of the exact squad spot itself (a later forest-chat packet doesn't make an old spot look new).
            let heard = pos.time ?? n.lastHeardDate
            let stale = heard.map { app.now.timeIntervalSince($0) > 15 * 60 } ?? true
            return MapMember(num: n.num, name: n.displayName, initial: n.initial,
                             coordinate: CLLocationCoordinate2D(latitude: pos.latitude, longitude: pos.longitude),
                             // Short, so it fits beside the dot at large text (UX-3 NEW-11): stale ones are drawn faded.
                             ageText: ageWords(heard, now: app.now), stale: stale)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            VenueMap(night: app.isNight, you: location.location, members: members, hiddenChips: hidden,
                     focus: focus, focusToken: focusToken, fitAll: fitAll, fitToken: fitToken,
                     // The Meet sheets leave the map usable: one sheet at a time, so close that one first.
                     onMember: { n in afterPanel { member = n } }, onPlace: { pl in afterPanel { place = pl } },
                     meetPins: pins, busyLabels: busyLabels, meetSummary: mapSummary,
                     onLongPress: squadName == nil ? nil : { askMeetHere($0) },
                     onTapMeet: { if app.activeMeet != nil { panel = .meet } },
                     onTapYou: { panel = .you })
                .ignoresSafeArea(edges: .top)
                // Long-press and tapping your dot can't be done with VoiceOver: the same as an action on the map.
                .accessibilityAction(named: "Meet here: send your squad where you are") {
                    if let l = location.location { askMeetHere(l.coordinate) }
                }

            VStack(spacing: 10) {
                VStack(spacing: 10) {
                if !radioDot { RadioPill { app.showRadioSheet = true } }
                HStack(spacing: 10) {
                    HStack(spacing: 0) {
                        Button { showSearch = true } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                Text("Find a place").font(.headline)
                                Spacer()
                            }
                            .padding(.leading, 14).padding(.trailing, radioDot ? 0 : 14).frame(minHeight: 48)
                            .foregroundStyle(p.text)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Find a place on the map")
                        if radioDot {
                            Button { app.showRadioSheet = true } label: {
                                Circle().fill(p.good).frame(width: 14, height: 14)
                                    .frame(width: 48, height: 48).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppWords.radioDotLabel(radio.statusWords))
                        }
                    }
                    .background(p.card.opacity(0.96), in: RoundedRectangle(cornerRadius: 14))
                    Button { showLayers.toggle() } label: {
                        Label("Show", systemImage: "square.3.layers.3d").font(.headline)
                            .padding(.horizontal, 12).frame(minHeight: 48)
                            .foregroundStyle(p.accent)
                            .background(p.card.opacity(0.96), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .accessibilityLabel("Show or hide things on the map")
                }
                // At large text an open card needs the room; Nearest comes back when it closes (UX-4 W4-3).
                if showLayers { chips } else if !(bigText && cardOpen) { nearest }
                }
                .padding(10)
                .background(p.background.opacity(0.94), in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                Spacer()
                if AccuracyCircle.shows(location.location?.horizontalAccuracy) && !captionClosed {
                    HStack(spacing: 8) {
                        Circle().fill(p.you.opacity(0.35)).frame(width: 14, height: 14).accessibilityHidden(true)
                        Text(AccuracyCircle.caption(distance: location.location.map { distanceWords($0.horizontalAccuracy) })).font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button { captionClosed = true } label: {
                            Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 44, height: 44).foregroundStyle(p.text)
                        }
                        .accessibilityLabel("Close")
                    }
                    .padding(.leading, 12)
                    .background(p.card.opacity(0.96), in: RoundedRectangle(cornerRadius: 12))
                }
                // Hidden while a card is open: at large text the card pushed them onto the Nearest chips (UX-4 W4-3).
                if !cardOpen {
                HStack(alignment: .bottom) {
                    Button { showCredits.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                            Text(MapPackage.yearWords).font(.caption.weight(.bold))
                            if showCredits { Text(MapPackage.attribution).font(.caption2).multilineTextAlignment(.leading) }
                        }
                        .foregroundStyle(p.text)
                        .padding(.horizontal, 10).frame(minHeight: 44)
                        .background(p.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("\(MapPackage.yearWords). Map credits")
                    .accessibilityValue(showCredits ? MapPackage.attribution : "")
                    Spacer()
                    RoundIcon(icon: "location.fill", label: "Center on me") {
                        if let l = location.location { focus = l.coordinate; focusToken += 1 }
                        else if !location.allowed { location.requestWhenInUse() }
                    }
                }
                }
                if showStrip {
                    if !bigText || stripOpen { squadStrip } else { squadFold }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 12)
            // Over the map, text grows only so far: the map must stay visible at the largest sizes.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .background(p.background)
        .sheet(item: $place) { pl in
            PlaceCard(place: pl, onMeet: squadName == nil ? nil : {
                askMeet(lat: pl.coordinate.latitude, lon: pl.coordinate.longitude, place: PlaceNames.clean(pl.name))
            })
            .presentationDetents([.height(380), .large]).modifier(DebugTextSize()).environment(\.palette, p)
        }
        .sheet(isPresented: $showBusy) {
            BusySheet { st in
                showBusy = false
                let pl = Place.all.first { $0.name == PlaceNames.clean(st.name) && ($0.kind == "stage" || $0.kind == "stage_small") }
                    ?? Place(name: st.name, kind: st.kind, coordinate: CLLocationCoordinate2D(latitude: st.labelLat, longitude: st.labelLon), note: nil)
                focus = pl.coordinate; focusToken += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { place = pl }
            }
            .presentationDetents([.medium, .large]).modifier(DebugTextSize()).environment(\.palette, p)
        }
        .sheet(item: $panel) { pn in
            Group {
                switch pn {
                case .ask(let a):
                    MeetSheet(squad: squadName ?? "your squad", ask: a, canSend: radio.isConnected) { note in
                        Task { await app.sendMeet(MeetPoint(lat: a.lat, lon: a.lon, place: a.place, note: note)) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if app.activeMeet != nil { panel = .meet } }
                    }
                case .meet:
                    if let m = app.activeMeet { MeetCard(meet: m) } else { Color.clear.onAppear { panel = nil } }
                case .you:
                    YouCard(onMeet: squadName == nil || location.location == nil ? nil : {
                        if let l = location.location { askMeetHere(l.coordinate) }
                    })
                }
            }
            .modifier(FittedSheet(background: p.background)).environment(\.palette, p)
        }
        .onChange(of: app.findMeet) { _, _ in openMeet() }
        .task {
            // Screenshots: open that sheet once the demo radio has sent its messages.
            if let d = MeetPanel.debug {
                try? await Task.sleep(for: .seconds(2.5))
                if d == .meet {
                    // The card needs the demo's meeting point: it arrives a moment after the radio connects.
                    var waited = 0
                    while app.activeMeet == nil && waited < 60 { try? await Task.sleep(for: .milliseconds(250)); waited += 1 }
                    openMeet()
                } else { panel = d }
            }
        }
        .sheet(isPresented: Binding(get: { pendingNearest != nil }, set: { if !$0 { pendingNearest = nil } })) {
            NeedLocationCard(onShowAll: { showAll(pendingNearest ?? []) }).presentationDetents([.medium, .large]).environment(\.palette, p)
        }
        .onChange(of: location.location?.timestamp) { _, _ in
            guard let k = pendingNearest, location.location != nil else { return }
            pendingNearest = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { openNearest(k) }
        }
        .sheet(item: Binding(get: { member.map(MemberID.init) }, set: { member = $0?.id })) { m in
            FriendCard(num: m.id, onFind: { c in member = nil; focus = c; focusToken += 1 })
                .presentationDetents([.medium, .large]).modifier(DebugTextSize()).environment(\.palette, p)
        }
        .onAppear(perform: openFindTarget)
        .onChange(of: app.findTarget) { _, _ in openFindTarget() }
        .sheet(isPresented: $showSearch) {
            PlaceSearch { pl in showSearch = false; focus = pl.coordinate; focusToken += 1; place = pl }
                .environment(\.palette, p)
        }
    }

    /// Run `open` now, or once the open Meet sheet has gone (two sheets can't be up at once).
    func afterPanel(_ open: @escaping () -> Void) {
        if panel == nil { open() } else { panel = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: open) }
    }

    /// "Find" on a meet bubble: move the map to the meeting point and open its card.
    func openMeet() {
        guard let m = app.activeMeet else { return }
        place = nil; member = nil
        focus = CLLocationCoordinate2D(latitude: m.point.lat, longitude: m.point.lon); focusToken += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { panel = .meet }
    }

    /// No location: every place of that kind in view, with its layer turned on (UX review 3 NEW-8).
    func showAll(_ kinds: [String]) {
        let all = Place.all.filter { kinds.contains($0.kind) }
        pendingNearest = nil
        var h = hidden
        for g in Set(all.map(\.group)) { h.remove(g) }
        hiddenRaw = h.sorted().joined(separator: ",")
        fitAll = all.map(\.coordinate); fitToken += 1
    }

    func openNearest(_ kinds: [String]) {
        guard let l = location.location, let pl = Place.nearest(kinds, to: l) else { return }
        focus = pl.coordinate; focusToken += 1; place = pl
    }

    /// "Find" on the Squad tab: centre on that friend and open their card.
    func openFindTarget() {
        guard let t = app.findTarget else { return }
        app.findTarget = nil
        if let m = members.first(where: { $0.num == t }) { focus = m.coordinate; focusToken += 1 }
        member = t
    }

    /// The squad strip: shown with friends in the squad and no card open (PARITY-REVIEW X3, Android Map.kt).
    var showStrip: Bool {
        !radio.squadMembers.isEmpty && place == nil && member == nil && panel == nil && pendingNearest == nil && !showSearch && !showBusy
    }

    /// Tap a chip: centre on that friend (when they have a spot) and open their card.
    func openFriend(_ num: UInt32) {
        stripOpen = false
        if let m = members.first(where: { $0.num == num }) { focus = m.coordinate; focusToken += 1 }
        member = num
    }

    /// One chip per friend, "Alex · 2 min ago", scrolling sideways (Android SquadStrip).
    var squadStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(radio.squadMembers, id: \.num) { n in
                    // The age of their spot (or of the last packet when they have none), as on Android.
                    let heard = n.radioPosition?.time ?? n.lastHeardDate
                    let stale = heard.map { app.now.timeIntervalSince($0) > 15 * 60 } ?? true
                    let age = AppWords.squadChipAge(ageWords(heard, now: app.now), stale: stale, heard: heard != nil)
                    Button { openFriend(n.num) } label: {
                        HStack(spacing: 8) {
                            ZStack {
                                Circle().fill(SquadColors.color(n.num))
                                Text(n.initial).font(.subheadline.weight(.heavy)).foregroundStyle(SquadColors.ink(n.num))
                            }
                            .frame(width: 28, height: 28).opacity(stale ? 0.5 : 1)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(n.displayName).font(.headline).foregroundStyle(p.text)
                                Text(age).font(.footnote).foregroundStyle(p.secondary)
                            }
                            .lineLimit(1).fixedSize()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 48)
                        .background(p.card, in: Capsule())
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AppWords.squadChipLabel(name: n.displayName, age: age))
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// At large text: one "Squad (3)" button that opens the strip.
    var squadFold: some View {
        HStack {
            Button { stripOpen = true } label: {
                Text(AppWords.squadFold(count: radio.squadMembers.count)).font(.headline).foregroundStyle(p.text)
                    .padding(.horizontal, 16).frame(minHeight: 48)
                    .background(p.card, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppWords.squadFoldLabel(count: radio.squadMembers.count))
            Spacer(minLength: 0)
        }
    }

    /// "Nearest: Water · Toilets · Medical" (UX review F24): one tap, distance and an arrow.
    var nearest: some View {
        VStack(alignment: .leading, spacing: 4) {
        Text("Nearest").font(.caption.weight(.heavy)).foregroundStyle(p.secondary)
        HStack(spacing: 8) {
            ForEach([("Water", "drop.fill", ["water", "pod"]), ("Toilets", "toilet.fill", ["restroom", "pod"]),
                     ("Medical", "cross.case.fill", ["medical", "harm_reduction"])], id: \.0) { t in
                Button {
                    // Never measured from the map centre: without a fix, ask for location (UX N04).
                    if location.location != nil { openNearest(t.2) } else { pendingNearest = t.2 }
                } label: {
                    Label(t.0, systemImage: t.1).font(.subheadline.weight(.bold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 10).frame(minHeight: 44)
                        .foregroundStyle(p.text)
                        .background(p.card, in: Capsule())
                }
                .accessibilityLabel("Nearest \(t.0.lowercased())")
            }
            // Not a Nearest kind: the stages' busy levels, worked out on the phone (spec/BUSY.md).
            Button {
                showBusy = true
                if let st = MapPackage.busyAreas?.stages, !st.isEmpty {
                    fitAll = st.map { CLLocationCoordinate2D(latitude: $0.labelLat, longitude: $0.labelLon) }; fitToken += 1
                }
            } label: {
                Text(BusyWords.button).font(.subheadline.weight(.bold)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 10).frame(minHeight: 44)
                    .foregroundStyle(p.accent)
                    .background(p.card, in: Capsule())
            }
            .accessibilityLabel(BusyWords.buttonSpoken)
            Spacer(minLength: 0)
        }
        }
    }

    var chips: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
            Group {
                ForEach(MapLayers.chips) { c in
                    let on = !hidden.contains(c.id)
                    Button {
                        var h = hidden
                        if on { h.insert(c.id) } else { h.remove(c.id) }
                        hiddenRaw = h.sorted().joined(separator: ",")
                    } label: {
                        Label(c.title, systemImage: on ? c.icon : "eye.slash")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .foregroundStyle(on ? p.onAccent : p.text)
                            .background(on ? p.accent : p.card, in: Capsule())
                    }
                    .accessibilityLabel(c.title)
                    .accessibilityValue(on ? "shown" : "hidden")
                    .accessibilityHint("Shows or hides \(c.title) on the map")
                }
            }
        }
    }
}

private struct MemberID: Identifiable { let id: UInt32 }

/// Which Meet here sheet is open.
enum MeetPanel: Identifiable, Equatable {
    case ask(MeetAsk), meet, you
    var id: String {
        switch self { case .ask(let a): return "ask:" + a.id; case .meet: return "meet"; case .you: return "you" }
    }
    /// EFM_SCREEN=meetask / meetcard / you: open on the map with that sheet (screenshots).
    static var debug: MeetPanel? {
        switch DebugLaunch.screen {
        case "meetask": return .ask(MeetAsk(lat: 43.52775, lon: -86.36333, place: "Sherwood Court"))
        case "meetcard": return .meet
        case "you": return .you
        default: return nil
        }
    }
}

extension Place {
    /// Every named place, for naming a long-pressed spot (only names that appear once count).
    static let meetPlaces: [MeetPlace] = all.map {
        MeetPlace(name: PlaceNames.clean($0.name), lat: $0.coordinate.latitude, lon: $0.coordinate.longitude)
    }
}

struct RoundIcon: View {
    @Environment(\.palette) var p
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3.weight(.semibold))
                .frame(width: 52, height: 52)
                .foregroundStyle(p.accent)
                .background(p.card.opacity(0.96), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

struct PlaceCard: View {
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    let place: Place
    /// "Meet here": send the squad this place (nil = no squad).
    var onMeet: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(place.name).font(.title.weight(.heavy)).foregroundStyle(p.text)
                Spacer()
                CloseButton { dismiss() }
            }
            Text(place.kindWords).font(.title3).foregroundStyle(p.secondary)
            BusyPlaceLine(place: place)
            if let l = location.location {
                let d = l.distance(from: CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude))
                let bearing = l.bearing(to: place.coordinate)
                HStack(spacing: 16) {
                    Image(systemName: "location.north.fill").font(.system(size: 44)).foregroundStyle(p.accent)
                        .rotationEffect(.degrees(bearing - (location.heading ?? 0)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        // No compass: the way is in the words, "0.1 mi south-west" (UX-4 W4-6).
                        Text(location.heading == nil ? "\(distanceWords(d)) \(compassWord(bearing))" : "\(distanceWords(d)) from you")
                            .font(.title2.weight(.heavy)).foregroundStyle(p.text)
                        Text(arrowWords(location.heading).capitalizedFirst)
                            .font(.subheadline).foregroundStyle(p.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(wayWords(d, bearing: bearing, heading: location.heading).replacingOccurrences(of: " · ", with: ", "))
            } else {
                StatusLine(kind: .info, text: "Turn on location to see how far it is and which way to go.")
            }
            if let n = place.note { Text(n).font(.footnote).foregroundStyle(p.secondary) }
            if let onMeet {
                BigButton(title: "Meet here", systemImage: "mappin.and.ellipse", style: .secondary) { onMeet() }
                    .accessibilityHint("Meet here: send your squad \(place.name)")
            }
            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.background.ignoresSafeArea())
    }
}

/// Nearest tapped without a location fix: say so plainly instead of guessing from the map centre.
struct NeedLocationCard: View {
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    /// Screenshots only: show this permission state instead of the simulator's.
    var debugStatus: CLAuthorizationStatus? = nil
    /// "Show them on the map": all of them, without a location.
    var onShowAll: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text("Turn on location to find the nearest").font(.title2.weight(.heavy)).foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                CloseButton { dismiss() }
            }
            switch debugStatus ?? location.authorization {
            case .denied, .restricted:
                Text("Location is off for EF Mesh. Turn it on in Settings, EF Mesh, Location: While Using the App.")
                    .font(.body).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                BigButton(title: "Open Settings", systemImage: "gear") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }
            case .notDetermined:
                Text("Your phone will ask: tap Allow. Your exact spot goes only to your squad.")
                    .font(.body).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                BigButton(title: "Turn on location", systemImage: "location.fill") { location.requestWhenInUse() }
            default:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Finding where you are… Step into the open if it takes long.").font(.body).foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Refused for good, or no fix yet: still useful without a location.
            if let onShowAll {
                BigButton(title: "Show them on the map", systemImage: "map", style: .secondary) { onShowAll() }
            }
            Spacer()
        }
        .padding(22)
        .background(p.background.ignoresSafeArea())
        .onAppear { location.start() }
        .onChange(of: location.authorization) { _, _ in location.start() }
    }
}

struct PlaceSearch: View {
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @State private var q = ""
    let pick: (Place) -> Void
    var body: some View {
        NavigationStack {
            // Same-name places fold into one row, nearest first (UX review 3 NEW-7).
            List(SearchRow.rows(q, near: location.location)) { row in
                Button { pick(row.place) } label: {
                    VStack(alignment: .leading) {
                        Text(row.place.name).font(.headline).foregroundStyle(p.text)
                        Text(subtitle(row)).font(.subheadline).foregroundStyle(p.secondary)
                    }
                    .frame(minHeight: 48)
                }
                .listRowBackground(p.card)
            }
            .scrollContentBackground(.hidden)
            .background(p.background)
            .overlay { if Place.search(q).isEmpty { Text("No place called \"\(q)\" on the map.").foregroundStyle(p.secondary).padding() } }
            .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Stage, camping, water…")
            .navigationTitle("Find a place")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// "Toilets · 210 ft", or for a repeated name "Toilets · nearest 210 ft (6 more)" (same words as Android).
    func subtitle(_ row: SearchRow) -> String {
        let pl = row.place
        guard let l = location.location else { return row.more == 0 ? pl.kindWords : "\(pl.kindWords) · \(row.more + 1) on the map" }
        let d = distanceWords(l.distance(from: CLLocation(latitude: pl.coordinate.latitude, longitude: pl.coordinate.longitude)))
        return row.more == 0 ? "\(pl.kindWords) · \(d)" : "\(pl.kindWords) · nearest \(d) (\(row.more) more)"
    }
}

/// Tap a friend: when heard, how far, which way (compass), message them.
struct FriendCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    let num: UInt32
    /// Find: move the map to them (as on Android).
    var onFind: ((CLLocationCoordinate2D) -> Void)? = nil

    var body: some View {
        let n = radio.member(num)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if let n { MemberDot(node: n) }
                Text(radio.name(of: num)).font(.title.weight(.heavy)).foregroundStyle(p.text)
                Spacer()
                CloseButton { dismiss() }
            }
            Text("Last heard \(ageWords(n?.lastHeardDate, now: app.now))").font(.title3).foregroundStyle(p.text)
            if let pos = n?.radioPosition, let me = location.location {
                let c = CLLocationCoordinate2D(latitude: pos.latitude, longitude: pos.longitude)
                let d = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
                let bearing = me.bearing(to: c)
                HStack(spacing: 18) {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 56)).foregroundStyle(p.accent)
                        .rotationEffect(.degrees(bearing - (location.heading ?? 0)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        // No compass: the way is in the words, "0.1 mi south-west" (UX-4 W4-6).
                        Text(location.heading == nil ? "\(distanceWords(d)) \(compassWord(bearing))" : distanceWords(d))
                            .font(.largeTitle.weight(.heavy)).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                        Text(arrowWords(location.heading).capitalizedFirst)
                            .font(.subheadline).foregroundStyle(p.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(wayWords(d, bearing: bearing, heading: location.heading).replacingOccurrences(of: " · ", with: ", "))
                staleLine(pos)
            } else if let pos = n?.radioPosition {
                // They have a spot; only the phone has no fix yet: no distance or arrow, but never "no location
                // from them" (PARITY-REVIEW B6, S40).
                StatusLine(kind: .info, text: "This spot is from \(ageWords(pos.time ?? n?.lastHeardDate, now: app.now)).")
                staleLine(pos)
            } else {
                StatusLine(kind: .info, text: "No location from them yet.")
            }
            let spot = n?.radioPosition.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            // Side by side when they fit, stacked at large text (never "Messag / e").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { friendActions(spot) }
                VStack(spacing: 12) { friendActions(spot) }
            }
            Spacer()
        }
        .padding(22)
        .background(p.background.ignoresSafeArea())
    }

    @ViewBuilder func staleLine(_ pos: RadioPosition) -> some View {
        if let t = pos.time, app.now.timeIntervalSince(t) > 15 * 60 {
            StatusLine(kind: .warn, text: "This spot is \(ageWords(t, now: app.now).replacingOccurrences(of: " ago", with: "")) old. They may have moved.")
        }
    }

    @ViewBuilder func friendActions(_ spot: CLLocationCoordinate2D?) -> some View {
        BigButton(title: "Message", systemImage: "bubble.left.fill") {
            app.openChat = .direct(num); app.tab = .chat; dismiss()
        }
        if let onFind, let spot {
            BigButton(title: "Find", systemImage: "location.north.line.fill", style: .secondary) { onFind(spot); dismiss() }
        }
    }

}


struct CloseButton: View {
    @Environment(\.palette) var p
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.headline.weight(.bold)).frame(width: 48, height: 48)
                .foregroundStyle(p.text).background(p.card, in: Circle())
        }
        .accessibilityLabel("Close")
    }
}
