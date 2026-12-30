import SwiftUI
import AVFoundation
import EFMeshKit
import CoreImage.CIFilterBuiltins
import VisionKit

/// Onboarding squad step: start, join, or later.
struct SquadChoiceView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var p
    @State private var sheet: Sheet?
    /// scan: "Scan a friend's code", the camera asked at once; join: the Join screen first, camera on its own tap
    /// (UX-4 W4-8); changes: "Not now" after "No code", the Forest settings alone (W4-7).
    enum Sheet: String, Identifiable { case start, join, scan, changes; var id: String { rawValue } }

    var body: some View {
        StepScreen(title: "Your squad", subtitle: "Your squad is your group of friends. Only your squad sees your messages and exactly where you are.") {
            Image(systemName: "person.3.fill").font(.system(size: 84)).foregroundStyle(p.accent)
                .frame(maxWidth: .infinity).padding(.vertical, 16).accessibilityHidden(true)
            Card {
                StatusLine(kind: .info, text: "One person starts the squad. Everyone else scans their code.")
            }
        } actions: {
            BigButton(title: "Join my friends' squad", systemImage: "qrcode.viewfinder") { sheet = .join }
            BigButton(title: "Start a squad", systemImage: "plus", style: .secondary) { sheet = .start }
            // No squad after all: the Forest settings alone, still shown before anything is written (W4-7).
            Button("Not now") { if app.setupPending { sheet = .changes } else { app.route = .name } }
                .font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
        }
        .onAppear { if app.joinFirst { app.joinFirst = false; sheet = .scan } }
        .sheet(item: $sheet) { s in
            NavigationStack {
                Group {
                    switch s {
                    case .start: SquadStartView(askName: true) { ok in finished(ok) }
                    case .join, .scan: SquadJoinView(askName: true, scanNow: s == .scan) { ok in finished(ok) }
                    case .changes: ChangesView(squad: nil, askName: true) { ok in finished(ok) }
                    }
                }
            }
            .environment(\.palette, p)
        }
    }

    func finished(_ ok: Bool) {
        sheet = nil
        if ok { app.setupPending = false; app.afterSquad() }
    }
}

struct SquadStartView: View {
    @Environment(\.palette) var p
    @State private var name = ""
    @State private var squad: SquadInfo?
    var initialName = ""
    var askName = false
    let done: (Bool) -> Void

    var body: some View {
        if let squad {
            ChangesView(squad: squad, askName: askName) { ok in if ok { done(true) } else { self.squad = nil } }
        } else {
            let c = Squad.checkName(name)
            StepScreen(title: "Start a squad", subtitle: "Pick a short name your friends will recognise.") {
                TextField("Squad name", text: $name)
                    .font(.title2.weight(.semibold))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .padding(16)
                    .frame(minHeight: 60)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(p.text)
                    .accessibilityLabel("Squad name")
                HStack {
                    Text("Up to 11 letters (emoji use more).").foregroundStyle(p.secondary)
                    Spacer()
                    Text(AppWords.squadNameCounter(bytes: name.utf8.count)).foregroundStyle(name.utf8.count > Squad.nameMaxBytes ? p.bad : p.secondary)
                }
                .font(.subheadline)
                if !name.isEmpty {
                    ForEach(c.errors, id: \.self) { StatusLine(kind: .bad, text: $0) }
                    ForEach(c.warnings, id: \.self) { StatusLine(kind: .warn, text: $0) }
                }
                Card {
                    StatusLine(kind: .info, text: "Your phone makes a new secret code for the squad. It stays on your radio and your friends' radios.")
                }
            } actions: {
                BigButton(title: "Make my squad", systemImage: "arrow.right") {
                    squad = SquadInfo(name: name.trimmingCharacters(in: .whitespacesAndNewlines), keyBytes: Squad.generateKey())
                }
                .disabled(!c.ok)
                .opacity(c.ok ? 1 : 0.5)
            }
            .onAppear { if name.isEmpty { name = initialName } }
        }
    }
}

struct SquadJoinView: View {
    @Environment(\.palette) var p
    @State private var link = ""
    @State private var result: SquadLinkResult?
    @State private var chosen: SquadInfo?
    var initialLink = ""
    var askName = false
    /// "Scan a friend's code": ask for the camera as the screen opens. Otherwise the screen comes first and the camera
    /// is asked on "Use the camera", so someone with a link can paste it without a camera prompt (UX-4 W4-8).
    var scanNow = false
    let done: (Bool) -> Void

