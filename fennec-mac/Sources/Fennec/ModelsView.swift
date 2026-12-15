import AppKit
import FennecKit
import SwiftUI

/// Models (spec › Models): for each of the speaker's languages, who listens, how well each heard this speaker in every
/// finished tune, who combines, and the speaker's own model. Tune… opens Tune; training is on its own page, Training.
struct ModelsView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var models: Models
    @State var language = Language.english
    @State var selected: String?
    @State var cloudOpen = false
    @State var localOpen = false
    @State private var cloudAll = false
    @State private var localAll = false
    @State private var search = ""
    /// The speaker's dictations, or on a new install, until one is scored, the voice test's phrases.
    @State private var scoredOn = TestSet.dictationsID
    @State private var fair: [String: Score] = [:]
    @State private var heard: [String: Score] = [:]
    /// For each of the speaker's own models with held-out dictations, not in use: the models in use on the same dictations.
    @State private var against: [String: [String: Score]] = [:]
    @State private var cost: Double?
    @State private var editingPrompt = false
    @State private var removing: Model?
    @State private var error: String?
    @AppStorage(DefaultsKey.combining) private var combining = "openai"

    private var paused: Bool { dictation.key == .rejected || dictation.key == .noCredit }
    /// The speaker's model is scored on dictations after it was made, and on those held out from its training.
    private var since: [String: String] { scoredOn == TestSet.dictationsID ? models.own.mapValues(\.created_at) : [:] }
    private var languages: [String] { dictation.tunableLanguages }
    private var shown: String { languages.contains(language) ? language : Language.english }
    private var languageName: String { Language.name(shown, mix: dictation.languages) }
    /// The shown language's dictations score its models: it is one a model can be trained in. Another (a mix, or one no
    /// base hears) is ranked by its tunes alone.
    private var scored: Bool { dictation.store.trainable.contains(shown) }
    /// Who runs on a dictation in it, as the dictation decides: Mixed's hear every language that is a choice.
    private func hears(_ model: Model) -> Bool { model.hears(shown, speaker: dictation.languageChoices.filter { $0 != Language.mixed }) }
    private var inUse: [Model] { dictation.models(for: shown) }
    /// A cloud model the key can use; any before the key's first check.
    private func allowed(_ model: Model) -> Bool { !model.isCloud || dictation.speechModels.contains(model) }
    private func isOn(_ model: Model) -> Bool { inUse.contains { $0.id == model.id } }
    /// The language's finished tunes, newest first: one column each.
    private var tunes: [TuneRecord] {
        dictation.tunes.filter { $0.finished && $0.standing != nil && $0.language == shown && (shown != Language.mixed || $0.languages == dictation.languages) }
            .sorted { ($0.finishedAt ?? "") > ($1.finishedAt ?? "") }
    }
    private func matches(_ model: Model) -> Bool { search.isEmpty || "\(model.name) \(model.labName)".localizedCaseInsensitiveContains(search) }
    private var cloudOff: [Model] { off(models.visibleCatalog.filter(\.isCloud)) }
    /// Downloaded first, then as the cloud ones.
    private var localOff: [Model] { off(models.catalog.filter { $0.isLocal && ($0.isOwn || models.visibleCatalog.contains($0)) }) }
    /// The models not in use that hear the language: the best in the newest tune first, then the fewest words wrong.
    private func off(_ list: [Model]) -> [Model] {
        let on = Set(inUse.map(\.id)), newest = tunes.first?.standing?.rows
        return list.filter { hears($0) && !on.contains($0.id) }
            .map { ((models.installed($0) ? 0 : 1, -(newest?[$0.id]?.score ?? -1), heard[$0.id]?.wer ?? .infinity, $0.name), $0) }
            .sorted { $0.0 < $1.0 }.map { $0.1 }
    }
    private func runs(_ model: Model) -> Bool { models.limitations(model).isEmpty || models.installed(model) }
    /// English's models and the local ones, shared by every language, turn on as before; another language's or a mix's
    /// cloud models are its own, and it always keeps one.
    private func use(_ model: Model, _ on: Bool) {
        guard model.isCloud, shown != Language.english else { models.setEnabled(model, on); return }
        if on, !models.isReady(model) { Navigate.show(.keys); return }
        let cloud = Set(inUse.filter(\.isCloud).map(\.id))
        _ = dictation.useCloud(on ? cloud.union([model.id]) : cloud.subtracting([model.id]), for: shown, mix: dictation.languages)
    }
    private func lastCloud(_ model: Model) -> Bool { shown != Language.english && model.isCloud && isOn(model) && inUse.filter(\.isCloud).count == 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Text("Models").font(.windowTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Tune…") { Navigate.to(.newTune(shown, dictation.store.trainable.contains(shown) ? .dictations : .voiceTest)) }
                    .buttonStyle(FennecButtonStyle(dictation.history.contains(where: \.scores) ? .primary : .secondary))
            }
            if dictation.key == .rejected {
                NextCard(kicker: nil, line: "OpenRouter didn’t accept your key", info: "Only models on this Mac can listen. Your choices are kept and come back with a working key.",
                         action: "Replace the key…") { Navigate.show(.keys) }
            }
            tools
            if !models.notice.isEmpty { StatusLine(kind: .warning, text: models.notice).font(.system(size: 13)) }
            table
        }
        .padding(.horizontal, Spacing.xl).padding(.top, Spacing.l)
        .onAppear(perform: load)
        .onReceive(dictation.$history) { _ in load() }
        .onChange(of: models.enabled) { _, _ in load() }
        .onChange(of: models.chosen) { _, _ in load() }
        .onChange(of: language) { _, _ in load() }
        .onChange(of: combining) { _, _ in load() }
        .onChange(of: search) { _, value in if !value.isEmpty { cloudOpen = true; localOpen = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in models.refreshDisk() }
        .sheet(isPresented: $editingPrompt) { PromptEditor(root: dictation.store.root) }
        .confirmationDialog(removing.map { $0.isOwn ? "Remove \($0.name)?" : "Remove the download of \($0.name)?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { model in
            Button("Remove", role: .destructive) {
                models.remove(model) { if model.isOwn { try? dictation.store.forgetHeldout(model: model.id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text(model.isOwn ? "Its files are removed. Your recordings and what it heard are kept." : "You can download it again later.")
        }
        .errorAlert($error)
    }

    // MARK: Tools

    private var tools: some View {
        HStack(spacing: Spacing.s) {
            TextField("Search \(models.visibleCatalog.count) models", text: $search).textFieldStyle(.roundedBorder).frame(width: 190)
            Spacer()
            if languages.count > 1 {
                Picker("Language", selection: Binding(get: { shown }, set: { language = $0 })) {
                    ForEach(languages, id: \.self) { Text(Language.name($0, mix: dictation.languages)).tag($0) }
                }.pickerStyle(.menu).fixedSize()
            }
        }
    }
    private var unit: String { scoredOn == TestSet.dictationsID ? "dictations" : "phrases" }
    // MARK: Table

    private static let tuneWidth: CGFloat = 64, emptyWidth: CGFloat = 96
    /// Wide enough for the name and every tune's column; a narrower window scrolls sideways, the rows inside up and down.
    private var minWidth: CGFloat {
        36 + 200 + 92 + tunesWidth + 48 + 88 + Spacing.s * 5 + Spacing.s * 2
    }
    /// The tunes' columns and the spacing between them.
    private var tunesWidth: CGFloat {
        tunes.isEmpty ? Self.emptyWidth : CGFloat(tunes.count) * Self.tuneWidth + Spacing.s * CGFloat(tunes.count - 1)
    }
    private var table: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                ScrollViewReader { proxy in
                    ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        Section {
                            heading(languages.count > 1 ? "Transcribing every dictation in \(languageName)" : "Transcribing every dictation",
                                    info: tunes.isEmpty ? "No finished tune of \(languageName) yet. Tune… compares the models on your voice."
                                        : "Words heard right in each finished tune of \(languageName), newest first. A dash: the tune didn’t compare that model. Speed is on your \(scored ? unit : "newest tune").")
                            ForEach(inUse.filter(matches)) { row($0, on: true) }
                            if models.memory > Int64(ProcessInfo.processInfo.physicalMemory) {
                                StatusLine(kind: .warning, text: "The models on this Mac may not fit in memory together.").font(.system(size: 13)).padding(Spacing.s)
                            }
                            heading("Then combined into one text", info: paused ? "Paused: these are its figures from when it last ran." : "If the LLM fails, Fennec uses the words most models agree on.")
                            combinedRow
                            Button("Edit its instructions…") { editingPrompt = true }.buttonStyle(.fennecLink).font(.meta).padding(.leading, 52).padding(.vertical, Spacing.xs)
                            if !cloudOff.isEmpty { group("More cloud models", count: cloudOff.count, open: $cloudOpen) }
                            if cloudOpen { more(cloudOff.filter(matches), all: $cloudAll) }
                            if !localOff.isEmpty { group("Models on this Mac", count: localOff.count, open: $localOpen) }
                            if localOpen { more(localOff.filter(matches), all: $localAll) }
                        } header: { header }
                    }.padding(.bottom, Spacing.l)
                    }
                    .onChange(of: selected) { _, id in if let id { withAnimation { proxy.scrollTo(id + "-details", anchor: .bottom) } } }
                }.frame(width: max(geometry.size.width, minWidth))
            }
        }
    }
    private var header: some View {
        columns(use: Text("Use"), name: Text("Model"), place: Text(""), tunes: tuneHeaders, speed: Text("Speed"), price: Text("Per minute"))
            .font(.meta).foregroundStyle(Palette.secondaryLabel).frame(minHeight: 32).background(Color(nsColor: .windowBackgroundColor)).accessibilityAddTraits(.isHeader)
    }
    /// The table's columns: a tune's each.
    private func columns(use: some View, name: some View, place: some View, tunes: some View, speed: some View, price: some View) -> some View {
        HStack(spacing: Spacing.s) {
            use.frame(width: 36)
            name.frame(maxWidth: .infinity, alignment: .leading)
            place.frame(width: 92, alignment: .leading)
            tunes
            speed.frame(width: 48, alignment: .trailing)
            price.frame(width: 88, alignment: .trailing)
        }.padding(.horizontal, Spacing.s)
    }
    /// "English · Past dictations, Sat 4 Dec, 18:41, 23 dictations".
    private func title(_ tune: TuneRecord) -> String {
        let date = finished(tune).map { dayAndTime($0) } ?? ""
        return "\(tuneTitle(tune)), \(date), \(tune.compared) \(tune.source == .dictations ? "dictations" : "phrases")"
    }
    private func finished(_ tune: TuneRecord) -> Date? { tune.finishedAt.flatMap { ISO8601DateFormatter.server($0) } }
    @ViewBuilder private var tuneHeaders: some View {
        if tunes.isEmpty { Text("No tunes yet").frame(width: Self.emptyWidth, alignment: .trailing) }
        ForEach(tunes) { tune in
            VStack(alignment: .trailing, spacing: 0) {
                Text(finished(tune)?.formatted(.dateTime.day().month(.abbreviated)) ?? "—")
                Text(tune.source == .dictations ? "Dictations" : "Voice test")
            }.lineLimit(1).frame(width: Self.tuneWidth, alignment: .trailing).help(title(tune)).accessibilityElement(children: .ignore).accessibilityLabel(title(tune))
        }
    }
    /// Words heard right in each tune, in its top 4 in semibold.
    @ViewBuilder private func tuneCells(_ id: String) -> some View {
        if tunes.isEmpty { Color.clear.frame(width: Self.emptyWidth, height: 1) }
        ForEach(tunes) { tune in
            let row = tune.standing?.rows[id], top = tune.standing?.top.contains(id) == true
            Text(row.map { scorePercent($0.score) } ?? "—").font(.system(size: 13, weight: top ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(row == nil ? AnyShapeStyle(Palette.secondaryLabel) : AnyShapeStyle(.primary)).frame(width: Self.tuneWidth, alignment: .trailing)
                .accessibilityLabel(row.map { "\(title(tune)): \(scorePercent($0.score)) of words heard right\(top ? ", in its top 4" : "")" } ?? "\(title(tune)): not compared")
        }
    }
    private func heading(_ title: String, info: String) -> some View {
        HStack(spacing: Spacing.s) { Text(title).font(.system(size: 13, weight: .semibold)); InfoButton(info) }.padding(.horizontal, Spacing.s).padding(.top, 10).padding(.bottom, Spacing.xs)
            .accessibilityAddTraits(.isHeader)
    }
    private func group(_ title: String, count: Int, open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondaryLabel).frame(width: 28)
                Text(title).font(.system(size: 13, weight: .semibold))
                Text("\(count)").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                Spacer()
            }.padding(.vertical, 10).padding(.horizontal, Spacing.s).contentShape(.rect)
        }.buttonStyle(.plain).overlay(alignment: .top) { Divider() }
            .accessibilityLabel("\(title), \(count)").accessibilityValue(open.wrappedValue ? "Shown" : "Folded")
    }
    @ViewBuilder private func more(_ list: [Model], all: Binding<Bool>) -> some View {
        let shown = all.wrappedValue || !search.isEmpty ? list : Array(list.prefix(4))
        ForEach(shown) { row($0, on: false) }
        if shown.count < list.count {
            Button("Show \(list.count - shown.count) more") { all.wrappedValue = true }.buttonStyle(.fennecLink).font(.meta).padding(.leading, 52).padding(.vertical, Spacing.xs)
        }
    }

    private func row(_ model: Model, on: Bool) -> some View {
        let score = on ? fair[model.id] : heard[model.id], open = selected == model.id
        return VStack(alignment: .leading, spacing: 0) {
            Button { selected = open ? nil : model.id } label: {
                columns(use: Toggle("Use \(model.name)", isOn: Binding(get: { isOn(model) }, set: { use(model, $0) }))
                            .toggleStyle(.checkbox).labelsHidden().disabled((!isOn(model) && (!runs(model) || !allowed(model))) || lastCloud(model)),
                        name: nameCell(model),
                        place: Text(place(model)).font(.meta).foregroundStyle(Palette.secondaryLabel).lineLimit(1),
                        tunes: tuneCells(model.id), speed: Text(speed(model, score: score).map(seconds) ?? "—").font(.system(size: 13)).monospacedDigit(),
                        price: priceCell(model))
                    .frame(minHeight: 44).contentShape(.rect)
                    .background(open ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color.clear), in: .rect(cornerRadius: Radius.row))
            }.buttonStyle(.plain).overlay(alignment: .top) { if !open { Divider().padding(.leading, 52) } }
                .accessibilityElement(children: .contain).accessibilityLabel("\(model.name), details").accessibilityValue(open ? "Open" : "")
            if open {
                ModelDetails(dictation: dictation, models: models, model: model, score: scored ? score : nil, english: scored, unit: unit, package: models.own[model.id],
                             against: against[model.id], remove: { removing = model })
                    .padding(.leading, 52).padding(.vertical, Spacing.s).id(model.id + "-details")
            }
        }.id(model.id)
    }
    /// On the speaker's dictations in the language; for one they don't score, in its newest tune that compared the model.
    private func speed(_ model: Model, score: Score?) -> Double? {
        scored ? score?.median : tunes.lazy.compactMap { $0.standing?.rows[model.id]?.median }.first
    }
    private func nameCell(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ModelName(lab: model.labName) {
                HStack(spacing: 6) {
                    Text(model.name).font(.system(size: 13)).lineLimit(1)
                    if model.isOwn { YoursBadge() }
                }
            }
            if let progress = models.progress[model.id] {
                HStack(spacing: Spacing.s) {
                    ProgressView(value: progress).frame(width: 70).accessibilityLabel("Downloading \(model.name)")
                    Text("\(bytes(Int64(Double(model.download?.bytes ?? 0) * progress))) of \(bytes(model.download?.bytes))").font(.meta).monospacedDigit().foregroundStyle(Palette.secondaryLabel)
                }
            } else if let state = stateLine(model) {
                Text(state).font(.meta).foregroundStyle(Palette.secondaryLabel).lineLimit(1)
            }
        }
    }
    private func stateLine(_ model: Model) -> String? {
        guard model.isLocal else { return !allowed(model) ? "Your key can’t use it" : models.isReady(model) || paused ? nil : models.states[model.id] }
        if !runs(model) { return "Can’t run on this Mac" }
        let state = models.states[model.id] ?? ""
        if ["Downloaded", "Ready"].contains(state), let size = model.download?.bytes { return "Downloaded · \(bytes(size))" }
        return ["Not downloaded", "Ready", "Downloaded", "Not loaded"].contains(state) ? nil : state
    }
    private func place(_ model: Model) -> String {
        ["Yours · this Mac", "This Mac", paused ? "Cloud · paused" : "Cloud"][model.place]
    }
    @ViewBuilder private func priceCell(_ model: Model) -> some View {
        if models.progress[model.id] != nil {
            Button("Cancel") { models.cancelDownload(model) }.buttonStyle(FennecButtonStyle())
        } else if model.isLocal, !models.installed(model), let size = model.download?.bytes {
            Button("Download · \(bytes(size))") { models.download(model) }.buttonStyle(FennecButtonStyle()).disabled(!runs(model)).fixedSize()
        } else {
            Text(model.isLocal ? "Free" : model.pricePerMinute.map { dollars($0, places: 4) } ?? "By tokens").font(.system(size: 13)).monospacedDigit()
                .help(model.priceDescription)
        }
    }
    private var combinedRow: some View {
        let score = fair[Store.guess], llm = Combiner.models.first { $0.id == combining }
        return columns(use: Glyph(kind: paused ? .waiting : .done),
                       name: ModelName(lab: llm?.lab ?? "Fennec") {
                           Picker("Combined by", selection: $combining) {
                               ForEach(Combiner.models, id: \.id) { Text($0.name).tag($0.id) }
                               if combining == "consensus" { Text("Consensus").tag("consensus") }
                           }.labelsHidden().fixedSize()
                       },
                       place: Text(paused ? "Cloud · paused" : llm == nil ? "This Mac" : "Cloud · LLM").font(.meta).foregroundStyle(Palette.secondaryLabel),
                       tunes: Color.clear.frame(width: tunesWidth, height: 1),
                       speed: Text(score?.median.map { "+" + seconds($0) } ?? "—").font(.system(size: 13)).monospacedDigit().opacity(paused ? 0.45 : 1),
                       price: Text(cost.map { dollars($0, places: 4) } ?? "—").font(.system(size: 13)).monospacedDigit().opacity(paused ? 0.45 : 1).help("A minute of dictation, on average"))
            .frame(minHeight: 48).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.row))
            .accessibilityElement(children: .contain).accessibilityLabel("Combined by \(llm?.name ?? "Consensus")")
    }

    private func load() {
        do {
            // The shown language's dictations; English's test set, Setup's, is chosen only while no English dictation scores.
            let language = scored ? shown : Language.english, sets = try dictation.store.testSets(language: language)
            scoredOn = sets.contains { $0.id == TestSet.dictationsID && $0.count > 0 } || language != Language.english
                ? TestSet.dictationsID : TestSet.newInstall(sets)?.id ?? TestSet.dictationsID
            fair = try dictation.store.scores(models: inUse.map(\.id) + [Store.guess], sets: [scoredOn], since: since, language: language)
            heard = try dictation.store.scores(models: (cloudOff + localOff).map(\.id), fair: false, sets: [scoredOn], since: since, language: language)
            against = [:]
            for id in try dictation.store.heldoutTakes(since: since).keys where scoredOn == TestSet.dictationsID && heard[id]?.wer != nil {
                against[id] = try dictation.store.scores(models: [id] + inUse.map(\.id) + [Store.guess], since: since, language: language)
            }
            cost = try dictation.store.combiningCost(method: combining)
        } catch { self.error = error.localizedDescription }
    }
}

