import Foundation

/// What a transport hands the session: whole FromRadio protobufs, the radio's log text, or the end.
public enum TransportEvent: Sendable {
    case fromRadio(Data)
    case log(String)
    case closed(reason: String?)
}

public struct TransportError: Error, CustomStringConvertible, Sendable {
    public let description: String
    /// What kind of link failure this is ("Why can't I talk?" tells them apart).
    public let kind: LinkFailure
    public init(_ d: String, kind: LinkFailure = .other) { description = d; self.kind = kind }
}

/// A byte pipe to one radio. `open` connects and returns the stream of events (it finishes after
/// `.closed`). `send` takes one serialized ToRadio. Implementations: TCPTransport (meshtasticd,
/// Wi-Fi radios, tests) and BLETransport (real use).
public protocol RadioTransport: AnyObject, Sendable {
    /// Plain-words label for logs ("tcp 127.0.0.1:4403", "bluetooth Owl_1a2b").
    var label: String { get }
    func open() async throws -> AsyncStream<TransportEvent>
    /// `firstConnect`: the person tapped Connect and is watching; give up after a while (Bluetooth would wait for
    /// ever). Background reconnects use `open()`, which may wait as long as the radio takes to come back.
    func open(firstConnect: Bool) async throws -> AsyncStream<TransportEvent>
    func send(_ toRadio: Data) async throws
    func close() async
    /// true only for a made-up radio replaying a past (the demo): its packet times are the story's. A real radio's
    /// clock can be wrong, so what arrives is dated by the phone (PARITY-REVIEW B17).
    var timesArePlayback: Bool { get }
}

extension RadioTransport {
    public var timesArePlayback: Bool { false }
    public func open(firstConnect: Bool) async throws -> AsyncStream<TransportEvent> { try await open() }
}

/// FromRadio drain bookkeeping for transports that poll (Bluetooth): one read in flight at a time, and one more
/// round when FromNum fires during a read. Its own type so the self-test can drive it without CoreBluetooth.
public struct DrainState: Sendable, Equatable {
    public private(set) var reading = false
    public private(set) var again = false
    public init() {}
    /// Something may be waiting: true = start a read now.
    public mutating func want() -> Bool {
        if reading { again = true; return false }
        reading = true
        return true
    }
    /// A read came back empty (or failed): true = start another round (FromNum fired meanwhile).
    public mutating func readDone() -> Bool {
        reading = false
        if again { again = false; reading = true; return true }
        return false
    }
    /// The link dropped or a new one opens: a read that was in flight will never answer (CODE-REVIEW-IOS H3).
    public mutating func reset() { reading = false; again = false }
}
