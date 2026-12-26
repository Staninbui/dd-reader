// Marks under looked-up words, and the glossary of a book.
extension LanguageTable {
    static let glossary = #"""
        标出查过的词
        繁 標出查過的詞
        en Mark Looked-Up Words
        ja 調べた単語に印を付ける

        标出 / 不标查过的词
        繁 標出 / 不標查過的詞
        en Mark / don't mark looked-up words
        ja 調べた単語の印を表示 / 非表示

        用淡淡的点线标出查过的词
        繁 用淡淡的點線標出查過的詞
        en Words you looked up have a faint dotted line
        ja 調べた単語に薄い点線を付けます

        不再标出查过的词，按 ⇧⌘U 换回来
        繁 不再標出查過的詞，按 ⇧⌘U 換回來
        en Looked-up words are no longer marked. ⇧⌘U brings the marks back
        ja 調べた単語の印を消しました。⇧⌘Uで元に戻せます

        在书里用淡淡的点线标出这些词
        繁 在書裡用淡淡的點線標出這些詞
        en Mark these words in books with a faint dotted line
        ja 本の中でこれらの単語に薄い点線を付ける

        本书术语表
        繁 本書術語表
        en Glossary of This Book
        ja この本の用語集

        本书术语表…
        繁 本書術語表…
        en Glossary of This Book…
        ja この本の用語集…

        打开本书术语表
        繁 開啟本書術語表
        en Open the glossary of this book
        ja この本の用語集を開く

        本书译法
        繁 本書譯法
        en In this book
        ja この本での訳

        本书译法：{0}
        繁 本書譯法：{0}
        en In this book: {0}
        ja この本での訳：{0}

        写下固定的译法，按回车
        繁 寫下固定的譯法，按 Return
        en Type a fixed translation, press Return
        ja 決まった訳を入力してReturn

        这个词在本书里的译法
        繁 這個詞在本書裡的譯法
        en How this word is translated in this book
        ja この本でのこの単語の訳

        已记进本书术语表
        繁 已記進本書術語表
        en Added to the glossary of this book
        ja この本の用語集に登録しました

        已从术语表去掉「{0}」
        繁 已從術語表移除「{0}」
        en Removed “{0}” from the glossary
        ja 用語集から「{0}」を削除しました

        译文没用上术语表里的：{0}
        繁 譯文沒用上術語表裡的：{0}
        en Glossary terms this translation does not use: {0}
        ja この訳文で使われていない用語集の訳：{0}

        还没有打开书
        繁 還沒有開啟書籍
        en No book is open
        ja 本が開かれていません

        给这本书的术语固定一个译法。查到这个词时先给你的译法，翻译整句时也会尽量用上，页面上用短横线标出。只存在这台 Mac 上。
        繁 給這本書的術語固定一個譯法。查到這個詞時先給你的譯法，翻譯整句時也會盡量用上，頁面上用短橫線標出。只存在這台 Mac 上。
        en Fix how terms of this book are translated. Your translation comes first when you look the word up, is used in whole sentences where possible, and the word gets a dashed line on the page. Kept only on this Mac.
        ja この本の用語の訳を決めておけます。その単語を調べると決めた訳が最初に出て、文の翻訳でもできるだけ使われ、ページでは破線が付きます。保存先はこのMacだけです。

        原文里的术语
        繁 原文裡的術語
        en Term in the text
        ja 原文の用語

        固定的译法
        繁 固定的譯法
        en Fixed translation
        ja 決まった訳

        加入
        繁 加入
        en Add
        ja 追加

        术语表是跟着书走的。先打开一本书，再回到这里。
        繁 術語表是跟著書走的。先開啟一本書，再回到這裡。
        en Each book has a glossary of its own. Open a book first, then come back here.
        ja 用語集は本ごとにあります。先に本を開いてから、ここに戻ってください。

        这本书还没有术语。在上面写一条，或者查一个词，点「详情」，填「本书译法」。
        繁 這本書還沒有術語。在上面寫一條，或者查一個詞，點「詳情」，填「本書譯法」。
        en This book has no terms yet. Add one above, or look a word up, click “More” and fill in “In this book”.
        ja この本にはまだ用語がありません。上に入力するか、単語を調べて「詳しく」を押し、「この本での訳」に入力してください。

        {0} 条术语
        繁 {0} 條術語
        en {0} {0|term|terms}
        ja {0}件の用語

        译成{0}时用
        繁 譯成{0}時用
        en for translations into {0}
        ja {0}への翻訳で使用

        {0} 的译法
        繁 {0} 的譯法
        en Translation of {0}
        ja {0} の訳
        """#
}
