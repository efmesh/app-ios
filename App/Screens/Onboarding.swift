import SwiftUI
import EFMeshKit
import CoreBluetooth

struct WelcomeView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var p
    var body: some View {
        StepScreen(title: "Talk to your squad at Electric Forest",
                   subtitle: "Your radio sends messages and shows where your friends are, even with no phone signal.",
                   // The radio-waves picture is decoration: no "More below" over it when only it is cut off.
                   decorativeTail: 110) {
            // What leaves the phone first, above the picture, so it is never cut off (UX review 3 NEW-12).
            Card {
                StatusLine(kind: .info, text: "Turn your radio on and keep it close to your phone.")
                StatusLine(kind: .info, text: "No account, no sign-in. Messages and your location go out through your radio. Battery reports to EF Mesh volunteers use a little phone data; you can turn them off.")
            }
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 72, weight: .bold))
                .foregroundStyle(p.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityHidden(true)
        } actions: {
            BigButton(title: "Connect my radio", systemImage: "antenna.radiowaves.left.and.right") { app.route = .permissions }
            BigButton(title: "Try without a radio", systemImage: "play.circle", style: .secondary) {
                Task { await app.startDemo() }
            }
            .accessibilityHint("See the app with a made-up squad. Nothing is sent.")
            Text("See the app with a made-up squad. Nothing is sent.").font(.subheadline).foregroundStyle(p.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Just look at the map") { app.finishOnboarding() }
                .font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
        }
    }
}

/// One explainer for both system prompts (Lead decision after UX review 2, N18): Bluetooth first, then
/// location as soon as the Bluetooth answer is in. Skipped when both were answered before.
struct PermissionsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @State private var asking = false

    var body: some View {
        // PARITY-REVIEW S1-S3: the title is the action; each bullet carries one fact.
        StepScreen(title: "Your phone will ask twice",
                   subtitle: "Tap Allow both times.") {
            HStack(spacing: 28) {
                Image(systemName: "wave.3.right.circle.fill").foregroundStyle(p.accent)
                Image(systemName: "location.circle.fill").foregroundStyle(p.you)
            }
            .font(.system(size: 84))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .accessibilityHidden(true)
            Card {
                StatusLine(kind: .info, text: "Bluetooth is only used for your own radio.")
                StatusLine(kind: .info, text: "Location puts you on the festival map, and tells your squad where you are if your radio has no GPS. Only while EF Mesh is open.")
                StatusLine(kind: .info, text: "Your exact spot goes only to your squad. Everyone else at Forest sees at most roughly where you are (about 300 feet). Change it in Squad > Who can see where I am.")
            }
        } actions: {
            BigButton(title: "Continue", systemImage: "arrow.right") { start() }
                .disabled(asking)
        }
        .onAppear {
            // Both answered already (connecting again later): straight to the radio list.
            if !DebugLaunch.active && CBManager.authorization != .notDetermined && location.authorization != .notDetermined { finish() }
        }
        .onChange(of: radio.bluetooth) { _, b in if asking && b != .unknown { askLocation() } }
        .onChange(of: location.authorization) { _, a in if asking && a != .notDetermined { finish() } }
    }

    func start() {
        asking = true
        radio.startBluetooth()
        if CBManager.authorization != .notDetermined || radio.bluetooth != .unknown { askLocation() }
    }

    func askLocation() {
        if location.authorization == .notDetermined { location.requestWhenInUse() } else { finish() }
    }

    func finish() {
        asking = false
        location.start()
        app.route = .scan
    }
}

