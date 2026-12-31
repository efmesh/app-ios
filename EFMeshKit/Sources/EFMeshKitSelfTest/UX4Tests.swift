import Foundation
import EFMeshKit

/// Lead decisions after UX-REVIEW-4-ANDROID, ported to the iPhone with Android's words.
func ux4Tests() {
    section("UX-4: Why can't my squad hear or see me (problem first, passed checks folded)")
    eq(WhyLayout.title, "Why can't my squad hear or see me?", "page title = Help row (Android WHY_TITLE)")
    eq(WhyLayout.helpDetail, "What to fix first, step by step", "Help row detail")
    let quiet = QuietMember(num: 7, name: "Robin", lastHeard: nil, battery: nil)
    let steps: [TalkStep] = [.link(.connected), .settingsGood, .inSquad(name: "Glowworms"), .squadHeard(count: 1),
                             .quietMember(quiet), .locationOff, .undelivered(count: 1), .unrepeated(count: 2)]
    let (shown, fine) = WhyLayout.order(steps)
    eq(shown.map(\.id), ["fail", "seen", "quiet-7", "repeat"], "worth fixing first, then info with a button before info without")
    eq(fine.map(\.id), ["conn", "net", "squad", "heard"], "every passed check in the fold, in diagnosis order")
    eq(WhyLayout.order(steps, focus: .notRepeated).shown.first, .unrepeated(count: 2), "\"Why?\" under a quiet bubble: its card first")
    eq(WhyLayout.order(steps, focus: .notDelivered).shown.first, .undelivered(count: 1), "focus on the undelivered card")
    eq(WhyLayout.order([.link(.connected)], focus: .notRepeated).shown, [], "focus with no such card: nothing moves")
    eq(WhyLayout.order([.noSquad, .nobodyHeard, .radioSettings([.preset])]).shown.map(\.id), ["squad", "net", "heard"],
       "bad before warn, diagnosis order kept within a kind")
    eq(WhyLayout.fineWords(4, anythingToFix: true), "Everything else looks fine (4)", "fold row with something to fix")
    eq(WhyLayout.fineWords(5, anythingToFix: false), "Everything looks fine (5)", "fold row when all is well")
    eq(TalkStep.unrepeated(count: 1).hasButton, false, "no radio repeated: information, no button")
    eq(TalkStep.link(.notConnected).hasButton, true, "not connected: Connect my radio")
}

/// W4-2: one privacy sentence everywhere, and forest-chat said to be public.
func ux4PrivacyTests() {
    section("UX-4: privacy wording (exact, everywhere)")
    eq(AppWords.neverSent, "Never your squad messages or direct messages.", "the Lead's exact sentence")
    eq(AppWords.forestPublic, "Forest-chat is public, so it goes too.", "forest-chat is public")
    eq(AppWords.uplinkWhat, "Your phone passes these on for your radio while the app is connected, using a little phone data: your rough area (about 90 x 65 m) and battery reports. Never your squad messages or direct messages. Forest-chat is public, so it goes too.",
       "phone-sharing row: Android's words, no \"over Wi-Fi\"")
    eq(AppWords.uplinkWhat.lowercased().contains("wi-fi"), false, "no Wi-Fi in the phone row")
}

/// Message status: at most five phrases; "no radio nearby repeated this" is a quiet note, not a status.
func ux4StatusTests() {
    section("UX-4: message status (five phrases, quiet note)")
    let all: [Delivery] = [.sending, .sent, .delivered, .notDelivered, .heard, .notRepeated, .notSent]
    eq(Set(all.map(\.words)).isSubset(of: Set(Delivery.statusPhrases)), true, "every delivery state maps into the five phrases")
    eq(Set(all.map(\.words)).count, 6, "six strings, five phrases (not sent / not delivered are one)")
    eq(all.compactMap(\.quietNote), ["no radio nearby repeated this"], "only a text no radio repeated carries the quiet note")
    eq(Delivery.notRepeated.isFailure, false, "the quiet note is never red")
}

