// Looking up, translating and explaining a selection, and the languages of a text.
extension LanguageTable {
    static let lookup = #"""
        发音
        繁 發音
        en Speak
        ja 発音

        停止
        繁 停止
        en Stop
        ja 停止

        复制查询词
        繁 拷貝查詢詞
        en Copy Term
        ja 調べた語をコピー

        词源
        繁 詞源
        en Etymology
        ja 語源

        释义
        繁 釋義
        en Definition
        ja 語釈

        在浏览器中打开词条
        繁 在瀏覽器中開啟詞條
        en Open Entry in Browser
        ja ブラウザで項目を開く

        展开
        繁 展開
        en Expand
        ja 展開

        词组与单词
        繁 片語與單字
        en Phrases and words
        ja フレーズと単語

        切换短语、单词或原形，不改变 PDF 选区
        繁 切換片語、單字或原形，不改變 PDF 選取範圍
        en Switch between the phrase, a word or its base form. The selection in the PDF stays.
        ja フレーズ、単語、原形を切り替えます。PDFの選択範囲は変わりません

        释义或词源
        繁 釋義或詞源
        en Definition or etymology
        ja 語釈または語源

        在本地释义和词源之间切换
        繁 在本機釋義和詞源之間切換
        en Switch between the dictionary definition and the etymology
        ja 辞書の語釈と語源を切り替えます

        本地释义
        繁 本機釋義
        en Dictionary definition
        ja 辞書の語釈

        收起
        繁 收起
        en Collapse
        ja 折りたたむ

        只显示前几行释义
        繁 只顯示前幾行釋義
        en Show only the first few lines
        ja 最初の数行だけを表示

        显示完整释义
        繁 顯示完整釋義
        en Show the full definition
        ja 語釈をすべて表示

        收起释义
        繁 收起釋義
        en Collapse definition
        ja 語釈を折りたたむ

        展开释义
        繁 展開釋義
        en Expand definition
        ja 語釈を展開

        {0}语音
        繁 {0}語音
        en {0} voice
        ja {0}の音声

        无语音
        繁 無語音
        en No voice
        ja 音声なし

        这台 Mac 没有{0}语音，可以在系统设置「辅助功能 › 朗读内容」里下载
        繁 這部 Mac 沒有{0}語音，可以在系統設定「輔助使用 › 語音內容」裡下載
        en This Mac has no {0} voice. You can download one in System Settings › Accessibility › Spoken Content.
        ja このMacには{0}の音声がありません。システム設定の「アクセシビリティ › 読み上げコンテンツ」でダウンロードできます

        {0}发音
        繁 {0}發音
        en {0} pronunciation
        ja {0}の発音

        本地词典
        繁 本機辭典
        en Dictionary
        ja 辞書

        选一个词查释义
        繁 選一個詞查釋義
        en Pick a word to look up
        ja 単語を選んで調べる

        详情
        繁 詳情
        en More
        ja 詳しく

        展开全文
        繁 顯示全文
        en Show All
        ja 全文を表示

        只留译文或释义
        繁 只留譯文或釋義
        en Show only the answer
        ja 訳または語釈だけを表示

        完整词条、改选区、重新翻译和 AI 解释
        繁 完整詞條、調整選取範圍、重新翻譯和 AI 解釋
        en The whole entry, the edges of the selection, translating again and AI Explanation
        ja 項目の全文、選択範囲の調整、再翻訳、AI解説

        正在查词…
        繁 正在查詞…
        en Looking it up…
        ja 辞書を引いています…

        【{0}】\n{1}
        繁 【{0}】\n{1}
        en [{0}]\n{1}
        ja 【{0}】\n{1}

        正在从维基词典查词源…
        繁 正在從維基詞典查詞源…
        en Looking up the etymology on Wiktionary…
        ja Wiktionaryで語源を調べています…

        选区较长，请从菜单选择单词或缩小选区。
        繁 選取範圍較長，請從選單選擇單字或縮小選取範圍。
        en The selection is long. Pick a word from the menu or select less.
        ja 選択範囲が長すぎます。メニューから単語を選ぶか、範囲を狭めてください。

        英语或英汉词典
        繁 英文或英漢辭典
        en an English dictionary
        ja 英語または英和の辞書

        {0}词典
        繁 {0}辭典
        en {0} dictionary
        ja {0}の辞書

        未检测到可用{0}词典。请在系统「词典」设置中启用{1}。
        繁 未偵測到可用{0}辭典。請在系統「辭典」設定中啟用{1}。
        en No {0} dictionary is available. Turn on {1} in the settings of the Dictionary app.
        ja 使える{0}の辞書がありません。「辞書」アプリの設定で{1}をオンにしてください。

        未找到可靠的短语释义。可从菜单切换到单词，或复制查询词。
        繁 未找到可靠的片語釋義。可從選單切換到單字，或拷貝查詢詞。
        en No reliable definition for this phrase. Pick a word from the menu, or copy the term.
        ja このフレーズの確かな語釈が見つかりません。メニューから単語に切り替えるか、調べた語をコピーしてください。

        未找到释义。可复制查询词，或在系统「词典」设置中启用其他词典。
        繁 未找到釋義。可拷貝查詢詞，或在系統「辭典」設定中啟用其他辭典。
        en No definition found. Copy the term, or turn on more dictionaries in the settings of the Dictionary app.
        ja 語釈が見つかりません。調べた語をコピーするか、「辞書」アプリの設定でほかの辞書をオンにしてください。

