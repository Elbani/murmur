import AVFoundation

/// Converts audio buffers of any format to 16 kHz mono samples.
final class SampleSink {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let lock = NSLock()
    private var samples: [Float] = []

    init(from input: AVAudioFormat) throws {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: Double(SpeechEngine.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output)
        else { throw MurmurError("Unsupported audio format.") }
        self.output = output
        self.converter = converter
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var supplied = false
        converter.convert(to: converted, error: nil) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard let data = converted.floatChannelData?[0] else { return }
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
        lock.unlock()
    }

    func samples(from start: Int = 0) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return Array(samples.dropFirst(start))
    }
}

/// Records the default microphone. A fresh engine each time picks up device changes.
final class Recorder {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    func start(onInterrupted: @escaping () -> Void) throws -> SampleSink {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MurmurError("No microphone found.") }
        let sink = try SampleSink(from: format)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in sink.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak engine] _ in
            if engine?.isRunning == false { onInterrupted() }
        }
        self.engine = engine
        return sink
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        observer = nil
    }
}

func loadSamples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let sink = try SampleSink(from: file.processingFormat)
    while file.framePosition < file.length {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else { break }
        try file.read(into: buffer)
        if buffer.frameLength == 0 { break }
        sink.append(buffer)
    }
    return sink.samples()
}
