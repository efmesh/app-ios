import Foundation
import MeshtasticProtos
import CryptoKit

/// "Why can't I talk?" (docs/TROUBLESHOOT-AUDIT.md section 3, P1-P7): what is wrong, in order, as data.
/// The app turns each step into one plain sentence and one action; this file decides which steps apply.

/// Why the phone isn't talking to the radio (P2). Phone-side causes are kept apart from the radio's.
public enum PhoneLink: Sendable, Equatable {
    case connected
    /// Bluetooth is off on the phone.
    case bluetoothOff
    /// The app isn't allowed to use Bluetooth.
    case bluetoothNotAllowed
    /// The phone and radio don't recognise each other any more (old pairing after a reset or reflash).
    case stalePairing
    /// The remembered radio didn't show up (off, or busy with another app: a radio talks to one app at a time).
    case radioNotFound
    /// Was connected, then lost; when, and the radio's battery then (if known).
    case lost(since: Date, battery: Int?)
    /// Never connected (or after Forget).
    case notConnected
}

/// How a Bluetooth link failed, from the transport's error.
public enum LinkFailure: String, Sendable, Equatable {
    case bluetoothOff, bluetoothNotAllowed, pairing, notFound, other

    /// From an error thrown by a transport (TransportError.kind) or CoreBluetooth (by domain and code).
    public static func classify(_ error: Error) -> LinkFailure {
        if let t = error as? TransportError, t.kind != .other { return t.kind }
        let ns = error as NSError
        // CBError.peerRemovedPairingInformation (14), CBError.encryptionTimedOut (15);
        // CBATTError insufficientAuthentication (5), insufficientEncryption (15), insufficientEncryptionKeySize (12).
        if ns.domain == "CBErrorDomain", [14, 15].contains(ns.code) { return .pairing }
        if ns.domain == "CBATTErrorDomain", [5, 12, 15].contains(ns.code) { return .pairing }
        return classify(reason: "\(error)")
    }

    /// From a reason string (session `disconnected(reason:)`, logs).
    public static func classify(reason: String) -> LinkFailure {
        let r = reason.lowercased()
        if r.contains("pairing") || r.contains("encrypt") || r.contains("authenticat") { return .pairing }
        if r.contains("not allowed") || r.contains("unauthorized") { return .bluetoothNotAllowed }
        if r.contains("bluetooth is off") { return .bluetoothOff }
        if r.contains("not found") { return .notFound }
        return .other
    }
}

/// A checker finding that stops the radio sending or hearing on the Forest mesh (P3). New rules (frequency slot,
/// sending off, sleeping roles, power saving, hop limit, licensed mode) go into efmesh-setup's checker first
/// (TROUBLESHOOT-AUDIT P3), then into both ports; until then only the checker's own ids count, as on Android.
public enum RadioProblem: String, Sendable, CaseIterable {
    case preset, region, primary, role
}

/// One quiet squad member (P4 third row).
public struct QuietMember: Sendable, Equatable {
    public let num: UInt32
    public let name: String
    /// Last heard on the squad channel.
    public let lastHeard: Date?
    public let battery: Int?
    public init(num: UInt32, name: String, lastHeard: Date?, battery: Int?) {
        self.num = num; self.name = name; self.lastHeard = lastHeard; self.battery = battery
    }
}

public enum TalkLevel: String, Sendable { case good, warn, bad, info }

