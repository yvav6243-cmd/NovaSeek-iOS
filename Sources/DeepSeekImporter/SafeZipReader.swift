import Foundation
import zlib
import AppCore

public struct ExtractedArchiveEntry: Sendable {
    public let path: String
    public let data: Data
}

/// Pure-Swift secure in-memory/chunked ZIP extractor using system zlib.
/// Enforces Zip-Slip path sanitization, Zip-Bomb decompression limits, and CRC-32 checksum verification (Section 4 & 14).
public enum SafeZipReader {
    public static let maxSingleEntryUncompressedBytes = 150 * 1024 * 1024 // 150 MB
    public static let maxTotalUncompressedBytes = 350 * 1024 * 1024       // 350 MB
    public static let maxEntryCount = 4000

    public static func isZipData(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data[data.startIndex] == 0x50 &&
               data[data.startIndex + 1] == 0x4B &&
               (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05)
    }

    public static func extractEntries(
        from archiveData: Data,
        matching predicate: (String) -> Bool = { _ in true }
    ) throws -> [ExtractedArchiveEntry] {
        guard isZipData(archiveData) else {
            throw NovaSeekError.importCorruptedArchive("Отсутствует сигнатура ZIP (PK).")
        }

        guard let eocdOffset = findEndOfCentralDirectory(in: archiveData) else {
            throw NovaSeekError.importCorruptedArchive("Не найден каталог End of Central Directory в ZIP-архиве.")
        }

        let totalEntries = Int(readUInt16LE(archiveData, at: eocdOffset + 10))
        guard totalEntries <= maxEntryCount else {
            throw NovaSeekError.importSecurityViolation("Архив содержит слишком много файлов (\(totalEntries)).")
        }

        let centralDirSize = Int(readUInt32LE(archiveData, at: eocdOffset + 12))
        let centralDirOffset = Int(readUInt32LE(archiveData, at: eocdOffset + 16))
        guard centralDirOffset >= 0,
              centralDirSize >= 0,
              centralDirOffset + centralDirSize <= archiveData.count else {
            throw NovaSeekError.importCorruptedArchive("Повреждены смещения центрального каталога ZIP.")
        }

        var results: [ExtractedArchiveEntry] = []
        var cumulativeUncompressedBytes = 0
        var cursor = centralDirOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= archiveData.count else {
                throw NovaSeekError.importCorruptedArchive("Неожиданный конец центрального каталога ZIP.")
            }
            let sig = readUInt32LE(archiveData, at: cursor)
            guard sig == 0x02014B50 else {
                throw NovaSeekError.importCorruptedArchive("Некорректная сигнатура записи Central Directory.")
            }

            let generalFlags = readUInt16LE(archiveData, at: cursor + 8)
            if (generalFlags & 0x0001) != 0 {
                throw NovaSeekError.importSecurityViolation("Зашифрованные паролем ZIP-архивы не поддерживаются.")
            }

            let compressionMethod = readUInt16LE(archiveData, at: cursor + 10)
            let expectedCRC32 = readUInt32LE(archiveData, at: cursor + 16)
            let compressedSize = Int(readUInt32LE(archiveData, at: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(archiveData, at: cursor + 24))
            let fileNameLen = Int(readUInt16LE(archiveData, at: cursor + 28))
            let extraLen = Int(readUInt16LE(archiveData, at: cursor + 30))
            let commentLen = Int(readUInt16LE(archiveData, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(archiveData, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + fileNameLen
            guard nameEnd <= archiveData.count else {
                throw NovaSeekError.importCorruptedArchive("Повреждено имя файла внутри ZIP.")
            }

            let rawPath = String(decoding: archiveData[nameStart..<nameEnd], as: UTF8.self)
            cursor = nameEnd + extraLen + commentLen

            // Skip directories and macOS metadata forks
            if rawPath.hasSuffix("/") || rawPath.contains("__MACOSX/") {
                continue
            }

            let safePath = try sanitizeEntryPath(rawPath)
            guard predicate(safePath) else { continue }

            guard uncompressedSize <= maxSingleEntryUncompressedBytes else {
                throw NovaSeekError.importSecurityViolation("Файл «\(safePath)» превышает допустимый размер распаковки.")
            }
            cumulativeUncompressedBytes += uncompressedSize
            guard cumulativeUncompressedBytes <= maxTotalUncompressedBytes else {
                throw NovaSeekError.importSecurityViolation("Суммарный размер распакованных данных превышает защитный лимит (Zip-Bomb защита).")
            }

            // Read Local File Header
            guard localHeaderOffset + 30 <= archiveData.count else {
                throw NovaSeekError.importCorruptedArchive("Повреждён Local File Header для «\(safePath)».")
            }
            let localSig = readUInt32LE(archiveData, at: localHeaderOffset)
            guard localSig == 0x04034B50 else {
                throw NovaSeekError.importCorruptedArchive("Неверная сигнатура Local Header для «\(safePath)».")
            }
            let localNameLen = Int(readUInt16LE(archiveData, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16LE(archiveData, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= archiveData.count else {
                throw NovaSeekError.importCorruptedArchive("Данные файла «\(safePath)» выходят за границы архива.")
            }

            let slice = archiveData.subdata(in: payloadStart..<payloadEnd)
            let extracted: Data
            switch compressionMethod {
            case 0: // STORED
                extracted = slice
            case 8: // DEFLATE
                extracted = try inflateRawDeflate(slice, expectedSize: uncompressedSize)
            default:
                throw NovaSeekError.importUnsupportedFormat("Метод сжатия ZIP #\(compressionMethod) не поддерживается.")
            }

            // Verify CRC-32 integrity
            let computedCRC: UInt32 = extracted.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else {
                    return UInt32(crc32(0, nil, 0))
                }
                return UInt32(crc32(0, base, uInt(extracted.count)))
            }
            if expectedCRC32 != 0 && computedCRC != expectedCRC32 {
                throw NovaSeekError.importCorruptedArchive("Ошибка контрольной суммы CRC-32 в файле «\(safePath)».")
            }

            results.append(ExtractedArchiveEntry(path: safePath, data: extracted))
        }

        return results
    }

    private static func sanitizeEntryPath(_ rawPath: String) throws -> String {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") || normalized.contains("../") || normalized.hasSuffix("/..") || normalized == ".." {
            throw NovaSeekError.importSecurityViolation("Обнаружена попытка обхода директорий (Zip-Slip): \(rawPath)")
        }
        let components = normalized.split(separator: "/").map(String.init)
        if components.contains("..") {
            throw NovaSeekError.importSecurityViolation("Небезопасный путь внутри архива: \(rawPath)")
        }
        return components.joined(separator: "/")
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty && expectedSize == 0 { return Data() }

        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw NovaSeekError.importCorruptedArchive("Не удалось инициализировать декодер DEFLATE.")
        }
        defer { inflateEnd(&stream) }

        let chunkSize = max(65_536, min(expectedSize > 0 ? expectedSize : 131_072, 1_048_576))
        var output = Data()
        output.reserveCapacity(min(max(expectedSize, 4096), maxSingleEntryUncompressedBytes))

        try compressed.withUnsafeBytes { inputPtr in
            guard let inBase = inputPtr.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(compressed.count)

            var buffer = [UInt8](repeating: 0, count: chunkSize)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBytes { outPtr in
                    stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                if status == Z_NEED_DICT || status == Z_DATA_ERROR || status == Z_MEM_ERROR {
                    throw NovaSeekError.importCorruptedArchive("Повреждённый поток DEFLATE внутри архива.")
                }

                let have = chunkSize - Int(stream.avail_out)
                if have > 0 {
                    if output.count + have > maxSingleEntryUncompressedBytes {
                        throw NovaSeekError.importSecurityViolation("Превышен лимит распаковки файла (Zip-Bomb защита).")
                    }
                    output.append(buffer, count: have)
                }

                if status == Z_STREAM_END {
                    break
                }
            } while stream.avail_out == 0
        }

        return output
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let maxCommentLength = 65_535
        let minOffset = max(0, data.count - 22 - maxCommentLength)
        var pos = data.count - 22
        while pos >= minOffset {
            if data[pos] == 0x50 &&
               data[pos + 1] == 0x4B &&
               data[pos + 2] == 0x05 &&
               data[pos + 3] == 0x06 {
                return pos
            }
            pos -= 1
        }
        return nil
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1]) << 8
        return b0 | b1
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
