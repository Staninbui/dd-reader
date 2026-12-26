// The offline dictionary and the word book.
extension LanguageTable {
    static let wordBook = #"""
        离线词典 ECDICT
        繁 離線詞典 ECDICT
        en Offline Dictionary ECDICT
        ja オフライン辞書 ECDICT

        常用度 {0}
        繁 常用度 {0}
        en Commonness {0}
        ja 使用頻度 {0}

        最常用
        繁 最常用
        en very common
        ja とてもよく使う

        很常用
        繁 很常用
        en common
        ja よく使う

        较常用
        繁 較常用
        en fairly common
        ja わりと使う

        不太常用
        繁 不太常用
        en less common
        ja あまり使わない

        少见
        繁 少見
        en rare
        ja まれ

        词形：{0}
        繁 詞形：{0}
        en Forms: {0}
        ja 変化形：{0}

        {0} 是 {1} 的{2}
        繁 {0} 是 {1} 的{2}
        en {0} is the {2} of {1}
        ja {0} は {1} の{2}

        也是 {0} 的{1}
        繁 也是 {0} 的{1}
        en Also the {1} of {0}
        ja {0} の{1}でもある

        过去式
        繁 過去式
        en past tense
        ja 過去形

        过去分词
        繁 過去分詞
        en past participle
        ja 過去分詞

        现在分词
        繁 現在分詞
        en present participle
        ja 現在分詞

        第三人称单数
        繁 第三人稱單數
        en third person singular
        ja 三人称単数

        复数
        繁 複數
        en plural
        ja 複数形

        比较级
        繁 比較級
        en comparative
        ja 比較級

        最高级
        繁 最高級
        en superlative
        ja 最上級

        中考
        繁 中考
        en Zhongkao
        ja 中考

        高考
        繁 高考
        en Gaokao
        ja 高考

        四级
        繁 四級
        en CET-4
        ja CET-4

        六级
        繁 六級
        en CET-6
        ja CET-6

        考研
        繁 考研
        en Postgraduate exam
        ja 大学院入試

        托福
        繁 托福
        en TOEFL
        ja TOEFL

        雅思
        繁 雅思
        en IELTS
        ja IELTS

        生词本
        繁 生字本
        en Word Book
        ja 単語帳

        生词本…
        繁 生字本…
        en Word Book…
        ja 単語帳…

        查词
        繁 查詞
        en Words
        ja 単語

        查过的词都在这里（⇧⌘B）
        繁 查過的詞都在這裡（⇧⌘B）
        en Every word you looked up (⇧⌘B)
        ja 調べた単語はすべてここにあります（⇧⌘B）

        最近查的在前
        繁 最近查的在前
        en Latest First
        ja 新しい順

        查得多的在前
        繁 查得多的在前
        en Most Looked Up First
        ja 調べた回数順

        按字母顺序
        繁 依字母順序
        en A to Z
        ja アルファベット順

        查到释义的单词和短语自动记在这里，连同所在的句子，只存在这台 Mac 上。想背下来，可以导出到 Anki。
        繁 查到釋義的單字和片語自動存在這裡，連同所在的句子，只存在這台 Mac 上。想背下來，可以匯出到 Anki。
        en Words and phrases you look up are kept here with their sentences, only on this Mac. To learn them by heart, export them to Anki.
        ja 調べた単語とフレーズは、文と一緒に自動でここに残ります。保存先はこのMacだけです。覚えたいときはAnkiに書き出せます。

        搜索单词、释义或例句
        繁 搜尋單字、釋義或例句
        en Search words, meanings or sentences
        ja 単語、語釈、例文を検索

        哪本书的词
        繁 哪本書的單字
        en Words from which book
        ja どの本の単語か

        排列顺序
        繁 排列順序
        en Order
        ja 並び順

        全部书
        繁 全部書籍
        en All Books
        ja すべての本

        {0}（正在读）
        繁 {0}（正在看）
        en {0} (open now)
        ja {0}（開いている本）

        导出到 Anki…
        繁 匯出到 Anki…
        en Export to Anki…
        ja Ankiに書き出す…

        再显示 {0} 个
        繁 再顯示 {0} 個
        en Show {0} More
        ja あと{0}語を表示

        还没有生词。在书里双击一个单词，查到释义后就会出现在这里。
        繁 還沒有生字。在書裡按兩下一個單字，查到釋義後就會出現在這裡。
        en No words yet. Double-click a word in a book and it appears here once it is found.
        ja まだ単語がありません。本の中の単語をダブルクリックして意味が見つかると、ここに表示されます。

        {0} 个词
        繁 {0} 個詞
        en {0} {0|word|words}
        ja {0}語

        查过 {0} 次
        繁 查過 {0} 次
        en looked up {0} times
        ja {0}回調べた

        全部释义
        繁 全部釋義
        en Full Entry
        ja 全文を表示

        去掉
        繁 移除
        en Remove
        ja 削除

        已去掉「{0}」
        繁 已移除「{0}」
        en Removed “{0}”
        ja 「{0}」を削除しました

        书库里找不到《{0}》
        繁 書庫裡找不到《{0}》
        en “{0}” is not in the library
        ja ライブラリに「{0}」が見つかりません
        """#
}