        本地词典没有这个词的词源。在菜单「DD Reader › 联网功能」中打开「从维基词典查词源」后，可以联网查询。
        繁 本機辭典沒有這個詞的詞源。在選單「DD Reader › 連網功能」中開啟「從維基詞典查詞源」後，可以連網查詢。
        en The dictionary has no etymology for this word. To look online, turn on Etymology from Wiktionary in DD Reader › Online Features.
        ja 辞書にはこの単語の語源がありません。「DD Reader › オンライン機能」で「Wiktionaryで語源を調べる」をオンにすると、オンラインで調べられます。

        这个查询词不适合查词源。
        繁 這個查詢詞不適合查詞源。
        en This term doesn't suit an etymology lookup.
        ja この語は語源の検索に向いていません。

        维基词典没有收录这个词的英语词源。
        繁 維基詞典沒有收錄這個詞的英文詞源。
        en Wiktionary has no English etymology for this word.
        ja Wiktionaryにはこの単語の英語の語源がありません。

        暂时连不上维基词典，稍后切回「词源」会再试一次。
        繁 暫時連不上維基詞典，稍後切回「詞源」會再試一次。
        en Can't reach Wiktionary right now. Come back to Etymology later and it will try again.
        ja 今はWiktionaryに接続できません。あとで「語源」に切り替えると、もう一度試します。

        macOS 词典
        繁 macOS 辭典
        en macOS Dictionary
        ja macOSの辞書

        macOS 词典 · 未见中文释义
        繁 macOS 辭典 · 未見中文釋義
        en macOS Dictionary · No Chinese definition
        ja macOSの辞書 · 中国語の語釈なし

        预览选区
        繁 預覽選取範圍
        en Preview
        ja プレビュー

        整句
        繁 整句
        en Sentence
        ja 文全体

        高亮
        繁 醒目標示
        en Highlight
        ja ハイライト

        记一笔⟦按钮⟧
        繁 記一筆
        en Note
        ja メモ

        问精灵⟦按钮⟧
        繁 問精靈
        en Companion
        ja マスコット

        问DD助手⟦按钮⟧
        繁 問DD助手
        en Assistant
        ja アシスタント

        固定到右侧栏
        繁 固定到右側邊欄
        en Pin to Right Sidebar
        ja 右サイドバーに固定

        关闭查询
        繁 關閉查詢
        en Close Lookup
        ja 検索パネルを閉じる

        起点 ←
        繁 起點 ←
        en Start ←
        ja 始点 ←

        起点 →
        繁 起點 →
        en Start →
        ja 始点 →

        终点 ←
        繁 終點 ←
        en End ←
        ja 終点 ←

        终点 →
        繁 終點 →
        en End →
        ja 終点 →

        查询文本
        繁 查詢文字
        en Lookup text
        ja 調べるテキスト

        修正后按回车查词
        繁 修正後按Return 查詞
        en Edit it and press Return to look it up
        ja 直してReturnキーを押すと調べます

        扩展到同栏整句，或恢复最初的选区
        繁 擴展到同欄整句，或恢復最初的選取範圍
        en Take in the whole sentence in this column, or go back to the first selection
        ja 同じ段の文全体に広げる、または最初の選択範囲に戻す

        按上次的样式标记选区 ⇧⌘H，右键可换颜色、下划线或删除线
        繁 按上次的樣式標記選取範圍 ⇧⌘H，右鍵可換顏色、底線或刪除線
        en Mark the selection in the last style ⇧⌘H. Right-click for colors, underline or strikethrough.
        ja 前回のスタイルでマークを付ける ⇧⌘H。右クリックで色、下線、取り消し線を選べます

        摘录或写下想法 ⇧⌘N
        繁 摘錄或寫下想法 ⇧⌘N
        en Keep the excerpt or write a thought ⇧⌘N
        ja 抜き書きや考えをメモ ⇧⌘N

        把选中的文字带去问读书精灵
        繁 把選取的文字帶去問讀書精靈
        en Ask the companion about the selected text
        ja 選択したテキストについてマスコットに聞く

        问精灵
        繁 問精靈
        en Ask Companion
        ja マスコットに聞く

        带着选中的文字打开DD助手
        繁 帶著選取的文字開啟DD助手
        en Open DD Assistant with the selected text
        ja 選択したテキストを持ってDDアシスタントを開く

        问DD助手
        繁 問DD助手
        en Ask DD Assistant
        ja DDアシスタントに聞く

        逐词调整范围
        繁 逐詞調整範圍
        en Adjust the range word by word
        ja 範囲を1語ずつ調整

        已保存笔记
        繁 已儲存筆記
        en Note saved
        ja メモを保存しました

        切换为浮窗
        繁 切換為浮動視窗
        en Switch to Floating Window
        ja フローティングに切り替え

        继续草稿⟦按钮⟧
        繁 繼續草稿
        en Draft
        ja 下書き

        ␣请核对断词
        繁 ␣請核對斷詞
        en ␣Check the word break.
        ja ␣単語の区切りを確認してください

        恢复选区
        繁 恢復選取範圍
        en Selection
        ja 元の範囲

        确认范围
        繁 確認範圍
        en Confirm Range
        ja 範囲を確認

        第 {0} 页  {1} ␣
        繁 第 {0} 頁  {1} ␣
        en Page {0}  {1}␣␣
        ja {0}ページ  {1}␣␣

        拖选同栏正文，松开预览。跨栏请切换到「自由选区」
        繁 拖選同欄內文，鬆開預覽。跨欄請切換到「自由選取範圍」
        en Drag over text in one column and let go to preview. To cross columns, switch to Free.
        ja 同じ段の本文をドラッグして放すとプレビューします。段をまたぐときは「自由」に切り替えてください

