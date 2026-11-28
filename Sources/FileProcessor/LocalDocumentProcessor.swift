import Foundation
import zlib
#if canImport(PDFKit)
import PDFKit
#endif
import AppCore

/// Local Document & Source Code Processor (Section 10 & 14).
/// Extracts text & metadata locally from PDF, DOCX, TXT, JSON, CSV, Markdown, Swift, Python, JS/TS, C/C++ and other code files.
public final class LocalDocumentProcessor: Sendable {
    public static let maxAllowedFileBytes: Int64 = 35 * 1024 * 1024 // 35 MB local safety limit

    public init() {}

    public static let supportedExtensions: Set<String> = [
        "pdf", "docx", "txt", "md", "markdown", "json", "csv", "tsv",
        "swift", "py", "js", "ts", "tsx", "jsx", "c", "cpp", "cc", "h", "hpp",
        "rs", "go", "kt", "java", "sql", "yaml", "yml", "xml", "html", "css", "sh", "toml"
    ]

    public func processFile(at url: URL) throws -> FileAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw NovaSeekError.fileProcessingFailed("Ошибка чтения файла «\(url.lastPathComponent)»: \(error.localizedDescription)")
        }

        return try processData(data, fileName: url.lastPathComponent)
    }

    public func processData(_ data: Data, fileName: String) throws -> FileAttachment {
        let byteSize = Int64(data.count)
        guard byteSize <= Self.maxAllowedFileBytes else {
            throw NovaSeekError.fileTooLarge(maxMB: Int(Self.maxAllowedFileBytes / (1024 * 1024)))
        }
        guard byteSize > 0 else {
            throw NovaSeekError.fileProcessingFailed("Файл «\(fileName)» пуст.")
        }

        let ext = (fileName as NSString).pathExtension.lowercased()
        let extractedText: String
        let structureSummary: String
        let mimeType: String

        switch ext {
        case "pdf":
            mimeType = "application/pdf"
            (extractedText, structureSummary) = try extractPDF(data: data, fileName: fileName)
        case "docx":
            mimeType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            (extractedText, structureSummary) = try extractDOCX(data: data)
        case "json":
            mimeType = "application/json"
            (extractedText, structureSummary) = try extractJSON(data: data)
        case "csv", "tsv":
            mimeType = ext == "csv" ? "text/csv" : "text/tab-separated-values"
            (extractedText, structureSummary) = try extractCSV(data: data, separator: ext == "tsv" ? "\t" : ",")
        default:
            mimeType = "text/plain"
            (extractedText, structureSummary) = try extractPlainTextOrCode(data: data, ext: ext)
        }

        // Approximate BPE token count (Cyrillic averages ~2.2 chars/token, ASCII code ~3.6 chars/token)
        let estimatedTokens = max(1, Int(Double(extractedText.count) / 3.0))

        return FileAttachment(
            fileName: fileName,
            fileExtension: ext.isEmpty ? "txt" : ext,
            mimeType: mimeType,
            byteSize: byteSize,
            extractedText: extractedText,
            structureSummary: structureSummary,
            estimatedTokens: estimatedTokens
        )
    }

    /// Builds a context-budgeted representation of attached documents (supports single Q&A, summarization & multi-file comparison).
    public func buildAttachmentPromptBlock(
        attachments: [FileAttachment],
        query: String,
        maxCharacterBudget: Int
    ) -> String? {
        guard !attachments.isEmpty, maxCharacterBudget > 400 else { return nil }
        let perFileBudget = max(400, maxCharacterBudget / attachments.count)

        var sections: [String] = []
        for (index, file) in attachments.enumerated() {
            let excerpt: String
            if file.extractedText.count <= perFileBudget {
                excerpt = file.extractedText
            } else {
                excerpt = selectMostRelevantPassages(
                    fullText: file.extractedText,
                    query: query,
                    charBudget: perFileBudget
                )
            }

            sections.append("""
            === ДОКУМЕНТ #\(index + 1): \(file.fileName) (\(file.structureSummary)) ===
            \(excerpt)
            === КОНЕЦ ДОКУМЕНТА #\(index + 1) ===
            """)
        }

        return sections.joined(separator: "\n\n")
    }

    // MARK: - Format Extractors

    private func extractPDF(data: Data, fileName: String) throws -> (String, String) {
        // Verify %PDF- magic header
        let header = String(decoding: data.prefix(5), as: UTF8.self)
        guard header == "%PDF-" else {
            throw NovaSeekError.fileProcessingFailed("Файл «\(fileName)» не является корректным PDF-документом.")
        }

        #if canImport(PDFKit)
        guard let document = PDFDocument(data: data) else {
            throw NovaSeekError.fileProcessingFailed("Не удалось открыть PDF «\(fileName)».")
        }
        let pageCount = document.pageCount
        var pagesText: [String] = []
        pagesText.reserveCapacity(pageCount)
        for i in 0..<pageCount {
            if let page = document.page(at: i),
               let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                pagesText.append("[Страница \(i + 1)]\n\(text)")
            }
        }
        let joined = pagesText.joined(separator: "\n\n")
        if joined.isEmpty {
            return ("[PDF не содержит текстового слоя — возможно, это отсканированные изображения без OCR]", "PDF • \(pageCount) стр.")
        }
        return (joined, "PDF • \(pageCount) стр. • \(joined.count) симв.")
        #else
        throw NovaSeekError.fileProcessingFailed("PDFKit недоступен на данной платформе.")
        #endif
    }

    private func extractDOCX(data: Data) throws -> (String, String) {
        // DOCX is an OOXML ZIP archive containing word/document.xml
        guard data.count >= 4, data[0] == 0x50, data[1] == 0x4B else {
            throw NovaSeekError.fileProcessingFailed("Некорректная сигнатура DOCX (OOXML ZIP).")
        }
        let xmlData = try extractSingleFileFromZip(archive: data, targetPath: "word/document.xml")
        guard let xmlString = String(data: xmlData, encoding: .utf8) else {
            throw NovaSeekError.fileProcessingFailed("Не удалось декодировать XML-содержимое DOCX.")
        }

        // Convert paragraph/row/tab tags to clean structural whitespace and decode XML entities
        let formatted = xmlString
            .replacingOccurrences(of: "</w:p>", with: "\n")
            .replacingOccurrences(of: "</w:tr>", with: "\n")
            .replacingOccurrences(of: "</w:tc>", with: "\t")
            .replacingOccurrences(of: "<w:tab/>", with: "\t")
            .replacingOccurrences(of: "<w:br/>", with: "\n")

        var plain = String()
        plain.reserveCapacity(formatted.count / 3)
        var insideTag = false
        for ch in formatted {
            if ch == "<" {
                insideTag = true
            } else if ch == ">" {
                insideTag = false
            } else if !insideTag {
                plain.append(ch)
            }
        }

        let decoded = plain
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")

        let paragraphs = decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let result = paragraphs.joined(separator: "\n\n")
        return (result, "DOCX • \(paragraphs.count) абз. • \(result.count) симв.")
    }

    private func extractJSON(data: Data) throws -> (String, String) {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let prettyData = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        let text = String(data: prettyData, encoding: .utf8) ?? ""
        let summary: String
        if let arr = obj as? [Any] {
            summary = "JSON массив • \(arr.count) элем."
        } else if let dict = obj as? [String: Any] {
            summary = "JSON объект • \(dict.keys.count) ключ."
        } else {
            summary = "JSON значение"
        }
        return (text, summary)
    }

    private func extractCSV(data: Data, separator: Character) throws -> (String, String) {
        guard let raw = decodeUTFText(data) else {
            throw NovaSeekError.fileProcessingFailed("Не удалось декодировать кодировку CSV.")
        }
        let lines = raw.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let colCount = lines.first?.split(separator: separator, omittingEmptySubsequences: false).count ?? 0
        return (raw, "Таблица CSV • \(lines.count) строк × \(colCount) столб.")
    }

    private func extractPlainTextOrCode(data: Data, ext: String) throws -> (String, String) {
        // Reject binary executables disguised as text
        let sample = data.prefix(2048)
        if sample.contains(0x00) && decodeUTFText(data) == nil {
            throw NovaSeekError.fileProcessingFailed("Бинарный формат «.\(ext)» не содержит читаемого текста.")
        }
        guard let text = decodeUTFText(data) else {
            throw NovaSeekError.fileProcessingFailed("Неподдерживаемая текстовая кодировка файла.")
        }
        let lineCount = text.components(separatedBy: .newlines).count
        let codeLangs: Set<String> = ["swift", "py", "js", "ts", "tsx", "jsx", "c", "cpp", "h", "hpp", "rs", "go", "kt", "java", "sql"]
        let label = codeLangs.contains(ext) ? "Исходный код (\(ext.uppercased()))" : "Текст (\(ext.isEmpty ? "TXT" : ext.uppercased()))"
        return (text, "\(label) • \(lineCount) строк")
    }

    private func decodeUTFText(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1251) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return nil
    }

    // MARK: - Chunked Relevance Passage Selector for Large Files

    private func selectMostRelevantPassages(fullText: String, query: String, charBudget: Int) -> String {
        let chunkSize = 1400
        var chunks: [String] = []
        var idx = fullText.startIndex
        while idx < fullText.endIndex {
            let end = fullText.index(idx, offsetBy: chunkSize, limitedBy: fullText.endIndex) ?? fullText.endIndex
            chunks.append(String(fullText[idx..<end]))
            idx = end
        }
        guard chunks.count > 2 else { return String(fullText.prefix(charBudget)) }

        let queryTokens = Set(
            query.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        )

        var scored: [(index: Int, score: Double)] = []
        for (i, chunk) in chunks.enumerated() {
            var score = (i == 0) ? 2.5 : 0.0 // Always favor file header/intro slightly
            let lower = chunk.lowercased()
            for token in queryTokens where lower.contains(token) {
                score += 3.0
            }
            scored.append((i, score))
        }

        scored.sort { $0.score > $1.score }
        let maxChunks = max(1, charBudget / chunkSize)
        let chosenIndices = scored.prefix(maxChunks).map(\.index).sorted()
        let selectedText = chosenIndices.map { "[Фрагмент \($0 + 1)/\(chunks.count)]\n\(chunks[$0])" }.joined(separator: "\n...\n")
        return String(selectedText.prefix(charBudget))
    }

    // Minimal OOXML ZIP entry reader using zlib
    private func extractSingleFileFromZip(archive: Data, targetPath: String) throws -> Data {
        var eocdPos: Int?
        var p = archive.count - 22
        let minP = max(0, archive.count - 65_557)
        while p >= minP {
            if archive[p] == 0x50 && archive[p + 1] == 0x4B && archive[p + 2] == 0x05 && archive[p + 3] == 0x06 {
                eocdPos = p
                break
            }
            p -= 1
        }
        guard let eocd = eocdPos else {
            throw NovaSeekError.fileProcessingFailed("Повреждён архив DOCX.")
        }

        func u16(_ off: Int) -> Int { Int(UInt16(archive[off]) | (UInt16(archive[off + 1]) << 8)) }
        func u32(_ off: Int) -> Int {
            Int(UInt32(archive[off]) | (UInt32(archive[off + 1]) << 8) | (UInt32(archive[off + 2]) << 16) | (UInt32(archive[off + 3]) << 24))
        }

        let entries = u16(eocd + 10)
        var cursor = u32(eocd + 16)

        for _ in 0..<entries {
            guard cursor + 46 <= archive.count else { break }
            let method = u16(cursor + 10)
            let compSize = u32(cursor + 20)
            let uncompSize = u32(cursor + 24)
            let nameLen = u16(cursor + 28)
            let extraLen = u16(cursor + 30)
            let commLen = u16(cursor + 32)
            let localOff = u32(cursor + 42)
            let name = String(decoding: archive[(cursor + 46)..<(cursor + 46 + nameLen)], as: UTF8.self)
            cursor += 46 + nameLen + extraLen + commLen

            if name == targetPath {
                let lNameLen = u16(localOff + 26)
                let lExtraLen = u16(localOff + 28)
                let start = localOff + 30 + lNameLen + lExtraLen
                let slice = archive.subdata(in: start..<(start + compSize))
                if method == 0 { return slice }
                if method == 8 {
                    var stream = z_stream()
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                        throw NovaSeekError.fileProcessingFailed("Ошибка инициализации zlib для DOCX.")
                    }
                    defer { inflateEnd(&stream) }
                    var out = Data(count: max(uncompSize, 4096))
                    let res: Int32 = slice.withUnsafeBytes { inBuf in
                        out.withUnsafeMutableBytes { outBuf in
                            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress!)
                            stream.avail_in = uInt(slice.count)
                            stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(outBuf.count)
                            return inflate(&stream, Z_FINISH)
                        }
                    }
                    guard res == Z_STREAM_END || res == Z_OK else {
                        throw NovaSeekError.fileProcessingFailed("Ошибка распаковки word/document.xml.")
                    }
                    out.count = Int(stream.total_out)
                    return out
                }
            }
        }
        throw NovaSeekError.fileProcessingFailed("Внутри DOCX не найден word/document.xml.")
    }
}
