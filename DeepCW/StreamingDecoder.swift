import Foundation

/// Continuously decodes incoming audio, committing text at word gaps.
/// Ported from web-deep-cw-decoder hooks/useStreamingDecode.ts.
///
/// Audio accumulates in a pending buffer. About once a second the decoder runs
/// the model over the pending audio (up to 30 s) and reports the result as
/// provisional text. When the model finds a word space far enough from the
/// end of the buffer, the text before it is committed and that audio dropped.
nonisolated final class StreamingDecoder: @unchecked Sendable {
    enum Event {
        /// Provisional text for the audio not yet committed. May change on the next pass.
        case pending(String)
        /// Final text for a span of audio. The pending text is now empty.
        case commit(String)
        case error(String)
    }

    private static let maxSegmentSamples = Int(30 * CW.sampleRate)
    private static let tailGuardSamples = Int(1.25 * CW.sampleRate)
    private static let minPendingSamples = Int(2 * CW.sampleRate)
    private static let minConfirmedSamples = Int(2 * CW.sampleRate)
    private static let analysisMinInterval: TimeInterval = 1.0

    private let model: CWModel
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var pendingSamples: [Float] = []
    private var version = 0
    private var centerFreq = CW.defaultCenterFreqHz
    private var bandwidth = CW.defaultBandwidthHz
    private var running = false
    // Bumped on every start so a decode thread from a previous run exits.
    private var generation = 0

    init(model: CWModel, onEvent: @escaping @Sendable (Event) -> Void) {
        self.model = model
        self.onEvent = onEvent
    }

    func append(_ samples: [Float]) {
        lock.withLock {
            guard running else { return }
            pendingSamples.append(contentsOf: samples)
            version += 1
        }
    }

    func setFilter(centerFreq: Double, bandwidth: Double) {
        lock.withLock {
            self.centerFreq = centerFreq
            self.bandwidth = bandwidth
        }
    }

    func start() {
        lock.withLock {
            guard !running else { return }
            running = true
            generation += 1
            pendingSamples = []
            version += 1
            let generation = generation
            let thread = Thread { [weak self] in self?.decodeLoop(generation: generation) }
            thread.name = "DeepCW decode"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    func stop() {
        lock.withLock {
            running = false
            pendingSamples = []
            version += 1
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.withLock { running && self.generation == generation }
    }

    private func decodeLoop(generation: Int) {
        var lastVersion = -1
        var lastInferenceAt: Date?

        while isCurrent(generation) {
            if let lastInferenceAt {
                let wait = Self.analysisMinInterval - Date().timeIntervalSince(lastInferenceAt)
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            }

            let (snapshot, snapshotVersion, centerFreq, bandwidth) = lock.withLock {
                (pendingSamples, version, self.centerFreq, self.bandwidth)
            }
            if snapshotVersion == lastVersion {
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            lastVersion = snapshotVersion

            if snapshot.count < Self.minPendingSamples {
                onEvent(.pending(""))
                continue
            }

            let analysisLength = min(snapshot.count, Self.maxSegmentSamples)
            let analysisAudio = Array(snapshot[0..<analysisLength])
            let reachedMaxSegment = snapshot.count >= Self.maxSegmentSamples

            do {
                lastInferenceAt = Date()
                let result = try model.decode(audio: analysisAudio, centerFreq: centerFreq, bandwidth: bandwidth)
                guard isCurrent(generation) else { return }
                onEvent(.pending(Self.normalize(result.plainText)))

                let splitPoint = Self.confirmedSplitPoint(result.wordSpaceSpans, analysisLength: analysisLength)
                    ?? (reachedMaxSegment
                        ? Self.confirmedSplitPoint(result.wordSpaceSpans, analysisLength: analysisLength, allowNearEnd: true)
                        : nil)
                guard let confirmedLength = splitPoint?.sample ?? (reachedMaxSegment ? Self.maxSegmentSamples : nil),
                      confirmedLength >= Self.minConfirmedSamples
                else { continue }

                let committedText: String
                if let splitPoint {
                    let chars = result.characterSpans.filter { $0.endFrame <= splitPoint.endFrame }.map(\.char)
                    committedText = Self.normalize(String(chars))
                } else {
                    let confirmedAudio = Array(analysisAudio[0..<confirmedLength])
                    committedText = Self.normalize(
                        try model.decode(audio: confirmedAudio, centerFreq: centerFreq, bandwidth: bandwidth).plainText
                    )
                }
                guard isCurrent(generation) else { return }
                onEvent(.commit(committedText))

                lock.withLock {
                    guard self.generation == generation else { return }
                    pendingSamples.removeFirst(min(confirmedLength, pendingSamples.count))
                    version += 1
                }
            } catch {
                onEvent(.error(error.localizedDescription))
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private struct SplitPoint {
        var sample: Int
        var endFrame: Int
    }

    /// The last word space whose midpoint is safely inside the analysed audio.
    private static func confirmedSplitPoint(
        _ spans: [WordSpaceSpan],
        analysisLength: Int,
        allowNearEnd: Bool = false
    ) -> SplitPoint? {
        let maxCommittedSample = allowNearEnd
            ? analysisLength
            : max(minConfirmedSamples, analysisLength - tailGuardSamples)

        for span in spans.reversed() {
            let midFrame = Double(span.startFrame + span.endFrame) / 2
            let splitSample = Int(CW.outputFrameCenterSample(midFrame).rounded())
            if splitSample >= minConfirmedSamples && splitSample <= maxCommittedSample {
                return SplitPoint(sample: splitSample, endFrame: span.endFrame)
            }
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
