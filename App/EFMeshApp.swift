import SwiftUI
import EFMeshKit

@main
struct EFMeshApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    init() {
        // The shared gateway login is injected at build time (never in source); else the test placeholder.
        if let pw = Bundle.main.object(forInfoDictionaryKey: "EFMQTTPassword") as? String, !pw.isEmpty, !pw.hasPrefix("$(") {
            // A radio holds at most 31 bytes and rejects the whole MQTT write otherwise: never ship one it can't take.
            precondition(EFMQTT.fitsRadio(password: pw), "EFMQTTPassword is longer than \(EFMQTT.maxPasswordBytes) bytes: radios reject it")
            EFMQTT.password = pw
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.radio)
                .environmentObject(app.location)
                .environmentObject(app.notifier)
        }
        .onChange(of: phase) { _, p in app.notifier.phase(p) }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @State private var started = false

    var night: Bool { DebugLaunch.theme.map { $0 == .night } ?? app.isNight }

    var body: some View {
        let p = Palette(night: night)
        Group {
            if let s = DebugLaunch.screen { DebugScreen(name: s) } else { routed }
        }
        .environment(\.palette, p)
        .modifier(DebugTextSize())
        .preferredColorScheme(night ? .dark : .light)
        .tint(p.accent)
        .sheet(isPresented: $app.showRadioSheet) { RadioSheet().environment(\.palette, p).presentationDetents([.medium, .large]) }
        .task {
            guard !started else { return }
            started = true
            app.notifier.start(app)
            if let t = DebugLaunch.theme { app.themeMode = t }
            if DebugLaunch.active && DebugLaunch.screen != "layers" { UserDefaults.standard.removeObject(forKey: "hiddenMapChips") }
            if DebugLaunch.active { UserDefaults.standard.removeObject(forKey: "accuracyCaptionClosed") }
            if DebugLaunch.demo == "tryout" { await app.startDemo() }
            else if DebugLaunch.demo != nil { await Demo.start(app) }
            else if DebugLaunch.tcp != nil { await radio.connectTCP(host: DebugLaunch.tcpHost, port: DebugLaunch.tcpPort) }
            else if !DebugLaunch.active { await app.launch() }
        }
        .onOpenURL { url in
            // Squad links (meshtastic.org/e/... or efmesh://) open the join screen.
            app.pendingLink = url.absoluteString
        }
    }

    @ViewBuilder var routed: some View {
        switch app.route {
        case .welcome: WelcomeView()
        case .permissions: PermissionsView()
        case .scan: ScanView()
        case .connecting: ConnectingView()
        case .efCheck: EFCheckView()
        case .squad: SquadChoiceView()
        case .name: NameView(suggest: true) { app.finishOnboarding(toSquadChat: true) }
        case .main: MainTabs()
        }
    }
}

struct MainTabs: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var notifier: MessageNotifier
    @Environment(\.palette) var p

    var body: some View {
        // "Try without a radio": unmistakably fake on every tab, with a way out (UX N01). Stacked above the
        // tabs (not a safe-area inset) so navigation bars inside the tabs keep their place.
        VStack(spacing: 0) {
            if app.demoMode { DemoBanner() }
            if notifier.showAsk { NotificationAskCard(notifier: notifier) }
            tabs
        }
    }

    var tabs: some View {
        TabView(selection: $app.tab) {
            MapTab().tabItem { Label("Map", systemImage: "map.fill") }.tag(Tab.map)
            ChatTab().tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }.tag(Tab.chat)
            SquadTab().tabItem { Label("Squad", systemImage: "person.3.fill") }.tag(Tab.squad)
            HelpTab().tabItem { Label("Help", systemImage: "questionmark.circle.fill") }.tag(Tab.help)
        }
        .toolbarBackground(p.card, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .sheet(item: Binding(get: { app.pendingLink.map(LinkBox.init) }, set: { app.pendingLink = $0?.id })) { l in
            NavigationStack { SquadJoinView(initialLink: l.id) { _ in app.pendingLink = nil } }.environment(\.palette, p)
        }
    }
}

struct LinkBox: Identifiable { let id: String }

/// Pinned over every tab while the demo runs.
struct DemoBanner: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var p
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.circle.fill").font(.title3).accessibilityHidden(true)
            Text("Demo: no radio. The squad and messages are made up.")
                .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { Task { await app.endDemo() } } label: {
                Text("End demo").font(.subheadline.weight(.heavy)).padding(.horizontal, 12).frame(minHeight: 48)
                    .overlay(Capsule().stroke(p.onAccent, lineWidth: 2))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(p.onAccent)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(p.accent.ignoresSafeArea(edges: .top))
        // Readable but capped: at the largest sizes it would otherwise eat a quarter of the screen.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
    }
}

