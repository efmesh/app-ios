// Port of efmesh-setup src/squad.js (+ pickSquadSlot/shareCandidates/squadWrite from client.js):
// fresh AES-256 key, name/key checks, invite URLs. Keys never leave the caller.
import Foundation
import MeshtasticProtos
import SwiftProtobuf

public struct SquadCheck: Sendable, Equatable {
    public var ok: Bool { errors.isEmpty }
    public var errors: [String] = []
    public var warnings: [String] = []
}

public struct SquadKeyCheck: Sendable, Equatable {
    public var ok: Bool { errors.isEmpty }
    public var bytes: Data?
    public var errors: [String] = []
    public var warnings: [String] = []
}

public struct SquadInfo: Sendable, Hashable {
    public var name: String
    public var keyBytes: Data
    public init(name: String, keyBytes: Data) { self.name = name; self.keyBytes = keyBytes }
}

public struct SquadLinkResult: Sendable, Equatable {
    public var ok: Bool { errors.isEmpty }
    public var squads: [SquadInfo] = []
    public var add: Bool?
    public var errors: [String] = []
}

public enum Squad {
    public static let nameMaxBytes = 11 // ChannelSettings.name max_size:12 includes the terminator
    public static let publicNames = ["mediumfast", "longfast", "longturbo", "longslow", "longmoderate", "mediumslow",
                                     "shortfast", "shortslow", "shortturbo", "forest-chat", "weather", "primary", "primary channel"]
    public static let placeholderName = "chgme-squad"
    /// Placeholder squad key published in the efmesh.com QR (public by design).
    public static let placeholderKeyB64 = "gr0KuFkTIM9Lp2hj5qlw41jNe9Trl3cJPzSVWlUkwMU="
    public static let urlPrefix = "https://meshtastic.org/e/"
    public static let forestChatKeyB64 = "oU03W9b8s0vpL0IjhBIIHZtuW/sHui3QDhmlaOLflkk="
    /// 19 bits (~90 x 65 m at EF). Anyone with the public forest-chat key sees this.
    public static let forestChatPrecision: UInt32 = 19

    /// Fresh 256-bit key from the platform CSPRNG.
    public static func generateKey() -> Data { secureRandomBytes(32) }

    public static func checkName(_ name: String?, previouslyTyped: String? = nil) -> SquadCheck {
        var r = SquadCheck()
        let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { r.errors.append("Give your squad a name.") }
        if n.utf8.count > nameMaxBytes { r.errors.append("Squad names can be at most \(nameMaxBytes) characters (fewer with emoji).") }
        if !n.isEmpty && publicNames.contains(n.lowercased()) { r.errors.append("That name belongs to a public channel. Pick something only your squad knows.") }
        if n == placeholderName { r.warnings.append("That's the sample squad name. Pick your own.") }
        if let p = previouslyTyped, !p.isEmpty, p != n, p.lowercased() == n.lowercased() {
            r.warnings.append("Capitals don't match what you typed before. Squad names must match exactly, capitals included.")
        }
        return r
    }

    public static func checkKey(_ text: String?) -> SquadKeyCheck {
        var r = SquadKeyCheck()
        guard let bytes = try? B64.decode(text ?? "") else {
            r.errors.append("That doesn't look like a Meshtastic key. Copy it again from your friend.")
            return r
        }
        r.bytes = bytes
        if bytes.isEmpty { r.errors.append("That key is empty: the channel would be unencrypted.") }
        else if bytes.count == 1 { r.errors.append("That's a public default key, so anyone could read your squad. Make a new squad instead.") }
        else if bytes.count != 16 && bytes.count != 32 { r.errors.append("Keys are 16 or 32 bytes; this one is \(bytes.count).") }
        if bytes.count == 16 { r.warnings.append("This is a 128-bit key. It works, but new squads get 256-bit.") }
        if B64.encode(bytes) == placeholderKeyB64 { r.errors.append("That's the sample key from the public QR, so anyone who skipped this step can see you. Make a new squad.") }
        return r
    }

    static func settings(name: String, psk: Data, precision: UInt32) -> ChannelSettings {
        var s = ChannelSettings()
        s.name = name
        s.psk = psk
        s.uplinkEnabled = false
        s.downlinkEnabled = false
        var m = ModuleSettings()
        m.positionPrecision = precision
        s.moduleSettings = m
        return s
    }

    /// Squad-only ChannelSet in add mode (lora_config omitted, as Android's getChannelUrl(shouldAdd=true)).
    public static func inviteURL(_ squad: SquadInfo) -> String {
        var set = ChannelSet()
        set.settings = [settings(name: squad.name, psk: squad.keyBytes, precision: 32)]
        let bytes = (try? set.serializedData()) ?? Data()
        return "\(urlPrefix)?add=true#\(B64.encodeURL(bytes))"
    }

    public struct ParsedURL { public let add: Bool; public let set: ChannelSet }

