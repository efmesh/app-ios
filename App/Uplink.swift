import Foundation
import EFMeshKit

/// The phone uplink in the app: whether this build has it, and its words (same as Android).
enum Uplink {
    /// Build setting UPLINK_AVAILABLE (project.yml): NO leaves the uplink and its toggle out, for a store build that
    /// wants "Data Not Collected".
    #if UPLINK_NO
    static let available = false
    #else
    static let available = true
    #endif

    static let title = "Share network health through my phone"
    static let what = AppWords.uplinkWhat
    static let radioWifi = "Your radio sends this over its own Wi-Fi."
    static let reportsOff = "Reports are off, so there is nothing to pass on."

    /// The uplink's state for Advanced (jargon allowed there).
    static func words(_ s: PhoneUplink.Status) -> String {
        switch s {
        case .connected: return "connected"
        case .connecting: return "connecting…"
        case .waiting(_, let retryIn): return "retrying in \(Int(retryIn.rounded(.up))) s"
        case .off(let why):
            switch why {
            case .settingOff: return "off (your setting)"
            case .noRadio: return "off (no radio)"
            case .radioOnWifi: return "off (radio uses its Wi-Fi)"
            case .radioProxyOff: return "off (MQTT via phone off on the radio)"
            case .notEFBroker: return "off (radio's MQTT isn't EF Mesh)"
            case .radioNotEncrypted: return "off (radio's MQTT encryption is off)"
            }
        }
    }
}