    var body: some View {
        if let chosen {
            ChangesView(squad: chosen, askName: askName, joining: true) { ok in if ok { done(true) } else { self.chosen = nil } }
        } else {
            StepScreen(title: "Join a squad", subtitle: "Point your camera at your friend's squad code.") {
                QRScanner(askNow: scanNow) { code in found(code) }
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("Camera for scanning the squad code")
                Text("Squad link from your friend").font(.headline).foregroundStyle(p.text)
                TextField("Paste the link here", text: $link, axis: .vertical)
                    .lineLimit(1...3)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(14)
                    .frame(minHeight: 56)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(p.text)
                    .onChange(of: link) { _, v in if !v.isEmpty { found(v) } }
                if let r = result, !r.ok {
                    ForEach(r.errors, id: \.self) { StatusLine(kind: .bad, text: $0) }
                }
                if let r = result, r.squads.count > 1 {
                    Text("Which squad?").font(.headline).foregroundStyle(p.text)
                    ForEach(r.squads, id: \.self) { s in
                        BigButton(title: s.name, style: .secondary) { chosen = s }
                    }
                }
            } actions: {
                BigButton(title: "Paste link", systemImage: "doc.on.clipboard", style: .secondary) {
                    if let s = UIPasteboard.general.string { link = s }
                }

            }
            .onAppear { if link.isEmpty && !initialLink.isEmpty { link = initialLink } }
        }
    }

    func found(_ text: String) {
        let r = Squad.squadsFromLink(text)
        result = r
        if r.ok, r.squads.count == 1 { chosen = r.squads[0] }
    }
}

/// The two QR codes, as on the setup page: full EF setup + squad, and squad only. The warning sits above
/// the code; everything scrolls and nothing is pinned over the code, at any text size (UX F11, F12, N20).
struct InviteView: View {
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    @State private var full = true

    var body: some View {
        content
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder var content: some View {
        if let squad = radio.squad {
            let url = full ? Squad.efSetupURL(squad: squad) : Squad.inviteURL(squad)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Invite to \(squad.name)").font(.largeTitle.weight(.heavy)).foregroundStyle(p.text)
                        .accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        kindButton("New radio", selected: full) { full = true }
                        kindButton("Already set up", selected: !full) { full = false }
                    }
                    Text(full ? "Sets up everything, with your squad first." : "Adds just the squad to a radio already on the Forest settings.")
                        .font(.body).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                    StatusLine(kind: .warn, text: "Only show this to friends. Anyone who scans it can read your squad's messages and see where you are.")
                    // A fixed size: the code never grows or shrinks with the text size, and keeps its white margin.
                    QRCode(text: url, side: 280)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(full ? "QR code: Forest setup and the squad \(squad.name)" : "QR code: the squad \(squad.name)")
                    Text("Show this to each friend. They open EF Mesh, tap Join, and point their camera here.")
                        .foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                    ShareLink(item: url, subject: Text("Join \(squad.name)"), message: Text("Join my squad on EF Mesh")) {
                        Label("Send the link instead", systemImage: "square.and.arrow.up")
                            .font(.title3.weight(.bold)).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(p.accent)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(p.accent, lineWidth: 2))
                    }
                    BigButton(title: "Done") { dismiss() }
                }
                .padding(.horizontal, 22).padding(.top, 24).padding(.bottom, 20)
            }
            .background(p.background.ignoresSafeArea())
        } else {
            StepScreen(title: "No squad yet", subtitle: "Start a squad first, then invite your friends.") { EmptyView() } actions: {
                BigButton(title: "Done", style: .secondary) { dismiss() }
            }
        }
    }

    /// "New radio" / "Already set up": filled with a check when chosen; grows with the text size.
    func kindButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected { Image(systemName: "checkmark").font(.headline.weight(.heavy)) }
                Text(title).font(.headline).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(selected ? p.onAccent : p.accent)
            .background(selected ? p.accent : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.accent, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// The Squad tab.
struct SquadTab: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var sheet: Sheet?
    enum Sheet: String, Identifiable { case invite, start, join, name, whoCanSee; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    RadioPill { app.showRadioSheet = true }
                    // You first: your name and Change, one tap (UX F30).
                    Button { sheet = .name } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(p.accent).accessibilityHidden(true)
                            Text("You: \(radio.state.longName.isEmpty ? "no name yet" : radio.state.longName)")
                                .font(.headline).foregroundStyle(p.text).multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Text("Change").font(.headline).foregroundStyle(p.accent).fixedSize()
                        }
                        .padding(14).frame(minHeight: 56)
                        .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("You: \(radio.state.longName.isEmpty ? "no name yet" : radio.state.longName). Change your name")
                    // Friends first, the reason to open the tab (PARITY-REVIEW F1, Lead). Who can see is one line
                    // below them that opens its own screen (Android's summary row).
                    if let s = radio.squad {
                        Text("Your squad").font(.title3).foregroundStyle(p.secondary)
                        Text(s.name).font(.largeTitle.weight(.heavy)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                        let members = radio.squadMembers
                        Card {
                            if members.isEmpty {
                                StatusLine(kind: .info, text: "No one from your squad heard yet. They show up here when their radios are near.")
                            }
                            ForEach(members, id: \.num) { n in memberRow(n) }
                        }
                        whoCanSeeRow
                        BigButton(title: "Invite friends", systemImage: "qrcode") { sheet = .invite }
                    } else {
                        Text("No squad yet").font(.largeTitle.weight(.heavy)).foregroundStyle(p.text)
                        Text("Start one, or join your friends'.").font(.title3).foregroundStyle(p.secondary)
                        BigButton(title: "Join my friends' squad", systemImage: "qrcode.viewfinder") { sheet = .join }
                        BigButton(title: "Start a squad", systemImage: "plus", style: .secondary) { sheet = .start }
                        whoCanSeeRow
                    }
                    if radio.squad != nil {
                        BigButton(title: "Join a different squad", style: .secondary) { sheet = .join }
                    }
                }
                .padding(20)
            }
            .background(p.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(item: $sheet) { s in
            NavigationStack {
                switch s {
                case .invite: InviteView()
                case .start: SquadStartView { _ in sheet = nil }
                case .join: SquadJoinView { _ in sheet = nil }
                case .name: NameView { sheet = nil }
                case .whoCanSee:
                    ScrollView { WhoCanSee().padding(20) }
                        .background(p.background.ignoresSafeArea())
                        .navigationTitle("Who can see where I am").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil }.font(.headline) } }
                }
            }
            .environment(\.palette, p)
        }
    }
}

