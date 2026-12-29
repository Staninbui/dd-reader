import Foundation
import os
import zlib

enum EPUBError: LocalizedError, Equatable, Sendable {
    case corrupt
    case encrypted
    case fixedLayout
    case empty

    var errorDescription: String? {
        switch self {
        case .corrupt: tr("无法读取 EPUB，文件可能已损坏或格式不受支持。")
        case .encrypted: tr("这个 EPUB 受 DRM 或加密保护，暂不支持打开。")
        case .fixedLayout: tr("这是固定版式 EPUB，暂不支持，目前只支持流式 EPUB。")
        case .empty: tr("这本 EPUB 里没有可显示的章节。")
        }
    }
}

/// Zero-dependency read-only ZIP archive reader built on Foundation + system `zlib`.
/// Enforces Central Directory authority (supporting bit `0x0008` Data Descriptors),
/// EOCD comment scanning, path-traversal rejection, CRC-32 validation, and streaming
/// inflate caps (`64 MB` per entry, `256 MB` total extracted bytes).
final class EPUBArchive: @unchecked Sendable {
    static let maxEntryBytes = 64 * 1024 * 1024
    static let maxTotalExtractedBytes = 256 * 1024 * 1024

    struct Entry: Sendable {
        let name: String
        let compressionMethod: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    let url: URL
    private let archiveData: Data
    private let cdOffset: Int
    private let entriesByPath: [String: Entry]
    private let entriesByDecodedPath: [String: Entry]
    private let orderedEntries: [Entry]
    private let budgetLock = OSAllocatedUnfairLock(initialState: (bytes: 0, entries: Set<String>()))

    init(url: URL) throws {
        var isDir: ObjCBool = false
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              !isDir.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 22 else {
            throw EPUBError.corrupt
        }
        self.url = url
        self.archiveData = data

        let parsed = try Self.parseCentralDirectory(in: data)
        self.cdOffset = parsed.cdOffset
        self.orderedEntries = parsed.entries

        var exactMap: [String: Entry] = [:]
        var decodedMap: [String: Entry] = [:]
        for entry in parsed.entries {
            if exactMap[entry.name] == nil {
                exactMap[entry.name] = entry
            }
            if let decoded = Self.normalizePath(entry.name.removingPercentEncoding ?? entry.name),
               decodedMap[decoded] == nil {
                decodedMap[decoded] = entry
            }
        }
        self.entriesByPath = exactMap
        self.entriesByDecodedPath = decodedMap
    }

    var entryNames: [String] { orderedEntries.map(\.name) }

    func contains(_ path: String) -> Bool {
        entry(for: path) != nil
    }

    func entry(for path: String) -> Entry? {
        guard let normalized = Self.normalizePath(path) else { return nil }
        if let exact = entriesByPath[normalized] { return exact }
        if let decoded = normalized.removingPercentEncoding,
           let normDecoded = Self.normalizePath(decoded) {
            return entriesByPath[normDecoded] ?? entriesByDecodedPath[normDecoded]
        }
        return entriesByDecodedPath[normalized]
    }

    func readData(for path: String) throws -> Data {
        guard let entry = entry(for: path) else {
            throw EPUBError.corrupt
        }
        return try readData(for: entry)
    }

    func readData(for entry: Entry) throws -> Data {
        guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else {
            throw EPUBError.corrupt
        }
        let lfhOffset = entry.localHeaderOffset
        guard lfhOffset >= 0, lfhOffset + 30 <= cdOffset else {
            throw EPUBError.corrupt
        }
        guard Self.readUInt32LE(archiveData, at: lfhOffset) == 0x0403_4b50 else {
            throw EPUBError.corrupt
        }
        let nameLen = Int(Self.readUInt16LE(archiveData, at: lfhOffset + 26))
        let extraLen = Int(Self.readUInt16LE(archiveData, at: lfhOffset + 28))
        let payloadStart = lfhOffset + 30 + nameLen + extraLen
        guard payloadStart >= 0,
              entry.compressedSize >= 0,
              payloadStart <= cdOffset,
              entry.compressedSize <= cdOffset - payloadStart else {
            throw EPUBError.corrupt
        }
        let payloadRange = payloadStart..<(payloadStart + entry.compressedSize)

        let alreadyCountedBytes = budgetLock.withLock { state in
            state.entries.contains(entry.name) ? 0 : state.bytes
        }

        let extracted: Data
        if entry.compressionMethod == 0 {
            guard entry.compressedSize == entry.uncompressedSize else {
                throw EPUBError.corrupt
            }
            guard entry.compressedSize <= Self.maxEntryBytes else {
                throw EPUBError.corrupt
            }
            guard alreadyCountedBytes + entry.compressedSize <= Self.maxTotalExtractedBytes else {
                throw EPUBError.corrupt
            }
            extracted = archiveData.subdata(in: payloadRange)
        } else {
            let remainingBudget = Self.maxTotalExtractedBytes - alreadyCountedBytes
            guard remainingBudget >= 0 else {
                throw EPUBError.corrupt
            }
            let cap = min(Self.maxEntryBytes, remainingBudget)
            extracted = try Self.inflateRaw(archiveData[payloadRange], maxBytes: cap)
            guard extracted.count == entry.uncompressedSize else {
                throw EPUBError.corrupt
            }
        }

        guard Self.crc32Checksum(of: extracted) == entry.crc32 else {
            throw EPUBError.corrupt
        }
        try budgetLock.withLock { state in
            if state.entries.insert(entry.name).inserted {
                guard state.bytes + extracted.count <= Self.maxTotalExtractedBytes else {
                    throw EPUBError.corrupt
                }
                state.bytes += extracted.count
            }
        }
        return extracted
    }

    // MARK: - Path Normalization