/// Screens opened directly for screenshots (DEBUG only; see DebugLaunch).
struct DebugScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    let name: String

    var body: some View {
        switch name {
        case "welcome": WelcomeView()
        case "permissions": PermissionsView()
        case "scan": ScanView(demoRadios: [
            DiscoveredRadio(id: UUID(), name: "Meshtastic 9f2a", rssi: -52),
            DiscoveredRadio(id: UUID(), name: "Alex's radio 51c3", rssi: -48),
            DiscoveredRadio(id: UUID(), name: "T-Echo 51c0", rssi: -88),
        ])
        case "scanempty": ScanView(demoRadios: [])
        case "connecting": ConnectingView()
        case "confirm": ConfirmRadioSheet(radio: DiscoveredRadio(id: UUID(), name: "Alex's radio 51c3", rssi: -48)) { _ in }
        case "efcheck": EFCheckView()
        case "changes": ChangesView(squad: SquadInfo(name: Demo.squadName, keyBytes: Demo.squadKey), askName: true) { _ in }
        case "changesname": ChangesView(squad: SquadInfo(name: Demo.squadName, keyBytes: Demo.squadKey), askName: true, startOnName: true) { _ in }
        case "squad": SquadChoiceView()
        case "squadstart": NavigationStack { SquadStartView(initialName: "Glowworms") { _ in } }
        case "squadjoin": NavigationStack { SquadJoinView { _ in } }
        case "invite": NavigationStack { InviteView() }
        case "name": NameView(suggest: true) {}
        case "map", "squadstrip": MainTabs().onAppear { app.tab = .map }
        // UX-4: the map with the radio out of reach (the pill instead of the search bar's green dot).
        case "maplost": MainTabs().onAppear { app.tab = .map }
            .task { try? await Task.sleep(for: .seconds(5)); radio.debugOutOfReach() }
        case "chats": MainTabs().onAppear { app.tab = .chat }
        case "sayhi": MainTabs().task { try? await Task.sleep(for: .seconds(3)); app.finishOnboarding(toSquadChat: true) }
        case "notdelivered", "bcaststates": MainTabs().onAppear {
            app.tab = .chat
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if let i = app.squadIndex { app.openChat = .channel(i) } }
        }
        case "notifyask", "notifyaskforgood": MainTabs().onAppear { app.tab = .chat }
        case "whocansee": NavigationStack { ScrollView { WhoCanSee().padding(20) }.background(Palette(night: app.isNight).background.ignoresSafeArea()) }
        // UX-4: Who can see with sharing off; Advanced's sharing part (forest-chat alone, the phone uplink) with sharing on,
        // off, and with a radio on its own Wi-Fi (whocansee-wifi kept as the old name for the last).
        case "whocansee-off": NavigationStack { ScrollView { WhoCanSee().padding(20) }.background(Palette(night: app.isNight).background.ignoresSafeArea()) }
            .task { app.sharing = false; _ = await radio.setSharing(false) }
        case "advanced-sharing", "advanced-wifi", "whocansee-wifi": NavigationStack { AdvancedView() }
        case "advanced-off": NavigationStack { AdvancedView() }.task { app.sharing = false; _ = await radio.setSharing(false) }
        case "chat": MainTabs().onAppear {
            app.tab = .chat
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if let s = radio.squadChannel?.slot { app.openChat = .channel(s) } }
        }
        case "meetask", "meetcard", "you": MainTabs().onAppear { app.tab = .map }
        case "meetchat": MainTabs().onAppear {
            app.tab = .chat
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if let i = app.squadIndex { app.openChat = .channel(i) } }
        }
        case "squadtab": MainTabs().onAppear { app.tab = .squad }
        case "help": MainTabs().onAppear { app.tab = .help }
        case "why": NavigationStack { WhyCantITalk() }
        // After the demo's one failing text (DebugLaunch.failsOneText): the "wasn't delivered" step (SHOTS-IOS-REVIEW).
        case "whyfailed": NavigationStack { WhyCantITalk() }
        // UX-4: Why opened from a bubble's "Why?" (its card on top), and with the "Everything else looks fine" row open.
        case "whyfocus": NavigationStack { WhyCantITalk(focus: .notRepeated) }
        case "whyfine": NavigationStack { WhyCantITalk(initialFineOpen: true) }
        case "advanced": NavigationStack { AdvancedView() }
        case "licence": NavigationStack { SourceAndLicence() }
        case "radio": RadioSheet()
        case "place": PlaceCard(place: Place.all.first { $0.kind == "stage" } ?? Place(name: "Tripolee", kind: "stage", coordinate: .init(latitude: 43.51952, longitude: -86.36842), note: nil))
            .onAppear { app.location.pretend(Demo.me, heading: 20) }
        // "How busy are the stages?" (spec/BUSY.md) with Android's screenshot crowd (busyNodes): the sheet over the map, a stage's card.
        case "busy": MainTabs().onAppear { app.tab = .map }
        case "busyplace": PlaceCard(place: Place.all.first { $0.name == "Tripolee" } ?? Place(name: "Tripolee", kind: "stage", coordinate: .init(latitude: 43.51952, longitude: -86.36842), note: nil))
            .onAppear { app.location.pretend(Demo.me, heading: 20) }
        case "friend": FriendCard(num: Demo.friends[1].0)
        case "search": PlaceSearch { _ in }.onAppear { app.location.pretend(Demo.me) }
        case "nearestnofix": NeedLocationCard(debugStatus: .notDetermined, onShowAll: {})
        case "nearestdenied": NeedLocationCard(debugStatus: .denied, onShowAll: {})
        case "layers": MainTabs().onAppear { app.tab = .map; UserDefaults.standard.set("toilets,food", forKey: "hiddenMapChips") }
        default: Text("Unknown screen \(name)")
        }
    }
}

/// EFM_TEXT=large: accessibility text size for screenshots (DEBUG).
struct DebugTextSize: ViewModifier {
    func body(content: Content) -> some View {
        if DebugLaunch.env["EFM_TEXT"] == "large" { content.dynamicTypeSize(.accessibility2) } else { content }
    }
}
