import SwiftUI
import UIKit
import EFMeshKit

/// The one obvious next action on a screen: full width, at least 56 pt tall.
struct BigButton: View {
    @Environment(\.palette) var p
    let title: String
    var systemImage: String? = nil
    var style: Style = .primary
    /// Short side-by-side buttons (Find / Done): one line, shrinking a little rather than breaking a word.
    var oneLine = false
    let action: () -> Void

    enum Style { case primary, secondary, danger }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let systemImage { Image(systemName: systemImage).font(.title3.weight(.semibold)) }
                Text(title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                    .lineLimit(oneLine ? 1 : nil).minimumScaleFactor(oneLine ? 0.6 : 1)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 16)
            .foregroundStyle(fg)
            .background(bg, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(style == .secondary ? p.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    var bg: Color {
        switch style {
        case .primary: return p.accent
        case .secondary: return .clear
        case .danger: return p.bad
        }
    }
    var fg: Color {
        switch style {
        case .primary: return p.onAccent
        case .secondary: return p.accent
        case .danger: return .white
        }
    }
}

/// A rounded panel.
struct Card<Content: View>: View {
    @Environment(\.palette) var p
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(p.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// A screen with a big title, scrolling content and the main action pinned at the bottom. At accessibility
/// text sizes the buttons scroll with the words instead, so the pinned block never squeezes the reading
/// space to a sliver (UX review 3 F42, F06). "More below" scrolls on when tapped.
struct StepScreen<Content: View, Actions: View>: View {
    @Environment(\.palette) var p
    @Environment(\.dynamicTypeSize) var typeSize
    let title: String
    var subtitle: String? = nil
    /// Height of a decorative picture at the end of the content: if only that is below the fold, no "More below".
    var decorativeTail: CGFloat = 0
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @State private var moreBelow = false
    @State private var keyboardUp = false

    var body: some View {
        // Keyboard up: the buttons scroll with the words too, so the field and its helper lines keep the room.
        let inline = typeSize.isAccessibilitySize || keyboardUp
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(title).font(.largeTitle.weight(.heavy)).foregroundStyle(p.text)
                            .accessibilityAddTraits(.isHeader)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle {
                            Text(subtitle).font(.title3).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        content
                        if inline {
                            VStack(spacing: 12) { actions }.padding(.top, 10)
                        }
                        Color.clear.frame(height: 1).id(StepScreenEnd.id)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 24)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // More to read below the fold: fade it and say so (UX F42).
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.containerSize.height < g.contentSize.height - 12 - decorativeTail
                } action: { _, v in moreBelow = v }
                // Keyboard up: bring the field being typed in (marked with StepScreenField.id) to the top of what's left.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    withAnimation { proxy.scrollTo(StepScreenField.id, anchor: .top) }
                }
                .overlay(alignment: .bottom) {
                    // Never over what is being typed.
                    if moreBelow && !keyboardUp {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [p.background.opacity(0), p.background], startPoint: .top, endPoint: .bottom).frame(height: 28)
                                .allowsHitTesting(false)
                            Button { withAnimation { proxy.scrollTo(StepScreenEnd.id, anchor: .bottom) } } label: {
                                Label("More below", systemImage: "chevron.down")
                                    .font(.footnote.weight(.bold)).foregroundStyle(p.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 32).padding(.bottom, 4)
                            }
                            .buttonStyle(.plain)
                            .background(p.background)
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
            if !inline {
                VStack(spacing: 12) { actions }
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
                    .background(p.background)
            }
        }
        .background(p.background.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }
}

private enum StepScreenEnd { static let id = "step-screen-end" }
/// Give the text-entry block of a StepScreen this id so the keyboard never hides it.
enum StepScreenField { static let id = "step-screen-field" }

/// A plain-words status line with an icon whose shape (not only its colour) carries the meaning.
struct StatusLine: View {
    @Environment(\.palette) var p
    enum Kind { case good, warn, bad, info }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).font(.title3.weight(.bold)).foregroundStyle(color).frame(width: 28)
                .accessibilityHidden(true)
            Text(text).font(.body).foregroundStyle(p.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(spoken): \(text)")
    }

    var icon: String {
        switch kind {
        case .good: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        }
    }
    var color: Color {
        switch kind { case .good: return p.good; case .warn: return p.warn; case .bad: return p.bad; case .info: return p.secondary }
    }
    var spoken: String {
        switch kind { case .good: return AppWords.a11yGood; case .warn: return AppWords.a11yWarn; case .bad: return AppWords.a11yBad; case .info: return AppWords.a11yInfo }
    }
}

/// Connection pill at the top of the main screens.
struct RadioPill: View {
    @Environment(\.palette) var p
    @EnvironmentObject var radio: RadioController
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 12, height: 12).accessibilityHidden(true)
                // Wraps at large text rather than cutting "Connected to your radio (9f2a)" short.
                Text(radio.statusWords).font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(p.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(p.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(radio.statusWords)
        .accessibilityHint("Shows your radio")
    }

    var dot: Color {
        switch radio.status {
        case .ready: return p.good
        case .connecting, .downloading, .reconnecting: return p.warn
        default: return p.bad
        }
    }
}

/// "2 min ago", "just now", "3 h ago".
func ageWords(_ date: Date?, now: Date = Date()) -> String {
    guard let date else { return "not heard yet" }
    let s = max(0, now.timeIntervalSince(date))
    if s < 60 { return "just now" }
    if s < 3600 { return "\(Int(s / 60)) min ago" }
    if s < 86400 { return "\(Int(s / 3600)) h ago" }
    return "\(Int(s / 86400)) days ago"
}

/// Imperial distance in plain words.
func distanceWords(_ meters: Double) -> String {
    let feet = meters * 3.28084
    if feet < 1000 { return "\(Int((feet / 10).rounded() * 10)) ft" }
    let miles = meters / 1609.344
    return String(format: miles < 10 ? "%.1f mi" : "%.0f mi", miles)
}
