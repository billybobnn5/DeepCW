import Accelerate
import Foundation

// Ported from web-deep-cw-decoder (const.ts, stft.ts, utils/spectrogramUtils.ts).
//
// Audio runs at 9600 Hz; the decode model expects 3200 Hz input, so its
// STFT params (fft 256, hop 48 @ 3200 Hz) are scaled by 3 to keep the same
// window/hop durations and 12.5 Hz bin resolution.
nonisolated enum CW {
    static let sampleRate = 9600.0
    static let fftLength = 768
    static let hopLength = 144
    static let outputTimeStride = 2
    static let outputHopLength = hopLength * outputTimeStride
    static let binResolution = sampleRate / Double(fftLength)

    static let decodableMinFreqHz = 400.0
    static let decodableMaxFreqHz = 1200.0
    static let defaultCenterFreqHz = ((decodableMinFreqHz + decodableMaxFreqHz) / 2).rounded()
    static let defaultBandwidthHz = decodableMaxFreqHz - decodableMinFreqHz

    static let totalBins = fftLength / 2 + 1
    static let startBin = Int(ceil(decodableMinFreqHz / binResolution))
    static let endBin = Int(floor(decodableMaxFreqHz / binResolution)) + 1
    static let croppedBins = endBin - startBin // 65, fixed by the model
    static let normalCenterBin = Int((Double(startBin + endBin - 1) / 2).rounded()) // bin 64 = 800 Hz
    static let centerPad = fftLength / 2

    // Input frames are center-padded, so output frame t is centered on t * outputHopLength.
    static func outputFrameCenterSample(_ frame: Double) -> Double {
        frame * Double(outputHopLength)
    }
}

/// A [1, 1, timeSteps, bins] float tensor ready to feed to the model.
nonisolated struct SpectrogramTensor {
    var data: [Float]
    var timeSteps: Int
    var bins: Int
}

/// Short-time Fourier transform with a periodic Hann window, matching stft.ts.
nonisolated final class STFT {
    let fftSize: Int
    let hopSize: Int
    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private var frameReal: [Float]
    private let zeros: [Float]
    private(set) var outReal: [Float]
    private(set) var outImag: [Float]

    init(fftSize: Int, hopSize: Int) {
        self.fftSize = fftSize
        self.hopSize = hopSize
        // 768 = 3 * 2^8, which vDSP's DFT supports directly.
        dft = try! vDSP.DiscreteFourierTransform(
            count: fftSize,
            direction: .forward,
            transformType: .complexComplex,
            ofType: Float.self
        )
        window = (0..<fftSize).map { i in
            Float(0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(fftSize))))
        }
        frameReal = [Float](repeating: 0, count: fftSize)
        zeros = [Float](repeating: 0, count: fftSize)
        outReal = [Float](repeating: 0, count: fftSize)
        outImag = [Float](repeating: 0, count: fftSize)
    }

    func frameCount(signalLength: Int) -> Int {
        signalLength < fftSize ? 0 : (signalLength - fftSize) / hopSize + 1
    }

    /// Calls `body(frameIndex, real, imag)` for each frame of the signal.
    func forEachSpectrum(
        _ signal: [Float],
        _ body: (Int, UnsafeBufferPointer<Float>, UnsafeBufferPointer<Float>) -> Void
    ) {
        let count = frameCount(signalLength: signal.count)
        signal.withUnsafeBufferPointer { signalPtr in
            for frameIndex in 0..<count {
                let start = frameIndex * hopSize
                let slice = UnsafeBufferPointer(rebasing: signalPtr[start..<(start + fftSize)])
                vDSP.multiply(slice, window, result: &frameReal)
                dft.transform(
                    inputReal: frameReal,
                    inputImaginary: zeros,
                    outputReal: &outReal,
                    outputImaginary: &outImag
                )
                outReal.withUnsafeBufferPointer { re in
                    outImag.withUnsafeBufferPointer { im in
                        body(frameIndex, re, im)
                    }
                }
            }
        }
    }
}

nonisolated enum SpectrogramBuilder {
    private static let noiseLevelQuantile = 0.9
    private static let noiseLevelRayleighFactor = Float(sqrt(-2 * log(1 - noiseLevelQuantile)))
    private static let noiseLevelMinRelativeToPeak: Float = 1e-3
    private static let noiseLevelMin: Float = 1e-5

    // Matches the model's "noise_q90_log1p" normalization. `noiseSource` lets
    // zero-filled bins be left out of the noise estimate.
    static func normalizeNoiseLog1p(_ spectrogram: inout [Float], noiseSource: [Float]) {
        guard !noiseSource.isEmpty else { return }
        let sorted = noiseSource.sorted()
        let quantileIndex = Int(floor(noiseLevelQuantile * Double(sorted.count - 1)))
        let noiseLevel = max(
            sorted[quantileIndex] / noiseLevelRayleighFactor,
            sorted[sorted.count - 1] * noiseLevelMinRelativeToPeak,
            noiseLevelMin
        )
        for i in spectrogram.indices {
            spectrogram[i] = log1p(spectrogram[i] / noiseLevel)
        }
    }

    // Reflect-pads like a centered STFT so frame t is centered on sample t * hopLength.
    static func centerPad(_ audio: [Float]) -> [Float]? {
        let pad = CW.centerPad
        guard audio.count > pad + 1 else { return nil }
        var padded = [Float](repeating: 0, count: audio.count + pad * 2)
        for i in 0..<pad {
            padded[i] = audio[pad - i]
            padded[pad + audio.count + i] = audio[audio.count - 2 - i]
        }
        padded.replaceSubrange(pad..<(pad + audio.count), with: audio)
        return padded
    }

    /// Extracts only `bandwidth` Hz around `targetFreq` and places it at 800 Hz
    /// (the model's center). All other bins are zero-filled for the 65-bin model.
    static func shiftedSpectrogram(
        audio: [Float],
        targetFreq: Double,
        bandwidth: Double,
        stft: STFT
    ) -> SpectrogramTensor? {
        guard let padded = centerPad(audio) else { return nil }
        let timeSteps = stft.frameCount(signalLength: padded.count)
        let bins = CW.croppedBins

        let targetBin = Int((targetFreq / CW.binResolution).rounded())
        let halfWidthBins = Int(ceil(bandwidth / 2 / CW.binResolution))
        let destCenterIdx = CW.normalCenterBin - CW.startBin

        var spectrogram = [Float](repeating: 0, count: timeSteps * bins)
        stft.forEachSpectrum(padded) { frameIndex, re, im in
            let offset = frameIndex * bins
            for d in -halfWidthBins...halfWidthBins {
                let srcBin = targetBin + d
                let destIdx = destCenterIdx + d
                if srcBin >= 0, srcBin < CW.totalBins, destIdx >= 0, destIdx < bins {
                    spectrogram[offset + destIdx] = (re[srcBin] * re[srcBin] + im[srcBin] * im[srcBin]).squareRoot()
                }
            }
        }

        let destStart = max(0, destCenterIdx - halfWidthBins)
        let destEnd = min(bins, destCenterIdx + halfWidthBins + 1)
        var populated: [Float] = []
        populated.reserveCapacity(timeSteps * (destEnd - destStart))
        for t in 0..<timeSteps {
            populated.append(contentsOf: spectrogram[(t * bins + destStart)..<(t * bins + destEnd)])
        }
        normalizeNoiseLog1p(&spectrogram, noiseSource: populated)

        return SpectrogramTensor(data: spectrogram, timeSteps: timeSteps, bins: bins)
    }
}
