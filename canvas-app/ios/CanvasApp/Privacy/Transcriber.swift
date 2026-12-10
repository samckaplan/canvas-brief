import AVFoundation
import Foundation
#if os(macOS)
import AppKit
#endif
import Observation
import Speech
#if os(iOS)
import UIKit
#endif

/// Long-form, on-device speech-to-text with Apple's SpeechAnalyzer.
/// Audio never leaves the phone and is never written to disk.
@MainActor
@Observable
final class Transcriber {
    enum Phase: Equatable { case idle, preparing, listening, finishing }

    private(set) var phase: Phase = .idle
    private(set) var finalized = ""
    private(set) var volatile = ""
    private(set) var level: Float = 0
    private(set) var startedAt: Date?
    /// Loudest the mic got this recording, and when it last heard a voice. Words show up a second or
    /// more after they're said, so "is someone talking" goes by these instead.
    private(set) var peak: Float = 0
    private(set) var lastVoiceAt: Date?
    static let voiceLevel: Float = 0.05
    var errorMessage: String?
    /// The user said no to the microphone; the UI can offer `openMicSettings()`.
    private(set) var micDenied = false
    /// What was said when a recording ended, died or was cancelled; `recoverable` offers it for a minute.
    private(set) var lastTranscript = ""
    private var lastTranscriptAt = Date.distantPast
    var recoverable: String { Date.now.timeIntervalSince(lastTranscriptAt) < 60 ? lastTranscript : "" }
    private var openedSettings = false
    private var generation = 0

