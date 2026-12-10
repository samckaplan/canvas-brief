// Runs spoken audio through the app's real Transcriber (mic swapped for a file, played at real-time speed)
// and checks that Done keeps every word. Run with scripts/voice-test.sh.
import Foundation

@main struct VoiceTest { @MainActor static func main() async {
    let dir = CommandLine.arguments[1]
    func audio(_ name: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent(name) }
    var failed = false
    func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed = true } }

    // Done shortly after speaking: the whole thing comes back, last words included.
    var t = await record(audio("ramble.wav"))
    try? await Task.sleep(for: .seconds(16))
    var out = await t.stop()
    check(out.lowercased().contains("chemistry") && out.lowercased().contains("groceries"), "Done after speaking keeps every word: \(out.prefix(60))…")

    // Done mid-sentence: what was said so far is kept.
    t = await record(audio("ramble.wav"))
    try? await Task.sleep(for: .seconds(6))
    out = await t.stop()
    check(!out.isEmpty, "Done mid-sentence keeps what was said: \(out.prefix(60))…")

    // A silent mic: nothing comes back, and the level says why.
    t = await record(audio("silent.wav"))
    try? await Task.sleep(for: .seconds(3))
    out = await t.stop()
    check(out.isEmpty && t.peak < Transcriber.voiceLevel && t.lastVoiceAt == nil, "Silent mic is told apart from speech (peak \(t.peak))")

    // Answer that starts late: voice is detected from the level before any words show up.
    t = await record(audio("late.wav"))
    try? await Task.sleep(for: .seconds(5))
    check(t.lastVoiceAt != nil, "Voice detected from the mic level")
    out = await t.stop()
    check(out.lowercased().contains("chemistry"), "Late answer kept: \(out)")

    exit(failed ? 1 : 0)
}

    @MainActor static func record(_ url: URL) async -> Transcriber {
        Transcriber.testAudio = url
        let t = Transcriber()
        await t.start(vocabulary: ["BIO 201"])
        precondition(t.phase == .listening, t.errorMessage ?? "didn't start")
        return t
    }
}
