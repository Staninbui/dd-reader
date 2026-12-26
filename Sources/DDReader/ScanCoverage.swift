import Foundation

/// How much of a scanned page its recognized text leaves out. PDFKit says neither when it is done nor
/// whether it got everything: a page can come back with half of its lines and look finished. So the
/// picture is asked: what stands there like a line of print, with no recognized line over it?
struct ScanCoverage: Sendable {
    let box: CGRect
    let width: Int
    let height: Int
    /// Row by row from the top of the page.
    private let dark: [Bool]

    /// Nil when the sheet is too dark, or too evenly gray, to tell print from paper.
    init?(box: CGRect, width: Int, height: Int, gray: [UInt8]) {
        guard width > 0, height > 0, gray.count == width * height else { return nil }
        var counts = [Int](repeating: 0, count: 256)
        for value in gray { counts[Int(value)] += 1 }
        // Old paper is not white. Most of a page of text is paper, so its shade is the common light one.
        var paper = 255, seen = 0
        while paper > 0, seen + counts[paper] < gray.count * 3 / 10 {
            seen += counts[paper]
            paper -= 1
        }
        guard paper > 100 else { return nil }
        let limit = UInt8(paper - max(36, paper / 4))
        self.box = box
        self.width = width
        self.height = height
        dark = gray.map { $0 < limit }
    }

    /// Lines of print that none of `lines` stands over. `lines` are the boxes of the recognized lines, in
    /// page coordinates. Zero when there is nothing to compare with, such as upright Japanese text.
    func missed(lines: [CGRect]) -> Int {
        let lines = lines.filter { $0.width > 0 && $0.height > 0 }
        guard !lines.isEmpty else { return 0 }
        let across = CGFloat(width) / max(1, box.width), down = CGFloat(height) / max(1, box.height)
        let tall = lines.map { $0.height * down }.sorted()[lines.count / 2]
        let wide = lines.map { $0.width * across }.sorted()[lines.count / 2]
        guard tall >= 4, tall <= 60, wide > tall * 2 else { return 0 }

        var open = dark
        for line in lines {
            // Boxes sit tight around the letters, and a sheet is seldom quite straight.
            let area = line.insetBy(dx: -line.height, dy: -line.height * 0.3)
            let left = max(0, Int((area.minX - box.minX) * across)), right = min(width, Int((area.maxX - box.minX) * across) + 1)
            let top = max(0, Int((box.maxY - area.maxY) * down)), bottom = min(height, Int((box.maxY - area.minY) * down) + 1)
            guard left < right, top < bottom else { continue }
            for row in top..<bottom { for column in left..<right { open[row * width + column] = false } }
        }
        return Self.blocks(in: open, width: width, height: height, joining: Int(tall.rounded()))
            .reduce(0) { $0 + prints(in: $1, of: open, size: tall) }
    }

    /// Worth a word to the reader: more than a stray line, and a real share of the page.
    static func isPartial(missed: Int, read: Int) -> Bool { missed >= 2 && missed * 6 >= missed + read }

    private struct Block {
        var left: Int, right: Int, top: Int, bottom: Int
        var width: Int { right - left + 1 }
        var height: Int { bottom - top + 1 }
    }

    /// Stretches of ink that touch once the blanks between words are closed.
    private static func blocks(in dots: [Bool], width: Int, height: Int, joining gap: Int) -> [Block] {
        // Runs of each row, joined over short blanks, then joined with the runs they touch in the row above.
        var parents: [Int] = [], blocks: [Block] = []
        func root(_ index: Int) -> Int {
            var index = index
            while parents[index] != index {
                parents[index] = parents[parents[index]]
                index = parents[index]
            }
            return index
        }
        var above: [(start: Int, end: Int, id: Int)] = []
        for row in 0..<height {
            var runs: [(start: Int, end: Int)] = []
            let base = row * width
            for column in 0..<width where dots[base + column] {
                if let last = runs.last, column - last.end - 1 <= gap { runs[runs.count - 1].end = column }
                else { runs.append((column, column)) }
            }
            var here: [(start: Int, end: Int, id: Int)] = []
            var first = 0
            for run in runs {
                while first < above.count, above[first].end < run.start { first += 1 }
                let id = parents.count
                parents.append(id)
                blocks.append(Block(left: run.start, right: run.end, top: row, bottom: row))
                var other = first
                while other < above.count, above[other].start <= run.end {
                    let mine = root(id), theirs = root(above[other].id)
                    if mine != theirs {
                        parents[mine] = theirs
                        let (a, b) = (blocks[mine], blocks[theirs])
                        blocks[theirs] = Block(left: min(a.left, b.left), right: max(a.right, b.right),
                                               top: min(a.top, b.top), bottom: max(a.bottom, b.bottom))
                    }
                    other += 1
                }
                here.append((run.start, run.end, id))
            }
            above = here
        }
        return parents.indices.filter { parents[$0] == $0 }.map { blocks[$0] }
    }

