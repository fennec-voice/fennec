import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

/// Record training speech in another language (spec › Record training speech): sentences the combining LLM writes once,
/// one request per category, and takes that wait in their own language.
@MainActor private final class TrainingFixture {
    let f: AppFixture
    var asks: [[String: Any]] = []
    /// Rows the LLM writes per category, beyond its `count`; nil fails the request.
    var rows: ((String, Int) -> [[String: String]])? = { category, count in (1...count).map { ["category": category, "text": "Изречение \(category) \($0)."] } }
    init() throws {
        f = try AppFixture(cloud: ["english"])
        f.defaults.set("anthropic", forKey: DefaultsKey.combining)
        f.defaults.set(["bg"], forKey: DefaultsKey.languages)
        f.app.combiningOverride = { [weak self] _, _, input in
            let object = try #require(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            self?.asks.append(object)
            if let category = object["category"] as? String {
                guard let rows = self?.rows else { throw FennecError("Provider unavailable") }
                return Inference(text: String(decoding: try JSONSerialization.data(withJSONObject: rows(category, object["count"] as? Int ?? 0)), as: UTF8.self), latency: 0.01)
            }
            // The voice test's phrases.
            let phrases = (1...30).map { ["category": "prose", "text": "Фраза \($0)."] } + [["category": "prose", "text": "Изречение prose 1."]]
            return Inference(text: String(decoding: try JSONSerialization.data(withJSONObject: phrases), as: UTF8.self), latency: 0.01)
        }
    }
    func training(_ language: String = "bg") throws -> VoiceTest { try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), training: true, language: language) }
}

@Test @MainActor func anotherLanguagesTrainingSentencesAreWrittenOnceOneRequestPerCategory() async throws {
    let t = try TrainingFixture(); defer { t.f.cleanup() }
    let training = try t.training()
    #expect(training.phrases.isEmpty && training.setID == nil)
    training.writePhrases()
    try await wait { !training.writing }
    let example = try VoiceTest.bundled("training-set"), categories = TestPhrase.categories(example)
    // One request per category of English's set: the language's name, the category, how many and English's sentences in it.
    #expect(t.asks.count == categories.count && Set(t.asks.compactMap { $0["category"] as? String }) == Set(categories))
    for ask in t.asks {
        let category = try #require(ask["category"] as? String), sample = example.filter { $0.category == category }
        #expect(ask["language"] as? String == "Bulgarian" && ask["count"] as? Int == sample.count && (ask["example"] as? [Any])?.count == sample.count && ask["avoid"] == nil)
    }
    // All of them, in English's order and numbering, kept in the language's file with what wrote them.
    #expect(!training.notWritten && training.phrases.count == example.count && training.phrases.map(\.category) == example.map(\.category))
    #expect(training.phrases.first == TestPhrase(id: "h01", category: "harvard", text: "Изречение harvard 1.", spokenHint: nil))
    #expect(try t.f.store.trainingSentences("bg") == training.phrases)
    let file = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: t.f.root.appendingPathComponent("training-sentences/bg.json"))) as? [String: Any])
    #expect(file["language"] as? String == "bg" && (file["written_by"] as? [String: String])?["prompt"] == VoiceTest.sentencesPrompt)
    // Nothing joins a test set, and opening it again never writes again.
    #expect(try t.f.store.testSets().filter { $0.language == "bg" }.isEmpty)
    let again = try t.training()
    again.writePhrases()
    #expect(again.phrases == training.phrases && !again.writing && t.asks.count == categories.count)
}

@Test @MainActor func tooFewSentencesOrAFailureOffersTryAgain() async throws {
    let t = try TrainingFixture(); defer { t.f.cleanup() }
    let training = try t.training()
    // Half of each category is too few.
    t.rows = { category, count in (1...max(1, count / 2)).map { ["category": category, "text": "Изречение \(category) \($0)."] } }
    training.writePhrases(); try await wait { !training.writing }
    #expect(try training.notWritten && training.phrases.isEmpty && t.f.store.trainingSentences("bg") == nil)
    t.rows = nil
    training.writePhrases(); try await wait { !training.writing }
    #expect(training.notWritten && training.phrases.isEmpty)
    t.rows = { category, count in (1...count).map { ["category": category, "text": "Изречение \(category) \($0)."] } }
    training.writePhrases(); try await wait { !training.writing }
    #expect(!training.notWritten && training.phrases.count == 160)
}

@Test func trainingSentencesKeepEnoughOfEachCategoryAndAvoidTheVoiceTests() throws {
    let example = ["a", "a", "a", "a", "b", "b", "b", "b"].enumerated().map { TestPhrase(id: "\($1)\($0)", category: $1, text: "Example \($0).", spokenHint: nil) }
    func answer(_ category: String, _ texts: [String]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: texts.map { ["category": category, "text": $0] }), as: UTF8.self)
    }
    // Each category up to its size, another category's rows and repeats skipped; three quarters of the example is enough.
    let sentences = try #require(TestPhrase.sentences(["a": answer("a", ["Едно.", "Две.", "Едно!", "Три.", "Четири.", "Пет."]), "b": #"[{"category": "b", "text": "Шест."}, {"category": "a", "text": "Осем."}, {"category": "b", "text": "Седем."}]"#], example: example))
    #expect(sentences.map(\.text) == ["Едно.", "Две.", "Три.", "Четири.", "Шест.", "Седем."] && sentences.map(\.id) == ["a01", "a02", "a03", "a04", "b01", "b02"])
    // A sentence the voice test has is skipped, leaving too few; a category with none fails.
    #expect(TestPhrase.sentences(["a": answer("a", ["Едно.", "Две.", "Три.", "Четири."]), "b": answer("b", ["Шест.", "Седем."])], example: example, avoid: [TestPhrase.key("едно")]) == nil)
    #expect(TestPhrase.sentences(["a": answer("a", ["Едно.", "Две.", "Три.", "Четири.", "Пет."])], example: example) == nil)
}

