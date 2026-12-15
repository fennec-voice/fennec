import Foundation

public struct TestSet: Identifiable, Sendable {
    public let id: String
    public let count: Int
    /// The language its takes are in: its manifest's `language`, or English for one without (and for the dictations).
    public var language = Language.english
    public static let dictationsID = "dictations"
    /// What Models and Home score on while no dictation scores (spec › Models › New install): Setup's voice test, the first
    /// English recorded set with takes; never another language's.
    public static func newInstall(_ sets: [TestSet]) -> TestSet? { sets.first { $0.id != dictationsID && $0.language == Language.english && $0.count > 0 } }
}

/// A bundled phrase, from the voice test or the training sentences.
/// `text` is the reference; the optional hint is never scored.
public struct TestPhrase: Codable, Sendable, Equatable {
    public let id: String
    public let category: String
    public let text: String
    public let spokenHint: String?
    enum CodingKeys: String, CodingKey { case id, category, text, spokenHint = "spoken_hint" }
    public static func read(_ data: Data) throws -> [TestPhrase] {
        let phrases = try JSONDecoder().decode([TestPhrase].self, from: data)
        guard !phrases.isEmpty, Set(phrases.map(\.id)).count == phrases.count, !phrases.contains(where: { $0.id.contains("/") }),
              phrases.allSatisfy({ [$0.id, $0.category, $0.text].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("\0") } }) else {
            throw FennecError("The test phrases are invalid.")
        }
        return phrases
    }
    /// A phrase's text as scored: its normalized words, which tell phrases apart.
    public static func key(_ text: String) -> String { Words.tokens(text, normalized: true).map(\.text).joined(separator: " ") }

    /// Another language's phrases as the combining LLM wrote them (spec › Languages › Phrases): a JSON array of phrases like
    /// English's set (`example`), perhaps fenced. Each row is checked on its own, and one that fails is skipped: a text with
    /// words to score, distinct from the others' as scored and from `avoid` (its training sentences'), in one of English's
    /// categories but Harvard, with no control characters and none of it too long. The first 50 such, numbered as
    /// English's are by category; nil when fewer than 20.
    public static func written(_ answer: String, example: [TestPhrase], avoid: Set<String> = []) -> [TestPhrase]? {
        var seen = avoid
        let prefixes = Dictionary(example.filter { $0.category != "harvard" }.map { ($0.category, String($0.id.prefix(1))) }) { first, _ in first }
        let phrases = rows(answer, prefixes: prefixes, limit: 50, seen: &seen)
        return phrases.count >= 20 ? phrases : nil
    }

    /// Another language's training sentences (spec › Record training speech), written one category at a time: `answers`
    /// holds the combining LLM's answer for each of the example's categories. Each answer's rows are checked as
    /// `written` checks a voice test's, in that category only, up to as many as the example has in it, and none
    /// repeating another or `avoid` (the language's voice test phrases). In the example's order; nil unless at least
    /// three quarters of the example's count pass, with every category represented.
    public static func sentences(_ answers: [String: String], example: [TestPhrase], avoid: Set<String> = []) -> [TestPhrase]? {
        var seen = avoid, sentences: [TestPhrase] = []
        let prefixes = Dictionary(example.map { ($0.category, String($0.id.prefix(1))) }) { first, _ in first }
        for category in categories(example) {
            let rows = rows(answers[category] ?? "", prefixes: [category: prefixes[category]!], limit: example.count { $0.category == category }, seen: &seen)
            guard !rows.isEmpty else { return nil }
            sentences += rows
        }
        return sentences.count * 4 >= example.count * 3 ? sentences : nil
    }
    /// The example's categories, in the order they first appear.
    public static func categories(_ example: [TestPhrase]) -> [String] {
        var seen = Set<String>()
        return example.map(\.category).filter { seen.insert($0).inserted }
    }

    /// The rows of an LLM's JSON answer that pass, in `prefixes`' categories, at most `limit`, numbered by category.
    private static func rows(_ answer: String, prefixes: [String: String], limit: Int, seen: inout Set<String>) -> [TestPhrase] {
        guard let start = answer.firstIndex(of: "["), let end = answer.lastIndex(of: "]"), start < end,
              let rows = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [Any] else { return [] }
        func clean(_ value: Any?, limit: Int) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= limit,
                  text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return text
        }
        var phrases: [TestPhrase] = [], counts: [String: Int] = [:]
        for case let row as [String: Any] in rows where phrases.count < limit {
            guard let text = clean(row["text"], limit: 200), let category = row["category"] as? String, let prefix = prefixes[category] else { continue }
            // A hint, when there is one, is text like the phrase's.
            let hint = row["spoken_hint"] ?? NSNull()
            guard let given = hint is NSNull ? "" : hint as? String else { continue }
            let spoken = clean(given, limit: 300)
            let words = key(text)
            guard given.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || spoken != nil, !words.isEmpty, seen.insert(words).inserted else { continue }
            counts[prefix, default: 0] += 1
            phrases.append(TestPhrase(id: prefix + String(format: "%02d", counts[prefix]!), category: category, text: text, spokenHint: spoken))
        }
        return phrases
    }
}
