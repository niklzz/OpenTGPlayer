import SwiftUI

// The app's movements (docs/mockups/motion.html). With Reduce Motion on, all of them turn into plain fades.

// MARK: A page grows out of its cover

/// A link whose page grows out of the cover tapped and shrinks back into it: iOS 18's zoom, with its own swipe back.
/// Earlier iOS pushes the page as usual. The label marks its cover with `.zoomSource(corner:)`.
struct ZoomLink<Destination: View, Label: View>: View {
    private let zooms: Bool
    private let destination: () -> Destination
    private let label: Label
    @Namespace private var namespace

    /// `zooms` off: the usual push (artists' round photos).
    init(zooms: Bool = true, @ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: () -> Label) {
        self.zooms = zooms
        self.destination = destination
        self.label = label()
    }

    var body: some View {
        NavigationLink { destination().zoomPage(from: zooms ? namespace : nil) } label: {
            label.environment(\.zoomNamespace, zooms ? namespace : nil)
        }
    }
}

private struct ZoomNamespaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
private struct ZoomedPageKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Where the covers below belong: set by ZoomLink, and by MainView for the mini player.
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }

    /// The page came by zoom: iOS itself closes it under the finger.
    var zoomedPage: Bool {
        get { self[ZoomedPageKey.self] }
        set { self[ZoomedPageKey.self] = newValue }
    }
}

private struct ZoomSource: ViewModifier {
    let corner: CGFloat
    @Environment(\.zoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace {
            content.matchedTransitionSource(id: "zoom", in: namespace) {
                $0.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct ZoomPage: ViewModifier {
    let namespace: Namespace.ID?
    let hasBar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace, !reduceMotion {
            content
                .modifier(BarRoom(on: hasBar))
                .environment(\.zoomedPage, true)
                .navigationTransition(.zoom(sourceID: "zoom", in: namespace))
        } else {
            content
        }
    }
}

/// The tabs' first pages have no navigation bar, and a zoom gives the next page the bar's room only once it has
/// settled: the page jumped down. Until the bar is there, the page keeps that room itself.
@available(iOS 18.0, *)
private struct BarRoom: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content.safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: !on ? 0 : max(0, TabStacks.barBottom - geometry.safeAreaInsets.top))
            }
        }
    }
}

extension View {
    func zoomSource(corner: CGFloat) -> some View { modifier(ZoomSource(corner: corner)) }
    /// `hasBar`: a page of a tab, under a navigation bar; the player has none.
    func zoomPage(from namespace: Namespace.ID?, hasBar: Bool = true) -> some View { modifier(ZoomPage(namespace: namespace, hasBar: hasBar)) }
}

/// iOS closes a zoomed page by a swipe right as well as down. In the player sideways belongs to the cover, the
/// scrubber and the volume: this recognizer takes sideways moves first and does nothing, so only down closes.
@available(iOS 18.0, *)
private struct SidewaysGuard: UIGestureRecognizerRepresentable {
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.x) > abs(speed.y)
        }

        /// The transition's own pans sit on the page's view or around it (the player's controls sit inside) and are told
        /// to wait for this one before the touch counts. Answering `shouldBeRequiredToFailBy` instead isn't enough:
        /// iOS doesn't always ask it for the pan from the screen's edge.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            for pan in pagePans(around: recognizer) where !waiting.contains(pan) {
                pan.require(toFail: recognizer)
                waiting.add(pan)
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !pagePans(around: recognizer).contains(other)
        }

        private let waiting = NSHashTable<UIGestureRecognizer>.weakObjects()

        private func pagePans(around recognizer: UIGestureRecognizer) -> [UIGestureRecognizer] {
            sequence(first: recognizer.view) { $0?.superview }.compactMap { $0 }.filter { !($0 is UIScrollView) }
                .flatMap { $0.gestureRecognizers ?? [] }.filter { $0 is UIPanGestureRecognizer && $0 !== recognizer }
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        return pan
    }
}

extension View {
    /// On a zoomed page: sideways moves stay with the page's own controls.
    @ViewBuilder
    func keepsSidewaysMoves(_ on: Bool) -> some View {
        if #available(iOS 18.0, *), on { gesture(SidewaysGuard()) } else { self }
    }
}

// MARK: The player's cover

