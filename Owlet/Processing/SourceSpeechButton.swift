import SwiftUI

struct SourceSpeechButton: View {
    let text: String
    let language: String?
    @State private var owner = UUID()
    @Environment(\.lookups) private var lookups

    private var speech: LookupSpeech { lookups?.speech ?? .live }

    var body: some View {
        let playing = speech.owner == owner
        let canPlay = language.map(speech.canSpeak) ?? false
        let title = playing ? "Stop Speaking" : "Speak Source"
        CardButton(title: L10n.shared.string(title), symbol: playing ? "stop.fill" : "speaker.wave.2") {
            if let language { speech.toggle(text, language: language, owner: owner) }
        }
        .disabled(!canPlay)
        .accessibilityHint(canPlay ? "" : L10n.shared.string("No system voice available"))
        .hoverTip(verbatim: L10n.shared.string(canPlay ? title : "No system voice available"))
        .onDisappear { speech.stop(owner: owner) }
        .onChange(of: text) { speech.stop(owner: owner) }
        .onChange(of: language) { speech.stop(owner: owner) }
    }
}
