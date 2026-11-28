import Foundation
import AppCore

// MARK: - Multi-Byte Safe UTF-8 Token Decoder (Prevents broken Cyrillic RU/KK characters across BPE splits)

public struct UTF8ByteAccumulator: Sendable {
    private var pendingBytes: [UInt8] = []

    public init() {}

    public mutating func append(_ rawBytes: [UInt8]) -> String {
        guard !rawBytes.isEmpty else { return "" }
        pendingBytes.append(contentsOf: rawBytes)

        // Find longest prefix of pendingBytes that forms complete UTF-8 scalar sequences
        let validLength = completeUTF8PrefixLength(pendingBytes)
        guard validLength > 0 else {
            // Protect against malformed sequences longer than 4 bytes
            if pendingBytes.count > 8 {
                let fallback = String(decoding: pendingBytes, as: UTF8.self)
                pendingBytes.removeAll(keepingCapacity: true)
                return fallback
            }
            return ""
        }

        let completeSlice = pendingBytes[0..<validLength]
        let decoded = String(decoding: completeSlice, as: UTF8.self)
        pendingBytes.removeFirst(validLength)
        return decoded
    }

    public mutating func flushRemaining() -> String {
        guard !pendingBytes.isEmpty else { return "" }
        let text = String(decoding: pendingBytes, as: UTF8.self)
        pendingBytes.removeAll()
        return text
    }

    private func completeUTF8PrefixLength(_ bytes: [UInt8]) -> Int {
        let count = bytes.count
        guard count > 0 else { return 0 }

        // Inspect up to the last 3 bytes for an incomplete leading byte
        let tailCheckLimit = min(count, 4)
        for backOffset in 1...tailCheckLimit {
            let idx = count - backOffset
            let b = bytes[idx]
            if (b & 0b1000_0000) == 0 {
                // Single-byte ASCII at `idx`; if it's the last byte, all bytes are complete
                return backOffset == 1 ? count : count
            } else if (b & 0b1100_0000) == 0b1000_0000 {
                // Continuation byte — keep scanning backward to find its lead byte
                continue
            } else {
                // Found a multi-byte UTF-8 lead byte at `idx`
                let expectedSeqLen: Int
                if (b & 0b1110_0000) == 0b1100_0000 {
                    expectedSeqLen = 2
                } else if (b & 0b1111_0000) == 0b1110_0000 {
                    expectedSeqLen = 3
                } else if (b & 0b1111_1000) == 0b1111_0000 {
                    expectedSeqLen = 4
                } else {
                    return count
                }
                if backOffset < expectedSeqLen {
                    // Sequence starting at `idx` is still waiting for continuation bytes from the next token!
                    return idx
                } else {
                    return count
                }
            }
        }
        return count
    }
}

// MARK: - Real-Time `<think>...</think>` Stream Parser

public struct ReasoningStreamParser: Sendable {
    private enum State {
        case initial
        case insideThink
        case outsideAnswer
    }

    private var state: State
    private var buffer: String = ""
    public private(set) var reasoningStartedAt: Date?
    public private(set) var reasoningFinishedAt: Date?

    public init(startsInsideThink: Bool) {
        if startsInsideThink {
            self.state = .insideThink
            self.reasoningStartedAt = Date()
        } else {
            self.state = .initial
        }
    }

    public enum EmittedChunk: Sendable, Equatable {
        case reasoning(String)
        case answer(String)
    }

    public mutating func feed(_ piece: String) -> [EmittedChunk] {
        guard !piece.isEmpty else { return [] }
        buffer += piece
        var output: [EmittedChunk] = []

        switch state {
        case .initial:
            let trimmedLeading = buffer.drop(while: { $0.isWhitespace })
            if trimmedLeading.isEmpty {
                return []
            }
            if trimmedLeading.hasPrefix("<think>") {
                state = .insideThink
                reasoningStartedAt = Date()
                let afterTag = trimmedLeading.dropFirst("<think>".count)
                buffer = String(afterTag.drop(while: { $0 == "\n" }))
                output.append(contentsOf: drainInsideThink())
            } else if "<think>".hasPrefix(trimmedLeading) {
                // Partial `<think` prefix — wait for next token
                return []
            } else {
                state = .outsideAnswer
                let chunk = buffer
                buffer = ""
                output.append(.answer(chunk))
            }

        case .insideThink:
            output.append(contentsOf: drainInsideThink())

        case .outsideAnswer:
            let chunk = buffer
            buffer = ""
            output.append(.answer(chunk))
        }

        return output
    }

    public mutating func finish() -> [EmittedChunk] {
        guard !buffer.isEmpty else { return [] }
        let rest = buffer
        buffer = ""
        switch state {
        case .insideThink:
            if reasoningFinishedAt == nil { reasoningFinishedAt = Date() }
            return [.reasoning(rest)]
        case .initial, .outsideAnswer:
            return [.answer(rest)]
        }
    }

    public var reasoningDurationSeconds: Double? {
        guard let start = reasoningStartedAt else { return nil }
        let end = reasoningFinishedAt ?? Date()
        return max(0.05, end.timeIntervalSince(start))
    }