/// Who can see where I am: the squad's three choices plus one sharing switch; the rest in Advanced.
func ux4WhoCanSeeTests() {
    section("UX-4: Who can see where I am (three choices + one switch)")
    eq(AppWords.sharingTitle, "Share with EF Mesh", "the one switch, named as on the website and setup page (Android SHARING_TITLE)")
    eq(AppWords.shareTitle, AppWords.sharingTitle, "Advanced uses the same name")
    eq(AppWords.sharingWhat, "Mesh-health data: your rough area (about 90 x 65 m, 300 x 215 ft) and battery reports, which the server throws away without storing the numbers. No messages, no exact location: never your squad messages or direct messages, and forest-chat text is counted, never kept. Everyone at Forest also sees your rough area on forest-chat. Your radio restarts once to save this.",
       "what it covers, true to the uplink and ingest (Android SHARING_WHAT)")
    eq(AppWords.welcomeWhatLeaves, "Messages and your location go out through your radio. Mesh-health data for EF Mesh can use a little phone data; no messages, no exact location, and you can turn it off.",
       "welcome line (Android WELCOME_WHAT_LEAVES)")
    for w in [AppWords.sharingWhat, AppWords.welcomeWhatLeaves, AppWords.uplinkWhat] {
        eq(w.lowercased().contains("volunteers"), false, "no \"volunteers get battery reports\" claim")
    }
    eq(AppWords.privacyMore, "More choices in Help > Advanced", "link to Advanced (Android PRIVACY_MORE)")
}

/// Map: the radio pill only when something is wrong.
func ux4MapTests() {
    section("UX-4: map radio dot")
    eq(AppWords.showsRadioDot(demo: false, ready: true), true, "connected and fine: the dot")
    eq(AppWords.showsRadioDot(demo: false, ready: false), false, "out of reach / connecting / not connected: the pill")
    eq(AppWords.showsRadioDot(demo: true, ready: true), false, "the demo keeps its pill")
    eq(AppWords.radioDotLabel("Connected to your radio (9f2a)"), "Connected to your radio (9f2a). Opens your radio", "VoiceOver words (Android)")
}

/// Name step: "Use <name>" is the main button while the field is empty (first run only).
func ux4NameTests() {
    section("UX-4: name step (Use <name> as the main button)")
    eq(AppWords.nameOffer(suggestion: "Sunny Owl", typed: "", firstRun: true), "Sunny Owl", "first run, empty field: offer the suggestion")
    eq(AppWords.nameOffer(suggestion: "Sunny Owl", typed: " ", firstRun: true), "Sunny Owl", "spaces only count as empty")
    eq(AppWords.nameOffer(suggestion: "Sunny Owl", typed: "Maya", firstRun: true), nil, "typing turns it back into Continue")
    eq(AppWords.nameOffer(suggestion: "Sunny Owl", typed: "", firstRun: false), nil, "renaming later: unchanged")
    eq(AppWords.nameOffer(suggestion: nil, typed: "", firstRun: true), nil, "no suggestion: Continue")
    eq(AppWords.nameOffer(suggestion: String(repeating: "x", count: 30), typed: "", firstRun: true), nil, "a suggestion too long to save is never offered")
    eq(AppWords.useName("Sunny Owl"), "Use Sunny Owl", "button words (Android)")
    eq(AppWords.keepRadioName, "Keep my radio's name", "the quiet way out")
    eq(AppWords.typeYourOwn, "Or tap the box and type your own.", "hint under the field")
}

/// UX-4 minors ported from Android fcf18bf: accuracy caption, search ranking, named radios first.
func ux4MinorsTests() {
    section("UX-4 minors: accuracy caption, search ranks kinds, named radio first")
    eq(AccuracyCircle.caption(distance: "90 ft"), "You are somewhere in this circle (about 90 ft).", "W4-15: one caption with its size")
    eq(AccuracyCircle.caption(distance: nil), "You are somewhere in this circle.", "no size: the map package's caption")
    eq(PlaceSearch.tier(name: "POD 3", kind: "Drinking water", query: "water"), 0, "W4-12: what a place is ranks first")
    eq(PlaceSearch.tier(name: "Waterpark Shuttle stop", kind: "Shuttle stop", query: "water"), 1, "name starting with it comes after")
    eq(PlaceSearch.tier(name: "North Entrance & Frontier Waterpark", kind: "Entrance", query: "water"), 2, "a word of the name")
    eq(PlaceSearch.tier(name: "Firewater Bar", kind: "Bar", query: "water"), 3, "merely contains it")
    eq(PlaceSearch.tier(name: "Café Stage", kind: "Stage", query: "cafe"), 1, "accents off")
    eq(PlaceSearch.tier(name: "Ranch Arena", kind: "Stage", query: "water"), nil, "no match")
    eq(PlaceSearch.tier(name: "Ranch Arena", kind: "Stage", query: "  "), nil, "empty query")
    eq(RadioListOrder.namedFirst(own: [-70], named: [-45]), true, "W4-11: a named radio right by the phone goes first")
    eq(RadioListOrder.namedFirst(own: [-70], named: [-75]), false, "a far named radio doesn't")
    eq(RadioListOrder.namedFirst(own: [-40], named: [-50]), false, "a closer code keeps codes first")
    eq(RadioListOrder.namedFirst(own: [], named: []), false, "no named radios")
    eq(RadioListOrder.namedFirst(own: [], named: [-55]), true, "only a named one, very close")
}