    /// How many lines of print a block is. Rules, pictures and specks are none.
    private func prints(in block: Block, of dots: [Bool], size: CGFloat) -> Int {
        guard CGFloat(block.width) >= size * 6, CGFloat(block.height) >= size * 0.45 else { return 0 }
        let rows = (block.top...block.bottom).map { row in
            (block.left...block.right).reduce(0) { $0 + (dots[row * width + $1] ? 1 : 0) }
        }
        let ink = Double(rows.reduce(0, +)) / Double(block.width * block.height)
        guard ink > 0.06, ink < 0.6 else { return 0 }
        if CGFloat(block.height) <= size * 1.9 { return 1 }
        // Several lines grown together: full rows and emptier ones take turns, about a line apart.
        let most = rows.max() ?? 0
        var lines = 0, inside = false
        for count in rows {
            if !inside, Double(count) > Double(most) * 0.45 {
                lines += 1
                inside = true
            } else if inside, Double(count) < Double(most) * 0.25 { inside = false }
        }
        guard lines > 1 else { return 0 }
        let apart = CGFloat(block.height) / CGFloat(lines)
        return apart >= size * 0.8 && apart <= size * 2.6 ? lines : 0
    }
}

/// Whether this copy of the app has recognized a scan on this Mac before.
///
/// The first time, macOS prepares what it recognizes with for each app, which took about half a minute
/// on a fast Mac, and keeps it in the app's own cache folder. What it keeps there can also be incomplete:
/// every page then lacks the same kind of lines, at every start, until it is made anew.
struct ScanReadiness {
    private static let readyKey = "DDReader.scan.ready"
    private static let repairKey = "DDReader.scan.repair"
    private static let repairedKey = "DDReader.scan.repaired"
    static let modelFolder = "com.apple.e5rt.e5bundlecache"

    let defaults: UserDefaults
    /// This build of the app on this version of macOS. Either being new means preparing again.
    let build: String

    init(defaults: UserDefaults = .standard, build: String = Self.thisBuild) {
        self.defaults = defaults
        self.build = build
    }

    static let thisBuild: String = {
        let made = Bundle.main.executableURL.flatMap {
            try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
        }
        return ProcessInfo.processInfo.operatingSystemVersionString + " " + String(Int(made?.timeIntervalSince1970 ?? 0))
    }()

    var isReady: Bool { defaults.string(forKey: Self.readyKey) == build }

    func markReady() {
        if !isReady { defaults.set(build, forKey: Self.readyKey) }
    }

    /// Lines are missing on a page. Returns whether the next start makes the prepared files anew: once for
    /// each build, because a page can also be hard to read, and then nothing is gained by it.
    func askForRepair() -> Bool {
        guard defaults.string(forKey: Self.repairedKey) != build else { return false }
        defaults.set(true, forKey: Self.repairKey)
        return true
    }

    /// Before the first page is shown. Only ever touches what macOS keeps for this app, in this app's cache folder.
    func repairIfAsked(caches: URL? = Self.ownCaches) {
        guard defaults.bool(forKey: Self.repairKey) else { return }
        defaults.removeObject(forKey: Self.repairKey)
        defaults.set(build, forKey: Self.repairedKey)
        defaults.removeObject(forKey: Self.readyKey)
        guard let caches else { return }
        try? FileManager.default.removeItem(at: caches.appendingPathComponent(Self.modelFolder))
    }

    static var ownCaches: URL? {
        guard let name = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(name)
    }
}
