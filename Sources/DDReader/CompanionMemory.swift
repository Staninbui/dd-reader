import Foundation

/// What the companion can pick up from the reader's own words, without asking a model: how
/// they like things explained, and what they are studying or do not know yet. Nothing on the
/// page, and nothing the companion says herself, ever gets here.
enum CompanionLearning {
    struct Fact: Equatable, Sendable {
        let text: String
        let kind: UserMemoryItem.Kind
    }

    static let shortest = 4
    static let longest = 60
    /// The same amount of sense takes more letters in English.
    private static func fits(_ text: String) -> Bool {
        let wide = text.unicodeScalars.contains { LanguageDetector.isCJK($0) }
        return text.count <= (wide ? longest : longest * 2)
    }

    private static let habits = [
        #"^我(比较|更|最|挺|很|还是|一般|平时|通常|向来|一直)*(不|不太|不怎么)?(喜欢|习惯|偏好|讨厌|爱看|爱用|爱听).{2,}"#,
        #"^我(更|比较|最)?受不了.{2,}"#,
        #"^(以后|往后|下次)(请|都|也|就|再|别|不要|不用|用|给|先|讲|说|解释|回答).{2,}"#,
        #"^(请|麻烦)?(别|不要)(再|总|老|总是|老是)(用|讲|说|叫|提|给).{2,}"#,
        #"(?i)^i (really |usually |always |don't |do not )?(prefer|like|hate)\b"#,
        #"^(私|僕|ぼく|俺)?.{0,20}(が好き|が苦手|のほうがいい)"#,
    ]
    private static let facts = [
        #"^我(现在|目前|以前|之前)?是(一名|一个|一位|个|名|位|学|做|搞|教|研究).{1,}"#,
        #"^我(现在|目前)?是.{0,8}(生|师|员|博士|教授|新手|小白|外行)$"#,
        #"^我(现在|目前)?的?(专业|方向|工作|职业|论文|研究|目标|母语)(方向|题目|内容)?是"#,
        #"^我(现在|目前|最近|正)*在?(学(?!完|到|会)|自学|准备(?!看|读|去|先|睡|写|用|买).{0,12}(考(?!虑)|面试|论文|答辩|比赛|报告|演讲|托福|雅思)|备考|研究(?!了)|写论文|做研究)"#,
        #"^我(还|也|从来|从|一直)?(没有|没|不)(学过|接触过|用过|读过|懂(?!了)|会(?!忘|再|去|来|有|是|被|放)|熟悉|了解).{2,}"#,
        #"^我(以前|之前|大学|已经)?(学过|懂(?!了)|会用|熟悉).{2,}"#,
        #"(?i)^i(('m| am) (a|an|studying|learning|preparing|working on)|'ve never| have never| don't know| do not know)\b.{3,}"#,
        #"^(私|僕|ぼく|俺)は.{1,30}(を勉強して|を研究して|を準備して|がわからない|の学生)"#,
    ]
    /// About the page or this conversation rather than about the reader.
    private static let passing = #"这|那|你|您|它|^(以后|往后|下次)再(说|聊|看|见)|此处|本页|本章|上面|下面|刚才|刚刚|选中|的意思|是说|想问|想知道|(?i)\b(this|that|these|those|here|it|you)\b|この|その|あの|ここ|それ|これ"#
    /// Told in passing, not in order to be written down. Said with 记住, it is the reader's choice.
    private static let personal = #"病|症|抑郁|焦虑|怀孕|离婚|分手|吃药|手术|治疗|医院|贷款|房贷|破产|年薪|收入|信仰|宗教|入党|签证|(?i)\b(sick|ill|pregnant|divorce|depress\w*|anxi\w*|loan|salary|religio\w*|visa)\b"#

    /// The first thing worth keeping in what the reader typed or said.
    static func fact(in line: String) -> Fact? {
        for sentence in sentences(line) {
            if sentence.hasSuffix("？") || sentence.hasSuffix("?") { continue }
            let text = sentence.trimmingCharacters(in: CharacterSet(charactersIn: "。！!；;，,、～~… "))
            guard text.count >= shortest, fits(text),
                  !["吗", "嗎", "呢", "么", "麼", "か"].contains(where: text.hasSuffix), // kept
                  !matches(text, passing), !matches(text, personal),
                  UserMemoryRules.refusal(text) == nil else { continue }
            if habits.contains(where: { matches(text, $0) }) { return Fact(text: text, kind: .habit) }
            if facts.contains(where: { matches(text, $0) }) { return Fact(text: text, kind: .learned) }
        }
        return nil
    }

