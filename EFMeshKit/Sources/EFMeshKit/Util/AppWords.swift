import Foundation

/// Words and small rules the app screens share with Android, kept in the Kit so the self-test checks them
/// (efmesh-app docs/PARITY-REVIEW.md "keep" column and the Lead decisions after it).
public enum AppWords {
    /// What never leaves for EF Mesh, in the same words everywhere (Lead decision after UX-4, W4-2; Android NEVER_SENT).
    public static let neverSent = "Never your squad messages or direct messages."
    /// The honest other half: forest-chat is public, so the reports carry it too.
    public static let forestPublic = "Forest-chat is public, so it goes too."
    /// The radio's sharing switch, named as on the website and the setup page (Android PlainWords.SHARE_TITLE).
    public static let shareTitle = "Share with EF Mesh"
    /// What that switch shares, true to the code: public-channel packets with OK to MQTT; efmesh-ingest keeps the
    /// latest rough area (19 bits, about 90 x 65 m at Forest), counts telemetry and text without storing them
    /// (Android PlainWords.SHARE_WHAT).
    public static let shareWhat = "Mesh-health data: your rough area (about 90 x 65 m, 300 x 215 ft) and battery reports, which the server throws away without storing the numbers. "
        + "No messages, no exact location: never your squad messages or direct messages, and forest-chat text is counted, never kept."
    /// The welcome screen's "what leaves" line (Android WELCOME_WHAT_LEAVES).
    public static let welcomeWhatLeaves = "Messages and your location go out through your radio. Mesh-health data for EF Mesh can use a little phone data; no messages, no exact location, and you can turn it off."
    /// The phone uplink row (Android UPLINK_WHAT): no "over Wi-Fi" (most radios have none).
    public static let uplinkWhat = "Your phone passes these on for your radio while the app is connected, using a little phone data: your rough area (about 90 x 65 m) and battery reports. "
        + neverSent + " " + forestPublic

    /// Who can see where I am: the squad's three choices plus this one switch (Lead decision after UX-4, Android
    /// SHARING_TITLE / SHARING_WHAT / PRIVACY_MORE); forest-chat alone and the phone uplink are in Advanced.
    public static let sharingTitle = shareTitle
    public static let sharingWhat = shareWhat + " Everyone at Forest also sees your rough area on forest-chat. Your radio restarts once to save this."
    public static let privacyMore = "More choices in Help > Advanced"

    /// The composer counter: from 150 bytes (50 left; Lead decision), "Too long" past the 200-byte limit.
    public static let counterFrom = 150
    public static func composerCounter(bytes: Int) -> String? {
        if bytes < counterFrom { return nil }
        if bytes > TextLimits.messageBytes { return "Too long: remove \(bytes - TextLimits.messageBytes)" }
        return "\(TextLimits.messageBytes - bytes) letters left"
    }

    /// The squad-name counter (S13): what to do when over, as the chat counter.
    public static func squadNameCounter(bytes: Int) -> String {
        bytes > Squad.nameMaxBytes ? "Too long: remove \(bytes - Squad.nameMaxBytes)" : "\(Squad.nameMaxBytes - bytes) left"
    }

    /// A channel conversation's title (S27, S28): the default chat is never a second "everyone" chat; "Chat N" counts
    /// slots from 1, as Android.
    public static func channelTitle(kind: ChannelKind?, name: String, index: UInt32) -> String {
        switch kind {
        case .squad?: return "Squad: \(name)"
        case .forestChat?: return "forest-chat (everyone)"
        case .primary?: return "Radio default chat (few people use it)"
        default: return name.isEmpty ? "Chat \(index + 1)" : name
        }
    }

    /// The Squad tab's one-line "Who can see where I am" (F1, Android privacySummary). Precisions as the radio has
    /// them (nil = no such channel); `known` = the radio's settings were read (now or last time).
    public static func whoCanSeeSummary(squad: Int?, forest: Int?, known: Bool, connected: Bool) -> String {
        guard known else { return "Connect your radio to see and change this." }
        func word(_ p: Int?) -> String? { p.map { $0 == 0 ? "off" : $0 >= 32 ? "exact spot" : "rough area" } }
        let parts = [word(squad).map { "Squad: \($0)" }, word(forest).map { "Forest: \($0)" }].compactMap { $0 }
        let now = parts.isEmpty ? "Nothing shared yet" : parts.joined(separator: " · ")
        return connected ? now : "\(now) (when last connected)"
    }

