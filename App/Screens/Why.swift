import SwiftUI
import EFMeshKit

/// The one button under a "Why can't I talk?" answer (same set and words as Android's WhyAction, with the iPhone's
/// own Settings wording where the phones differ).
enum WhyAction: String {
    case connect = "Connect my radio"
    case openSettings = "Open Settings"
    case setUp = "Set up for Electric Forest"
    case updateFirmware = "Open efmesh.com/flash"
    case scanSquadCode = "Scan a friend's squad code"
    case squad = "Squad"
    case whoCanSee = "Who can see where I am"
    case allowLocation = "Allow location"
    case tips = "Battery and range tips"
    case resend = "Send my undelivered message again"
}

/// One answer: a plain line, what to do, and at most one button (TROUBLESHOOT-AUDIT section 3).
struct HelpStep: Identifiable {
    let id: String
    let kind: StatusLine.Kind
    let text: String
    var fix: String? = nil
    var action: WhyAction? = nil
}

enum WhyWords {
    static let settingPhrases: [RadioProblem: String] = [
        .preset: "wrong radio channel (preset)",
        .region: "region not set to US",
        .primary: "the first chat was renamed",
        .role: "it's set up as a relay, not a personal radio",
    ]
    static let flashURL = URL(string: "https://efmesh.com/flash")!
    static let forestLine = "Your radio isn't on the Forest settings, so it can't hear anyone there: "

    /// "a", "a and b", "a, b and c".
    static func join(_ p: [String]) -> String {
        p.count <= 1 ? p.joined() : p.dropLast().joined(separator: ", ") + " and " + p.last!
    }

    static func kind(_ l: TalkLevel) -> StatusLine.Kind {
        switch l {
        case .good: return .good
        case .warn: return .warn
        case .bad: return .bad
        case .info: return .info
        }
    }

    /// The words and button for one diagnosis step (Kit TalkDiagnosis decides which steps apply).
    /// `locationDeniedForGood`: iOS asks once; after a refusal only Settings can change it.
    static func step(_ st: TalkStep, now: Date, locationDeniedForGood: Bool) -> HelpStep {
        let k = kind(st.level)
        func h(_ text: String, _ fix: String? = nil, _ action: WhyAction? = nil) -> HelpStep { HelpStep(id: st.id, kind: k, text: text, fix: fix, action: action) }
        switch st {
        case .link(let l):
            switch l {
            case .connected: return h("Your phone is connected to your radio.")
            case .bluetoothOff: return h("Bluetooth is off on your phone.", "Turn it on in Settings, Bluetooth.", .openSettings)
            case .bluetoothNotAllowed: return h("EF Mesh isn't allowed to use Bluetooth.", "Allow it in Settings, EF Mesh, Bluetooth.", .openSettings)
            case .stalePairing:
                return h("Your phone and radio don't recognise each other any more.",
                         "This happens after a radio is reset or updated. In your phone's Bluetooth settings, forget the radio, then connect again. Your phone will ask for the code.",
                         .openSettings)
            case .lost(let since, let battery):
                return h("Your phone lost your radio \(ageWords(since, now: now))." + (battery.map { " Its battery was \($0)%." } ?? ""),
                         "Turn the radio on and keep it close. If it's flat, charge it.", .connect)
            case .radioNotFound:
                return h("Your radio isn't showing up.",
                         "Is it on? Is another radio app connected to it, on this phone or a friend's? Close that app: a radio talks to one app at a time.", .connect)
            case .notConnected:
                return h("Your phone isn't connected to your radio.", "Turn the radio on, keep it close, and tap Connect my radio.", .connect)
            }
        case .settingsGood: return h("Your radio is on the Forest settings.")
        case .radioSettings(let p):
            return h(forestLine + join(p.compactMap { settingPhrases[$0] }) + ".",
                     "Tap Set up for Electric Forest. It fixes this in one go and your radio restarts once.", .setUp)
        case .firmware(let tooNew):
            return h(forestLine + (tooNew ? "firmware too new for the Forest mesh" : "firmware older than 2.7") + ".",
                     "Update your radio at efmesh.com/flash with a computer, or ask an EF Mesh volunteer.", .updateFirmware)
        case .sampleSquad:
            return h("You're on the sample squad. Everyone has its code, so it isn't private.", "Start your own squad or scan a friend's.", .squad)
        case .noSquad: return h("You're not in a squad yet.", "Squad tab: start one, or scan your friends' code.", .squad)
        case .inSquad(let name): return h("You're in the squad \(name).")
        case .nobodyHeard:
            return h("Your radio hasn't heard any other radio for 15 minutes.",
                     "You may be out of range. Hold your radio above your head, step out of the trees or the thick of the crowd, or move towards a stage.", .tips)
        case .wrongSquad(let n, let squad, let code):
            return h(n == 1 ? "Your radio hears 1 radio nearby, but it isn't in your squad." : "Your radio hears \(n) radios nearby, but none of them is in your squad.",
                     "Your friends may be in a different squad. The squad name and code must match exactly, capitals too: 'Owls' and 'owls' are two different squads. "
                     + "Scan a friend's squad code again to be sure. Here it's \(squad), check code \(code): a friend's phone must show the same.",
                     .scanSquadCode)
        case .squadHeard(let n): return h("\(n) from your squad heard recently.")
        case .quietMember(let m):
            return h("\(m.name): last heard \(ageWords(m.lastHeard, now: now))." + (m.battery.map { " Battery was \($0)%." } ?? ""),
                     "Their radio may be off, flat or out of range.")
        case .locationGoesElsewhere(let chat):
            return h("Your location goes to \(chat) instead of your squad.", "Tap Set up for Electric Forest to put your squad first.", .setUp)
        case .locationOff:
            return h("You've turned off sharing your location with your squad.", "Squad tab, Who can see where I am.", .whoCanSee)
        case .noLocationSource:
            return h("Your squad can't see where you are: your radio has no GPS and EF Mesh can't use your phone's location.",
                     locationDeniedForGood ? "Allow location in Settings, EF Mesh, Location: While Using the App." : "Tap Allow location, then choose While Using the App.",
                     locationDeniedForGood ? .openSettings : .allowLocation)
        case .undelivered(let n):
            return h(n == 1 ? "1 message wasn't delivered." : "\(n) messages weren't delivered.",
                     "You may be too far away or behind a hill or crowd. Try again from higher up or closer to a stage. Messages often get through a minute later.", .resend)
        case .unrepeated(let n):
            // Squad and forest-chat texts no other radio repeated (spec/PROTOCOL.md "Delivery states"): Android's words.
            return h("No radio nearby repeated \(n) of your messages.",
                     "Friends close by may still have got it straight from your radio. If nobody answers, try again from higher up or closer to a stage.")
        case .lowBattery(let b): return h("Your radio's battery is low (\(b)%).", "Charge it. A dying radio stops sending first.")
        }
    }
}

