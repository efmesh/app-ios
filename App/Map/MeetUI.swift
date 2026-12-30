import SwiftUI
import UIKit
import CoreLocation
import EFMeshKit

/// "Meet here" on iPhone (efmesh-app spec/PROTOCOL.md addendum "Meet here"), the same words and rules as Android
/// (app 512122a): the confirm sheet, the meeting point's card, your own dot's card, the pin and the chat bubble.

/// A meeting point waiting for the person's yes: where, and the place name it would go out with (nil = "this spot").
struct MeetAsk: Equatable, Identifiable {
    var id: String { "\(lat),\(lon),\(place ?? "")" }
    let lat: Double, lon: Double, place: String?
}

/// A pin to draw on the map with its label.
struct MeetPin: Equatable {
    let lat: Double, lon: Double, label: String
}

/// The pin's label on the map: "Meet: Sherwood Court" or "Meet here".
func meetLabel(_ p: MeetPoint) -> String { p.place.map { "Meet: \($0)" } ?? "Meet here" }

/// The pins to draw: the squad's meeting point, or while the confirm sheet is open only the one waiting ("…?").
func meetPins(active: ActiveMeet?, pending: MeetPoint?) -> [MeetPin] {
    if let pending { return [MeetPin(lat: pending.lat, lon: pending.lon, label: meetLabel(pending) + "?")] }
    if let a = active { return [MeetPin(lat: a.point.lat, lon: a.point.lon, label: meetLabel(a.point))] }
    return []
}

/// How to read the arrow: it follows the phone when there is a compass, else it is drawn from map north (as Android's
/// arrowWords).
func arrowWords(_ heading: Double?) -> String { heading != nil ? "arrow points the way to go" : "top of the map is north" }

/// The way as a compass word, "north-east" (Android's compassWord, same words).
func compassWord(_ bearing: Double) -> String {
    let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
    return names[Int(((bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) + 22.5) / 45) % 8]
}

/// Distance and way in words: "0.3 mi · arrow points the way to go" with a compass; without one the direction is in the
/// text, "0.3 mi north-east · top of the map is north" (UX-4 W4-6: nobody knows which way map north is at 1 a.m.).
func wayWords(_ meters: Double, bearing: Double, heading: Double?) -> String {
    heading != nil ? "\(distanceWords(meters)) · \(arrowWords(heading))" : "\(distanceWords(meters)) \(compassWord(bearing)) · \(arrowWords(nil))"
}

/// What "Done" was: it hides the meeting point on this phone; X only closes the card (UX-4 W4-10).
let meetHide = "Hide this meeting point"

extension AppModel {
    /// The squad's slot as a channel number for messages (nil without a squad, or a slot outside 0...7).
    var squadIndex: UInt32? {
        guard let s = radio.squadChannel, (0...7).contains(s.index) else { return nil }
        return UInt32(s.index)
    }

    var meetDone: Set<String> { Set(meetDoneRaw.split(separator: "\n").map(String.init)) }

    /// Done hides that meeting point on this phone only (nothing is sent). Kept small: only the newest few.
    func markMeetDone(_ key: String) {
        var keys = meetDoneRaw.split(separator: "\n").map(String.init).filter { $0 != key }
        keys.append(key)
        objectWillChange.send()
        meetDoneRaw = keys.suffix(20).joined(separator: "\n")
    }

    /// The squad's meeting point now (newest squad meet text, not expired, not Done here).
    var activeMeet: ActiveMeet? {
        Meet.active(radio.messages, squadIndex: squadIndex, now: now, done: meetDone) { [radio] m in
            m.outgoing ? "You" : radio.name(of: m.from)
        }
    }

    /// One ordinary squad text through the radio's 2 s text queue, never resent by itself.
    func sendMeet(_ p: MeetPoint) async {
        guard let sq = squadIndex else { return }
        await radio.send(Meet.format(p), channel: sq)
    }
}

/// The pin as a picture: dark on the day map, light on the night map, so it stands apart from the coloured squad
/// dots and the blue you.
enum MeetPinArt {
    static func colors(night: Bool) -> (fill: UIColor, edge: UIColor) {
        night ? (UIColor(red: 0xF2 / 255, green: 0xED / 255, blue: 0xE0 / 255, alpha: 1), UIColor(red: 0x0A / 255, green: 0x0D / 255, blue: 0x0D / 255, alpha: 1))
              : (UIColor(red: 0x1A / 255, green: 0x1A / 255, blue: 0x1A / 255, alpha: 1), .white)
    }