extension SquadTab {
    /// "Who can see where I am / Squad: exact spot · Forest: rough area" (Kit AppWords.whoCanSeeSummary), with the
    /// radio's last values while it is away.
    var whoCanSeeRow: some View {
        let on = radio.isConnected && radio.state.configComplete
        let sq = on ? radio.squadChannel.map { Int($0.settings.moduleSettings.positionPrecision) } : (radio.lastSquadPrecision >= 0 ? radio.lastSquadPrecision : nil)
        let fc = on ? radio.forestChatChannel.map { Int($0.settings.moduleSettings.positionPrecision) } : (radio.lastForestPrecision >= 0 ? radio.lastForestPrecision : nil)
        let known = on || sq != nil || fc != nil
        return Button { sheet = .whoCanSee } label: {
            HelpRow(icon: "location.fill", title: "Who can see where I am",
                    detail: AppWords.whoCanSeeSummary(squad: sq, forest: fc, known: known, connected: on))
        }
        .buttonStyle(.plain)
    }

    /// One friend: name, when heard (faded and "may have moved" when the spot is over 15 min old), Message and
    /// Find (UX F29).
    func memberRow(_ n: RadioNode) -> some View {
        let pos = n.radioPosition
        let heardAt = n.lastHeardDate ?? pos?.time
        let stale = (pos?.time ?? heardAt).map { app.now.timeIntervalSince($0) > 15 * 60 } ?? true
        let heard = "Last heard \(ageWords(heardAt, now: app.now))" + (pos == nil ? ". No location from them yet." : stale ? ", may have moved" : "")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                MemberDot(node: n).opacity(stale ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(n.displayName).font(.headline).foregroundStyle(p.text)
                    Text(heard).font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            // Side by side when they fit, stacked at large text sizes (never "Mes-sage").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { memberActions(n, hasSpot: pos != nil) }
                VStack(alignment: .leading, spacing: 0) { memberActions(n, hasSpot: pos != nil) }
            }
            .foregroundStyle(p.accent)
            .padding(.leading, 52)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder func memberActions(_ n: RadioNode, hasSpot: Bool) -> some View {
        Button { app.openChat = .direct(n.num); app.tab = .chat } label: {
            Label("Message", systemImage: "bubble.left.fill").font(.headline).fixedSize().frame(minHeight: 48)
        }
        .accessibilityLabel("Message \(n.displayName)")
        if hasSpot {
            Button { app.findTarget = n.num; app.tab = .map } label: {
                Label("Find", systemImage: "location.north.line.fill").font(.headline).fixedSize().frame(minHeight: 48)
            }
            .accessibilityLabel("Find \(n.displayName) on the map")
        }
    }
}

struct MemberDot: View {
    let node: RadioNode
    init(node: RadioNode) { self.node = node }
    var body: some View {
        ZStack {
            Circle().fill(SquadColors.color(node.num))
            Text(node.initial).font(.headline.weight(.heavy)).foregroundStyle(SquadColors.ink(node.num))
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }
}

/// QR code image.
struct QRCode: View {
    let text: String
    var side: CGFloat = 280
    var body: some View {
        if let img = Self.image(text) {
            Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                .frame(width: side, height: side)
                .padding(16).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    static func image(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Camera QR scanner (VisionKit). Shows a note where there is no camera (simulator).
struct QRScanner: View {
    @Environment(\.palette) var p
    /// Ask for the camera as it appears (only "Scan a friend's code"; W4-8).
    var askNow = false
    let onCode: (String) -> Void
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    var body: some View {
        scanner.onAppear { if askNow && camera == .notDetermined && !DebugLaunch.active { askCamera() } }
    }

    @ViewBuilder var scanner: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable && !DebugLaunch.active {
            ScannerRep(onCode: onCode)
        } else {
            ZStack {
                p.card
                VStack(spacing: 10) {
                    Image(systemName: "camera.fill").font(.system(size: 44)).foregroundStyle(p.secondary).accessibilityHidden(true)
                    // Not allowed is not the same as no camera: say so, and offer the way back (PARITY-REVIEW S14, F5).
                    if DataScannerViewController.isSupported && camera != .authorized && !DebugLaunch.active {
                        Text("Camera is off for EF Mesh, so it can't scan the code. It only looks for the code; no photos are kept.")
                            .multilineTextAlignment(.center).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Use the camera") { askCamera() }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
                    } else {
                        Text("The camera isn't available. Paste the link below.").multilineTextAlignment(.center).foregroundStyle(p.secondary)
                    }
                }
                .padding()
            }
        }
    }

    func askCamera() {
        if camera == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { camera = AVCaptureDevice.authorizationStatus(for: .video) }
            }
        } else if let u = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(u)
        }
    }