        允许跨栏拖选，切回「同栏查询」恢复锁栏
        繁 允許跨欄拖選，切回「同欄查詢」恢復鎖欄
        en Selections may cross columns. Switch back to Column to stay within one.
        ja 段をまたいで選択できます。「段内」に戻すと同じ段に限ります

        双击或长按左键查词，拖选松手即查询，Esc 取消。按住 ⌥ 悬停取词，⌥ 拖选锁定同栏
        繁 按兩下或長按左鍵查詞，拖選鬆手即查詢，Esc 取消。按住 ⌥ 停留取詞，⌥ 拖選鎖定同欄
        en Double-click or press and hold to look up a word. Drag and let go to look up text, Esc to cancel. Hold ⌥ and hover for one word, ⌥-drag to stay in one column.
        ja ダブルクリックか長押しで単語を調べます。ドラッグして放すとその範囲を調べ、Escで取り消します。⌥を押しながらポインタを合わせると単語を取得し、⌥ドラッグで同じ段に限ります

        第 {0}–{1} 页  ·  {2} 行
        繁 第 {0}–{1} 頁  ·  {2} 行
        en Pages {0}–{1}  ·  {2} {2|line|lines}
        ja {0}–{1}ページ  ·  {2}行

        第 {0} 页  ·  {1} 行
        繁 第 {0} 頁  ·  {1} 行
        en Page {0}  ·  {1} {1|line|lines}
        ja {0}ページ  ·  {1}行

        翻译选区
        繁 翻譯選取範圍
        en Translate Selection
        ja 選択範囲を翻訳

        Apple 翻译 · 设备端
        繁 Apple 翻譯 · 裝置端
        en Apple Translation · On device
        ja Apple翻訳 · デバイス上

        简体中文译文
        繁 簡體中文譯文
        en Translation
        ja 訳文

        Apple 翻译 · 设备端 · {0}
        繁 Apple 翻譯 · 裝置端 · {0}
        en Apple Translation · On device · {0}
        ja Apple翻訳 · デバイス上 · {0}

        Apple 翻译 · {0}
        繁 Apple 翻譯 · {0}
        en Apple Translation · {0}
        ja Apple翻訳 · {0}

        {0}译文
        繁 {0}譯文
        en {0} translation
        ja {0}の訳文

        原文是{0}，不用翻译。要译成别的语言，可以在「查询 › 翻译成」里换。
        繁 原文是{0}，不用翻譯。要譯成別的語言，可以在「查詢 › 翻譯成」裡換。
        en The original is already in {0}. To translate into another language, use Look Up › Translate Into.
        ja 原文は{0}なので翻訳は不要です。ほかの言語に訳すには「調べる › 翻訳先」で変更してください。

        正在检查{0}语言包…
        繁 正在檢查{0}語言包…
        en Checking the {0} languages…
        ja {0}の言語パックを確認中…

        正在准备语言包，请按系统提示操作。
        繁 正在準備語言包，請按系統提示操作。
        en Getting the languages ready. Follow the system's prompt.
        ja 言語パックを準備中です。システムの案内に従ってください。

        正在设备上翻译…
        繁 正在裝置上翻譯…
        en Translating on this Mac…
        ja デバイス上で翻訳中…

        重新检查
        繁 重新檢查
        en Check Again
        ja もう一度確認

        当前设备不支持{0}到{1}翻译。认错原文语言时，可以在「查询 › 原文语言」里固定。
        繁 目前裝置不支援{0}到{1}翻譯。認錯原文語言時，可以在「查詢 › 原文語言」裡固定。
        en This Mac can't translate from {0} into {1}. If the original language was detected wrongly, set it in Look Up › Original Language.
        ja このデバイスは{0}から{1}への翻訳に対応していません。原文の言語が誤って判定されたときは「調べる › 原文の言語」で固定できます。

        下载语言包
        繁 下載語言包
        en Download Languages
        ja 言語パックをダウンロード

        尚未安装{0}到{1}的语言包。下载后可离线翻译。
        繁 尚未安裝{0}到{1}的語言包。下載後可離線翻譯。
        en The languages for {0} into {1} aren't installed. Once downloaded, they work offline.
        ja {0}から{1}への言語パックがありません。ダウンロードするとオフラインで翻訳できます。

        语言包下载已取消或未完成，仍可继续查词。
        繁 語言包下載已取消或未完成，仍可繼續查詞。
        en The download was canceled or didn't finish. You can still look up words.
        ja 言語パックのダウンロードがキャンセルされたか、完了していません。単語は引き続き調べられます。

        重试
        繁 重試
        en Try Again
        ja 再試行

        译文和原文一样，可能认错了原文语言。可以在「查询 › 原文语言」里固定。
        繁 譯文和原文一樣，可能認錯了原文語言。可以在「查詢 › 原文語言」裡固定。
        en The translation is the same as the original. If the original language was detected wrongly, set it in Look Up › Original Language.
        ja 訳文が原文と同じです。原文の言語が誤って判定されたときは「調べる › 原文の言語」で固定できます。

        设备端翻译未完成，请检查语言包或调整选区。
        繁 裝置端翻譯未完成，請檢查語言包或調整選取範圍。
        en The translation didn't finish. Check the languages or change the selection.
        ja 翻訳が完了しませんでした。言語パックを確認するか、選択範囲を変えてください。

        重新翻译
        繁 重新翻譯
        en Translate Again
        ja もう一度翻訳

        美式
        繁 美式
        en American
        ja 米国

        英式
        繁 英式
        en British
        ja 英国

        澳式
        繁 澳式
        en Australian
        ja オーストラリア

        爱尔兰
        繁 愛爾蘭
        en Irish
        ja アイルランド

        印度
        繁 印度
        en Indian
        ja インド

