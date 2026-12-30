import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

/// Meshtastic's Bluetooth service. ToRadio takes one protobuf per write; FromRadio returns one
/// protobuf per read (empty = nothing waiting); FromNum notifies when there is something to read.
public enum MeshtasticBLE {
    public static let service = CBUUID(string: "6BA1B218-15A8-461F-9FA8-5DCAE273EAFD")
    public static let toRadio = CBUUID(string: "F75C76D2-129E-4DAD-A1DD-7866124401E7")
    public static let fromRadio = CBUUID(string: "2C55E69E-4993-11ED-B878-0242AC120002")
    public static let fromNum = CBUUID(string: "ED9DA18C-A800-4F66-A670-AA7547E34453")
    public static let logRadio = CBUUID(string: "5A3D6E49-06E6-4423-9944-E9DE8CDF9547")
}

/// A radio seen while scanning.
public struct DiscoveredRadio: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var rssi: Int
    public var lastSeen: Date
    public init(id: UUID, name: String, rssi: Int, lastSeen: Date = Date()) {
        self.id = id; self.name = name; self.rssi = rssi; self.lastSeen = lastSeen
    }
}

/// Owns the one CBCentralManager: scanning for radios and connecting to one.
/// Create it only after the person has read the Bluetooth explanation (creating it can show the
/// system prompt). Callbacks arrive on the main queue.
public final class BLECentral: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    public enum Power: Sendable { case unknown, on, off, unauthorized, unsupported }

    public var onPower: ((Power) -> Void)?
    public var onRadios: (([DiscoveredRadio]) -> Void)?

    private var manager: CBCentralManager!
    private(set) public var power: Power = .unknown
    private var radios: [UUID: DiscoveredRadio] = [:]
    private var wantScan = false
    fileprivate var transports: [UUID: BLETransport] = [:]
    private var powerWaiters: [CheckedContinuation<Void, Error>] = []

    public override init() {
        super.init()
        #if os(iOS)
        // State restoration: iOS can relaunch the app in the background for the radio it was connected to.
        manager = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "efmesh.central"])
        #else
        manager = CBCentralManager(delegate: self, queue: .main)
        #endif
    }

    /// Radios iOS handed back after relaunching the app (state restoration). The app reconnects to its
    /// remembered radio by id, so this only records them.
    public private(set) var restoredRadioIDs: [UUID] = []

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        restoredRadioIDs = ps.map(\.identifier)
    }
    #endif

    /// Radios sorted strongest first.
    public var sortedRadios: [DiscoveredRadio] { radios.values.sorted { $0.rssi > $1.rssi } }

    public func startScan() {
        wantScan = true
        if manager.state == .poweredOn {
            manager.scanForPeripherals(withServices: [MeshtasticBLE.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    public func stopScan() {
        wantScan = false
        if manager.state == .poweredOn { manager.stopScan() }
    }

    public func transport(for id: UUID, name: String) -> BLETransport {
        if let t = transports[id] { return t }
        let t = BLETransport(central: self, id: id, name: name)
        transports[id] = t
        return t
    }

    fileprivate var cb: CBCentralManager { manager }

    fileprivate func waitPoweredOn() async throws {
        if manager.state == .poweredOn { return }
        try await withCheckedThrowingContinuation { k in
            DispatchQueue.main.async {
                if self.manager.state == .poweredOn { k.resume() } else { self.powerWaiters.append(k) }
            }
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: power = .on
        case .poweredOff: power = .off
        case .unauthorized: power = .unauthorized
        case .unsupported: power = .unsupported
        default: power = .unknown
        }
        onPower?(power)
        if central.state == .poweredOn {
            let w = powerWaiters; powerWaiters = []
            w.forEach { $0.resume() }
            if wantScan { startScan() }
        } else if central.state == .unauthorized || central.state == .unsupported || central.state == .poweredOff {
            let w = powerWaiters; powerWaiters = []
            let kind: LinkFailure = central.state == .poweredOff ? .bluetoothOff : .bluetoothNotAllowed
            w.forEach { $0.resume(throwing: TransportError("Bluetooth is off or not allowed", kind: kind)) }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi RSSI: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? "Radio"
        let r = RSSI.intValue
        guard r < 0 else { return } // 127 = unavailable
        radios[p.identifier] = DiscoveredRadio(id: p.identifier, name: name, rssi: r, lastSeen: Date())
        let cutoff = Date().addingTimeInterval(-20)
        radios = radios.filter { $0.value.lastSeen > cutoff }
        onRadios?(sortedRadios)
    }

    public func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        transports[p.identifier]?.didConnect(p)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        transports[p.identifier]?.failed("could not connect: \(error?.localizedDescription ?? "unknown")", kind: error.map(LinkFailure.classify) ?? .other)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        transports[p.identifier]?.failed(error?.localizedDescription ?? "radio disconnected", kind: error.map(LinkFailure.classify) ?? .other)
    }
}

/// One radio over Bluetooth. All CoreBluetooth work happens on the main queue.
public final class BLETransport: NSObject, RadioTransport, CBPeripheralDelegate, @unchecked Sendable {
    public let id: UUID
    public let name: String
    public var label: String { "bluetooth \(name)" }

    private weak var central: BLECentral?
    private var peripheral: CBPeripheral?
    private var toRadio: CBCharacteristic?
    private var fromRadio: CBCharacteristic?
    private var cont: AsyncStream<TransportEvent>.Continuation?
    private var opening: CheckedContinuation<Void, Error>?
    private var writeWaiters: [CheckedContinuation<Void, Error>] = []
    private var drain = DrainState()
    /// Counts opens, so a first-connect timer only ever ends the open that started it.
    private var openID = 0
    /// How long the person's own Connect waits for the radio before "Couldn't connect" (M2).
    public var firstConnectTimeout: TimeInterval = 15
    /// A background reconnect gives up after this and lets the session's backoff try again, so a radio that iOS
    /// never finds can't hold one open for ever while the app runs (PARITY-REVIEW B13). Timers don't run while iOS
    /// has the app suspended, so the pending connect that wakes it in the background stays.
    public var backgroundConnectTimeout: TimeInterval = 120
    /// A FromRadio read with no answer for this long ends the link (spec section 3: an ESP32 can block a read for
    /// about 20 s during the download; the SDK allows 30 s for the first one).
    public var readTimeout: TimeInterval = 30
    private var readSeq = 0
    private var readPending = false
    /// How the link last failed (read by the session for "Why can't I talk?").
    public private(set) var lastFailure: LinkFailure?

    init(central: BLECentral, id: UUID, name: String) {
        self.central = central
        self.id = id
        self.name = name
    }

    public func open() async throws -> AsyncStream<TransportEvent> { try await open(firstConnect: false) }

    /// One BLETransport per radio lives as long as the app (BLECentral caches it), so every open starts from a
    /// clean slate: a read or an open left over from a link that dropped must not stall this one (H3, M6).
    public func open(firstConnect: Bool) async throws -> AsyncStream<TransportEvent> {
        guard let central else { throw TransportError("Bluetooth is not ready") }
        try await central.waitPoweredOn()
        let (stream, cont) = AsyncStream<TransportEvent>.makeStream()
        let timeout = firstConnect ? firstConnectTimeout : backgroundConnectTimeout
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            DispatchQueue.main.async {
                if let old = self.opening { self.opening = nil; old.resume(throwing: TransportError("replaced by a newer connect")) }
                if let old = self.cont { self.cont = nil; old.yield(.closed(reason: "replaced by a newer connect")); old.finish() }
                self.drain.reset()
                self.toRadio = nil; self.fromRadio = nil
                guard let p = central.cb.retrievePeripherals(withIdentifiers: [self.id]).first else {
                    k.resume(throwing: TransportError("radio not found; scan again", kind: .notFound))
                    return
                }
                self.openID += 1
                let myOpen = self.openID
                self.cont = cont
                self.opening = k
                self.peripheral = p
                p.delegate = self
                central.cb.connect(p, options: nil)
                // iOS never times out a connect: without this the person's tap (or a background reconnect) waits for ever.
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    guard self.openID == myOpen, self.opening != nil else { return }
                    central.cb.cancelPeripheralConnection(p)
                    self.failed("the radio didn't answer", kind: .notFound)
                }
            }
        }
        return stream
    }

    fileprivate func didConnect(_ p: CBPeripheral) {
        p.discoverServices([MeshtasticBLE.service])
    }

    fileprivate func failed(_ reason: String, kind: LinkFailure = .other) {
        lastFailure = kind == .other ? LinkFailure.classify(reason: reason) : kind
        if let k = opening { opening = nil; k.resume(throwing: TransportError(reason, kind: lastFailure ?? .other)) }
        let w = writeWaiters; writeWaiters = []
        w.forEach { $0.resume(throwing: TransportError(reason, kind: lastFailure ?? .other)) }
        toRadio = nil; fromRadio = nil
        drain.reset(); readPending = false
        if let c = cont { cont = nil; c.yield(.closed(reason: reason)); c.finish() }
    }

    /// Setup failed after iOS connected: hang up too, so iOS doesn't stay connected to a device we can't use.
    private func setupFailed(_ p: CBPeripheral, _ reason: String, kind: LinkFailure = .other) {
        central?.cb.cancelPeripheralConnection(p)
        failed(reason, kind: kind)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { setupFailed(p, "Bluetooth error: \(error.localizedDescription)"); return }
        guard let s = p.services?.first(where: { $0.uuid == MeshtasticBLE.service }) else {
            setupFailed(p, "this device isn't a Meshtastic radio"); return
        }
        p.discoverCharacteristics([MeshtasticBLE.toRadio, MeshtasticBLE.fromRadio, MeshtasticBLE.fromNum, MeshtasticBLE.logRadio], for: s)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        if let error { setupFailed(p, "Bluetooth error: \(error.localizedDescription)"); return }
        for c in s.characteristics ?? [] {
            switch c.uuid {
            case MeshtasticBLE.toRadio: toRadio = c
            case MeshtasticBLE.fromRadio: fromRadio = c
            case MeshtasticBLE.fromNum, MeshtasticBLE.logRadio: p.setNotifyValue(true, for: c)
            default: break
            }
        }
        guard toRadio != nil, fromRadio != nil else { setupFailed(p, "this radio's Bluetooth service is incomplete"); return }
        if let k = opening { opening = nil; k.resume() }
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        // Subscribing to FromNum triggers pairing on radios that need a PIN; iOS shows the PIN prompt.
        if let error, c.uuid == MeshtasticBLE.fromNum { failed("pairing failed: \(error.localizedDescription)", kind: .pairing) }
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let error {
            if c.uuid == MeshtasticBLE.fromRadio { readPending = false }
            cont?.yield(.log("Bluetooth read error: \(error.localizedDescription)"))
            // Keep a FromNum that came during the failed read (L12): read again rather than wait for the next one.
            if c.uuid == MeshtasticBLE.fromRadio, drain.readDone() { readFromRadio() }
            return
        }
        switch c.uuid {
        case MeshtasticBLE.fromNum:
            startDrain()
        case MeshtasticBLE.fromRadio:
            readPending = false
            let v = c.value ?? Data()
            if v.isEmpty {
                if drain.readDone() { readFromRadio() }
            } else {
                cont?.yield(.fromRadio(v))
                readFromRadio()
            }
        case MeshtasticBLE.logRadio:
            if let v = c.value { cont?.yield(.log(String(decoding: v, as: UTF8.self))) }
        default: break
        }
    }

    /// Read FromRadio until it comes back empty.
    private func startDrain() {
        guard peripheral != nil, fromRadio != nil else { return }
        if drain.want() { readFromRadio() }
    }

    private func readFromRadio() {
        guard let p = peripheral, let fr = fromRadio else { drain.reset(); return }
        readSeq += 1
        let mine = readSeq, wait = readTimeout
        readPending = true
        p.readValue(for: fr)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.readSeq == mine, self.readPending, self.peripheral === p else { return }
            self.central?.cb.cancelPeripheralConnection(p)
            self.failed("the radio stopped answering")
        }
    }

    public func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard !writeWaiters.isEmpty else { return }
        let k = writeWaiters.removeFirst()
        if let error { k.resume(throwing: TransportError("Bluetooth write failed: \(error.localizedDescription)")) }
        else { k.resume(); startDrain() }
    }

    public func send(_ toRadio: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            DispatchQueue.main.async {
                guard let p = self.peripheral, let tr = self.toRadio else { k.resume(throwing: TransportError("not connected")); return }
                self.writeWaiters.append(k)
                p.writeValue(toRadio, for: tr, type: .withResponse)
            }
        }
    }

    public func close() async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                if let p = self.peripheral { self.central?.cb.cancelPeripheralConnection(p) }
                self.failed("closed by the app")
                k.resume()
            }
        }
    }
}
#endif
