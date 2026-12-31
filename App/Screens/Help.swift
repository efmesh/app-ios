import SwiftUI
import EFMeshKit

struct HelpTab: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var showCheck = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    RadioPill { app.showRadioSheet = true }
                    Text("Help").font(.largeTitle.weight(.heavy)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                    // Emergency first, as on Android (UX review 3 section 4).
                    Card {
                        // A warning, so it isn't skimmed (PARITY-REVIEW S19).
                        StatusLine(kind: .warn, text: "Emergency? Find staff or a medical tent. Don't rely on this app or your radio for emergencies.")
                    }
                    NavigationLink { WhyCantITalk() } label: {
                        HelpRow(icon: "questionmark.bubble.fill", title: WhyLayout.title, detail: WhyLayout.helpDetail)
                    }
                    Button { showCheck = true } label: {
                        HelpRow(icon: "checkmark.seal.fill", title: "Check my radio for Forest", detail: AppWords.forestCheck(known: radio.state.configComplete, connected: radio.isConnected, ready: radio.isEFReady(sharing: app.sharing)))
                    }
                    NavigationLink { TipsView() } label: {
                        HelpRow(icon: "battery.75percent", title: "Battery and range tips", detail: "Make it last all weekend")
                    }
                    Link(destination: URL(string: "https://efmesh.com/docs/troubleshooting.html")!) {
                        HelpRow(icon: "safari.fill", title: "More help on efmesh.com", detail: "Opens the website")
                    }
                    NavigationLink { AdvancedView() } label: {
                        HelpRow(icon: "gearshape.2.fill", title: "Advanced", detail: "Settings for people who know radios")
                    }
                }
                .padding(20)
            }
            .background(p.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showCheck) { EFCheckView(onboarding: false).environment(\.palette, p) }
    }
}

struct HelpRow: View {
    @Environment(\.palette) var p
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(p.accent).frame(width: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(p.text).multilineTextAlignment(.leading)
                Text(detail).font(.subheadline).foregroundStyle(p.secondary).multilineTextAlignment(.leading)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(p.secondary).accessibilityHidden(true)
        }
        .padding(14).frame(minHeight: 64)
        .background(p.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct TipsView: View {
    @Environment(\.palette) var p
    let tips = [
        "Wear the radio high: a shoulder strap or the top of your bag beats a pocket.",
        "Charge it every night at camp. A small power bank gets you through the day.",
        "Your radio sends and receives messages with the app closed. If your radio has no GPS, it can only share where you are while EF Mesh is open on your phone.",
        // STORE-READINESS 1.1: iOS keeps the Bluetooth link in the background, but not after the app is swiped away.
        "Don't swipe EF Mesh away, or messages stop until you open it again.",
        "Crowds block signal. Messages get through better from higher ground or near stages.",
        "Keep messages short. One message every few seconds is plenty.",
    ]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Battery and range").font(.largeTitle.weight(.heavy)).foregroundStyle(p.text)
                Card { ForEach(tips, id: \.self) { StatusLine(kind: .info, text: $0) } }
            }
            .padding(20)
        }
        .background(p.background.ignoresSafeArea())
    }
}

/// Jargon is allowed here (PRODUCT rule 1): this is for people who know radios.
struct AdvancedView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    @State private var showRaw = false

    var body: some View {
        Form {
            Section("Look") {
                Picker("Theme", selection: Binding(get: { app.themeMode }, set: { app.themeMode = $0 })) {
                    ForEach(ThemeMode.allCases) { Text($0.words).tag($0) }
                }
            }
            Section {
                Toggle(AppWords.shareTitle, isOn: Binding(get: { app.sharing }, set: { v in app.sharing = v; Task { _ = await radio.setSharing(v) } }))
            } header: { Text("Sharing") } footer: {
                Text("\(AppWords.shareWhat) It goes to EF Mesh over MQTT. Off also turns forest-chat's rough position off, as the setup page does. Also in Squad > Who can see where I am.")
            }
            // Forest-chat on its own and the phone uplink's switch, moved here from Who can see where I am (Lead decision
            // after UX-4, Android 108ad5a).
            Section { ForestChoice() }
            if Uplink.available {
                Section("Phone uplink") {
                    if radio.isConnected && radio.state.configComplete && EF.wifiSet(radio.snapshot) {
                        Text(Uplink.title).foregroundStyle(p.text)
                        StatusLine(kind: .info, text: Uplink.radioWifi)
                    } else {
                        // A phone setting, not a radio one: it saves with the radio away and never restarts the radio.
                        Toggle(isOn: Binding(get: { app.phoneUplink && app.sharing }, set: { app.setPhoneUplink($0) })) {
                            Text(Uplink.title).fixedSize(horizontal: false, vertical: true)
                        }
                        .disabled(!app.sharing)
                        Text(app.sharing ? Uplink.what : Uplink.reportsOff)
                            .font(.footnote).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("Phone uplink (MQTT client proxy)", value: Uplink.words(radio.uplinkStatus))
                }
            }
            Section("Radio") {
                LabeledContent("Name", value: radio.state.longName)
                LabeledContent("Node", value: radio.state.myNodeNum.map { String(format: "!%08x", $0) } ?? "?")
                LabeledContent("Hardware", value: radio.state.hwModel.map { "\($0)" } ?? "?")
                LabeledContent("Firmware", value: radio.state.firmwareVersion ?? "?")
                LabeledContent("Region / preset", value: "\(radio.state.config.lora.region) / \(radio.state.config.lora.modemPreset)")
                LabeledContent("Role", value: "\(radio.state.config.device.role)")
                LabeledContent("Nodes heard", value: "\(radio.state.otherNodes.count)")
            }
            Section("Channels") {
                ForEach(radio.state.channelList.filter { $0.role != .disabled }, id: \.index) { c in
                    LabeledContent("\(c.index): \(c.settings.name.isEmpty ? "(default)" : c.settings.name)",
                                   value: "\(EF.classify(c).rawValue), precision \(c.settings.moduleSettings.positionPrecision)")
                }
            }
            Section("Tools") {
                Button("Show raw settings") { showRaw = true }
                ShareLink("Export connection log", item: radio.logText.isEmpty ? "No log yet." : radio.logText)
                Link("Open the official Meshtastic app", destination: URL(string: "https://apps.apple.com/app/meshtastic/id1586432531")!)
                Button("Forget this radio", role: .destructive) { Task { await radio.forgetRadio() } }
            }
            Section("About") {
                NavigationLink("Source code and licence") { SourceAndLicence() }
                Text("EF Mesh is free software (GPL-3.0-or-later). Not made by Electric Forest or Meshtastic.")
                Text(MapPackage.attribution).font(.footnote)
            }
        }
        .scrollContentBackground(.hidden)
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Advanced")
        .sheet(isPresented: $showRaw) {
            ScrollView { Text(rawJSON).font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding() }
        }
    }

    var rawJSON: String { radio.state.settingsJSON() }
}

