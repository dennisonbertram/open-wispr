import Foundation
import MLX
import MLXLMCommon

/// Greedy decoding in small steps, each short enough to make another caller wait without being noticed:
/// first the prompt a few tokens at a time, then one new token at a time.
///
/// Not thread-safe: use it only inside `ModelContainer.perform`.
final class SteppedDecoder: @unchecked Sendable {
    private static let promptStep = 256

    private var cache: [KVCache] = []
    private var prompt: [Int] = []
    private var read = 0
    private(set) var output: [Int] = []

    func start(prompt: [Int], context: ModelContext) {
        self.prompt = prompt
        cache = context.model.newCache(parameters: nil)
    }

    /// True when the reply is complete.
    func step(maxTokens: Int, context: ModelContext) -> Bool {
        guard !prompt.isEmpty, output.count < maxTokens else { return true }
        // All but the last token of the prompt only fill the cache.
        if read < prompt.count - 1 {
            let end = min(read + Self.promptStep, prompt.count - 1)
            _ = context.model(Self.batch(prompt[read..<end]), cache: cache)
            eval(cache.flatMap(\.state))
            read = end
            return false
        }
        let logits = context.model(Self.batch([output.last ?? prompt[prompt.count - 1]]), cache: cache)
        let next = Int(argMax(logits[0, -1], axis: -1).item(Int32.self))
        let stops = context.configuration.eosTokenIds.union([context.tokenizer.eosTokenId].compactMap { $0 })
        if stops.contains(next) { return true }
        output.append(next)
        return false
    }

    private static func batch(_ tokens: some Sequence<Int>) -> MLXArray {
        MLXArray(tokens.map(Int32.init)).expandedDimensions(axis: 0)
    }
}
