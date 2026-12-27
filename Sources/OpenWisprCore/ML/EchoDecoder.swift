import Foundation
import MLX
import MLXLMCommon

/// Greedy decoding for text that mostly repeats its input, which dictation cleanup does.
///
/// Each step guesses the next few tokens from the spoken words and checks them in one model
/// call, so a run of unchanged words costs one step instead of one per token. Every token is
/// still the model's own top choice; a wrong guess is thrown away.
/// The prompt cache stays between calls, so the unchanged start of the prompt is not read again.
///
/// Not thread-safe: use it only inside `ModelContainer.perform`, which runs one call at a time.
final class EchoDecoder: @unchecked Sendable {
    static let draftSizes = 4...16

    private var cache: [KVCache] = []
    /// The tokens `cache` holds. Empty means the cache must not be reused.
    private var cached: [Int] = []

    func generate(prompt: [Int], source: [Int], maxTokens: Int, context: ModelContext) throws -> [Int] {
        guard let last = prompt.last, maxTokens > 0 else { return [] }
        try Task.checkCancellation() // Before the cache changes, so the next call can still reuse it.
        let shared = min(zip(cached, prompt).prefix { $0 == $1 }.count, prompt.count - 1)
        if cached.isEmpty {
            cache = context.model.newCache(parameters: nil)
        } else {
            rewind(cached.count - shared)
        }
        cached = [] // Stays empty if this call throws, so a half-filled cache is never reused.

        if shared < prompt.count - 1 {
            _ = context.model(Self.batch(prompt[shared..<(prompt.count - 1)]), cache: cache)
            eval(cache.flatMap(\.state))
        }

        let stops = context.configuration.eosTokenIds.union([context.tokenizer.eosTokenId].compactMap { $0 })
        var held = Array(prompt.dropLast())
        var output: [Int] = []
        var next = last
        var position = 0
        var draftSize = Self.draftSizes.lowerBound
        while output.count < maxTokens {
            try Task.checkCancellation()
            let draft: [Int]
            (draft, position) = Self.draft(after: output, in: source, from: position, size: draftSize)
            let logits = context.model(Self.batch([next] + draft), cache: cache)
            let choices = argMax(logits, axis: -1).asType(.int32).reshaped(-1).asArray(Int32.self).map(Int.init)
            let accepted = zip(draft, choices).prefix { $0 == $1 }.count
            rewind(draft.count - accepted)
            // Guess further while the guesses hold; wrong ones cost time.
            draftSize = accepted == draft.count ? draftSize * 2 : accepted + 2
            draftSize = min(max(draftSize, Self.draftSizes.lowerBound), Self.draftSizes.upperBound)
            held += [next] + draft.prefix(accepted)

            let fresh = choices[...accepted]
            let end = fresh.firstIndex(where: stops.contains) ?? fresh.endIndex
            output += fresh[..<end]
            if end < fresh.endIndex { break }
            next = choices[accepted]
        }
        cached = held
        return Array(output.prefix(maxTokens))
    }

    /// The source tokens that probably follow `output`, and where in `source` they start.
    /// Looks forward for the last three, two or one tokens written, so skipped filler words
    /// do not stop the guessing.
    static func draft(after output: [Int], in source: [Int], from position: Int, size: Int) -> (tokens: [Int], position: Int) {
        guard !output.isEmpty else { return (Array(source.prefix(size)), 0) }
        for length in stride(from: min(3, output.count), through: 1, by: -1) {
            let tail = output.suffix(length)
            // Start a little before the last match: the tail may already lie behind it.
            var start = max(0, position - length)
            while start + length <= source.count {
                if source[start..<(start + length)].elementsEqual(tail) {
                    let found = start + length
                    return (Array(source[found...].prefix(size)), found)
                }
                start += 1
            }
        }
        return ([], position)
    }

    private func rewind(_ count: Int) {
        guard count > 0 else { return }
        // `trimPromptCache` trims only the first layer in this library version.
        for layer in cache { layer.trim(count) }
    }

    private static func batch(_ tokens: some Sequence<Int>) -> MLXArray {
        MLXArray(tokens.map(Int32.init)).expandedDimensions(axis: 0)
    }
}
