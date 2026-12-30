import Foundation
import CoreLocation
import EFMeshKit

/// Launch switches for screenshots and simulator testing (environment variables; with simctl pass them
/// as SIMCTL_CHILD_EFM_...). Release builds ignore all of them.
enum DebugLaunch {
    static var env: [String: String] {
        #if DEBUG
        return ProcessInfo.processInfo.environment
        #else
        return [:]
        #endif
    }
    /// Any switch set: skip system prompts and live hardware.
    static var active: Bool { env.keys.contains { $0.hasPrefix("EFM_") } }
    /// Screen to open: welcome, permissions, scan, connecting, efcheck, changes, squad, squadstart, squadjoin,
    /// invite, name, map, layers, place, friend, search, chats, chat, sayhi, squadtab, help, why, advanced, radio,
    /// nearestnofix, nearestdenied, meetask, meetcard, you, meetchat, notdelivered (squad chat with an own message no
    /// other radio repeated: the quiet "no radio nearby repeated this" with Why?), bcaststates (squad chat with every
    /// state an own squad text can show: heard by another radio, no radio nearby repeated this, not sent, sent, sending…), notifyask / notifyaskforgood (the "Get a ping" card; the second as if turned off in Settings),
    /// whocansee-off (Who can see with the sharing switch off), advanced-sharing / advanced-off (Advanced with forest-chat
    /// on its own and the phone-uplink switch; sharing on / off), advanced-wifi = whocansee-wifi (Advanced with a radio that
    /// has its own Wi-Fi: the uplink note instead of the toggle),
    /// whyfailed (Why can't my squad hear or see me? after a squad text no other radio repeated), whyfocus (the same, opened
    /// from the bubble's "Why?": that card first), whyfine (the "Everything else looks fine (N)" row open), squadstrip (the map with its squad strip
    /// already open, for EFM_TEXT=large where it otherwise shows "Squad (3)"), maplost (the map with the radio out of reach:
    /// the pill back instead of the search bar's green dot).
    static var screen: String? { env["EFM_SCREEN"] }
    /// notdelivered and whyfailed (Why can't I talk with that failed message): one own squad text no radio answers.
    static var failsOneText: Bool { ["notdelivered", "whyfailed", "whyfocus", "whyfine", "bcaststates"].contains(screen ?? "") }
    /// bcaststates: also one squad text the radio refuses, one it took but nobody answered yet ("sent") and one it hasn't
    /// taken yet ("sending…", W9-SENT) (spec/PROTOCOL.md "Delivery states").
    static var broadcastStates: Bool { screen == "bcaststates" }
    /// Demo radio: "fresh" (out of the box), "ready" (set up, with a squad and friends; a screenshot fixture
    /// that looks like a real radio) or "tryout" (the "Try without a radio" demo, with its banner).
    static var demo: String? { env["EFM_DEMO"] }
    static var theme: ThemeMode? { env["EFM_THEME"].flatMap(ThemeMode.init(rawValue:)) }
    /// "host:port" of a simulated radio (meshtasticd) to connect to over TCP.
    static var tcp: String? { env["EFM_TCP"] }
    static var tcpHost: String { tcp?.split(separator: ":").first.map(String.init) ?? "127.0.0.1" }
    static var tcpPort: UInt16 { tcp?.split(separator: ":").last.flatMap { UInt16($0) } ?? 4403 }
}

