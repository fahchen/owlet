import Foundation
import Testing

@testable import Owlet

struct TranslationSourceLookupTests {
    private let sentence = "We run a bookstore."
    private let origin = LookupOrigin(
        language: "en", definitionLanguage: "zh-Hans", isTranslationSource: true)

    @Test func validatesOrderedSensesAndPreservesContextMeaningForCollection() throws {
        let lookup = try query("run", in: sentence, origin: origin)
        let content = String(ModelPrompts["translationSourceLookupExample"].dropFirst("Example json: ".count))
        let result = try LookupResult.parse(content, query: lookup)

        #expect(lookup.isTranslationSource)
        #expect(lookup != (try query("run", in: sentence)))
        #expect(result.meaning == "经营")
        #expect(result.senses.map(\.meaning) == ["经营", "跑步"])
        #expect(result.senses.first?.sourceExample == "She runs a small bookstore.")
        #expect(result.senses.first?.targetExample == "她经营着一家小书店。")

        let request = try ModelClient().lookupRequest(lookup, config: testConfig)
        #expect(responseSchema(of: request)?.name == "translation_source_lookup")
        #expect(request.system.contains("American English IPA"))
        #expect(request.system.contains("the sense that fits the supplied sentence first"))
    }

    @Test func rejectsLegacyRepliesAndInvalidExamples() throws {
        let lookup = try query("run", in: sentence, origin: origin)
        let legacy = lookupReply(lookup, meaning: "经营")
        #expect(throws: ModelError.format) { try LookupResult.parse(legacy, query: lookup) }
        #expect(!LookupResult.diagnose(legacy, query: lookup).isEmpty)

        let content = ModelPrompts["translationSourceLookupExample"].dropFirst("Example json: ".count)
        for invalid in [
            content.replacingOccurrences(of: "She runs a small bookstore.", with: sentence),
            content.replacingOccurrences(of: "她经营着一家小书店。", with: " "),
        ] {
            #expect(throws: ModelError.format) { try LookupResult.parse(invalid, query: lookup) }
            #expect(!LookupResult.diagnose(invalid, query: lookup).isEmpty)
        }
    }
}
