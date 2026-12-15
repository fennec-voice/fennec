import AppKit
import FennecKit
import SwiftUI

/// Record training speech (spec › Record training speech): a session per language, kept while Fennec runs, which Setup's
/// Your model (English's) and the window share; the window shows one, chosen on its introduction when a model can be
/// trained in more than one of the speaker's languages.
@MainActor final class TrainingSpeech: ObservableObject {
    @Published private(set) var voiceTest: VoiceTest
    private var sessions: [String: VoiceTest] = [:]
    private let dictation: Dictation
    init(dictation: Dictation) throws {
        self.dictation = dictation
        let english = try VoiceTest(dictation: dictation, training: true)
        sessions[Language.english] = english; voiceTest = english
    }
    func session(_ language: String) throws -> VoiceTest {
        if let session = sessions[language] { return session }
        let session = try VoiceTest(dictation: dictation, training: true, language: language)
        sessions[language] = session
        return session
    }
    /// Another language's session takes the window, as focused as the one it replaces.
    func choose(_ language: String) {
        guard language != voiceTest.language, !voiceTest.recording else { return }
        do {
            let next = try session(language), active = voiceTest.active
            voiceTest.close(); next.active = active; voiceTest = next
        } catch { voiceTest.message = error.localizedDescription }
    }
    func closeAll() { sessions.values.forEach { $0.close() } }
}

struct TrainingSpeechView: View {
    @ObservedObject var speech: TrainingSpeech
    let dictation: Dictation
    let close: () -> Void
    var body: some View {
        let languages = Language.trainable(dictation.languages, catalog: dictation.models.catalog)
        RecordTrainingView(voiceTest: speech.voiceTest, dictation: dictation, steps: [], current: 0, back: close, done: close, languages: languages, choose: speech.choose)
            .id(speech.voiceTest.language)
            // A language removed in Settings, or no longer trainable, gives the window back to English.
            .onAppear { if !languages.contains(speech.voiceTest.language) { speech.choose(Language.english) } }
    }
}

/// Record training speech (spec › Record training speech): the introduction, the session and Finished, on the step bar
/// of the wizard that opened it. Nothing is sent to any model.
struct RecordTrainingView: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    /// Back on the introduction: the opener's step.
    let back: () -> Void
    /// That's enough and Continue: the opener goes on with what was kept.
    let done: () -> Void
    /// The languages the introduction offers, and choosing one; Setup records in English only.
    var languages: [String] = []
    var choose: (String) -> Void = { _ in }
    var body: some View {
        if voiceTest.finished { TrainingFinished(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, done: leave, languages: languages, choose: choose) }
        else if voiceTest.session { TrainingSession(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, done: leave) }
        else { TrainingIntroduction(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, back: back, languages: languages, choose: choose) }
    }
    /// Leaving keeps the round: the introduction opens again at Continue recording.
    private func leave() { voiceTest.pause(); done() }
}

/// "Enough speech to train?": the speech for training in one word, its minutes and the bar with the mark at half,
/// drawn the same way here and on Train's first step.
struct SpeechEnough: View {
    let suggestions: Suggestions
    var body: some View {
        let mark = Int(suggestions.target), model = suggestions.newest?.name, word = suggestions.enough
        SpeechMeter(label: model == nil ? "Enough speech to train?" : "Enough new speech to train?", word: word, minutes: suggestions.minutes, mark: suggestions.target,
                    since: model, help: "About enough speech") {
            if let model {
                Text("New speech since \(model): your dictations marked For training and every sentence you keep here.")
                Text("The mark is the \(mark) minutes \(model) learned from. At the mark, a new model can learn from twice as much.")
            } else {
                Text("Your dictations marked For training, and every sentence you keep here.")
                Text("The mark is \(mark) minutes, enough for a first model.")
            }
        }
    }
}

/// The speech card of the language being recorded: English's Enough speech to train?, or another's minutes for training
/// later against the same 30-minute mark.
private struct SpeechCard: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    var body: some View {
        if voiceTest.language == Language.english { SpeechEnough(suggestions: dictation.suggestions) }
        else {
            let name = Language.name(voiceTest.language), mark = Int(Suggestions.trainMinutes)
            SpeechMeter(label: "Speech in \(name) for training later", word: nil, minutes: voiceTest.waitingMinutes, mark: Suggestions.trainMinutes,
                        since: nil, help: "About speech for training later") {
                Text("Fennec can’t train a model in \(name) yet. Your dictations in \(name) marked For training, and every sentence you keep here, wait for it.")
                Text("The mark is \(mark) minutes, enough for a first model.")
            }
        }
    }
}

