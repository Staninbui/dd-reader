import Foundation
import Testing
@testable import DDReader

struct CompanionPersonaTests {
    private let everyone = PixelLibrary.builtIn.map(\.id)

    @Test func everyPetTalksItsOwnWayInEveryLanguage() throws {
        var samples: Set<String> = []
        for id in everyone {
            let persona = CompanionPersona.forModel(id)
            for language in CompanionLanguage.allCases {
                let speech = try #require(persona.speech(in: language), "\(id)")
                samples.insert(speech.sample)
                let prompt = CompanionPrompt.system(persona: persona, language: language)
                #expect(prompt.contains(persona.name(in: language)))
                #expect(prompt.contains(speech.habit))
                #expect(prompt.contains(speech.sample))
                // Explanations have to stay readable.
                #expect(prompt.contains("口癖只出现一次"))
                #expect(prompt.contains("公式、数字、术语和引用的原文照原样写"))
            }
            #expect(CompanionLanguage.detect(persona.name(in: .japanese)) == .japanese)
        }
        #expect(samples.count == everyone.count * CompanionLanguage.allCases.count)
        // The others are told nothing of the kind.
        #expect(!CompanionPrompt.system(persona: .forModel("Hiyori")).contains("口癖"))
    }

    @Test func offlineLinesAreInCharacter() {
        for id in everyone {
            let persona = CompanionPersona.forModel(id)
            for language in CompanionLanguage.allCases {
                let nudges: [CompanionNudge] = [.greeting, .selection, .lingering(minutes: 7), .fastReading(pages: 6),
                                                 .returning(page: 12, away: "3 天")]
                for nudge in nudges {
                    let line = nudge.offlineLine(persona: persona, page: 12, language: language)
                    #expect(!line.contains("{") && !line.isEmpty, "\(id): \(line)")
                    #expect(CompanionLanguage.detect(line, latin: language == .english ? .english : .chinese) == language, "\(line)")
                    #expect(line.count <= CompanionPrompt.replyLimit * (language == .english ? 2 : 1), "\(line)")
                }
                #expect(CompanionNudge.greeting.offlineLine(persona: persona, page: 1, language: language)
                    .contains(persona.name(in: language)))
                #expect(CompanionNudge.lingering(minutes: 7).offlineLine(persona: persona, page: 12, language: language).contains("12"))
                #expect(!CompanionNudge.lingering(minutes: 7).offlineLine(persona: persona, page: 0, language: language).contains("0"))
            }
        }
        #expect(CompanionNudge.greeting.offlineLine(persona: .forModel("cat"), page: 1).hasSuffix("喵！"))
        #expect(CompanionNudge.greeting.offlineLine(persona: .forModel("dog"), page: 1, language: .japanese).hasSuffix("わん！"))
    }

    @Test func notesAreKeptInPlainWords() {
        func plain(_ id: String, _ line: String) -> String { CompanionPersona.forModel(id).plain(line) }
        #expect(plain("cat", "先看分母，这个式子就好懂多了喵。") == "先看分母，这个式子就好懂多了。")
        #expect(plain("cat", "この式はわかりやすいにゃ。") == "この式はわかりやすい。")
        #expect(plain("dog", "一章读完啦，你好厉害汪！") == "一章读完啦，你好厉害！")
        #expect(plain("dog", "一章読みきったね、すごいわん！") == "一章読みきったね、すごい！")
        #expect(plain("ellie", "划重点！这句是结论，记下来，冲呀！") == "这句是结论，记下来！")
        #expect(plain("ellie", "ここ重要だよっ！この一文が結論。") == "この一文が結論。")
        #expect(plain("turing", "哔，解析完成。要点有两个。") == "解析完成。要点有两个。")
        #expect(plain("turing", "ピピッ、解析完了。要点は二つデス。") == "解析完了。要点は二つです。")
        #expect(plain("yuanbao", "嗯～不急嘛，一节一节来。") == "不急嘛，一节一节来。")
        #expect(plain("doctor", "咳咳，依老夫看，要先弄清条件。") == "要先弄清条件。")
        #expect(plain("doctor", "おっほん。条件を確かめるのじゃ。") == "条件を確かめるのじゃ。")
        #expect(plain("cat", "Look at the denominator first, meow.") == "Look at the denominator first.")
        #expect(plain("dog", "Great job, woof!") == "Great job!")
        #expect(plain("turing", "Beep. Analysis complete.") == "Analysis complete.")
        #expect(plain("yuanbao", "Mmm… no rush.") == "no rush.")
        #expect(plain("doctor", "Ahem. Check the conditions first.") == "Check the conditions first.")
        // Words that only look like a habit stay.
        #expect(plain("cat", "The cat said meow twice.") == "The cat said meow twice.")
        #expect(plain("cat", "小猫喵喵叫的那段") == "小猫喵喵叫的那段")
        #expect(plain("dog", "それは構わん。") == "それは構わん。")
        #expect(plain("dog", "汪！") == "汪！")
        #expect(plain("Hiyori", "诶嘿，好厉害！") == "诶嘿，好厉害！")
    }

    @Test func theNoteCarriesThePlainAnswer() {
        let exchange = CompanionExchange(question: "分母是什么？", answer: "是归一化项喵。", speaker: "味增",
                                         documentFingerprint: "f", pageIndex: 0, source: nil, stopped: false,
                                         plainAnswer: CompanionPersona.forModel("cat").plain("是归一化项喵。"))
        #expect(exchange.noteThought == "我问：分母是什么？\n味增：是归一化项。")
        #expect(exchange.copyText == "是归一化项喵。")
    }

    @Test func aNameInFrontIsDroppedInBothLanguages() {
        let turing = CompanionPersona.forModel("turing")
        #expect(CompanionPrompt.tidy("图灵：哔，完成。", persona: turing) == "哔，完成。")
        #expect(CompanionPrompt.tidy("チューリング：ピピッ、完了デス。", persona: turing) == "ピピッ、完了デス。")
    }
}
