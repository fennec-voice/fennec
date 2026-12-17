import AVFoundation
import Combine
import FennecKit
import SwiftUI

/// Dictations (spec › Dictations): everything said, as the band's figures over one table grouped by day, shown 200 at a
/// time; one dictation is edited in a sheet. Keys that change training data need ⌘ and never fire while a text field
/// has the focus, except the editor's own Save ⌘↩ and Cancel Esc.
struct DictationsView: View {
    @ObservedObject var dictation: Dictation
    @Binding var filter: DictationFilter
    @Binding var selection: Set<String>
    /// The dictation open in the sheet.
    @State private var open: String?
    @State private var search = ""
    /// The dictations the filter and search match, newest first, worked out when any of them, the history or the day
    /// changes; the first `shown` are the rows, under their days' headings.
    @State private var matches: [Recording] = []
    @State private var shown = Self.batch
    @State private var rows: [Recording] = []
    @State private var days: [Day] = []
    @State private var figures = DictationFigures()
    @State var deleting: Set<String>?
    @State private var error: String?
    @State private var playing: AVAudioPlayer?
    /// When the day headings were worked out.
    @State private var today = Date()
    @FocusState private var searching: Bool
    /// Rows load this many at a time, by themselves up to `automatic`, then with Load more.
    static let batch = 200, automatic = 600
    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    /// The selection holds only rows shown (`refresh` prunes it), never one the filter or search hides.
    private var selected: [Recording] { rows.filter { selection.contains($0.id) } }
    private var total: Int { matches.count }
    private var toCheck: Int { dictation.history.count { $0.toCheck != nil } }
    private var leftOut: Int { dictation.history.count { $0.use == .leftOut } }
    private var languages: Bool { figures.languages.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, Spacing.xl).padding(.top, Spacing.l).padding(.bottom, Spacing.m)
            if figures.count > 0 { DictationsBand(figures: figures).padding(.horizontal, Spacing.xl).padding(.bottom, Spacing.m) }
            if rows.isEmpty { empty } else { columns; table }
            Divider()
            footer.padding(.horizontal, Spacing.xl).frame(minHeight: 40)
        }
        .background { shortcuts }
        // The publisher sends the new history before `dictation.history` has it.
        .onReceive(dictation.$history) { history in figures = DictationFigures(history); refresh(history) }
        .onChange(of: filter) { _, _ in selection = []; shown = Self.batch; refresh() }
        // Typing waits a moment before the whole history is searched.
        .task(id: search) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { shown = Self.batch; refresh() }
        }
        // Today and Yesterday move at midnight and with the time zone.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))) { _ in
            today = Date(); refresh()
        }
        .onChange(of: selection) { _, _ in stop() }
        .onChange(of: open) { _, _ in stop() }
        .onReceive(tick) { _ in if playing?.isPlaying == false { playing = nil } }
        .sheet(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) {
            if let take = dictation.history.first(where: { $0.id == open }) {
                DictationSheet(take: take, dictation: dictation, left: toCheck, position: position(take.id), step: step,
                               answered: { next(after: take) }, later: { next(after: take, answered: false) }, close: { open = nil }, failed: { error = $0 })
                    .id(take.id)
            }
        }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            DeleteSheet(count: deleting?.count ?? 0, delete: deleteConfirmed, cancel: { deleting = nil })
        }
        .errorAlert($error)
    }

    // MARK: Header, table, footer

    private var header: some View {
        HStack(spacing: Spacing.m) {
            Text("Dictations").font(.windowTitle).accessibilityAddTraits(.isHeader)
            Spacer()
            Picker("Show", selection: $filter) {
                Text("All").tag(DictationFilter.all)
                Text(toCheck == 0 ? "To check" : "To check \(toCheck)").tag(DictationFilter.check)
                Text("Left out").tag(DictationFilter.leftOut)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            TextField("Search dictations", text: $search).textFieldStyle(.roundedBorder).frame(width: 200).focused($searching)
                .onExitCommand { search = ""; searching = false }
        }
    }
    /// A day's heading and its dictations, newest first.
    private struct Day: Identifiable { let id: String; var takes: [Recording] }
    /// The columns' headings, over the rows.
    private var columns: some View {
        DictationColumns(languages: languages, time: Text("Time"), app: Text("App"), language: Text("Language"), text: Text("Text"), accuracy: Text("Accuracy")) { Color.clear.frame(height: 1) }
            .font(.meta).foregroundStyle(Palette.secondaryLabel).padding(.horizontal, Spacing.xl).padding(.bottom, Spacing.xs).accessibilityHidden(true)
    }
    /// The rows under each day's heading, then, past what loads by itself, how many are shown and Load more.
    private var table: some View {
        List(selection: $selection) {
            ForEach(days) { day in
                Text(day.id).font(.meta.weight(.semibold)).foregroundStyle(Palette.secondaryLabel).accessibilityAddTraits(.isHeader)
                ForEach(day.takes) { take in
                    DictationRow(take: take, languages: languages) { setUse([take.id], $0) }.tag(take.id)
                }
            }
            if rows.count < Self.automatic, rows.count < total {
                // Reaching the end shows the next batch, also when matches arrive under a last row already in view.
                Color.clear.frame(height: 1).listRowSeparator(.hidden).accessibilityHidden(true).id(rows.count).onAppear(perform: more)
            } else if rows.count < total {
                HStack(spacing: Spacing.m) {
                    Text("\(rows.count.formatted()) of \(total.formatted()) shown").foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                    Button("Load more", action: more).buttonStyle(FennecButtonStyle())
                }.frame(maxWidth: .infinity).padding(.vertical, Spacing.xs)
            }
        }
        .listStyle(.inset).padding(.horizontal, Spacing.s).accessibilityLabel("Dictations")
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first { Button("Edit…") { open = id } }
            Button(ids.allSatisfy { id in rows.first { $0.id == id }?.use == .leftOut } ? "Put Back for Training" : "Leave Out") { toggleLeftOut(ids) }
            Button("Delete…") { deleting = ids }.disabled(!canDelete)
        } primaryAction: { ids in
            if ids.count == 1 { open = ids.first }
        }
    }
    @ViewBuilder private var empty: some View {
        VStack(spacing: Spacing.m) {
            if dictation.history.isEmpty {
                RubyPortrait(seated: true, state: .waiting).frame(width: 72, height: 72).accessibilityHidden(true)
                Text("Nothing dictated yet").font(.system(size: 15))
            } else if !search.isEmpty {
                Text("No dictation contains “\(search)”.").font(.system(size: 15)).multilineTextAlignment(.center)
            } else {
                StatusLine(kind: .done, text: filter == .check ? "Nothing left to check." : "No dictations here.")
            }
        }.padding(Spacing.xl).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    /// The left-out link; the player's Stop while Space plays; with several selected, their use and Delete N….
    private var footer: some View {
        HStack(spacing: Spacing.m) {
            if leftOut > 0 {
                Button("\(leftOut.formatted()) left out") { filter = .leftOut }.buttonStyle(.fennecLink).font(.meta).monospacedDigit()
                    .accessibilityAddTraits(filter == .leftOut ? .isSelected : [])
            }
            Spacer()
            if playing != nil { Button(action: stop) { KeyLabel(title: "Stop", key: "Space") }.buttonStyle(FennecButtonStyle()) }
            if selected.count > 1 {
                let uses = Set(selected.map(\.use)), names = selected.map(\.useName)
                Text("\(selected.count) selected").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                InfoButton(label: "About uses") {
                    if Set(names).count > 1 {
                        let order = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                        Text(order.map { name in let n = names.count { $0 == name }; return "\(n) \(n == 1 ? "is" : "are") \(name)" }.joined(separator: ", ") + ". Choosing one sets all \(selected.count).")
                    }
                    UseHelp()
                }
                UsePicker(use: uses.count == 1 ? uses.first : nil, label: "Use these dictations") { setUse(selection, $0) }
                Button { deleting = selection } label: { KeyLabel(title: "Delete \(selected.count)…", key: "⌘⌫") }
                    .buttonStyle(FennecButtonStyle(.destructive)).disabled(!canDelete)
            }
        }
    }

    // MARK: Keys

    /// ⌘L on the selected dictations, ⌘⌫ for Delete…, ⌘E opens the one selected, Space plays it; off while the search
    /// field has the focus.
    private var shortcuts: some View {
        Group {
            Button("Leave out or put back") { toggleLeftOut(selection) }.keyboardShortcut(searching || selection.isEmpty ? nil : KeyboardShortcut("l", modifiers: .command))
            Button("Delete…") { deleting = selection }.keyboardShortcut(searching || selection.isEmpty || !canDelete ? nil : KeyboardShortcut(.delete, modifiers: .command))
            Button("Edit") { open = selection.first }.keyboardShortcut(searching || selection.count != 1 ? nil : KeyboardShortcut("e", modifiers: .command))
            Button("Play") { playing == nil ? play() : stop() }.keyboardShortcut(searching || selection.count != 1 ? nil : KeyboardShortcut(.space, modifiers: []))
        }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
    private var canDelete: Bool { dictation.phase == .idle && !dictation.busy && !dictation.backfilling }
    /// ⌘L: Left out, or For training when all of them already are.
    private func toggleLeftOut(_ ids: Set<String>) {
        let takes = dictation.history.filter { ids.contains($0.id) }
        guard !takes.isEmpty else { return }
        setUse(ids, takes.allSatisfy { $0.use == .leftOut } ? .training : .leftOut)
    }
    private func setUse(_ ids: Set<String>, _ use: Use) {
        do { try dictation.store.setUse(ids, use); dictation.refreshHistory() } catch { self.error = error.localizedDescription }
    }
    private func play() {
        guard let take = selected.first, let url = try? dictation.store.url(for: take.path), FileManager.default.fileExists(atPath: url.path) else { return }
        do { let player = try AVAudioPlayer(contentsOf: url); player.play(); playing = player } catch { self.error = error.localizedDescription }
    }
    private func stop() { playing?.stop(); playing = nil }

    // MARK: Loading

    /// The matches, the rows shown and their days, and the selection pruned to those rows (the first row when empty).
    private func refresh(_ history: [Recording]? = nil) {
        matches = (history ?? dictation.history).filter { $0.matches(filter, search: search) }
        // A selected dictation that still matches stays among the rows shown when newer ones push it down.
        if let last = matches.lastIndex(where: { selection.contains($0.id) }) { shown = max(shown, last + 1) }
        rows = Array(matches.prefix(shown))
        days = rows.reduce(into: [Day]()) { days, take in
            let title = dayHeading(take.createdAt, now: today)
            if days.last?.id == title { days[days.count - 1].takes.append(take) } else { days.append(Day(id: title, takes: [take])) }
        }
        let kept = selection.filter { id in rows.contains { $0.id == id } }
        let next = kept.isEmpty ? Set(rows.prefix(1).map(\.id)) : kept
        if next != selection { selection = next }
    }
    /// The next batch.
    private func more() { shown = rows.count + Self.batch; refresh() }

    // MARK: The sheet

    private func position(_ id: String) -> (index: Int, of: Int)? { rows.firstIndex { $0.id == id }.map { ($0, total) } }
    /// The previous or next dictation in the table's order, loading the next batch at the end of those loaded.
    private func step(_ by: Int) {
        guard let open, let i = rows.firstIndex(where: { $0.id == open }) else { return }
        if i + by >= rows.count, rows.count < total { more() }
        guard rows.indices.contains(i + by) else { return }
        self.open = rows[i + by].id; selection = [rows[i + by].id]
    }
    /// Answering opens the next question, from All as from To check; Later leaves this one, its flag kept, and opens the
    /// next. With none left, the sheet closes.
    private func next(after take: Recording, answered: Bool = true) {
        let flagged = dictation.history.filter { $0.toCheck != nil }
        let next: Recording?
        if answered { next = flagged.first { $0.createdAt <= take.createdAt } ?? flagged.first }
        else { next = flagged.firstIndex { $0.id == take.id }.flatMap { flagged.count > 1 ? flagged[($0 + 1) % flagged.count] : nil } }
        open = next?.id
        // Only a dictation the table shows becomes the selection, so ⌘⌫ and ⌘L never act on a hidden one: answering
        // refreshed the rows before this runs.
        if let next, rows.contains(where: { $0.id == next.id }) { selection = [next.id] }
    }
    private func deleteConfirmed() {
        guard let ids = deleting else { return }
        deleting = nil
        do { try dictation.store.deleteConfirmed(ids); selection = []; dictation.refreshHistory() } catch { self.error = error.localizedDescription }
    }
}

/// The table's columns at their widths: the checkbox, the time, the app, the language (with more than one), the text and
/// the accuracy.
private struct DictationColumns<Accuracy: View, Box: View>: View {
    let languages: Bool
    let time: Text, app: Text, language: Text, text: Text
    let accuracy: Accuracy
    @ViewBuilder let box: Box
    var body: some View {
        HStack(spacing: Spacing.m) {
            box.frame(width: 16)
            time.monospacedDigit().frame(width: 44, alignment: .leading)
            app.lineLimit(1).frame(width: 104, alignment: .leading)
            if languages { language.frame(width: 56, alignment: .leading) }
            text.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            accuracy.frame(width: 100, alignment: .trailing)
        }
    }
}

/// A row: For training's checkbox, the time, the app, the language, the text's beginning and the accuracy. A left-out row
/// reads in the secondary colour.
private struct DictationRow: View {
    let take: Recording
    let languages: Bool
    let set: (Use) -> Void
    var body: some View {
        let out = take.use == .leftOut, main = out ? AnyShapeStyle(Palette.secondaryLabel) : AnyShapeStyle(.primary), name = take.trainingName
        let time = timeOfDay(take.createdAt), said = take.finalText.map { $0.replacingOccurrences(of: "\n", with: " ") } ?? take.keptLine
        // Each field reads with its name and its whole value; the checkbox stays a control of its own.
        DictationColumns(languages: languages, time: Text(time).foregroundStyle(main).accessibilityLabel("Time: \(time)"),
                         app: Text(take.targetName).foregroundStyle(Palette.secondaryLabel).accessibilityLabel("App: \(take.targetName)"),
                         language: Text(Language.code(take.language)).foregroundStyle(Palette.secondaryLabel).accessibilityLabel("Language: \(Language.name(take.language))"),
                         text: Text("\(take.toCheck == nil ? Text("") : Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(Palette.warning) + Text(" "))\(said)")
                            .foregroundStyle(take.finalText == nil ? AnyShapeStyle(Palette.secondaryLabel) : main)
                            .accessibilityLabel(take.toCheck == nil ? "Text: \(said)" : "To check. Text: \(said)"),
                         accuracy: AccuracyCell(accuracy: take.accuracy).foregroundStyle(main)) {
            Toggle(name, isOn: Binding(get: { take.use == .training }, set: { set($0 ? .training : .leftOut) }))
                .toggleStyle(.checkbox).labelsHidden().help("\(take.useName) ⌘L").accessibilityLabel(name)
        }
        .font(.system(size: 13))
    }
}

/// Fennec's guess against the final text: the figure and a 6 pt bar, empty at 70% and full at 100%; "—" with no guess.
private struct AccuracyCell: View {
    /// Whole percent.
    let accuracy: Int?
    static let floor = 70
    var body: some View {
        HStack(spacing: Spacing.s) {
            Spacer(minLength: 0)
            if let accuracy {
                Text("\(accuracy)%").monospacedDigit()
                Capsule().fill(Color(nsColor: .separatorColor)).frame(width: 44, height: 6)
                    .overlay(alignment: .leading) { Capsule().fill(Palette.accent).frame(width: 44 * clamp(Double(accuracy - Self.floor) / Double(100 - Self.floor))) }
            } else {
                Text("—").foregroundStyle(Palette.secondaryLabel)
                Color.clear.frame(width: 44, height: 6)
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(accuracy.map { "Accuracy: \($0)%" } ?? "Accuracy: no guess to compare")
    }
}

/// The band over the table: the time dictated, the dictations, and with more than one language each one's share of the
/// time over a bar split by share.
private struct DictationsBand: View {
    let figures: DictationFigures
    var body: some View {
        HStack(alignment: .bottom, spacing: Spacing.xxl) {
            figure("Time dictated", timeSpan(figures.seconds))
            figure("Dictations", figures.count.formatted())
            if figures.languages.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: Spacing.m) {
                        ForEach(Array(figures.languages.enumerated()), id: \.offset) { i, language in
                            if i > 0 { Spacer(minLength: 0) }
                            Text("\(Text(Language.name(language.code)).foregroundStyle(Palette.secondaryLabel)) \(Text(share(language.share)).fontWeight(.semibold))")
                                .font(.meta).monospacedDigit()
                        }
                    }
                    GeometryReader { space in
                        HStack(spacing: 2) {
                            ForEach(Array(figures.languages.enumerated()), id: \.offset) { i, language in
                                Capsule().fill(i == 0 ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color(nsColor: .tertiaryLabelColor)))
                                    .frame(width: max(2, (space.size.width - 2 * Double(figures.languages.count - 1)) * language.share))
                            }
                        }
                    }.frame(height: 6).accessibilityHidden(true)
                }.accessibilityElement(children: .combine)
            }
        }
    }
    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.meta).foregroundStyle(Palette.secondaryLabel)
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit()
        }.fixedSize().accessibilityElement(children: .combine)
    }
    private func share(_ value: Double) -> String { value > 0 && value < 0.005 ? "<1%" : "\(Int((value * 100).rounded()))%" }
}
/// A day's heading: "Today", "Yesterday", then "Monday 7 December", with the year when it isn't this one.
func dayHeading(_ value: String, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
    guard let date = ISO8601DateFormatter.server(value) else { return value }
    if calendar.isDate(date, inSameDayAs: now) { return "Today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
    var format = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
    format.calendar = calendar; format.timeZone = calendar.timeZone
    return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? format : format.year())
}
/// A row's time of day.
func timeOfDay(_ value: String) -> String { ISO8601DateFormatter.server(value)?.formatted(date: .omitted, time: .shortened) ?? value }