        南非
        繁 南非
        en South African
        ja 南アフリカ

        日语
        繁 日文
        en Japanese
        ja 日本語

        韩语
        繁 韓文
        en Korean
        ja 韓国語

        普通话
        繁 普通話
        en Mandarin
        ja 標準中国語

        台湾国语
        繁 國語（台灣）
        en Taiwanese Mandarin
        ja 台湾華語

        粤语
        繁 粵語
        en Cantonese
        ja 広東語

        法国
        繁 法國
        en France
        ja フランス

        加拿大
        繁 加拿大
        en Canada
        ja カナダ

        德语
        繁 德文
        en German
        ja ドイツ語

        西班牙
        繁 西班牙
        en Spain
        ja スペイン

        墨西哥
        繁 墨西哥
        en Mexico
        ja メキシコ

        意大利语
        繁 義大利文
        en Italian
        ja イタリア語

        巴西
        繁 巴西
        en Brazil
        ja ブラジル

        葡萄牙
        繁 葡萄牙
        en Portugal
        ja ポルトガル

        俄语
        繁 俄文
        en Russian
        ja ロシア語

        翻译成
        繁 翻譯成
        en Translate Into
        ja 翻訳先

        原文语言
        繁 原文語言
        en Original Language
        ja 原文の言語

        自动识别读不准时，可以固定原文语言
        繁 自動辨識讀不準時，可以固定原文語言
        en Set the original language when it isn't detected correctly
        ja 自動判定がうまくいかないときに、原文の言語を固定できます

        自动识别
        繁 自動辨識
        en Detect Automatically
        ja 自動判定

        维基词典 · CC BY-SA 4.0
        繁 維基詞典 · CC BY-SA 4.0
        en Wiktionary · CC BY-SA 4.0
        ja Wiktionary · CC BY-SA 4.0

        词源 {0}：{1}
        繁 詞源 {0}：{1}
        en Etymology {0}: {1}
        ja 語源 {0}：{1}

        按住 ⌥ Option
        繁 按住 ⌥ Option
        en Hold ⌥ Option
        ja ⌥ Optionを押しながら

        按住 ⌃ Control
        繁 按住 ⌃ Control
        en Hold ⌃ Control
        ja ⌃ Controlを押しながら

        按住 fn
        繁 按住 fn
        en Hold fn
        ja fnを押しながら

        关闭⟦开关⟧
        繁 關閉
        en Off
        ja オフ

        拖选松手即查询
        繁 拖選鬆手即查詢
        en Look Up When a Drag Ends
        ja ドラッグを放したら調べる

        悬停查词
        繁 停留查詞
        en Look Up by Hovering
        ja ポインタを合わせて調べる

        普通拖选松开鼠标后直接显示查询，四个词以上（中日文十个字以上）自动翻译
        繁 普通拖選鬆開滑鼠後直接顯示查詢，四個詞以上（中日文十個字以上）自動翻譯
        en After an ordinary drag, the lookup shows at once. Four words or more (ten characters in Chinese or Japanese) are translated automatically.
        ja 普通にドラッグして放すと、すぐに検索結果を表示します。4語以上（中国語と日本語は10文字以上）は自動で翻訳します

        AI 解释
        繁 AI 解釋
        en AI Explanation
        ja AI解説

        接着问
        繁 接著問
        en Ask More
        ja 続けて聞く

        在DD助手里接着问这段
        繁 在DD助手裡接著問這段
        en Go on asking about this in DD Assistant
        ja この部分についてDDアシスタントで続けて聞く

        AI 解释 · {0}
        繁 AI 解釋 · {0}
        en AI Explanation · {0}
        ja AI解説 · {0}

        会把选中文字和前后少量原文（约 {0} 字）交给本机模型，不出本机，不收费。
        繁 會把選取文字和前後少量原文（約 {0} 字）交給這部 Mac 的模型，不會離開這部 Mac，不收費。
        en Gives the selected text and a little around it (about {0} characters) to the model on this Mac. Nothing leaves this Mac, and it's free.
        ja 選択したテキストと前後の原文（約{0}文字）をこのMacのモデルに渡します。外部には送信せず、料金もかかりません。

        点「AI 解释」后，会把选中文字和同页前后少量原文（共约 {0} 字）发送到 {1}，按服务商价格计费。不会发送文件名、路径、笔记或其他页面。
        繁 點「AI 解釋」後，會把選取文字和同頁前後少量原文（共約 {0} 字）傳送到 {1}，按服務商價格計費。不會傳送檔案名、路徑、筆記或其他頁面。
        en Clicking AI Explanation sends the selected text and a little around it on the same page (about {0} characters in all) to {1}, at the service's price. File names, paths, notes and other pages are never sent.
        ja 「AI解説」をクリックすると、選択したテキストと同じページの前後の原文（合計約{0}文字）を{1}に送信し、サービスの料金がかかります。ファイル名、パス、メモ、ほかのページは送信しません。

        本机模型正在生成…第一次使用时要先把模型载入内存，可能要等几十秒。
        繁 這部 Mac 的模型正在產生…第一次使用時要先把模型載入記憶體，可能要等幾十秒。
        en The model on this Mac is writing… The first time, it has to be loaded into memory, which can take a while.
        ja このMacのモデルが生成中です…初回はモデルをメモリに読み込むため、数十秒かかることがあります。

        正在等待 {0} 回复…
        繁 正在等待 {0} 回覆…
        en Waiting for {0}…
        ja {0}の返答を待っています…

        重新解释
        繁 重新解釋
        en Explain Again
        ja もう一度解説

