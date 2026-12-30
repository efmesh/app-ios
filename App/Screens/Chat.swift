import SwiftUI
import UIKit
import EFMeshKit

struct ChatTab: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    @State private var showMore = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                RadioPill { app.showRadioSheet = true }
                Text("Messages").font(.largeTitle.weight(.heavy)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                if !radio.isConnected && app.conversations.isEmpty {
                    Card { StatusLine(kind: .info, text: "Connect your radio to send and get messages.") }
                    BigButton(title: "Connect my radio", systemImage: "antenna.radiowaves.left.and.right") { Task { await app.connectRadio() } }
                } else if app.conversations.isEmpty || radio.squad == nil {
                    Card { StatusLine(kind: .info, text: "Set up a squad to start chatting.") }
                }
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(app.conversations) { c in
                            NavigationLink(value: c) { row(c) }.buttonStyle(.plain)
                        }
                        let more = app.moreConversations
                        if showMore {
                            ForEach(more) { c in NavigationLink(value: c) { row(c) }.buttonStyle(.plain) }
                        }
                        if !more.isEmpty {
                            Button(showMore ? "Fewer chats" : "More chats (\(more.count))") { showMore.toggle() }
                                .font(.headline).foregroundStyle(p.accent).frame(minHeight: 48)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .background(p.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Conversation.self) { ChatView(conversation: $0) }
            .navigationDestination(item: $app.openChat) { ChatView(conversation: $0) }
        }
    }

    func row(_ c: Conversation) -> some View {
        let last = app.messages(in: c).last
        return HStack(spacing: 14) {
            Image(systemName: icon(c)).font(.title2).foregroundStyle(p.accent).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.conversationTitle(c)).font(.headline).foregroundStyle(p.text)
                Text(last.map { "\($0.outgoing ? "You" : radio.name(of: $0.from)): \(Meet.shown($0, squadIndex: app.squadIndex))" } ?? "No messages yet")
                    .font(.subheadline).foregroundStyle(p.secondary).lineLimit(1)
            }
            Spacer()
            // When the chat was last active matters at a festival (PARITY-REVIEW S33).
            if let last { Text(ageWords(last.date, now: app.now)).font(.subheadline).foregroundStyle(p.secondary).fixedSize() }
            Image(systemName: "chevron.right").foregroundStyle(p.secondary).accessibilityHidden(true)
        }
        .padding(14).frame(minHeight: 64)
        .background(p.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    func icon(_ c: Conversation) -> String {
        switch c {
        case .direct: return "person.fill"
        case .channel(let i):
            if let ch = radio.state.channels[Int(i)], EF.classify(ch) == .squad { return "person.3.fill" }
            return "megaphone.fill"
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @Environment(\.palette) var p
    let conversation: Conversation
    @State private var draft = ""
    @FocusState private var focused: Bool

    var isPublic: Bool {
        if case .channel(let i) = conversation, let ch = radio.state.channels[Int(i)] { return EF.classify(ch) != .squad }
        return false
    }

    var body: some View {
        let msgs = app.messages(in: conversation)
        VStack(spacing: 0) {
            if app.sayHi && !isPublic, case .channel = conversation {
                // First run just finished (UX N17).
                Text("You're in \(radio.squadChannel?.settings.name ?? "your squad"). Say hi")
                    .font(.headline).foregroundStyle(p.onAccent)
                    .frame(maxWidth: .infinity).padding(12).background(p.accent)
                    .accessibilityAddTraits(.isHeader)
            }
            if isPublic {
                Text("Everyone nearby can read this chat.").font(.subheadline.weight(.semibold)).foregroundStyle(p.warn)
                    .frame(maxWidth: .infinity).padding(8).background(p.card)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if msgs.isEmpty {
                            Text("No messages yet. Say hi!").foregroundStyle(p.secondary).padding(.top, 40)
                        }
                        ForEach(msgs) { m in
                            // A squad meet text: the pin bubble with Find/Done, or why it's off the map (Meet here).
                            if let st = Meet.state(m, in: msgs, squadIndex: app.squadIndex, now: app.now, done: app.meetDone),
                               let pt = Meet.parse(m.text) {
                                MeetBubble(message: m, point: pt, state: st).id(m.id)
                            } else {
                                Bubble(message: m).id(m.id)
                            }
                        }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: msgs.count) { _, _ in if let l = msgs.last { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } } }
                .onAppear { if let l = msgs.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                // The keyboard takes the bottom of the screen: keep the newest message (and a meet bubble's
                // Find / Done) above the input bar once it is up.
                .onChange(of: focused) { _, up in
                    guard up, let l = msgs.last else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if let l = msgs.last { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } }
                }
            }
            composer
        }
        .background(p.background.ignoresSafeArea())
        .onAppear {
            if app.sayHi { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { focused = true } }
        }
        .onDisappear { app.sayHi = false }
        .navigationTitle(app.conversationTitle(conversation))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(p.card, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    var composer: some View {
        let used = TextLimits.bytes(draft)
        let left = TextLimits.messageBytes - used
        return VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.body)
                    .padding(12).frame(minHeight: 48)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(p.text)
                    .focused($focused)
                    .accessibilityLabel("Message")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 44))
                        .foregroundStyle(canSend ? p.accent : p.secondary.opacity(0.5))
                }
                .disabled(!canSend)
                .frame(width: 52, height: 52)
                .accessibilityLabel("Send")
            }
            if let words = AppWords.composerCounter(bytes: used) {
                Text(words)
                    .font(.caption.weight(.semibold)).foregroundStyle(left < 0 ? p.bad : p.secondary)
            }
            if !radio.isConnected {
                Text("Radio not connected").font(.caption.weight(.semibold)).foregroundStyle(p.bad)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(p.background)
    }

    var canSend: Bool {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && TextLimits.bytes(t) <= TextLimits.messageBytes && radio.isConnected
    }

    func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        // No tap is dropped: the Kit paces texts from the radio's own answer (PARITY-REVIEW F6, B39).
        draft = ""
        Task {
            switch conversation {
            case .channel(let i): await radio.send(t, channel: i)
            case .direct(let n):
                // Only ever on the squad's slot; no squad, no DM (Kit sendDirect, PARITY-REVIEW B2).
                await radio.sendDirect(t, to: n)
            }
        }
    }
}