/// One dictation, edited in a sheet: To check's question, the meta line with the previous and next dictations, the player,
/// the text in its editor, what each model heard and what the speaker changed folded under it, and the use with Cancel
/// and Save.
struct DictationSheet: View {
    let take: Recording
    @ObservedObject var dictation: Dictation
    /// How many are to check.
    let left: Int
    /// Where it is in the table, nil when it isn't shown there.
    let position: (index: Int, of: Int)?
    let step: (Int) -> Void
    let answered: () -> Void
    let later: () -> Void
    let close: () -> Void
    let failed: (String) -> Void
    /// What the person changed, nil while untouched, so the sheet shows the dictation's own text and use, even one that
    /// changes underneath (a fix from a Fennec server). `base` is the text the edit started from: Save never writes over
    /// a newer one.
    @State private var draft: String?
    @State private var base = ""
    @State private var use: Use?
    /// The person chose Edit the text on "Is this what you said?", where the text is otherwise read-only until answered.
    @State private var chose: Bool
    private var editing: Bool { take.toCheck != .rewrote || chose }
    @State private var heardOpen: Bool
    @State private var heard: [Transcript] = []
    @State private var marks: [Mark] = []
    @State private var corrections: [Correction] = []
    @FocusState private var typing: Bool

    init(take: Recording, dictation: Dictation, left: Int, position: (index: Int, of: Int)?, step: @escaping (Int) -> Void, answered: @escaping () -> Void,
         later: @escaping () -> Void, close: @escaping () -> Void, failed: @escaping (String) -> Void, editing: Bool = false, heardOpen: Bool = false) {
        self.take = take; self.dictation = dictation; self.left = left; self.position = position; self.step = step
        self.answered = answered; self.later = later; self.close = close; self.failed = failed
        _chose = State(initialValue: editing); _heardOpen = State(initialValue: heardOpen)
    }
    private var raw: URL? { (try? dictation.store.url(for: take.path)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
    private var canRun: Bool { dictation.phase == .idle && !dictation.busy && !dictation.backfilling && raw != nil && !take.isTrainingSpeech }
    private var text: String { draft ?? take.finalText ?? "" }
    private var changed: Bool { (draft.map { $0 != base } ?? false) || (use.map { $0 != take.use } ?? false) }
    private func edit(_ new: String) { if draft == nil { base = take.finalText ?? "" }; draft = new == base ? nil : new }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if let reason = take.toCheck { question(reason) }
            HStack(spacing: Spacing.s) {
                Text([when(take.createdAt), take.targetName, Language.name(take.language), clock(take.duration)].joined(separator: " · "))
                    .font(.meta).foregroundStyle(Palette.secondaryLabel)
                Spacer()
                if let position { stepper(position) }
            }
            DictationPlayer(url: raw, typing: typing)
            if take.finalText != nil { editor } else if take.toCheck == nil {
                HStack { Text(take.keptLine).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel); Spacer(); run(primary: take.status != .cancelled) }
            }
            if !take.isTrainingSpeech, let final = take.finalText, take.guess != nil || !heard.isEmpty {
                DisclosureGroup(isExpanded: $heardOpen) {
                    ScrollView { VStack(alignment: .leading, spacing: Spacing.l) { modelsHeard(final); if !marks.isEmpty || !corrections.isEmpty { changes } }.padding(.top, Spacing.s) }
                        .frame(idealHeight: 220, maxHeight: 260)
                } label: {
                    HStack(spacing: 6) {
                        Text("What each model heard").font(.system(size: 13, weight: .semibold))
                        InfoButton("Struck through: what the model heard. Bold: your word. A dashed box: a word added or missed.")
                        Spacer()
                        if heardOpen { Text("Words wrong").font(.meta).foregroundStyle(Palette.secondaryLabel) }
                    }
                }
            }
            footer
        }
        .padding(Spacing.xl).frame(width: 640).modifier(FennecTheme())
        .onAppear(perform: load).onReceive(dictation.$history) { _ in load() }
    }

    // MARK: Meta line and footer

    private func stepper(_ position: (index: Int, of: Int)) -> some View {
        let held = editing && changed ? "Save or cancel first" : nil
        return HStack(spacing: Spacing.xs) {
            Button { step(-1) } label: { Image(systemName: "chevron.left").frame(width: 12) }.buttonStyle(FennecButtonStyle())
                .keyboardShortcut("[", modifiers: .command).disabled(position.index == 0 || held != nil)
                .help(held ?? "Previous dictation ⌘[").accessibilityLabel("Previous dictation")
            Text("\((position.index + 1).formatted()) of \(position.of.formatted())").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
            Button { step(1) } label: { Image(systemName: "chevron.right").frame(width: 12) }.buttonStyle(FennecButtonStyle())
                .keyboardShortcut("]", modifiers: .command).disabled(position.index + 1 >= position.of || held != nil)
                .help(held ?? "Next dictation ⌘]").accessibilityLabel("Next dictation")
        }
    }
    private var footer: some View {
        HStack(spacing: Spacing.s) {
            if take.finalText != nil, take.toCheck == nil {
                Toggle(take.trainingName, isOn: Binding(get: { (use ?? take.use) == .training }, set: { let new: Use = $0 ? .training : .leftOut; use = new == take.use ? nil : new }))
                    .toggleStyle(.checkbox).help(take.inTrainableLanguage ? "For training: trained on, and scores the models. Left out: kept here, never trained on or scored."
                                                 : "For training later: kept, and trained on once a model can be trained in this language. Left out: kept here, never trained on or scored.")
            }
            Spacer()
            if take.finalText != nil, editing {
                Button { if take.toCheck == nil { close() } else { draft = nil; chose = false } } label: { KeyLabel(title: "Cancel", key: "Esc") }
                    .buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
                Button(action: save) { KeyLabel(title: "Save", key: "⌘↩") }.buttonStyle(FennecButtonStyle(.primary))
                    .keyboardShortcut(.return, modifiers: .command).disabled(!changed || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if take.toCheck == .recovered || take.toCheck == .failed {
                Button("Close", action: close).buttonStyle(FennecButtonStyle())
            } else {
                Button(action: close) { KeyLabel(title: "Close", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: To check

    private func question(_ reason: CheckReason) -> some View {
        let n = heard.filter { $0.text != nil }.count
        let (title, body, more): (String, String, String) = switch reason {
        case .rewrote: ("Is this what you said?", "All \(n) models heard something very different from your text.",
                        "Heavy corrections are normal and are what Fennec learns from. This is only for when you wrote something different from what you said. Until you answer, it is held out of training and scoring.")
        case .recovered: ("This recording was never reviewed", "Fennec closed before you saw the text. The audio is safe.",
                          "Run the models to review it now, or do it later: it stays here in To check until you review or delete it.")
        case .failed: ("No model answered", [take.error, "Nothing you said is lost."].compactMap(\.self).joined(separator: " "),
                       "Run the models now, or do it later: the recording stays here in To check.")
        }
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Glyph(kind: .warning)
                Text(title).font(.cardTitle).accessibilityAddTraits(.isHeader)
                InfoButton(more)
                Spacer()
                Text("\(left) left").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
            }
            Text(body).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if !editing || take.finalText == nil { answers(reason) }
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
        .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(Palette.warning, lineWidth: 1.5))
        .accessibilityElement(children: .contain).accessibilityLabel("To check")
    }
    @ViewBuilder private func answers(_ reason: CheckReason) -> some View {
        HStack(spacing: Spacing.s) {
            Spacer()
            if reason == .rewrote {
                Button { chose = true; typing = true } label: { KeyLabel(title: "Edit the text", key: "⌘E") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut("e", modifiers: .command)
                Button { answer(.leftOut) } label: { KeyLabel(title: "Leave it out", key: "⌘L") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut("l", modifiers: .command)
                Button { answer(nil) } label: { KeyLabel(title: "Yes, it’s right", key: "⌘↩") }.buttonStyle(FennecButtonStyle(.primary))
                    .keyboardShortcut(.return, modifiers: .command)
            } else {
                Button(action: later) { KeyLabel(title: "Later", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
                run(primary: true, key: true)
            }
        }
    }
    private func run(primary: Bool, key: Bool = false) -> some View {
        Button { dictation.reviewFromHistory(take); close() } label: {
            if key { KeyLabel(title: "Run the models and review", key: "⌘↩") } else { Text("Run the models and review") }
        }.buttonStyle(FennecButtonStyle(primary ? .primary : .secondary)).disabled(!canRun)
            .keyboardShortcut(key ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }
    private func answer(_ use: Use?) {
        do { try dictation.store.answerCheck(take.id, use: use); dictation.refreshHistory(); answered() } catch { failed(error.localizedDescription) }
    }

    // MARK: The text

    private var editor: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Group {
                if editing {
                    TextEditor(text: Binding(get: { text }, set: { edit($0) })).scrollContentBackground(.hidden).focused($typing).accessibilityLabel("What you said")
                } else {
                    ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5) }
                }
            }
            .font(.system(size: TextSize.suggestion("S"))).lineSpacing(4).padding(.vertical, Spacing.m).padding(.horizontal, 10).frame(height: 140)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(typing ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color(nsColor: .separatorColor)), lineWidth: typing ? 2 : 1))
            if editing, let guess = take.guess, !take.isTrainingSpeech, guess != text {
                Button { edit(guess) } label: { KeyLabel(title: "Start from Fennec’s guess", key: "⌘G") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut("g", modifiers: .command)
            }
        }
    }
    private func save() {
        do {
            try dictation.store.saveDictation(take.id, from: base, text: draft.flatMap { $0 != base ? $0 : nil }, use: use.flatMap { $0 != take.use ? $0 : nil })
            dictation.refreshHistory()
            if take.toCheck == .rewrote { answered() } else { close() }
        } catch { failed(error.localizedDescription) }
    }

    // MARK: What each model heard, what you changed

    private func modelsHeard(_ final: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            // Fennec's guess only when you changed it: pasted as it was, it is the text above.
            if let guess = take.guess, guess != final { heardRow("Fennec’s guess", tag: nil, text: guess, final: final) }
            ForEach(heard) { transcript in
                if let text = transcript.text { heardRow(dictation.name(transcript.model), tag: seconds(transcript.latency), text: text, final: final) }
                else { heardRow(dictation.name(transcript.model), tag: nil, text: nil, final: final, error: transcript.error) }
            }
        }
    }
    private func heardRow(_ name: String, tag: String?, text: String?, final: String, error: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .medium))
                if let tag { Text(tag).font(.meta).foregroundStyle(Palette.secondaryLabel) }
            }.frame(width: 128, alignment: .leading)
            if let text { ErrorText(reference: final, hypothesis: text).frame(maxWidth: .infinity, alignment: .leading) }
            else { StatusLine(kind: .failed, text: error ?? "Failed").frame(maxWidth: .infinity, alignment: .leading) }
            Text(text.map { var score = Score(); score.add(reference: final, hypothesis: $0, latency: 0); return percent(score.wer) } ?? "—")
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.secondaryLabel).frame(width: 56, alignment: .trailing)
        }.accessibilityElement(children: .combine)
    }
    private var changes: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("What you changed").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                let by = { (ids: [String]) in ids.map(dictation.name).joined(separator: " · ") }
                let outcome = switch mark.outcome {
                case .kept: "you kept it"
                case .picked: mark.picked.map { "you picked “\($0.text)” (\(by($0.sources)))" } ?? "you picked another reading"
                case .notLookedAt: "not looked at"
                }
                Text("“\(mark.word)”, \(mark.kind == .llm ? "no model heard it" : "the models disagreed") (\(by(mark.sources))): \(outcome)").font(.system(size: 13)).textSelection(.enabled)
            }
            // Before Design 2.0: Guess again and Say it again.
            ForEach(Array(corrections.enumerated()), id: \.offset) { _, event in
                Text("\(event.kind == "say-again" ? "Said again" : "Guessed again"): “\(event.selection)”\(event.picked.map { " → “\($0)”" } ?? "")").font(.system(size: 13)).textSelection(.enabled)
            }
        }
    }
    /// Yours, then this Mac, then the cloud; a model no longer in the catalog by its ID.
    private func group(_ id: String) -> Int {
        dictation.models.catalog.first { $0.id == id }?.place ?? (Model.isOwn(id) ? 0 : 2)
    }
    private func load() {
        do {
            // Yours first, then this Mac, then the cloud, each in the order they ran.
            heard = try dictation.store.latestTranscripts(take.id).sorted { group($0.model) < group($1.model) }
            marks = try dictation.store.marks(take.id); corrections = try dictation.store.corrections(take.id)
        } catch { failed(error.localizedDescription) }
    }
}

