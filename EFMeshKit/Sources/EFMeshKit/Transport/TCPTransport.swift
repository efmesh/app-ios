import Foundation
import Network

/// Meshtastic over TCP (port 4403): meshtasticd, or a radio on Wi-Fi. Stream framing as serial.
public final class TCPTransport: RadioTransport, @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public var label: String { "tcp \(host):\(port)" }

    private let queue = DispatchQueue(label: "efmesh.tcp")
    private var conn: NWConnection?
    private var decoder = FrameDecoder()
    private var cont: AsyncStream<TransportEvent>.Continuation?

    public init(host: String, port: UInt16 = 4403) {
        self.host = host
        self.port = port
    }

    public func open() async throws -> AsyncStream<TransportEvent> {
        await close()
        let (stream, cont) = AsyncStream<TransportEvent>.makeStream()
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 30
        }
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let once = Once()
            c.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready:
                    if once.fire() { k.resume() }
                case .failed(let e):
                    if once.fire() { k.resume(throwing: TransportError("could not connect to \(self?.label ?? ""): \(e)")) }
                    else { self?.finish("connection failed: \(e)") }
                case .waiting(let e):
                    if once.fire() { c.cancel(); k.resume(throwing: TransportError("could not connect to \(self?.label ?? ""): \(e)")) }
                    else { c.cancel(); self?.finish("connection lost: \(e)") } // a path change after connect is a drop (L8)
                case .cancelled:
                    if once.fire() { k.resume(throwing: TransportError("cancelled")) }
                    else { self?.finish(nil) }
                default: break
                }
            }
            c.start(queue: queue)
        }
        queue.sync {
            self.conn = c
            self.cont = cont
            self.decoder = FrameDecoder(onText: { [weak self] t in self?.cont?.yield(.log(t)) })
        }
        receive(c)
        // Reset a framer left mid-frame (spec/PROTOCOL.md: 4 x 0x94, as the Meshtastic SDK does).
        try await raw(Data(repeating: StreamFraming.start1, count: 4))
        return stream
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data, !data.isEmpty {
                for f in self.decoder.push(data) { self.cont?.yield(.fromRadio(f)) }
            }
            if done || err != nil {
                self.finish(err.map { "\($0)" } ?? "radio closed the connection")
                c.cancel()
                return
            }
            self.receive(c)
        }
    }

    private func finish(_ reason: String?) {
        // runs on `queue`
        guard let k = cont else { return }
        cont = nil
        k.yield(.closed(reason: reason))
        k.finish()
    }

    public func send(_ toRadio: Data) async throws {
        try await raw(StreamFraming.encode(toRadio))
    }

    private func raw(_ bytes: Data) async throws {
        guard let c = queue.sync(execute: { conn }) else { throw TransportError("not connected") }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: bytes, completion: .contentProcessed { e in
                if let e { k.resume(throwing: TransportError("send failed: \(e)")) } else { k.resume() }
            })
        }
    }

    public func close() async {
        queue.sync {
            conn?.cancel()
            conn = nil
            finish("closed by the app")
        }
    }
}

/// Fires once (state handlers run on one serial queue).
final class Once: @unchecked Sendable {
    private var done = false
    func fire() -> Bool { if done { return false }; done = true; return true }
}
