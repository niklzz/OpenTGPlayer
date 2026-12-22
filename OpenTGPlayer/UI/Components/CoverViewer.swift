import SwiftUI

// A cover opened to the whole screen (docs/mockups/cover-fullscreen.html): it grows out of its place over the colour of
// its own, and goes back there by a tap or dragged down.

extension View {
    /// A tap opens this cover full screen. `scale`: how much smaller than its room it is drawn (the player on pause).
    /// `shadow`: how dark its shadow is there; the opened cover has none.
    /// The view hides while its cover is away; `onAway` tells a view that draws the cover elsewhere to do the same.
    func opensCover(_ url: String?, corner: CGFloat, scale: CGFloat = 1, shadow: Double = 0.28,
                    onAway: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(OpensCover(url: url, corner: corner, scale: scale, shadow: shadow, onAway: onAway))
    }
}

private struct OpensCover: ViewModifier {
    let url: String?
    let corner: CGFloat
    let scale: CGFloat
    let shadow: Double
    let onAway: (Bool) -> Void
    @State private var place = Place()
    @State private var shown = false
    @State private var away = false

    /// Where the cover is on the screen. Not observed: it changes with every step of a scroll.
    private final class Place { var frame = CGRect.zero }

    func body(content: Content) -> some View {
        content
            .opacity(away ? 0 : 1)
            .background(GeometryReader { geometry -> Color in
                place.frame = geometry.frame(in: .global)
                return Color.clear
            })
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAddTraits(url == nil ? [] : .isButton)
            .accessibilityAction(named: Text("Open Cover")) { open() }
            .fullScreenCover(isPresented: $shown) {
                CoverViewer(url: url, home: { place.frame.insetBy(dx: place.frame.width * (1 - scale) / 2, dy: place.frame.height * (1 - scale) / 2) },
                            corner: corner * scale, shadow: shadow, onAway: { away = $0; onAway($0) }, onClosed: { present(false) })
                    .clearPresentation()
            }
    }

    private func open() { if url != nil { present(true) } }

    /// The page itself comes and goes at once: the cover on it does the moving.
    private func present(_ on: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { shown = on }
    }
}

private extension View {
    /// The page under it stays in sight. Before iOS 16.4 there is no such thing: the cover then moves over a plain page.
    @ViewBuilder
    func clearPresentation() -> some View {
        if #available(iOS 16.4, *) { presentationBackground(.clear) } else { self }
    }
}

private struct CoverViewer: View {
    let url: String?
    let home: () -> CGRect          // the cover's place now, on the screen
    let corner: CGFloat
    let shadow: Double
    let onAway: (Bool) -> Void
    let onClosed: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var drag = CGSize.zero
    @State private var pinch: CGFloat = 1
    @State private var lastPinch = Date.distantPast
    @State private var closing: Task<Void, Never>?

    /// How far down it is dragged, 0...1: the cover gets smaller and the page under it shows through.
    private var pulled: CGFloat { CoverDrag.pulled(drag.height) }

    var body: some View {
        GeometryReader { geometry in
            let screen = geometry.frame(in: .global)
            let side = min(screen.width, screen.height)
            let whole = CGRect(x: (screen.width - side) / 2, y: (screen.height - side) / 2, width: side, height: side)
            let rect = open || reduceMotion ? whole : home().offsetBy(dx: -screen.minX, dy: -screen.minY)
            ZStack {
                PlayerBackground(url: url)
                    .opacity(open ? 1 - pulled : 0)
                ArtworkView(url: url, corner: open ? 14 * min(pulled * 4, 1) : corner, small: false)
                    .frame(width: rect.width, height: rect.height)
                    .shadow(color: .black.opacity(open ? 0 : shadow), radius: 22, y: 13)
                    .scaleEffect(open ? pinch * (1 - 0.35 * pulled) : 1)
                    .position(x: rect.midX, y: rect.midY)
                    .offset(open ? CGSize(width: drag.width, height: drag.height > 0 ? drag.height : drag.height * 0.25) : .zero)
                    .opacity(open || !reduceMotion ? 1 : 0)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { open ? close() : grow() }   // half way back: out again
        .gesture(pull)
        .simultaneousGesture(zoom)
        .accessibilityElement()
        .accessibilityLabel("Close Cover")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("coverViewer")
        .accessibilityAction { close() }
        .accessibilityAction(.escape) { close() }
        .onAppear(perform: grow)
        .onDisappear { onAway(false) }
    }

    private func grow() {
        closing?.cancel()
        closing = nil
        if !reduceMotion { onAway(true) }
        withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(response: 0.42, dampingFraction: 0.88)) { open = true }
    }

    private func close() {
        guard closing == nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(response: 0.4, dampingFraction: 0.9)) {
            open = false
            drag = .zero
            pinch = 1
        }
        closing = Task {
            try? await Task.sleep(nanoseconds: 480_000_000)   // the spring has come to rest
            guard !Task.isCancelled else { return }
            onAway(false)
            onClosed()
        }
    }

    private func settle() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) { drag = .zero; pinch = 1 }
    }

    private var pull: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { if open { drag = $0.translation } }
            .onEnded { value in
                guard open else { return }
                // Fingers leaving after a pinch drag the cover too: that is no wish to close it.
                let pinched = pinch > 1 || Date().timeIntervalSince(lastPinch) < 0.4
                if !pinched, CoverDrag.closes(value.translation.height, thrown: value.predictedEndTranslation.height) { close() } else { settle() }
            }
    }

    private var zoom: some Gesture {
        MagnificationGesture()
            .onChanged { if open { pinch = min(max($0, 1), 4); lastPinch = Date() } }
            .onEnded { _ in if open { lastPinch = Date(); settle() } }
    }
}

/// The drag that closes an open cover, in numbers.
enum CoverDrag {
    static func pulled(_ down: CGFloat) -> CGFloat { min(max(down, 0) / 320, 1) }
    static func closes(_ down: CGFloat, thrown: CGFloat) -> Bool { down > 90 || (down > 20 && thrown > 320) }
}