/// "Today 14:32", "Yesterday 18:41", "Mon 21:30", then the date.
func when(_ value: String, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
    guard let date = ISO8601DateFormatter.server(value) else { return value }
    var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    let time = date.formatted(style.hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday \(time)" }
    if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 { style = style.weekday(.abbreviated); return "\(date.formatted(style)) \(time)" }
    return "\(date.formatted(style.day().month(.abbreviated))) \(time)"
}

/// The two uses and their key, behind each Use control's ⓘ.
struct UseHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("\(Text("For training:").bold()) trained on, and scores the models.")
            Text("\(Text("Left out:").bold()) kept here, never trained on or scored.")
            Text("⌘L leaves out or puts back.")
        }
    }
}
/// For training and Left out, one segmented control; nil shows none chosen (several that differ).
struct UsePicker: View {
    let use: Use?
    let label: String
    let set: (Use) -> Void
    var body: some View {
        Picker(label, selection: Binding(get: { use }, set: { if let value = $0 { set(value) } })) {
            ForEach(Use.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize().help("⌘L Left out on or off")
    }
}

/// "Delete this dictation?" with Cancel ↩ as the default and Delete ⌘D destructive.
struct DeleteSheet: View {
    let count: Int
    let delete: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(count == 1 ? "Delete this dictation?" : "Delete \(count) dictations?").font(.cardTitle).accessibilityAddTraits(.isHeader)
            Text("This can’t be undone. Folders you already exported are not touched.").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Spacer()
                Button(action: delete) { KeyLabel(title: "Delete", key: "⌘D") }.buttonStyle(FennecButtonStyle(.destructive)).keyboardShortcut("d", modifiers: .command)
                Button(action: cancel) { KeyLabel(title: "Cancel", key: "↩") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }.padding(Spacing.xl).frame(width: 420).modifier(FennecTheme()).onExitCommand(perform: cancel)
    }
}

/// One player for a dictation, as recorded: Play, the position and the time, read from the file. Its key is Space, or ⌘P
/// while the text is being typed (none when ⌘P is the dictation shortcut). Folded, it is Play alone until first pressed,
/// and nothing without audio.
struct DictationPlayer: View {
    let url: URL?
    let typing: Bool
    var folded = false
    @State private var unfolded = false
    @State private var player: AVAudioPlayer?
    @State private var missing = false
    @State private var position = 0.0
    @State private var playing = false
    @State private var error: String?
    private var duration: Double { player?.duration ?? 0 }
    var body: some View {
        Group {
            if missing, folded { EmptyView() } else if missing { Text("No audio was captured before this take ended.").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) } else {
                HStack(spacing: Spacing.m) {
                    Button(action: playOrPause) {
                        if let key { KeyLabel(title: playing ? "Pause" : "Play", key: key.cap) } else { Text(playing ? "Pause" : "Play") }
                    }.buttonStyle(FennecButtonStyle()).keyboardShortcut(key?.shortcut)
                    if !folded || unfolded { bar }
                }
                if let error { Text(error).font(.meta).foregroundStyle(Palette.secondaryLabel) }
            }
        }
        .onAppear(perform: load).onChange(of: url, load)
        // The position follows the player only while it plays.
        .task(id: playing) {
            while playing, let player {
                position = player.currentTime
                if !player.isPlaying { stop(); return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onDisappear(perform: stop)
    }
    /// The position slider and the time.
    @ViewBuilder private var bar: some View {
        Slider(value: Binding(get: { position }, set: { position = $0; player?.currentTime = $0 }), in: 0...max(0.1, duration)).accessibilityLabel("Position")
            .accessibilityValue(clock(position))
        Text("\(clock(position)) / \(clock(duration))").font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.secondaryLabel)
    }
    private var key: (cap: String, shortcut: KeyboardShortcut)? {
        if !typing { return ("Space", KeyboardShortcut(.space, modifiers: [])) }
        return GlobalShortcut.isCommand("p") ? nil : ("⌘P", KeyboardShortcut("p", modifiers: .command))
    }
    private func load() {
        stop(); player = nil; error = nil; unfolded = false
        guard let url, FileManager.default.fileExists(atPath: url.path) else { missing = true; return }
        missing = false
        do { player = try AVAudioPlayer(contentsOf: url) } catch { self.error = error.localizedDescription }
    }
    private func playOrPause() {
        guard let player else { return }
        unfolded = true
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }
    private func stop() { player?.stop(); player?.currentTime = 0; playing = false; position = 0 }
}

/// A model's text with its errors marked against the final text (style guide › Error marks).
struct ErrorText: View, Equatable {
    let reference: String
    let hypothesis: String
    var body: some View { marked.textRenderer(ErrorOutlineRenderer()).textSelection(.enabled).lineSpacing(4) }
    private var marked: Text {
        let a = Words.tokens(reference), b = Words.tokens(hypothesis)
        var text = Text("")
        for pair in Words.align(a.map(\.text), b.map(\.text)) {
            let word: Text
            if let i = pair.hypothesis {
                if let r = pair.reference {
                    if a[r].text == b[i].text { word = Text(b[i].text) }
                    else { word = Text("\(Text(b[i].text).strikethrough().foregroundStyle(.secondary)) \(Text(a[r].text).bold())") }
                } else { word = Text(" \(Text(b[i].text).strikethrough().customAttribute(ErrorOutline())) ") }
            } else { word = Text(" \(Text(a[pair.reference!].text).bold().customAttribute(ErrorOutline())) ") }
            text = Text("\(text)\(word) ")
        }
        return text
    }
}
private struct ErrorOutline: TextAttribute {}
private struct ErrorOutlineRenderer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if run[ErrorOutline.self] != nil {
                    let rect = run.typographicBounds.rect.insetBy(dx: -2, dy: -1)
                    context.stroke(RoundedRectangle(cornerRadius: 3).path(in: rect), with: .color(.primary), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
                context.draw(run)
            }
        }
    }
}
