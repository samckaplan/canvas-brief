import AVFoundation

/// Reads replies aloud with the best on-device voice for the user's language. Nothing is sent anywhere.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var finished: CheckedContinuation<Void, Never>?
    /// Held until the next one replaces it, so a late callback can't match a new utterance at a reused address.
    private var current: AVSpeechUtterance?
    private var token = 0

    override init() {
        super.init()
        synthesizer.delegate = self
        // Listing voices takes ~150 ms; do it now, off the main thread, not when the first reply is read.
        Task.detached(priority: .utility) { _ = Speaker.voice }
    }

    var isSpeaking: Bool { finished != nil }

    /// Speaks `text` and returns when it's done or interrupted.
    func say(_ text: String) async {
        stop()
        token += 1
        let mine = token
        #if os(iOS)
        // The transcriber leaves the session in record-only mode.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let utterance = AVSpeechUtterance(string: Self.spoken(text))
        utterance.voice = Self.voice
        utterance.prefersAssistiveTechnologySettings = true
        await withCheckedContinuation { continuation in
            finished = continuation
            current = utterance
            synthesizer.speak(utterance)
        }
        #if os(iOS)
        // A newer say() already owns the session.
        if mine == token { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        done()
    }

    /// Ends the wait; a late callback for an utterance that was already replaced is ignored.
    private func done(_ utterance: ObjectIdentifier? = nil) {
        if let utterance, utterance != current.map(ObjectIdentifier.init) { return }
        finished?.resume()
        finished = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.done(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.done(id) }
    }

    /// Short, markdown-free text for the ear: first two sentences, about 220 characters. The chat keeps the full reply.
    static func spoken(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*([-*•▪◦]|#+|>|\\d+[.)])\\s+", with: "", options: .regularExpression)
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !"*#`_•▪◦".unicodeScalars.contains($0) && !($0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C))
        }))
        s = s.split(whereSeparator: \.isNewline).joined(separator: ". ")
            .replacingOccurrences(of: "([.!?:;,])\\.", with: "$1", options: .regularExpression)
        var out = ""
        var count = 0
        var last = ""
        s.enumerateSubstrings(in: s.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty else { return }
            last = sentence
            if count >= 2 || (count > 0 && out.count + sentence.count > 220) { return }
            out += (out.isEmpty ? "" : " ") + sentence
            count += 1
        }
        // The app listens for an answer when the reply ends in "?", so the question must be heard.
        if last.hasSuffix("?"), !out.hasSuffix(last) {
            let first = out.prefix { !".!?".contains($0) }
            out = (first.count + last.count < 220 && count > 0 ? String(out.prefix(first.count + 1)) + " " : "") + last
        } else if out.count > 220 { out = String(out.prefix(220)).split(separator: " ").dropLast().joined(separator: " ") }
        return out.isEmpty ? s : out
    }

    /// Premium or enhanced voices when the user has downloaded one (System Settings › Accessibility › Spoken Content).
    /// On a quality tie the system's own voice for the language beats list order.
    nonisolated(unsafe) private static let voice: AVSpeechSynthesisVoice? = {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let system = AVSpeechSynthesisVoice(language: language)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language && !$0.voiceTraits.contains(.isNoveltyVoice) }
        guard let best = voices.map(\.quality.rawValue).max() else { return system }
        let top = voices.filter { $0.quality.rawValue == best }
        return top.first { $0.identifier == system?.identifier } ?? top.first ?? system
    }()
}
