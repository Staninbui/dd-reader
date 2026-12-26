// Scanned pages, whose text PDFKit recognizes.
extension LanguageTable {
    static let scan = #"""
        正在识别这页的文字…
        繁 正在辨識這頁的文字…
        en Reading the text on this page…
        ja このページの文字を読み取っています…

        正在识别这页的文字，好了就查你点的这个词
        繁 正在辨識這頁的文字，好了就查你點的這個詞
        en Reading the text on this page. The word you clicked is looked up as soon as it is ready
        ja このページの文字を読み取っています。終わったら、クリックした単語を調べます

        文字认出来了，可以查词，可能有错字
        繁 文字辨識好了，可以查詞，可能有錯字
        en Text recognized. You can look up words now, though some may be misread
        ja 文字を読み取りました。単語を調べられますが、誤りがあるかもしれません

        这页没认出文字
        繁 這頁沒辨識出文字
        en No text was found on this page
        ja このページから文字を読み取れませんでした

        这个文件不允许复制文字，所以扫描页不识别
        繁 這個檔案不允許拷貝文字，所以掃描頁不辨識
        en This file does not allow copying text, so its scanned pages are not read
        ja このファイルはテキストのコピーを許可していないため、スキャンページは読み取りません

        识别自扫描页
        繁 辨識自掃描頁
        en Read from a scan
        ja スキャンから読み取り

        识别自扫描页，可能有错字
        繁 辨識自掃描頁，可能有錯字
        en Read from a scan, so it may contain mistakes
        ja スキャンから読み取った文字です。誤りがあるかもしれません

        {0}（识别自扫描页，可能有错字）
        繁 {0}（辨識自掃描頁，可能有錯字）
        en {0} (read from a scan, may contain mistakes)
        ja {0}（スキャンから読み取り、誤りの可能性あり）

        {0} 页扫描页还没认出文字，没有搜到那里。翻到那一页，等认出来就能搜
        繁 {0} 頁掃描頁還沒辨識出文字，沒有搜到那裡。翻到那一頁，等辨識好就能搜
        en {0} scanned {0|page has|pages have} no recognized text yet and {0|was|were} not searched. Turn to a page and wait a moment, then it can be
        ja スキャンページ{0}ページ分は、まだ文字を読み取っていないため検索していません。そのページを開いて読み取りが終わると検索できます

        用到了从扫描页认出来的文字，可能有错字，引用前请看一眼原页
        繁 用到了從掃描頁辨識出來的文字，可能有錯字，引用前請看一眼原頁
        en Uses text read from scanned pages, which may contain mistakes. Check the page before quoting
        ja スキャンページから読み取った文字を使っています。誤りがあるかもしれないので、引用する前に元のページを確かめてください
        """#
}
