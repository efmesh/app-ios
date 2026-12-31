import Foundation
import SwiftUI
import EFMeshKit
import MeshtasticProtos

/// The app's view of the radio: wraps one RadioSession and republishes its events on the main actor.
@MainActor
final class RadioController: ObservableObject {
    @Published private(set) var status: ConnectionStatus = .idle
    @Published private(set) var state = RadioState()
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var radios: [DiscoveredRadio] = []
    @Published private(set) var bluetooth: BLECentral.Power = .unknown
    @Published private(set) var radioName: String = ""
    @Published var lastError: String?
    @Published var applying = false
    /// The last connect attempt failed (the screen shows "Couldn't connect" + Try again; the reason goes to the log).
    @Published private(set) var connectFailed = false
    /// Connected to the "Try without a radio" demo radio (labelled demo everywhere).
    @Published private(set) var isDemo = false
    /// "Why can't I talk?" (P2): how the link last failed, when a working link dropped, since when the app has been
    /// looking for the radio, failed tries, and the radio's battery while connected.
    @Published private(set) var linkFailure: LinkFailure?
    @Published private(set) var lostAt: Date?
    @Published private(set) var searchingSince: Date?
    @Published private(set) var failedAttempts = 0
    private(set) var lastBattery: Int?
    /// The phone uplink for this radio (Bluetooth radios only; never the demo or a simulated radio).
    @Published private(set) var uplinkStatus: PhoneUplink.Status = .off(.noRadio)
    private var uplink: PhoneUplink?
    /// The person's setting, in builds that have the uplink (AppModel keeps it current).
    private(set) var uplinkAllowed = Uplink.available
    private var retryStart: (() async -> Void)?
    private(set) var logLines: [String] = []

    private(set) var session: RadioSession?
    private var ble: BLECentral?
    private var listen: Task<Void, Never>?
    /// The radio we connect to again on launch.
    @AppStorage("lastRadioID") private var lastRadioID: String = ""
    @AppStorage("lastRadioName") private var lastRadioName: String = ""

    var isConnected: Bool { status == .ready }
    var hasRememberedRadio: Bool { !lastRadioID.isEmpty }

    // MARK: words

    /// The radio's 4-character code (what its screen shows), from its Bluetooth name or its id.
    var radioCode: String? { RadioCode.code(radioName) ?? state.myNodeNum.map { String(format: "%04x", $0 & 0xFFFF) } }
    /// "Your radio (9f2a)" instead of the factory name "Meshtastic 9f2a" (UX review 3 NEW-9, as Android).
    var radioLabel: String {
        if isDemo { return "Demo radio (not real)" }
        return radioCode.map { "Your radio (\($0))" } ?? "Your radio"
    }

    var statusWords: String {
        let code = radioCode
        let n = code.map { "your radio (\($0))" } ?? "your radio"
        if isDemo {
            switch status {
            case .ready: return "Demo radio (not real)"
            case .idle, .disconnected: return "Demo ended. Tap to connect a radio."
            default: return "Starting the demo radio (not real)…"
            }
        }
        switch status {
        // PARITY-REVIEW S17: "out of reach" (Why's word), no code in the passing states (it is in Connected).
        case .idle: return "No radio connected. Tap to connect."
        case .connecting: return "Connecting…"
        case .downloading: return "Reading your radio…"
        case .ready: return "Connected to \(n)"
        case .reconnecting: return "Radio out of reach. Trying again…"
        case .disconnected: return "Radio not connected. Tap to connect."
        }
    }

    // MARK: Bluetooth

    /// Start Bluetooth (this is what shows the system prompt the first time).
    func startBluetooth() {
        if ble == nil {
            let c = BLECentral()
            c.onPower = { [weak self] p in Task { @MainActor in self?.bluetooth = p } }
            c.onRadios = { [weak self] r in Task { @MainActor in self?.radios = r } }
            ble = c
        }
    }