    static func normalizePath(_ raw: String) -> String? {
        if raw.contains("\0") { return nil }
        let replaced = raw.replacingOccurrences(of: "\\", with: "/")
        if replaced.hasPrefix("/") { return nil }
        var segments: [Substring] = []
        for part in replaced.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
            } else {
                segments.append(part)
            }
        }
        return segments.joined(separator: "/")
    }

    static func resolvePath(_ href: String, relativeTo baseFile: String) -> String? {
        let withoutFragment = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutFragment
        let trimmed = withoutQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if decoded.hasPrefix("/") || decoded.contains("\0") { return nil }
        if trimmed.contains("://") || decoded.lowercased().hasPrefix("http:") || decoded.lowercased().hasPrefix("https:") {
            return nil
        }

        let baseDir: String
        if let slash = baseFile.lastIndex(of: "/") {
            baseDir = String(baseFile[..<slash])
        } else {
            baseDir = ""
        }
        let joined = baseDir.isEmpty ? decoded : "\(baseDir)/\(decoded)"
        return normalizePath(joined)
    }

    // MARK: - ZIP Binary Parsing

    private static func parseCentralDirectory(in data: Data) throws -> (cdOffset: Int, entries: [Entry]) {
        let count = data.count
        let minScan = max(0, count - (65_535 + 22))
        var eocdOffset: Int?
        var pos = count - 22
        while pos >= minScan {
            if readUInt32LE(data, at: pos) == 0x0605_4b50 {
                let commentLen = Int(readUInt16LE(data, at: pos + 20))
                if pos + 22 + commentLen == count {
                    eocdOffset = pos
                    break
                }
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw EPUBError.corrupt
        }

        let diskNumber = readUInt16LE(data, at: eocd + 4)
        let cdStartDisk = readUInt16LE(data, at: eocd + 6)
        let entriesOnDisk = readUInt16LE(data, at: eocd + 8)
        let totalEntries = readUInt16LE(data, at: eocd + 10)
        let cdSize32 = readUInt32LE(data, at: eocd + 12)
        let cdOffset32 = readUInt32LE(data, at: eocd + 16)

        guard diskNumber == 0,
              cdStartDisk == 0,
              entriesOnDisk == totalEntries,
              entriesOnDisk != 0xFFFF,
              cdSize32 != 0xFFFF_FFFF,
              cdOffset32 != 0xFFFF_FFFF else {
            throw EPUBError.corrupt
        }

        let cdOffset = Int(cdOffset32)
        let cdSize = Int(cdSize32)
        guard cdOffset >= 0, cdSize >= 0, cdOffset <= eocd, cdSize <= eocd - cdOffset else {
            throw EPUBError.corrupt
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(totalEntries))
        var cursor = cdOffset
        let cdEnd = cdOffset + cdSize

        for _ in 0..<Int(totalEntries) {
            guard cursor + 46 <= cdEnd, readUInt32LE(data, at: cursor) == 0x0201_4b50 else {
                throw EPUBError.corrupt
            }
            let flags = readUInt16LE(data, at: cursor + 8)
            let method = readUInt16LE(data, at: cursor + 10)
            let crc = readUInt32LE(data, at: cursor + 16)
            let compSize = readUInt32LE(data, at: cursor + 20)
            let uncompSize = readUInt32LE(data, at: cursor + 24)
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let entryDisk = readUInt16LE(data, at: cursor + 34)
            let localHeaderOffset = readUInt32LE(data, at: cursor + 42)

            guard entryDisk == 0,
                  (flags & 0x0001) == 0, // reject ZIP-level encryption
                  compSize != 0xFFFF_FFFF,
                  uncompSize != 0xFFFF_FFFF,
                  localHeaderOffset != 0xFFFF_FFFF else {
                throw EPUBError.corrupt
            }

            let nameStart = cursor + 46
            let nextCursor = nameStart + nameLen + extraLen + commentLen
            guard nextCursor <= cdEnd else {
                throw EPUBError.corrupt
            }

            let nameData = data[nameStart..<(nameStart + nameLen)]
            guard let rawName = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) else {
                throw EPUBError.corrupt
            }
            let isDirectory = rawName.hasSuffix("/") || rawName.hasSuffix("\\")
            guard let normalized = normalizePath(rawName) else {
                throw EPUBError.corrupt
            }

            if !isDirectory {
                guard method == 0 || method == 8 else {
                    throw EPUBError.corrupt
                }
                entries.append(Entry(
                    name: normalized,
                    compressionMethod: method,
                    crc32: crc,
                    compressedSize: Int(compSize),
                    uncompressedSize: Int(uncompSize),
                    localHeaderOffset: Int(localHeaderOffset)
                ))
            }

            cursor = nextCursor
        }

        guard cursor == cdEnd else {
            throw EPUBError.corrupt
        }
        return (cdOffset, entries)
    }

    private static func inflateRaw(_ compressed: Data.SubSequence, maxBytes: Int) throws -> Data {
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw EPUBError.corrupt
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let finished: Bool = try compressed.withUnsafeBytes { inBuf in
            guard let inBase = inBuf.bindMemory(to: Bytef.self).baseAddress else {
                // Empty compressed stream cannot be a valid raw deflate stream.
                return false
            }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxBytes {
                        throw EPUBError.corrupt
                    }
                    output.append(contentsOf: chunk[..<produced])
                }
                if status == Z_STREAM_END {
                    return stream.avail_in == 0
                }
                guard status == Z_OK else {
                    throw EPUBError.corrupt
                }
                if stream.avail_in == 0 && produced == 0 {
                    return false
                }
            }
        }

        guard finished else {
            throw EPUBError.corrupt
        }
        return output
    }

    private static func crc32Checksum(of data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