    struct ScannerRep: UIViewControllerRepresentable {
        let onCode: (String) -> Void
        func makeUIViewController(context: Context) -> DataScannerViewController {
            let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                              isHighlightingEnabled: true)
            v.delegate = context.coordinator
            try? v.startScanning()
            return v
        }
        func updateUIViewController(_ v: DataScannerViewController, context: Context) {}
        func makeCoordinator() -> C { C(onCode: onCode) }
        final class C: NSObject, DataScannerViewControllerDelegate {
            let onCode: (String) -> Void
            init(onCode: @escaping (String) -> Void) { self.onCode = onCode }
            func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
                for i in items { if case .barcode(let b) = i, let v = b.payloadStringValue { onCode(v); return } }
            }
        }
    }
}

/// "What should your squad call you?": a labelled, focused field that starts empty, the suggestion as a
/// one-tap "Use Sunny Owl" chip, and (first run) "leave it empty" = the radio keeps its name. Same as Android
/// (UX review 3 NEW-1, NEW-10).
struct NamePrompt: View {
    @Environment(\.palette) var p
    @Binding var name: String
    let suggestion: String?
    var firstRun = true
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    /// First run with the field empty: the suggestion is the screen's main button (the parent's "Use …"), not a chip.
    var offer: String? { AppWords.nameOffer(suggestion: suggestion, typed: name, firstRun: firstRun) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your name").font(.headline).foregroundStyle(p.text)
            TextField("Your first name or a nickname", text: $name)
                .font(.title2.weight(.semibold))
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .focused($focused)
                .onSubmit(onSubmit)
                .padding(16).frame(minHeight: 60)
                .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(focused ? p.accent : .clear, lineWidth: 2))
                .foregroundStyle(p.text)
                .accessibilityLabel("Your name")
                .onChange(of: name) { _, v in if v.utf8.count > TextLimits.longNameBytes { name = TextLimits.clip(v, bytes: TextLimits.longNameBytes) } }
            if offer != nil {
                Text(AppWords.typeYourOwn)
                    .font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let s = suggestion, !s.isEmpty, !firstRun || name.trimmingCharacters(in: .whitespaces).isEmpty, name.trimmingCharacters(in: .whitespaces) != s {
                Button { name = s } label: {
                    Label("Use \(s)", systemImage: "person.fill")
                        .font(.headline).multilineTextAlignment(.leading)
                        .padding(.horizontal, 16).frame(minHeight: 48)
                        .foregroundStyle(p.accent)
                        .overlay(Capsule().stroke(p.accent, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Puts this name in the field")
            }
            if firstRun && offer == nil && name.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Or leave it empty: your radio keeps the name it has.")
                    .font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .id(StepScreenField.id)
        // Renaming: keyboard up, ready to type. First run: the keyboard opens only when the field is tapped, so it never
        // covers "Use …" on a small phone (UX-4 T1).
        .onAppear { if !firstRun { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { focused = true } } }
    }
}

/// The name step. First run: the field starts empty with the suggestion as a chip; Continue either way (empty
/// keeps the radio's name), so no random name is ever saved silently. Renaming later starts from the current name.
struct NameView: View {
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var long = ""
    @State private var short = ""
    @State private var shortEdited = false
    @State private var saving = false
    @State private var failure: String?
    @State private var filled = false
    /// First run (onboarding): empty field, suggestion chip, Continue. Otherwise: rename, Save / Not now.
    var suggest = false
    let done: () -> Void

    var firstRun: Bool { suggest }
    var suggestion: String? { NameSuggestion.suggestion(current: radio.state.longName, seed: radio.state.myNodeNum) }

    /// Renaming: start from the radio's current name when a person chose it.
    func prefill() {
        guard !firstRun, !filled, long.isEmpty, !radio.state.longName.isEmpty else { return }
        filled = true
        let n = radio.state.longName
        if !NameSuggestion.looksLikeRadioName(n) { long = n; short = radio.state.shortName; shortEdited = true }
    }

    var body: some View {
        let toSave = TextLimits.nameToSave(long: long, short: short)
        StepScreen(title: "What should your squad call you?", subtitle: "They see it next to your messages and on the map.") {
            NamePrompt(name: $long, suggestion: suggestion, firstRun: firstRun) { if toSave != nil || firstRun { save() } }
                .onChange(of: long) { _, _ in if !shortEdited { short = TextLimits.autoShortName(long) } }
            if toSave != nil {
                HStack {
                    Text("Short name (shown on radio screens)").font(.headline).foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    TextField("", text: $short)
                        .font(.title3.weight(.bold)).multilineTextAlignment(.center)
                        .frame(width: 90, height: 52)
                        .background(p.card, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(p.text)
                        .accessibilityLabel("Short name, up to 4 letters")
                        .onChange(of: short) { _, v in
                            if v.utf8.count > TextLimits.shortNameBytes { short = TextLimits.clip(v, bytes: TextLimits.shortNameBytes) }
                        }
                        .simultaneousGesture(TapGesture().onEnded { shortEdited = true })
                }
                Text("Up to \(TextLimits.longNameBytes) letters. Short name: up to 4 letters.").font(.subheadline).foregroundStyle(p.secondary)
                if saving { HStack { ProgressView(); Text("Saving… your radio may restart.").foregroundStyle(p.text) } }
                else { StatusLine(kind: .info, text: "Your radio restarts once to save it, about 10 seconds.") }
            }
            if let failure, !saving { StatusLine(kind: .bad, text: failure) }
        } actions: {
            if let offer = AppWords.nameOffer(suggestion: suggestion, typed: long, firstRun: firstRun) {
                // One tap names and saves (UX-4 T1); nothing is saved unless picked (UX-3 NEW-1).
                BigButton(title: AppWords.useName(offer), systemImage: "person.fill") {
                    long = offer; short = TextLimits.autoShortName(offer); save(as: offer)
                }
                .disabled(saving || !radio.isConnected)
                Button(AppWords.keepRadioName) { done() }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48).disabled(saving)
            } else {
                BigButton(title: firstRun ? "Continue" : "Save", systemImage: firstRun ? "arrow.right" : "checkmark") { save() }
                    .disabled(saving || (toSave == nil && !firstRun) || (toSave != nil && !radio.isConnected))
            }
            if !firstRun {
                Button("Not now") { done() }.font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
            }
        }
        .onAppear(perform: prefill)
        .onChange(of: radio.state.longName) { _, _ in prefill() }
    }

    /// `chosen`: the suggestion tapped ("Use …"), saved with its own short name; else what is in the fields.
    func save(as chosen: String? = nil) {
        let picked = chosen.flatMap { TextLimits.nameToSave(long: $0, short: TextLimits.autoShortName($0)) }
        guard let n = picked ?? TextLimits.nameToSave(long: long, short: short) else { if firstRun { done() }; return }
        saving = true; failure = nil
        Task {
            let ok = await radio.setName(long: n.long, short: n.short)
            saving = false
            if ok { done() } else { failure = radio.lastError ?? "Not saved. Keep your radio close and try again." }
        }
    }
}


/// Squad tab: "Who can see where I am" (UX review F21, N06-N09; Lead decision after UX-4: the squad's three choices
/// plus one sharing switch, Android 108ad5a). Radio-style rows that grow with the text size; each change goes to the
/// radio at once and the result shows right under the group that was tapped. Forest-chat on its own and passing
/// reports on through the phone are in Help > Advanced. Always shown: read-only with the last known values while the
/// radio is not connected.
struct WhoCanSee: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var result: (group: Part, text: String, kind: StatusLine.Kind)?
    @State private var working: Part?

    enum Part { case squad, reports }

    var body: some View {
        let can = radio.isConnected && radio.state.configComplete && working == nil
        let squadName = radio.isConnected ? radio.squadChannel?.settings.name : (radio.lastSquadName.isEmpty ? nil : radio.lastSquadName)
        let squadPrec = radio.isConnected ? radio.squadChannel.map { Int($0.settings.moduleSettings.positionPrecision) } : (radio.lastSquadPrecision >= 0 ? radio.lastSquadPrecision : nil)
        let forestPrec = radio.isConnected ? radio.forestChatChannel.map { Int($0.settings.moduleSettings.positionPrecision) } : (radio.lastForestPrecision >= 0 ? radio.lastForestPrecision : nil)
        Card {
            Text("Who can see where I am").font(.title3.weight(.bold)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
            Text("Your messages always go only where you send them. This is about your spot on the map.")
                .font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            if !radio.isConnected {
                StatusLine(kind: .info, text: squadPrec == nil && forestPrec == nil ? "Connect your radio to change these."
                           : "Connect your radio to change these. This is what your radio had last time.")
                // No dead end (UX review 3 NEW-5): the same Connect my radio as Chat and Why.
                if !app.demoMode {
                    BigButton(title: "Connect my radio", systemImage: "antenna.radiowaves.left.and.right", style: .secondary) {
                        Task { await app.connectRadio() }
                    }
                }
            }

            heading(squadName.map { "My squad (\($0))" } ?? "My squad")
            if let sq = squadPrec {
                let cur = sq >= 32 ? 32 : sq == 0 ? 0 : Int(Squad.forestChatPrecision)
                choice("Exact spot", detail: "Your squad sees where you are, updated every few minutes while your radio is on.", on: cur == 32, enabled: can) { setSquad(32) }
                choice("Rough area (about 300 ft)", on: cur == Int(Squad.forestChatPrecision), enabled: can) { setSquad(Squad.forestChatPrecision) }
                choice("Off: they don't see me", on: cur == 0, enabled: can) { setSquad(0) }
                feedback(.squad)
            } else {
                Text("No squad yet.").foregroundStyle(p.secondary)
            }

            // The one sharing switch. Lead decision after UX-2: off = exactly what efmesh-setup does, which also hides
            // your rough area from forest-chat.
            heading("EF Mesh and everyone at Forest")
            Toggle(isOn: Binding(get: { app.sharing }, set: { setReports($0) })) {
                Text(AppWords.sharingTitle).font(.headline).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!can)
            .frame(minHeight: 48)
            Text(AppWords.sharingWhat)
                .font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            feedback(.reports)

            if radio.isConnected && radio.state.configComplete && radio.state.config.position.gpsMode != .enabled {
                StatusLine(kind: .info, text: "Your radio has no GPS: your spot is shared only while EF Mesh is open.")
            }

            NavigationLink { AdvancedView() } label: {
                Text(AppWords.privacyMore).font(.headline).foregroundStyle(p.accent)
                    .frame(minHeight: 48, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
        }
    }

    func heading(_ t: String) -> some View {
        Text(t).font(.headline).foregroundStyle(p.text).padding(.top, 6).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One radio-style option: 48 pt or more, a check mark (not only colour) on the chosen one.
    func choice(_ title: String, detail: String? = nil, on: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { if !on { action() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold)).foregroundStyle(on ? p.accent : p.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(on ? .bold : .regular)).foregroundStyle(p.text)
                    if let detail, on { Text(detail).font(.subheadline).foregroundStyle(p.secondary) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(on ? p.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? p.accent : p.secondary.opacity(0.35), lineWidth: on ? 2 : 1))
            .opacity(enabled || on ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    @ViewBuilder func feedback(_ g: Part) -> some View {
        if working == g {
            HStack(spacing: 10) { ProgressView(); Text("Saving to your radio…").font(.subheadline.weight(.semibold)).foregroundStyle(p.text) }
                .accessibilityElement(children: .combine)
        } else if let r = result, r.group == g {
            StatusLine(kind: r.kind, text: r.text)
        }
    }

    func save(_ g: Part, okText: String = "Saved to your radio.", _ op: @escaping () async -> Bool) {
        working = g; result = nil
        Task {
            let ok = await op()
            working = nil
            result = (g, ok ? okText : "Not saved. Keep your radio close and try again.", ok ? .good : .bad)
            UIAccessibility.post(notification: .announcement, argument: result?.text)
        }
    }

    func setSquad(_ bits: UInt32) {
        guard let i = radio.squadChannel?.index else { return }
        save(.squad) { await radio.setPrecision(channel: Int(i), bits: bits) }
    }

    func setReports(_ on: Bool) {
        let before = app.sharing
        save(.reports, okText: on ? "Saved to your radio." : "Saved to your radio. Everyone at Forest no longer sees your rough area.") {
            app.sharing = on
            let ok = await radio.setSharing(on)
            if !ok { app.sharing = before }
            return ok
        }
    }
}

/// Advanced > Sharing: forest-chat on its own (rough area or off), moved from Who can see where I am (Lead decision
/// after UX-4, Android ForestChoice). Rows of the Advanced form; the result shows under them.
struct ForestChoice: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var working = false
    @State private var result: (text: String, kind: StatusLine.Kind)?

    var body: some View {
        let can = radio.isConnected && radio.state.configComplete && !working
        let fc = radio.isConnected ? radio.forestChatChannel.map { Int($0.settings.moduleSettings.positionPrecision) } : (radio.lastForestPrecision >= 0 ? radio.lastForestPrecision : nil)
        Text("Everyone at Forest (forest-chat)").font(.headline).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
        if radio.state.configComplete && fc == nil {
            Text("You're not on forest-chat.").foregroundStyle(p.secondary)
        } else {
            row("Rough area (about 300 ft)", on: fc.map { $0 != 0 } ?? false, enabled: can && app.sharing && fc != nil) { set(Squad.forestChatPrecision) }
            row("Off", on: fc == 0, enabled: can && fc != nil) { set(0) }
            if !app.sharing {
                Text("Sharing is off, so everyone at Forest doesn't see you either.").font(.subheadline).foregroundStyle(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if working {
                HStack(spacing: 10) { ProgressView(); Text("Saving to your radio…").font(.subheadline.weight(.semibold)) }
                    .accessibilityElement(children: .combine)
            } else if let r = result {
                StatusLine(kind: r.kind, text: r.text)
            }
        }
    }

    func row(_ title: String, on: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { if !on { action() } } label: {
            HStack {
                Text(title).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if on { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(p.accent) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    func set(_ bits: UInt32) {
        guard let i = radio.forestChatChannel?.index else { return }
        working = true; result = nil
        Task {
            let ok = await radio.setPrecision(channel: Int(i), bits: bits)
            working = false
            if ok { result = (text: "Saved to your radio.", kind: StatusLine.Kind.good) }
            else { result = (text: "Not saved. Keep your radio close and try again.", kind: StatusLine.Kind.bad) }
            UIAccessibility.post(notification: .announcement, argument: result?.text)
        }
    }
}