    /// "Ready for Electric Forest" (B27, Lead decision): nothing red or yellow left, except that an optional firmware
    /// update (fw-behind) never blocks it. Tips are fine.
    public static func isEFReady(_ findings: [Finding]) -> Bool {
        !findings.contains { $0.sev != .info && $0.id != "fw-behind" }
    }

    /// Help > Check my radio (S20, F10): with the radio away it says when it was last checked, never a live "Ready".
    public static func forestCheck(known: Bool, connected: Bool, ready: Bool) -> String {
        if !known { return "Connect your radio to check it" }
        if !connected { return ready ? "Last checked while connected: ready" : "Last checked while connected: needs changes" }
        return ready ? "Ready for Electric Forest" : "See what needs changing"
    }

    /// The map's search bar: a green dot instead of the radio pill when the (real) radio is connected and all is well;
    /// the pill comes back for out of reach, connecting, not connected and the demo (UX-4 W4-3, Android RadioDot).
    public static func showsRadioDot(demo: Bool, ready: Bool) -> Bool { !demo && ready }
    /// What VoiceOver hears for the dot: "Connected to your radio (9f2a). Opens your radio".
    public static func radioDotLabel(_ status: String) -> String { "\(status). Opens your radio" }

    /// The first-run name step (UX-4 T1, Android 03adce9): while the field is empty the main button is the suggestion
    /// itself ("Use Sunny Owl": one tap names and saves) and "Keep my radio's name" is the quiet way out; the keyboard
    /// opens only when the field is tapped. Typing a name turns the main button back into Continue. nil = no offer.
    public static func nameOffer(suggestion: String?, typed: String, firstRun: Bool) -> String? {
        guard firstRun, typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let s = suggestion?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              TextLimits.bytes(s) <= TextLimits.longNameBytes else { return nil }
        return s
    }
    public static func useName(_ n: String) -> String { "Use \(n)" }
    public static let keepRadioName = "Keep my radio's name"
    public static let typeYourOwn = "Or tap the box and type your own."

    /// Screen-reader prefix of a status line (S18).
    public static let a11yGood = "OK", a11yWarn = "Worth fixing", a11yBad = "Problem", a11yInfo = "Note"

    /// What VoiceOver hears for the map (PARITY-REVIEW X7, S43; Android mapSummary): the year, you, who of the squad
    /// is on it (with how old each spot is), who has no spot yet, the meeting point, and where to go next.
    public struct MapFriend: Sendable { public let name: String, age: String, stale: Bool
        public init(name: String, age: String, stale: Bool) { self.name = name; self.age = age; self.stale = stale } }
    public static func mapSummary(year: String, youOnMap: Bool, placed: [MapFriend], noSpot: [String], squadHidden: Bool,
                                  meet: String?) -> String {
        var parts = [year.isEmpty ? "Festival map." : "Festival map, \(year) layout."]
        parts.append(youOnMap ? "You are on the map." : "Your location isn't on the map.")
        if !placed.isEmpty || !noSpot.isEmpty {
            if squadHidden { parts.append("Your squad is hidden on the map.") }
            else if !placed.isEmpty {
                parts.append((placed.count == 1 ? "1 friend on the map: " : "\(placed.count) friends on the map: ")
                             + placed.map { "\($0.name), \($0.age)" + ($0.stale ? ", may have moved" : "") }.joined(separator: ", ") + ".")
            }
        }
        if !noSpot.isEmpty { parts.append("No location yet from \(noSpot.joined(separator: ", ")).") }
        if let meet { parts.append(meet) }
        parts.append("Find places with the search box or Nearest below; your squad is also on the Squad tab.")
        return parts.joined(separator: " ")
    }

    /// The squad strip on the map (PARITY-REVIEW X3, Android Map.kt SquadStrip): each chip's second line, "2 min ago"
    /// or "25 min ago, may have moved" once the spot is over 15 min old (never "may have moved" for someone not heard).
    public static func squadChipAge(_ ago: String, stale: Bool, heard: Bool = true) -> String {
        stale && heard ? "\(ago), may have moved" : ago
    }
    /// What VoiceOver hears for one chip (Android's words).
    public static func squadChipLabel(name: String, age: String) -> String { "\(name), \(age). Message or find" }
    /// At large text the strip folds into one button (Android: font scale 1.3 and up).
    public static func squadFold(count: Int) -> String { "Squad (\(count))" }
    public static func squadFoldLabel(count: Int) -> String { "Squad, \(count). Shows your friends" }
}
