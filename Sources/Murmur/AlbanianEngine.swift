import Foundation
import WhisperKit

/// Whisper large-v3-turbo fine-tuned for Albanian, on the Neural Engine.
///
/// Whisper is not a streaming model, so this transcribes the current phrase again and again
/// while it grows. A word is returned once two passes in a row agree on it, and every later pass
/// must continue from the returned words. So, as with English, returned text never changes.
final class AlbanianEngine: DictationEngine {
    private static let repo = "antonbanderi/fjale"
    private static let variant = "duovid_whisper-large-v3-turbo-sq_pal6bit_589MB"
    private static let folder = URL.applicationSupportDirectory.appending(path: "Murmur/Models")

    private static let rate = SpeechEngine.sampleRate
    /// New audio needed before another pass.
    private static let step = rate * 6 / 10
    /// A pause this long ends the phrase.
    private static let pause = rate * 9 / 10
    /// A phrase without pauses is cut at a quiet moment after this long, because Whisper sees at most 30 s,
    private static let longest = rate * 20
    /// or once this much text was returned, because Whisper can continue from at most 112 tokens.
    private static let mostTokens = 90
    /// How long to wait for a quiet moment.
    private static let patience = rate * 5 / 2

    private let whisper: WhisperKit
    private var done = ""             // text of the finished phrases
    private var phrase = "" {         // returned text of the current phrase
        didSet { phraseTokens = phrase.isEmpty ? [] : tokens(phrase) }
    }
    private var phraseTokens: [Int] = []
    private var guess: [Substring] = [] // words after `phrase` in the last pass
    private var audio: [Float] = []   // audio of the current phrase
    private var passed = 0            // length of `audio` at the last pass
    private var speech = SpeechDetector()

    /// Downloads the model on first use (about 600 MB).
    init(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let model = Self.folder.appending(path: "models/\(Self.repo)/\(Self.variant)")
        let complete = model.appending(path: ".complete")
        if !FileManager.default.fileExists(atPath: complete.path) {
            _ = try await WhisperKit.download(variant: Self.variant, downloadBase: Self.folder, from: Self.repo,
                                              progressCallback: { progress($0.fractionCompleted) })
            try Data().write(to: complete)
        }
        whisper = try await WhisperKit(WhisperKitConfig(
            downloadBase: Self.folder, modelFolder: model.path, tokenizerFolder: model,
            verbose: false, logLevel: .error, load: true, download: false))
        // The first prediction is slow, so spend it on silence.
        _ = try await transcribe([Float](repeating: 0, count: Self.rate))
    }

    func reset() {
        done = ""
        startPhrase()
        speech = SpeechDetector()
    }

    func feed(_ samples: [Float]) async throws -> String {
        // In small pieces, because a lot arrives at once after the model was loading.
        for start in stride(from: 0, to: samples.count, by: Self.rate / 10) {
            let piece = samples[start..<min(start + Self.rate / 10, samples.count)]
            audio += piece
            speech.add(piece)
            if !speech.heard {
                // Keep a little silence, so that the first sound is not clipped.
                audio = Array(audio.suffix(Self.rate / 2))
                passed = 0
            } else if speech.silence >= Self.pause {
                try await endPhrase()
            } else if isLong, let cut = quietMoment() {
                try await endPhrase(at: cut)
            }
        }
        if speech.heard, !isLong, audio.count - passed >= Self.step {
            passed = audio.count
            let words = try await continuation()
            // The last word may be cut off, so it waits for the next one.
            let agreed = zip(words.dropLast(), guess).prefix { $0 == $1 }.count
            phrase = Self.join(phrase, words.prefix(agreed))
            guess = Array(words.dropFirst(agreed))
        }
        return Self.join(done, [phrase[...]])
    }

    func finish() async throws -> String {
        if speech.heard { try await endPhrase() }
        return done
    }

    private var isLong: Bool { audio.count >= Self.longest || phraseTokens.count >= Self.mostTokens }