        ␣· 可能出错，请对照原文
        繁 ␣· 可能出錯，請對照原文
        en ␣· May be wrong, check the original
        ja ␣· 間違うことがあります。原文と照らし合わせてください

        上文：…{0}
        繁 上文：…{0}
        en Before: …{0}
        ja 前の文：…{0}

        选中：{0}
        繁 選取：{0}
        en Selected: {0}
        ja 選択範囲：{0}

        下文：{0}…
        繁 下文：{0}…
        en After: {0}…
        ja 後の文：{0}…

        本机 · {0}
        繁 這部 Mac · {0}
        en This Mac · {0}
        ja このMac · {0}

        还没有设置 AI 服务。打开「AI 解释设置」选本机模型，或填写云端服务和 API key。
        繁 還沒有設定 AI 服務。開啟「AI 解釋設定」選這部 Mac 的模型，或填寫雲端服務和 API key。
        en No AI service is set up yet. Open AI Explanation Settings to pick a model on this Mac, or enter a cloud service and an API key.
        ja AIサービスがまだ設定されていません。「AI解説の設定」を開いて、このMacのモデルを選ぶか、クラウドサービスとAPIキーを入力してください。

        服务地址不对。示例：https://api.openai.com/v1 或 http://localhost:11434/v1。
        繁 服務地址不對。範例：https://api.openai.com/v1 或 http://localhost:11434/v1。
        en The service address isn't right. Examples: https://api.openai.com/v1 or http://localhost:11434/v1.
        ja サービスのアドレスが正しくありません。例：https://api.openai.com/v1 または http://localhost:11434/v1。

        只有本机服务（localhost）可以用 http，其他地址请用 https，以免 key 明文传输。
        繁 只有這部 Mac 上的服務（localhost）可以用 http，其他地址請用 https，以免 key 明文傳輸。
        en Only services on this Mac (localhost) can use http. Use https for any other address, so the key isn't sent unencrypted.
        ja httpを使えるのはこのMacのサービス（localhost）だけです。キーが暗号化されずに送られないよう、ほかのアドレスではhttpsを使ってください。

        还没有填写模型名称。
        繁 還沒有填寫模型名稱。
        en No model name has been entered yet.
        ja モデル名がまだ入力されていません。

        还没有为这个云端服务保存 API key。请在「AI 解释设置」里填写。
        繁 還沒有為這個雲端服務儲存 API key。請在「AI 解釋設定」裡填寫。
        en No API key is saved for this cloud service. Enter one in AI Explanation Settings.
        ja このクラウドサービスのAPIキーがまだ保存されていません。「AI解説の設定」で入力してください。

        读取钥匙串里的 API key 失败。可以在「AI 解释设置」里重新保存。
        繁 讀取鑰匙圈裡的 API key 失敗。可以在「AI 解釋設定」裡重新儲存。
        en Couldn't read the API key from the keychain. You can save it again in AI Explanation Settings.
        ja キーチェーンのAPIキーを読み取れませんでした。「AI解説の設定」で保存し直せます。

        服务拒绝了这个 API key（401/403）。请检查 key 是否正确或已过期。
        繁 服務拒絕了這個 API key（401/403）。請檢查 key 是否正確或已過期。
        en The service rejected this API key (401/403). Check that it's correct and hasn't expired.
        ja サービスがこのAPIキーを拒否しました（401/403）。キーが正しいか、期限切れでないかを確認してください。

        服务提示余额不足（402）。请到服务商后台查看。
        繁 服務提示餘額不足（402）。請到服務商後台檢視。
        en The service says the balance is too low (402). Check your account on its website.
        ja 残高不足と返されました（402）。サービスの管理画面で確認してください。

        服务地址或模型名称不对（404）。
        繁 服務地址或模型名稱不對（404）。
        en The service address or the model name is wrong (404).
        ja サービスのアドレスまたはモデル名が正しくありません（404）。

        服务拒绝了请求（400）。常见原因是模型名称不对，或者 key 已经失效。
        繁 服務拒絕了請求（400）。常見原因是模型名稱不對，或者 key 已經失效。
        en The service rejected the request (400). Usually the model name is wrong or the key no longer works.
        ja サービスがリクエストを拒否しました（400）。多くの場合、モデル名の誤りか、キーが無効になっていることが原因です。

        请求太频繁或额度用完（429），稍后再试。
        繁 請求太頻繁或額度用完（429），稍後再試。
        en Too many requests, or the quota is used up (429). Try again later.
        ja リクエストが多すぎるか、利用枠を使い切りました（429）。しばらくしてからお試しください。

        服务暂时出错（{0}），稍后再试。
        繁 服務暫時出錯（{0}），稍後再試。
        en The service has a temporary problem ({0}). Try again later.
        ja サービスで一時的なエラーが発生しています（{0}）。しばらくしてからお試しください。

        服务返回了意外的状态（{0}）。
        繁 服務傳回了意外的狀態（{0}）。
        en The service returned an unexpected status ({0}).
        ja サービスから予期しない状態が返されました（{0}）。

        等待太久没有回复，可以再试一次。
        繁 等待太久沒有回覆，可以再試一次。
        en No reply for too long. You can try again.
        ja 長い間返答がありませんでした。もう一度お試しください。

        连不上本机服务。Ollama 是否已经打开？
        繁 連不上這部 Mac 上的服務。Ollama 是否已經開啟？
        en Can't reach the service on this Mac. Is Ollama open?
        ja このMacのサービスに接続できません。Ollamaは起動していますか？

        连不上服务，请检查网络或服务地址。
        繁 連不上服務，請檢查網路或服務地址。
        en Can't reach the service. Check the network or the service address.
        ja サービスに接続できません。ネットワークかサービスのアドレスを確認してください。

