import SwiftUI
import EFMeshKit

/// The app's own plain words for the checker's findings (PRODUCT rule 1). The ids and fixes are the
/// setup page's; only the wording is ours.
@MainActor
enum PlainWords {
    static func text(_ f: Finding, radio: RadioController) -> String {
        let id = f.id
        func chanName(_ s: String) -> String {
            guard let i = Int(s.split(separator: "-").last ?? ""), let c = radio.state.channels[i] else { return "a chat" }
            switch EF.classify(c) {
            case .primary: return "the public chat"
            case .forestChat: return "forest-chat"
            case .weather: return "weather alerts"
            case .squad, .squadPlaceholder: return "your squad \(c.settings.name)"
            default: return c.settings.name.isEmpty ? "a public chat" : c.settings.name
            }
        }
        switch true {
        case id == "fw-3x": return "Your radio's software is too new for most radios at Forest."
        case id == "fw-old": return "Your radio's software is too old. Your squad may not see where you are."
        case id == "fw-behind": return "A newer version of your radio's software is ready. It fixes bugs and saves battery."
        case id == "preset", id == "region": return "Your radio isn't on the Forest settings, so it can't hear anyone there."
        case id == "primary": return "Your radio's first chat isn't the standard one, so it won't connect to others."
        case id == "pos-squad-after-forest": return "Your exact location goes to forest-chat instead of your squad."
        case id == "pos-first": return "Your location goes to a public chat instead of your squad."
        case id == "pos-squad-order": return "Your squad gets only a rough location."
        case id.hasPrefix("pos-public"): return "\(chanName(id).capitalizedFirst) would share your exact location with everyone."
        case id.hasPrefix("uplink"): return "\(chanName(id).capitalizedFirst) is private but set to be shared online."
        case id.hasPrefix("downlink"): return "\(chanName(id).capitalizedFirst) takes messages from the internet. Forest radios don't."
        case id == "placeholder": return "You're on the sample squad, so strangers can read it. Make your own squad."
        case id.hasPrefix("pos-placeholder"): return "The sample squad shares your location with anyone. This turns that off."
        case id.hasPrefix("squad-prec"): return "Turn on exact location for \(chanName(id)) so they can find you."
        case id.hasPrefix("ef-copy"): return "\(chanName(id).capitalizedFirst) also gets your exact location every 30 minutes."
        case id == "no-squad": return "No squad yet. Start one or join your friends'."
        case id == "role": return "Your radio is set to repeat everything, which floods the crowd. Normal mode is better."
        case id == "sf": return "Message storage is on. It floods the festival network."
        case id == "telemetry": return "Battery reports help EF Mesh find dead zones; the server counts them and throws the numbers away. \(AppWords.neverSent) Set up turns this on; you can turn it off in Squad > Who can see where I am."
        case id == "mqtt-consent": return "Sharing network health with EF Mesh is off."
        case id == "mqtt-proxy": return "Your radio sends those reports through your phone while the app is connected (a little phone data). Set up turns this on."
        case id == "mqtt-proxy-wifi": return "Your radio is on Wi-Fi but set to share through your phone."
        case id == "mqtt-optout": return "You chose not to share, but your radio still shares. This turns it off."
        case id.hasPrefix("optout-forest-pos"): return "You chose not to share, but forest-chat still sends your rough area."
        default: return f.text
        }
    }

    /// Requests to share (reports) read as information, not as problems (UX F07).
    static func kind(_ f: Finding) -> StatusLine.Kind {
        if ["telemetry", "mqtt-proxy", "mqtt-consent"].contains(f.id) { return .info }
        switch f.sev { case .red: return .bad; case .yellow: return .warn; case .info: return .info }
    }

    static func isFirmware(_ f: Finding) -> Bool { f.id.hasPrefix("fw-") }

