import Foundation
import EFMeshKit
import MeshtasticProtos

/// CODE-REVIEW-IOS M4: names from strangers and squad names from links, cleaned of hidden characters.
func displayTextTests() {
    section("display text (M4)")
    // M4: names and link squad names from strangers.
    eq(DisplayText.clean("Maya\u{202E}2 etag ta teem"), "Maya2 etag ta teem", "RLO stripped")
    eq(DisplayText.clean("Ow\u{200B}ls\u{FEFF}"), "Owls", "zero-width stripped")
    eq(DisplayText.clean("a\u{2066}b\u{2069}c\u{0007}"), "abc", "isolates and controls stripped")
    eq(DisplayText.clean("two\nlines\t here  "), "two lines here", "newlines and runs of space folded")
    eq(DisplayText.clean("👨\u{200D}👩\u{200D}👧 fam"), "👨\u{200D}👩\u{200D}👧 fam", "emoji ZWJ sequence kept")
    eq(DisplayText.clean(String(repeating: "é", count: 30), maxBytes: 39).utf8.count, 38, "clipped at a character boundary")
    var n = NodeInfo(); n.num = 0x1234; n.user.longName = "\u{202E}Maya"
    eq(n.displayName, "Maya", "display name cleaned")
    n.user.longName = "\u{200B}"; n.user.shortName = "MY"
    eq(n.displayName, "MY", "an invisible long name falls back to the short name")
    n.user.longName = String(repeating: "x", count: 200)
    eq(n.displayName.utf8.count, NodeInfo.nameShownBytes, "overlong name clipped")

    let key = Squad.generateKey()
    let zw = Squad.squadsFromLink(Squad.inviteURL(SquadInfo(name: "Owls\u{200B}", keyBytes: key)))
    check(!zw.ok && zw.squads.isEmpty, "link squad name with a zero-width space refused")
    check(zw.errors.first?.contains("plain name") == true, "refusal in plain words", "\(zw.errors)")
    let long = Squad.squadsFromLink(Squad.inviteURL(SquadInfo(name: "TwelveLetter", keyBytes: key)))
    check(!long.ok, "link squad name over 11 bytes refused")
    let pub = Squad.squadsFromLink(Squad.inviteURL(SquadInfo(name: "LongFast", keyBytes: key)))
    check(!pub.ok, "link squad named like a public channel refused")
    let good = Squad.squadsFromLink(Squad.inviteURL(SquadInfo(name: "Owls", keyBytes: key)))
    eq(good.squads.map(\.name), ["Owls"], "plain link squad name accepted")
}

func radioLogTests() {
    section("shared connection log (L2)")
    let out = RadioLog.redacted(["12:00 connected", "12:01 INFO | Received text msg from=0x1234, id=0x55, msg=meet at gate 2",
                                 "12:02 DEBUG | Decoded payload: where r u"])
    eq(out[0], "12:00 connected", "ordinary line kept")
    check(!out[1].contains("gate 2") && out[1].hasSuffix("(text left out)"), "msg= text left out", out[1])
    check(!out[2].contains("where r u"), "payload line left out", out[2])
}
