import Foundation
import Testing

@testable import Owlet

@MainActor
struct SourceSpeechTests {
    @Test func wordAndSourceInterruptEachOtherWithoutStoppingAnUnrelatedOwner() {
        var spoken: [String] = []
        var stops = 0
        let speech = LookupSpeech(
            canSpeak: { $0 == "en" || $0 == "en-US" }, speak: { text, _ in spoken.append(text) },
            stop: { stops += 1 })
        let source = UUID()
        let word = UUID()

        speech.toggle("Complete source.", language: "en", owner: source)
        speech.toggle("source", language: "en-US", owner: word)
        speech.stop(owner: source)
        #expect(speech.owner == word)
        #expect(stops == 1)

        speech.toggle("Complete source.", language: "en", owner: source)
        speech.stop(owner: word)
        #expect(speech.owner == source)
        #expect(stops == 2)

        speech.toggle("Complete source.", language: "en", owner: source)
        #expect(speech.owner == nil)
        #expect(stops == 3)
        #expect(spoken == ["Complete source.", "source", "Complete source."])
    }
}
