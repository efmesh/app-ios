import Foundation
import MeshtasticProtos

// "How busy are the stages?": worked out on the phone from the radios it already hears, counted against the
// stage areas of the map year (map/package/years/<year>/busy.json). Nothing is sent or uploaded. The rule,
// words and limits are efmesh-app spec/BUSY.md; spec/vectors/busy.json is the shared test (same as Android's Busy.kt).

public enum BusyLevel: String, Sendable, CaseIterable {
    case few, quiet, normal, busy, packed
    public var words: String {
        switch self {
        case .few: return "Not sure"
        case .quiet: return "Quiet"
        case .normal: return "Normal"
        case .busy: return "Busy"
        case .packed: return "Packed"
        }
    }
}

public struct BusyRule: Sendable, Equatable {
    public var heardWithinMin: Int, positionWithinMin: Int, minRadios: Int, exactMarginM: Double, coarsestPrecisionBits: Int
    public init(heardWithinMin: Int, positionWithinMin: Int, minRadios: Int, exactMarginM: Double, coarsestPrecisionBits: Int) {
        self.heardWithinMin = heardWithinMin; self.positionWithinMin = positionWithinMin; self.minRadios = minRadios; self.exactMarginM = exactMarginM; self.coarsestPrecisionBits = coarsestPrecisionBits
    }
}

public struct BusyStage: Sendable, Equatable, Identifiable {
    public let id: String, name: String, kind: String
    public let labelLat: Double, labelLon: Double
    /// Closed ring of (lon, lat).
    public let area: [(lon: Double, lat: Double)]
    public let normalAt: Int, busyAt: Int, packedAt: Int
    public static func == (a: BusyStage, b: BusyStage) -> Bool { a.id == b.id && a.name == b.name && a.normalAt == b.normalAt && a.busyAt == b.busyAt && a.packedAt == b.packedAt }
}

/// One radio as the estimate sees it. heardMs: its last packet of any kind (the later of last heard and positionMs);
/// positionMs: when its position arrived.
public struct BusyRadio: Sendable, Equatable {
    public var lat: Double?, lon: Double?, precisionBits: Int, heardMs: Int64?, positionMs: Int64?, role: Int
    public init(lat: Double?, lon: Double?, precisionBits: Int, heardMs: Int64?, positionMs: Int64?, role: Int) {
        self.lat = lat; self.lon = lon; self.precisionBits = precisionBits; self.heardMs = heardMs; self.positionMs = positionMs; self.role = role
    }
}

public struct BusyAreas: Sendable, Equatable {
    public let year: Int, placeholder: Bool, rule: BusyRule, stages: [BusyStage]
    /// The layout year of the areas; not `year` when this year's venue map isn't out and an earlier one stands in.
    public let stagesFrom: Int
    public var carried: Bool { stagesFrom != year }

    public init(year: Int, placeholder: Bool, rule: BusyRule, stages: [BusyStage], stagesFrom: Int? = nil) {
        self.year = year; self.placeholder = placeholder; self.rule = rule; self.stages = stages; self.stagesFrom = stagesFrom ?? year
    }

    /// The busy file (or the vectors' "busy" object). nil when it isn't one.
    public static func parse(_ o: [String: Any]) -> BusyAreas? {
        guard let r = o["rule"] as? [String: Any], let ss = o["stages"] as? [[String: Any]],
              let hw = (r["heardWithinMin"] as? NSNumber)?.intValue, let pw = (r["positionWithinMin"] as? NSNumber)?.intValue, let mr = (r["minRadios"] as? NSNumber)?.intValue,
              let em = (r["exactMarginM"] as? NSNumber)?.doubleValue, let cb = (r["coarsestPrecisionBits"] as? NSNumber)?.intValue else { return nil }
        var stages: [BusyStage] = []
        for s in ss {
            guard let id = s["id"] as? String, let name = s["name"] as? String, let l = s["label"] as? [NSNumber], l.count == 2,
                  let a = s["area"] as? [[NSNumber]], let n = (s["normalAt"] as? NSNumber)?.intValue,
                  let b = (s["busyAt"] as? NSNumber)?.intValue, let p = (s["packedAt"] as? NSNumber)?.intValue else { return nil }
            stages.append(BusyStage(id: id, name: name, kind: s["kind"] as? String ?? "", labelLat: l[1].doubleValue, labelLon: l[0].doubleValue,
                                    area: a.compactMap { $0.count == 2 ? (lon: $0[0].doubleValue, lat: $0[1].doubleValue) : nil },
                                    normalAt: n, busyAt: b, packedAt: p))
        }
        let year = (o["year"] as? NSNumber)?.intValue ?? 0
        return BusyAreas(year: year, placeholder: o["placeholder"] as? Bool ?? false,
                         rule: BusyRule(heardWithinMin: hw, positionWithinMin: pw, minRadios: mr, exactMarginM: em, coarsestPrecisionBits: cb), stages: stages,
                         stagesFrom: (o["stagesFrom"] as? NSNumber)?.intValue ?? year)
    }

