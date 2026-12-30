import Foundation
import Security

/// Base64 the way efmesh-setup's squad.js does it: standard alphabet out, and in, accepts the
/// URL-safe alphabet and missing padding (fromB64). Invalid input throws.
public enum B64 {
    public struct InvalidBase64: Error {}

    public static func encode(_ bytes: Data) -> String { bytes.base64EncodedString() }

    public static func decode(_ text: String) throws -> Data {
        var norm = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        norm += String(repeating: "=", count: (4 - norm.count % 4) % 4)
        guard let d = Data(base64Encoded: norm) else { throw InvalidBase64() }
        return d
    }

    /// Base64url without padding (the meshtastic.org/e/#... fragment).
    public static func encodeURL(_ bytes: Data) -> String {
        encode(bytes).replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Bytes from the platform CSPRNG.
public func secureRandomBytes(_ count: Int) -> Data {
    var d = Data(count: count)
    let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
    precondition(ok == errSecSuccess, "SecRandomCopyBytes failed")
    return d
}

/// A random packet id in 1...0x7ffffffe (the setup page's range).
public func randomPacketID() -> UInt32 {
    let d = secureRandomBytes(4)
    let v = d.withUnsafeBytes { $0.load(as: UInt32.self) }
    return 1 + (v % 0x7fff_fffe)
}
