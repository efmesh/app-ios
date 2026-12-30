import Foundation
import Network

/// Where the phone uplink connects. `tls` uses the system's normal certificate checks (system trust store + host
/// name verification, which Network.framework does for a TLS connection to a host name); no pinning on the phone
/// (the firmware's ISRG Root X1 pin is a firmware thing).
public struct MQTTEndpoint: Sendable, Equatable, CustomStringConvertible {
    public let host: String
    public let port: UInt16
    public let tls: Bool
    public init(host: String, port: UInt16, tls: Bool = true) { self.host = host; self.port = port; self.tls = tls }
    public var description: String { "\(host):\(port)\(tls ? " (TLS)" : "")" }
}

/// One message the broker sent us.
public struct MQTTIncoming: Sendable, Equatable {
    public let topic: String
    public let payload: Data
    public let retained: Bool
    public init(topic: String, payload: Data, retained: Bool) { self.topic = topic; self.payload = payload; self.retained = retained }
}

public struct MQTTError: Error, CustomStringConvertible, Sendable, Equatable {
    public let description: String
    /// CONNACK return code 1-5 when the broker said no to the login.
    public let refusedCode: Int?
    public init(_ d: String, refusedCode: Int? = nil) { description = d; self.refusedCode = refusedCode }
}

/// One live broker connection. QoS 0 only: the uplink is best-effort, like the radio's own.
public protocol MQTTLink: AnyObject, Sendable {
    func publish(topic: String, payload: Data, retained: Bool) async throws
    func subscribe(_ filters: [String]) async throws
    /// Messages for our subscriptions; finishes when the connection ends.
    var incoming: AsyncStream<MQTTIncoming> { get }
    /// Waits until the connection is gone; returns why (nil = we closed it).
    func waitClosed() async -> String?
    var isClosed: Bool { get }
    func close()
}

public protocol MQTTConnector: Sendable {
    func connect(_ endpoint: MQTTEndpoint, clientID: String, username: String?, password: String?) async throws -> MQTTLink
}

/// MQTT 3.1.1 wire format (OASIS mqtt-v3.1.1, sections 2-3): just the packets the client proxy uses. Shared with
/// the self-test's fake broker. Same encoder as Android's `Mqtt` object.
public enum MQTTWire {
    public static let connect: UInt8 = 1, connack: UInt8 = 2, publish: UInt8 = 3, puback: UInt8 = 4
    public static let subscribe: UInt8 = 8, suback: UInt8 = 9, pingreq: UInt8 = 12, pingresp: UInt8 = 13, disconnect: UInt8 = 14
    public static let pingreqBytes = Data([0xC0, 0])
    public static let disconnectBytes = Data([0xE0, 0])
    /// Far above a ServiceEnvelope (the EF broker allows 1 KiB packets).
    public static let maxPacket = 256 * 1024

    static func str(_ o: inout Data, _ s: String) { bin(&o, Data(s.utf8)) }
    static func bin(_ o: inout Data, _ b: Data) {
        precondition(b.count <= 0xffff)
        o.append(UInt8(b.count >> 8)); o.append(UInt8(b.count & 0xff)); o.append(b)
    }

    public static func packet(_ first: UInt8, _ body: Data) -> Data {
        var o = Data([first])
        var n = body.count
        repeat { var d = UInt8(n % 128); n /= 128; if n > 0 { d |= 0x80 }; o.append(d) } while n > 0
        o.append(body)
        return o
    }

    public static func connect(clientID: String, username: String?, password: String?, keepAlive: Int) -> Data {
        var o = Data()
        str(&o, "MQTT"); o.append(4)
        var flags: UInt8 = 0x02 // clean session
        if username != nil { flags |= 0x80 }
        if username != nil && password != nil { flags |= 0x40 }
        o.append(flags); o.append(UInt8(keepAlive >> 8)); o.append(UInt8(keepAlive & 0xff))
        str(&o, clientID)
        if let username { str(&o, username) }
        if username != nil, let password { bin(&o, Data(password.utf8)) }
        return packet(connect << 4, o)
    }

    public static func publish(topic: String, payload: Data, retained: Bool) -> Data {
        var o = Data()
        str(&o, topic); o.append(payload)
        return packet((publish << 4) | (retained ? 1 : 0), o)
    }

    public static func subscribe(id: Int, filters: [String]) -> Data {
        var o = Data([UInt8(id >> 8), UInt8(id & 0xff)])
        for f in filters { str(&o, f); o.append(0) } // QoS 0
        return packet((subscribe << 4) | 0x02, o)
    }

    public static func puback(id: Int) -> Data { packet(puback << 4, Data([UInt8(id >> 8), UInt8(id & 0xff)])) }