    public static func parse(data: Data) -> BusyAreas? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { parse($0) }
    }
}

/// The answer: one level per stage, in the file's order. Counts are never kept, so they can't be shown.
public struct BusyReport: Sendable, Equatable {
    public let anyHeard: Bool
    public let levels: [(stage: BusyStage, level: BusyLevel)]
    public func level(of stageID: String) -> BusyLevel? { levels.first { $0.stage.id == stageID }?.level }
    public func level(named name: String) -> BusyLevel? { levels.first { $0.stage.name == name }?.level }
    public static func == (a: BusyReport, b: BusyReport) -> Bool {
        a.anyHeard == b.anyHeard && a.levels.map { "\($0.stage.id)=\($0.level.rawValue)" } == b.levels.map { "\($0.stage.id)=\($0.level.rawValue)" }
    }
}

public enum Busy {
    public static let metresPerDegree = 111_320.0
    /// ROUTER, ROUTER_CLIENT, REPEATER, ROUTER_LATE, CLIENT_BASE: they sit still on purpose, not people.
    public static let infraRoles: Set<Int> = [2, 3, 4, 11, 12]

    /// How far outside an area a position may be and still count there, in metres; nil = too rough to place.
    public static func marginM(precisionBits: Int, lat: Double, rule: BusyRule) -> Double? {
        if precisionBits <= 0 || precisionBits >= 32 { return rule.exactMarginM }
        if precisionBits < rule.coarsestPrecisionBits { return nil }
        let h = pow(2.0, Double(32 - precisionBits)) * 1e-7 * metresPerDegree
        let w = h * cos(lat * .pi / 180)
        return max(rule.exactMarginM, 0.5 * hypot(h, w))
    }

    /// Metres from the point to the ring: 0 inside (even-odd), else to the nearest edge. Flat earth round the point.
    public static func distanceM(lat: Double, lon: Double, ring: [(lon: Double, lat: Double)]) -> Double {
        guard !ring.isEmpty else { return .infinity }
        let k = cos(lat * .pi / 180) * metresPerDegree
        let xs = ring.map { ($0.lon - lon) * k }, ys = ring.map { ($0.lat - lat) * metresPerDegree }
        var inside = false, best = Double.infinity
        var j = ring.count - 1
        for i in 0..<ring.count {
            let xi = xs[i], yi = ys[i], xj = xs[j], yj = ys[j]
            if (yi > 0) != (yj > 0) && 0 < (xj - xi) * (0 - yi) / (yj - yi) + xi { inside.toggle() }
            let dx = xj - xi, dy = yj - yi, len2 = dx * dx + dy * dy
            let t = len2 == 0 ? 0 : min(1, max(0, -(xi * dx + yi * dy) / len2))
            best = min(best, hypot(xi + t * dx, yi + t * dy))
            j = i
        }
        return inside ? 0 : best
    }

    public static func level(count n: Int, stage s: BusyStage, rule: BusyRule) -> BusyLevel {
        if n < rule.minRadios { return .few }
        if n < s.normalAt { return .quiet }
        if n < s.busyAt { return .normal }
        if n < s.packedAt { return .busy }
        return .packed
    }

