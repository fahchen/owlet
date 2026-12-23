import SwiftUI

/// The lookup card: the queried form as the title, the model's lemma and pronunciation beneath it,
/// then the meaning. An answer from another sentence is labelled with its source until rechecked.
struct LookupCard: View {
    let presenter: LookupPresenter
    let query: LookupQuery
    let other: LookupQuery?

    private var current: LookupStore.Entry? { presenter.store.entries[query] }

    /// The answer on screen: this query's own once it has one, else the other sentence's.
    private var shown: (result: LookupResult, source: LookupQuery)? {
        if case .success(let result) = current { return (result, query) }
        if let other, case .success(let result) = presenter.store.entries[other] {
            return (result, other)
        }
        return nil
    }

    /// The text's language for the system voice; a page language is never guessed.
    private var voiceLanguage: String? {
        guard let language = query.language ?? shown?.result.language else { return nil }
        return query.isTranslationSource && LanguageTag.key(language) == "en" ? "en-US" : language
    }

    private var canSpeak: Bool { voiceLanguage.map(presenter.speech.canSpeak) ?? false }

    /// The language the notebook would key this word under; nil keeps the entry unusable, so the
    /// card offers no collect action rather than saving a language-less entry.
    private var notebookLanguage: String? { query.lookupLanguage(from: shown?.result) }

    private var isCollected: Bool {
        guard let collection = presenter.collection, let language = notebookLanguage else { return false }
        // Reading the revision is what re-renders this card when a click lands: the notebook's store is
        // SwiftData, which a popover outside its container never observes, so membership alone would
        // only appear the next time the card was built.
        _ = collection.revision
        return collection.isCollected(language: language, expression: query.text)
    }

    /// Whether the card can offer Add to Notebook at all: a notebook action is wired in and the text's
    /// language is known. Read-only usage without one keeps the card exactly as it was.
    private var canCollect: Bool { presenter.collection != nil && notebookLanguage != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let shown {
                if shown.result.senses.isEmpty {
                    meaning(shown.result.meaning)
                } else {
                    senses(shown.result.senses, showsContext: shown.source == query)
                }
                if shown.source != query, let context = shown.source.context {
                    Label(L10n.shared.string("This meaning comes from another sentence"), systemImage: "text.quote")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text(context)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                } else if query.context == nil {
                    Label(L10n.shared.string("No source sentence"), systemImage: "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            } else if case .receiving(let meaning) = current {
                // The explanation grows as the stream writes it; secondary until it is an answer,
                // because it has not been validated yet (BDR-0017).
                Text(meaning)
                    .font(.system(size: PanelMetrics.sourceTextSize))
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            status
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .onAppear { announce(current) }
        .onChange(of: current) { _, entry in announce(entry) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(query.text)
                    .font(.system(size: PanelMetrics.textSize, weight: .semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let details {
                    Text(details).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if let shown, canCollect { collectButton(shown.result) }
                let speaking = query.isTranslationSource && presenter.isSpeaking
                CardButton(
                    title: L10n.shared.string(speaking ? "Stop Speaking" : "Speak"),
                    symbol: speaking ? "stop.fill" : "speaker.wave.2"
                ) {
                    if let voiceLanguage { presenter.speak(query.text, language: voiceLanguage) }
                }
                .disabled(!canSpeak)
                .accessibilityHint(canSpeak ? "" : L10n.shared.string("No system voice available"))
                .hoverTip(canSpeak ? (speaking ? "Stop Speaking" : "Speak") : "No system voice available")
            }
        }
    }

    private func meaning(_ text: String) -> some View {
        Text(text)
            .font(.system(size: PanelMetrics.sourceTextSize))
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func senses(_ senses: [LookupResult.Sense], showsContext: Bool) -> some View {
        ViewThatFits(in: .vertical) {
            senseList(senses, showsContext: showsContext)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                senseList(senses, showsContext: showsContext)
            }
        }
        .frame(maxHeight: 280, alignment: .topLeading)
    }

    private func senseList(_ senses: [LookupResult.Sense], showsContext: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(senses.indices, id: \.self) { index in
                let sense = senses[index]
                if index > 0 { Divider() }
                if index == 0, showsContext {
                    Text(L10n.shared.string("In this sentence")).font(.caption).foregroundStyle(.secondary)
                }
                meaning(senses.count > 1 ? "\((index + 1).formatted()). \(sense.meaning)" : sense.meaning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.shared.string("AI-generated example")).font(.caption).foregroundStyle(.secondary)
                    Text(sense.sourceExample)
                    Text(sense.targetExample).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Add to Notebook / Saved as the same round glass action as Speak, beside it, so the two read as one pair.
    /// Filled and accented once the entry is stored, matching the learning rows. The card stays open,
    /// and the entry keeps the meaning the lookup already paid for.
    private func collectButton(_ result: LookupResult) -> some View {
        CardGlassButton(
            title: isCollected ? "Saved" : "Add to Notebook",
            symbol: isCollected ? "bookmark.fill" : "bookmark",
            tint: isCollected ? Color.accentColor : Color.primary
        ) {
            guard let language = notebookLanguage else { return }
            presenter.collection?.setCollected(
                !isCollected,
                query: query.language == nil ? stampedLanguageQuery(language) : query,
                result: result)
        }
        .accessibilityValue(isCollected ? "Saved" : "Not saved")
        .accessibilityHint(isCollected ? "Remove from Notebook" : "Add to Notebook")
    }

    /// The lookup can identify the language the reading area did not know; the notebook keys on it, so
    /// the query carries it from here on.
    private func stampedLanguageQuery(_ language: String) -> LookupQuery {
        var query = query
        query.language = language
        return query
    }

    /// Lemma when it differs from the queried form, then pronunciation and part of speech. The
    /// model returns null for what does not apply, a whole sentence's pronunciation included.
    private var details: String? {
        guard let result = shown?.result else { return nil }
        var parts: [String] = []
        if let lemma = result.lemma,
            TranslationResult.normalized(lemma) != TranslationResult.normalized(query.text)
        {
            parts.append(lemma)
        }
        parts += [result.pronunciation, result.partOfSpeech].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Loading, receiving and failure sit centered, as the panel's and the learning column's own states do.
    @ViewBuilder private var status: some View {
        switch current {
        case .loading?, .receiving?:
            Text(shown == nil ? "Looking up…" : "Looking up again in this sentence…")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        case .failure(let message)?:
            VStack(spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.shared.string("Retry"), systemImage: "arrow.clockwise") { presenter.requestCurrent() }
                    .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
        case nil where shown != nil:
            Button(L10n.shared.string("Look Up in This Sentence"), systemImage: "arrow.clockwise") {
                presenter.requestCurrent()
            }
            .buttonStyle(.plain)
        default:
            EmptyView()
        }
    }

    /// VoiceOver hears progress and failure as they happen, without having to find the card.
    private func announce(_ entry: LookupStore.Entry?) {
        let message: String? =
            switch entry {
            case .loading?, .receiving?: "Looking up"
            case .failure(let message)?: L10n.shared.string("Lookup failed: %@", message)
            case .success(let result)?: result.meaning
            case nil: nil
            }
        if let message { AccessibilityNotification.Announcement(message).post() }
    }
}