/// A speech card: its label, the word (or none), the minutes against the mark, a "?" and the bar with the mark at half.
private struct SpeechMeter<Help: View>: View {
    let label: String, word: String?, minutes: Double, mark: Double, since: String?, help: String
    @ViewBuilder let content: () -> Help
    var body: some View {
        let have = Int(minutes), count = have < Int(mark) ? "\(have) of \(Int(mark)) min" : "\(have) min"
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if let word {
                    if word == "Yes" { Glyph(kind: .done).scaleEffect(1.25) }
                    Text(word).font(.system(size: 22, weight: .bold))
                    Text(count).font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                } else { Text(count).font(.system(size: 22, weight: .bold)).monospacedDigit() }
                Spacer()
                InfoButton(label: help, help: true) { content() }
            }.accessibilityHidden(true)
            Meter(label: label, text: "\(word.map { "\($0), " } ?? "")\(count)\(since.map { " since \($0)" } ?? ""). The mark is \(Int(mark)) minutes.",
                  value: min(1, minutes / (2 * mark)), goal: 0.5).padding(.top, Spacing.s)
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .accessibilityElement(children: .contain)
    }
}

private struct TrainingIntroduction: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let back: () -> Void
    let languages: [String]
    let choose: (String) -> Void
    @StateObject private var microphone = MicrophoneStatus()
    private var resumed: Bool { voiceTest.keptCount > 0 || voiceTest.take != .idle }
    /// Another language's sentences are still to be written, or couldn't be.
    private var unwritten: Bool { voiceTest.phrases.isEmpty }
    private var primary: String {
        if unwritten { return "Try again" }
        return !microphone.allowed ? "Allow microphone…" : resumed ? "Continue" : "Start"
    }
    var body: some View {
        // Before another language's sentences are written, the count is English's, which they follow.
        let count = unwritten ? Self.sentences : voiceTest.phrases.count
        WizardWindow(steps: steps, current: current, title: (resumed ? "Continue recording" : "Record training speech") + voiceTest.inLanguage,
                     aside: resumed ? "\(voiceTest.keptCount) of \(count) kept" : nil, onBack: back,
                     primary: primary, primaryDisabled: unwritten && !voiceTest.notWritten, ruby: true, onPrimary: next) {
            VStack(alignment: .leading, spacing: 0) {
                TrainingLanguage(voiceTest: voiceTest, languages: languages, choose: choose).padding(.bottom, Spacing.l)
                if resumed { SpeechCard(voiceTest: voiceTest, dictation: dictation).padding(.top, Spacing.s).padding(.bottom, Spacing.xl) }
                else {
                    VStack(alignment: .leading, spacing: 20) {
                        WizardPoint(number: 1, text: "Read \(count) sentences aloud, about 30 minutes")
                        HStack(alignment: .top, spacing: Spacing.s) {
                            WizardPoint(number: 2, text: "Take a break whenever you like; Fennec keeps your place")
                            InfoButton(label: "About recording training speech", help: true) {
                                Text("Recording never stops on silence, and you can record a sentence again.")
                                Text("Nothing you record here is sent to any model. It stays on this Mac until you export it for training.")
                                Text("You can stop early with That’s enough, and carry on another day.")
                            }.padding(.top, 4)
                        }
                    }.padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
                }
                if case .review = voiceTest.take { StatusLine(kind: .waiting, text: "Sentence \(voiceTest.index + 1) has a take to review").padding(.bottom, Spacing.l) }
                WritingLine(voiceTest: voiceTest, noun: "sentences").padding(.bottom, voiceTest.writing || voiceTest.notWritten ? Spacing.l : 0)
                MicrophoneRow(allowed: microphone.allowed, message: voiceTest.message)
            }
        }
        .onAppear { microphone.refresh() }
        // Another language's sentences are written the first time it opens; a failure waits for Try again.
        .task(id: voiceTest.language) { if unwritten && !voiceTest.notWritten { voiceTest.writePhrases() } }
    }
    /// English's bundled sentences, which another language's follow in number.
    private static let sentences = (try? VoiceTest.bundled("training-set").count) ?? 160
    /// The default button is the next thing to do: write the sentences again, allow the microphone, then start.
    private func next() {
        if unwritten { voiceTest.writePhrases() }
        else if microphone.ask() { voiceTest.startTraining() }
    }
}