/// The covers as they went by, side by side on a strip: each song takes the place after or before the last one.
struct CoverDeck: Equatable {
    struct Slot: Identifiable, Equatable {
        struct ID: Hashable { let entry: Int; let place: Int }
        let id: ID
        let url: String?
    }

    /// The song showing: its entry, where that is in the queue, and its cover. In one value, since `onChange` hands
    /// over the new value but its closure still sees the view's old ones.
    struct Spot: Equatable { let entry: Int; let index: Int; let count: Int; var url: String? }

    private(set) var slots: [Slot]
    private(set) var spot: Spot
    var place: Int { slots.last?.id.place ?? 0 }

    init(_ spot: Spot) {
        self.spot = spot
        slots = [Slot(id: .init(entry: spot.entry, place: 0), url: spot.url)]
    }

    /// The song before in the same queue comes from the left, any other from the right.
    mutating func show(_ new: Spot) {
        defer { spot = new }
        guard new.entry != spot.entry else {   // the same song: a better cover may have come
            slots[slots.count - 1] = Slot(id: slots[slots.count - 1].id, url: new.url)
            return
        }
        let wrapped = new.count > 2 && new.index == 0 && spot.index == spot.count - 1   // the queue starts over
        let back = new.count == spot.count && new.index < spot.index && !wrapped
        let place = place + (back ? -1 : 1)
        slots.removeAll { $0.id.place == place }
        slots.append(Slot(id: .init(entry: new.entry, place: place), url: new.url))
        slots = Array(slots.suffix(3))   // quick taps: the covers still on their way out
    }
}

/// The big cover. On a new song the old one leaves and the new one comes from the side it was swiped from;
/// `slides` off (beside the lyrics, Reduce Motion): one fades into the other.
struct SongCover: View {
    let spot: CoverDeck.Spot
    let corner: CGFloat
    let slides: Bool
    @State private var deck: CoverDeck
    @State private var position = 0.0

    init(spot: CoverDeck.Spot, corner: CGFloat, slides: Bool) {
        self.spot = spot
        self.corner = corner
        self.slides = slides
        _deck = State(initialValue: CoverDeck(spot))
    }

    var body: some View {
        CoverStrip(position: position, deck: deck, corner: corner, slides: slides)
            .onChange(of: spot) { new in
                deck.show(new)
                withAnimation(slides ? .spring(response: 0.42, dampingFraction: 0.88) : .easeOut(duration: 0.25)) {
                    position = Double(deck.place)
                }
            }
    }
}

/// Animatable itself, so a cover just added starts from its place on the strip rather than from the middle.
private struct CoverStrip: View, Animatable {
    var position: Double
    let deck: CoverDeck
    let corner: CGFloat
    let slides: Bool

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        ZStack {
            ForEach(deck.slots) { slot in
                let away = Double(slot.id.place) - position
                ArtworkView(url: slot.url, corner: corner, small: false)
                    .scaleEffect(slides ? 1 - 0.1 * min(abs(away), 1) : 1)
                    .offset(x: slides ? away * UIScreen.main.bounds.width : 0)
                    .opacity(abs(away) >= 1 ? 0 : slides ? 1 : 1 - abs(away))
            }
        }
    }
}

// MARK: Text of a new song

private struct Dissolve: ViewModifier {
    let away: CGFloat   // 0 in place, 1 gone
    let offset: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: away * offset).blur(radius: away * 3).opacity(1 - away)
    }
}

private struct DissolvesOnChange<ID: Hashable>: ViewModifier {
    let id: ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // Old and new lie over each other while they pass, or the row would hold both side by side.
        ZStack(alignment: .topLeading) {
            content.id(id).transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .modifier(active: Dissolve(away: 1, offset: 8), identity: Dissolve(away: 0, offset: 8)),
                removal: .modifier(active: Dissolve(away: 1, offset: -5), identity: Dissolve(away: 0, offset: -5))))
        }
        .animation(.easeOut(duration: 0.3), value: id)
    }
}

extension View {
    /// The song's names blur into the next song's.
    func dissolves<ID: Hashable>(on id: ID) -> some View { modifier(DissolvesOnChange(id: id)) }
}

// MARK: ♥

/// The heart fills, swells, holds and settles. Counted in taps, so a like that arrives by itself (a sync, another
/// song) doesn't jump.
struct LikeSwell: ViewModifier, Animatable {
    var beat: Double

