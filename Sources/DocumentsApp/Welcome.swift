//  Welcome.swift
//  The welcome screen: a stack of cards floating on the desktop, with no
//  window around them.
//
//  The first time the app is opened it is three cards: Welcome, How it works,
//  and a last card that opens the shelf or the Claude connection. The dots,
//  the cards peeking out at the sides and the arrow keys move through them.
//  After that first time it shows the Welcome card for a moment each time the
//  app opens, and hands over to the shelf on its own.
//
//  Modelled on the welcome screen of Shortlisted, drawn smaller to suit the
//  shelf's own window.

import AppKit
import SwiftUI

/// The three cards, in order, and their words.
enum WelcomePage: Int, CaseIterable, Identifiable {
    case welcome, features, ready
    var id: Int { rawValue }

    struct Feature: Hashable {
        let title: String
        let detail: String
        let symbol: String
    }

    static let appName = "Documents"
    /// The one line that says what the app is; the landing page leads with
    /// the same words.
    static let tagline = "Your Claude documents, in their own app."
    static let taglineDetail = "Every document Claude makes for you, kept on one shelf and sorted by project."
    static let copyright = "© 2026 Davor Anic"

    static let featuresTitle = "How it works"
    static let featureList: [Feature] = [
        Feature(title: "Saved as they are made",
                detail: "When Claude publishes a document for you, its link lands on the shelf under its real title.",
                symbol: "tray.and.arrow.down"),
        Feature(title: "Sorted by project",
                detail: "Documents file themselves by project and by type. Old ones move to each project’s own archive.",
                symbol: "square.grid.2x2"),
        Feature(title: "Open beside your work",
                detail: "A document opens in its own window, and the shelf steps aside into the corner.",
                symbol: "macwindow.on.rectangle"),
    ]

    static let readyTitle = "Let’s start"
    static let readyDetail = "Open the shelf to see what is already on it. To have new documents arrive on their own, connect Claude."
    /// The same card on an empty shelf, where the shelf itself is the place to connect.
    static let readyDetailEmpty = "Connect Claude, and every document it makes for you arrives on the shelf on its own."
    static let readySymbol = "sparkles"
    static let connectTitle = "Connect Claude…"
    static let openTitle = "Open Documents"
}

struct WelcomeView: View {
    @ObservedObject var model: ShelfModel
    /// All three cards, or only the Welcome card for a moment.
    let firstTime: Bool
    /// Drawn in place, for a picture.
    var still = false
    /// Hands over to the shelf; `settings` shows the apps to connect as well.
    let done: (_ settings: Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var page: Int

    init(model: ShelfModel, firstTime: Bool, startPage: Int = 0, still: Bool = false,
         done: @escaping (_ settings: Bool) -> Void) {
        self.model = model
        self.firstTime = firstTime
        self.still = still
        self.done = done
        _page = State(initialValue: firstTime ? min(max(startPage, 0), WelcomePage.allCases.count - 1) : 0)
    }

    /// How long the Welcome card stays up when the app is opened again.
    static let duration: Duration = .seconds(2)
    /// The stack's size, and the clear space around it for the cards' shadows.
    static let size = CGSize(width: 680, height: 466)
    static let margin: CGFloat = 50
    static let canvas = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)

    /// "Version 0.1.0", from the app bundle. A build run without one has none.
    static func versionText() -> String {
        guard let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              !short.isEmpty else { return "Development build" }
        return "Version \(short)"
    }

    private var pages: [WelcomePage] { firstTime ? WelcomePage.allCases : [.welcome] }