/// Setup's recording screen with Previous, Remove and Replace, and the speech for training on the right.
private struct TrainingSession: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let done: () -> Void
    @State private var asking = false
    var body: some View {
        let count = voiceTest.phrases.count
        WizardWindow(steps: steps, current: current, title: "Sentence \(voiceTest.index + 1)", aside: "\(voiceTest.keptCount) of \(count) kept",
                     back: "Take a break", backKey: "b", onBack: voiceTest.pause, primary: "That’s enough", primaryDisabled: voiceTest.take == .starting,
                     primaryStyle: .secondary, primaryShortcut: KeyboardShortcut(.return, modifiers: .command), onPrimary: enough) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                RecordingColumn(voiceTest: voiceTest, card: PhraseCard(phrase: voiceTest.phrase.text, height: 216)) { state } below: {
                    buttons.padding(.top, Spacing.m)
                    if !voiceTest.message.isEmpty { StatusLine(kind: .warning, text: voiceTest.message).textSelection(.enabled).padding(.top, Spacing.m) }
                }
                SpeechCard(voiceTest: voiceTest, dictation: dictation).frame(width: 300)
            }
        }
        .sheet(isPresented: $asking) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text("Keep the take you just recorded?").font(.cardTitle).accessibilityAddTraits(.isHeader)
                HStack(spacing: Spacing.s) {
                    keyButton("Cancel", "Esc", shortcut: .cancelAction) { asking = false }
                    Spacer()
                    keyButton("Discard it", "⌘⌫", .destructive, shortcut: KeyboardShortcut(.delete, modifiers: .command)) { asking = false; voiceTest.discard(); done() }
                    keyButton("Keep it", "↩", .primary, shortcut: .defaultAction) { asking = false; voiceTest.keep(); done() }
                }.controlSize(.large)
            }.padding(20).frame(width: 440).modifier(FennecTheme())
        }
        .onChange(of: voiceTest.take) { _, take in
            let announcement: String? = switch take {
            case .recording: "Listening."
            case .review where voiceTest.revisiting: voiceTest.note ?? "Kept, \(seconds(voiceTest.keptTake(voiceTest.index)?.duration))."
            case .review where voiceTest.replacing != nil: "New take, \(seconds(voiceTest.info?.duration)).\(voiceTest.quiet ? " Very quiet. Record again is the default." : "") Replaces the kept take when you choose Replace."
            case .review: "Recorded, \(seconds(voiceTest.info?.duration)).\(voiceTest.quiet ? " Very quiet. Record again is the default." : "")"
            default: nil
            }
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
        .onChange(of: voiceTest.index) { _, index in
            guard voiceTest.take == .idle else { return }
            AccessibilityNotification.Announcement("Sentence \(index + 1). \(voiceTest.phrases[index].text)").post()
        }
    }
    private func seconds(_ duration: Double?) -> String { let n = Int(duration ?? 0); return n == 1 ? "1 second" : "\(n) seconds" }
    /// That's enough never drops a take: one still open is asked about first; a kept take opened again is already kept.
    private func enough() {
        if voiceTest.recording { voiceTest.stop() }
        if case .review = voiceTest.take, !voiceTest.revisiting { asking = true } else { done() }
    }
    @ViewBuilder private var state: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle:
                if let undo = voiceTest.undoable {
                    if undo.kept { Glyph(kind: .done) }
                    Text(undo.kind == .removed ? "Take removed" : undo.kept ? "Sentence \(undo.index + 1) kept" : "Take discarded").font(.system(size: 15, weight: .semibold))
                    keyButton("Undo", "⌘Z", shortcut: KeyboardShortcut("z", modifiers: .command), action: voiceTest.undo)
                }
            case .starting: Glyph(kind: .running); Text("Opening the microphone…").font(.system(size: 15))
            case .recording: Glyph(kind: .record); Text("Listening \(clock(voiceTest.elapsed))").font(.status)
            case .review where voiceTest.revisiting:
                Glyph(kind: .done); Text("Kept \(clock(voiceTest.keptTake(voiceTest.index)?.duration ?? 0))").font(.status); play()
                Spacer()
                keyButton("Remove", "⌘⌫", .destructive, shortcut: KeyboardShortcut(.delete, modifiers: .command), action: voiceTest.remove)
            case .review:
                if let over = voiceTest.replacing {
                    Glyph(kind: .done); Text("Kept \(clock(over.duration))").font(.status); play(kept: true)
                    if voiceTest.quiet { Glyph(kind: .warning) }
                    Text("New \(clock(voiceTest.info?.duration ?? 0))\(voiceTest.quiet ? " · Very quiet" : "")").font(.status); play()
                } else {
                    Glyph(kind: voiceTest.quiet ? .warning : .waiting)
                    Text(voiceTest.quiet ? "Very quiet" : "Recorded \(clock(voiceTest.info?.duration ?? 0))").font(.status)
                    if voiceTest.quiet { Text("· Recorded \(clock(voiceTest.info?.duration ?? 0))").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel) }
                    play()
                }
            }
        }.controlSize(.large).accessibilityElement(children: .contain)
    }
    /// Play P, or Play kept ⇧P beside the kept take a new one would replace; Stop while it plays.
    private func play(kept: Bool = false) -> some View {
        let id = kept ? voiceTest.replacing?.id : voiceTest.revisiting ? voiceTest.keptTake(voiceTest.index)?.id : { if case .review(let id) = voiceTest.take { id } else { nil } }()
        let title = voiceTest.playing != nil && voiceTest.playing == id ? "Stop" : kept ? "Play kept" : voiceTest.replacing != nil ? "Play new" : "Play"
        return keyButton(title, kept ? "⇧P" : "P", shortcut: KeyboardShortcut("p", modifiers: kept ? .shift : [])) { voiceTest.play(kept: kept) }
    }
    /// The buttons keep their places from state to state, so the focus stays on the one just pressed.
    @ViewBuilder private var buttons: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle, .starting:
                keyButton("Record", "↩", .primary, shortcut: .defaultAction, action: voiceTest.record).disabled(voiceTest.take == .starting)
                keyButton("Skip", "S", shortcut: KeyboardShortcut("s", modifiers: []), action: voiceTest.skip).disabled(voiceTest.take == .starting)
                previous.disabled(voiceTest.take == .starting || voiceTest.index == 0)
            case .recording:
                keyButton("Done", "↩", .primary, shortcut: .defaultAction, action: voiceTest.stop)
                keyButton("Cancel", "Esc", shortcut: .cancelAction, action: voiceTest.cancelTake)
            case .review where voiceTest.revisiting:
                keyButton("Next", "↩", .primary, shortcut: .defaultAction, action: voiceTest.next)
                again(primary: false)
                previous.disabled(voiceTest.index == 0)
            case .review:
                let keep = voiceTest.replacing == nil ? "Keep" : "Replace"
                if voiceTest.quiet {
                    again(primary: true)
                    keyButton(keep, "K", shortcut: KeyboardShortcut("k", modifiers: []), action: voiceTest.keep)
                } else {
                    keyButton(keep, "↩", .primary, shortcut: .defaultAction, action: voiceTest.keep)
                    again(primary: false)
                }
                keyButton("Discard", "Esc", shortcut: .cancelAction, action: voiceTest.discard)
            }
        }.controlSize(.large)
    }
    private var previous: some View { keyButton("Previous", "B", shortcut: KeyboardShortcut("b", modifiers: []), action: voiceTest.previous) }
    private func again(primary: Bool) -> some View {
        keyButton("Record again", primary ? "↩" : "R", primary ? .primary : .secondary, shortcut: primary ? .defaultAction : KeyboardShortcut("r", modifiers: []), action: voiceTest.record)
    }
}