struct ScanView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    var demoRadios: [DiscoveredRadio]? = nil
    @State private var confirm: DiscoveredRadio?
    @State private var noScreen = false

    var list: [DiscoveredRadio] { demoRadios ?? radio.radios }

    var body: some View {
        // Picking the code is the check (UX review 2 N10): a tired tap can't skip comparing it.
        // Named radios show their name on screen, factory ones a code: the question fits both (UX review 3 NEW-3).
        StepScreen(title: "Which one does your radio's screen show?", subtitle: "Radios nearby, closest first. Tap the name or code you see on your radio.") {
            if noScreen {
                Card { StatusLine(kind: .info, text: "No screen? Hold your radio right next to your phone, away from friends' radios. Yours is then the one marked \"Very close\".") }
            }
            if radio.bluetooth == .off && demoRadios == nil {
                Card { StatusLine(kind: .bad, text: "Bluetooth is off. Turn it on in Control Center.") }
            } else if radio.bluetooth == .unauthorized && demoRadios == nil {
                Card { StatusLine(kind: .bad, text: "EF Mesh isn't allowed to use Bluetooth. Turn it on in Settings, EF Mesh.") }
            }
            if list.isEmpty {
                HStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Looking for radios…").font(.title3).foregroundStyle(p.secondary)
                }
                .padding(.vertical, 20)
                Card {
                    StatusLine(kind: .info, text: "Is it switched on? Most radios show a light or a screen.")
                    StatusLine(kind: .info, text: "Is another radio app open on this phone or a friend's? Close it: a radio talks to one app at a time.")
                }
            }
            if !list.isEmpty {
                // A live result for VoiceOver, and a sign the scan worked (PARITY-REVIEW S5).
                Text(list.count == 1 ? "1 radio found" : "\(list.count) radios found")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(p.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            let mine = list.filter { RadioCode.isFactoryName($0.name) }
            let friends = list.filter { !RadioCode.isFactoryName($0.name) }
            // A borrowed radio usually has a name: when a named one is the closest and very close, it comes first
            // (UX-4 W4-11, as Android).
            if RadioListOrder.namedFirst(own: mine.map(\.rssi), named: friends.map(\.rssi)) {
                named(friends)
                ForEach(mine) { r in row(r) }
            } else {
                ForEach(mine) { r in row(r) }
                named(friends)
            }
        } actions: {
            #if DEBUG
            // Developer only: hidden in screenshot runs (any EFM_ switch) so README/store shots never show it.
            if !DebugLaunch.active {
                Button("Simulator (debug build)") {
                    Task {
                        app.route = .connecting
                        await radio.connectTCP(host: DebugLaunch.tcpHost, port: DebugLaunch.tcpPort)
                    }
                }
                .font(.footnote).foregroundStyle(p.secondary).frame(minHeight: 44)
            }
            #endif
            if !noScreen && !list.isEmpty {
                BigButton(title: "My radio has no screen", style: .secondary) { noScreen = true }
            }
            Button("Not now") { app.finishOnboarding() }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
        }
        .sheet(item: $confirm) { r in
            ConfirmRadioSheet(radio: r) { yes in
                confirm = nil
                if yes { Task { app.route = .connecting; await radio.connect(r) } }
            }
            .environment(\.palette, p)
            .presentationDetents([.medium, .large])
        }
        .onAppear { if demoRadios == nil { radio.startScan() } }
        .onDisappear { radio.stopScan() }
    }

    @ViewBuilder func named(_ friends: [DiscoveredRadio]) -> some View {
        if !friends.isEmpty {
            Text("Radios with a name").font(.headline).foregroundStyle(p.text).padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            Text("Often a friend's. Borrowed one? Tap it, we'll check first.").font(.subheadline).foregroundStyle(p.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(friends) { r in row(r) }
        }
    }

    func row(_ r: DiscoveredRadio) -> some View {
        let code = RadioCode.code(r.name)
        let factory = RadioCode.isFactoryName(r.name)
        return Button {
            // A factory-named radio: tapping its code is the confirmation. A radio with a person's name may be
            // a friend's: ask first.
            if factory { Task { app.route = .connecting; await radio.connect(r) } } else { confirm = r }
        } label: {
            HStack(spacing: 14) {
                if factory, let code {
                    Text(code).font(.system(.largeTitle, design: .monospaced).weight(.heavy)).foregroundStyle(p.accent)
                        .frame(minWidth: 72, alignment: .leading)
                    Text(signalWords(r.rssi)).font(.title3.weight(.semibold)).foregroundStyle(p.text)
                } else {
                    // A named radio: its name as big as a code (what its screen shows), the code under it.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.title.weight(.heavy)).foregroundStyle(p.text)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Text([code.map { "Code \($0)" }, signalWords(r.rssi)].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(p.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(p.secondary)
            }
            .padding(16)
            .frame(minHeight: 64)
            .background(p.card, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(r.name), code \(code.map { $0.map(String.init).joined(separator: " ") } ?? "unknown"), \(signalWords(r.rssi))")
        .accessibilityHint(factory ? "Connects to this radio" : "Asks you to check it's your radio")
    }

    func signalWords(_ rssi: Int) -> String {
        rssi > -60 ? "Very close" : rssi > -75 ? "Close" : rssi > -90 ? "A bit far" : "Far away"
    }
}

/// The 4-character code radios show on their screen (last 4 hex digits of the radio's id; Bluetooth names
/// end in it, e.g. "Meshtastic_9f2a").
enum RadioCode {
    static func code(_ name: String) -> String? {
        guard let m = name.range(of: "[0-9a-fA-F]{4}$", options: .regularExpression) else { return nil }
        return name[m].lowercased()
    }
    /// Still the factory name ("Meshtastic 9f2a", "T-Echo 51c0"): probably nobody's yet.
    static func isFactoryName(_ name: String) -> Bool {
        code(name) != nil && (name.lowercased().hasPrefix("meshtastic") || name.count <= 16)
    }
}

/// "Is this your radio?" before connecting (UX review F01): so nobody rewrites a friend's radio.
struct ConfirmRadioSheet: View {
    @Environment(\.palette) var p
    let radio: DiscoveredRadio
    let done: (Bool) -> Void
    var body: some View {
        let code = RadioCode.code(radio.name)
        let named = !RadioCode.isFactoryName(radio.name)
        let sub: String = {
            switch (named, code) {
            case (true, let c?): return "Its screen shows the name \"\(radio.name)\" or the code \(c)."
            case (true, nil): return "Its screen shows the name \"\(radio.name)\"."
            case (false, let c?): return "Your radio's screen shows \(c)."
            default: return "It's called \"\(radio.name)\"."
            }
        }()
        StepScreen(title: "Is this your radio?", subtitle: sub) {
            if named {
                // The name as big as a code would be, and the code under it (radio screens show both).
                VStack(spacing: 4) {
                    Text(radio.name).font(.system(size: 36, weight: .heavy)).foregroundStyle(p.text)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if let code {
                        Text("Code \(code)").font(.system(.title2, design: .monospaced).weight(.bold)).foregroundStyle(p.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16).padding(.horizontal, 12)
                .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(radio.name)\(code.map { ", code " + $0.map(String.init).joined(separator: " ") } ?? "")")
            } else if let code {
                Text(code).font(.system(size: 64, weight: .heavy, design: .monospaced)).foregroundStyle(p.accent)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            }
            Card {
                StatusLine(kind: .info, text: named ? "Look at your radio's screen: its name or code is at the top, or shows after pressing its button."
                           : "Look at your radio's screen: the code is in its name, often at the top or after pressing its button.")
                StatusLine(kind: .info, text: "No screen? Hold your radio right next to your phone, away from friends' radios. Yours is then the one marked \"Very close\".")
                if !RadioCode.isFactoryName(radio.name) {
                    StatusLine(kind: .warn, text: "This radio has a person's name. If it's a friend's, setting it up would change their radio.")
                }
            }
        } actions: {
            BigButton(title: "Yes, that's mine", systemImage: "checkmark") { done(true) }
            BigButton(title: "No, show the list", style: .secondary) { done(false) }
        }
    }
}

/// While connecting: the pairing code explanation (iOS asks for it itself). After a failure: plain words and
/// Try again; the technical reason is only in the connection log (Advanced).
struct ConnectingView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p

    var body: some View {
        let failed = radio.connectFailed && radio.status != .ready
        let code = RadioCode.code(radio.radioName)
        StepScreen(title: failed ? "Couldn't connect" : code.map { "Connecting to \($0)…" } ?? "Connecting…",
                   subtitle: failed ? "Keep the radio close to your phone and try again." : subtitle) {
            if failed {
                Card {
                    StatusLine(kind: .info, text: "Asked for a code and it failed? In Settings, Bluetooth, tap (i) next to the radio and Forget This Device. Then try again.")
                    StatusLine(kind: .info, text: "Is another radio app connected to it? Close that app first.")
                }
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.vertical, 20)
                Card {
                    Text("If your phone asks for a code").font(.title3.weight(.bold)).foregroundStyle(p.text)
                    Text("Type the 6 digits on your radio's screen.").font(.title3).foregroundStyle(p.text)
                    Text("No screen? Type 123456.").font(.title3.weight(.semibold)).foregroundStyle(p.text)
                        .accessibilityLabel("No screen? Type 1 2 3 4 5 6.")
                }
            }
        } actions: {
            if failed {
                BigButton(title: "Try again", systemImage: "arrow.clockwise") { Task { await radio.retry() } }
            }
            BigButton(title: "Back to the radio list", style: .secondary) {
                Task { await radio.disconnect(); app.route = .scan }
            }
        }
        .onChange(of: radio.status) { _, s in if s == .ready { app.afterConnect() } }
    }

    var subtitle: String {
        switch radio.status {
        case .reconnecting: return "Trying again…"
        case .downloading: return "Almost there…"
        default: return "Keep your radio close."
        }
    }
}
