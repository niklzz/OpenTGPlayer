import SwiftUI

/// "iPhone Storage" (docs/mockups/auto-cache.html): what music takes on this iPhone, how much of it songs heard to
/// their end may take, and clearing each part.
struct PhoneStorageView: View {
    /// Telegram's files of played songs; tests and previews give a number.
    var loadTemporary: () async -> Int64 = { await TGApi.cacheSize() }

    @EnvironmentObject private var library: LibraryStore
    @AppStorage(AutoSaveLimit.key) private var limitRaw = AutoSaveLimit.standard.rawValue
    @State private var use = PhoneUse()
    @State private var temporary: Int64 = 0
    /// Where the slider's knob is; the limit itself changes once the knob is let go, after the question if there is one.
    @State private var knob = Double(AutoSaveLimit.current.rawValue)
    @State private var dragging = false
    @State private var question: Question?
    @State private var asking: Spot?

    /// Where a question was asked: its dialog points there.
    private enum Spot { case limit, auto, kept, everything }

    /// What a confirmation says and does; made when it is asked, so its text doesn't change while it closes.
    private struct Question {
        let title: String
        let detail: String
        let action: String
        let run: () -> Void
    }

    private var limit: AutoSaveLimit { AutoSaveLimit(rawValue: limitRaw) ?? .standard }
    private var shown: AutoSaveLimit { Self.stop(knob) }
    private static func stop(_ knob: Double) -> AutoSaveLimit { AutoSaveLimit(rawValue: Int(knob.rounded())) ?? .standard }
    private var total: Int64 { use.keptBytes + use.autoBytes + temporary }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    sideBySide(Text(Format.bytes(total)).appFont(28, .bold).foregroundColor(.fg),
                               Text("used by music").appFont(15).foregroundColor(.fg2), apart: false)
                    meter
                    part("Downloaded", .accent, count: use.kept, bytes: use.keptBytes)
                    part("Saved Automatically", .autoSaved, count: use.auto, bytes: use.autoBytes)
                    part("Temporary Files", .fg3, count: 0, bytes: temporary)
                }
                .padding(.vertical, 6)
            }

            Section {
                VStack(spacing: 6) {
                    HStack {
                        Text("Limit")
                        Spacer()
                        Text(name(shown)).fontWeight(.semibold).foregroundColor(.accent)
                            .accessibilityIdentifier("autoSaveLimit")
                    }
                    Slider(value: $knob, in: 0...Double(AutoSaveLimit.allCases.count - 1), step: 1) {
                        Text("Auto-save limit")
                    } onEditingChanged: { editing in
                        dragging = editing
                        if !editing { settle(shown) }
                    }
                    .accessibilityValue(Text(name(shown)))
                    .accessibilityIdentifier("autoSaveSlider")
                    stops
                }
                .padding(.vertical, 4)
                .modifier(dialog(.limit))
            } header: {
                Text("Auto-Save")
            } footer: {
                Text(note)
            }

            Section {
                Button("Clear Saved Automatically", role: .destructive) { askClear(auto: true, kept: false) }
                    .disabled(use.auto == 0)
                    .modifier(dialog(.auto))
                Button("Remove Downloaded", role: .destructive) { askClear(auto: false, kept: true) }
                    .disabled(use.kept == 0)
                    .modifier(dialog(.kept))
                Button("Clear Everything", role: .destructive) { askClear(auto: true, kept: true) }
                    .disabled(total == 0)
                    .modifier(dialog(.everything))
            } header: {
                Text("Clearing")
            } footer: {
                Text("Songs stay in your library and play from Telegram. Playlists, likes and history don't change.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.bg)
        .navigationTitle("iPhone Storage")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(library.$songs) { use = PhoneUse($0) }
        .task { temporary = await loadTemporary() }
        // VoiceOver moves the knob without dragging it.
        .onChange(of: knob) { knob in if !dragging { settle(Self.stop(knob)) } }
        // Cancelled: the knob goes back to the limit that stands.
        .onChange(of: asking) { asking in if asking == nil { knob = Double(AutoSaveLimit.current.rawValue) } }
    }

    private func dialog(_ spot: Spot) -> QuestionDialog {
        QuestionDialog(question: question, asking: Binding(get: { asking == spot }, set: { if !$0, asking == spot { asking = nil } }))
    }

    private struct QuestionDialog: ViewModifier {
        let question: Question?
        @Binding var asking: Bool

        func body(content: Content) -> some View {
            content.confirmationDialog(question?.title ?? "", isPresented: $asking, titleVisibility: .visible, presenting: question) { question in
                Button(question.action, role: .destructive, action: question.run)
            } message: { question in
                Text(question.detail)
            }
        }
    }

    // MARK: Parts

    private var meter: some View {
        GeometryReader { space in
            HStack(spacing: 2) {
                ForEach(Array([(use.keptBytes, Color.accent), (use.autoBytes, .autoSaved), (temporary, .fg3)].enumerated()), id: \.offset) { _, part in
                    if part.0 > 0 {
                        Rectangle().fill(part.1).frame(width: max(space.size.width * Double(part.0) / Double(max(total, 1)) - 2, 2))
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(Color.fill)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private func part(_ title: LocalizedStringKey, _ color: Color, count: Int, bytes: Int64) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            sideBySide(Text(title).appFont(15).foregroundColor(.fg),
                       Text(count > 0 ? "\(Format.songCount(count)) · \(Format.bytes(bytes))" : Format.bytes(bytes))
                           .appFont(14).foregroundColor(.fg2), apart: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// Two texts in a row, or one under the other when large text doesn't fit: a word is never broken.
    private func sideBySide(_ first: some View, _ second: some View, apart: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                first.lineLimit(1)
                if apart { Spacer(minLength: 4) }
                second.lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) { first; second }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The names under the slider's stops: each as wide as the knob, so their middles are where the knob stops.
    private var stops: some View {
        HStack(spacing: 0) {
            ForEach(AutoSaveLimit.allCases, id: \.rawValue) { stop in
                if stop != .off { Spacer(minLength: 0) }
                Text(mark(stop))
                    .appFont(13, stop == shown ? .semibold : .regular)
                    .foregroundColor(stop == shown ? .accent : .fg2)
                    .fixedSize()
                    .frame(width: Self.knobWidth)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }

    private static let knobWidth: CGFloat = { if #available(iOS 26, *) { return 37 } else { return 28 } }()

    private func mark(_ limit: AutoSaveLimit) -> String {
        switch limit {
        case .off: return String(localized: "Off")
        case .unlimited: return "∞"
        default: return "\(limit.bytes / 1_000_000_000)"
        }
    }

    private func name(_ limit: AutoSaveLimit) -> String {
        switch limit {
        case .off: return String(localized: "Off")
        case .unlimited: return String(localized: "Unlimited")
        default: return Format.bytes(limit.bytes)
        }
    }

    private var note: LocalizedStringKey {
        switch limit {
        case .off: return "Songs you listen to aren't saved on this iPhone. Only what you download stays."
        case .unlimited: return "Songs you hear to the end stay on this iPhone. Those you haven't heard for the longest go only when less than 1 GB is free. Downloads don't count."
        default: return "Songs you hear to the end stay on this iPhone. When the limit is reached, those you haven't heard for the longest go. Downloads don't count."
        }
    }

    // MARK: Changes

    /// The knob was let go at `stop`: asks first when songs would go.
    private func settle(_ stop: AutoSaveLimit) {
        guard stop != .current, asking == nil else { return }
        let excess = library.autoSavedExcess(limit: stop)
        guard !excess.isEmpty else { return set(stop) }
        let going = "\(Format.songCount(excess.count)), \(Format.bytes(excess.reduce(0) { $0 + $1.size }))"
        ask(.limit, stop == .off
            ? Question(title: String(localized: "Turn auto-save off?"),
                       detail: String(localized: "To be removed: \(going). Downloads stay."),
                       action: String(localized: "Turn Off and Remove")) { set(stop) }
            : Question(title: String(localized: "Lower the limit to \(name(stop))?"),
                       detail: String(localized: "To be removed, not heard for the longest: \(going)."),
                       action: String(localized: "Lower and Remove")) { set(stop) })
    }

    private func set(_ stop: AutoSaveLimit) {
        limitRaw = stop.rawValue
        knob = Double(stop.rawValue)
        Log.info("autosave", "limit \(stop)")
        library.trimAutoSaved()
    }

    private func askClear(auto: Bool, kept: Bool) {
        let clear = {
            library.clearPhone(auto: auto, kept: kept)
            guard auto && kept else { return }
            Task {
                await TGApi.clearCache(keeping: PlayerController.shared.streamingPath)
                temporary = await loadTemporary()
            }
        }
        if auto && kept {
            let songs = Format.songCount(use.auto + use.kept), size = Format.bytes(total)
            ask(.everything, Question(title: String(localized: "Clear everything?"),
                                      detail: String(localized: "\(songs) and temporary files, \(size). Nothing will play without a connection until it's downloaded again."),
                                      action: String(localized: "Clear Everything"), run: clear))
        } else if auto {
            let going = "\(Format.songCount(use.auto)), \(Format.bytes(use.autoBytes))"
            ask(.auto, Question(title: String(localized: "Clear what was saved automatically?"),
                                detail: String(localized: "To be removed: \(going). Downloads stay."),
                                action: String(localized: "Clear Saved Automatically"), run: clear))
        } else {
            let going = "\(Format.songCount(use.kept)), \(Format.bytes(use.keptBytes))"
            ask(.kept, Question(title: String(localized: "Remove downloaded songs?"),
                                detail: String(localized: "To be removed: \(going). What was saved automatically stays."),
                                action: String(localized: "Remove Downloaded"), run: clear))
        }
    }

    private func ask(_ spot: Spot, _ question: Question) {
        self.question = question
        asking = spot
    }
}
