import Foundation

// Ported from web-deep-cw-decoder (const.ts ENGLISH_CONFIG, utils/textDecoder.ts).

nonisolated struct WordSpaceSpan {
    var startFrame: Int
    var endFrame: Int
}

nonisolated struct CharacterSpan {
    var char: Character
    var startFrame: Int
    var endFrame: Int
}

nonisolated struct DecodedPrediction {
    var plainText: String
    var wordSpaceSpans: [WordSpaceSpan]
    var characterSpans: [CharacterSpan]
}

nonisolated enum CTCDecoder {
    static let vocabulary: [Character] = Array(",./0123456789?ABCDEFGHIJKLMNOPQRSTUVWXYZ ")
    static let blankIndex = 41
    static let spaceIndex = vocabulary.firstIndex(of: " ")!

    /// Greedy argmax over each frame of [timeSteps, numClasses] log-probabilities.
    static func predictionIndices(_ logProbs: [Float], timeSteps: Int, numClasses: Int) -> [Int] {
        (0..<timeSteps).map { t in
            let offset = t * numClasses
            var maxIndex = 0
            var maxValue = -Float.infinity
            for c in 0..<numClasses where logProbs[offset + c] > maxValue {
                maxValue = logProbs[offset + c]
                maxIndex = c
            }
            return maxIndex
        }
    }

    static func decode(_ indices: [Int]) -> DecodedPrediction {
        DecodedPrediction(
            plainText: String(characterSpans(indices).map(\.char)),
            wordSpaceSpans: wordSpaceSpans(indices),
            characterSpans: characterSpans(indices)
        )
    }

    private static func wordSpaceSpans(_ indices: [Int]) -> [WordSpaceSpan] {
        var spans: [WordSpaceSpan] = []
        var currentStart = -1
        for (frame, index) in indices.enumerated() {
            if index == spaceIndex {
                if currentStart < 0 { currentStart = frame }
                continue
            }
            if currentStart >= 0 {
                spans.append(WordSpaceSpan(startFrame: currentStart, endFrame: frame - 1))
                currentStart = -1
            }
        }
        if currentStart >= 0 {
            spans.append(WordSpaceSpan(startFrame: currentStart, endFrame: indices.count - 1))
        }
        return spans
    }

    /// CTC collapse: drop blanks and merge repeats, remembering which frames each character spans.
    private static func characterSpans(_ indices: [Int]) -> [CharacterSpan] {
        var spans: [CharacterSpan] = []
        var previousIndex: Int?
        var activeSpan = -1
        for (frame, index) in indices.enumerated() {
            if index == blankIndex {
                previousIndex = nil
                activeSpan = -1
                continue
            }
            if index == previousIndex {
                if activeSpan >= 0 { spans[activeSpan].endFrame = frame }
                continue
            }
            previousIndex = index
            guard index < vocabulary.count else {
                activeSpan = -1
                continue
            }
            spans.append(CharacterSpan(char: vocabulary[index], startFrame: frame, endFrame: frame))
            activeSpan = spans.count - 1
        }
        return spans
    }
}