    var text: String {
        [finalized, volatile].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var engine: AVAudioEngine?
    private var resultsTask: Task<Void, Never>?
    private var interruption: NSObjectProtocol?

    /// Live hint under the timer: dead mic vs. voice that isn't turning into words yet.
    var hint: String? {
        guard phase == .listening, let startedAt else { return nil }
        let t = Date.now.timeIntervalSince(startedAt)
        if t > 4, peak < Self.voiceLevel { return "No sound from the mic, check Sound > Input" }
        if t > 6, lastVoiceAt != nil, text.isEmpty { return "Hearing you, still working out the words" }
        return nil
    }

    func openMicSettings() {
        #if os(macOS)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #endif
    }

    private func remember(_ text: String) {
        guard !text.isEmpty else { return }
        lastTranscript = text
        lastTranscriptAt = .now
    }

    /// `vocabulary`: course codes and task titles, so "BIO 201" isn't heard as "buy oh two oh one".
    func start(vocabulary: [String] = []) async {
        guard phase == .idle else { return }
        phase = .preparing
        errorMessage = nil
        lastTranscript = ""
        let gen = generation
        var started: SpeechAnalyzer?
        finalized = ""
        volatile = ""
        peak = 0
        lastVoiceAt = nil
        do {
            let allowed: Bool
            if Self.usesTestAudio { allowed = true }
            else if AVAudioApplication.shared.recordPermission == .denied { allowed = false }
            else { allowed = await AVAudioApplication.requestRecordPermission() }
            guard gen == generation else { return }
            micDenied = !allowed
            guard allowed else {
                #if os(macOS)
                // Open the switch once; after that the UI offers a button. Unsigned builds have to be allowed again.
                if !openedSettings { openedSettings = true; openMicSettings() }
                throw message("Microphone access is off. Turn on Canvas App in System Settings › Privacy & Security › Microphone, then click the mic again.")
                #else
                throw message("Microphone access is off. Turn it on in Settings › Privacy & Security › Microphone.")
                #endif
            }
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .spokenAudio, options: [.duckOthers, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in await self?.interrupted() }
            }
            #endif

            let module: any SpeechModule
            if SpeechTranscriber.isAvailable,
               let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) {
                guard gen == generation else { return }
                let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
                module = t
                resultsTask = consume(t.results) { (String($0.text.characters), $0.isFinal) }
            } else if let locale = await DictationTranscriber.supportedLocale(equivalentTo: .current) {
                guard gen == generation else { return }
                let d = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
                module = d
                resultsTask = consume(d.results) { (String($0.text.characters), $0.isFinal) }
            } else {
                throw message("On-device transcription doesn't support \(Locale.current.identifier) yet.")
            }

            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
            guard gen == generation else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
                throw message("No audio format available for transcription.")
            }
            guard gen == generation else { return }
            let analyzer = SpeechAnalyzer(modules: [module])
            started = analyzer
            if !vocabulary.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = vocabulary
                try? await analyzer.setContext(context)
            }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.analyzer = analyzer // before start, so teardown can cancel it
            self.input = continuation
            try await analyzer.start(inputSequence: stream)
            guard gen == generation else { await analyzer.cancelAndFinishNow(); return }
            engine = try AudioTap.start(format: format, into: continuation, level: { [weak self] level in
                Task { @MainActor in self?.hear(level) }
            }, failed: { [weak self] in
                Task { @MainActor in await self?.interrupted() }
            })
            startedAt = .now
            phase = .listening
        } catch {
            await started?.cancelAndFinishNow()
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
            await teardown()
        }
    }

    /// Phone call, Siri, a lost route: stop but keep what was said.
    private func interrupted() async {
        guard phase == .listening else { return }
        errorMessage = "Recording was interrupted, your words so far are kept."
        _ = await stop()
    }

    /// The recognizer died mid-recording: close the mic and keep the words.
    private func fail(_ message: String) async {
        guard phase == .listening else { return }
        errorMessage = message
        remember(text)
        AudioTap.stop(engine)
        engine = nil
        input?.finish()
        await analyzer?.cancelAndFinishNow()
        await teardown()
    }

    /// Stops listening and returns the full transcript.
    func stop() async -> String {
        guard phase == .listening else { return text }
        phase = .finishing
        AudioTap.stop(engine)
        engine = nil
        input?.finish()
        let shown = text
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        // Results end when the analyzer finishes; never hang the UI on it.
        let pending = resultsTask
        let timeout = Task { try? await Task.sleep(for: .seconds(3)); pending?.cancel() }
        await pending?.value
        timeout.cancel()
        let transcript = text.isEmpty ? shown : text // never lose words that were on screen
        remember(transcript)
        await teardown()
        return transcript
    }

    private func hear(_ level: Float) {
        self.level = level
        peak = max(peak, level)
        if level > Self.voiceLevel { lastVoiceAt = .now }
    }

    func cancel() async {
        remember(text)
        AudioTap.stop(engine)
        engine = nil
        input?.finish()
        await analyzer?.cancelAndFinishNow()
        await teardown()
        finalized = ""
        volatile = ""
    }

    private func teardown() async {
        generation += 1
        resultsTask?.cancel()
        resultsTask = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        analyzer = nil
        input = nil
        level = 0
        startedAt = nil
        phase = .idle
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func consume<S: AsyncSequence>(_ results: S, _ read: @escaping (S.Element) -> (String, Bool)) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            do {
                for try await result in results {
                    guard let self else { return }
                    let (text, isFinal) = read(result)
                    if isFinal {
                        self.finalized = [self.finalized, text].joined(separator: " ").trimmingCharacters(in: .whitespaces)
                        self.volatile = ""
                    } else {
                        self.volatile = text
                    }
                }
            } catch {
                await self?.fail(error.localizedDescription)
            }
        }
    }

    #if DEBUG
    /// A recording to use instead of the microphone (voice tests).
    nonisolated(unsafe) static var testAudio: URL?
    private static var usesTestAudio: Bool { testAudio != nil }
    #else
    private static let usesTestAudio = false
    #endif

    #if DEBUG
    /// Window snapshots: the listening state without a microphone.
    func debugListen(_ text: String) {
        phase = .listening
        finalized = text
        volatile = ""
        level = 0.6
        peak = 0.6
        lastVoiceAt = .now
        startedAt = .now.addingTimeInterval(-14)
    }
    #endif

    private func message(_ text: String) -> NSError {
        NSError(domain: "Transcriber", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}

/// Audio-thread work kept out of the main actor.
private enum AudioTap {
    static func start(format: AVAudioFormat,
                      into input: AsyncStream<AnalyzerInput>.Continuation,
                      level: @escaping @Sendable (Float) -> Void,
                      failed: @escaping @Sendable () -> Void) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        #if DEBUG
        if let url = Transcriber.testAudio { try play(url, format: format, into: input, level: level); return engine }
        #endif
        let node = engine.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        let tap = try converter(from: micFormat, to: format, into: input, level: level)
        node.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in tap(buffer) }
        // AirPods and other headsets switch format once the mic opens, which stops the engine;
        // without this the rest of the recording is silence.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak engine] _ in
            guard let engine else { return }
            let node = engine.inputNode
            node.removeTap(onBus: 0)
            let newFormat = node.outputFormat(forBus: 0)
            guard let tap = try? converter(from: newFormat, to: format, into: input, level: level) else { failed(); return }
            node.installTap(onBus: 0, bufferSize: 4096, format: newFormat) { buffer, _ in tap(buffer) }
            do { try engine.start() } catch { failed() }
        }
        engine.prepare()
        try engine.start()
        return engine
    }

    /// Mic buffers → the analyzer's format → the analyzer.
    private static func converter(from micFormat: AVAudioFormat, to format: AVAudioFormat,
                                  into input: AsyncStream<AnalyzerInput>.Continuation,
                                  level: @escaping @Sendable (Float) -> Void) throws -> (AVAudioPCMBuffer) -> Void {
        guard micFormat.channelCount > 0, let converter = AVAudioConverter(from: micFormat, to: format) else {
            throw NSError(domain: "Transcriber", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone is available."])
        }
        return { buffer in
            level(rms(buffer))
            let ratio = format.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 {
                input.yield(AnalyzerInput(buffer: out))
            }
        }
    }

    #if DEBUG
    /// Plays a recording through the same conversion path at real-time speed, standing in for the mic.
    private static func play(_ url: URL, format: AVAudioFormat,
                             into input: AsyncStream<AnalyzerInput>.Continuation,
                             level: @escaping @Sendable (Float) -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        let tap = try converter(from: file.processingFormat, to: format, into: input, level: level)
        Thread.detachNewThread {
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
                      (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, file.length - file.framePosition)))) != nil else { return }
                tap(buffer)
                Thread.sleep(forTimeInterval: Double(buffer.frameLength) / file.processingFormat.sampleRate)
            }
        }
    }
    #endif

    static func stop(_ engine: AVAudioEngine?) {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        return min(1, rms * 8)
    }
}