    /// "What will change", in plain words, from the plan: reports first, then who sees what (squad,
    /// forest-chat, the rest), no slot numbers; the restart last (UX F08, F09, N15, Y5).
    static func changes(_ plan: EFSetupPlan, sharing: Bool) -> [String] {
        var out = [sharing
            ? "\(AppWords.shareTitle): on. Your rough area (about 90 x 65 m) and battery reports; the server throws the battery numbers away. \(AppWords.neverSent) \(AppWords.forestPublic) Change it in Squad > Who can see where I am."
            : "\(AppWords.shareTitle): off."]
        func line(_ row: LayoutRow) -> String {
            switch true {
            case row.label == "Your squad": return "Your squad \(row.name): messages and your exact spot."
            case row.name == "forest-chat":
                return row.position == "off" ? "Everyone at Forest (forest-chat): messages, no location."
                    : "Everyone at Forest (forest-chat): messages and roughly where you are, about 300 feet."
            case row.name == "Weather": return "Weather alerts: no location."
            case row.name.isEmpty: return "The radio's default public chat: no location."
            case row.label == "Your other private channel":
                return "Your other private chat \(row.name): kept, " + (row.position == "exact" ? "with your exact spot." : row.position == "off" ? "no location." : "with your rough area.")
            default: return "Other public chat \(row.name): kept, no location."
            }
        }
        let rank: (LayoutRow) -> Int = { $0.label == "Your squad" ? 0 : $0.name == "forest-chat" ? 1 : 2 }
        out += plan.layout.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map { line($0.element) }
        out.append("Forest network settings, the same as every radio at Forest.")
        out.append("Battery savers: screen sleeps after 30 seconds, no beeps.")
        out.append("Your radio restarts once, about 10 seconds.")
        return out
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

struct EFCheckView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var showChanges = false
    /// In onboarding: continue to squad/name after. From Help: just close.
    var onboarding = true

    var body: some View {
        let f = radio.findings(sharing: app.sharing)
        let ready = radio.isEFReady(sharing: app.sharing)
        let loading = !radio.state.configComplete
        StepScreen(title: ready ? "Ready for Electric Forest" : loading ? "Reading your radio…" : "Your radio needs a few changes",
                   subtitle: ready ? "Your radio is on the Forest settings." : loading ? "This takes a few seconds." : "One tap sets it up the way every radio at Forest is set up.") {
            if loading {
                // The title already says "Reading your radio…" (UX F39): just the spinner here.
                ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.vertical, 12)
                    .accessibilityLabel("Reading your radio")
            } else if ready {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 100)).foregroundStyle(p.good)
                    .frame(maxWidth: .infinity).padding(.vertical, 16).accessibilityHidden(true)
            }
            if !ready && !loading && onboarding {
                Card { StatusLine(kind: .info, text: "Did a friend give you a code? Scanning it sets up your radio and joins their squad in one go.") }
            }
            let shown = f.filter { ($0.sev != .info || $0.id == "no-squad" || $0.id == "placeholder") && !PlainWords.isFirmware($0) }
            if !shown.isEmpty {
                Card {
                    ForEach(shown) { x in StatusLine(kind: PlainWords.kind(x), text: PlainWords.text(x, radio: radio)) }
                }
            }
            if let fw = f.first(where: PlainWords.isFirmware) {
                FirmwareNote(finding: fw, text: PlainWords.text(fw, radio: radio))
            }
        } actions: {
            if ready || !radio.state.configComplete {
                BigButton(title: "Continue", systemImage: "arrow.right") { done() }
            } else {
                if onboarding {
                    BigButton(title: "Scan a friend's code", systemImage: "qrcode.viewfinder") { app.route = .squad; app.joinFirst = true }
                }
                BigButton(title: onboarding ? "No code: set up my radio" : "Set up for Electric Forest", systemImage: "wand.and.stars", style: onboarding ? .secondary : .primary) {
                    // The squad goes in the same save: pick or start one first, then confirm the changes.
                    if radio.squad == nil && onboarding { app.setupPending = true; app.route = .squad } else { showChanges = true }
                }
                Button("Not now") { done() }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
            }
        }
        .sheet(isPresented: $showChanges) {
            ChangesView(squad: nil) { ok in showChanges = false; if ok && onboarding { done() } }
                .environment(\.palette, p)
        }
    }

    func done() { if onboarding { app.afterEFCheck() } }
}

struct FirmwareNote: View {
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    let finding: Finding
    var text: String? = nil
    var body: some View {
        let link = EFDevices.flasherLink(hwModel: radio.snapshot.hwModel ?? 0)
        Card {
            // Optional update on the Ready screen: information, not a warning under the green check (UX-4 W4-9).
            Text(finding.sev == .yellow ? "Optional: newer radio software" : "Radio software").font(.headline).foregroundStyle(p.text)
                .accessibilityAddTraits(.isHeader)
            if let text { StatusLine(kind: finding.sev == .red ? .bad : .info, text: text) }
            Text(finding.sev == .yellow ? "Updating is optional. It takes about 5 minutes on a computer with a USB cable."
                 : "Update it on a computer with a USB cable, about 5 minutes. Then connect again.")
                .foregroundStyle(p.text)
            if let url = URL(string: link.url) {
                Link(destination: url) {
                    Label(link.device.map { "Update my \($0.name)" } ?? "Open the update page", systemImage: "arrow.up.forward.app")
                        .font(.headline).frame(minHeight: 48)
                }
                .foregroundStyle(p.accent)
            }
        }
    }
}

