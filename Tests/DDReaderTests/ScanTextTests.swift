import Foundation
import Testing
@testable import DDReader

/// The texts are what macOS gave for scanned samples.
struct ScanTextTests {
    @Test(arguments: [
        ("守 灯 塔 的 ⼈ 天 没 亮 就 下 ⼭ 去 了 港 ⼝ ｡ 芯", "守灯塔的人天没亮就下山去了港口。芯"),
        ("三 十 年 来 , 今 晚 的 记 录 比 平 时 长 , 他", "三十年来,今晚的记录比平时长,他"),
        ("｢ 気 圧 は 下 が り ､ 風 は 北 東 か ら ｣ と", "「気圧は下がり、風は北東から」と"),
        ("五 ･ 六 ｷ ﾛ ｣ ｡ 最 後 の", "五・六キロ」。最後の"),
        ("天 ⽓", "天气")
    ])
    func blanksBetweenCharactersGo(_ written: String, _ read: String) {
        #expect(ScanText.cleaned(written) == read)
    }

    @Test(arguments: [
        "The lantern keeper walked down to the harbour.", "守灯塔的人天没亮就下山去了港口。", "東京 大阪 名古屋", "第 3 章 灯塔 Lantern",
        "안녕하세요 세계 여러분", "ＡＢＣ　商店", "", " ", "港の灯台守は、\n夜が明ける前に"
    ])
    func ordinaryTextStaysAsItIs(_ text: String) {
        #expect(ScanText.cleaned(text) == text)
    }

    @Test func latinWordsKeepTheirBlanks() {
        #expect(ScanText.cleaned("这 是 Deep Learning 的 书 , 第 3 章") == "这是 Deep Learning 的书,第 3 章")
    }

    @Test func everyCharacterKnowsItsPlace() {
        let written = "今 夜\nの 記 ⼈"
        let lines = ScanText.joined(written)
        #expect(lines.text == "今夜\nの記人" && lines.offsets == [0, 2, 3, 4, 6, 8])
        let whole = ScanText.joined(written, acrossLines: true)
        #expect(whole.text == "今夜の記人" && whole.offsets == [0, 2, 4, 6, 8])
        #expect(ScanText.joined("灯 塔", spaced: true).text == "灯塔")
        #expect(ScanText.joined("lantern keeper", spaced: true).text == "lantern keeper")
    }

    @Test func aRadicalIsTheCharacterItLooksLike() {
        #expect(ScanText.unified("天⽓很好 ⼭⼝") == "天气很好 山口")
        #expect(ScanText.unified("⻅⻓⻛⻬ ⻑い⻝い ⻋⻔⻢⻥⻦⻨⻩⻰⻳⻚⻜") == "见长风齐 長い食い 车门马鱼鸟麦黄龙龟页飞")
        #expect(ScanText.unified("plain") == "plain")
    }

    /// No sign for a radical may be left over, or the character cannot be found or looked up.
    @Test func everyRadicalHasItsCharacter() {
        // The ones without a counterpart, or with one that needs two units. Recognition never writes them.
        let without: Set<UInt32> = [0x2E80, 0x2E87, 0x2E91, 0x2E95, 0x2E9A, 0x2EAA, 0x2EAE, 0x2EB5, 0x2EB7, 0x2EB8, 0x2EBD, 0x2EC7, 0x2ECA,
                                    0x2ED5, 0x2EDE, 0x2EE1]
        for value in Array(UInt32(0x2E80)...0x2EF3) + Array(0x2F00...0x2FD5) where !without.contains(value) {
            let sign = String(Unicode.Scalar(value)!), read = ScanText.unified(sign)
            #expect(read != sign && read.utf16.count == 1, "\(sign) \(String(value, radix: 16))")
        }
    }

    /// The scraps an upright page comes back in, and boxes as tall as its columns.
    @Test func uprightPagesAreToldFromOthers() {
        let scraps = "か ず 油\nて い\n下 り\nが 明\n灯 守 は\n前 に\nた\nだ ､ 毎 晩\n十 年 の\n量 を\n夜\nの\nけ る"
        let columns = (0..<13).map { CGRect(x: 100 + CGFloat($0) * 24, y: 60, width: 20, height: 590) }
        #expect(ScanText.isUpright(lines: columns, text: scraps))
        #expect(ScanText.isUpright(lines: [columns[0]] + (0..<12).map { CGRect(x: 100, y: CGFloat($0) * 20, width: 40, height: 14) }, text: scraps))
        let rows = (0..<6).map { CGRect(x: 70, y: 100 + CGFloat($0) * 20, width: 460, height: 14) }
        #expect(!ScanText.isUpright(lines: rows, text: "港 の 灯 台 守 は ､ 夜 が 明 け る 前 に 坂 を 下 り"))
        // A page across with a tall picture caption beside it, and one in English.
        #expect(!ScanText.isUpright(lines: rows + [columns[0]], text: "港 の 灯 台 守 は ､ 夜 が 明 け る 前 に"))
        #expect(!ScanText.isUpright(lines: columns, text: "A tall column of English words"))
    }
}