    public static func estimate(_ areas: BusyAreas, radios: [BusyRadio], nowMs: Int64) -> BusyReport {
        let rule = areas.rule
        var counts = [Int](repeating: 0, count: areas.stages.count)
        var anyHeard = false
        for r in radios {
            guard let lat = r.lat, let lon = r.lon, !(lat == 0 && lon == 0) else { continue }
            if infraRoles.contains(r.role) { continue }
            guard let heard = r.heardMs, nowMs - heard <= Int64(rule.heardWithinMin) * 60_000 else { continue }
            guard let fix = r.positionMs, nowMs - fix <= Int64(rule.positionWithinMin) * 60_000 else { continue }
            anyHeard = true
            guard let m = marginM(precisionBits: r.precisionBits, lat: lat, rule: rule) else { continue }
            var at = -1, best = Double.infinity
            for (i, s) in areas.stages.enumerated() {
                let d = distanceM(lat: lat, lon: lon, ring: s.area)
                if d <= m && d < best { best = d; at = i }
            }
            if at >= 0 { counts[at] += 1 }
        }
        return BusyReport(anyHeard: anyHeard, levels: areas.stages.enumerated().map { (i, s) in (s, level(count: counts[i], stage: s, rule: rule)) })
    }

    /// A radio from the node list: its last position, when that arrived (the session stamps a timeless position with its
    /// receive time) and when we last heard anything from it (seconds -> ms).
    public static func radio(_ n: NodeInfo) -> BusyRadio {
        let p = n.radioPosition
        let fix = p?.time.map { Int64($0.timeIntervalSince1970 * 1000) }
        let heard = [n.lastHeard > 0 ? Int64(n.lastHeard) * 1000 : nil, fix].compactMap { $0 }.max()
        return BusyRadio(lat: p?.latitude, lon: p?.longitude, precisionBits: Int(p?.precisionBits ?? 0), heardMs: heard, positionMs: fix,
                         role: n.hasUser ? n.user.role.rawValue : 0)
    }

    public static func estimate(_ areas: BusyAreas, nodes: [NodeInfo], now: Date) -> BusyReport {
        estimate(areas, radios: nodes.map(radio), nowMs: Int64(now.timeIntervalSince1970 * 1000))
    }
}

/// The card's words (spec/BUSY.md "Words", identical on Android).
public enum BusyWords {
    public static let button = "How busy?"
    public static let buttonSpoken = "How busy are the stages?"
    public static let title = "How busy are the stages?"
    public static let subtitle = "About how busy, from radios near you."
    public static func footnote(_ r: BusyRule) -> String {
        "A guess made on your phone from the radios it hears: only radios that share their location, heard in the last \(r.heardWithinMin) minutes. Nothing is sent."
    }
    public static let tuning = "The levels are still being tuned."
    public static let noStages = "This year's map has no stages yet."
    public static func carried(_ fromYear: Int) -> String { "Stage areas: \(fromYear) layout, may change." }
    public static let notConnected = "Connect your radio to see how busy the stages are."
    public static func nothingHeard(_ r: BusyRule) -> String {
        "Your radio hasn't heard anyone's location in the last \(r.heardWithinMin) minutes. Try again in a few minutes, or nearer the stages."
    }
    public static let oldData = "Your radio isn't connected, so this is from what it heard before."
    public static let fewDetail = "Too few radios here to tell."
    public static let placeAbout = "About, from radios near you."
    public static func placeLine(_ l: BusyLevel) -> String { "How busy: \(l.words)" }
    public static func placeDetail(_ l: BusyLevel) -> String { l == .few ? fewDetail : placeAbout }
    public static func row(_ stage: String, _ l: BusyLevel) -> String { "\(stage): \(l.words)" }
}

/// What the card shows: one message, or the list (with a note when the radio isn't connected).
public enum BusyView: Sendable, Equatable {
    case noStages
    case notConnected
    case nothingHeard(BusyRule)
    /// carriedFrom: the layout year of the stage areas when it isn't the map's year (caveat on the card), else nil.
    case levels(BusyReport, rule: BusyRule, placeholder: Bool, oldData: Bool, carriedFrom: Int?)

    public static func of(_ areas: BusyAreas?, nodes: [NodeInfo], connected: Bool, now: Date) -> BusyView {
        guard let areas, !areas.stages.isEmpty else { return .noStages }
        return of(areas, report: Busy.estimate(areas, nodes: nodes, now: now), connected: connected)
    }

    public static func of(_ areas: BusyAreas, report r: BusyReport, connected: Bool) -> BusyView {
        if areas.stages.isEmpty { return .noStages }
        if !r.anyHeard { return connected ? .nothingHeard(areas.rule) : .notConnected }
        return .levels(r, rule: areas.rule, placeholder: areas.placeholder, oldData: !connected, carriedFrom: areas.carried ? areas.stagesFrom : nil)
    }

    public var report: BusyReport? { if case let .levels(r, _, _, _, _) = self { return r }; return nil }
}