@Test @MainActor func theVoiceTestAndTheTrainingSentencesNeverRepeatEachOther() async throws {
    // The voice test written first: the sentences are asked to avoid its phrases, and one that repeats them is skipped.
    let t = try TrainingFixture(); defer { t.f.cleanup() }
    let test = try VoiceTest(dictation: t.f.app, defaults: t.f.defaults, recorder: FakeCapture(), language: "bg")
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.phrases.contains { $0.text == "Изречение prose 1." })
    let training = try t.training()
    training.writePhrases(); try await wait { !training.writing }
    #expect((t.asks.last?["avoid"] as? [String])?.count == test.phrases.count)
    #expect(training.phrases.count == 159 && !training.phrases.contains { $0.text == "Изречение prose 1." })

    // The sentences written first: the voice test is asked to avoid them, and a phrase that repeats one is skipped.
    let u = try TrainingFixture(); defer { u.f.cleanup() }
    let first = try u.training()
    first.writePhrases(); try await wait { !first.writing }
    let later = try VoiceTest(dictation: u.f.app, defaults: u.f.defaults, recorder: FakeCapture(), language: "bg")
    later.writePhrases(); try await wait { !later.writing }
    #expect((u.asks.last?["avoid"] as? [String])?.count == 160 && later.phrases.count == 30 && !later.phrases.contains { $0.text == "Изречение prose 1." })
}

@Test @MainActor func anotherLanguagesTakesWaitInItsOwnLanguageAndRound() async throws {
    let t = try TrainingFixture(); defer { t.f.cleanup() }
    let training = try t.training()
    training.writePhrases(); try await wait { !training.writing }
    training.startTraining()
    training.record(); try await wait { training.take == .recording }
    training.stop(); training.keep()
    let kept = try #require(t.f.app.history.first { $0.status == .approved })
    // In Bulgarian, For training later: it waits, and English's speech for training doesn't count it.
    #expect(kept.isTrainingSpeech && kept.language == "bg" && kept.use == .training && !kept.trains && kept.finalText == training.phrases[0].text)
    #expect(t.f.app.suggestions.minutes == 0 && t.f.app.suggestions("bg").minutes == 0)
    #expect(t.f.defaults.object(forKey: DefaultsKey.trainingRound + ".bg") as? Int == 0 && t.f.defaults.object(forKey: DefaultsKey.trainingRound) == nil)
    // English's round, over a sentence with the same text, doesn't count the Bulgarian take.
    let english = try VoiceTest(dictation: t.f.app, defaults: t.f.defaults, recorder: FakeCapture(), training: true, phrases: [training.phrases[0]])
    #expect(english.keptCount == 0 && training.keptCount == 1)
}

@Test @MainActor func exportMakesTheProcessedAudioTrainingSpeechLacks() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let training = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), training: true, phrases: phrases)
    training.startVoiceTest()
    training.record(); try await wait { training.take == .recording }
    training.stop(); training.keep()
    let kept = try #require(f.app.history.first { $0.status == .approved })
    #expect(try f.store.latestProcessed(kept.id) == nil)
    let export = f.root.appendingPathComponent("export")
    try await f.app.export(to: export)
    let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: export.appendingPathComponent("manifest.json"))) as? [String: Any])
    let item = try #require((manifest["dictations"] as? [[String: Any]])?.first)
    let processed = try #require(item["processed_audio"] as? String)
    #expect(try FileManager.default.fileExists(atPath: export.appendingPathComponent(processed).path) && f.store.latestProcessed(kept.id) != nil)
}

@Test @MainActor func aModelCanBeTrainedInTheLanguagesATrainingBaseHears() throws {
    let catalog = try Models.bundled()
    // Bulgarian is heard by Whisper; Japanese is written without spaces; Klingon is heard by none.
    #expect(Language.trainable(["en", "bg", "ja", "tlh", "de"], catalog: catalog) == ["en", "bg", "de"])
    // Norwegian Bokmål and Javanese, nb and jv in some catalogs, are no and jw to Whisper: they can be trained too.
    #expect(Language.trainable(["en", "nb", "jv"], catalog: catalog) == ["en", "nb", "jv"])
    #expect(Language.trainable(["en", "bg"], catalog: catalog.filter { !Language.trainingBases.contains($0.id) }) == ["en"])
}

@Test @MainActor func aDamagedSentencesFileIsAnErrorNotACrash() throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let folder = f.root.appendingPathComponent("training-sentences")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for body in [#"{"format": 1, "language": "bg", "sentences": null}"#, #"{"format": 1, "language": "de", "sentences": []}"#, #"{"format": 2, "language": "bg", "sentences": []}"#, "["] {
        try Data(body.utf8).write(to: folder.appendingPathComponent("bg.json"))
        #expect(throws: (any Error).self) { try f.store.trainingSentences("bg") }
    }
    #expect(throws: (any Error).self) { try f.store.trainingSentences("../bg") }
    #expect(try f.store.trainingSentences("fr") == nil)
}
