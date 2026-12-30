import Foundation
import MeshtasticProtos

// Conversions of values that came from the radio or the mesh. A stranger controls these numbers, so none of
// them may trap (Swift's UInt32(-1) and Int32(Double.nan) do): every one here is failable or clamped.

extension Channel {
    /// The radio has 8 channel slots, 0...7. Anything else came from a broken or hostile packet.
    public static let slots: ClosedRange<Int32> = 0...7
    /// This channel's slot as a packet's channel number; nil when the index is outside 0...7.
    public var slot: UInt32? { Channel.slots.contains(index) ? UInt32(index) : nil }
}

public enum Safe {
    /// Degrees to the 1e-7 integer the protobufs use; nil for NaN, infinity or anything outside +-180.
    public static func e7(_ degrees: Double) -> Int32? {
        guard degrees.isFinite, abs(degrees) <= 180 else { return nil }
        return Int32(exactly: (degrees * 1e7).rounded())
    }

    /// Seconds since 1970 as the protobufs' UInt32, clamped (before 1970 = 0, past 2106 = max, NaN = 0).
    public static func epoch(_ d: Date) -> UInt32 {
        let t = d.timeIntervalSince1970
        guard t.isFinite, t > 0 else { return 0 }
        return t >= Double(UInt32.max) ? UInt32.max : UInt32(t)
    }

    /// A Double to Int32, nil when it doesn't fit (altitudes, JSON numbers).
    public static func int32(_ v: Double) -> Int32? { v.isFinite ? Int32(exactly: v.rounded()) : nil }
}