        服务的回复格式不对。这个地址是否兼容 OpenAI 的 chat/completions 接口？
        繁 服務的回覆格式不對。這個地址是否相容 OpenAI 的 chat/completions 介面？
        en The reply isn't in the expected format. Does this address support OpenAI's chat/completions API?
        ja 返答の形式が正しくありません。このアドレスはOpenAIのchat/completions APIに対応していますか？

        服务没有返回内容，可以再试一次。
        繁 服務沒有傳回內容，可以再試一次。
        en The service returned nothing. You can try again.
        ja サービスから内容が返されませんでした。もう一度お試しください。

        模型按它自己的规则没有回答。可以换个问法，或者换一个模型。
        繁 模型按它自己的規則沒有回答。可以換個問法，或者換一個模型。
        en The model declined to answer under its own rules. Try asking differently or use another model.
        ja モデルが自身のルールにより回答しませんでした。聞き方を変えるか、別のモデルを使ってください。

        服务中途出错了，可以再问一次。
        繁 服務中途出錯了，可以再問一次。
        en The service failed partway through. You can ask again.
        ja サービスが途中でエラーになりました。もう一度聞いてください。

        模型还在思考时就用完了长度上限，没给出回答。可以少选一些文字再试，或换一个不带思考过程的模型。
        繁 模型還在思考時就用完了長度上限，沒給出回答。可以少選一些文字再試，或換一個不帶思考過程的模型。
        en The model used up its length limit while still thinking and gave no answer. Select less text, or use a model that doesn't think first.
        ja モデルが考えている途中で長さの上限に達し、回答がありませんでした。選択するテキストを減らすか、思考過程のないモデルを使ってください。

        \n\n（回答达到长度上限，后面被截断了。可以少选一些文字再试。）
        繁 \n\n（回答達到長度上限，後面被截斷了。可以少選一些文字再試。）
        en \n\n(The answer reached its length limit and was cut off. Try selecting less text.)
        ja \n\n（回答が長さの上限に達し、途中で切れています。選択するテキストを減らしてお試しください。）

        本机模型
        繁 這部 Mac 的模型
        en Model on This Mac
        ja このMacのモデル

        云端服务
        繁 雲端服務
        en Cloud Service
        ja クラウドサービス

        查找本机服务
        繁 尋找這部 Mac 上的服務
        en Find Services on This Mac
        ja このMacのサービスを探す

        允许 AI 解释联网（云端服务需要）
        繁 允許 AI 解釋連網（雲端服務需要）
        en Let AI Explanation go online (needed for cloud services)
        ja AI解説の通信を許可（クラウドサービスに必要）

        刷新模型列表
        繁 重新整理模型列表
        en Refresh Models
        ja モデル一覧を更新

        删除已保存的 key
        繁 刪除已儲存的 key
        en Delete Saved Key
        ja 保存したキーを削除

        停用 AI 解释
        繁 停用 AI 解釋
        en Turn Off AI Explanation
        ja AI解説をオフにする

        AI 解释设置
        繁 AI 解釋設定
        en AI Explanation Settings
        ja AI解説の設定

        选中文字后，在查询面板点「AI 解释」。只有点按钮时才会把选中的文字和同一页前后各约 {0} 字原文交给模型。不发送文件名、路径、笔记或其他页面。读书精灵也用这里的模型；DD助手没有单独选过模型时也用它。
        繁 選取文字後，在查詢面板點「AI 解釋」。只有點按鈕時才會把選取的文字和同一頁前後各約 {0} 字原文交給模型。不傳送檔案名、路徑、筆記或其他頁面。讀書精靈也用這裡的模型；DD助手沒有單獨選過模型時也用它。
        en Select text, then click AI Explanation in the lookup panel. Only that click gives the model the selected text and about {0} characters before and after it on the same page. File names, paths, notes and other pages are never sent. The companion uses this model too, and so does DD Assistant until you pick one for it.
        ja テキストを選択し、検索パネルの「AI解説」をクリックします。クリックしたときだけ、選択したテキストと同じページの前後それぞれ約{0}文字をモデルに渡します。ファイル名、パス、メモ、ほかのページは送信しません。マスコットもこのモデルを使い、DDアシスタントも個別に選んでいなければこれを使います。

        模型来源
        繁 模型來源
        en Model source
        ja モデルの種類

        模型跑在这台 Mac 上：选中的文字不出本机，也没有查询费用，不需要联网开关。会自动找 Ollama；其他兼容 OpenAI 接口的本机服务，把地址填在下面也能用。
        繁 模型跑在這部 Mac 上：選取的文字不會離開這部 Mac，也沒有查詢費用，不需要連網開關。會自動找 Ollama；其他相容 OpenAI 介面的這部 Mac 上的服務，把地址填在下面也能用。
        en The model runs on this Mac: the selected text never leaves it, there is nothing to pay per use, and no online switch is needed. Ollama is found automatically. For any other service on this Mac that supports the OpenAI API, enter its address below.
        ja モデルはこのMacで動きます。選択したテキストは外部に出ず、利用料もかからず、通信の許可も不要です。Ollamaは自動で見つけます。OpenAIのAPIに対応するほかのサービスは、下にアドレスを入力すると使えます。

        找到的本机服务
        繁 找到的這部 Mac 上的服務
        en Services found on this Mac
        ja 見つかったこのMacのサービス

        选择常用服务…
        繁 選擇常用服務…
        en Choose a Common Service…
        ja よく使うサービスを選ぶ…

        服务地址
        繁 服務地址
        en Service address
        ja サービスのアドレス