public enum TalkStep: Sendable, Equatable {
    /// The phone-radio link (always first; when not connected nothing else follows).
    case link(PhoneLink)
    /// Forest settings fine and firmware fine.
    case settingsGood
    /// Settings that stop talking, named. Fixed by Set up for Electric Forest.
    case radioSettings([RadioProblem])
    /// Firmware Set up can't fix (checker fw-3x / fw-old): update at efmesh.com/flash.
    case firmware(tooNew: Bool)
    /// Still on the sample squad (checker placeholder / pos-placeholder-N).
    case sampleSquad
    case noSquad
    case inSquad(name: String)
    /// No other radio heard for 15 minutes: out of range.
    case nobodyHeard
    /// Radios heard nearby, none from the squad on the squad channel for 30 minutes: maybe a different squad
    /// (capitals count). `checkCode`: the squad check code a friend's phone must show too.
    case wrongSquad(radiosNearby: Int, squad: String, checkCode: String)
    /// Squad members heard on the squad in the last 30 minutes.
    case squadHeard(count: Int)
    /// One member not heard on the squad for a while (oldest first, at most 3 of these).
    case quietMember(QuietMember)
    /// "They can't see me": the automatic position goes to another chat (checker pos-first, pos-squad-order,
    /// pos-squad-after-forest).
    case locationGoesElsewhere(chat: String)
    /// Squad position off (precision 0).
    case locationOff
    /// The radio has no GPS (and no fixed position) and the app can't use the phone's location.
    case noLocationSource
    case undelivered(count: Int)
    /// Squad or forest-chat texts no other radio repeated (spec/PROTOCOL.md "Delivery states"): a quiet note, not a failure.
    case unrepeated(count: Int)
    case lowBattery(percent: Int)

    public var level: TalkLevel {
        switch self {
        case .link(let l): return l == .connected ? .good : .bad
        case .settingsGood, .inSquad, .squadHeard: return .good
        case .radioSettings, .firmware, .noSquad, .sampleSquad: return .bad
        case .nobodyHeard, .wrongSquad, .locationGoesElsewhere, .noLocationSource, .undelivered, .lowBattery: return .warn
        case .quietMember, .locationOff, .unrepeated: return .info
        }
    }

    /// Stable ids for the screen and tests.
    public var id: String {
        switch self {
        case .link: return "conn"
        case .settingsGood, .radioSettings: return "net"
        case .firmware: return "fw"
        case .sampleSquad: return "sample"
        case .noSquad, .inSquad: return "squad"
        case .nobodyHeard, .wrongSquad, .squadHeard: return "heard"
        case .quietMember(let m): return "quiet-\(m.num)"
        case .locationGoesElsewhere, .locationOff: return "seen"
        case .noLocationSource: return "gps"
        case .undelivered: return "fail"
        case .unrepeated: return "repeat"
        case .lowBattery: return "bat"
        }
    }

    /// The step's card has a button that fixes it (the app's WhyAction): every problem has one; quiet members,
    /// "no radio nearby repeated", low battery and the passed checks only inform.
    public var hasButton: Bool {
        switch self {
        case .link(let l): return l != .connected
        case .radioSettings, .firmware, .sampleSquad, .noSquad, .nobodyHeard, .wrongSquad, .locationGoesElsewhere,
             .locationOff, .noLocationSource, .undelivered: return true
        case .settingsGood, .inSquad, .squadHeard, .quietMember, .unrepeated, .lowBattery: return false
        }
    }

    /// Which link into the page this step answers ("Why?" under a chat bubble).
    public var focus: WhyFocus? {
        switch self {
        case .unrepeated: return .notRepeated
        case .undelivered: return .notDelivered
        default: return nil
        }
    }
}

/// What a link into Why can't my squad hear or see me is about: "Why?" under a chat bubble opens with its own card
/// first (UX-REVIEW-4 W4-1, Android WhyFocus).
public enum WhyFocus: String, Sendable { case notRepeated, notDelivered }

/// How the Why page shows the diagnosis (Lead decision after UX-4, Android whyLayout): the thing to fix first
/// (problems, then worth fixing, then information; cards with a fix button first within each), and every passed check
/// folded into one "Everything else looks fine (N)" row. A link with a focus puts that card on top. `TalkDiagnosis.steps`
/// keeps its step-by-step order; this is only how the page shows it.
public enum WhyLayout {
    /// The page title and its Help row: people ask "why can't Robin see me?" as often as "why can't I talk?".
    public static let title = "Why can't my squad hear or see me?"
    public static let helpDetail = "What to fix first, step by step"