    var body: some View {
        ZStack {
            ForEach(Array(pages.enumerated()), id: \.element) { index, card in
                let slot = CardSlot(distance: index - page)
                CardBackground(slot: slot)
                    .frame(width: slot.size.width, height: slot.size.height)
                    .overlay {
                        // Only the front card shows its content; the others are the stack behind.
                        if slot.distance == 0 {
                            cardBody(card, part: .page)
                                .transition(.opacity)
                        }
                    }
                    .offset(x: slot.offset)
                    .zIndex(Double(-abs(slot.distance)))
                    .contentShape(.rect(cornerRadius: slot.radius))
                    // A card peeking out at the side comes to the front when clicked. When
                    // the app is only saying hello, a click anywhere carries on to the shelf.
                    .onTapGesture {
                        if !firstTime { done(false) } else if slot.distance != 0 { go(to: index) }
                    }
                    .accessibilityHidden(slot.distance != 0)
            }
        }
        .overlay {
            // The dots, Next and the version stay put while the cards change under them.
            cardBody(pages[page], part: .footer)
                .frame(width: CardSlot(distance: 0).size.width, height: CardSlot(distance: 0).size.height)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .scaleEffect(appeared || reduceMotion || still ? 1 : 0.97)
        .opacity(appeared || still ? 1 : 0)
        .padding(Self.margin)
        .background {
            // The arrow keys move through the cards; Escape carries on to the shelf.
            Group {
                Button("Previous card") { go(to: page - 1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next card") { go(to: page + 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Skip") { done(false) }.keyboardShortcut(.cancelAction)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .environment(\.welcomeStill, still)
        .accessibilityElement(children: .contain)
        .onAppear {
            withAnimation(.smooth(duration: 0.5)) { appeared = true }
        }
        .task {
            // The first time, the cards move on only when asked; nothing is timed.
            guard !firstTime, !still else { return }
            try? await Task.sleep(for: Self.duration)
            done(false)
        }
    }

    // MARK: - The front card

    /// Which part of the front card to draw: the page, which changes with the
    /// card, or the footer, which stays. Each is laid out with the other
    /// hidden, so the two line up.
    enum CardPart { case page, footer }

    private func cardBody(_ card: WelcomePage, part: CardPart) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch card {
                case .welcome: WelcomeCard(icon: icon)
                case .features: FeaturesCard()
                case .ready: ReadyCard(empty: model.links.isEmpty)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .opacity(part == .page ? 1 : 0)
            .allowsHitTesting(part == .page)
            .accessibilityHidden(part != .page)

            Group {
                footer
                    .frame(height: 60)
                HStack(spacing: 6) {
                    Text(Self.versionText())
                        .monospacedDigit()
                    Text("·").accessibilityHidden(true)
                    Text(WelcomePage.copyright)
                }
                .font(.system(size: 11))
                .foregroundStyle(Skin.muted(scheme))
            }
            .opacity(part == .footer ? 1 : 0)
            .allowsHitTesting(part == .footer)
            .accessibilityHidden(part != .footer)
        }
        .padding(.top, 44)
        .padding(.leading, 56)
        .padding(.trailing, 44)
        .padding(.bottom, 24)
    }

    /// The dots and the round Next button; on the last card, its two ways in.
    @ViewBuilder
    private var footer: some View {
        if firstTime {
            HStack(spacing: 10) {
                PageDots(count: pages.count, current: page) { go(to: $0) }
                Spacer()
                if page == pages.count - 1, model.links.isEmpty {
                    // An empty shelf is itself the screen to connect from, so
                    // opening it and connecting would be one button twice.
                    Button { done(true) } label: {
                        Label(WelcomePage.connectTitle, systemImage: "link")
                    }
                    .buttonStyle(WelcomeButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                } else if page == pages.count - 1 {
                    Button { done(true) } label: {
                        Label(WelcomePage.connectTitle, systemImage: "link")
                    }
                    .buttonStyle(WelcomeButtonStyle(prominent: false))
                    Button { done(false) } label: {
                        Label(WelcomePage.openTitle, systemImage: "books.vertical")
                    }
                    .buttonStyle(WelcomeButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                } else {
                    NextButton { go(to: page + 1) }
                }
            }
        } else {
            Color.clear
        }
    }

    /// The app's own icon: the one its repo gives, which follows Light and
    /// Dark, or else the one the Dock shows.
    private var icon: NSImage {
        if case .picture(let picture) = model.emblem(of: BoardHero.home, dark: scheme == .dark) { return picture }
        return NSApp.applicationIconImage
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index), index != page else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0.18)) {
            page = index
        }
    }
}

// MARK: - The cards' content

/// The first card: the app icon, a "Welcome to" eyebrow, the app's name and
/// the line on what it does.
private struct WelcomeCard: View {
    let icon: NSImage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 104, height: 104)
                // The icon's picture leaves clear space at each side; pull it
                // back so its edge lines up with the words.
                .padding(.leading, -10)
                .modifier(PuzzlePiece(step: 0))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("WELCOME TO")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Skin.muted(scheme))
                    .cascade(1)
                Text(WelcomePage.appName)
                    .font(.system(size: 46, weight: .bold))
                    .kerning(-1.4)
                    .foregroundStyle(Skin.text(scheme))
                    .cascade(2)
                Text(WelcomePage.tagline)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Skin.text(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .cascade(3)
                Text(WelcomePage.taglineDetail)
                    .font(.system(size: 15))
                    .lineSpacing(3)
                    .foregroundStyle(Skin.muted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .cascade(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The middle card: "How it works" and the three things the shelf does.
private struct FeaturesCard: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(WelcomePage.featuresTitle)
                .font(.system(size: 34, weight: .bold))
                .kerning(-1)
                .foregroundStyle(Skin.text(scheme))
                .cascade(0)
            VStack(alignment: .leading, spacing: 22) {
                ForEach(Array(WelcomePage.featureList.enumerated()), id: \.offset) { index, feature in
                    HStack(alignment: .center, spacing: 18) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(Skin.accent(scheme))
                            .modifier(PuzzlePiece(step: index * 3))
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(feature.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(Skin.text(scheme))
                            Text(feature.detail)
                                .font(.system(size: 13))
                                .foregroundStyle(Skin.muted(scheme))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .cascade(index + 1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The last card: a symbol and what to do next. Its two ways in are the
/// footer's buttons.
private struct ReadyCard: View {
    var empty = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Image(systemName: WelcomePage.readySymbol)
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(Skin.accent(scheme))
                .modifier(PuzzlePiece(step: 0))
                .frame(height: 62, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(WelcomePage.readyTitle)
                    .font(.system(size: 34, weight: .bold))
                    .kerning(-1)
                    .foregroundStyle(Skin.text(scheme))
                    .cascade(2)
                Text(empty ? WelcomePage.readyDetailEmpty : WelcomePage.readyDetail)
                    .font(.system(size: 15))
                    .lineSpacing(2)
                    .foregroundStyle(Skin.muted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .cascade(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Pieces

/// Which card is in front: the current one is a wide capsule, the others dots.
private struct PageDots: View {
    let count: Int
    let current: Int
    let select: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { index in
                let on = index == current
                Button { select(index) } label: {
                    Capsule()
                        .fill(Color.primary.opacity(on ? 0.5 : 0.22))
                        .frame(width: on ? 32 : 12, height: 12)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help("Card \(index + 1) of \(count)")
                .accessibilityLabel("Card \(index + 1) of \(count)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.2), value: current)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cards")
    }
}

/// The round button with a chevron, to the next card.
private struct NextButton: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Skin.accent(scheme).opacity(hovering ? 0.85 : 1), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .onHover { hovering = $0 }
        .help("Next")
        .accessibilityLabel("Next")
    }
}

/// The last card's two buttons: capsules, the main one filled whether or not
/// the window is the key one.
private struct WelcomeButtonStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(WelcomeButtonLabel())
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(Skin.text(scheme)))
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background {
                Capsule().fill(prominent ? AnyShapeStyle(Skin.accent(scheme)) : AnyShapeStyle(Skin.sunk(scheme)))
            }
            .opacity(configuration.isPressed ? 0.75 : hovering ? 0.9 : 1)
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }
}

private struct WelcomeButtonLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 13, weight: .semibold))
            configuration.title.font(.system(size: 14, weight: .semibold))
        }
    }
}

/// Where a card sits in the stack, by how far it is from the front one.
private struct CardSlot: Equatable {
    let distance: Int

    var size: CGSize {
        switch abs(distance) {
        case 0: CGSize(width: 600, height: 466)
        case 1: CGSize(width: 540, height: 420)
        default: CGSize(width: 496, height: 372)
        }
    }

    var offset: CGFloat {
        let step: CGFloat = switch abs(distance) {
        case 0: 0
        case 1: 52
        default: 89
        }
        return distance < 0 ? -step : step
    }

    var radius: CGFloat {
        switch abs(distance) {
        case 0: 20
        case 1: 15
        default: 13
        }
    }
}

/// A card's surface: the front one white, the ones behind the page's grey.
/// In Dark Mode each card further back is darker, so the stack reads as depth.
private struct CardBackground: View {
    let slot: CardSlot
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: slot.radius, style: .continuous)
        let dark = scheme == .dark
        Group {
            if slot.distance == 0 {
                shape.fill(Skin.surface(scheme))
                    .overlay(shape.strokeBorder(Skin.border(scheme)))
                    .shadow(color: .black.opacity(0.12), radius: 24, y: 16)
            } else if abs(slot.distance) == 1 {
                shape.fill(dark ? Color(white: 0.15) : Skin.page(scheme))
                    .overlay(shape.strokeBorder(Skin.border(scheme)))
                    .shadow(color: .black.opacity(0.1), radius: 18, y: 12)
            } else {
                shape.fill(dark ? Color(white: 0.10) : Skin.sunk(scheme))
                    .overlay(shape.strokeBorder(Skin.border(scheme)))
            }
        }
    }
}

// MARK: - Coming in

private struct WelcomeStillKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set when the welcome is drawn for a picture: nothing waits to move in.
    var welcomeStill: Bool {
        get { self[WelcomeStillKey.self] }
        set { self[WelcomeStillKey.self] = newValue }
    }
}