        点「刷新模型列表」后从下拉框选，或直接输入
        繁 點「重新整理模型列表」後從下拉式選單選，或直接輸入
        en Click Refresh Models and pick from the list, or type a name
        ja 「モデル一覧を更新」のあとリストから選ぶか、直接入力

        模型
        繁 模型
        en Model
        ja モデル

        粘贴 API key（保存后清空输入框）
        繁 貼上 API key（儲存後清空輸入框）
        en Paste the API key (the field is cleared after saving)
        ja APIキーをペースト（保存後に欄は空になります）

        key 只存在本机钥匙串（不同步），按服务地址分开保存，所以不会被发到别的地址。费用由你的服务账户承担。
        繁 key 只存在這部 Mac 的鑰匙圈（不同步），按服務地址分開儲存，所以不會被傳到別的地址。費用由你的服務帳號承擔。
        en Keys are kept only in this Mac's keychain (not synced), one per service address, so a key is never sent to another address. The service charges your own account.
        ja キーはこのMacのキーチェーンだけに（同期なしで）、サービスのアドレスごとに保存するので、別のアドレスに送られることはありません。料金はご自身のアカウントに請求されます。

        已为 {0} 保存 key。输入新的 key 会替换它。
        繁 已為 {0} 儲存 key。輸入新的 key 會取代它。
        en A key is saved for {0}. Entering a new one replaces it.
        ja {0}のキーは保存済みです。新しいキーを入力すると置き換わります。

        还没有为 {0} 保存 key。
        繁 還沒有為 {0} 儲存 key。
        en No key is saved for {0} yet.
        ja {0}のキーはまだ保存されていません。

        正在查找这台 Mac 上的模型服务…
        繁 正在尋找這部 Mac 上的模型服務…
        en Looking for model services on this Mac…
        ja このMacのモデルサービスを探しています…

        {0}（{1} 个模型）
        繁 {0}（{1} 個模型）
        en {0} ({1} {1|model|models})
        ja {0}（モデル{1}個）

        这台 Mac 上没有找到正在运行的 Ollama。启动后切回「本机模型」再找一次，或者先用云端服务。
        繁 這部 Mac 上沒有找到正在執行的 Ollama。啟動後切回「這部 Mac 的模型」再找一次，或者先用雲端服務。
        en Ollama isn't running on this Mac. Start it, switch back to Model on This Mac and look again, or use a cloud service for now.
        ja このMacで動いているOllamaが見つかりません。起動してから「このMacのモデル」に戻ってもう一度探すか、先にクラウドサービスを使ってください。

        没有找到正在运行的 Ollama。请先打开它，或者在下面填别的本机服务的地址。
        繁 沒有找到正在執行的 Ollama。請先開啟它，或者在下面填別的這部 Mac 上的服務的地址。
        en Ollama isn't running. Open it first, or enter the address of another service on this Mac below.
        ja 動いているOllamaが見つかりません。先に起動するか、下にこのMacのほかのサービスのアドレスを入力してください。

        找到 {0}，但还没有下载模型。先在 {1} 里下载一个，再点「刷新模型列表」。
        繁 找到 {0}，但還沒有下載模型。先在 {1} 裡下載一個，再點「重新整理模型列表」。
        en Found {0}, but it has no models yet. Download one in {1}, then click Refresh Models.
        ja {0}が見つかりましたが、モデルがまだありません。{1}でモデルをダウンロードしてから「モデル一覧を更新」をクリックしてください。

        找到 {0}，有 {1} 个模型。选一个后点「保存」。
        繁 找到 {0}，有 {1} 個模型。選一個後點「儲存」。
        en Found {0} with {1} {1|model|models}. Pick one, then click Save.
        ja {0}が見つかりました（モデル{1}個）。1つ選んで「保存」をクリックしてください。

        列出云端模型要先勾选「允许 AI 解释联网」。也可以直接输入模型名称。
        繁 列出雲端模型要先勾選「允許 AI 解釋連網」。也可以直接輸入模型名稱。
        en To list cloud models, first check “Let AI Explanation go online”. You can also type the model name.
        ja クラウドのモデルを表示するには、先に「AI解説の通信を許可」にチェックを入れてください。モデル名を直接入力することもできます。

        先填写 API key，才能列出这个服务的模型。
        繁 先填寫 API key，才能列出這個服務的模型。
        en Enter the API key first to list this service's models.
        ja このサービスのモデルを表示するには、先にAPIキーを入力してください。

        正在读取模型列表…
        繁 正在讀取模型列表…
        en Getting the list of models…
        ja モデルの一覧を取得中…

        这个服务没有列出可用的模型，可以直接输入模型名称。
        繁 這個服務沒有列出可用的模型，可以直接輸入模型名稱。
        en This service listed no usable models. You can type the model name.
        ja このサービスには使えるモデルの一覧がありません。モデル名を直接入力できます。

        共 {0} 个模型，从下拉框里选一个。
        繁 共 {0} 個模型，從下拉式選單裡選一個。
        en {0} {0|model|models}. Pick one from the list.
        ja {0}個のモデルがあります。リストから1つ選んでください。

        {0} 也可以直接输入模型名称。
        繁 {0} 也可以直接輸入模型名稱。
        en {0} You can also type the model name.
        ja {0} モデル名を直接入力することもできます。

        已填入服务地址。填好 API key 后可以点「刷新模型列表」选模型，然后点「保存」。
        繁 已填入服務地址。填好 API key 後可以點「重新整理模型列表」選模型，然後點「儲存」。
        en The service address is filled in. Enter the API key, click Refresh Models to pick a model, then click Save.
        ja サービスのアドレスを入力しました。APIキーを入力し、「モデル一覧を更新」でモデルを選んでから「保存」をクリックしてください。