/// After the last sentence: Undo and Previous go back to the session, skipped sentences can still be recorded, and a new
/// round starts from the introduction.
private struct TrainingFinished: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let done: () -> Void
    let languages: [String]
    let choose: (String) -> Void
    var body: some View {
        let count = voiceTest.phrases.count, skipped = count - voiceTest.keptCount
        WizardWindow(steps: steps, current: current, title: "Recording finished" + voiceTest.inLanguage, aside: "\(voiceTest.keptCount) of \(count) kept", back: nil, primary: "Continue", ruby: true, onPrimary: done) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                TrainingLanguage(voiceTest: voiceTest, languages: languages, choose: choose)
                SpeechCard(voiceTest: voiceTest, dictation: dictation).padding(.top, Spacing.s)
                if let undo = voiceTest.undoable, undo.kept {
                    HStack(spacing: Spacing.s) {
                        Glyph(kind: .done); Text("Sentence \(undo.index + 1) kept").font(.system(size: 15, weight: .semibold))
                        keyButton("Undo", "⌘Z", shortcut: KeyboardShortcut("z", modifiers: .command), action: voiceTest.undo)
                    }.accessibilityElement(children: .contain)
                }
                HStack(spacing: Spacing.s) {
                    keyButton("Previous", "B", shortcut: KeyboardShortcut("b", modifiers: []), action: voiceTest.previous)
                    if skipped > 0 { keyButton("Record the \(skipped) skipped", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command), action: voiceTest.recordSkipped) }
                    Spacer(minLength: Spacing.l)
                    keyButton("Record another round…", "⌘N", shortcut: KeyboardShortcut("n", modifiers: .command), action: voiceTest.anotherRound)
                }.controlSize(.large).padding(.top, Spacing.s)
            }
        }
    }
}

/// The window's Language pop-up, with more than one language a model can be trained in; off while a take is open or the
/// sentences are being written.
private struct TrainingLanguage: View {
    @ObservedObject var voiceTest: VoiceTest
    let languages: [String]
    let choose: (String) -> Void
    var body: some View {
        if languages.count > 1 {
            Picker("Language", selection: Binding(get: { voiceTest.language }, set: choose)) {
                ForEach(languages, id: \.self) { Text(Language.name($0)).tag($0) }
            }.fixedSize().disabled(voiceTest.take != .idle || voiceTest.writing).padding(.top, Spacing.s)
        }
    }
}