    var animatableData: Double {
        get { beat }
        set { beat = newValue }
    }

    func body(content: Content) -> some View { content.scaleEffect(Self.scale(beat - beat.rounded(.down))) }

    /// The size at `t` (0...1) of a beat; whole numbers are rest.
    static func scale(_ t: Double) -> CGFloat {
        func eased(_ from: Double, _ to: Double) -> Double {   // smoothstep
            let x = min(max((t - from) / (to - from), 0), 1)
            return x * x * (3 - 2 * x)
        }
        return 1 - 0.1 * eased(0, 0.08) + 0.55 * eased(0.08, 0.4) - 0.45 * eased(0.62, 1)
    }
}

extension View {
    func likeSwell(_ beats: Int) -> some View {
        modifier(LikeSwell(beat: Double(beats))).animation(.linear(duration: 0.56), value: beats)
    }
}

enum LikeFeedback {
    /// Call on a tap, before the like changes. Taking a like off stays quiet.
    @MainActor static func tap(_ beats: inout Int, liked: Bool) {
        guard !liked else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !UIAccessibility.isReduceMotionEnabled { beats += 1 }
    }
}

// MARK: Play and pause

/// ▶ turning into ⏸ (iOS 17's symbol replacement; a fade before it).
struct PlayPauseIcon: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let icon = Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        Group {
            if #available(iOS 17.0, *), !reduceMotion {
                icon.contentTransition(.symbolEffect(.replace))
            } else {
                icon.contentTransition(.opacity)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isPlaying)
    }
}

/// A short flash under the finger.
struct HaloButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.2 : 0))
                    .scaleEffect(reduceMotion || configuration.isPressed ? 1 : 1.15)
                    .animation(.easeOut(duration: configuration.isPressed ? 0.08 : 0.32), value: configuration.isPressed)
            )
            .contentShape(Circle())
    }
}

// MARK: The song playing in a list

/// Bars moving over the cover of the song that plays; on pause they sink and stand still.
struct PlayingBars: View {
    var corner: CGFloat = 6
    @EnvironmentObject private var player: PlayerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Bars(playing: player.isPlaying, moves: !reduceMotion)
            .background(Color.black.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Core Animation runs these outside the app's process: an hour of music costs the app no frames and no heat.
    private struct Bars: UIViewRepresentable {
        let playing: Bool
        let moves: Bool

        func makeUIView(context: Context) -> BarsView { BarsView() }
        func updateUIView(_ view: BarsView, context: Context) { view.set(playing: playing, moves: moves) }
    }
}

final class BarsView: UIView {
    private let bars = (0..<3).map { _ in CALayer() }
    private var shown: (playing: Bool, moves: Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for bar in bars {
            bar.backgroundColor = UIColor.white.cgColor
            bar.cornerRadius = 1.5
            bar.bounds = CGRect(x: 0, y: 0, width: 3, height: 20)
            layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (n, bar) in bars.enumerated() {
            bar.position = CGPoint(x: bounds.midX + CGFloat(n - 1) * 6, y: bounds.midY)
        }
    }

    func set(playing: Bool, moves: Bool) {
        guard shown?.playing != playing || shown?.moves != moves else { return }
        let first = shown == nil
        shown = (playing, moves)
        for (n, bar) in bars.enumerated() {
            let height = playing ? 0.6 : 0.25   // at rest; what a still picture shows too
            let from = bar.presentation()?.value(forKeyPath: "transform.scale.y") ?? 1.0
            bar.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.setValue(height, forKeyPath: "transform.scale.y")
            CATransaction.commit()
            if playing && moves {
                let move = CAKeyframeAnimation(keyPath: "transform.scale.y")
                move.values = [0.25, 0.8, 0.45, 1]
                move.duration = [0.9, 0.62, 0.76][n]
                move.autoreverses = true
                move.repeatCount = .infinity
                move.isRemovedOnCompletion = false   // else it's gone when the app comes back to the screen
                bar.add(move, forKey: "move")
            } else if !first && moves {
                let sink = CABasicAnimation(keyPath: "transform.scale.y")
                sink.fromValue = from
                sink.duration = 0.25
                bar.add(sink, forKey: "sink")
            }
        }
    }
}