    /// Where to cut a long phrase. Never before the end of the last pass: words from there may have been returned.
    private func quietMoment() -> Int? {
        let start = max(passed, audio.count - 2 * Self.patience), size = Self.rate / 20
        guard audio.count - start >= Self.rate / 2 else { return nil }
        let levels = stride(from: start, to: audio.count - size, by: size / 2).map { (at: $0 + size / 2, level: loudness(audio[$0..<$0 + size])) }
        guard let quietest = levels.min(by: { $0.level < $1.level }) else { return nil }
        let isGap = quietest.level < speech.voice * 0.08
        return isGap || audio.count - start >= Self.patience ? quietest.at : nil
    }

    /// Finishes the phrase. Audio after `cut` starts the next one.
    private func endPhrase(at cut: Int? = nil) async throws {
        let rest = Array(audio[(cut ?? audio.count)...])
        audio.removeLast(rest.count)
        phrase = Self.join(phrase, try await continuation()[...])
        done = Self.join(done, [phrase[...]])
        startPhrase()
        speech.startPhrase()
        audio = rest
        speech.add(rest[...])
    }

    private func startPhrase() {
        audio = []
        phrase = ""
        guess = []
        passed = 0
    }

    /// The words that follow `phrase` in the current audio.
    private func continuation() async throws -> [Substring] {
        let text = try await transcribe(audio, after: phraseTokens)
        if text.hasPrefix(phrase) { return text.dropFirst(phrase.count).split(whereSeparator: \.isWhitespace) }
        // Written slightly differently: skip as many words as were returned.
        return Array(text.split(whereSeparator: \.isWhitespace).dropFirst(phrase.split(whereSeparator: \.isWhitespace).count))
    }

    private func transcribe(_ samples: [Float], after prefix: [Int] = []) async throws -> String {
        var options = DecodingOptions(language: "sq", temperatureFallbackCount: 1, skipSpecialTokens: true,
                                      withoutTimestamps: true, windowClipTime: 0)
        if !prefix.isEmpty { options.prefixTokens = prefix }
        return try await whisper.transcribe(audioArray: samples, decodeOptions: options)
            .map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private func tokens(_ text: String) -> [Int] {
        guard let tokenizer = whisper.tokenizer else { return [] }
        return tokenizer.encode(text: " " + text).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
    }

    private static func join(_ text: String, _ words: ArraySlice<Substring>) -> String {
        words.reduce(into: text) { text, word in
            guard let first = word.first else { return }
            // A comma may come after its word was already returned.
            if !text.isEmpty, !",.;:!?…".contains(first) { text += " " }
            text += word
        }
    }
}

private func loudness(_ samples: ArraySlice<Float>) -> Float {
    (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
}

/// Tells speech from background noise by loudness. Whisper invents words when it is given silence.
struct SpeechDetector {
    private static let frame = SpeechEngine.sampleRate / 50 // 20 ms
    private var rest: [Float] = []
    private var noise: Float = 0.003
    private(set) var voice: Float = 0 // the loudest recent sound
    private var loud = 0
    /// Speech was heard in this phrase.
    private(set) var heard = false
    /// Samples since the last speech.
    private(set) var silence = 0

    mutating func startPhrase() {
        heard = false
        loud = 0
        silence = 0
    }

    mutating func add(_ samples: ArraySlice<Float>) {
        rest += samples
        var start = 0
        while rest.count - start >= Self.frame {
            let level = loudness(rest[start..<start + Self.frame])
            start += Self.frame
            // The noise level drops quickly and rises slowly, so speech hardly moves it.
            noise = level < noise ? noise * 0.8 + level * 0.2 : min(noise * 1.003, 0.02)
            voice = max(voice * 0.999, level) // halves in 14 s
            // Breath and clicks are far quieter than the voice.
            if level > max(noise * 3, voice * 0.04, 0.002) {
                loud += 1
                if loud >= 4 { heard = true; silence = 0 } // 80 ms: longer than a click
            } else {
                loud = 0
                silence += Self.frame
            }
        }
        rest.removeFirst(start)
    }
}