    func startScan() { startBluetooth(); ble?.startScan() }
    func stopScan() { ble?.stopScan() }

    func connect(_ r: DiscoveredRadio) async {
        startBluetooth()
        guard let ble else { return }
        stopScan()
        lastRadioID = r.id.uuidString
        lastRadioName = r.name
        retryStart = { [weak self] in await self?.connect(r) }
        await start(ble.transport(for: r.id, name: r.name), name: r.name, uplink: true)
    }

    /// Connect again to the radio used last time (on launch).
    func reconnectRemembered() async {
        guard let id = UUID(uuidString: lastRadioID), session == nil else { return }
        startBluetooth()
        guard let ble else { return }
        retryStart = { [weak self] in await self?.reconnectRemembered() }
        await start(ble.transport(for: id, name: lastRadioName), name: lastRadioName, uplink: true)
    }

    /// "Try again" after a failed connect: the same radio, the same way.
    func retry() async { await retryStart?() }

    func connectTCP(host: String, port: UInt16) async {
        retryStart = { [weak self] in await self?.connectTCP(host: host, port: port) }
        await start(TCPTransport(host: host, port: port), name: "simulated radio")
    }

    /// A FakeRadio: the "Try without a radio" demo (`demo: true`) or a screenshot fixture.
    func connectDemo(_ radio: FakeRadio, name: String, demo: Bool) async {
        retryStart = { [weak self] in await self?.connectDemo(radio, name: name, demo: demo) }
        await start(radio, name: name, persistRoster: false)
        isDemo = demo
    }

    /// The made-up demo chat must not stay after the demo ends.
    func forgetMessages() { messages = [] }

    func forgetRadio() async {
        await disconnect()
        lastRadioID = ""
        lastRadioName = ""
    }

    private func start(_ t: RadioTransport, name: String, persistRoster: Bool = true, uplink withUplink: Bool = false) async {
        await disconnect()
        // Another radio: its chat isn't this one's (PARITY-REVIEW B18). The same radio again keeps it.
        if t.label != lastTransportLabel { messages = [] }
        lastTransportLabel = t.label
        radioName = name
        connectFailed = false
        let s = RadioSession(transport: t)
        session = s
        // The squad roster from last time (who was heard on the squad); demo and fixtures never touch it.
        self.persistRoster = persistRoster
        if persistRoster, let r = Self.loadRoster() { await s.seedRoster(r) }
        // The phone uplink runs per radio session, only for a real radio over Bluetooth (a simulated radio's settings
        // point at the real EF broker, and tests never talk to a non-local broker).
        if withUplink && Uplink.available {
            let u = PhoneUplink(session: s, allowed: uplinkAllowed, log: { [weak self] line in Task { @MainActor in self?.addLog(line) } })
            uplink = u
            await u.setOnStatus { [weak self] st in Task { @MainActor in self?.uplinkStatus = st } }
            await u.start()
        }
        let events = await s.events()
        listen = Task { [weak self] in
            for await e in events { self?.handle(e) }
        }
        do {
            try await s.connect()
            await sync()
            lastError = nil
        } catch {
            // The technical reason goes to the connection log (Advanced), never on the screen.
            logLines.append("\(Date().formatted(date: .omitted, time: .standard)) connect failed: \(error)")
            connectFailed = true
            linkFailure = LinkFailure.classify(error)
            // Keep trying in the background (radio switched off, out of reach).
            if case .disconnected = await s.status { await s.startReconnecting() }
        }
    }

    /// Take status and state straight from the session (events arrive a moment later).
    func sync() async {
        guard let s = session else { return }
        status = await s.status
        state = await s.state
        rememberSharing()
    }

    func disconnect() async {
        if let u = uplink { await u.stop() }
        uplink = nil
        uplinkStatus = .off(.noRadio)
        listen?.cancel(); listen = nil
        if let s = session { await s.disconnect() }
        session = nil
        status = .idle
        state = RadioState()
        isDemo = false
        linkFailure = nil; lostAt = nil; searchingSince = nil; failedAttempts = 0
    }

