//
//  TextChunker.swift
//  Aranyak
//
//  Splits a note into coherent passages for embedding. Sentences (via
//  NLTokenizer) are greedily packed into ~480-char chunks with a 1-sentence
//  overlap so context isn't lost across boundaries. The title is prepended so
//  its terms are captured in the first chunk.
//

import Foundation
import NaturalLanguage

struct TextChunk {
    let order: Int
    let text: String
}

enum TextChunker {
    static func chunks(
        title: String,
        body: String,
        maxCharacters: Int = 480,
        overlapSentences: Int = 1
    ) -> [TextChunk] {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = trimmedTitle.isEmpty ? body : "\(trimmedTitle). \(body)"

        let sentences = self.sentences(in: combined)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !sentences.isEmpty else {
            let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [TextChunk(order: 0, text: trimmed)]
        }

        var chunks: [TextChunk] = []
        var current: [String] = []
        var currentLength = 0
        var order = 0

        for sentence in sentences {
            if currentLength + sentence.count > maxCharacters, !current.isEmpty {
                chunks.append(TextChunk(order: order, text: current.joined(separator: " ")))
                order += 1
                current = Array(current.suffix(overlapSentences))
                currentLength = current.reduce(0) { $0 + $1.count }
            }
            current.append(sentence)
            currentLength += sentence.count
        }

        if !current.isEmpty {
            chunks.append(TextChunk(order: order, text: current.joined(separator: " ")))
        }
        return chunks
    }

    private static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            result.append(String(text[range]))
            return true
        }
        return result
    }
}
