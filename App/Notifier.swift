import Combine
import SwiftUI
import UIKit
import UserNotifications
import EFMeshKit

/// Local notifications for squad messages and direct messages that arrive while EF Mesh is in the background
/// (Bluetooth background mode keeps the radio link; BLECentral restores it if iOS relaunches the app). Same rules and
/// words as Android (Kit MessageAlerts): nothing while the app is on screen, one notification per conversation (the
/// last 5 lines, replaced as more come in), grouped by squad / direct, tap opens that chat, coming back clears them.
/// Without permission it counts what it couldn't show, for the in-app ask (NotificationAskCard): no prompt at setup.
@MainActor
final class MessageNotifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    /// Messages that came in while backgrounded and couldn't be shown (no permission). Drives the ask.
    @Published private(set) var missed = 0
    @Published private(set) var permission: UNAuthorizationStatus = .notDetermined
    @AppStorage("notifyAsked") var asked = false

    private weak var app: AppModel?
    private var seen = Set<String>()
    private var unseen: [ChatMessage] = []
    private var primed = false
    /// Direct-message alerts ring at most once per sender a minute and 10 times an hour (Kit DMLimit, PARITY-REVIEW B33).
    private var dmLimit = MessageAlerts.DMLimit()
    private var inFront = true
    private var watch: AnyCancellable?
    private let center = UNUserNotificationCenter.current()
    static let category = "efm.message"

    func start(_ app: AppModel) {
        guard self.app == nil else { return }
        self.app = app
        if Self.debugAsk { missed = 3 }
        center.delegate = self
        // With previews hidden (the lock screen's default "When Unlocked"), iOS shows this instead of the text (L4).
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [],
                                                                 hiddenPreviewsBodyPlaceholder: "New message", options: [])])
        refreshPermission()
        watch = app.radio.$messages.receive(on: DispatchQueue.main).sink { [weak self] ms in self?.messages(ms) }
    }

    func phase(_ p: ScenePhase) {
        // Only "background" counts as away: an inactive app (Control Centre pulled down) is still on screen.
        inFront = p != .background
        if p == .active { clear(); refreshPermission() }
    }

    /// EFM_SCREEN=notifyask / notifyaskforgood (DEBUG screenshots): the card as after a missed message.
    static var debugAsk: Bool { DebugLaunch.screen == "notifyask" || DebugLaunch.screen == "notifyaskforgood" }

    var showAsk: Bool {
        if Self.debugAsk { return true }
        guard let app, missed > 0, !asked, !app.demoMode else { return false }
        return permission == .notDetermined || permission == .denied
    }

    /// The phone won't ask again (turned off in Settings): the button goes to Settings.
    var forGood: Bool { DebugLaunch.screen == "notifyaskforgood" || permission == .denied }

    func allow() {
        if forGood {
            if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) }
            answered()
            return
        }
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            refreshPermission()
            answered()
        }
    }

    func answered() { asked = true; missed = 0 }

    private func refreshPermission() {
        Task { let s = await center.notificationSettings(); permission = s.authorizationStatus }
    }

    private func messages(_ ms: [ChatMessage]) {
        let fresh = ms.filter { seen.insert($0.id).inserted }
        // What was there before we started listening (and the demo's script) is not news.
        guard primed else { primed = true; return }
        guard let app, !inFront else { return }
        let r = app.radio
        let squad = r.squadChannel?.slot
        let alerting = fresh.filter {
            MessageAlerts.conversation(of: $0, myNum: r.state.myNodeNum, squadIndex: squad, demo: r.isDemo || app.demoMode) != nil
        }
        guard !alerting.isEmpty else { return }
        guard permission == .authorized || permission == .provisional || permission == .ephemeral else {
            missed += alerting.count
            return
        }
        unseen += alerting
        // A burst of direct messages past the limit stays in the chat and in the next alert; it just doesn't ring now.
        let now = ProcessInfo.processInfo.systemUptime
        let rings = alerting.contains { !$0.isDirect } || alerting.contains { dmLimit.allow(from: $0.from, at: now) }
        guard rings else { return }
        post(MessageAlerts.plan(unseen, myNum: r.state.myNodeNum, squadIndex: squad, squadName: r.squadChannel?.settings.name,
                                squadMembers: Set(r.squadMembers.map(\.num)), demo: false, name: { r.name(of: $0) }))
    }

    private func post(_ alerts: [MessageAlerts.Alert]) {
        let summary = MessageAlerts.summary(alerts)
        for a in alerts {
            let c = UNMutableNotificationContent()
            c.title = a.title
            if let line = MessageAlerts.countLine(a) { c.subtitle = line }
            c.body = a.body
            c.sound = .default
            c.threadIdentifier = a.thread
            c.categoryIdentifier = Self.category
            c.userInfo = ["open": a.openKey]
            if let summary { c.summaryArgument = summary }
            // Same identifier per conversation: the new content replaces the old notification.
            center.add(UNNotificationRequest(identifier: a.openKey, content: c, trigger: nil))
        }
    }

    private func clear() {
        guard !unseen.isEmpty else { return }
        unseen = []
        center.removeAllDeliveredNotifications()
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let key = response.notification.request.content.userInfo["open"] as? String
        await MainActor.run { self.open(key) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [] // never on screen while the app is open: the chat shows it
    }

    private func open(_ key: String?) {
        guard let app, let c = MessageAlerts.parseOpenKey(key) else { return }
        let conv: Conversation
        switch c { case .channel(let i): conv = .channel(i); case .direct(let n): conv = .direct(n) }
        guard app.route == .main else { return }
        app.tab = .chat
        app.openChat = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak app] in app?.openChat = conv }
    }
}

/// The notification ask, in context: shown once, the first time someone comes back to EF Mesh after squad or
/// direct messages came in while it was in the background and the phone couldn't show them (Android's moment).
struct NotificationAskCard: View {
    @ObservedObject var notifier: MessageNotifier
    @Environment(\.palette) var p

    var body: some View {
        Card {
            Text(MessageAlerts.askTitle).font(.title3.weight(.bold)).foregroundStyle(p.text)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(MessageAlerts.askText(missed: notifier.missed)).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
            if notifier.forGood {
                Text(MessageAlerts.askForGood).font(.subheadline).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            }
            BigButton(title: notifier.forGood ? MessageAlerts.askSettings : MessageAlerts.askAllow) { notifier.allow() }
            BigButton(title: MessageAlerts.askNotNow, style: .secondary) { notifier.answered() }
        }
        .padding(.horizontal, 16).padding(.top, 12)
    }
}