    /// A teardrop with its tip at `tip`, `h` tall.
    static func path(tip: CGPoint, h: CGFloat) -> UIBezierPath {
        let r = h * 0.36, cy = tip.y - h + r
        let p = UIBezierPath()
        p.move(to: tip)
        p.addCurve(to: CGPoint(x: tip.x - r, y: cy), controlPoint1: CGPoint(x: tip.x - r * 0.35, y: tip.y - h * 0.3),
                   controlPoint2: CGPoint(x: tip.x - r, y: cy + r * 0.6))
        p.addArc(withCenter: CGPoint(x: tip.x, y: cy), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addCurve(to: tip, controlPoint1: CGPoint(x: tip.x + r, y: cy + r * 0.6), controlPoint2: CGPoint(x: tip.x + r * 0.35, y: tip.y - h * 0.3))
        p.close()
        return p
    }

    static func image(night: Bool, width: CGFloat = 34, height: CGFloat = 46) -> UIImage {
        let (fill, edge) = colors(night: night)
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in
            let ph = height - 3, tip = CGPoint(x: width / 2, y: height - 1.5)
            let p = path(tip: tip, h: ph)
            fill.setFill(); p.fill()
            edge.setStroke(); p.lineWidth = ph * 0.06; p.stroke()
            let r = ph * 0.36
            edge.setFill()
            UIBezierPath(arcCenter: CGPoint(x: tip.x, y: tip.y - ph + r), radius: r * 0.42, startAngle: 0, endAngle: 2 * .pi, clockwise: true).fill()
        }
    }
}

/// The Meet here sheets (confirm, the meeting point's card, your own dot): only as tall as what they say, with the map
/// above them left bright and usable (Android uses a compact card over the map). Drag up for the large size.
struct FittedSheet: ViewModifier {
    let background: Color
    @State private var height: CGFloat = 300

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in if h > 0 { height = ceil(h) } }
            .frame(maxHeight: .infinity, alignment: .top)
            .presentationDetents([.height(height), .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .height(height)))
            .presentationBackground(background)
            .presentationDragIndicator(.visible)
            // The DEBUG large-text switch doesn't reach sheets by itself (a real Dynamic Type size does).
            .modifier(DebugTextSize())
    }
}

/// The pin as a small picture in cards and chat bubbles (decorative: the words say it).
struct PinGlyph: View {
    @Environment(\.palette) var p
    var size: CGFloat = 32
    var body: some View {
        Image(uiImage: MeetPinArt.image(night: p.night, width: size * 0.75, height: size))
            .accessibilityHidden(true)
    }
}

/// "Send to Glowworms: Meet at Sherwood Court?" with an optional short note ("at 9") and one button. Nothing goes out
/// until Send; the text then waits its turn in the radio's 2 s text queue like any message.
struct MeetSheet: View {
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    let squad: String
    let ask: MeetAsk
    let canSend: Bool
    let onSend: (String) -> Void
    @State var note = ""

    var body: some View {
        let bytes = note.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
        let tooLong = bytes > Meet.maxNoteBytes
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PinGlyph()
                Text(Meet.question(squad: squad, place: ask.place)).font(.title2.weight(.heavy)).foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                CloseButton { dismiss() }.accessibilityHint("Doesn't send")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("When (optional)").font(.subheadline.weight(.semibold)).foregroundStyle(p.secondary)
                TextField("at 9", text: $note)
                    .font(.title3).padding(12).frame(minHeight: 48)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(p.text)
                    .submitLabel(.done)
                    .accessibilityLabel("When (optional)")
                if bytes > Meet.maxNoteBytes - 8 {
                    Text(tooLong ? "Too long: remove \(bytes - Meet.maxNoteBytes)" : "\(Meet.maxNoteBytes - bytes) letters left")
                        .font(.caption.weight(.semibold)).foregroundStyle(tooLong ? p.bad : p.secondary)
                }
            }
            if !canSend { Text("Connect your radio to send.").font(.body).foregroundStyle(p.secondary) }
            BigButton(title: "Send") { if canSend && !tooLong { onSend(note); dismiss() } }
                .disabled(!canSend || tooLong)
                .opacity(canSend && !tooLong ? 1 : 0.45)
                .accessibilityHint("Send the meeting point to \(squad)")
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Distance and the arrow to the meeting point, who set it and when; Done hides it on this phone.
struct MeetCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    let meet: ActiveMeet