    /// One whole packet from the front of `buf`: (type, first byte, body, bytes used), nil if more bytes are needed.
    public static func parse(_ buf: Data) throws -> (type: UInt8, first: UInt8, body: Data, used: Int)? {
        let b = [UInt8](buf.prefix(5))
        guard b.count >= 2 else { return nil }
        var mult = 1, len = 0, i = 1
        while true {
            guard i < b.count else { return nil }
            let d = Int(b[i])
            len += (d & 0x7f) * mult; mult *= 128
            i += 1
            if d & 0x80 == 0 { break }
            if i >= 5 { throw MQTTError("bad packet length") }
        }
        if len > maxPacket { throw MQTTError("packet too big (\(len) bytes)") }
        guard buf.count >= i + len else { return nil }
        let start = buf.startIndex
        return (b[0] >> 4, b[0], Data(buf[(start + i)..<(start + i + len)]), i + len)
    }

    /// A PUBLISH body: the message, and the packet id to PUBACK (QoS 1) or nil.
    public static func parsePublish(first: UInt8, body: Data) -> (MQTTIncoming, Int?)? {
        let b = [UInt8](body)
        guard b.count >= 2 else { return nil }
        let tl = Int(b[0]) << 8 | Int(b[1])
        guard 2 + tl <= b.count else { return nil }
        let topic = String(decoding: b[2..<(2 + tl)], as: UTF8.self)
        let qos = (first >> 1) & 3
        var p = 2 + tl
        var id: Int?
        if qos > 0 { guard p + 2 <= b.count else { return nil }; id = Int(b[p]) << 8 | Int(b[p + 1]); p += 2 }
        return (MQTTIncoming(topic: topic, payload: Data(b[p...]), retained: first & 1 == 1), id)
    }

    /// A fresh client id per connection: nothing that names the person or the radio.
    public static func randomClientID() -> String {
        var g = SystemRandomNumberGenerator()
        return "efmesh-" + (0..<6).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }
}

/// A minimal MQTT 3.1.1 client on Network.framework: CONNECT (clean session, login), PUBLISH QoS 0, SUBSCRIBE,
/// PINGREQ, DISCONNECT. That is all the client proxy needs, so no library. TLS is NWProtocolTLS with its defaults:
/// the system trust store and the host name checked against the certificate (SNI = the host).
public struct NWMQTTConnector: MQTTConnector {
    public var connectTimeout: TimeInterval
    public var keepAlive: Int

    public init(connectTimeout: TimeInterval = 10, keepAlive: Int = 60) {
        self.connectTimeout = connectTimeout; self.keepAlive = keepAlive
    }

    public func connect(_ endpoint: MQTTEndpoint, clientID: String, username: String?, password: String?) async throws -> MQTTLink {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Int(connectTimeout.rounded(.up))
        let params = NWParameters(tls: endpoint.tls ? NWProtocolTLS.Options() : nil, tcp: tcp)
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { throw MQTTError("bad port") }
        let conn = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: params)
        let link = NWMQTTLink(conn, keepAlive: keepAlive)
        do {
            try await link.open(timeout: connectTimeout)
            try await link.login(clientID: clientID, username: username, password: password, timeout: connectTimeout)
            return link
        } catch {
            link.close()
            throw error
        }
    }
}