    /// Why the phone isn't talking to the radio, from the phone's side (TROUBLESHOOT-AUDIT P2).
    var phoneLink: PhoneLink {
        TalkDiagnosis.phoneLink(connected: isConnected, bluetoothOff: bluetooth == .off, bluetoothNotAllowed: bluetooth == .unauthorized,
                                failure: linkFailure, searchingSince: searchingSince, failedAttempts: failedAttempts,
                                lostAt: lostAt, lastBattery: lastBattery)
    }

    #if DEBUG
    /// Screenshots (EFM_SCREEN=maplost): the map as if the radio just went out of reach, so the pill is back.
    func debugOutOfReach() { status = .reconnecting(attempt: 1) }
    #endif

    private func trackLink(_ c: ConnectionStatus) {
        switch c {
        case .ready:
            searchingSince = nil; failedAttempts = 0; linkFailure = nil; lostAt = nil
        case .connecting:
            if searchingSince == nil { searchingSince = Date() }
        case .reconnecting(let attempt):
            if searchingSince == nil { searchingSince = Date() }
            failedAttempts = max(0, attempt - 1)
        case .disconnected, .downloading, .idle:
            break
        }
        guard let s = session else { return }
        Task { [weak self] in
            let f = await s.lastLinkFailure, l = await s.lostAt
            await MainActor.run {
                guard let self, self.session === s else { return }
                if let f { self.linkFailure = f }
                if let l { self.lostAt = l }
            }
        }
    }