    /// Decode any meshtastic.org/e/ URL.
    public static func parseChannelURL(_ url: String) throws -> ParsedURL {
        let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { throw SessionError("no #fragment") }
        let set = try ChannelSet(serializedBytes: try B64.decode(String(parts[1])))
        return ParsedURL(add: url.range(of: #"[?&]add=true"#, options: [.regularExpression, .caseInsensitive]) != nil, set: set)
    }

    /// A full EF27 setup as one channel URL (Replace mode, includes radio settings): blank public primary,
    /// the squad in slot 1, forest-chat in slot 2, Weather in slot 3. Without a squad it is the public QR
    /// (the sample squad, position off).
    public static func efSetupURL(squad: SquadInfo? = nil) -> String {
        let name = squad?.name ?? placeholderName
        let key = squad?.keyBytes ?? (try! B64.decode(placeholderKeyB64))
        var set = ChannelSet()
        set.settings = [
            settings(name: "", psk: Data([1]), precision: 0),
            settings(name: name, psk: key, precision: squad != nil ? 32 : 0),
            settings(name: "forest-chat", psk: try! B64.decode(forestChatKeyB64), precision: forestChatPrecision),
            settings(name: "Weather", psk: try! B64.decode("Ww=="), precision: 0),
        ]
        var lora = Config.LoRaConfig()
        lora.usePreset = true
        lora.modemPreset = .mediumFast
        lora.region = .us
        lora.hopLimit = 3
        lora.txEnabled = true
        lora.configOkToMqtt = true
        set.loraConfig = lora
        let bytes = (try? set.serializedData()) ?? Data()
        return "\(urlPrefix)#\(B64.encodeURL(bytes))"
    }

    /// Read a friend's squad out of a pasted or scanned meshtastic.org/e/ link. Only real private
    /// channels count: public keys, forest-chat and the sample squad are never offered.
    public static func squadsFromLink(_ text: String?) -> SquadLinkResult {
        var r = SquadLinkResult()
        let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let re = try! NSRegularExpression(pattern: #"(?:https?:\/\/)?(?:www\.)?meshtastic\.org\/e\/[^\s#]*#([A-Za-z0-9_\-+/=]+)"#, options: [.caseInsensitive])
        guard let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let fr = Range(m.range(at: 1), in: t) else {
            r.errors = ["That isn't a Meshtastic squad link. It should start with meshtastic.org/e/. Ask your friend to share it again."]
            return r
        }
        let add = t.range(of: #"[?&]add=true"#, options: [.regularExpression, .caseInsensitive]) != nil
        let parsed: ParsedURL
        do { parsed = try parseChannelURL("\(urlPrefix)\(add ? "?add=true" : "")#\(t[fr])") }
        catch {
            r.errors = ["That link looks cut off. Copy the whole thing, or scan the QR again."]
            return r
        }
        r.add = parsed.add
        var seen = Set<String>()
        var sample = false
        var badName = false
        for s in parsed.set.settings {
            let psk = s.psk
            let b64 = B64.encode(psk)
            if psk.count <= 1 || b64 == forestChatKeyB64 { continue }
            if b64 == placeholderKeyB64 { sample = true; continue }
            if psk.count != 16 && psk.count != 32 { continue }
            if s.name.isEmpty || seen.contains(b64) { continue }
            // The name must pass the same checks as one typed here, and must not hide characters: "Owls" + a
            // zero-width space looks like "Owls" but is another squad (CODE-REVIEW-IOS M4). Too long, a public
            // name, or hidden characters: refused, with plain words.
            if DisplayText.clean(s.name) != s.name || !checkName(s.name).ok { badName = true; continue }
            seen.insert(b64)
            r.squads.append(SquadInfo(name: s.name, keyBytes: psk))
        }
        if r.squads.isEmpty && badName {
            r.errors = ["That squad's name won't work on a radio (too long, hidden characters, or a public channel's name). Ask your friend to make the squad again with a plain name."]
        } else if r.squads.isEmpty {
            r.errors = [sample
                ? "That's the sample squad from the public EF QR, not a real squad. Ask your friend for their own squad QR."
                : "That link has only public channels in it, no squad. Ask your friend to share their squad channel."]
        }
        return r
    }

    /// Where a new or joined squad goes: the placeholder's slot, else the first free secondary slot (1-7).
    /// nil: all 8 slots used, ask the person which squad to replace.
    public static func pickSlot(_ snap: EFSnapshot) -> Int? {
        if let ph = snap.channelList.first(where: { EF.classify($0) == .squadPlaceholder }) { return Int(ph.index) }
        for i in 1..<8 {
            guard let c = snap.channels[i] else { return i }
            if c.role == .disabled { return i }
        }
        return nil
    }

    /// Private channels the person may choose to share (real squads only).
    public static func shareCandidates(_ snap: EFSnapshot) -> [Channel] {
        snap.channelList.filter { $0.role != .disabled && EF.classify($0) == .squad }
    }

    /// The admin write that puts a squad in a slot (exact position, never uploaded).
    public static func write(index: Int, squad: SquadInfo) -> AdminMessage {
        var c = Channel()
        c.index = Int32(index)
        c.role = .secondary
        c.settings = settings(name: squad.name, psk: squad.keyBytes, precision: 32)
        return RadioSession.write(setChannel: c)
    }
}
