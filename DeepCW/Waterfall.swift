import Accelerate
import CoreGraphics
import Observation

/// Scrolling spectrogram of the incoming audio, used to find and tune CW signals.
@Observable
final class Waterfall {
    static let rowCount = 160

    let minFreqHz: Double
    let maxFreqHz: Double

    /// The rendered waterfall, newest row at the top.
    private(set) var image: CGImage?

    @ObservationIgnored private let rows: WaterfallRows
    @ObservationIgnored private var floorDb: Float = -60

    init(minFreqHz: Double, maxFreqHz: Double) {
        self.minFreqHz = minFreqHz
        self.maxFreqHz = maxFreqHz
        rows = WaterfallRows(minFreqHz: minFreqHz, maxFreqHz: maxFreqHz, rowCount: Self.rowCount)
        weak let weakSelf = self
        rows.onChange = {
            Task { @MainActor in weakSelf?.redraw() }
        }
    }

    /// Adds 9600 Hz mono samples. Safe to call from the audio thread.
    nonisolated func append(_ samples: [Float]) {
        rows.append(samples)
    }

    func clear() {
        rows.clear()
        image = nil
    }

    private func redraw() {
        let (rows, width) = rows.snapshot()
        guard !rows.isEmpty else { return }

        // Track the noise floor so the display adapts to input level.
        let all = rows.flatMap { $0 }.sorted()
        let median = all[all.count / 2]
        floorDb = floorDb * 0.9 + median * 0.1
        let range: Float = 40

        let height = Self.rowCount
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for (y, row) in rows.enumerated() {
            for x in 0..<width {
                let level = min(max((row[x] - floorDb) / range, 0), 1)
                let (r, g, b) = Self.color(level)
                let p = (y * width + x) * 4
                pixels[p] = r
                pixels[p + 1] = g
                pixels[p + 2] = b
                pixels[p + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return }
        image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Dark blue → cyan → yellow → white.
    private static func color(_ level: Float) -> (UInt8, UInt8, UInt8) {
        let stops: [(Float, Float, Float)] = [
            (0.02, 0.03, 0.12), (0.0, 0.35, 0.65), (0.1, 0.8, 0.8), (0.95, 0.9, 0.2), (1, 1, 1),
        ]
        let scaled = level * Float(stops.count - 1)
        let i = min(Int(scaled), stops.count - 2)
        let t = scaled - Float(i)
        let (a, b) = (stops[i], stops[i + 1])
        func mix(_ x: Float, _ y: Float) -> UInt8 { UInt8((x + (y - x) * t) * 255) }
        return (mix(a.0, b.0), mix(a.1, b.1), mix(a.2, b.2))
    }
}

/// Turns audio into rows of per-bin power (dB). Fed from the audio thread.
nonisolated final class WaterfallRows: @unchecked Sendable {
    let minBin: Int
    let binCount: Int
    let rowCount: Int
    /// Called (at most once per pending redraw) when new rows are available.
    var onChange: (@Sendable () -> Void)?

    private let lock = NSLock()
    private let stft = STFT(fftSize: CW.fftLength, hopSize: CW.fftLength)
    private var samples: [Float] = []
    private var rows: [[Float]] = []
    private var changeNotified = false

    init(minFreqHz: Double, maxFreqHz: Double, rowCount: Int) {
        minBin = Int(ceil(minFreqHz / CW.binResolution))
        binCount = Int(floor(maxFreqHz / CW.binResolution)) - minBin + 1
        self.rowCount = rowCount
    }

    func append(_ newSamples: [Float]) {
        let notify: Bool = lock.withLock {
            samples.append(contentsOf: newSamples)
            // One row per 80 ms of audio.
            while samples.count >= CW.fftLength {
                let frame = Array(samples[0..<CW.fftLength])
                samples.removeFirst(CW.fftLength)
                stft.forEachSpectrum(frame) { _, re, im in
                    let row = (0..<binCount).map { i in
                        let bin = minBin + i
                        return 10 * log10(re[bin] * re[bin] + im[bin] * im[bin] + 1e-12)
                    }
                    rows.insert(row, at: 0)
                }
            }
            if rows.count > rowCount { rows.removeLast(rows.count - rowCount) }
            guard !changeNotified else { return false }
            changeNotified = true
            return true
        }
        if notify { onChange?() }
    }

    func snapshot() -> (rows: [[Float]], binCount: Int) {
        lock.withLock {
            changeNotified = false
            return (rows, binCount)
        }
    }

    func clear() {
        lock.withLock { rows = [] }
    }
}