/// Demo content: a radio at the festival with a squad of three and a few messages. One story and cast for both apps
/// (Lead decision after PARITY-REVIEW B38, Android's Demo.kt): Alex, Robin, Kai (no location yet), the Glowworms.
@MainActor
enum Demo {
    static let squadName = "Glowworms"
    static let squadKey = Data((0..<32).map { UInt8(($0 * 37 + 11) & 0xFF) })
    static let me = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 43.5208, longitude: -86.3668),
                               altitude: 200, horizontalAccuracy: 12, verticalAccuracy: 8, timestamp: Date())
    static let friends: [(UInt32, String, String, Double, Double, Double)] = [
        (0x0DE30022, "Alex", "ALX", 43.5224, -86.3622, 2),
        (0x0DE30033, "Robin", "RBN", 43.5178, -86.3690, 25),   // a while ago: "may have moved"
    ]

    /// The radio's name: the "Try without a radio" demo says so everywhere; screenshot fixtures look like a
    /// real radio ("Meshtastic 9f2a", shown as "your radio (9f2a)").
    /// The demo's meeting point (as Android's): the Ranch Arena, after the set, from Kai (no location yet).
    static let meet = MeetPoint(lat: 43.52228, lon: -86.36437, place: "Ranch Arena", note: "after the set")
    static let kai: UInt32 = 0x0DE30044

    static func radioName(_ app: AppModel) -> String { app.demoMode ? "demo radio (not real)" : "Meshtastic 9f2a" }

    /// The screenshot fixture's phone fix is vague (80 m), so the map shows the accuracy circle and its
    /// caption; the "Try without a radio" demo keeps a tight one (no circle), as on Android.
    static let meVague = CLLocation(coordinate: me.coordinate, altitude: 200, horizontalAccuracy: 80, verticalAccuracy: 8, timestamp: Date())

    static func start(_ app: AppModel, ready: Bool = DebugLaunch.demo == "ready") async {
        let r = FakeRadio.fresh28(longName: "Meshtastic 9f2a", shortName: "9f2a")
        r.restartOnCommit = true
        // EFM_SCREEN=notdelivered: one own squad text no other radio repeats ("no radio nearby repeated this", Why?).
        // bcaststates adds one the radio refuses ("not sent", the reason, Send again), one still unanswered ("sent") and
        // one the radio hasn't taken yet ("sending…").
        if DebugLaunch.failsOneText {
            r.failText = { $0 == notDeliveredText ? .maxRetransmit : $0 == notSentText ? .dutyCycleLimit : nil }
            r.silentText = { $0 == stillSentText }
            r.holdText = { $0 == sendingText }
        }
        // Android's demo radio: 2.8.3, so the optional-update note shows (it never blocks Ready, B27).
        r.metadata.firmwareVersion = "2.8.3.65961e2"
        r.autoReply = { text, _ in text.lowercased().contains("where") ? "By the Tripolee speakers, by the big tree" : nil }
        app.location.pretend(app.demoMode ? me : meVague, heading: 20)
        await app.radio.connectDemo(r, name: radioName(app), demo: app.demoMode)
        guard ready else { return }
        let squad = SquadInfo(name: squadName, keyBytes: squadKey)
        if let plan = app.radio.plan(squad: squad, sharing: true) { _ = await app.radio.apply(plan) }
        _ = await app.radio.setName(long: app.demoMode ? "You (demo)" : "Sunny Owl", short: app.demoMode ? "YOU" : "SO")
        let idx = app.radio.squadChannel?.slot ?? 1
        r.peers = friends.map { f in
            FakeRadio.Peer(num: f.0, longName: f.1, shortName: f.2,
                           position: RadioPosition(latitude: f.3, longitude: f.4, altitude: nil, precisionBits: 32, time: Date().addingTimeInterval(-f.5 * 60)),
                           channel: idx, minutesAgo: f.5)
        }
        r.peers.append(FakeRadio.Peer(num: kai, longName: "Kai", shortName: "KAI", position: nil, channel: idx, minutesAgo: 5))
        if DebugLaunch.screen == "whocansee-wifi" || DebugLaunch.screen == "advanced-wifi" {
            // A radio on its own Wi-Fi (the camp's network): Advanced shows the note, not the uplink toggle.
            r.config.network.wifiEnabled = true
            r.config.network.wifiSsid = "Camp Firefly"
        }
        // Reconnect so the session downloads the new nodes.
        await app.radio.connectDemo(r, name: radioName(app), demo: app.demoMode)
        try? await Task.sleep(nanoseconds: 300_000_000)
        r.peerSays("At Tripolee, left side by the big tree", from: friends[0].0, channel: idx, minutesAgo: 9)
        await app.radio.send("On my way!", channel: idx)
        try? await Task.sleep(nanoseconds: 200_000_000)
        r.peerSays("Grabbing water first", from: friends[1].0, channel: idx, minutesAgo: 6)
        // A demo meeting point (Meet here): Kai suggests the Ranch Arena, shown as a pin on the map.
        r.peerSays(Meet.format(meet), from: kai, channel: idx, minutesAgo: 3)
        if DebugLaunch.failsOneText {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            await app.radio.send(notDeliveredText, channel: idx)
        }
        if DebugLaunch.broadcastStates {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            await app.radio.send(notSentText, channel: idx)
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            await app.radio.send(stillSentText, channel: idx)
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            // Not awaited: its hand-over never finishes (FakeRadio.holdText), so it stays "sending…".
            Task { await app.radio.send(sendingText, channel: idx) }
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    static let notDeliveredText = "Saving you a spot by the sound booth"
    static let notSentText = "Water refill at the camp?"
    static let stillSentText = "Leaving now"
    static let sendingText = "Bring the blanket"
}