    private mutating func drainInsideThink() -> [EmittedChunk] {
        let closeTag = "</think>"
        if let closeRange = buffer.range(of: closeTag) {
            let thoughtPart = String(buffer[..<closeRange.lowerBound])
            let afterClose = String(buffer[closeRange.upperBound...]).drop(while: { $0 == "\n" })
            buffer = ""
            state = .outsideAnswer
            reasoningFinishedAt = Date()

            var chunks: [EmittedChunk] = []
            if !thoughtPart.isEmpty {
                chunks.append(.reasoning(thoughtPart))
            }
            if !afterClose.isEmpty {
                chunks.append(.answer(String(afterClose)))
            }
            return chunks
        }

        // Hold back up to 8 characters in case `</think>` is split across tokens
        if buffer.count > closeTag.count {
            let safeIndex = buffer.index(buffer.endIndex, offsetBy: -closeTag.count)
            let emitPart = String(buffer[..<safeIndex])
            buffer = String(buffer[safeIndex...])
            return emitPart.isEmpty ? [] : [.reasoning(emitPart)]
        }
        return []
    }
}

// MARK: - Model-Specific Prompt Template Formatter

public enum ChatPromptFormatter {
    /// Formats structured conversation turns into exact tokenizer prompt syntax, including `"Continue answer"` prefill if last turn is assistant.
    public static func format(
        turns: [PromptTurn],
        style: ChatTemplateStyle,
        forceReasoningPrefix: Bool
    ) -> (prompt: String, prefilledInsideThink: Bool, stopSequences: [String]) {
        let isContinuation = turns.last?.role == .assistant

        switch style {
        case .deepSeekR1:
            var out = ""
            let systemText = turns.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
            if !systemText.isEmpty {
                out += systemText + "\n"
            }
            for (idx, turn) in turns.enumerated() where turn.role != .system {
                let isLast = (idx == turns.count - 1)
                switch turn.role {
                case .user:
                    out += "<｜User｜>\(turn.content)"
                case .assistant:
                    if isLast && isContinuation {
                        out += "<｜Assistant｜>\(turn.content)"
                    } else {
                        out += "<｜Assistant｜>\(turn.content)<｜end▁of▁sentence｜>"
                    }
                case .system:
                    break
                }
            }
            if !isContinuation {
                if forceReasoningPrefix {
                    out += "<｜Assistant｜><think>\n"
                    return (out, true, ["<｜end▁of▁sentence｜>", "<｜User｜>"])
                } else {
                    out += "<｜Assistant｜>"
                }
            }
            return (out, false, ["<｜end▁of▁sentence｜>", "<｜User｜>"])

        case .chatML:
            var out = ""
            for (idx, turn) in turns.enumerated() {
                let isLast = (idx == turns.count - 1)
                let roleName = turn.role.rawValue
                if isLast && isContinuation {
                    out += "<|im_start|>assistant\n\(turn.content)"
                } else {
                    out += "<|im_start|>\(roleName)\n\(turn.content)<|im_end|>\n"
                }
            }
            if !isContinuation {
                if forceReasoningPrefix {
                    out += "<|im_start|>assistant\n<think>\n"
                    return (out, true, ["<|im_end|>", "<|endoftext|>"])
                } else {
                    out += "<|im_start|>assistant\n"
                }
            }
            return (out, false, ["<|im_end|>", "<|endoftext|>"])

        case .llama3:
            var out = "<|begin_of_text|>"
            for (idx, turn) in turns.enumerated() {
                let isLast = (idx == turns.count - 1)
                if isLast && isContinuation {
                    out += "<|start_header_id|>assistant<|end_header_id|>\n\n\(turn.content)"
                } else {
                    out += "<|start_header_id|>\(turn.role.rawValue)<|end_header_id|>\n\n\(turn.content)<|eot_id|>"
                }
            }
            if !isContinuation {
                out += "<|start_header_id|>assistant<|end_header_id|>\n\n"
            }
            return (out, false, ["<|eot_id|>", "<|end_of_text|>"])

        case .gemma:
            var out = ""
            let systemText = turns.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
            var injectedSystem = false
            for (idx, turn) in turns.enumerated() where turn.role != .system {
                let isLast = (idx == turns.count - 1)
                if turn.role == .user {
                    let body = (!injectedSystem && !systemText.isEmpty) ? "\(systemText)\n\n\(turn.content)" : turn.content
                    injectedSystem = true
                    out += "<start_of_turn>user\n\(body)<end_of_turn>\n"
                } else if turn.role == .assistant {
                    if isLast && isContinuation {
                        out += "<start_of_turn>model\n\(turn.content)"
                    } else {
                        out += "<start_of_turn>model\n\(turn.content)<end_of_turn>\n"
                    }
                }
            }
            if !isContinuation {
                out += "<start_of_turn>model\n"
            }
            return (out, false, ["<end_of_turn>", "<eos>"])

        case .phi:
            var out = ""
            for (idx, turn) in turns.enumerated() {
                let isLast = (idx == turns.count - 1)
                if isLast && isContinuation {
                    out += "<|assistant|>\n\(turn.content)"
                } else {
                    out += "<|\(turn.role.rawValue)|>\n\(turn.content)<|end|>\n"
                }
            }
            if !isContinuation {
                out += "<|assistant|>\n"
            }
            return (out, false, ["<|end|>", "<|endoftext|>"])
        }
    }
}
