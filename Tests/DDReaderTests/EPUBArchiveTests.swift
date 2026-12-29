import Foundation
import Testing
import zlib
@testable import DDReader

// MARK: - Ephemeral ZIP & EPUB Fixture Builders

struct TestZIPEntry {
    var name: String
    var data: Data
    var method: UInt16 = 8
    var useDataDescriptor: Bool = false
    var crcOverride: UInt32?
    var compressedSizeOverride: UInt32?
    var uncompressedSizeOverride: UInt32?
    var methodOverride: UInt16?
    var truncatePayloadTo: Int?
}

enum TestZIPArchive {
    private static func appendLE16(_ v: UInt16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func crc32Checksum(of data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    static func rawDeflate(_ input: Data) throws -> Data {
        if input.isEmpty {
            // Raw deflate of empty input is 0x03 0x00
            return Data([0x03, 0x00])
        }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw NSError(domain: "TestZIPArchive", code: Int(initStatus))
        }
        defer { deflateEnd(&stream) }

        var output = Data(count: max(64, input.count / 2 + 64))
        var produced = 0
        try input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                if produced == output.count {
                    output.count *= 2
                }
                let remaining = output.count - produced
                let status: Int32 = output.withUnsafeMutableBytes { outBuf in
                    let ptr = outBuf.bindMemory(to: Bytef.self).baseAddress!.advanced(by: produced)
                    stream.next_out = ptr
                    stream.avail_out = uInt(remaining)
                    return deflate(&stream, Z_FINISH)
                }
                produced = output.count - Int(stream.avail_out)
                if status == Z_STREAM_END {
                    break
                }
                guard status == Z_OK || status == Z_BUF_ERROR else {
                    throw NSError(domain: "TestZIPArchive", code: Int(status))
                }
            }
        }
        output.count = produced
        return output
    }

    static func build(
        entries: [TestZIPEntry],
        archiveComment: Data = Data(),
        diskSentinel: UInt16? = nil,
        omitEOCD: Bool = false
    ) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = entry.crcOverride ?? crc32Checksum(of: entry.data)
            var payload: Data
            if entry.method == 0 {
                payload = entry.data
            } else {
                payload = try rawDeflate(entry.data)
            }
            if let limit = entry.truncatePayloadTo, limit < payload.count {
                payload = payload.prefix(limit)
            }

            let method = entry.methodOverride ?? entry.method
            let compSize = entry.compressedSizeOverride ?? UInt32(payload.count)
            let uncompSize = entry.uncompressedSizeOverride ?? UInt32(entry.data.count)
            let flags: UInt16 = entry.useDataDescriptor ? 0x0008 : 0x0000
            let localOffset = UInt32(archive.count)

            // Local File Header
            appendLE32(0x04034b50, to: &archive)
            appendLE16(20, to: &archive)
            appendLE16(flags, to: &archive)
            appendLE16(method, to: &archive)
            appendLE16(0, to: &archive)
            appendLE16(0, to: &archive)
            appendLE32(entry.useDataDescriptor ? 0 : crc, to: &archive)
            appendLE32(entry.useDataDescriptor ? 0 : compSize, to: &archive)
            appendLE32(entry.useDataDescriptor ? 0 : uncompSize, to: &archive)
            appendLE16(UInt16(nameData.count), to: &archive)
            appendLE16(0, to: &archive)
            archive.append(nameData)
            archive.append(payload)

            if entry.useDataDescriptor {
                appendLE32(0x08074b50, to: &archive)
                appendLE32(crc, to: &archive)
                appendLE32(compSize, to: &archive)
                appendLE32(uncompSize, to: &archive)
            }

            // Central Directory Header (authoritative metadata)
            appendLE32(0x02014b50, to: &centralDirectory)
            appendLE16(20, to: &centralDirectory)
            appendLE16(20, to: &centralDirectory)
            appendLE16(flags, to: &centralDirectory)
            appendLE16(method, to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE32(crc, to: &centralDirectory)
            appendLE32(compSize, to: &centralDirectory)
            appendLE32(uncompSize, to: &centralDirectory)
            appendLE16(UInt16(nameData.count), to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE16(0, to: &centralDirectory)
            appendLE32(0, to: &centralDirectory)
            appendLE32(localOffset, to: &centralDirectory)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        if !omitEOCD {
            appendLE32(0x06054b50, to: &archive)
            appendLE16(diskSentinel ?? 0, to: &archive)
            appendLE16(diskSentinel ?? 0, to: &archive)
            appendLE16(UInt16(entries.count), to: &archive)
            appendLE16(UInt16(entries.count), to: &archive)
            appendLE32(cdSize, to: &archive)
            appendLE32(cdOffset, to: &archive)
            appendLE16(UInt16(archiveComment.count), to: &archive)
            archive.append(archiveComment)
        }

        return archive
    }
}

