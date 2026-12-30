// Port of efmesh-setup src/devices.js: the boards the EF flasher offers and the HardwareModel number
// each reports. Keep in step with that file.

public struct EFDevice: Sendable, Hashable {
    public let target: String
    public let name: String
    public let hwModel: Int
    public let arch: String
    public let kind: String
    public let pick: Bool
}

public enum EFDevices {
    public static let flashURL = "https://efmesh.com/flash/"
    public static let officialFlasherURL = "https://flasher.meshtastic.org/"
    public static let hardwarePage = "https://efmesh.com/docs/recommended-hardware.html"

    private static func d(_ target: String, _ name: String, _ hw: Int, _ arch: String, _ kind: String, pick: Bool = false) -> EFDevice {
        EFDevice(target: target, name: name, hwModel: hw, arch: arch, kind: kind, pick: pick)
    }

    public static let all: [EFDevice] = [
        d("seeed_mesh_tracker_X1", "Seeed SenseCAP MeshTracker X1", 128, "nrf52", "Pocket tracker, no screen", pick: true),
        d("tracker-t1000-e", "Seeed SenseCAP T1000-E", 71, "nrf52", "Card-size tracker, no screen"),
        d("rak_wismeshtag", "RAK WisMesh Tag", 105, "nrf52", "Card-size tracker, no screen"),
        d("rak_wismesh_pocket", "RAK WisMesh Pocket", 9, "nrf52", "Pocket node with screen"),
        d("rak4631", "RAK WisBlock 4631 (WisMesh starter kit)", 9, "nrf52", "Build-it-yourself kit"),
        d("t-echo", "LILYGO T-Echo", 7, "nrf52", "Pocket node with e-paper screen"),
        d("heltec-mesh-node-t114", "Heltec Mesh Node T114", 69, "nrf52", "Small board with screen"),
        d("seeed_xiao_nrf52840_kit", "Seeed XIAO nRF52840 kit", 88, "nrf52", "Tiny kit"),
        d("t-deck", "LILYGO T-Deck", 50, "esp32", "Handheld with keyboard"),
        d("heltec-wireless-tracker", "Heltec Wireless Tracker (V1.1)", 48, "esp32", "Board with GPS and screen"),
        d("heltec-v3", "Heltec V3", 43, "esp32", "Small board with screen"),
        d("heltec-v4", "Heltec V4", 110, "esp32", "Small board with screen"),
        d("tbeam", "LILYGO T-Beam", 4, "esp32", "Board with GPS"),
        d("tbeam-s3-core", "LILYGO T-Beam Supreme", 12, "esp32", "Board with GPS and screen"),
        d("station-g2", "B&Q Station G2", 31, "esp32", "Camp node"),
        d("station-g3", "B&Q Station G3", 134, "esp32", "Camp node with Wi-Fi"),
        d("rak3401-1watt", "PeakMesh solar camp node, RAK High Power Kit (RAK3401 1W)", 117, "nrf52", "Solar camp node"),
    ]

    /// EF devices that report this HardwareModel (several boards can share one number).
    public static func forHwModel(_ hw: Int) -> [EFDevice] { all.filter { $0.hwModel == hw } }

    /// Where "Update firmware first" goes: the flasher with the board picked when there's one match,
    /// else the flasher's list. Only a public board name goes in the URL.
    public static func flasherLink(hwModel: Int) -> (url: String, device: EFDevice?) {
        let m = forHwModel(hwModel)
        if m.count == 1, let t = m[0].target.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.~"))) {
            return ("\(flashURL)?device=\(t)", m[0])
        }
        return (flashURL, nil)
    }
}

import Foundation
