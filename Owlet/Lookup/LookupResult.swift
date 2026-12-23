import Foundation

/// Validated `$defs.lookup` response per `spec/llm/contract.md`. It can prove the answer belongs to
/// this query and language; it cannot prove the meaning, lemma or pronunciation are right.
struct LookupResult: Equatable, Sendable {
    struct Sense: Equatable, Sendable {
        let meaning: String
        let sourceExample: String
        let targetExample: String

        static let keys: Set<String> = ["meaning", "source_example", "target_example"]
    }

    var text: String
    var language: String?
    var definitionLanguage: String
    var meaning: String
    var lemma: String?
    var pronunciation: String?
    var partOfSpeech: String?
    var senses: [Sense] = []

    private static let commonKeys: Set<String> = [
        "text", "language", "definition_language", "lemma", "pronunciation",
        "part_of_speech",
    ]

    private static func keys(for query: LookupQuery) -> Set<String> {
        commonKeys.union([query.isTranslationSource ? "senses" : "meaning"])
    }

    /// Response schema sent to the provider; `minLength` is enforced by `parse`, as for the others.
    static func providerSchema(for query: LookupQuery) -> [String: Any] {
        let nullable = ["type": ["string", "null"]]
        var properties: [String: Any] = [
            "text": ["type": "string"],
            "language": nullable,
            "definition_language": ["type": "string"],
            "lemma": nullable,
            "pronunciation": nullable,
            "part_of_speech": nullable,
        ]
        if query.isTranslationSource {
            properties["senses"] =
                [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": Sense.keys.sorted(),
                        "properties": Dictionary(uniqueKeysWithValues: Sense.keys.map { ($0, ["type": "string"]) }),
                    ] as [String: Any],
                ] as [String: Any]
        } else {
            properties["meaning"] = ["type": "string"]
        }
        return [
            "type": "object",
            "additionalProperties": false,
            "required": keys(for: query).sorted(),
            "properties": properties,
        ]
    }

    static func parse(_ content: String, query: LookupQuery) throws -> LookupResult {
        guard let data = TranslationResult.unfenced(content)?.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(object.keys) == keys(for: query),
            let text = object["text"] as? String, !TranslationResult.isBlank(text),
            let definitionLanguage = object["definition_language"] as? String,
            !TranslationResult.isBlank(definitionLanguage)
        else { throw ModelError.format }
        var senses: [Sense] = []
        if query.isTranslationSource {
            guard let parsed = parseSenses(object["senses"], context: query.context) else {
                throw ModelError.format
            }
            senses = parsed
        }
        guard let meaning = senses.first?.meaning ?? object["meaning"] as? String,
            !TranslationResult.isBlank(meaning)
        else { throw ModelError.format }
        let language = try optional(object["language"])
        let lemma = try optional(object["lemma"])
        let pronunciation = try optional(object["pronunciation"])
        let partOfSpeech = try optional(object["part_of_speech"])
        // A known text language must come back, and the same; the app knew it before asking.
        if let known = query.language {
            guard let language, LanguageTag.same(language, known) else { throw ModelError.format }
        }
        guard TranslationResult.normalized(text) == TranslationResult.normalized(query.text),
            snapshotHoldsText(query)
        else { throw ModelError.sourceMismatch }
        guard LanguageTag.same(definitionLanguage, query.definitionLanguage) else {
            throw ModelError.targetMismatch(
                requested: query.definitionLanguage, returned: definitionLanguage)
        }
        return LookupResult(
            text: text, language: language, definitionLanguage: definitionLanguage,
            meaning: meaning, lemma: lemma, pronunciation: pronunciation,
            partOfSpeech: partOfSpeech, senses: senses)
    }

    private static func parseSenses(_ value: Any?, context: String?) -> [Sense]? {
        guard let items = value as? [[String: Any]], !items.isEmpty else { return nil }
        let source = context.map(TranslationResult.normalized)
        var senses: [Sense] = []
        for item in items {
            guard Set(item.keys) == Sense.keys,
                let meaning = item["meaning"] as? String, !TranslationResult.isBlank(meaning),
                let sourceExample = item["source_example"] as? String, !TranslationResult.isBlank(sourceExample),
                let targetExample = item["target_example"] as? String, !TranslationResult.isBlank(targetExample),
                TranslationResult.normalized(sourceExample) != source
            else { return nil }
            senses.append(Sense(meaning: meaning, sourceExample: sourceExample, targetExample: targetExample))
        }
        return senses
    }

    /// The range is the app's own snapshot, so a query whose context no longer holds its text at
    /// that offset is refused instead of explained against the wrong words.
    private static func snapshotHoldsText(_ query: LookupQuery) -> Bool {
        guard let context = query.context, let offset = query.offset else { return true }
        guard let start = context.index(context.startIndex, offsetBy: offset, limitedBy: context.endIndex)
        else { return false }
        return context[start...].hasPrefix(query.text)
    }

    /// A nullable field: null, or a non-blank string.
    private static func optional(_ value: Any?) throws -> String? {
        switch value {
        case is NSNull: return nil
        case let string as String where !TranslationResult.isBlank(string): return string
        default: throw ModelError.format
        }
    }

    /// Every claim `parse` would refuse, phrased for the model — the shape a corrective retry needs.
    /// The nullable keys are named explicitly because a `json_object` provider that "forgets" a key
    /// still has a field the app needs written as null. Empty when there is no JSON to correct, so
    /// the caller only spends a round on an answer whose claims can actually be repaired.
    static func diagnose(_ content: String, query: LookupQuery) -> [String] {
        let keys = keys(for: query)
        let needed = Array(keys).sorted()
        guard let data = TranslationResult.unfenced(content)?.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        var reasons: [String] = []
        if let extra = Set(object.keys).subtracting(keys).sorted().first {
            reasons.append("no key other than \(needed) is allowed; found \(extra)")
        }
        if let missing = keys.subtracting(object.keys).sorted().first {
            reasons.append(
                "every key must be present, including the nullable ones written as null; missing \(missing)")
        }
        if query.isTranslationSource, parseSenses(object["senses"], context: query.context) == nil {
            reasons.append(
                "senses must be a non-empty array of objects, each with a non-blank meaning, "
                    + "a new source_example different from the supplied context, and its target_example")
        }
        for field in query.isTranslationSource ? ["text"] : ["text", "meaning"] {
            if let value = object[field] as? String {
                if TranslationResult.isBlank(value) {
                    reasons.append("\(field) must not be blank")
                }
            } else {
                reasons.append("\(field) must be a non-empty string")
            }
        }
        if let value = object["definition_language"] as? String {
            if TranslationResult.isBlank(value) {
                reasons.append("definition_language must not be blank")
            } else if !LanguageTag.same(value, query.definitionLanguage) {
                // The explanation has to be written in the language that was asked for, whichever
                // language the text itself turns out to be in.
                reasons.append(
                    "definition_language must be \(query.definitionLanguage), the language the "
                        + "explanation was requested in; write meaning and part_of_speech in "
                        + "\(query.definitionLanguage), not in the text's own language")
            }
        } else {
            reasons.append("definition_language must be a string")
        }
        let returnedLanguage: String?
        switch object["language"] {
        case is NSNull:
            returnedLanguage = nil
        case let value as String where !TranslationResult.isBlank(value):
            returnedLanguage = value
        default:
            returnedLanguage = nil
            reasons.append(
                "language must be the BCP 47 tag of the text, or null when it is unknown")
        }
        if let known = query.language {
            guard let returnedLanguage, LanguageTag.same(returnedLanguage, known) else {
                reasons.append(
                    "language must be \(known), the language the query asked about, and may not be null")
                return reasons
            }
        }
        for field in ["lemma", "pronunciation", "part_of_speech"] {
            switch object[field] {
            case is NSNull:
                break
            case let value as String where !TranslationResult.isBlank(value):
                break
            default:
                reasons.append("\(field) must be a non-empty string, or null when it does not apply")
            }
        }
        if let text = object["text"] as? String, !TranslationResult.isBlank(text),
            TranslationResult.normalized(text) != TranslationResult.normalized(query.text)
        {
            reasons.append(
                "text must equal the selected text \(query.text) exactly; found \(text)")
        }
        if !snapshotHoldsText(query) {
            reasons.append("text must start at the offset the query reported in its context")
        }
        return Array(Set(reasons)).sorted()
    }
}