    public static func order(_ steps: [TalkStep], focus: WhyFocus? = nil) -> (shown: [TalkStep], fine: [TalkStep]) {
        func rank(_ l: TalkLevel) -> Int { switch l { case .bad: return 0; case .warn: return 1; case .info: return 2; case .good: return 3 } }
        let fine = steps.filter { $0.level == .good }
        // Stable: equal ranks keep the diagnosis order.
        var open = steps.enumerated().filter { $0.element.level != .good }
            .sorted { a, b in
                let ka = (rank(a.element.level), a.element.hasButton ? 0 : 1, a.offset)
                let kb = (rank(b.element.level), b.element.hasButton ? 0 : 1, b.offset)
                return ka < kb
            }
            .map(\.element)
        if let f = focus, let i = open.firstIndex(where: { $0.focus == f }) { open.insert(open.remove(at: i), at: 0) }
        return (open, fine)
    }

    /// The folded row: "Everything else looks fine (4)", or without "else" when nothing needs fixing.
    public static func fineWords(_ n: Int, anythingToFix: Bool) -> String {
        (anythingToFix ? "Everything else looks fine" : "Everything looks fine") + " (\(n))"
    }
}

public struct TalkInputs: Sendable {
    public var link: PhoneLink
    public var state: RadioState
    public var findings: [Finding]
    public var messages: [ChatMessage]
    /// The app may use the phone's location (While Using granted).
    public var phoneLocationAllowed: Bool
    public var now: Date

    public init(link: PhoneLink, state: RadioState, findings: [Finding], messages: [ChatMessage] = [], phoneLocationAllowed: Bool, now: Date = Date()) {
        self.link = link; self.state = state; self.findings = findings; self.messages = messages
        self.phoneLocationAllowed = phoneLocationAllowed; self.now = now
    }
}

public enum TalkDiagnosis {
    public static let rangeWindow: TimeInterval = 15 * 60
    public static let squadRecent: TimeInterval = 30 * 60

    static let positionOrder: Set<String> = ["pos-first", "pos-squad-order", "pos-squad-after-forest"]

    /// The step-by-step "why can't I talk", first problem first (same steps and order as Android's whySteps).
    public static func steps(_ i: TalkInputs) -> [TalkStep] {
        guard i.link == .connected else { return [.link(i.link)] }
        var out: [TalkStep] = [.link(.connected)]
        let ids = Set(i.findings.map(\.id))
        let s = i.state

        // P3: every setting that stops talking, named; firmware apart (Set up can't fix it).
        let problems = RadioProblem.allCases.filter { ids.contains($0.rawValue) }
        let fw: TalkStep? = ids.contains("fw-3x") ? .firmware(tooNew: true) : ids.contains("fw-old") ? .firmware(tooNew: false) : nil
        if problems.isEmpty && fw == nil { out.append(.settingsGood) }
        if !problems.isEmpty { out.append(.radioSettings(problems)) }
        if let fw { out.append(fw) }
        let canHear = problems.isEmpty && fw == nil

        let squad = s.squadChannel
        let sample = ids.contains("placeholder") || ids.contains { $0.hasPrefix("pos-placeholder-") }
        if sample { out.append(.sampleSquad) }
        if let squad {
            out.append(.inSquad(name: squad.settings.name))
            // P4: range or a different squad, from the radios heard lately (no 2-hour wait).
            if canHear {
                func age(_ d: Date?) -> TimeInterval { d.map { i.now.timeIntervalSince($0) } ?? .infinity }
                let others = s.otherNodes.filter { age($0.lastHeardDate) <= rangeWindow }.count
                let members = s.roster.current(now: i.now).filter { $0.num != s.myNodeNum }
                let recent = members.filter { age($0.lastHeardOnSquad) <= squadRecent }
                if others == 0 {
                    out.append(.nobodyHeard)
                } else if recent.isEmpty {
                    out.append(.wrongSquad(radiosNearby: others, squad: squad.settings.name, checkCode: squadCheckCode(squad)))
                } else {
                    out.append(.squadHeard(count: recent.count))
                    let quiet = members.filter { age($0.lastHeardOnSquad) > squadRecent }.sorted { $0.lastHeardOnSquad < $1.lastHeardOnSquad }.prefix(3)
                    for m in quiet {
                        let n = s.nodes[m.num]
                        let name = n.map(\.displayName) ?? (m.longName.isEmpty ? (m.shortName.isEmpty ? String(format: "!%08x", m.num) : m.shortName) : m.longName)
                        let b = n.flatMap { $0.hasDeviceMetrics ? Int($0.deviceMetrics.batteryLevel) : nil }.flatMap { (0...100).contains($0) ? $0 : nil }
                        out.append(.quietMember(QuietMember(num: m.num, name: name, lastHeard: m.lastHeardOnSquad, battery: b)))
                    }
                }
            }
            // P5: they can hear me but can't see me on the map.
            let prec = squad.settings.moduleSettings.positionPrecision
            if !ids.isDisjoint(with: positionOrder) { out.append(.locationGoesElsewhere(chat: firstPositionChat(s))) }
            else if prec == 0 { out.append(.locationOff) }
            if prec != 0 && radioHasNoGPS(s) && !i.phoneLocationAllowed { out.append(.noLocationSource) }
        } else if !sample {
            out.append(.noSquad)
        }

        let failed = i.messages.filter { $0.outgoing && $0.delivery == .notDelivered }.count
        if failed > 0 { out.append(.undelivered(count: failed)) }
        let unrepeated = i.messages.filter { $0.outgoing && $0.delivery == .notRepeated }.count
        if unrepeated > 0 { out.append(.unrepeated(count: unrepeated)) }
        if let me = s.me, me.hasDeviceMetrics {
            let b = Int(me.deviceMetrics.batteryLevel)
            if b >= 1 && b <= 20 { out.append(.lowBattery(percent: b)) }
        }
        return out
    }