/// "What will change" + Replace warning + Set up. Used for the EF setup and for adding a squad. In onboarding
/// (askName) Set up leads to "What should your squad call you?" on its own screen, then both go to the radio in
/// one save (one restart), as on Android. Never a random name saved by default (UX review 3 NEW-1).
struct ChangesView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    let squad: SquadInfo?
    var askName = false
    /// Joining a friend's squad: the title names it ("Join Glowworms?", UX F15).
    var joining = false
    /// Screenshots: open on the name step.
    var startOnName = false
    let done: (Bool) -> Void
    @State private var working = false
    @State private var failure: String?
    @State private var name = ""
    @State private var namePage: Bool?
    var suggestion: String? { NameSuggestion.suggestion(current: radio.state.longName, seed: radio.state.myNodeNum) }

    var body: some View {
        let plan = radio.plan(squad: squad, sharing: app.sharing)
        if askName && (namePage ?? startOnName) {
            nameStep(plan)
        } else {
            changes(plan)
        }
    }

    func changes(_ plan: EFSetupPlan?) -> some View {
        StepScreen(title: joining && squad != nil ? "Join \(squad!.name)?" : "What will change",
                   subtitle: joining ? "This is what will change. Check it, then tap Set up." : "Check it, then tap Set up.") {
            if let plan {
                Card {
                    ForEach(Array(PlainWords.changes(plan, sharing: app.sharing).enumerated()), id: \.offset) { _, line in
                        StatusLine(kind: .good, text: line)
                    }
                }
                if !plan.dropped.isEmpty {
                    Card {
                        StatusLine(kind: .warn, text: "These will be replaced and removed from your radio: \(plan.dropped.joined(separator: ", ")).")
                    }
                }
            } else {
                StatusLine(kind: .bad, text: "Connect your radio first.")
            }
            status
        } actions: {
            BigButton(title: plan?.dropped.isEmpty == false ? "Replace and set up" : "Set up", systemImage: "checkmark") {
                if askName { namePage = true } else { apply(plan) }
            }
            .disabled(plan == nil || working)
            Button("Cancel") { done(false) }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48).disabled(working)
        }
    }

    func nameStep(_ plan: EFSetupPlan?) -> some View {
        StepScreen(title: "What should your squad call you?", subtitle: "They see it next to your messages and on the map.") {
            if !working {
                NamePrompt(name: $name, suggestion: suggestion) { apply(plan) }
                StatusLine(kind: .info, text: "Your radio saves your name and the Forest settings together, then restarts once, about 10 seconds.")
            }
            status
        } actions: {
            if let offer = AppWords.nameOffer(suggestion: suggestion, typed: name, firstRun: true), !working {
                // "Use Sunny Owl" names and sets up in one tap; "Keep my radio's name" sets up without a name (UX-4 T1).
                BigButton(title: AppWords.useName(offer), systemImage: "person.fill") { name = offer; apply(plan, chosen: offer) }
                    .disabled(plan == nil || working)
                Button(AppWords.keepRadioName) { apply(plan) }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
                    .disabled(plan == nil || working)
            } else {
                BigButton(title: "Continue", systemImage: "arrow.right") { apply(plan) }
                    .disabled(plan == nil || working)
            }
            Button("Back") { namePage = false }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48).disabled(working)
        }
    }

    @ViewBuilder var status: some View {
        if let failure, !working {
            Card { StatusLine(kind: .bad, text: failure) }
        }
        if working {
            Card {
                Text(askName && TextLimits.nameToSave(long: name, short: "") != nil ? "Saving your name and the Forest settings…" : "Setting up your radio").font(.title3.weight(.bold)).foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                StatusLine(kind: .good, text: "Sending the settings")
                StatusLine(kind: radio.status == .ready ? .info : .good, text: radio.status == .ready ? "Waiting for the radio to restart…" : "Radio restarting (about 10 seconds)")
                StatusLine(kind: .info, text: "Reading the settings back")
                ProgressView().frame(maxWidth: .infinity)
                Text("Keep the radio close and the app open.").font(.subheadline).foregroundStyle(p.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// `chosen`: the suggestion tapped on the name step ("Use …"), else what is in the field.
    func apply(_ plan: EFSetupPlan?, chosen: String? = nil) {
        guard let plan, !working else { return }
        let typed = chosen ?? name
        working = true
        failure = nil
        Task {
            // Empty: the radio keeps the name it has (same as Android).
            let n = askName ? TextLimits.nameToSave(long: typed, short: "") : nil
            let ok = await radio.apply(plan, name: n)
            // The name step was answered here (a name or "keep it"): no second name screen after.
            if ok && askName { app.namedDuringSetup = true }
            working = false
            // Not saved: stay here and say what the radio didn't take (sim bug 3), so they can try again.
            if ok { done(true) } else { failure = radio.lastError ?? "Not saved. Keep your radio close and try again." }
        }
    }
}