        本机模型的地址要是 127.0.0.1 或 localhost。云端服务请切到「云端服务」。
        繁 這部 Mac 的模型的地址要是 127.0.0.1 或 localhost。雲端服務請切到「雲端服務」。
        en The address of a model on this Mac must be 127.0.0.1 or localhost. For a cloud service, switch to Cloud Service.
        ja このMacのモデルのアドレスは127.0.0.1かlocalhostにしてください。クラウドサービスは「クラウドサービス」に切り替えて設定します。

        API key 没能存入钥匙串，请再试一次。
        繁 API key 沒能存入鑰匙圈，請再試一次。
        en The API key couldn't be saved to the keychain. Please try again.
        ja APIキーをキーチェーンに保存できませんでした。もう一度お試しください。

        这次设置有效，但没能写入文件，重启后需要重新填写。
        繁 這次設定有效，但沒能寫入檔案，重啟後需要重新填寫。
        en The settings work for now but couldn't be written to disk, so you'll have to enter them again after a restart.
        ja 今回の設定は有効ですが、ファイルに書き込めませんでした。再起動後にもう一度入力してください。

        已保存。选中文字后就能用本机模型解释，不出本机，也不收费。
        繁 已儲存。選取文字後就能用這部 Mac 的模型解釋，不會離開這部 Mac，也不收費。
        en Saved. Select text and the model on this Mac will explain it, with nothing sent out and nothing to pay.
        ja 保存しました。テキストを選択すると、このMacのモデルで解説できます。外部には送信せず、料金もかかりません。

        已保存。勾选上方「允许 AI 解释联网」后就能使用。
        繁 已儲存。勾選上方「允許 AI 解釋連網」後就能使用。
        en Saved. Check “Let AI Explanation go online” above to start using it.
        ja 保存しました。上の「AI解説の通信を許可」にチェックを入れると使えます。

        已保存。
        繁 已儲存。
        en Saved.
        ja 保存しました。

        已从钥匙串删除这个服务的 key。
        繁 已從鑰匙圈刪除這個服務的 key。
        en This service's key was deleted from the keychain.
        ja このサービスのキーをキーチェーンから削除しました。

        没能删除钥匙串里的 key，请再试一次。
        繁 沒能刪除鑰匙圈裡的 key，請再試一次。
        en The key couldn't be deleted from the keychain. Please try again.
        ja キーチェーンのキーを削除できませんでした。もう一度お試しください。

        已停用。查询面板不再显示「AI 解释」。钥匙串里的 key 保留，需要时可以删除。
        繁 已停用。查詢面板不再顯示「AI 解釋」。鑰匙圈裡的 key 保留，需要時可以刪除。
        en Turned off. The lookup panel no longer shows AI Explanation. The key stays in the keychain, and you can delete it if you like.
        ja オフにしました。検索パネルに「AI解説」は表示されなくなります。キーチェーンのキーは残っています。必要なら削除できます。

        选区跨句，请确认范围
        繁 選取範圍跨句，請確認範圍
        en The selection crosses sentences. Check the range.
        ja 選択範囲が文をまたいでいます。範囲を確認してください

        句界不明，可能跨栏或跨页，请确认
        繁 句界不明，可能跨欄或跨頁，請確認
        en The end of the sentence isn't clear and may be in another column or page. Please check.
        ja 文の区切りがはっきりせず、段やページをまたいでいる可能性があります。確認してください

        缩写或变量处句界不明，请确认范围
        繁 縮寫或變數處句界不明，請確認範圍
        en An abbreviation or a variable makes the end of the sentence unclear. Check the range.
        ja 略語や変数のため文の区切りがはっきりしません。範囲を確認してください

        断词不确定，请确认范围
        繁 斷詞不確定，請確認範圍
        en The word break isn't certain. Check the range.
        ja 単語の区切りが確かではありません。範囲を確認してください

        自由选区
        繁 自由選取範圍
        en Free selection
        ja 自由な選択範囲

        请从正文开始拖选
        繁 請從內文開始拖選
        en Start dragging from the text
        ja 本文からドラッグを始めてください

        栏位不明确，请确认手动选区
        繁 欄位不明確，請確認手動選取範圍
        en The column isn't clear. Check the selection you made.
        ja 段がはっきりしません。手動の選択範囲を確認してください

        英语
        繁 英文
        en English
        ja 英語

        简体中文
        繁 簡體中文
        en Simplified Chinese
        ja 簡体字中国語

        繁体中文
        繁 繁體中文
        en Traditional Chinese
        ja 繁体字中国語

        法语
        繁 法文
        en French
        ja フランス語

        西班牙语
        繁 西班牙文
        en Spanish
        ja スペイン語

        葡萄牙语
        繁 葡萄牙文
        en Portuguese
        ja ポルトガル語

        英
        繁 英
        en EN
        ja 英

        日
        繁 日
        en JA
        ja 日

        韩
        繁 韓
        en KO
        ja 韓

        简中
        繁 簡中
        en ZH (Simp.)
        ja 簡中

        繁中
        繁 繁中
        en ZH (Trad.)
        ja 繁中

        法
        繁 法
        en FR
        ja 仏

        德
        繁 德
        en DE
        ja 独

        西
        繁 西
        en ES
        ja 西

        意
        繁 義
        en IT
        ja 伊

        葡
        繁 葡
        en PT
        ja 葡

        俄
        繁 俄
        en RU
        ja 露

        Apple 设备端翻译
        繁 Apple 裝置端翻譯
        en Apple on-device translation
        ja Appleのデバイス上翻訳
        """#
}
