import AVFoundation
import FluidAudio

struct MurmurError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Turns audio into text. The text only ever grows: words are never revised once returned.
protocol DictationEngine: AnyObject {
    func reset() async throws
    /// Adds audio and returns the transcript so far.
    func feed(_ samples: [Float]) async throws -> String
    /// Decodes what is left and returns the full transcript.
    func finish() async throws -> String
}

/// English: Parakeet Unified EN 0.6B, streaming, on the Neural Engine.
final class SpeechEngine: DictationEngine {
    static let sampleRate = 16000

    /// Look-ahead and step size, in 80 ms frames. The delay is (chunk + right) x 80 ms.
    /// Each choice is a separate ~590 MB download.
    enum Tier: String {
        case fastest = "320"    // 0.32 s
        case balanced = "1120"  // 1.12 s

        var config: UnifiedConfig {
            switch self {
            case .fastest: UnifiedConfig(leftFrames: 70, chunkFrames: 2, rightFrames: 2)
            case .balanced: UnifiedConfig(leftFrames: 70, chunkFrames: 7, rightFrames: 7)
            }
        }
    }

    private let manager: StreamingUnifiedAsrManager
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                       channels: 1, interleaved: false)!

    /// Downloads the model on first use, into ~/Library/Application Support/FluidAudio/Models.
    init(tier: Tier = .fastest, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        manager = StreamingUnifiedAsrManager(config: tier.config)
        try await manager.loadModels(progressHandler: { progress($0.fractionCompleted) })
        // The first prediction is slow, so spend it on silence.
        _ = try await feed([Float](repeating: 0, count: Self.sampleRate))
        _ = try await finish()
        try await reset()
    }

    func reset() async throws { try await manager.reset() }

    /// Adds audio and returns the transcript so far.
    func feed(_ samples: [Float]) async throws -> String {
        if !samples.isEmpty,
           let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) {
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try await manager.appendAudio(buffer)
        }
        try await manager.processBufferedAudio()
        return await manager.getPartialTranscript()
    }

    /// Decodes what is left and returns the full transcript.
    func finish() async throws -> String { try await manager.finish() }
}