    private func handle(_ e: SessionEvent) {
        switch e {
        case .connection(let c): status = c; trackLink(c)
        case .state(let s):
            state = s
            rememberSharing()
            if let m = s.me, m.hasDeviceMetrics, m.deviceMetrics.batteryLevel > 0 { lastBattery = Int(m.deviceMetrics.batteryLevel) }
            saveRoster(s.roster)
            if !s.longName.isEmpty, radioName == "simulated radio" || radioName.isEmpty { radioName = s.longName }
        case .message(let m):
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i] = m }
            else {
                messages.append(m)
                // 500 per chat, 5000 in all, non-squad chats first (Kit ChatHistory, PARITY-REVIEW B18).
                if messages.count > ChatHistory.perConversation {
                    messages = ChatHistory.capped(messages, squadSlot: squadChannel?.slot, me: state.myNodeNum)
                }
            }
        case .log(let t): addLog(t)
        }
    }

    private func addLog(_ t: String) {
        logLines.append("\(Date().formatted(date: .omitted, time: .standard)) \(t)")
        if logLines.count > 2000 { logLines.removeFirst(500) }
    }

    /// "Share network health through my phone" (Who can see where I am). A phone setting: no radio write.
    func setUplinkAllowed(_ on: Bool) {
        uplinkAllowed = Uplink.available && on
        if let u = uplink { let a = uplinkAllowed; Task { await u.setAllowed(a) } }
    }

    // MARK: EF rules on the live radio

    var snapshot: EFSnapshot { EFSnapshot(state) }

    func findings(sharing: Bool) -> [Finding] { state.configComplete ? EF.check(snapshot, sharingOptIn: sharing) : [] }

    /// "Ready for Electric Forest": nothing red or yellow left (tips are fine); an optional firmware update never
    /// blocks it (Kit AppWords.isEFReady, Lead decision after PARITY-REVIEW B27).
    func isEFReady(sharing: Bool) -> Bool {
        state.configComplete && AppWords.isEFReady(findings(sharing: sharing))
    }

    /// The squad: the first real private channel (exact position).
    var squadChannel: Channel? { state.squadChannel }
    var squad: SquadInfo? { squadChannel.map { SquadInfo(name: $0.settings.name, keyBytes: $0.settings.psk) } }
    var forestChatChannel: Channel? { state.channelList.first { $0.role != .disabled && EF.classify($0) == .forestChat } }

    /// Squad members: radios heard on the squad channel within the festival window (whatever channel their last
    /// packet came on), each with its exact squad spot (Kit SquadRoster, TROUBLESHOOT-AUDIT P1).
    var squadMembers: [NodeInfo] {
        guard squadChannel != nil else { return [] }
        return state.squadMembers()
    }

    /// A squad member as the screens show them (exact squad spot), else the radio's own record.
    func member(_ num: UInt32) -> NodeInfo? { squadMembers.first { $0.num == num } ?? state.nodes[num] }

    // MARK: squad roster storage

    private var persistRoster = true
    private var lastTransportLabel = ""
    private var savedRoster: SquadRoster?
    private static let rosterKey = "squadRoster"

    /// The roster holds friends' names and exact squad spots with times, so it lives in its own file, left out of
    /// iCloud and computer backups (CODE-REVIEW-IOS L3). Protection stays "until first unlock": Bluetooth can
    /// relaunch the app in the background while the phone is locked, and it must be able to read the file then.
    private static var rosterFile: URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        return dir.appendingPathComponent("squad-roster.json")
    }

    /// nil with `unreadable` = a file is there but can't be read now (phone not unlocked since it started): then this
    /// session must not overwrite it.
    private static func loadRoster() -> SquadRoster? {
        // Older builds kept it in UserDefaults: move it once.
        if let old = UserDefaults.standard.data(forKey: rosterKey) {
            UserDefaults.standard.removeObject(forKey: rosterKey)
            if let r = try? JSONDecoder().decode(SquadRoster.self, from: old) { writeRoster(old); return r }
        }
        guard let f = rosterFile, FileManager.default.fileExists(atPath: f.path) else { return nil }
        guard let d = try? Data(contentsOf: f) else { rosterUnreadable = true; return nil }
        return try? JSONDecoder().decode(SquadRoster.self, from: d)
    }
    private static var rosterUnreadable = false

    @discardableResult
    private static func writeRoster(_ d: Data) -> Bool {
        guard var f = rosterFile else { return false }
        do {
            try d.write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var v = URLResourceValues(); v.isExcludedFromBackup = true
            try f.setResourceValues(v)
            return true
        } catch { return false }
    }

    private func saveRoster(_ r: SquadRoster) {
        guard persistRoster, !isDemo, !Self.rosterUnreadable, r != savedRoster, let d = try? JSONEncoder().encode(r) else { return }
        if Self.writeRoster(d) { savedRoster = r }
    }

    func plan(squad: SquadInfo?, sharing: Bool) -> EFSetupPlan? {
        guard state.configComplete else { return nil }
        return try? Profile.planEfSetup(snapshot, squad: squad, sharing: sharing)
    }

    /// Apply the EF setup in one save. The radio restarts; the session reconnects by itself.
    /// With `name`, the rename goes into the same save: one restart for settings, squad and name.
    func apply(_ plan: EFSetupPlan, name: (long: String, short: String)? = nil) async -> Bool {
        guard let session else { return false }
        applying = true
        defer { applying = false }
        do {
            var writes = plan.writes
            if let name, !name.long.trimmingCharacters(in: .whitespaces).isEmpty {
                // Only the two name fields (and the radio's own licence flags): never a User from a packet (H1).
                let short = name.short.isEmpty ? TextLimits.autoShortName(name.long) : name.short
                writes.append(await session.ownerWrite(longName: name.long, shortName: short))
                await session.markRenamed()
            }
            try await session.apply(writes)
            await sync()
            // A real radio restarts a few seconds after the save: wait for the drop, then the fresh download.
            let start = Date()
            var dropped = false
            while Date().timeIntervalSince(start) < 60 {
                try await Task.sleep(nanoseconds: 500_000_000)
                if status != .ready { dropped = true }
                if dropped && status == .ready { await sync(); break }
                if !dropped && Date().timeIntervalSince(start) > 12 { break }
            }
            return true
        } catch {
            lastError = Self.saveFailed(error, "The radio didn't take the settings")
            return false
        }
    }

    /// Location precision of one chat (32 exact, 19 about 300 ft, 0 off). A channel write: no restart.
    func setPrecision(channel index: Int, bits: UInt32) async -> Bool {
        guard let session, var ch = state.channels[index] else { return false }
        ch.settings.moduleSettings.positionPrecision = bits
        do { try await session.apply([RadioSession.write(setChannel: ch)], transaction: false); await sync(); return true }
        catch { lastError = Self.saveFailed(error, "Not saved"); return false }
    }

    /// Share with EF Mesh (rough area and battery reports), exactly as efmesh-setup sets them for this choice: off also
    /// turns forest-chat's rough position off (Profile.sharingWrites; Lead decision after UX review 2).
    func setSharing(_ on: Bool) async -> Bool {
        guard let session, state.configComplete else { return false }
        do {
            let writes = try Profile.sharingWrites(snapshot, on: on)
            if writes.isEmpty { return true }
            try await session.apply(writes); await sync(); return true
        } catch { lastError = Self.saveFailed(error, "Not saved"); return false }
    }

    // MARK: last known sharing (shown read-only while disconnected, UX N09)

    @AppStorage("lastSquadPrecision") private(set) var lastSquadPrecision = -1
    @AppStorage("lastForestPrecision") private(set) var lastForestPrecision = -1
    @AppStorage("lastSquadName") private(set) var lastSquadName = ""

    private func rememberSharing() {
        guard state.configComplete else { return }
        lastSquadPrecision = squadChannel.map { Int($0.settings.moduleSettings.positionPrecision) } ?? -1
        lastSquadName = squadChannel?.settings.name ?? ""
        lastForestPrecision = forestChatChannel.map { Int($0.settings.moduleSettings.positionPrecision) } ?? -1
    }

    func setName(long: String, short: String) async -> Bool {
        guard let session else { return false }
        do { try await session.setOwner(longName: long, shortName: short); await sync(); return true }
        catch { lastError = Self.saveFailed(error, "Couldn't set the name"); return false }
    }

    /// The radio's own refusal is already a whole plain sentence naming what wasn't saved (Kit WriteRefused).
    nonisolated static func saveFailed(_ error: Error, _ fallback: String) -> String {
        (error as? WriteRefused)?.description ?? "Not saved. Keep your radio close and try again."
    }

    func send(_ text: String, channel: UInt32, to: UInt32 = ChatMessage.broadcast) async {
        guard let session else { return }
        do { _ = try await session.sendText(text, channel: channel, to: to) }
        catch { lastError = Self.notSent(error) }
    }

    /// A direct message: always on the squad's slot, never slot 0 (Kit `sendDirect`, PARITY-REVIEW B2).
    func sendDirect(_ text: String, to: UInt32) async {
        guard let session else { return }
        do { _ = try await session.sendDirect(text, to: to) }
        catch { lastError = Self.notSent(error) }
    }

    /// The Kit's own refusals are plain sentences; anything else stays in the log, never on screen (PARITY-REVIEW S8).
    nonisolated static func notSent(_ error: Error) -> String {
        (error as? SessionError)?.description ?? "Not sent. Keep your radio close and try again."
    }

    func sendPhonePosition(_ p: RadioPosition) async {
        guard let session, isConnected else { return }
        try? await session.sendPhonePosition(p)
    }

    func node(_ num: UInt32) -> NodeInfo? { state.nodes[num] }
    func name(of num: UInt32) -> String {
        if num == state.myNodeNum { return "You" }
        return state.nodes[num]?.displayName ?? String(format: "!%08x", num)
    }

    /// The connection log as shared from Help. The radio's own log repeats received texts ("Received text msg ...
    /// msg=..."): those lines are left out, so a log shared for troubleshooting never carries squad or DM text (L2).
    var logText: String { RadioLog.redacted(logLines).joined(separator: "\n") }
}