    /// The radio can't place itself: no GPS (or it's off) and no fixed position.
    public static func radioHasNoGPS(_ s: RadioState) -> Bool { s.config.position.gpsMode != .enabled && !s.config.position.fixedPosition }

    /// Which chat the radio sends its automatic position to first, in plain words (as Android).
    static func firstPositionChat(_ s: RadioState) -> String {
        guard let c = s.channelList.filter({ $0.role != .disabled && $0.settings.moduleSettings.positionPrecision != 0 }).min(by: { $0.index < $1.index }) else { return "another chat" }
        switch EF.classify(c) {
        case .primary: return "the radio default chat"
        case .forestChat: return "forest-chat"
        default: return c.settings.name.isEmpty ? "another chat" : c.settings.name
        }
    }

    /// A short code to compare squads by eye: two phones in the same squad show the same name and code. A hash of
    /// the name (capitals count) and the key, so it gives nothing away. Same formula as Android: the first 2 bytes
    /// of SHA-256(UTF-8 name bytes + key bytes), upper-case hex.
    public static func squadCheckCode(_ ch: Channel) -> String {
        squadCheckCode(name: ch.settings.name, key: ch.settings.psk)
    }

    public static func squadCheckCode(name: String, key: Data) -> String {
        Array(SHA256.hash(data: Data(name.utf8) + key)).prefix(2).map { String(format: "%02X", $0) }.joined()
    }

    /// The phone link from what the app knows (P2), first match as on Android: Bluetooth off, not allowed, old
    /// pairing, lost (was connected), not showing up (a 20 s look found nothing, or 2+ failed tries), else not
    /// connected.
    public static func phoneLink(connected: Bool, bluetoothOff: Bool, bluetoothNotAllowed: Bool, failure: LinkFailure?,
                                 searchingSince: Date?, failedAttempts: Int = 0, lostAt: Date?, lastBattery: Int?, now: Date = Date()) -> PhoneLink {
        if connected { return .connected }
        if bluetoothOff || failure == .bluetoothOff { return .bluetoothOff }
        if bluetoothNotAllowed || failure == .bluetoothNotAllowed { return .bluetoothNotAllowed }
        if failure == .pairing { return .stalePairing }
        if let lostAt { return .lost(since: lostAt, battery: lastBattery.flatMap { (0...100).contains($0) ? $0 : nil }) }
        if failure == .notFound || failedAttempts >= 2 { return .radioNotFound }
        if let s = searchingSince, now.timeIntervalSince(s) >= 20 { return .radioNotFound }
        return .notConnected
    }
}
