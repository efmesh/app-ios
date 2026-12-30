import Foundation
import SwiftUI
import CoreLocation
import EFMeshKit
import MeshtasticProtos

enum Route: Equatable {
    case welcome, permissions, scan, connecting, efCheck, squad, name, main
}

enum Tab: String, Hashable { case map, chat, squad, help }

/// A chat: the squad, forest-chat, or one radio.
enum Conversation: Hashable, Identifiable {
    case channel(UInt32)
    case direct(UInt32)
    var id: String {
        switch self { case .channel(let c): return "c\(c)"; case .direct(let n): return "d\(n)" }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var route: Route = .welcome
    @Published var tab: Tab = .map
    @Published var openChat: Conversation?
    @Published var showRadioSheet = false
    @Published var findTarget: UInt32?
    /// Bumped by "Find" on a meet bubble: the map opens the meeting point's card and moves there.
    @Published var findMeet = 0
    /// Meeting points this phone marked Done (hidden here only; nothing is sent), newline-separated keys.
    @AppStorage("meetDone") var meetDoneRaw = ""
    @Published var pendingLink: String?
    @AppStorage("onboarded") var onboarded = false
    @AppStorage("themeMode") var themeModeRaw = ThemeMode.auto.rawValue
    /// Sharing with EF Mesh (opt-out, owner: "On, opt-out").
    @AppStorage("sharing") var sharing = true
    /// Phone uplink (MQTT client proxy, "Share network health through my phone"). Owner: on, opt-out.
    @AppStorage("phoneUplink") var phoneUplink = true

    func setPhoneUplink(_ on: Bool) { phoneUplink = on; radio.setUplinkAllowed(on) }
    @Published var now = Date()
    /// "Try without a radio": a demo radio with a made-up squad, clearly labelled (store rule 2).
    @Published var demoMode = false
    /// Onboarding: open the join scanner straight away ("Scan a friend's code").
    @Published var joinFirst = false
    /// First run, "No code" with no squad yet: the Forest settings wait for the squad choice, so What will change
    /// shows once, with the squad in it; "Not now" there still shows it for the Forest settings alone before
    /// anything is written (UX-4 W4-7, as Android).
    @Published var setupPending = false
    /// The name went into the setup save, so the name screen is skipped.
    @Published var namedDuringSetup = false
    /// First run just finished: the squad chat opens once with "Say hi" and the keyboard up (UX N17).
    @Published var sayHi = false

    /// "Connect my radio" from anywhere in the app: the permission explainer (skipped when both are
    /// already answered), then the radio list.
    func connectRadio() async {
        if demoMode { await endDemo() }
        await radio.disconnect()
        route = .permissions
    }

    func afterSquad() {
        if namedDuringSetup { finishOnboarding(toSquadChat: true) } else { route = .name }
    }

    func startDemo() async {
        demoMode = true
        finishOnboarding()
        await Demo.start(self, ready: true)
    }

    func endDemo() async {
        demoMode = false
        await radio.disconnect()
        radio.forgetMessages()
        route = .welcome
        onboarded = false
    }

    let radio = RadioController()
    let location = Location()
    /// Squad and direct message notifications while backgrounded (Notifier.swift).
    let notifier = MessageNotifier()
    private var ticker: Timer?

    var themeMode: ThemeMode {
        get { ThemeMode(rawValue: themeModeRaw) ?? .auto }
        set { themeModeRaw = newValue.rawValue; objectWillChange.send() }
    }

    var isNight: Bool {
        switch themeMode {
        case .day: return false
        case .night: return true
        case .auto:
            let c = location.location?.coordinate
            return SunClock.isNight(at: now, latitude: c?.latitude ?? 43.52, longitude: c?.longitude ?? -86.37)
        }
    }

    init() {
        route = onboarded ? .main : .welcome
        radio.setUplinkAllowed(phoneUplink)
        location.onFix = { [weak self] l in
            guard let self else { return }
            Task { await self.givePhonePosition(l) }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    /// The radio gets the phone's position only when it has no GPS of its own.
    func givePhonePosition(_ l: CLLocation) async {
        let gps = radio.state.config.position.gpsMode
        guard radio.isConnected, gps != .enabled else { return }
        await radio.sendPhonePosition(l.radioPosition)
    }

    func launch() async {
        if onboarded {
            if location.allowed { location.start() }
            await radio.reconnectRemembered()
        }
    }

    /// `toSquadChat`: after first-run setup, land in the squad chat ready to type (when there is a squad).
    func finishOnboarding(toSquadChat: Bool = false) {
        onboarded = true
        route = .main
        tab = .map
        if toSquadChat, let slot = radio.squadChannel?.slot {
            tab = .chat
            sayHi = true
            let c = Conversation.channel(slot)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.openChat = c }
        }
    }

    /// After connecting: EF check first, then squad, then name.
    func afterConnect() {
        if route == .connecting || route == .scan { route = .efCheck }
    }

    func afterEFCheck() {
        route = radio.squad == nil ? .squad : .name
    }

    func conversationTitle(_ c: Conversation) -> String {
        switch c {
        case .channel(let i):
            // Kit AppWords: "Radio default chat (few people use it)", "Chat N" (PARITY-REVIEW S27, S28).
            let ch = radio.state.channels[Int(i)]
            return AppWords.channelTitle(kind: ch.map(EF.classify), name: ch?.settings.name ?? "", index: i)
        case .direct(let n): return radio.name(of: n)
        }
    }

    func messages(in c: Conversation) -> [ChatMessage] {
        switch c {
        case .channel(let i): return radio.messages.filter { !$0.isDirect && $0.channel == i }.sorted { $0.date < $1.date }
        case .direct(let n): return radio.messages.filter { $0.isDirect && ($0.from == n || $0.to == n) }.sorted { $0.date < $1.date }
        }
    }

    /// Squad first, forest-chat second, then direct messages (newest first). The radio's default chat is in
    /// `moreConversations` (PARITY-REVIEW X2, F7).
    var conversations: [Conversation] {
        var out: [Conversation] = []
        if let s = radio.squadChannel?.slot { out.append(.channel(s)) }
        if let f = radio.forestChatChannel?.slot { out.append(.channel(f)) }
        let me = radio.state.myNodeNum
        var seen = Set<UInt32>()
        for m in radio.messages.reversed() where m.isDirect {
            let other = m.from == me ? m.to : m.from
            if seen.insert(other).inserted { out.append(.direct(other)) }
        }
        return out
    }

    /// The radio's default chat, folded under "More chats (1)" so it isn't a second "everyone" chat (UX F32, as
    /// Android): listed once the radio has it, never on top.
    var moreConversations: [Conversation] {
        radio.state.channelList.filter { $0.role != .disabled && EF.classify($0) == .primary }.compactMap { $0.slot }.map { .channel($0) }
    }
}