/// The one place for the source repository link. Placeholder until the owner OKs publishing:
/// while `sourcePublished` is false it is shown as "coming soon", not as a link.
enum EFLinks {
    static let source = "https://github.com/efmesh/app-ios"
    static let sourcePublished = false
}

/// Advanced > Source code and licence (store rule 3).
struct SourceAndLicence: View {
    @Environment(\.palette) var p
    var sourceURL: URL? { EFLinks.sourcePublished ? URL(string: EFLinks.source) : nil }
    var licence: String {
        // The notice (copyright, third-party parts), then the plain GPL text.
        ["NOTICE", "LICENSE"].map { name in
            Bundle.main.url(forResource: name, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("EF Mesh is free software: you can share and change it under the GNU General Public License, version 3 or (at your choice) any later version. It comes with no warranty. Copyright (C) 2026 EF Mesh contributors.")
                    .foregroundStyle(p.text)
                if let u = sourceURL {
                    Link(destination: u) { Label("Get the source code", systemImage: "chevron.left.forwardslash.chevron.right").font(.headline).frame(minHeight: 48) }
                } else {
                    // An unpublished address isn't printed (PARITY-REVIEW S25).
                    Text("The link to the source code is added here when the code is published.").foregroundStyle(p.secondary)
                }
                Text("It uses the Meshtastic protobufs (GPL-3.0), SwiftProtobuf (Apache-2.0) and MapLibre Native (BSD-2-Clause). Map: \(MapPackage.attribution) Not made by Electric Forest or Meshtastic.")
                    .font(.footnote).foregroundStyle(p.secondary)
                Text(licence).font(.system(.caption2, design: .monospaced)).foregroundStyle(p.text)
            }
            .padding(20)
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Source code and licence")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The radio sheet behind the status pill.
struct RadioSheet: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss

    var body: some View {
        // Connected: the title already names the radio ("Your radio (9f2a)"), so the line under it just says so.
        StepScreen(title: radio.isConnected ? radio.radioLabel : "Your radio",
                   subtitle: radio.isConnected && !radio.isDemo ? "Connected" : radio.statusWords) {
            if radio.isConnected {
                Card {
                    if let m = radio.state.me, m.hasDeviceMetrics, m.deviceMetrics.batteryLevel > 0 {
                        let b = m.deviceMetrics.batteryLevel
                        StatusLine(kind: b > 20 ? .good : .warn, text: b > 100 ? "Plugged in" : "Battery \(b)%")
                    }
                    StatusLine(kind: radio.isEFReady(sharing: app.sharing) ? .good : .warn,
                               text: radio.isEFReady(sharing: app.sharing) ? "Ready for Electric Forest" : "Needs a few changes for Forest (Help tab)")
                    StatusLine(kind: .info, text: "\(radio.state.otherNodes.count) radios heard nearby")
                }
            }
        } actions: {
            if app.demoMode {
                BigButton(title: "End demo", style: .secondary) { dismiss(); Task { await app.endDemo() } }
            } else if radio.isConnected {
                BigButton(title: "Disconnect", style: .secondary) { Task { await radio.disconnect() } }
            }
            BigButton(title: radio.isConnected && !app.demoMode ? "Connect a different radio" : "Connect my radio", systemImage: "antenna.radiowaves.left.and.right") {
                dismiss()
                Task { await app.connectRadio() }
            }
        }
    }
}
