import Foundation
import OnnxRuntimeBindings

/// Runs the DeepCW English ONNX model (ported from workers/inferenceWorker.ts).
/// Not thread-safe: use from a single decode thread.
nonisolated final class CWModel {
    enum ModelError: LocalizedError {
        case missingModel
        case badOutput

        var errorDescription: String? {
            switch self {
            case .missingModel: "model_en.onnx is missing from the app bundle."
            case .badOutput: "Unexpected output from the decode model."
            }
        }
    }

    private let env: ORTEnv
    private let session: ORTSession
    private let inputName: String
    private let outputName: String
    private let stft = STFT(fftSize: CW.fftLength, hopSize: CW.hopLength)

    init() throws {
        guard let path = Bundle.main.path(forResource: "model_en", ofType: "onnx") else {
            throw ModelError.missingModel
        }
        env = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        try options.setGraphOptimizationLevel(.all)
        try options.setIntraOpNumThreads(2)
        session = try ORTSession(env: env, modelPath: path, sessionOptions: options)
        inputName = try session.inputNames().first ?? "spectrogram"
        outputName = try session.outputNames().first ?? "log_probs"
    }

    /// Decodes `audio` (mono, 9600 Hz) listening to `bandwidth` Hz around `centerFreq`.
    func decode(audio: [Float], centerFreq: Double, bandwidth: Double) throws -> DecodedPrediction {
        guard let input = SpectrogramBuilder.shiftedSpectrogram(
            audio: audio,
            targetFreq: centerFreq,
            bandwidth: bandwidth,
            stft: stft
        ) else {
            return DecodedPrediction(plainText: "", wordSpaceSpans: [], characterSpans: [])
        }

        let inputData = input.data.withUnsafeBufferPointer { NSMutableData(data: Data(buffer: $0)) }
        let shape: [NSNumber] = [1, 1, NSNumber(value: input.timeSteps), NSNumber(value: input.bins)]
        let tensor = try ORTValue(tensorData: inputData, elementType: .float, shape: shape)

        let outputs = try session.run(
            withInputs: [inputName: tensor],
            outputNames: [outputName],
            runOptions: nil
        )
        guard let output = outputs[outputName] else { throw ModelError.badOutput }

        let dims = try output.tensorTypeAndShapeInfo().shape.map(\.intValue)
        guard dims.count == 3 else { throw ModelError.badOutput }
        let (timeSteps, numClasses) = (dims[1], dims[2])

        let raw = try output.tensorData() as Data
        let logProbs = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard logProbs.count >= timeSteps * numClasses else { throw ModelError.badOutput }

        let indices = CTCDecoder.predictionIndices(logProbs, timeSteps: timeSteps, numClasses: numClasses)
        return CTCDecoder.decode(indices)
    }
}
