import Foundation
import Testing
@testable import DDReader

/// The texts are what macOS gave for scanned samples: stretches of a line, in an order of their own.
struct ReadingOrderTests {
    static let chinese = """
        守 灯 塔 的 ⼈ 天 没 亮 就 下 ⼭ 去 了 港 ⼝ ｡ 芯
        , 再 把 天 ⽓ 写 进 ⼀ 本 窄 窄 的 账 簿 ｡ 海 ⾯ 的 情 形 对 不 上 了 ｡
        三 ⼗ 年 来 , 今 晚 的 记 录 ⽐ 平 时 ⻓ , 他 每 天 晚 上 都 量 ⼀ 遍 灯 油 , 剪 ⻬ 灯
        因 为 墙 上 的 仪 器 开 始 和
        “ ⽓ 压 在 降 , ⼀ 个 数 字 , 图 上 有 ⼀ 处 暗 礁 东 北 ⻛ ｡ “ 他 写 道 , “ 凌 晨 四 点 ⼆ ⼗ 分 , 他 犹 豫 了 ⼀ 下 , ⼜ 在 下 ⾯ 画 了 两 道 线 ｡ , 官 ⽅ 的 海 图 从 来 没 有 标 过 ｡
        能 ⻅ 度 五 点 六 公 ⾥ ｡ ” 写 到 最 后
        书 桌 上 ⽅ 挂 着 祖 ⺟ 画 的 海 岸 图 ,
        """
    /// The same lines as they stand on the paper, cut the way PDFKit cut them.
    static let chineseLines = [
        ["守 灯 塔 的 ⼈ 天 没 亮 就 下 ⼭ 去 了 港 ⼝ ｡", "三 ⼗ 年 来 ,", "他 每 天 晚 上 都 量 ⼀ 遍 灯 油 , 剪 ⻬ 灯"],
        ["芯", ", 再 把 天 ⽓ 写 进 ⼀ 本 窄 窄 的 账 簿 ｡", "今 晚 的 记 录 ⽐ 平 时 ⻓ ,", "因 为 墙 上 的 仪 器 开 始 和"],
        ["海 ⾯ 的 情 形 对 不 上 了 ｡"],
        [],
        ["“ ⽓ 压 在 降 ,", "东 北 ⻛ ｡ “ 他 写 道 , “ 凌 晨 四 点 ⼆ ⼗ 分 ,", "能 ⻅ 度 五 点 六 公 ⾥ ｡ ” 写 到 最 后"],
        ["⼀ 个 数 字 ,", "他 犹 豫 了 ⼀ 下 , ⼜ 在 下 ⾯ 画 了 两 道 线 ｡", "书 桌 上 ⽅ 挂 着 祖 ⺟ 画 的 海 岸 图 ,"],
        ["图 上 有 ⼀ 处 暗 礁", ", 官 ⽅ 的 海 图 从 来 没 有 标 过 ｡"]
    ]

    /// Boxes as tight as the ink, on a sheet that lies 0.4° askew. A mark fills a third of its square.
    static func rows(_ lines: [[String]], in raw: String, em: CGFloat = 13, x: CGFloat = 72, y: CGFloat = 700) throws -> [ReadingOrder.Row] {
        var pieces: [(range: NSRange, box: CGRect)] = []
        let source = raw as NSString
        for (row, line) in lines.enumerated() {
            var left = x
            for piece in line {
                let range = source.range(of: piece)
                try #require(range.location != NSNotFound, "\(piece)")
                var box = CGRect.null
                for character in piece where character != " " {
                    let ink: (CGFloat, CGFloat) = ",｡､｣”".contains(character) ? (0.08, 0.38) : "“｢".contains(character) ? (0.6, 0.92) : (0.05, 0.95)
                    let middle = y - CGFloat(row) * em * 1.5 + (left - 306) * tan(0.4 * .pi / 180)
                    box = box.union(CGRect(x: left + ink.0 * em, y: middle - em / 2, width: (ink.1 - ink.0) * em, height: em))
                    left += em
                }
                pieces.append((range, box))
            }
        }
        // In the order of the file, as PDFKit names them.
        pieces.sort { $0.range.location < $1.range.location }
        let units = Array(raw.utf16)
        return ReadingOrder.lines(pieces.map(\.box)) {
            ReadingOrder.reach(from: units[NSMaxRange(pieces[$0].range) - 1], to: units[pieces[$1].range.location])
        }.map { line in
            ReadingOrder.Row(ranges: line.map { pieces[$0].range }, box: line.reduce(CGRect.null) { $0.union(pieces[$1].box) })
        }
    }

