import Foundation
import Network
import EFMeshKit

/// A tiny MQTT 3.1.1 broker on a loopback port for the self-test (same job as Android's FakeBroker): takes CONNECT
/// (answers `connackCode`), records PUBLISH and SUBSCRIBE, answers PINGREQ, and can push a PUBLISH to its clients.
/// Plain TCP on 127.0.0.1, no TLS, no routing. Never a real broker.
final class FakeBroker: @unchecked Sendable {
    struct Published { let topic: String; let payload: Data; let retained: Bool; let clientID: String }
    struct Login { let clientID: String; let username: String?; let password: String? }

    private let q = DispatchQueue(label: "fake-broker")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var _published: [Published] = []
    private var _subscriptions: [String] = []
    private var _logins: [Login] = []
    private var _connections = 0
    var connackCode: UInt8 = 0
    private(set) var port: UInt16 = 0

    var published: [Published] { q.sync { _published } }
    var subscriptions: [String] { q.sync { _subscriptions } }
    var logins: [Login] { q.sync { _logins } }
    var connections: Int { q.sync { _connections } }

    /// Listen on 127.0.0.1 (`port` 0 = any free port). Waits until listening.
    init(port want: UInt16 = 0) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: want) ?? .any)
        let l = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { st in if case .ready = st { ready.signal() } else if case .failed = st { ready.signal() } }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: q)
        _ = ready.wait(timeout: .now() + 3)
        port = l.port?.rawValue ?? 0
        listener = l
    }

    private func accept(_ c: NWConnection) {
        _connections += 1
        let id = ObjectIdentifier(c)
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: self?.q.async { self?.clients[id] = nil }
            default: break
            }
        }
        c.start(queue: q)
        read(c, Data(), clientID: "?")
    }

    private func read(_ c: NWConnection, _ buf: Data, clientID: String) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var b = buf
            var id = clientID
            if let data { b.append(data) }
            while let p = try? MQTTWire.parse(b) {
                b.removeFirst(p.used)
                if !self.handle(c, p.type, p.first, p.body, &id) { c.cancel(); return }
            }
            if done || err != nil { self.clients[ObjectIdentifier(c)] = nil; c.cancel(); return }
            self.read(c, b, clientID: id)
        }
    }

    /// False = hang up.
    private func handle(_ c: NWConnection, _ type: UInt8, _ first: UInt8, _ body: Data, _ id: inout String) -> Bool {
        let b = [UInt8](body)
        switch type {
        case MQTTWire.connect:
            var p = 0
            func str() -> String? {
                guard p + 2 <= b.count else { return nil }
                let n = Int(b[p]) << 8 | Int(b[p + 1]); p += 2
                guard p + n <= b.count else { return nil }
                defer { p += n }
                return String(decoding: b[p..<(p + n)], as: UTF8.self)
            }
            guard str() == "MQTT", p + 4 <= b.count else { return false } // not MQTT (a TLS hello, say): hang up
            p += 1 // level
            let flags = b[p]; p += 1; p += 2 // keep alive
            id = str() ?? "?"
            let user = flags & 0x80 != 0 ? str() : nil
            let pass = flags & 0x40 != 0 ? str() : nil
            _logins.append(Login(clientID: id, username: user, password: pass))
            let refused = connackCode != 0
            // A refusal hangs up only after the CONNACK went out.
            c.send(content: MQTTWire.packet(MQTTWire.connack << 4, Data([0, connackCode])), completion: .contentProcessed { _ in if refused { c.cancel() } })
            if refused { return true }
            clients[ObjectIdentifier(c)] = c
        case MQTTWire.publish:
            if let (m, _) = MQTTWire.parsePublish(first: first, body: body) {
                _published.append(Published(topic: m.topic, payload: m.payload, retained: m.retained, clientID: id))
            }
        case MQTTWire.subscribe:
            var p = 2
            while p + 2 <= b.count {
                let n = Int(b[p]) << 8 | Int(b[p + 1])
                guard p + 2 + n <= b.count else { break }
                _subscriptions.append(String(decoding: b[(p + 2)..<(p + 2 + n)], as: UTF8.self))
                p += 3 + n
            }
            c.send(content: MQTTWire.packet(MQTTWire.suback << 4, Data([b[0], b[1], 0])), completion: .idempotent)
        case MQTTWire.pingreq:
            c.send(content: Data([0xD0, 0]), completion: .idempotent)
        case MQTTWire.disconnect:
            return false
        default: break
        }
        return true
    }

    /// Send a message to every connected client (as if someone published on a topic they subscribed to).
    func push(_ topic: String, _ payload: Data, retained: Bool = false) {
        let d = MQTTWire.publish(topic: topic, payload: payload, retained: retained)
        q.sync { for c in clients.values { c.send(content: d, completion: .idempotent) } }
    }

    /// Cut every client off (a broker restart or a network drop).
    func dropAll() { q.sync { for c in clients.values { c.cancel() }; clients = [:] } }

    func close() {
        q.sync { listener?.cancel(); listener = nil }
        dropAll()
    }
}