    var body: some View {
        let c = CLLocationCoordinate2D(latitude: meet.point.lat, longitude: meet.point.lon)
        let from = "From \(meet.fromName), \(ageWords(meet.message.date, now: app.now))"
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    PinGlyph()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meet.words).font(.title2.weight(.heavy)).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                        Text(from).font(.subheadline).foregroundStyle(p.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Meeting point. \(meet.words). \(from).")
                Spacer(minLength: 0)
                CloseButton { dismiss() }
            }
            if let me = location.location {
                let d = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
                let bearing = me.bearing(to: c)
                HStack(spacing: 16) {
                    Image(systemName: "location.north.fill").font(.system(size: 44)).foregroundStyle(p.accent)
                        .rotationEffect(.degrees(bearing - (location.heading ?? 0)))
                        .accessibilityHidden(true)
                    Text(wayWords(d, bearing: bearing, heading: location.heading)).font(.title3.weight(.bold)).foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(wayWords(d, bearing: bearing, heading: location.heading).replacingOccurrences(of: " · ", with: ", "))
            } else {
                Text("Turn on location to see how far.").font(.body).foregroundStyle(p.secondary)
            }
            BigButton(title: meetHide, style: .secondary) { app.markMeetDone(meet.key); dismiss() }
                .accessibilityHint("\(meetHide). Only on your phone")
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Your own dot, tapped: where you are and "Meet here" for the squad.
struct YouCard: View {
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    var onMeet: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(Color.white).frame(width: 28, height: 28)
                    Circle().fill(p.you).frame(width: 20, height: 20)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("You are here").font(.title2.weight(.heavy)).foregroundStyle(p.text)
                    if let a = location.location?.horizontalAccuracy, AccuracyCircle.shows(a) {
                        Text(AccuracyCircle.caption(distance: distanceWords(a))).font(.subheadline).foregroundStyle(p.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                CloseButton { dismiss() }
            }
            if let onMeet {
                BigButton(title: "Meet here", systemImage: "mappin.and.ellipse", style: .secondary) { onMeet() }
                    .accessibilityHint("Meet here: send your squad where you are")
            }
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A meet text in the squad chat: the pin and the words in a bubble with an accent edge, Find and "Hide this meeting point" while it is
/// the one on the map, or one line saying why it isn't any more.
struct MeetBubble: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @Environment(\.dynamicTypeSize) var typeSize
    let message: ChatMessage
    let point: MeetPoint
    let state: MeetState

    var body: some View {
        let words = Meet.words(point)
        let sender = message.outgoing ? "You" : radio.name(of: message.from)
        let meta = ageWords(message.date, now: app.now)
            + (message.outgoing ? " · " + (radio.isDemo ? "Demo: not really sent" : message.delivery.words) : "")
        HStack {
            if message.outgoing { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    if !message.outgoing { Text(sender).font(.caption.weight(.bold)).foregroundStyle(p.secondary) }
                    HStack(spacing: 8) {
                        PinGlyph(size: 26)
                        Text(words).font(.headline).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                    }
                    if let w = Meet.stateWords(state) { Text(w).font(.subheadline).foregroundStyle(p.secondary) }
                    Text(meta).font(.caption2.weight(.semibold))
                        .foregroundStyle(message.delivery.isFailure && message.outgoing && !radio.isDemo ? p.bad : p.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel([sender, "Meeting point. \(words)", Meet.stateWords(state), meta].compactMap { $0 }.joined(separator: ". "))
                if state == .active {
                    if typeSize >= .xxxLarge {
                        VStack(spacing: 8) { actions }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { actions }
                            VStack(spacing: 8) { actions }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: 320, alignment: .leading)
            .background(p.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(state == .active ? p.accent : p.secondary, lineWidth: state == .active ? 2 : 1))
            if !message.outgoing { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder var actions: some View {
        // One line each: side by side while both fit whole, else stacked (as Android), never "Fin / d".
        BigButton(title: "Find", systemImage: "location.north.line.fill", oneLine: true) {
            app.tab = .map; app.findMeet += 1
        }
        .accessibilityHint("Find the meeting point on the map")
        BigButton(title: meetHide, style: .secondary, oneLine: true) { app.markMeetDone(Meet.key(message)) }
            .accessibilityHint("\(meetHide). Only on your phone")
    }
}