func bytes(_ value: Int64?) -> String { value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }

/// A row's details: on your dictations, learned from, needs, from, price, readiness, and for models on this Mac,
/// Load and Remove….
private struct ModelDetails: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var models: Models
    let model: Model
    let score: Score?
    /// Shown in a language whose dictations score: its words wrong on the speaker's dictations in it.
    var english = true
    let unit: String
    let package: ModelPackage?
    /// For the speaker's model with held-out dictations, not in use: it and the models in use on the same dictations.
    let against: [String: Score]?
    let remove: () -> Void
    var body: some View {
        let reasons = models.limitations(model)
        VStack(alignment: .leading, spacing: Spacing.s) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: 6) {
                if english { GridRow {
                    Text("On your \(unit)").foregroundStyle(Palette.secondaryLabel)
                    HStack(spacing: 4) {
                        Text(score.flatMap { s in s.wer.map { "\(percent($0)) wrong over \(s.count) \(unit)\(unit == "dictations" && s.count < Score.trusted ? ", early" : "")\(package == nil ? "" : ", none it learned from")" } } ?? "Not tried yet").textSelection(.enabled)
                        if (score?.heldout ?? 0) > 0 { InfoButton("Includes dictations held out from its training. It never learned from them.") }
                    }
                } }
                if let against, let count = against[model.id]?.count, count > 0 {
                    line("On the same \(count)", ([model.id] + models.active.filter { $0.hears(model.languages?.first ?? Language.english) }.map(\.id) + [Store.guess]).compactMap { id in
                        against[id]?.wer.map { "\(id == model.id ? "This model" : id == Store.guess ? "Combined" : models.catalog.first { $0.id == id }?.name ?? id) \(percent($0))" }
                    }.joined(separator: " · "))
                }
                if let comparing = dictation.comparing, comparing.model == model.id { line("Now", "Comparing on held-out dictations \(comparing.done) of \(comparing.of)") }
                if let package {
                    // Its own language's speech for training, before it was made.
                    let learned = Suggestions.duration(dictation.history.filter { $0.forTraining(in: package.heard) && $0.createdAt < package.created_at })
                    let date = (try? Date(package.created_at, strategy: .iso8601))?.formatted(date: .abbreviated, time: .omitted) ?? package.created_at
                    line("Learned from", "\(Int(learned)) minutes of your speech · trained \(date) · built on \(models.catalog.first { $0.id == package.base }?.name ?? package.base)")
                }
                if model.isLocal { line("Needs", [model.download?.bytes].compactMap(\.self).map { "\(bytes($0)) on disk" }.joined() + (model.memory.map { " · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory)) of memory" } ?? "")) }
                GridRow {
                    Text("From").foregroundStyle(Palette.secondaryLabel)
                    HStack(spacing: 4) {
                        Text([model.labName, model.license].compactMap(\.self).joined(separator: " · "))
                        if let source = model.source, let url = URL(string: source) { Text("·"); WebLink(title: url.host() ?? source, url: url) }
                    }
                }
                if model.isCloud { line("Price", model.pricePerMinute == nil ? model.priceDescription : "\(model.priceDescription), through OpenRouter") }
                if let state = models.states[model.id], !["Ready", "Downloaded", "Not downloaded", "Not loaded"].contains(state) { line("Now", state) }
            }.font(.system(size: 13))
            ForEach(reasons, id: \.self) { StatusLine(kind: .warning, text: $0).font(.system(size: 13)) }
            if model.isLocal {
                HStack(spacing: Spacing.s) {
                    if models.installed(model), !models.isReady(model), reasons.isEmpty, model.engine != .apple { Button("Load") { models.prepare(model, enable: true) }.buttonStyle(FennecButtonStyle()) }
                    if model.engine == .apple, !models.isReady(model) { Button("Prepare Apple speech") { models.prepare(model) }.buttonStyle(FennecButtonStyle()).disabled(!reasons.isEmpty) }
                    if models.directory(model) != nil {
                        Button(package == nil ? "Remove the download…" : "Remove this model…", action: remove).buttonStyle(FennecButtonStyle(.destructive))
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain).accessibilityLabel("\(model.name) details")
    }
    private func line(_ label: String, _ value: String) -> some View {
        GridRow { Text(label).foregroundStyle(Palette.secondaryLabel); Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
    }
}

/// Edit its instructions…: the combining prompt, saved as a new version the next dictation uses.
private struct PromptEditor: View {
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var saved = ""
    @State private var version = Prompts.defaultCombiningVersion
    @State private var loaded = false
    @State private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: 6) {
                Text("Combining instructions").font(.cardTitle).accessibilityAddTraits(.isHeader)
                InfoButton("Sent to the LLM with each new dictation, with what each model heard and its words wrong. Saving makes a new version; the next dictation uses it.")
                Spacer()
                Text(version).font(.meta).foregroundStyle(Palette.secondaryLabel).textSelection(.enabled)
            }
            TextEditor(text: $prompt).font(.system(size: 13)).autocorrectionDisabled().disabled(!loaded).accessibilityLabel("Combining instructions")
                .padding(Spacing.s).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.row))
            if !error.isEmpty { StatusLine(kind: .failed, text: error).font(.system(size: 13)) }
            else if loaded && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { StatusLine(kind: .warning, text: "The instructions can’t be empty.").font(.system(size: 13)) }
            HStack(spacing: Spacing.s) {
                Button("Restore default", action: restore).buttonStyle(FennecButtonStyle()).disabled(loaded && version == Prompts.defaultCombiningVersion && prompt == saved)
                Spacer()
                Button("Revert changes") { prompt = saved; error = "" }.buttonStyle(FennecButtonStyle()).disabled(!loaded || prompt == saved)
                Button { dismiss() } label: { KeyLabel(title: "Close", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
                Button { save() } label: { KeyLabel(title: "Save", key: "⌘S") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut("s", modifiers: .command)
                    .disabled(!loaded || prompt == saved || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(Spacing.xl).frame(width: 640, height: 520).modifier(FennecTheme()).onAppear(perform: load)
    }
    private func load() {
        do { version = Prompts.combiningVersion(); prompt = try Prompts.load(version, root: root); saved = prompt; loaded = true; error = "" }
        catch { loaded = false; self.error = error.localizedDescription }
    }
    private func save() {
        do { version = try Prompts.saveCombining(prompt, root: root); saved = prompt; error = "" } catch { self.error = error.localizedDescription }
    }
    private func restore() {
        do { let text = try Prompts.load(Prompts.defaultCombiningVersion, root: root); Prompts.restoreCombining(); version = Prompts.defaultCombiningVersion; prompt = text; saved = text; loaded = true; error = "" }
        catch { self.error = error.localizedDescription }
    }
}