    @Test func aScrambledPageReadsLineByLine() throws {
        let rows = try Self.rows(Self.chineseLines, in: Self.chinese)
        #expect(rows.count == 6)
        let reading = ReadingOrder.read(Self.chinese, rows: rows)
        #expect(reading.plain == """
            守灯塔的人天没亮就下山去了港口。三十年来,他每天晚上都量一遍灯油,剪齐灯芯,再把天气写进一本窄窄的账簿。\
            今晚的记录比平时长,因为墙上的仪器开始和海面的情形对不上了。
            “气压在降,东北风。“他写道, “凌晨四点二十分,能见度五点六公里。”写到最后一个数字,他犹豫了一下,又在下面画了两道线。\
            书桌上方挂着祖母画的海岸图,图上有一处暗礁,官方的海图从来没有标过。
            """)
    }

    @Test(arguments: [
        ("灯塔", ["灯 塔"]), ("灯芯", ["灯", "芯"]), ("最后一个", ["最 后", "⼀ 个"]), ("和海面", ["和", "海 ⾯"]),
        ("海岸图,图上", ["海 岸 图 ,", "图 上"]), ("记录比平时长", ["记 录 ⽐ 平 时 ⻓"]), ("港口。三十年", ["港 ⼝ ｡", "三 ⼗ 年"])
    ])
    func whatWasFoundIsMarkedWhereItStands(_ words: String, _ places: [String]) throws {
        let reading = ReadingOrder.read(Self.chinese, rows: try Self.rows(Self.chineseLines, in: Self.chinese))
        let found = (reading.text as NSString).range(of: words)
        try #require(found.location != NSNotFound)
        let ranges = reading.ranges(of: found)
        #expect(ranges.map { (Self.chinese as NSString).substring(with: $0) } == places)
        #expect(reading.place(of: ranges[0].location) == found.location)
    }

    @Test func piecesOfOneLineAreCopiedAsOneLine() throws {
        let rows = try Self.rows(Self.chineseLines, in: Self.chinese)
        #expect(ReadingOrder.read(Self.chinese, rows: rows).isScrambled)
        #expect(!ReadingOrder.read("灯 塔\n账 簿", rows: []).isScrambled)
        func box(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 60, height: 13) }
        #expect(ReadingOrder.text(of: [("三 ⼗ 年 来 ,", box(280, 700)), ("剪 ⻬ 灯 ", box(400, 700.8)), ("芯", box(72, 680)), (", 再 把 天 ⽓", box(85, 680.1))])
            == "三十年来,剪齐灯\n芯,再把天气")
        #expect(ReadingOrder.text(of: []).isEmpty)
    }

    @Test func textInOrderStaysInOrder() throws {
        let raw = """
            今 夜 の 記 録 は い つ も よ り ⻑ い ｡ 壁 の 計 器 が ､ 海 の よ う す と ⻝ い ち が い は じ め た か
            ら で あ る ｡
            ｢ 気 圧 は 下 が り ､ ⾵ は 北 東 か ら ｣ と 彼 は 書 い た ｡ ｢ 午 前 四 時 ⼆ ⼗ 分 ､ ⾒ 通 し
            は
            五 ･ 六 ｷ ﾛ ｣ ｡ 最 後 の 数 字
            """
        let lines = raw.components(separatedBy: "\n")
        let rows = try Self.rows([[lines[0]], [lines[1]], [], [String(lines[2].prefix(47)), String(lines[2].dropFirst(48)), "は\n五".prefix(1).description], [lines[4]]], in: raw)
        // The one は found first is another: only the joined text is compared.
        #expect(rows.count == 5 || rows.count == 4)
        let text = ReadingOrder.read(raw, rows: rows).text
        #expect(text.contains("海のようすと食いちがいはじめたからである。"))
        #expect(text.contains("今夜の記録はいつもより長い。壁の計器が"))
    }

    /// 1.15 characters of white after ｡ and before ｢ are no gap between columns.
    @Test func marksLeaveRoomBesideThem() {
        #expect(ReadingOrder.reach(from: 0xFF61, to: 0xFF62) > 1.2)
        #expect(ReadingOrder.reach(from: 0x2C, to: 0x4ED6) > 0.8 && ReadingOrder.reach(from: 0x2C, to: 0x4ED6) < 1.3)
        #expect(ReadingOrder.reach(from: 0x706F, to: 0x5854) == 0.6)
        #expect(ReadingOrder.reach(from: 0x2C, to: 0x61) == 0.6, "English keeps its narrow gaps")
        #expect(ReadingOrder.reach(from: nil, to: 0x4ED6) == 0.6)
    }

    @Test func columnsComeOneAfterTheOther() throws {
        // Two columns of three lines, two characters apart, under a heading and above a note as wide as both.
        let raw = "甲 甲 甲 甲 甲 ｡\n子 子 子 子 子 子\n乙 乙 乙 乙 乙 乙\n丑 丑 丑 丑 丑 丑\n丙 丙 丙 ｡\n寅 寅 寅 ｡\n题 题 题 题\n注 注 注 注 注 注 注 注 注 注"
        func boxes(_ x: CGFloat, _ y: CGFloat, _ count: Int, _ em: CGFloat = 13) -> CGRect { CGRect(x: x, y: y, width: CGFloat(count) * em, height: em) }
        let pieces = raw.components(separatedBy: "\n").map { (raw as NSString).range(of: $0) }
        let places = [boxes(72, 600, 6).insetBy(dx: 4, dy: 0), boxes(176, 600, 6), boxes(72, 580, 6), boxes(176, 580, 6), boxes(72, 560, 4), boxes(176, 560, 4),
                      boxes(100, 660, 4, 20), boxes(72, 500, 14)]
        let units = Array(raw.utf16)
        let lines = ReadingOrder.lines(places) { ReadingOrder.reach(from: units[NSMaxRange(pieces[$0]) - 1], to: units[pieces[$1].location]) }
        #expect(lines.count == 8, "the columns stay apart")
        let reading = ReadingOrder.read(raw, rows: lines.map { ReadingOrder.Row(ranges: [pieces[$0[0]]], box: places[$0[0]]) })
        #expect(reading.plain == "题题题题\n甲甲甲甲甲。乙乙乙乙乙乙丙丙丙。\n子子子子子子丑丑丑丑丑丑寅寅寅。\n注注注注注注注注注注")
    }

    @Test func textWithoutABoxIsKept() {
        let raw = "灯 塔 港 ⼝\n账 簿"
        let reading = ReadingOrder.read(raw, rows: [ReadingOrder.Row(ranges: [NSRange(location: 0, length: 3)], box: CGRect(x: 0, y: 0, width: 26, height: 13))])
        #expect(reading.plain == "灯塔\n港口账簿")
        #expect(ReadingOrder.read(raw, rows: []).text == "灯塔港口账簿")
        #expect(ReadingOrder.read("", rows: []).text.isEmpty)
        #expect(reading.ranges(of: NSRange(location: 0, length: 0)).isEmpty && reading.ranges(of: NSRange(location: 0, length: 99)).isEmpty)
    }
}

struct SentenceUnitTests {
    /// The sentence a fragment stands in, by the rules `SentenceScope` uses.
    private func sentence(_ fragment: String, in text: String) throws -> String {
        let source = text as NSString
        let units = SentenceUnits.split(text)
        let words = units.map { source.substring(with: $0) }
        let place = source.range(of: fragment)
        let at = try #require(units.firstIndex { NSIntersectionRange($0, place).length > 0 })
        let stops = units.indices.filter { SentenceUnits.boundary(after: $0, in: words) != .inside }
        let start = stops.last { $0 < at }.map { $0 + 1 } ?? 0, end = stops.first { $0 >= at } ?? units.count - 1
        return ScanText.cleaned(source.substring(with: NSUnionRange(units[start], units[end])))
    }

    /// Lines of recognized text put together: the full stop at a line's end touches the next character.
    @Test(arguments: [
        ("帳 ⾯", "三十年のあいだ、細長い帳面に天気を書きつけてきた。"), ("記 録", "今夜の記録はいつもより長い。"),
        ("計 器", "壁の計器が、海のようすと食いちがいはじめたからである。"), ("気 圧", "「気圧は下がり、風は北東から」と彼は書いた。"),
        ("午 前", "「午前四時二十分、見通しは五・六キロ」。"), ("最 後", "最後の数字のところで少し迷い、それから二度、下線を引いた。")
    ])
    func recognizedJapaneseEndsAtItsStops(_ word: String, _ whole: String) throws {
        let text = "い っ た ｡三 ⼗ 年 の あ い だ ､ 細 ⻑ い 帳 ⾯ に 天 気 を 書 き つ け て き た ｡今 夜 の 記 録 は い つ も よ り ⻑ い ｡ 壁 の 計 器 が ､ "
            + "海 の よ う す と ⻝ い ち が い は じ め た から で あ る ｡｢ 気 圧 は 下 が り ､ ⾵ は 北 東 か ら ｣ と 彼 は 書 い た ｡｢ 午 前 四 時 ⼆ ⼗ 分 ､ ⾒ 通 しは五 ･ 六 ｷ ﾛ ｣ ｡ "
            + "最 後 の 数 字 の と こ ろ で 少 し 迷 い ､ そ れ か ら ⼆ 度 ､ 下 線 を 引 い た ｡"
        #expect(try sentence(word, in: text) == whole)
    }

    @Test(arguments: [
        ("灯油", "三十年来，他每天晚上都量一遍灯油。"), ("气压", "“气压在降，东北风。”"), ("写道", "他写道。"), ("为什么", "为什么？！"), ("标过", "官方的海图（见图 3。）从来没有标过。")
    ])
    func ordinaryTextWithoutSpacesHasSentencesToo(_ word: String, _ whole: String) throws {
        let text = "天没亮就去了港口。三十年来，他每天晚上都量一遍灯油。“气压在降，东北风。”他写道。为什么？！官方的海图（见图 3。）从来没有标过。"
        #expect(try sentence(word, in: text) == whole)
    }

    @Test func aQuoteAndADecimalPointGoOn() throws {
        #expect(try sentence("気圧", in: "「気圧が下がる。」と彼は言った。次の日。") == "「気圧が下がる。」と彼は言った。")
        #expect(try sentence("気 圧", in: "｢ 気 圧 が 下 が る ｡ ｣ と 彼 は 言 っ た ｡ 次 の 日 ｡") == "「気圧が下がる。」と彼は言った。")
        #expect(try sentence("精度", in: "精度は９３．５％である．次に速度を示す．") == "精度は９３．５％である．")
    }

    @Test func englishIsCutAsBefore() throws {
        let text = "See Fig. 4 for the O(n log n) bound. Smith et al. report 3.14 ms in Eq. (2), e.g. for x. Next trial!"
        #expect(try sentence("bound", in: text) == "See Fig. 4 for the O(n log n) bound.")
        #expect(try sentence("report", in: text) == "Smith et al. report 3.14 ms in Eq. (2), e.g. for x.")
        #expect(SentenceUnits.split("for the O(n log n) bound").count == 4)
    }

    @Test func theSentenceKeptWithAWordEndsAtAWideStop() {
        let text = "天没亮就去了港口。三十年来，他量一遍灯油。「気圧。」と。"
        func kept(_ word: String) -> String { VocabularyContext.sentence(in: text, around: (text as NSString).range(of: word)) }
        #expect(kept("灯油") == "三十年来，他量一遍灯油。")
        #expect(kept("港口") == "天没亮就去了港口。")
        #expect(kept("と") == "と。")
        #expect(VocabularyContext.sentence(in: "abc", around: NSRange(location: 3, length: 0)) == "abc")
    }
}