/// The step-by-step "why can't my squad hear or see me" check, from the live radio and the phone (TROUBLESHOOT-AUDIT
/// P1-P5; same steps and words as Android). Every problem carries the one button that fixes it. The page shows the thing
/// to fix first and folds the passed checks into one row (Lead decision after UX-4, Kit WhyLayout); `focus` (a bubble's
/// "Why?") puts that card on top.
struct WhyCantITalk: View {
    var focus: WhyFocus? = nil
    /// Screenshots: the "Everything else looks fine" row already open.
    var initialFineOpen = false
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @Environment(\.openURL) var openURL
    @State private var showCheck = false
    @State private var showJoin = false
    @State private var showTips = false
    @State private var fineOpen: Bool?

    /// The cards to show (problems first) and the passed checks (folded).
    var layout: (shown: [HelpStep], fine: [HelpStep]) {
        let inputs = TalkInputs(link: radio.phoneLink, state: radio.state, findings: radio.findings(sharing: app.sharing),
                                messages: radio.messages, phoneLocationAllowed: location.allowed, now: app.now)
        let denied = location.authorization == .denied || location.authorization == .restricted
        let (shown, fine) = WhyLayout.order(TalkDiagnosis.steps(inputs), focus: focus)
        func words(_ st: TalkStep) -> HelpStep { WhyWords.step(st, now: app.now, locationDeniedForGood: denied) }
        return (shown.map(words), fine.map(words))
    }

    /// Still looking for the radio (under 20 s): say so instead of guessing (as Android's "checking").
    var looking: Bool {
        guard !radio.isConnected, !app.demoMode, let s = radio.searchingSince else { return false }
        return app.now.timeIntervalSince(s) < 20
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let lay = layout
                let shown = lay.shown
                let fine = lay.fine
                Text(WhyLayout.title).font(.largeTitle.weight(.heavy)).foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if looking { Card { StatusLine(kind: .info, text: "Looking for your radio…") } }
                ForEach(shown) { st in
                    Card {
                        StatusLine(kind: st.kind, text: st.text)
                        if let fix = st.fix { Text(fix).font(.body).foregroundStyle(p.text).padding(.leading, 40).fixedSize(horizontal: false, vertical: true) }
                        // Every problem comes with the action that fixes it (UX F16, F18).
                        if let a = st.action {
                            BigButton(title: a.rawValue, style: st.kind == .bad ? .primary : .secondary) { act(a) }
                        }
                    }
                }
                // Passed checks: one folded row, so the thing to fix is never pushed below the fold (UX-4 W4-1).
                if !fine.isEmpty {
                    let open = fineOpen ?? initialFineOpen
                    let words = WhyLayout.fineWords(fine.count, anythingToFix: !shown.isEmpty)
                    Card {
                        Button { fineOpen = !open } label: {
                            HStack {
                                StatusLine(kind: .good, text: words)
                                Spacer(minLength: 8)
                                Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(p.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(words)
                        .accessibilityValue(open ? "shown" : "folded")
                        .accessibilityAddTraits(.isButton)
                        if open {
                            ForEach(fine) { st in
                                Text(st.text).font(.body).foregroundStyle(p.text).padding(.leading, 40).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                Card {
                    Text("Still stuck?").font(.headline).foregroundStyle(p.text)
                    Text("Find an EF Mesh volunteer at a help point, or show this screen to a friend whose radio works.").foregroundStyle(p.text)
                }
            }
            .padding(20)
        }
        .background(p.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showCheck) { EFCheckView(onboarding: false).environment(\.palette, p) }
        .sheet(isPresented: $showJoin) { NavigationStack { SquadJoinView(scanNow: true) { _ in showJoin = false } }.environment(\.palette, p) }
        .sheet(isPresented: $showTips) { NavigationStack { TipsView() }.environment(\.palette, p) }
    }

    func act(_ a: WhyAction) {
        switch a {
        case .connect: Task { await app.connectRadio() }
        case .openSettings: if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
        case .setUp: showCheck = true
        case .updateFirmware: openURL(WhyWords.flashURL)
        case .scanSquadCode: showJoin = true
        case .squad, .whoCanSee: app.tab = .squad
        case .allowLocation: location.requestWhenInUse()
        case .tips: showTips = true
        case .resend:
            if let m = radio.messages.last(where: { $0.outgoing && $0.delivery.isFailure }) {
                Task { await radio.send(m.text, channel: m.channel, to: m.to) }
            }
        }
    }
}
