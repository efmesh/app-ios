import Foundation
import EFMeshKit

/// Message notifications while backgrounded: which messages notify, grouping, ids, words (Android AlertsTest).
func alertTests() {
    section("message notifications (plan)")
    let me: UInt32 = 0x1111, maya: UInt32 = 0x2222, sam: UInt32 = 0x3333
    let names: [UInt32: String] = [me: "You", maya: "Maya", sam: "Sam"]
    func name(_ n: UInt32) -> String { names[n] ?? String(format: "!%08x", n) }
    var pid: UInt32 = 1
    func msg(_ from: UInt32, to: UInt32 = ChatMessage.broadcast, ch: UInt32 = 1, _ text: String, at: Double, mine: Bool = false) -> ChatMessage {
        pid += 1
        return ChatMessage(packetID: pid, from: from, to: to, channel: ch, text: text, date: Date(timeIntervalSince1970: at), outgoing: mine, delivery: .delivered)
    }
    typealias C = MessageAlerts.Conversation
    func conv(_ m: ChatMessage, demo: Bool = false, squad: UInt32? = 1) -> C? {
        MessageAlerts.conversation(of: m, myNum: me, squadIndex: squad, demo: demo)
    }
    eq(conv(msg(maya, "hi", at: 1)), .channel(1), "squad message notifies")
    eq(conv(msg(maya, ch: 0, "hi", at: 1)), nil, "radio default chat never notifies")
    eq(conv(msg(maya, ch: 2, "hi", at: 1)), nil, "forest-chat never notifies")
    eq(conv(msg(maya, "hi", at: 1), squad: nil), nil, "no squad: channel messages never notify")
    eq(conv(msg(maya, to: me, ch: 0, "psst", at: 1)), .direct(maya), "direct message to me notifies")
    eq(conv(msg(maya, to: sam, ch: 0, "psst", at: 1)), nil, "direct message to someone else: no")
    eq(conv(msg(me, "mine", at: 1, mine: true)), nil, "my own message: no")
    eq(conv(msg(me, "from my radio", at: 1)), nil, "from my own radio: no")
    eq(conv(msg(maya, "hi", at: 1), demo: true), nil, "demo: never")
    eq(MessageAlerts.conversation(of: msg(maya, to: 0x9999, ch: 0, "x", at: 1), myNum: nil, squadIndex: 1, demo: false), .direct(maya),
       "radio number not known yet: a direct message still notifies")

    let unseen = [msg(maya, "one", at: 10), msg(sam, "two", at: 20), msg(maya, ch: 2, "forest", at: 25),
                  msg(sam, to: me, ch: 0, "dm", at: 15)] + (0..<6).map { msg(maya, "line \($0)", at: 30 + Double($0)) }
    let plan = MessageAlerts.plan(unseen, myNum: me, squadIndex: 1, squadName: "Owls", demo: false, name: name)
    eq(plan.count, 2, "two conversations: squad and Sam")
    eq(plan.first?.openKey, "ch:1", "newest conversation first")
    eq(plan.first?.title, "Squad: Owls", "squad title")
    eq(plan.first?.thread, "squad", "squad thread")
    eq(plan.first?.count, 8, "all 8 squad messages counted")
    eq(plan.first?.lines.count, 5, "last 5 lines shown")
    eq(plan.first?.lines.last, .init(who: "Maya", text: "line 5"), "newest line last")
    eq(plan.first?.lines.first?.text, "line 1", "oldest shown is the 4th-from-last")
    eq(plan.first.map { MessageAlerts.countLine($0) } ?? nil, "8 new messages", "count line")
    check(plan.first?.body.hasPrefix("Maya: line 1") ?? false, "squad body: who: what")
    eq(plan.last?.title, "Sam (3333, not in your squad)", "direct title: the person, marked when not in the squad")
    eq(plan.last?.thread, "direct", "direct thread")
    eq(plan.last?.body, "dm", "direct body: just the words")
    eq(plan.last.map { MessageAlerts.countLine($0) } ?? "x", nil, "one message: no count line")
    eq(MessageAlerts.summary(plan), "9 new messages from 2 chats", "summary")
    eq(MessageAlerts.summary(Array(plan.prefix(1))), nil, "one chat: no summary")
    eq(MessageAlerts.plan([msg(maya, "x", at: 1)], myNum: me, squadIndex: 1, squadName: "", demo: false, name: name).first?.title,
       "Squad: your squad", "unnamed squad")
    eq(MessageAlerts.plan(unseen, myNum: me, squadIndex: 1, squadName: "Owls", demo: true, name: name).count, 0, "demo plans nothing")

    eq(MessageAlerts.parseOpenKey("ch:3"), .channel(3), "open key ch")
    eq(MessageAlerts.parseOpenKey(MessageAlerts.openKey(.direct(0xDEAD_BEEF))), .direct(0xDEAD_BEEF), "open key dm round trip")
    eq(MessageAlerts.parseOpenKey("dm:x"), nil, "bad open key")
    eq(MessageAlerts.parseOpenKey("zz:1"), nil, "unknown open key")
    eq(MessageAlerts.parseOpenKey(nil), nil, "no open key")
    eq(MessageAlerts.askText(missed: 1), "1 came in while EF Mesh was closed.", "ask, one")
    eq(MessageAlerts.askText(missed: 3), "3 came in while EF Mesh was closed.", "ask, several")

    section("direct-message alerts: strangers marked, rate-limited (PARITY-REVIEW X1, B33)")
    let squadSet: Set<UInt32> = [maya]
    eq(MessageAlerts.dmSender(maya, name: name, squadMembers: squadSet), "Maya", "a squad friend: just the name")
    eq(MessageAlerts.dmSender(0x0BAD_3C4D, name: { _ in "Maya" }, squadMembers: squadSet), "Maya (3c4d, not in your squad)",
       "a radio outside the squad named like a friend is marked with its short id")
    let dmPlan = MessageAlerts.plan([msg(sam, to: me, ch: 1, "psst", at: 5)], myNum: me, squadIndex: 1, squadName: "Owls",
                                    squadMembers: squadSet, demo: false, name: name)
    eq(dmPlan.first?.title, "Sam (3333, not in your squad)", "lock-screen title marks a DM from outside the squad")
    eq(MessageAlerts.plan([msg(maya, to: me, ch: 1, "psst", at: 5)], myNum: me, squadIndex: 1, squadName: "Owls",
                          squadMembers: squadSet, demo: false, name: name).first?.title, "Maya", "a DM from the squad: the name")
    var lim = MessageAlerts.DMLimit()
    check(lim.allow(from: sam, at: 0), "first DM alert rings")
    check(!lim.allow(from: sam, at: 30), "same sender within 60 s: no second alert")
    check(lim.allow(from: sam, at: 61), "same sender after 60 s: rings")
    check(lim.allow(from: maya, at: 62), "another sender: rings")
    var hour = MessageAlerts.DMLimit()
    var rang = 0
    for i in 0..<15 { if hour.allow(from: UInt32(0x5000 + i), at: Double(i)) { rang += 1 } }
    eq(rang, 10, "at most 10 DM alerts an hour")
    check(hour.allow(from: 0x6000, at: 3601), "after the hour: rings again")
}