    /// Marks at the end stay in place, so a question can be told from a statement.
    private static func sentences(_ line: String) -> [String] {
        line.replacingOccurrences(of: #"([。！？!?；;\n])"#, with: "$1\u{1}", options: .regularExpression)
            .components(separatedBy: "\u{1}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// What is left of a line without what the reader said about themselves: 以后讲短一点 asks nothing.
    private static func asked(in line: String) -> String {
        sentences(line).filter { fact(in: $0) == nil }.joined()
    }

    /// What a sentence is about, with liking or not liking left out. Two with the same
    /// subject are one opinion that changed.
    static func subject(_ text: String) -> String {
        let words = Script.simplified(text).replacingOccurrences(
            of: #"(?i)我|比较|更|最|挺|很|还是|一般|平时|通常|向来|一直|现在|目前|以前|之前|已经|从来|不太|不怎么|不|没有|没|喜欢|讨厌|习惯|偏好|爱看|爱用|爱听|学过|了解|熟悉|懂|会|了|\b(i|i'm|am|really|usually|always|don't|do|not|prefer|like|hate)\b|\s"#,
            with: "", options: .regularExpression)
        return words.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        Script.simplified(text).range(of: pattern, options: .regularExpression) != nil
    }

    /// She asks 懂了吗 only after explaining something, not after small talk.
    static func isQuestion(_ line: String) -> Bool {
        let line = asked(in: line)
        return matches(line, #"？|\?|什么|为什么|为啥|怎么|如何|哪|意思|讲|解释|说说|区别|总结|翻译|吗$|呢$|(?i)\b(what|why|how|explain|mean|difference)\b|なに|何|なぜ|どう|教えて|説明|意味"#)
            && !matches(line, #"你好|在吗|几岁|你是谁|叫什么|吃了|元気"#)
    }

    // MARK: 懂了 and 没懂

    // kept: begin, stored in the memory file as every version wrote it, and known to the model
    static let unclear = "还没弄懂："
    static let clear = "已经弄懂："
    /// Kept after an explanation that got through the second time.
    static let simplerHelps = "没听懂时，打个比方就懂"
    // kept: end

    /// A line of the memory as the reader sees it: what she wrote herself in the app's language,
    /// the reader's own words untouched.
    static func shown(_ item: UserMemoryItem) -> String {
        guard item.author == .companion else { return item.text }
        if item.text == simplerHelps { return tr("没听懂时，打个比方就懂") }
        if item.text.hasPrefix(unclear) { return tr("还没弄懂：\(String(item.text.dropFirst(unclear.count)))") }
        if item.text.hasPrefix(clear) { return tr("已经弄懂：\(String(item.text.dropFirst(clear.count)))") }
        return item.text
    }

    /// What 没懂 is about: the reader's question, when it still says something without the page.
    static func topic(of question: String) -> String? {
        let text = ExplainRequest.collapse(asked(in: question)).trimmingCharacters(in: CharacterSet(charactersIn: "？?。！! "))
        guard text.count >= 3, fits(text), !matches(text, passing), !matches(text, personal),
              UserMemoryRules.refusal(text) == nil else { return nil }
        return text
    }

    /// Asked again for the reader when they press 没懂.
    static func again(_ language: CompanionLanguage) -> String {
        CompanionLine.again.words(in: language)
    }
}

/// Things the reader asks her about the memory itself. The app answers these, so they work
/// without a model and nothing is sent.
enum CompanionRecall: Equatable, Sendable {
    /// How far they are, in which books.
    case progress
    /// What she remembers about them.
    case memory

    static func parse(_ line: String) -> CompanionRecall? {
        let line = Script.simplified(line)
        func asks(_ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }
        if asks(#"你(还|都)*(记得|记住)(了)?(我的?)?(什么|哪些|多少)(?!是|叫|意思)|你(还|都)*(知道|了解)我(的)?(什么|哪些|多少)|(关于我|我的)的?记忆|(私|僕|ぼく)のこと.*(覚えて|知って)|(?i)\bwhat (do|can) you (remember|know) about me\b|\bwhat have you noted\b"#) { return .memory }
        if asks(#"(上次|之前|昨天|我)?(读|看)到(了)?(哪|第几)|(阅读|读书)进度|(我|最近)正?在?(读|看)(什么|哪些|哪几本)书|どこまで読んだ|(?i)\b(where|how far) (was|am|did|have) i\b.*\b(read|reading|get|got|book)|\breading progress\b|\bwhat (am i|have i been) reading\b"#) { return .progress }
        return nil
    }

    static func progressLine(_ books: [String], language: CompanionLanguage) -> String {
        guard !books.isEmpty else { return CompanionLine.noBooks.words(in: language) }
        return CompanionLine.reading.words(in: language) + "\n" + books.joined(separator: "\n")
    }

    static func memoryLine(count: Int, paused: Bool, language: CompanionLanguage) -> String {
        if paused { return CompanionLine.memoryPaused.words(in: language) }
        if count == 0 { return CompanionLine.memoryEmpty.words(in: language) }
        if count == 1, language == .english { return "I remember one thing. It's in the window, so change or delete it if you like." }
        return CompanionLine.memoryCount.words(in: language).replacingOccurrences(of: "{count}", with: String(count))
    }
}

/// An earlier visit to the open book, for greeting a reader who comes back.
struct EarlierVisit: Equatable, Sendable {
    let fingerprint: String
    /// One-based.
    let page: Int
    let at: Date

    /// Closing a book for a moment is not coming back to it.
    static let shortest: TimeInterval = 30 * 60

    func nudge(for fingerprint: String?, now: Date) -> CompanionNudge? {
        let away = now.timeIntervalSince(at)
        guard fingerprint == self.fingerprint, away >= Self.shortest else { return nil }
        return .returning(page: page, away: Self.length(away))
    }

    // kept: begin, for the model
    static func length(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600)
        if hours < 1 { return "半个多小时" }
        return hours < 24 ? "\(hours) 小时" : "\(hours / 24) 天"
    }
    // kept: end
}

extension UserMemoryStore {
    /// Something the companion picked up, and what it took the place of.
    struct Learned: Equatable {
        let item: UserMemoryItem
        var replaced: UserMemoryItem?
    }

    /// Writes down what she picked up. A newer opinion takes the place of the one she had
    /// noted on the same subject; what the reader wrote themselves is never replaced.
    func learn(_ fact: CompanionLearning.Fact, at now: Date = Date()) -> Learned? {
        guard learns, !paused else { return nil }
        guard case let .saved(item) = add(fact.text, kind: fact.kind, author: .companion, at: now) else { return nil }
        let subject = CompanionLearning.subject(fact.text)
        let old = subject.count < 2 ? nil : items.first {
            $0.id != item.id && $0.author == .companion && CompanionLearning.subject($0.text) == subject
        }
        if let old { remove(old.id) }
        dropOldLearned()
        return Learned(item: item, replaced: old)
    }

    /// 没懂: the question is kept until it is clear.
    func markUnclear(_ topic: String, at now: Date = Date()) -> Learned? {
        guard var learned = learn(.init(text: CompanionLearning.unclear + topic, kind: .learned), at: now) else { return nil }
        if let old = items.first(where: { $0.text == CompanionLearning.clear + topic }) {
            remove(old.id)
            learned.replaced = old
        }
        return learned
    }

    /// 懂了: only a question that was unclear before is worth a line.
    func markClear(_ topic: String, at now: Date = Date()) -> Learned? {
        guard learns, !paused, let old = items.first(where: { $0.text == CompanionLearning.unclear + topic }),
              case let .saved(item) = add(CompanionLearning.clear + topic, kind: .learned, author: .companion, at: now) else { return nil }
        remove(old.id)
        return Learned(item: item, replaced: old)
    }

    /// Takes back what was just written down, and brings back what it had replaced.
    func undo(_ learned: Learned) {
        remove(learned.item.id)
        if let old = learned.replaced { restore(old) }
    }
}
