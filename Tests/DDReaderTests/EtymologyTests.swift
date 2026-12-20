import Foundation
import Testing
@testable import DDReader

private let throughputHTML = #"""
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr"><div class="mw-heading mw-heading3"><h3 id="Etymology">Etymology</h3></div>
<p>From <i><a href="/wiki/through#English">through</a></i>&#32;+&#8206;&#32;<i><a href="/wiki/put#English">put</a></i>.<sup id="cite_ref-1" class="reference"><a href="#cite_note-1">[1]</a></sup> Compare <i>output</i> &amp; <i>input</i>.
</p>
<style data-mw-deduplicate="TemplateStyles:r1">.mw-parser-output .x{}</style>
<div class="mw-heading mw-heading4"><h4 id="Noun">Noun</h4></div>
<p><b>throughput</b> (<i>countable and uncountable</i>)</p><ol><li>The rate of production.</li></ol>
</div>
"""#

private func json(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func section(_ level: Any, _ line: String, _ index: Any) -> [String: Any] {
    ["level": level, "line": line, "index": index, "number": "1", "toclevel": 1]
}

/// The same section, as plain strings the stub actor can hold.
private func entry(_ level: String, _ line: String, _ index: String) -> [String: String] {
    ["level": level, "line": line, "index": index]
}

/// Answers the two Wiktionary calls from canned pages and records every URL asked for.
private actor StubTransport: WiktionaryTransport {
    let pages: [String: (sections: [[String: String]], texts: [String: String])]
    var failing = false
    private(set) var requests: [URL] = []

    init(_ pages: [String: (sections: [[String: String]], texts: [String: String])]) { self.pages = pages }

    func setFailing(_ value: Bool) { failing = value }

    func get(_ url: URL) async throws -> Data {
        requests.append(url)
        if failing { throw URLError(.notConnectedToInternet) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let title = value("page"), let page = pages[title] else {
            return json(["error": ["code": "missingtitle", "info": "The page you specified doesn't exist."]])
        }
        if value("prop") == "sections" {
            return json(["parse": ["title": title, "pageid": 1, "sections": page.sections] as [String: Any]])
        }
        let html = value("section").flatMap { page.texts[$0] } ?? ""
        return json(["parse": ["title": title, "pageid": 1, "text": html] as [String: Any]])
    }
}

/// Stands in for Wiktionary in session tests.
private actor StubEtymology: EtymologyService {
    private(set) var requests: [String] = []
    let replies: [String: EtymologyLookup]
    init(_ replies: [String: EtymologyLookup]) { self.replies = replies }
    func etymology(for term: String) async throws -> EtymologyLookup {
        requests.append(term)
        return replies[term] ?? .missing
    }
}

@MainActor
private func temporaryAccess(_ name: String = UUID().uuidString) -> (OnlineAccess, URL) {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("DDReader-online-\(name)")
        .appendingPathComponent("online-access.json")
    return (OnlineAccess(storageURL: url), url)
}

private let wikiEntry = EtymologyEntry(text: "From through + put.", source: WiktionaryEtymology.sourceLabel,
                                       link: URL(string: "https://en.wiktionary.org/wiki/throughput#English"))

@MainActor
@Suite(.exclusive)
struct EtymologyTests {
    // MARK: Local dictionary

    @Test func localOriginTakesTheLastUppercaseMarker() {
        let entry = "water | ˈwɔːtər | noun a colourless liquid … of Germanic origin. DERIVATIVES waterer noun. ORIGIN Old English wæter (noun), of Germanic origin."
        #expect(LocalOrigin.extract(from: entry) == "Old English wæter (noun), of Germanic origin.")
        #expect(LocalOrigin.extract(from: "throughput 吞吐量 the amount of material, of Latin origin") == nil)
        #expect(LocalOrigin.extract(from: "term ORIGIN ") == nil)
    }

    // MARK: Wiktionary parsing

    @Test func sectionsKeepOnlyTheEnglishEtymologies() throws {
        let data = json(["parse": ["title": "set", "sections": [
            section("2", "Translingual", "1"),
            section("3", "Etymology", "2"),
            section("2", "English", "3"),
            section("3", "Etymology 1", "4"),
            section("4", "Verb", "5"),
            section("3", "<span>Etymology 2</span>", "6"),
            section("3", "Etymology 3", "T-1"),
            section(4, "Noun", 7),
            section("2", "French", "8"),
            section("3", "Etymology", "9")
        ]] as [String: Any]])
        let parsed = try #require(try WiktionaryParser.sections(from: data))
        #expect(parsed.title == "set")
        #expect(parsed.etymologies == ["4", "6"])
    }

    @Test func missingPageAndMalformedReplies() throws {
        let missing = json(["error": ["code": "missingtitle", "info": "missing"]])
        #expect(try WiktionaryParser.sections(from: missing) == nil)
        #expect(throws: EtymologyError.malformed) { try WiktionaryParser.sections(from: Data("<html>".utf8)) }
        let noEnglish = json(["parse": ["title": "Bahnhof",
                                        "sections": [section("2", "German", "1"), section("3", "Etymology", "2")]] as [String: Any]])
        #expect(try WiktionaryParser.sections(from: noEnglish)?.etymologies == [])
    }

    @Test func sectionHTMLBecomesPlainEtymologyText() {
        let text = WiktionaryParser.text(fromSectionHTML: throughputHTML)
        #expect(text == "From through + put. Compare output & input.")
        let old = #"<h3><span class="mw-headline" id="Etymology_2">Etymology 2</span></h3><p>Borrowed from <a>Latin</a> <i>sēta</i>&nbsp;(“bristle”).</p><h4><span class="mw-headline">Noun</span></h4><p>definition</p>"#
        #expect(WiktionaryParser.text(fromSectionHTML: old) == "Borrowed from Latin sēta (“bristle”).")
        #expect(WiktionaryParser.text(fromSectionHTML: #"<h3>Etymology</h3><div class="mw-heading"><h4>Noun</h4></div>"#) == nil)
        #expect(WiktionaryParser.decodeEntities("&#x4E2D;&#25991;&lt;&unknown;") == "中文<&unknown;")
    }

    @Test func etymologyTreeBoxIsLeftOut() {
        let html = #"<h3>Etymology</h3><div class="NavFrame etytree"><div class="NavHead">Etymology tree</div>"#
            + #"<div class="NavContent"><div>Latin <i>bi-</i><span>bor.</span></div><div>*h₂élis</div></div></div>"#
            + #"<p>From <i>bi-</i> + <i>directional</i>.</p>"#
        #expect(WiktionaryParser.text(fromSectionHTML: html) == "From bi- + directional.")
        #expect(WiktionaryParser.removingDivs(withClassMatching: #"\betytree\b"#,
                                              in: #"a<div class="etytree"><div>x</div>"#) == "a")
        #expect(WiktionaryParser.removingDivs(withClassMatching: #"\betytree\b"#,
                                              in: #"<div class="tree">kept</div>"#) == #"<div class="tree">kept</div>"#)
    }

    @Test func pageLinkIsEncoded() {
        #expect(WiktionaryParser.pageURL(title: "level off")?.absoluteString == "https://en.wiktionary.org/wiki/level_off#English")
        #expect(WiktionaryParser.pageURL(title: "café")?.absoluteString == "https://en.wiktionary.org/wiki/caf%C3%A9#English")
    }

    // MARK: Wiktionary service

    @Test func fetchesCachesAndFallsBackToLowercase() async throws {
        let transport = StubTransport(["throughput": (
            sections: [entry("2", "English", "1"), entry("3", "Etymology", "2"), entry("3", "Noun", "3")],
            texts: ["2": throughputHTML]
        )])
        let service = WiktionaryEtymology(transport: transport)
        let found = try await service.etymology(for: "Throughput")
        guard case let .found(entry) = found else {
            Issue.record("Expected an etymology, got \(found)")
            return
        }
        #expect(entry.text == "From through + put. Compare output & input.")
        #expect(entry.source == WiktionaryEtymology.sourceLabel)
        #expect(entry.link?.absoluteString == "https://en.wiktionary.org/wiki/throughput#English")
        // "Throughput" misses, then the lowercase page answers with two calls.
        #expect(await transport.requests.count == 3)
        let first = try #require(await transport.requests.first)
        #expect(first.host == "en.wiktionary.org")
        #expect(first.query?.contains("formatversion=2") == true)

        #expect(try await service.etymology(for: "Throughput") == found)
        #expect(await transport.requests.count == 3)
    }

    @Test func identifiersAndFormulasNeverLeaveTheMac() async throws {
        let transport = StubTransport([:])
        let service = WiktionaryEtymology(transport: transport)
        for term in ["max_tokens", "O(n log n)", "128", "", String(repeating: "a", count: 65)] {
            #expect(try await service.etymology(for: term) == .missing)
        }
        #expect(await transport.requests.isEmpty)
        #expect(WiktionaryEtymology.isQueryable("level off"))
        #expect(WiktionaryEtymology.isQueryable("left-to-right"))
        #expect(WiktionaryEtymology.isQueryable("naïve"))
    }

    @Test func networkFailureIsNotCached() async throws {
        let transport = StubTransport(["put": (
            sections: [entry("2", "English", "1"), entry("3", "Etymology", "2")],
            texts: ["2": #"<h3>Etymology</h3><p>From Middle English <i>putten</i>.</p>"#]
        )])
        let service = WiktionaryEtymology(transport: transport)
        await transport.setFailing(true)
        await #expect(throws: (any Error).self) { try await service.etymology(for: "put") }
        await transport.setFailing(false)
        let result = try await service.etymology(for: "put")
        #expect(result == .found(EtymologyEntry(text: "From Middle English putten.", source: WiktionaryEtymology.sourceLabel,
                                                link: URL(string: "https://en.wiktionary.org/wiki/put#English"))))
    }

    // MARK: Switch

    @Test func onlineAccessIsOffByDefaultAndPersists() throws {
        let (access, url) = temporaryAccess()
        #expect(!access.isEnabled(.wiktionaryEtymology))
        access.setEnabled(.wiktionaryEtymology, true)
        access.setEnabled(.wiktionaryEtymology, true)
        #expect(access.isEnabled(.wiktionaryEtymology))
        #expect(OnlineAccess(storageURL: url).isEnabled(.wiktionaryEtymology))
        access.setEnabled(.wiktionaryEtymology, false)
        #expect(!OnlineAccess(storageURL: url).isEnabled(.wiktionaryEtymology))

        try Data("{not json".utf8).write(to: url)
        #expect(!OnlineAccess(storageURL: url).isEnabled(.wiktionaryEtymology))
        try json(["version": 1, "enabled": ["wiktionaryEtymology", "somethingNew"]] as [String: Any]).write(to: url)
        #expect(OnlineAccess(storageURL: url).isEnabled(.wiktionaryEtymology))
    }

    // MARK: Session

    @Test func offlineSessionShowsLocalOriginAndNeverAsks() async {
        let (access, _) = temporaryAccess()
        let remote = StubEtymology(["water": .found(wikiEntry)])
        let session = DictionarySession(
            service: TestDictionary(["water": "water noun liquid. ORIGIN Old English wæter.", "put": "put verb place"]),
            speaker: Speaker(), etymology: remote, online: access, etymologyDelay: .zero)
        session.showEtymology(true)
        await session.search("water").value
        #expect(session.etymologyEntries == [EtymologyEntry(text: "Old English wæter.", source: "Test", link: nil)])
        #expect(session.etymologyNote.isEmpty)
        await session.search("put").value
        #expect(session.etymologyEntries.isEmpty)
        #expect(session.etymologyNote.contains("联网功能"))
        #expect(session.etymologyTask == nil)
        #expect(await remote.requests.isEmpty)
    }

    @Test func onlineSessionAsksOnlyWhileTheTabIsShown() async {
        let (access, _) = temporaryAccess()
        access.setEnabled(.wiktionaryEtymology, true)
        let remote = StubEtymology(["throughput": .found(wikiEntry)])
        let session = DictionarySession(service: TestDictionary(["throughput": "throughput 吞吐量"]),
                                        speaker: Speaker(), etymology: remote, online: access, etymologyDelay: .zero)
        await session.search("throughput").value
        #expect(session.etymologyTask == nil)
        #expect(await remote.requests.isEmpty)

        session.showEtymology(true)
        #expect(session.etymologyLoading)
        await session.etymologyTask?.value
        #expect(!session.etymologyLoading)
        #expect(session.etymologyEntries == [wikiEntry])
        #expect(await remote.requests == ["throughput"])

        // Turning the switch off drops the online result straight away.
        access.setEnabled(.wiktionaryEtymology, false)
        #expect(session.etymologyEntries.isEmpty)
        #expect(session.etymologyNote.contains("联网功能"))
    }

    @Test func localAndWiktionarySitSideBySide() async {
        let (access, _) = temporaryAccess()
        access.setEnabled(.wiktionaryEtymology, true)
        let remote = StubEtymology(["water": .found(wikiEntry)])
        let session = DictionarySession(service: TestDictionary(["water": "water noun. ORIGIN Old English wæter."]),
                                        speaker: Speaker(), etymology: remote, online: access, etymologyDelay: .zero)
        session.showEtymology(true)
        await session.search("water").value
        await session.etymologyTask?.value
        #expect(session.etymologyEntries.map(\.source) == ["Test", WiktionaryEtymology.sourceLabel])
    }

    @Test func staleEtymologyIsDroppedAndPhrasesSkipLocalOrigin() async {
        let (access, _) = temporaryAccess()
        access.setEnabled(.wiktionaryEtymology, true)
        let remote = StubEtymology(["old": .found(wikiEntry)])
        let session = DictionarySession(
            service: TestDictionary(["old": "old adj", "new": "new adj",
                                     "level off": "level off stop rising. ORIGIN Latin libella."]),
            speaker: Speaker(), etymology: remote, online: access, etymologyDelay: .seconds(30))
        session.showEtymology(true)
        await session.search("old").value
        let pending = session.etymologyTask
        await session.search("new").value
        await pending?.value
        #expect(session.term == "new")
        #expect(session.etymologyEntries.isEmpty)
        #expect(await remote.requests.isEmpty)

        session.clear()
        #expect(session.etymologyTask == nil)
        #expect(!session.etymologyLoading)

        // A phrase entry's ORIGIN paragraph belongs to its headword, so phrases show none locally.
        await session.search("level off").value
        #expect(session.term == "level off")
        #expect(!session.etymologyEntries.contains { $0.source == "Test" })
        session.etymologyTask?.cancel()
    }
}
