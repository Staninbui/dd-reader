import Foundation

/// Something she says without a model, in the language she speaks.
struct CompanionLine: Sendable {
    let chinese: String
    let japanese: String
    let english: String

    func words(in language: CompanionLanguage) -> String {
        switch language {
        case .chinese: Script.forReader(chinese)
        case .japanese: japanese
        case .english: english
        }
    }

    // kept: begin, spoken lines, each beside its other languages
    static let remembered = CompanionLine(chinese: "好，我记住了。", japanese: "うん、覚えておくね。", english: "Got it, I'll remember that.")
    static let known = CompanionLine(chinese: "这个我已经记着啦。", japanese: "それはもう覚えているよ。", english: "I already have that one.")
    static let notWritten = CompanionLine(chinese: "没能写到硬盘上，退出后这条会丢。", japanese: "ディスクに書けなかったから、終了すると忘れちゃう。",
                                          english: "I couldn't save that to disk, so I'll forget it when you quit.")
    static let again = CompanionLine(chinese: "我还没懂。换个更简单的说法，打个比方再讲一次。",
                                     japanese: "まだわからない。もっと簡単な言い方で、たとえ話でもう一度教えて。",
                                     english: "I still don't get it. Say it again more simply, with a comparison.")
    static let noBooks = CompanionLine(chinese: "还没有阅读记录呢，先打开一本书吧。", japanese: "まだ読書の記録がないみたい。",
                                       english: "There's no reading history yet. Open a book first.")
    static let reading = CompanionLine(chinese: "你最近在读：", japanese: "最近読んでいるのはこれだよ。", english: "Here's what you've been reading:")
    static let memoryPaused = CompanionLine(chinese: "记忆现在暂停着，在打开的窗口里可以恢复。",
                                            japanese: "いまは記憶をお休みしているよ。開いたウィンドウで再開できるよ。",
                                            english: "My memory is paused. You can turn it back on in the window I opened.")
    static let memoryEmpty = CompanionLine(chinese: "我还没记下什么。对我说「记住……」，我就记下来。",
                                           japanese: "まだ何も覚えていないよ。「覚えて：…」と言ってくれたら覚えるね。",
                                           english: "I haven't noted anything yet. Say \"Remember: …\" and I will.")
    static let memoryCount = CompanionLine(chinese: "我记得 {count} 条，都摆在窗口里了，改掉、删掉都行。",
                                           japanese: "{count}個覚えているよ。ウィンドウに全部出したから、直しても消してもいいよ。",
                                           english: "I remember {count} things. They're all in the window, so change or delete any you like.")

    // Lines for a character without words of her own.
    static let lingering = CompanionLine(chinese: "第 {page} 页已经看了 {minutes} 分钟啦，要不要眨眨眼、伸个懒腰？",
                                         japanese: "{page}ページ、もう{minutes}分だね。ちょっと目を休めない？",
                                         english: "That's {minutes} minutes on page {page}. How about a blink and a stretch?")
    static let lingeringSomewhere = CompanionLine(chinese: "看了好久啦，歇一下眼睛吧？", japanese: "けっこう読んだね。ちょっと休憩しよっか？",
                                                  english: "You've been at it a while. Rest your eyes for a moment?")
    static let selection = CompanionLine(chinese: "这段有点难吗？单击我就可以问我哦。", japanese: "そこ、難しい？クリックしてくれたら聞いてね。",
                                         english: "Is that part tricky? Click me and ask away.")
    static let fastReading = CompanionLine(chinese: "一下子翻了 {pages} 页！在找什么吗？", japanese: "一気に{pages}ページめくったね！何か探してるの？",
                                           english: "{pages} pages in one go! Looking for something?")
    static let greeting = CompanionLine(chinese: "我是{name}，今天也一起读书吧！", japanese: "{name}だよ。今日も一緒に読もうね！",
                                        english: "I'm {name}. Let's read together today!")
    static let returning = CompanionLine(chinese: "你回来啦！上次读到第 {page} 页，接着看吧！", japanese: "おかえり！前は{page}ページまで読んだね。続きを読もう！",
                                         english: "Welcome back! You were on page {page}. Let's pick it up there!")
    static let laterReminder = CompanionLine(chinese: "这章还有 {count} 处没弄懂。",
                                             japanese: "この章にはまだわからないところが{count}か所あるよ。",
                                             english: "There are {count} things left to review in this chapter.")

    static let everyLine = [remembered, known, notWritten, again, noBooks, reading, memoryPaused, memoryEmpty, memoryCount,
                            lingering, lingeringSomewhere, selection, fastReading, greeting, returning, laterReminder]
    // kept: end

    static func laterReminderText(count: Int, language: CompanionLanguage) -> String {
        if language == .english && count == 1 {
            return "There is 1 thing left to review in this chapter."
        }
        return laterReminder.words(in: language).replacingOccurrences(of: "{count}", with: String(count))
    }
}

/// The two ways of writing Chinese.
enum Script {
    /// Chinese as the reader reads it: words the tables know in Traditional Chinese when the app is
    /// set to it, otherwise as they are.
    static func forReader(_ chinese: String) -> String {
        guard AppLanguage.current == .traditional else { return chinese }
        return LanguageTable.words(for: chinese, context: nil, arguments: [], in: .traditional)
    }

    /// Simplified characters, for matching what the reader typed against words listed here, and for a
    /// voice that learned from Simplified text. Japanese stays as it is.
    static func simplified(_ text: String) -> String {
        guard !text.unicodeScalars.contains(where: LanguageDetector.isKana) else { return text }
        return text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }
}

/// Dates that English writes in another order.
enum AppDate {
    static func english(_ date: Date, year: Bool, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = AppLanguage.english.locale
        formatter.dateFormat = year ? "MMM d, yyyy" : "MMM d"
        return formatter.string(from: date)
    }
}

/// `a、b、c`, or `a, b, c`.
func listed(_ items: some Sequence<String>) -> String {
    items.joined(separator: tr("、"))
}
