// Scanned pages, whose text PDFKit recognizes.
extension LanguageTable {
    static let scan = #"""
        正在识别这页的文字…
        繁 正在辨識這頁的文字…
        en Reading the text on this page…
        ja このページの文字を読み取っています…

        第一次识别要准备一会儿，通常不到一分钟…
        繁 第一次辨識要準備一會兒，通常不到一分鐘…
        en Getting ready to read scans for the first time. This usually takes less than a minute…
        ja 初めての読み取りなので準備しています。たいてい1分もかかりません…

        这里没有认出文字
        繁 這裡沒有辨識出文字
        en No text was recognized here
        ja ここでは文字を読み取れていません

        这页有几行没认出来
        繁 這頁有幾行沒辨識出來
        en Some lines on this page could not be read
        ja このページには読み取れなかった行があります

        这页有几行没认出来，下次打开 DD Reader 时会重新准备再认
        繁 這頁有幾行沒辨識出來，下次打開 DD Reader 時會重新準備再辨識
        en Some lines on this page could not be read. DD Reader will prepare again and retry the next time it opens
        ja このページには読み取れなかった行があります。次に DD Reader を開いたときに準備し直して、もう一度読み取ります

        还有 {0} 页扫描页没认出文字，这次没查到那里。横排的页翻到那里，等认出来再问
        繁 還有 {0} 頁掃描頁沒辨識出文字，這次沒查到那裡。橫排的頁翻到那裡，等辨識好再問
        en {0} scanned {0|page has|pages have} no usable text yet and {0|was|were} not searched. If the text runs across the page, turn to it, wait until it is read, then ask again
        ja スキャンページ{0}ページ分は、使える文字がまだないため調べていません。横書きのページは、開いて読み取りが終わってから、もう一度聞いてください

        竖排的扫描页，系统认不准字的顺序，还不能查词
        繁 直排的掃描頁，系統認不準字的順序，還不能查詞
        en This scan is set vertically. macOS gets its characters in the wrong order, so words can’t be looked up yet
        ja 縦書きのスキャンページは、システムが文字の順序を正しく読み取れないため、まだ単語を調べられません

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

        {0} 页扫描页还没认出文字，没有搜到那里。横排的页翻到那里，等认出来就能搜
        繁 {0} 頁掃描頁還沒辨識出文字，沒有搜到那裡。橫排的頁翻到那裡，等辨識好就能搜
        en {0} scanned {0|page has|pages have} no usable text yet and {0|was|were} not searched. If the text runs across the page, turn to it, wait a moment, then search again
        ja スキャンページ{0}ページ分は、使える文字がまだないため検索していません。横書きのページは、開いて読み取りが終わると検索できます

        用到了从扫描页认出来的文字，可能有错字，引用前请看一眼原页
        繁 用到了從掃描頁辨識出來的文字，可能有錯字，引用前請看一眼原頁
        en Uses text read from scanned pages, which may contain mistakes. Check the page before quoting
        ja スキャンページから読み取った文字を使っています。誤りがあるかもしれないので、引用する前に元のページを確かめてください
        """#
}
