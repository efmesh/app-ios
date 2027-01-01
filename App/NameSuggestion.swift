import Foundation
import EFMeshKit

/// A friendly name offered on first run ("Sunny Owl") as a one-tap "Use Sunny Owl" chip next to an empty
/// field, never saved unless picked (UX review 3 NEW-1; was prefilled after UX review 2 N12). Never the name
/// of the friend who lent the radio. The same radio always gets the same suggestion.
enum NameSuggestion {
    /// The shared list (efmesh-app spec/name-suggestions.json, copied in by the "Sync shared tables" build phase),
    /// so the same radio gets the same suggestion on iPhone and Android (PARITY-REVIEW S11).
    static let table: NameSuggestions? = {
        guard let u = Bundle.main.url(forResource: "name-suggestions", withExtension: "json", subdirectory: "SharedTables"),
              let d = try? Data(contentsOf: u) else { return nil }
        return NameSuggestions(json: d)
    }()

    static func suggest(seed: UInt32?) -> String {
        let n = seed ?? UInt32.random(in: 0...UInt32.max)
        // The build phase refuses a missing or broken table, so the fallback is only for a hand-made build.
        return (table ?? NameSuggestions(first: ["Sunny"], second: ["Owl"])).suggest(node: n)
    }

    /// What the chip offers: the radio's own name when a person chose it, else a friendly suggestion.
    static func suggestion(current: String, seed: UInt32?) -> String {
        looksLikeRadioName(current) ? suggest(seed: seed) : current.trimmingCharacters(in: .whitespaces)
    }

    /// The radio's current name is still a stand-in: empty, the factory name, or "Someone's radio".
    static func looksLikeRadioName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty || n.lowercased().hasPrefix("meshtastic") || n.lowercased().hasSuffix("'s radio")
            || n.lowercased().hasSuffix("’s radio") || RadioCode.isFactoryName(n)
    }
}
