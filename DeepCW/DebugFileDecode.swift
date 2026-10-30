#if DEBUG
import AVFoundation

/// Debug aid: `DEEPCW_DECODE_WAV=/path/to/file.wav` decodes the file through the
/// same streaming pipeline as live audio, prints the text, and exits.
enum DebugFileDecode {
    static func runIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["DEEPCW_DECODE_WAV"] else { return }
        let centerFreq = ProcessInfo.processInfo.environment["DEEPCW_FREQ"].flatMap(Double.init) ?? CW.defaultCenterFreqHz
        do {
            let samples = try readMono9600(URL(fileURLWithPath: path))
            let model = try CWModel()
            let done = DispatchSemaphore(value: 0)
            let decoder = StreamingDecoder(model: model) { event in
                switch event {
                case .commit(let text): print("COMMIT: \(text)")
                case .pending(let text) where !text.isEmpty: print("pending: \(text)")
                case .error(let message): print("ERROR: \(message)")
                default: break
                }
            }
            decoder.setFilter(centerFreq: centerFreq, bandwidth: CW.defaultBandwidthHz)
            decoder.start()
            decoder.append(samples)
            // Trailing silence lets the decoder commit the final words.
            decoder.append([Float](repeating: 0, count: Int(3 * CW.sampleRate)))
            _ = done.wait(timeout: .now() + 12)
            decoder.stop()
        } catch {
            print("ERROR: \(error)")
        }
        exit(0)
    }

    private static func readMono9600(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CW.sampleRate, channels: 1, interleaved: false)!
        let converter = AVAudioConverter(from: file.processingFormat, to: output)!
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(file.length) * CW.sampleRate / file.processingFormat.sampleRate) + 1024
        let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity)!
        var consumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: converted.floatChannelData![0], count: Int(converted.frameLength)))
    }
}
#endif