/// The icon or a symbol on a card: it pops in small and snaps to size. Fade
/// only with Reduce Motion.
private struct PuzzlePiece: ViewModifier {
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.welcomeStill) private var still
    @State private var placed = false

    func body(content: Content) -> some View {
        content
            .opacity(placed || still ? 1 : 0)
            .scaleEffect(placed || reduceMotion || still ? 1 : 0.82)
            .offset(y: placed || reduceMotion || still ? 0 : -6)
            .onAppear {
                let animation: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.35)
                withAnimation(animation.delay(reduceMotion ? 0.08 : 0.12 + Double(step) * 0.045)) { placed = true }
            }
    }
}

private extension View {
    /// Brings an item on the front card in after the ones above it: each
    /// rises a little and fades in. Fade only with Reduce Motion.
    func cascade(_ step: Int) -> some View { modifier(Cascade(step: step)) }
}

private struct Cascade: ViewModifier {
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.welcomeStill) private var still
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || still ? 1 : 0)
            .offset(y: shown || reduceMotion || still ? 0 : 14)
            .onAppear {
                let animation: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.15)
                withAnimation(animation.delay(0.08 + Double(step) * 0.07)) { shown = true }
            }
    }
}

// MARK: - The window

/// A window with no frame that can still take the keyboard, so the arrow keys
/// and Return work on the cards.
private final class WelcomeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Puts the welcome cards on screen, straight on the desktop, and takes them
/// away again.
@MainActor
final class WelcomeController {
    private var window: NSWindow?
    static let seenKey = "welcomed"

    /// Whether the three cards have been gone through on this Mac.
    static var seen: Bool {
        get { UserDefaults.standard.bool(forKey: seenKey) }
        set { UserDefaults.standard.set(newValue, forKey: seenKey) }
    }

    var isUp: Bool { window != nil }

    /// Shows the cards. `finished` runs once they have handed over; its
    /// argument says whether Settings was asked for.
    func show(model: ShelfModel, firstTime: Bool, finished: @escaping (_ settings: Bool) -> Void) {
        guard window == nil else { return }
        let frame = NSRect(origin: .zero, size: WelcomeView.canvas)
        let window = WelcomeWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.animationBehavior = .none
        var handed = false
        let view = WelcomeView(model: model, firstTime: firstTime) { [weak self] settings in
            guard !handed else { return }
            handed = true
            if firstTime { Self.seen = true }
            self?.close()
            finished(settings)
        }
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(WelcomeView.canvas)
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func close() {
        guard let window else { return }
        self.window = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            window.animator().alphaValue = 0
        } completionHandler: {
            window.orderOut(nil)
        }
    }
}