struct TestEPUBChapter {
    var id: String
    var href: String
    var title: String
    var xhtml: String
    var mediaType: String = "application/xhtml+xml"
    var spineProperties: String? = nil
}

enum TestEPUBBuilder {
    enum TOCStyle {
        case epub3Nav
        case epub2NCX
        case none
    }

    static func makeTempDir(prefix: String = "DD-EPUB") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeEPUB(
        in dir: URL,
        filename: String = "book.epub",
        opfPath: String = "OEBPS/content.opf",
        title: String = "Synthetic Book",
        language: String = "en",
        extraMetadataXML: String = "",
        chapters: [TestEPUBChapter],
        extraFiles: [(path: String, data: Data, method: UInt16)] = [],
        tocStyle: TOCStyle = .epub3Nav,
        useDataDescriptors: Bool = false,
        archiveComment: Data = Data()
    ) throws -> URL {
        let opfDir: String = {
            if let slash = opfPath.lastIndex(of: "/") {
                return String(opfPath[...slash])
            }
            return ""
        }()

        var manifestItems: [String] = []
        var spineItems: [String] = []
        var entries: [TestZIPEntry] = [
            TestZIPEntry(name: "mimetype", data: Data("application/epub+zip".utf8), method: 0, useDataDescriptor: false),
            TestZIPEntry(
                name: "META-INF/container.xml",
                data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles>
                    <rootfile full-path="\(opfPath)" media-type="application/oebps-package+xml"/>
                  </rootfiles>
                </container>
                """.utf8),
                method: 8,
                useDataDescriptor: useDataDescriptors
            )
        ]

        for ch in chapters {
            let propsAttr = ch.spineProperties.map { " properties=\"\($0)\"" } ?? ""
            manifestItems.append("<item id=\"\(ch.id)\" href=\"\(ch.href)\" media-type=\"\(ch.mediaType)\"/>")
            spineItems.append("<itemref idref=\"\(ch.id)\"\(propsAttr)/>")
            let decodedHref = ch.href.removingPercentEncoding ?? ch.href
            entries.append(TestZIPEntry(
                name: opfDir + decodedHref,
                data: Data(ch.xhtml.utf8),
                method: 8,
                useDataDescriptor: useDataDescriptors
            ))
        }

        var spineTocAttr = ""
        switch tocStyle {
        case .epub3Nav:
            let navList = chapters.map { "<li><a href=\"\($0.href)\">\($0.title)</a></li>" }.joined(separator: "\n")
            let navXHTML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>TOC</title></head>
            <body>
              <nav epub:type="toc" id="toc">
                <ol>\(navList)</ol>
              </nav>
            </body>
            </html>
            """
            manifestItems.append("<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>")
            entries.append(TestZIPEntry(
                name: opfDir + "nav.xhtml",
                data: Data(navXHTML.utf8),
                method: 8,
                useDataDescriptor: useDataDescriptors
            ))
        case .epub2NCX:
            spineTocAttr = " toc=\"ncx\""
            let navPoints = chapters.enumerated().map { idx, ch in
                """
                <navPoint id="np-\(idx + 1)" playOrder="\(idx + 1)">
                  <navLabel><text>\(ch.title)</text></navLabel>
                  <content src="\(ch.href)"/>
                </navPoint>
                """
            }.joined(separator: "\n")
            let ncx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
              <head><meta name="dtb:uid" content="urn:uuid:\(UUID().uuidString)"/></head>
              <docTitle><text>\(title)</text></docTitle>
              <navMap>\(navPoints)</navMap>
            </ncx>
            """
            manifestItems.append("<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>")
            entries.append(TestZIPEntry(
                name: opfDir + "toc.ncx",
                data: Data(ncx.utf8),
                method: 8,
                useDataDescriptor: useDataDescriptors
            ))
        case .none:
            break
        }

        for extra in extraFiles {
            if extra.path.hasPrefix("META-INF/") {
                entries.append(TestZIPEntry(name: extra.path, data: extra.data, method: extra.method, useDataDescriptor: useDataDescriptors))
            } else {
                let decoded = extra.path.removingPercentEncoding ?? extra.path
                let mediaType: String = if decoded.hasSuffix(".css") {
                    "text/css"
                } else if decoded.hasSuffix(".woff2") || decoded.hasSuffix(".otf") || decoded.hasSuffix(".ttf") {
                    "font/otf"
                } else {
                    "application/octet-stream"
                }
                manifestItems.append("<item id=\"res-\(manifestItems.count)\" href=\"\(extra.path)\" media-type=\"\(mediaType)\"/>")
                entries.append(TestZIPEntry(name: opfDir + decoded, data: extra.data, method: extra.method, useDataDescriptor: useDataDescriptors))
            }
        }

        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="pub-id">urn:uuid:\(UUID().uuidString)</dc:identifier>
            <dc:title>\(title)</dc:title>
            <dc:creator>Test Author</dc:creator>
            <dc:language>\(language)</dc:language>
            \(extraMetadataXML)
          </metadata>
          <manifest>
            \(manifestItems.joined(separator: "\n    "))
          </manifest>
          <spine\(spineTocAttr)>
            \(spineItems.joined(separator: "\n    "))
          </spine>
        </package>
        """
        entries.append(TestZIPEntry(name: opfPath, data: Data(opf.utf8), method: 8, useDataDescriptor: useDataDescriptors))

        let zipData = try TestZIPArchive.build(entries: entries, archiveComment: archiveComment)
        let url = dir.appendingPathComponent(filename)
        try zipData.write(to: url)
        return url
    }
}

// MARK: - Archive, Container, DRM, Fixed-Layout & Error Tests

@MainActor
@Suite(.exclusive)
struct EPUBArchiveTests {
    private func sampleChapter(_ body: String = "<p>Hello world.</p>") -> TestEPUBChapter {
        TestEPUBChapter(
            id: "ch1",
            href: "ch1.xhtml",
            title: "Chapter 1",
            xhtml: """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>Chapter 1</title></head>
            <body>\(body)</body>
            </html>
            """
        )
    }

    @Test func opensStoredDeflateDataDescriptorCommentsAndPercentEncodedPaths() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-valid")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ddURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "dd-comments.epub",
            opfPath: "OEBPS/sub dir/package.opf",
            title: "Data Descriptor Book",
            chapters: [
                TestEPUBChapter(
                    id: "ch1",
                    href: "chapters/chapter%201.xhtml",
                    title: "First Chapter",
                    xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Stored and deflated with DD.</p></body></html>"
                )
            ],
            extraFiles: [
                ("../styles/book%20style.css", Data("body { color: #222; }".utf8), 0)
            ],
            tocStyle: .epub2NCX,
            useDataDescriptors: true,
            archiveComment: Data("ZIP archive trailing comment bytes".utf8)
        )

        let book = try EPUBBook(url: ddURL)
        #expect(book.displayTitle == "Data Descriptor Book")

        let session = EPUBSession()
        try session.open(ddURL)
        #expect(session.chapters.count == 1)
        #expect(session.chapters[0].title == "First Chapter")

        // Spine-only fallback when neither nav.xhtml nor toc.ncx exists.
        let noTocURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "spine-only.epub",
            title: "Spine Fallback",
            chapters: [sampleChapter()],
            tocStyle: .none
        )
        let session2 = EPUBSession()
        try session2.open(noTocURL)
        #expect(session2.chapters.count == 1)
    }

    @Test func allowsStandardFontObfuscationInEncryptionXML() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-font")
        defer { try? FileManager.default.removeItem(at: dir) }

        let encryptionXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/fonts/sample.otf"/></enc:CipherData>
          </enc:EncryptedData>
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://ns.adobe.com/pdf/enc#embed"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/fonts/adobe.otf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            title: "Font Obfuscated Book",
            chapters: [sampleChapter()],
            extraFiles: [
                ("fonts/sample.otf", Data([0, 1, 2, 3]), 8),
                ("fonts/adobe.otf", Data([4, 5, 6, 7]), 8),
                ("META-INF/encryption.xml", Data(encryptionXML.utf8), 8)
            ]
        )

        let book = try EPUBBook(url: url)
        #expect(book.displayTitle == "Font Obfuscated Book")
    }

    @Test func rejectsCorruptArchivesAndContainersWithClearError() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-corrupt")
        defer { try? FileManager.default.removeItem(at: dir) }

        let validChapter = Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>OK</p></body></html>".utf8)
        let validContainer = Data("""
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.utf8)
        let validOPF = Data("""
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>T</dc:title></metadata>
          <manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """.utf8)

        var badURLs: [(String, URL)] = []

        // 1. Missing file
        badURLs.append(("missing-file", dir.appendingPathComponent("does-not-exist.epub")))

        // 2. Non-ZIP garbage
        let garbageURL = dir.appendingPathComponent("garbage.epub")
        try Data("not a zip archive at all".utf8).write(to: garbageURL)
        badURLs.append(("non-zip", garbageURL))

        // 3. Missing EOCD
        let noEOCD = dir.appendingPathComponent("no-eocd.epub")
        try TestZIPArchive.build(
            entries: [TestZIPEntry(name: "mimetype", data: Data("application/epub+zip".utf8), method: 0)],
            omitEOCD: true
        ).write(to: noEOCD)
        badURLs.append(("no-eocd", noEOCD))

        // 4. CRC mismatch on chapter
        let badCRC = dir.appendingPathComponent("bad-crc.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter, crcOverride: 0xDEAD_BEEF)
        ]).write(to: badCRC)
        badURLs.append(("bad-crc", badCRC))

        // 5. Truncated DEFLATE stream
        let truncatedStream = dir.appendingPathComponent("truncated-stream.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: Data(repeating: 0x41, count: 4096), truncatePayloadTo: 4)
        ]).write(to: truncatedStream)
        badURLs.append(("truncated-deflate", truncatedStream))

        // 6. Unsupported compression method (99)
        let badMethod = dir.appendingPathComponent("bad-method.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter, methodOverride: 99)
        ]).write(to: badMethod)
        badURLs.append(("unsupported-method", badMethod))

        // 7. Multi-disk / ZIP64 sentinel
        let multiDisk = dir.appendingPathComponent("multidisk.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter)
        ], diskSentinel: 0xFFFF).write(to: multiDisk)
        badURLs.append(("zip64-sentinel", multiDisk))

        // 8. Path traversal entry
        let traversal = dir.appendingPathComponent("traversal.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter),
            TestZIPEntry(name: "../../etc/passwd", data: Data("root".utf8))
        ]).write(to: traversal)
        badURLs.append(("path-traversal", traversal))

        // 9. Zip-bomb lying uncompressedSize header (2 GiB)
        let bombHeader = dir.appendingPathComponent("bomb-header.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter, uncompressedSizeOverride: 0x7FFF_FFFF)
        ]).write(to: bombHeader)
        badURLs.append(("zip-bomb-header", bombHeader))

        // 10. Streaming >64 MB per-entry cap (65 MB of zeros compresses to ~65 KB)
        let over64MB = dir.appendingPathComponent("over-64mb.epub")
        let hugeZeros = Data(count: 65 * 1024 * 1024)
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: hugeZeros)
        ]).write(to: over64MB)
        badURLs.append(("over-64mb-cap", over64MB))

        // 11. Missing container.xml
        let noContainer = dir.appendingPathComponent("no-container.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "content.opf", data: validOPF),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter)
        ]).write(to: noContainer)
        badURLs.append(("missing-container", noContainer))

        // 12. Broken OPF XML
        let brokenOPF = dir.appendingPathComponent("broken-opf.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: Data("<package><broken".utf8)),
            TestZIPEntry(name: "ch1.xhtml", data: validChapter)
        ]).write(to: brokenOPF)
        badURLs.append(("broken-opf", brokenOPF))

        // 13. Spine pointing to missing archive chapter
        let missingChapter = dir.appendingPathComponent("missing-chapter.epub")
        try TestZIPArchive.build(entries: [
            TestZIPEntry(name: "META-INF/container.xml", data: validContainer),
            TestZIPEntry(name: "content.opf", data: validOPF)
        ]).write(to: missingChapter)
        badURLs.append(("missing-spine-chapter", missingChapter))

        for (label, url) in badURLs {
            do {
                _ = try EPUBBook(url: url)
                Issue.record("Expected EPUBError.corrupt for \(label)")
            } catch let error as EPUBError {
                #expect(error == .corrupt, "\(label) threw \(error)")
                #expect(error.errorDescription?.isEmpty == false, "\(label) missing description")
            }
        }
    }

    @Test func rejectsEncryptedDRMEPUBsWithClearError() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-drm")
        defer { try? FileManager.default.removeItem(at: dir) }

        let aesEncryption = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let spineFontAlgo = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """

        let cases: [(String, (path: String, data: Data, method: UInt16))] = [
            ("aes-encryption-xml", ("META-INF/encryption.xml", Data(aesEncryption.utf8), 8)),
            ("spine-in-encryption-xml", ("META-INF/encryption.xml", Data(spineFontAlgo.utf8), 8)),
            ("malformed-encryption-xml", ("META-INF/encryption.xml", Data("<encryption><broken".utf8), 8)),
            ("rights-xml", ("META-INF/rights.xml", Data("<rights/>".utf8), 8)),
            ("lcp-license", ("META-INF/license.lcpl", Data("{}".utf8), 8))
        ]

        for (label, extra) in cases {
            let url = try TestEPUBBuilder.makeEPUB(
                in: dir,
                filename: "\(label).epub",
                chapters: [sampleChapter()],
                extraFiles: [extra]
            )
            do {
                _ = try EPUBBook(url: url)
                Issue.record("Expected EPUBError.encrypted for \(label)")
            } catch let error as EPUBError {
                #expect(error == .encrypted, "\(label) threw \(error)")
                #expect(error.errorDescription?.isEmpty == false, "\(label) missing description")
            }
        }
    }

    @Test func rejectsFixedLayoutAndEmptyEPUBsWithClearError() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-fxl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fxlMeta = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "fxl-rendition.epub",
            extraMetadataXML: "<meta property=\"rendition:layout\"> pre-paginated </meta>",
            chapters: [sampleChapter()]
        )
        let fxlLegacyMeta = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "fxl-legacy-meta.epub",
            extraMetadataXML: "<meta name=\"fixed-layout\" content=\"TRUE\"/>",
            chapters: [sampleChapter()]
        )
        let fxlSpineItem = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "fxl-spine.epub",
            chapters: [TestEPUBChapter(
                id: "ch1",
                href: "ch1.xhtml",
                title: "Page 1",
                xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Fixed</p></body></html>",
                spineProperties: "rendition:layout-pre-paginated"
            )]
        )
        let ibooksFXL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "fxl-ibooks.epub",
            chapters: [sampleChapter()],
            extraFiles: [(
                "META-INF/com.apple.ibooks.display-options.xml",
                Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <display_options>
                  <platform name="*"><option name="fixed-layout">true</option></platform>
                </display_options>
                """.utf8),
                8
            )]
        )

        for (label, url) in [("rendition", fxlMeta), ("legacy-meta", fxlLegacyMeta), ("spine", fxlSpineItem), ("ibooks", ibooksFXL)] {
            do {
                _ = try EPUBBook(url: url)
                Issue.record("Expected EPUBError.fixedLayout for \(label)")
            } catch let error as EPUBError {
                #expect(error == .fixedLayout, "\(label) threw \(error)")
                #expect(error.errorDescription?.isEmpty == false, "\(label) missing description")
            }
        }

        // Empty readable spine
        let emptyURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "empty.epub",
            chapters: []
        )
        do {
            _ = try EPUBBook(url: emptyURL)
            Issue.record("Expected EPUBError.empty")
        } catch let error as EPUBError {
            #expect(error == .empty)
            #expect(error.errorDescription?.isEmpty == false)
        }
    }
}