final class NWMQTTLink: MQTTLink, @unchecked Sendable {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "efmesh.mqtt")
    private let keepAlive: Int
    private var buffer = Data()
    private var closedReason: String??   // nil = open; .some(nil) = closed by us
    private var closeWaiters: [CheckedContinuation<String?, Never>] = []
    private var readyWait: CheckedContinuation<Void, Error>?
    private var connackWait: CheckedContinuation<Void, Error>?
    private var timer: DispatchSourceTimer?
    private var lastRx = Date()
    private var packetID = 0
    let incoming: AsyncStream<MQTTIncoming>
    private let incomingK: AsyncStream<MQTTIncoming>.Continuation

    init(_ conn: NWConnection, keepAlive: Int) {
        self.conn = conn
        self.keepAlive = keepAlive
        (incoming, incomingK) = AsyncStream<MQTTIncoming>.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    var isClosed: Bool { queue.sync { closedReason != nil } }

    func open(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            queue.async {
                self.readyWait = k
                self.conn.stateUpdateHandler = { [weak self] st in self?.stateChanged(st) }
                self.conn.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + timeout) { self.failReady(MQTTError("couldn't reach the broker in time")) }
            }
        }
    }

    private func stateChanged(_ st: NWConnection.State) {
        switch st {
        case .ready:
            if let k = readyWait { readyWait = nil; k.resume(); receive() }
        case .waiting(let e):
            // Refused or no route: say so instead of waiting for the network to change.
            fail("couldn't reach the broker: \(e)")
        case .failed(let e):
            fail("connection failed: \(e)")
        case .cancelled:
            finish(nil)
        default: break
        }
    }

    private func failReady(_ e: Error) {
        if let k = readyWait { readyWait = nil; k.resume(throwing: e) }
        if let k = connackWait { connackWait = nil; k.resume(throwing: e) }
    }

    func login(clientID: String, username: String?, password: String?, timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            queue.async {
                if let r = self.closedReason { k.resume(throwing: MQTTError(r ?? "closed")); return }
                self.connackWait = k
                self.conn.send(content: MQTTWire.connect(clientID: clientID, username: username, password: password, keepAlive: self.keepAlive),
                               completion: .contentProcessed { e in if let e { self.queue.async { self.failReady(MQTTError("send failed: \(e)")) } } })
                self.queue.asyncAfter(deadline: .now() + timeout) { self.failReady(MQTTError("the broker didn't answer the login")) }
            }
        }
        queue.async { self.startKeepAlive() }
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lastRx = Date()
                self.buffer.append(data)
                do {
                    while let p = try MQTTWire.parse(self.buffer) {
                        self.buffer.removeFirst(p.used)
                        self.handle(p.type, p.first, p.body)
                    }
                } catch {
                    self.fail("\(error)"); return
                }
            }
            if let error { self.fail("connection lost: \(error)"); return }
            if done { self.fail("the broker closed the connection"); return }
            if self.closedReason == nil { self.receive() }
        }
    }

    private func handle(_ type: UInt8, _ first: UInt8, _ body: Data) {
        switch type {
        case MQTTWire.connack:
            guard let k = connackWait else { return }
            connackWait = nil
            let b = [UInt8](body)
            if b.count < 2 { k.resume(throwing: MQTTError("the broker didn't answer the login")) }
            else if b[1] != 0 { k.resume(throwing: MQTTError("the broker refused the connection (code \(b[1]))", refusedCode: Int(b[1]))) }
            else { k.resume() }
        case MQTTWire.publish:
            guard let (m, ack) = MQTTWire.parsePublish(first: first, body: body) else { return }
            if let ack { conn.send(content: MQTTWire.puback(id: ack), completion: .idempotent) }
            incomingK.yield(m)
        default: break // SUBACK, PINGRESP, PUBACK
        }
    }

    private func startKeepAlive() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        let every = Double(keepAlive) * 0.75
        t.schedule(deadline: .now() + every, repeating: every)
        t.setEventHandler { [weak self] in
            guard let self, self.closedReason == nil else { return }
            if Date().timeIntervalSince(self.lastRx) > Double(self.keepAlive) * 1.5 { self.fail("the broker stopped answering"); return }
            self.conn.send(content: MQTTWire.pingreqBytes, completion: .idempotent)
        }
        timer = t
        t.resume()
    }

    private func write(_ d: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            queue.async {
                if let r = self.closedReason { k.resume(throwing: MQTTError(r ?? "not connected")); return }
                self.conn.send(content: d, completion: .contentProcessed { e in
                    if let e { self.queue.async { self.fail("send failed: \(e)") }; k.resume(throwing: MQTTError("send failed: \(e)")) } else { k.resume() }
                })
            }
        }
    }

    func publish(topic: String, payload: Data, retained: Bool) async throws {
        try await write(MQTTWire.publish(topic: topic, payload: payload, retained: retained))
    }

    func subscribe(_ filters: [String]) async throws {
        guard !filters.isEmpty else { return }
        let id: Int = queue.sync { packetID = packetID % 0xffff + 1; return packetID }
        try await write(MQTTWire.subscribe(id: id, filters: filters))
    }

    func waitClosed() async -> String? {
        await withCheckedContinuation { (k: CheckedContinuation<String?, Never>) in
            queue.async { if let r = self.closedReason { k.resume(returning: r) } else { self.closeWaiters.append(k) } }
        }
    }

    private func fail(_ reason: String) { finish(reason); conn.cancel() }

    /// On the queue: mark closed once and wake everyone.
    private func finish(_ reason: String?) {
        guard closedReason == nil else { return }
        closedReason = .some(reason)
        failReady(MQTTError(reason ?? "closed"))
        timer?.cancel(); timer = nil
        incomingK.finish()
        let w = closeWaiters; closeWaiters = []
        w.forEach { $0.resume(returning: reason) }
    }

    func close() {
        queue.async {
            guard self.closedReason == nil else { return }
            self.conn.send(content: MQTTWire.disconnectBytes, completion: .idempotent)
            self.finish(nil)
            self.conn.cancel()
        }
    }
}
