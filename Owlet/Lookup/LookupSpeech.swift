import AVFoundation
import Foundation
import Observation

@MainActor @Observable
final class LookupSpeech {
    let canSpeak: (String) -> Bool
    private let speak: (String, String) -> Void
    private let stop: () -> Void
    private(set) var owner: UUID?

    init(canSpeak: @escaping (String) -> Bool, speak: @escaping (String, String) -> Void, stop: @escaping () -> Void) {
        self.canSpeak = canSpeak
        self.speak = speak
        self.stop = stop
    }

    func toggle(_ text: String, language: String, owner: UUID) {
        if self.owner == owner {
            stop(owner: owner)
        } else if canSpeak(language) {
            if let previous = self.owner { stop(owner: previous) }
            self.owner = owner
            speak(text, language)
        }
    }

    func stop(owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        stop()
    }

    static let live: LookupSpeech = {
        // One synthesizer and one audible tracker for the whole launch: stopping a queue that is
        // already silent is what produced `AudioQueue underflow` and a zero-byte buffer on every card
        // close, even when nothing had been played.
        let speech = LiveSpeech()
        let controller = LookupSpeech(
            canSpeak: { speech.canSpeak($0) },
            speak: { text, language in speech.speak(text, language: language) },
            stop: { speech.stop() })
        speech.didEnd = { [weak controller] in controller?.owner = nil }
        return controller
    }()
}

/// The system voice for a language, resolved once per language: the lookup resolves voices while
/// speaking, and enumerating every installed voice on each call is wasted work on the audio path.
@MainActor
private final class VoiceCache {
    private var resolved: [String: AVSpeechSynthesisVoice?] = [:]

    func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let key = language.replacingOccurrences(of: "_", with: "-").lowercased()
        if let cached = resolved[key] { return cached }
        let voice = Self.resolve(language)
        resolved[key] = .some(voice)
        return voice
    }

    /// The system's own choice for the language when it has one, else any installed voice for it.
    private static func resolve(_ language: String) -> AVSpeechSynthesisVoice? {
        let key = LanguageTag.key(language)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { LanguageTag.key($0.language) == key }
        guard !voices.isEmpty else { return nil }
        let exact = voices.first { $0.language.caseInsensitiveCompare(language) == .orderedSame }
        return AVSpeechSynthesisVoice(language: language).flatMap { preferred in
            if exact != nil && preferred.language.caseInsensitiveCompare(language) != .orderedSame { return nil }
            return voices.contains { $0.identifier == preferred.identifier } ? preferred : nil
        } ?? exact ?? voices.first
    }
}

/// Owns the app's one `AVSpeechSynthesizer`, and remembers whether anything was actually audible.
///
/// Asking a silent synthesizer to stop immediately is an immediate teardown of its audio queue: the
/// queue reports `AudioQueue underflow` and the framework logs a zero-byte buffer, every time a card
/// closes without having played anything. Stopping is only meaningful once an utterance has started,
/// which is what `audible` tracks through the synthesizer's own delegate callbacks.
@MainActor
private final class LiveSpeech: NSObject, @preconcurrency AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let voices = VoiceCache()
    /// Whether the synthesizer has produced audio that still needs stopping. Confined to the main
    /// actor with its owner, and written from the delegate's callbacks.
    private var audible = false
    /// The utterance most recently asked to speak, so an earlier one's delayed callback is ignored.
    private var current: AVSpeechUtterance?
    var didEnd: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func canSpeak(_ language: String) -> Bool { voices.voice(for: language) != nil }

    func speak(_ text: String, language: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voices.voice(for: language)
        current = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
        let needsStop = audible || synthesizer.isSpeaking
        audible = false
        current = nil
        guard needsStop else { return }
        synthesizer.stopSpeaking(at: .immediate)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        audible = true
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        audible = false
        current = nil
        didEnd?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        audible = false
        current = nil
        didEnd?()
    }
}