struct Bubble: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var radio: RadioController
    @EnvironmentObject var location: Location
    @Environment(\.palette) var p
    let message: ChatMessage
    /// "Why?" under a squad text nobody repeated: Why can't I talk, as a sheet (a lazy list can't push).
    @State private var showWhy = false

    var body: some View {
        HStack {
            if message.outgoing { Spacer(minLength: 50) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
                if !message.outgoing {
                    Text(radio.name(of: message.from)).font(.caption.weight(.bold)).foregroundStyle(p.secondary)
                }
                Text(message.text)
                    .font(.body)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .foregroundStyle(message.outgoing ? p.onAccent : p.text)
                    .background(message.outgoing ? p.accent : p.card, in: RoundedRectangle(cornerRadius: 16))
                HStack(spacing: 6) {
                    Text(ageWords(message.date))
                    if message.outgoing {
                        if radio.isDemo {
                            // The demo radio sends nothing: never "delivered" (UX N02).
                            Text("Demo: not really sent")
                        } else {
                            Image(systemName: deliveryIcon).accessibilityHidden(true)
                            Text(message.delivery.words)
                        }
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(message.delivery.isFailure && !radio.isDemo ? p.bad : p.secondary)
                if let quiet = message.delivery.quietNote, message.outgoing, !radio.isDemo {
                    // Quiet, not an error (UX-4 W4-4, Lead's five phrases): small, normal weight, softer, under "sent";
                    // friends nearby may have heard it straight from our radio (spec/PROTOCOL.md "Delivery states").
                    // "Why?" opens Why can't my squad hear or see me on its card.
                    HStack(spacing: 8) {
                        Text(quiet).font(.caption2).foregroundStyle(p.secondary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                        Button { showWhy = true } label: {
                            Text(Delivery.whyLink).font(.caption).underline().foregroundStyle(p.accent)
                                .frame(minWidth: 48, minHeight: 48).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if message.delivery.isFailure && !radio.isDemo {
                    if let f = message.failure { Text(f).font(.caption2).foregroundStyle(p.secondary) }
                    Button("Send again") {
                        Task {
                            await radio.send(message.text, channel: message.channel, to: message.to)
                        }
                    }
                    .font(.subheadline.weight(.bold)).foregroundStyle(p.accent).frame(minHeight: 48)
                }
            }
            if !message.outgoing { Spacer(minLength: 50) }
        }
        .accessibilityAction(named: "Send again") {
            if message.delivery.isFailure { Task { await radio.send(message.text, channel: message.channel, to: message.to) } }
        }
        .accessibilityAction(named: "Why?") { if message.delivery.quietNote != nil && !radio.isDemo { showWhy = true } }
        .sheet(isPresented: $showWhy) {
            NavigationStack {
                WhyCantITalk(focus: .notRepeated)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showWhy = false }.font(.headline) } }
            }
            .environmentObject(app).environmentObject(radio).environmentObject(location)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(message.outgoing ? "You" : radio.name(of: message.from)) said: \(message.text). \(message.outgoing ? (radio.isDemo ? "Demo: not really sent" : message.delivery.words + (message.delivery.quietNote.map { ", \($0)" } ?? "")) : "")")
    }

    var deliveryIcon: String {
        switch message.delivery {
        case .sending: return "clock"
        case .sent: return "checkmark"
        case .delivered, .heard: return "checkmark.circle.fill"
        case .notDelivered, .notSent: return "exclamationmark.circle"
        case .notRepeated: return "checkmark"
        }
    }
}
