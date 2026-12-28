// Forms, marks, notes, and exports to Anki and Obsidian.
extension LanguageTable {
    static let notes = #"""
        {0}（已填写）.pdf
        繁 {0}（已填寫）.pdf
        en {0} (filled).pdf
        ja {0}（記入済み）.pdf

        （已填写）
        繁 （已填寫）
        en ␣(filled)
        ja （記入済み）

        {0}（已填写 {1}）.pdf
        繁 {0}（已填寫 {1}）.pdf
        en {0} (filled {1}).pdf
        ja {0}（記入済み {1}）.pdf

        表单还没有填写或改动。
        繁 表單還沒有填寫或改動。
        en Nothing in the form has been filled in or changed yet.
        ja フォームはまだ記入も変更もされていません。

        不能存到打开的这个文件上，它会保持不变。请换一个文件名。
        繁 不能存到開啟的這個檔案上，它會保持不變。請換一個檔案名。
        en It can't be saved over the file that is open, which stays as it is. Use another file name.
        ja 開いているファイルには上書きできません（元のファイルはそのまま残ります）。別のファイル名にしてください。

        没能重新打开「{0}」，文件可能已被移动或删除。填写的内容还在窗口里。
        繁 沒能重新開啟「{0}」，檔案可能已被移動或刪除。填寫的內容還在視窗裡。
        en “{0}” couldn't be opened again. It may have been moved or deleted. What you filled in is still in the window.
        ja 「{0}」を開き直せませんでした。移動または削除された可能性があります。記入した内容はウインドウに残っています。

        存下来的文件里有内容和你填的不一样，所以没有保留那个文件。填写的内容还在窗口里。
        繁 存下來的檔案裡有內容和你填的不一樣，所以沒有保留那個檔案。填寫的內容還在視窗裡。
        en The saved file didn't match everything you filled in, so it wasn't kept. What you filled in is still in the window.
        ja 保存したファイルの内容が記入したものと一致しなかったため、そのファイルは残しませんでした。記入した内容はウインドウに残っています。

        没能写入「{0}」，请确认文件夹可写、磁盘有空间。填写的内容还在窗口里。
        繁 沒能寫入「{0}」，請確認檔案夾可寫、磁碟有空間。填寫的內容還在視窗裡。
        en “{0}” couldn't be written. Check that the folder can be written to and the disk has space. What you filled in is still in the window.
        ja 「{0}」に書き込めませんでした。フォルダに書き込めるか、ディスクに空きがあるかを確認してください。記入した内容はウインドウに残っています。

        存储
        繁 儲存
        en Save
        ja 保存

        把填好的表单存成一份新的 PDF，空白的原文件不会改动。之后再按 ⌘S 会直接更新这一份。
        繁 把填好的表單存成一份新的 PDF，空白的原檔案不會改動。之後再按 ⌘S 會直接更新這一份。
        en Saves the filled form as a new PDF. The blank original isn't changed. After that, ⌘S updates this copy.
        ja 記入したフォームを新しいPDFとして保存します。空欄の元ファイルは変更しません。次からは⌘Sでこのコピーを更新します。

        已存到「{0}」
        繁 已存到「{0}」
        en Saved to “{0}”
        ja 「{0}」に保存しました

        没能存储填好的表单
        繁 沒能儲存填好的表單
        en The filled form couldn't be saved
        ja 記入したフォームを保存できませんでした

        要存储填好的表单吗？
        繁 要儲存填好的表單嗎？
        en Save the filled form?
        ja 記入したフォームを保存しますか？

        「{0}」里填写的内容还没有存储，不存就会丢掉。
        繁 「{0}」裡填寫的內容還沒有儲存，不存就會丟掉。
        en What you filled in “{0}” hasn't been saved and will be lost if you don't save it.
        ja 「{0}」に記入した内容はまだ保存されていません。保存しないと失われます。

        存储…
        繁 儲存…
        en Save…
        ja 保存…

        不存储
        繁 不儲存
        en Don't Save
        ja 保存しない

        表单填写格
        繁 表單欄位
        en Form field
        ja フォームの入力欄

        填写表单
        繁 填寫表單
        en Fill In Form
        ja フォームに記入

        这本书还没有标记、笔记、便签或文本框。
        繁 這本書還沒有標記、筆記、便利貼或文字框。
        en This book has no marks, notes, sticky notes or text boxes yet.
        ja この本にはまだマーク、メモ、付箋、テキストボックスがありません。

        不能存到原文件上，原 PDF 保持不变。请换一个文件名。
        繁 不能存到原檔案上，原 PDF 保持不變。請換一個檔案名。
        en It can't be saved over the original PDF, which stays as it is. Use another file name.
        ja 元のファイルには上書きできません（元のPDFはそのまま残ります）。別のファイル名にしてください。

        没能打开「{0}」，文件可能已被移动或删除。
        繁 沒能開啟「{0}」，檔案可能已被移動或刪除。
        en “{0}” couldn't be opened. It may have been moved or deleted.
        ja 「{0}」を開けませんでした。移動または削除された可能性があります。

        没能写入「{0}」，请确认文件夹可写、磁盘有空间。
        繁 沒能寫入「{0}」，請確認檔案夾可寫、磁碟有空間。
        en “{0}” couldn't be written. Check that the folder can be written to and the disk has space.
        ja 「{0}」に書き込めませんでした。フォルダに書き込めるか、ディスクに空きがあるかを確認してください。

        {0} 处标记
        繁 {0} 處標記
        en {0} {0|mark|marks}
        ja マーク{0}か所

        {0} 个便签
        繁 {0} 個便利貼
        en {0} sticky {0|note|notes}
        ja 付箋{0}枚

        {0} 个文本框
        繁 {0} 個文字框
        en {0} text {0|box|boxes}
        ja テキストボックス{0}個

        已导出 {0}
        繁 已匯出 {0}
        en Exported {0}
        ja {0}を書き出しました

        译文：{0}
        繁 譯文：{0}
        en Translation: {0}
        ja 訳文：{0}

        原文：「{0}」
        繁 原文：「{0}」
        en Original: “{0}”
        ja 原文：「{0}」

        {0}（批注）.pdf
        繁 {0}（註解）.pdf
        en {0} (annotated).pdf
        ja {0}（注釈付き）.pdf

        这本书还没有标记或笔记
        繁 這本書還沒有標記或筆記
        en This book has no marks or notes yet
        ja この本にはまだマークやメモがありません

        先高亮、划线、记一笔或加个便签，再导出带批注的 PDF。
        繁 先醒目標示、畫線、記一筆或加個便利貼，再匯出帶註解的 PDF。
        en Highlight or underline something, take a note or add a sticky note first, then export the PDF with annotations.
        ja 先にハイライト、線、メモ、付箋のどれかを付けてから、注釈付きPDFを書き出してください。

        另存一份带高亮、划线、笔记、便签和文本框的 PDF，预览、Acrobat 等都能看到。原文件不会改动。
        繁 另存一份帶醒目標示、畫線、筆記、便利貼和文字框的 PDF，預覽、Acrobat 等都能看到。原檔案不會改動。
        en Saves a copy of the PDF with your highlights, lines, notes, sticky notes and text boxes, which Preview, Acrobat and others can show. The original file isn't changed.
        ja ハイライト、線、メモ、付箋、テキストボックス付きのPDFを別に保存します。プレビューやAcrobatなどで表示できます。元のファイルは変更しません。

        存成了「{0}」，原文件没有改动。
        繁 存成了「{0}」，原檔案沒有改動。
        en Saved as “{0}”. The original file wasn't changed.
        ja 「{0}」として保存しました。元のファイルは変更していません。

        \n\n另有 {0} 条笔记来自这本书的旧版本，在新版里找不到准确位置，没有放进去。
        繁 \n\n另有 {0} 則筆記來自這本書的舊版本，在新版裡找不到準確位置，沒有放進去。
        en \n\n{0} {0|note comes|notes come} from an older version of this book. {0|Its|Their} exact place couldn't be found in this one, so {0|it was|they were} left out.
        ja \n\nこの本の旧版のメモ{0}件は、新しい版で正確な位置が見つからないため含めていません。

        没能导出带批注的 PDF
        繁 沒能匯出帶註解的 PDF
        en The PDF with annotations couldn't be exported
        ja 注釈付きPDFを書き出せませんでした

        便签
        繁 便利貼
        en Sticky Note
        ja 付箋

        文本框
        繁 文字框
        en Text Box
        ja テキストボックス

        添加{0}
        繁 加入{0}
        en Add {0}
        ja {0}を追加

        编辑{0}
        繁 編輯{0}
        en Edit {0}
        ja {0}を編集

        移动{0}
        繁 移動{0}
        en Move {0}
        ja {0}を移動

        更改{0}颜色
        繁 更改{0}顏色
        en Change {0} Color
        ja {0}の色を変更

        删除{0}
        繁 刪除{0}
        en Delete {0}
        ja {0}を削除

        已删除{0}
        繁 已刪除{0}
        en {0} deleted
        ja {0}を削除しました

        写点什么… ⌘↩ 完成，清空即删除
        繁 寫點什麼… ⌘↩ 完成，清空即刪除
        en Write something… ⌘↩ when done, empty to delete
        ja 何か書いてください… ⌘↩で完了、空にすると削除

        新{0}
        繁 新{0}
        en New {0}
        ja 新しい{0}

        颜色
        繁 顏色
        en Color
        ja 色

        在这里加{0}
        繁 在這裡加{0}
        en Add {0} Here
        ja ここに{0}を追加

        写下想法（可选，留空可仅摘录）… ⌘↩ 保存
        繁 寫下想法（可選，留空可僅摘錄）… ⌘↩ 儲存
        en Write a thought (optional; leave empty to keep just the excerpt)… ⌘↩ to save
        ja 考えを書く（任意。空なら抜き書きだけ）… ⌘↩で保存

        草稿 · 未保存为笔记
        繁 草稿 · 未儲存為筆記
        en Draft · Not saved as a note yet
        ja 下書き · まだメモに保存されていません

        附加译文（Apple 设备端翻译）
        繁 附加譯文（Apple 裝置端翻譯）
        en Add translation (Apple, on device)
        ja 訳文を付ける（Appleのデバイス上翻訳）

        保存笔记 (⌘↩)
        繁 儲存筆記 (⌘↩)
        en Save Note (⌘↩)
        ja メモを保存 (⌘↩)

        清空草稿
        繁 清空草稿
        en Clear Draft
        ja 下書きを消去

        草稿状态
        繁 草稿狀態
        en Draft status
        ja 下書きの状態

        笔记想法
        繁 筆記想法
        en Your thoughts
        ja メモの内容

        附加译文
        繁 附加譯文
        en Add translation
        ja 訳文を付ける

        收起笔记编辑
        繁 收起筆記編輯
        en Close note editor
        ja メモの編集を閉じる

        第 {0}–{1} 页
        繁 第 {0}–{1} 頁
        en Pages {0}–{1}
        ja {0}–{1}ページ

        ␣(印刷页 {0})
        繁 ␣(印刷頁 {0})
        en ␣(printed page {0})
        ja ␣(印刷ページ {0})

        ␣(印刷页 {0}–{1})
        繁 ␣(印刷頁 {0}–{1})
        en ␣(printed pages {0}–{1})
        ja ␣(印刷ページ {0}–{1})

        草稿（可仅摘录）
        繁 草稿（可僅摘錄）
        en Draft (excerpt only is fine)
        ja 下書き（抜き書きのみでも可）

        左栏
        繁 左欄
        en Left column
        ja 左段

        右栏
        繁 右欄
        en Right column
        ja 右段

        黄色
        繁 黃色
        en Yellow
        ja 黄色

        绿色
        繁 綠色
        en Green
        ja 緑

        蓝色
        繁 藍色
        en Blue
        ja 青

        粉色
        繁 粉色
        en Pink
        ja ピンク

        紫色
        繁 紫色
        en Purple
        ja 紫

        {0}高亮
        繁 {0}醒目標示
        en {0} highlight
        ja {0}のハイライト

        下划线
        繁 底線
        en Underline
        ja 下線

        删除线
        繁 刪除線
        en Strikethrough
        ja 取り消し線

        未发送
        繁 未傳送
        en Not sent
        ja 未送信

        待发送
        繁 待傳送
        en Waiting to send
        ja 送信待ち

        发送中
        繁 傳送中
        en Sending
        ja 送信中

        已发送
        繁 已傳送
        en Sent
        ja 送信済み

        需要处理
        繁 需要處理
        en Needs attention
        ja 要対応

        待确认（结果未知）
        繁 待確認（結果未知）
        en Unconfirmed (result unknown)
        ja 未確認（結果不明）

        已取消
        繁 已取消
        en Canceled
        ja キャンセル済み

        笔记库损坏，已备份至 {0}（路径：{1}），当前已以空库继续。
        繁 筆記庫損壞，已備份至 {0}（路徑：{1}），目前已以空庫繼續。
        en The notes file is damaged. It was backed up as {0} (path: {1}), and an empty one is in use now.
        ja メモのファイルが壊れています。{0}としてバックアップし（パス：{1}）、空の状態で続けています。

        笔记库版本（v{0}）不受支持，已备份至 {1}（路径：{2}），当前已以空库继续。
        繁 筆記庫版本（v{0}）不受支援，已備份至 {1}（路徑：{2}），目前已以空庫繼續。
        en The notes file version (v{0}) isn't supported. It was backed up as {1} (path: {2}), and an empty one is in use now.
        ja メモのファイルのバージョン（v{0}）に対応していません。{1}としてバックアップし（パス：{2}）、空の状態で続けています。

        上次发送尚未确认结果即已退出，将由后续功能核对，已禁用重发。
        繁 上次傳送尚未確認結果即已結束，將由後續功能核對，已停用重新傳送。
        en The app quit before the last send was confirmed. It will be checked later, and sending again is off until then.
        ja 前回の送信結果を確認する前に終了しました。あとで照合するため、再送信はできません。

        清除
        繁 清除
        en Clear
        ja 消去

        暂无笔记
        繁 尚無筆記
        en No notes yet
        ja メモはまだありません

        关联到当前文件
        繁 關聯到目前檔案
        en Link to Current File
        ja 現在のファイルに関連付ける

        发送队列…
        繁 傳送佇列…
        en Send Queue…
        ja 送信キュー…

        恢复队列
        繁 恢復佇列
        en Resume Queue
        ja キューを再開

        编辑想法（⌘↩ 或失焦保存，Esc 取消）
        繁 編輯想法（⌘↩ 或按其他地方儲存，Esc 取消）
        en Edit your thought (⌘↩ or click away to save, Esc to cancel)
        ja 考えを編集（⌘↩か欄外クリックで保存、Escで取り消し）

        重新选择文件
        繁 重新選擇檔案
        en Choose File Again
        ja ファイルを選び直す

        打开 Notion 发送队列
        繁 開啟 Notion 傳送佇列
        en Open Notion Send Queue
        ja Notion送信キューを開く

        恢复 Notion 发送队列
        繁 恢復 Notion 傳送佇列
        en Resume Notion Send Queue
        ja Notion送信キューを再開

        查找笔记、原文、译文、页码
        繁 尋找筆記、原文、譯文、頁碼
        en Search notes, text, pages…
        ja メモ・原文・訳文・ページを検索

        查找笔记
        繁 尋找筆記
        en Find Notes
        ja メモを検索

        清除笔记查找
        繁 清除筆記尋找
        en Clear Note Search
        ja メモの検索を消去

        把这本书的笔记存成 Markdown，放进 Obsidian 库（⇧⌘E）
        繁 把這本書的筆記存成 Markdown，放進 Obsidian 儲存庫（⇧⌘E）
        en Save this book's notes as Markdown in your Obsidian vault (⇧⌘E)
        ja この本のメモをMarkdownにしてObsidianの保管庫に保存（⇧⌘E）

        把这本书的笔记导出到 Obsidian
        繁 把這本書的筆記匯出到 Obsidian
        en Export this book's notes to Obsidian
        ja この本のメモをObsidianに書き出す

        输入想法（留空可仅摘录）… ⌘↩ 保存
        繁 輸入想法（留空可僅摘錄）… ⌘↩ 儲存
        en Write a thought (leave empty to keep just the excerpt)… ⌘↩ to save
        ja 考えを書く（空なら抜き書きだけ）… ⌘↩で保存

        编辑笔记想法
        繁 編輯筆記想法
        en Edit thought
        ja 考えを編集

        保存编辑
        繁 儲存編輯
        en Save Changes
        ja 変更を保存

        取消编辑
        繁 取消編輯
        en Cancel Editing
        ja 編集をやめる

        笔记列表
        繁 筆記列表
        en Notes
        ja メモの一覧

        有 {0} 条笔记来自此文件的旧版本
        繁 有 {0} 則筆記來自此檔案的舊版本
        en {0} {0|note comes|notes come} from an older version of this file
        ja このファイルの旧版のメモが{0}件あります

        （另有 {0} 条独立高亮不自动搬迁，将留在旧版本）
        繁 （另有 {0} 條獨立醒目標示不自動搬遷，將留在舊版本）
        en ␣({0} separate {0|highlight|highlights} will stay with the older version)
        ja （ほかに単独のハイライト{0}件は旧版に残ります）

        已关联旧版本笔记：已定位 {0} · 不唯一 {1} · 未找到 {2}
        繁 已關聯舊版本筆記：已定位 {0} · 不唯一 {1} · 未找到 {2}
        en Notes from the older version linked: {0} placed · {1} unclear · {2} not found
        ja 旧版のメモを関連付けました：位置を特定 {0} · 複数の候補 {1} · 見つからず {2}

        ；另有 {0} 条独立高亮留在旧版本
        繁 ；另有 {0} 條獨立醒目標示留在舊版本
        en ; {0} separate {0|highlight stays|highlights stay} with the older version
        ja ；単独のハイライト{0}件は旧版に残っています

        离线阅读「{0}」的笔记（原 PDF 未打开或不可访问）
        繁 離線閱讀「{0}」的筆記（原 PDF 未開啟或不可取用）
        en Reading the notes of “{0}” without the PDF (not open or not available)
        ja 「{0}」のメモをオフラインで表示中（元のPDFは開いていないか、アクセスできません）

        发送队列 ({0})…
        繁 傳送佇列 ({0})…
        en Send Queue ({0})…
        ja 送信キュー ({0})…

        队列写入磁盘失败（已阻止自动重发）：{0}
        繁 佇列寫入磁碟失敗（已阻止自動重新傳送）：{0}
        en The queue couldn't be written to disk (automatic resending is blocked): {0}
        ja キューをディスクに書き込めません（自動再送信を止めました）：{0}

        队列保存失败：{0}
        繁 佇列儲存失敗：{0}
        en The queue couldn't be saved: {0}
        ja キューを保存できません：{0}

        发送队列已暂停：{0}
        繁 傳送佇列已暫停：{0}
        en Send queue paused: {0}
        ja 送信キューは一時停止中です：{0}

        当前目标是页面，发送入口已禁用。请在「设置…」中改选一个数据源。
        繁 目前目標是頁面，傳送入口已停用。請在「設定…」中改選一個資料來源。
        en The current target is a page, so sending is off. Pick a data source in Settings….
        ja 現在の送信先はページのため、送信できません。「設定…」でデータソースを選び直してください。

        Notion 限流冷却中（{0} 前全队列暂停发送与核对）。
        繁 Notion 流量限制等待中（{0} 前全佇列暫停傳送與核對）。
        en Notion's rate limit is on (sending and checking pause until {0}).
        ja Notionの制限により待機中です（{0}まで送信と照合をすべて停止）。

        当前离线，队列中有 {0} 条未完成发送任务，联网恢复后将按顺序继续。
        繁 目前離線，佇列中有 {0} 項未完成傳送任務，連網恢復後將依序繼續。
        en Offline. {0} unfinished {0|send is|sends are} in the queue and will go on in order once you're online.
        ja オフラインです。キューに未完了の送信が{0}件あり、接続が戻ると順に続けます。

        Notion 队列中有 {0} 条待处理任务。
        繁 Notion 佇列中有 {0} 項待處理任務。
        en {0} {0|task|tasks} waiting in the Notion queue.
        ja Notionキューに処理待ちが{0}件あります。

        打开 PDF 后即可浏览和管理本书笔记
        繁 開啟 PDF 後即可瀏覽和管理本書筆記
        en Open a PDF to see and manage its notes
        ja PDFを開くと、その本のメモを表示して管理できます

        本书暂无笔记。选中正文后点「记一笔」即可保存摘录与想法。
        繁 本書尚無筆記。選取內文後點「記一筆」即可儲存摘錄與想法。
        en No notes in this book yet. Select text and click Note to keep an excerpt and your thoughts.
        ja この本にはまだメモがありません。本文を選択して「メモ」をクリックすると、抜き書きと考えを保存できます。

        未找到匹配「{0}」的笔记
        繁 找不到符合「{0}」的筆記
        en No notes match “{0}”
        ja 「{0}」に合うメモはありません

        无法跳转回原文
        繁 無法跳回原文
        en Can't jump back to the text
        ja 原文に戻れません

        原 PDF 文件当前未打开或不可访问。您可以继续在此阅读笔记，或重新选择原 PDF 文件。
        繁 原 PDF 檔案目前未開啟或不可取用。你可以繼續在此閱讀筆記，或重新選擇原 PDF 檔案。
        en The PDF isn't open or can't be reached. You can go on reading the notes here, or choose the PDF again.
        ja 元のPDFが開かれていないか、アクセスできません。ここでメモを読み続けるか、元のPDFを選び直してください。

        找到 {0} 处匹配，请选择要跳转的位置：
        繁 找到 {0} 處相符，請選擇要跳轉的位置：
        en {0} {0|match|matches} found. Choose where to go:
        ja {0}か所見つかりました。移動先を選んでください：

        {0}【{1}】{2}
        繁 {0}【{1}】{2}
        en {0}[{1}]{2}
        ja {0}【{1}】{2}

        候选位置 {0}
        繁 候選位置 {0}
        en Possible place {0}
        ja 候補の位置 {0}

        删除本地笔记
        繁 刪除本機筆記
        en Delete the note on this Mac
        ja このMacのメモを削除

        该笔记有尚未发送的 Notion 队列任务（目标：{0}）。删除本地笔记将取消该待发送任务（未写入远端）；删除后仍可通过「撤销」恢复本地笔记。
        繁 該筆記有尚未傳送的 Notion 佇列任務（目標：{0}）。刪除本機筆記將取消該待傳送任務（未寫入遠端）；刪除後仍可透過「還原」恢復本機筆記。
        en This note is in the queue but hasn't been sent to Notion yet (target: {0}). Deleting the note on this Mac cancels the send; nothing was written to Notion. You can still bring the note back with Undo.
        ja このメモには、まだ送信していないNotionキューの項目があります（送信先：{0}）。このMacのメモを削除すると送信は取り消されます（Notionには何も書き込まれていません）。削除後も「取り消す」でメモを元に戻せます。

        删除本地笔记（将保留队列核对任务）
        繁 刪除本機筆記（將保留佇列核對任務）
        en Delete the note on this Mac (the queue keeps checking Notion)
        ja このMacのメモを削除（キューの照合は続きます）

        该笔记正在发送或处于待确认状态（目标：{0}）。删除本地笔记不会取消远端核对，队列将保留该任务记录直至核对完毕，以避免留下无人认领的远端页面。可在「发送队列」中查看结果。
        繁 該筆記正在傳送或處於待確認狀態（目標：{0}）。刪除本機筆記不會取消遠端核對，佇列將保留該任務記錄直至核對完畢，以避免留下無人認領的遠端頁面。可在「傳送佇列」中檢視結果。
        en This note is being sent or its result is unconfirmed (target: {0}). Deleting the note on this Mac doesn't stop the check. The queue keeps the item until the check is done, so no unknown page is left in Notion. See Send Queue for the result.
        ja このメモは送信中か、結果が未確認です（送信先：{0}）。このMacのメモを削除しても照合は続きます。持ち主のわからないページがNotionに残らないよう、照合が終わるまでキューに記録を残します。結果は「送信キュー」で確認できます。

        删除本地笔记将取消其待发送 Notion 任务（未写入远端）；删除后仍可通过「撤销」恢复本地笔记。
        繁 刪除本機筆記將取消其待傳送 Notion 任務（未寫入遠端）；刪除後仍可透過「還原」恢復本機筆記。
        en Deleting the note on this Mac cancels its waiting send to Notion (nothing was written there). You can still bring the note back with Undo.
        ja このMacのメモを削除すると、送信待ちのNotion項目も取り消されます（Notionには書き込まれていません）。削除後も「取り消す」で元に戻せます。

        该笔记正在发送或待确认，队列将保留任务记录直至核对完毕，避免留下无人认领的远端页面。
        繁 該筆記正在傳送或待確認，佇列將保留任務記錄直至核對完畢，避免留下無人認領的遠端頁面。
        en This note is being sent or its result is unconfirmed. The queue keeps the item until the check is done, so no unknown page is left in Notion.
        ja このメモは送信中か、結果が未確認です。持ち主のわからないページがNotionに残らないよう、照合が終わるまでキューに記録を残します。

        仅删除本地笔记，不会删除 Notion 远端记录（远端页面 ID：{0}）。删除后仍可通过「撤销」恢复本地笔记。
        繁 僅刪除本機筆記，不會刪除 Notion 遠端記錄（遠端頁面 ID：{0}）。刪除後仍可透過「還原」恢復本機筆記。
        en Deletes only the note on this Mac, not the page in Notion (page ID: {0}). You can still bring the note back with Undo.
        ja このMacのメモだけを削除し、Notion側のページは削除しません（ページID：{0}）。削除後も「取り消す」で元に戻せます。

        删除本地笔记不会删除 Notion 远端已有记录；删除后可通过「撤销」恢复本地笔记。
        繁 刪除本機筆記不會刪除 Notion 遠端已有記錄；刪除後可透過「還原」恢復本機筆記。
        en Deleting the note on this Mac doesn't delete what is already in Notion. You can bring the note back with Undo.
        ja このMacのメモを削除しても、Notionにあるページは削除されません。削除後も「取り消す」で元に戻せます。

        「{0}」
        繁 「{0}」
        en “{0}”
        ja 「{0}」

        更多操作
        繁 更多操作
        en More Actions
        ja その他の操作

        发送到 Notion…
        繁 傳送到 Notion…
        en Send to Notion…
        ja Notionに送信…

        核对远端
        繁 核對遠端
        en Check Notion
        ja Notionと照合

        确认状态…
        繁 確認狀態…
        en Confirm Status…
        ja 状態を確認…

        在 Notion 中查看
        繁 在 Notion 中檢視
        en View in Notion
        ja Notionで見る

        检查远端
        繁 檢查遠端
        en Check Page
        ja ページを確認

        回原文
        繁 回原文
        en To Text
        ja 原文へ

        预览
        繁 預覽
        en Preview
        ja プレビュー

        回到原文
        繁 回到原文
        en Back to the text
        ja 原文に戻る

        Notion 发送预览
        繁 Notion 傳送預覽
        en Notion send preview
        ja Notion送信プレビュー

        发送到 Notion
        繁 傳送到 Notion
        en Send to Notion
        ja Notionに送信

        取消发送任务
        繁 取消傳送任務
        en Cancel this send
        ja 送信を取り消す

        手动重试发送
        繁 手動重試傳送
        en Retry sending
        ja 手動で再送信

        核对远端状态
        繁 核對遠端狀態
        en Check the status in Notion
        ja Notion側の状態を照合

        确认待确认状态
        繁 確認待確認狀態
        en Confirm the unconfirmed status
        ja 未確認の状態を確認

        印刷页 {0}
        繁 印刷頁 {0}
        en Printed page {0}
        ja 印刷ページ {0}

        （{0}）
        繁 （{0}）
        en ␣({0})
        ja （{0}）

        译：{0}{1}
        繁 譯：{0}{1}
        en Translation: {0}{1}
        ja 訳：{0}{1}

        已发送{0} · 笔记已修改
        繁 已傳送{0} · 筆記已修改
        en Sent{0} · note changed since
        ja 送信済み{0} · その後メモを変更

        {0}{1} · 笔记已修改
        繁 {0}{1} · 筆記已修改
        en {0}{1} · note changed since
        ja {0}{1} · その後メモを変更

        打开单条发送确认面板
        繁 開啟單條傳送確認面板
        en Open the send confirmation for this note
        ja このメモの送信確認を開く

        查看已发送位置（不会重复发送）
        繁 檢視已傳送位置（不會重複傳送）
        en See where it was sent (it won't be sent twice)
        ja 送信先を見る（重複して送信されることはありません）

        DD Reader 生词
        繁 DD Reader 生字
        en DD Reader Vocabulary
        ja DD Reader 単語帳

        DD Reader 生词卡.txt
        繁 DD Reader 單字卡.txt
        en DD Reader Vocabulary.txt
        ja DD Reader 単語カード.txt

        还没选生词卡文件存放的文件夹。
        繁 還沒選單字卡檔案存放的檔案夾。
        en No folder has been chosen for the vocabulary file yet.
        ja 単語カードのファイルを保存するフォルダがまだ選ばれていません。

        找不到生词卡文件夹：{0}。可能被移动或改名了，请重新选择。
        繁 找不到單字卡檔案夾：{0}。可能被移動或改名了，請重新選擇。
        en Can't find the vocabulary folder: {0}. It may have been moved or renamed. Choose it again.
        ja 単語カードのフォルダが見つかりません：{0}。移動したか名前が変わった可能性があります。選び直してください。

        还没有查过的词。在书里查词后，查到释义的单词和短语会自动记下来。
        繁 還沒有查過的詞。在書裡查詞後，查到釋義的單字和片語會自動記下來。
        en No words have been looked up yet. Words and phrases you look up in a book are kept automatically once a definition is found.
        ja まだ単語を調べていません。本の中で調べ、意味が見つかった単語や語句は自動で記録されます。

        写入失败：{0}
        繁 寫入失敗：{0}
        en Couldn't write the file: {0}
        ja 書き込めませんでした：{0}

        原页面
        繁 原頁面
        en Open Page
        ja 元のページ

        （{0} · {1}）
        繁 （{0} · {1}）
        en ␣({0} · {1})
        ja （{0} · {1}）

        其他例句
        繁 其他例句
        en Other examples
        ja その他の例文

        出自《{0}》{1}
        繁 出自《{0}》{1}
        en From “{0}” {1}
        ja 『{0}』{1}より

        正面
        繁 正面
        en Front
        ja 表

        背面
        繁 背面
        en Back
        ja 裏

        标签
        繁 標籤
        en Tags
        ja タグ

        DD Reader 生词卡 · {0}.txt
        繁 DD Reader 單字卡 · {0}.txt
        en DD Reader Vocabulary · {0}.txt
        ja DD Reader 単語カード · {0}.txt

        存到这里
        繁 存到這裡
        en Save Here
        ja ここに保存

        选一个文件夹存放生词卡文件。每次导出会更新同一个「{0}」，再在 Anki 里导入它。
        繁 選一個檔案夾存放單字卡檔案。每次匯出會更新同一個「{0}」，再在 Anki 裡匯入它。
        en Choose a folder for the vocabulary file. Each export updates the same file, “{0}”, which you then import into Anki.
        ja 単語カードのファイルを保存するフォルダを選んでください。書き出すたびに同じ「{0}」を更新します。それをAnkiに読み込みます。

        设置没能保存，这次导出仍然有效
        繁 設定沒能儲存，這次匯出仍然有效
        en The setting couldn't be saved, but this export still works
        ja 設定は保存できませんでしたが、今回の書き出しは有効です

        Anki 牌组：
        繁 Anki 牌組：
        en Anki deck:
        ja Ankiのデッキ：

        Anki 牌组名称
        繁 Anki 牌組名稱
        en Anki deck name
        ja Ankiのデッキ名

        没有这个牌组时，Anki 导入时会新建。用「::」可以放进子牌组，例如「英语::DD Reader」。
        繁 沒有這個牌組時，Anki 匯入時會新建。用「::」可以放進子牌組，例如「英文::DD Reader」。
        en If the deck doesn't exist, Anki makes it on import. Use “::” for a subdeck, e.g. “English::DD Reader”.
        ja デッキがない場合は、Ankiが読み込むときに作成します。「::」でサブデッキに入れられます（例：「英語::DD Reader」）。

        先打开一本书，再导出它的生词
        繁 先開啟一本書，再匯出它的生字
        en Open a book first, then export its words
        ja 先に本を開いてから、単語を書き出してください

        生词卡正在导出，请稍等
        繁 單字卡正在匯出，請稍等
        en The vocabulary cards are being exported. Please wait.
        ja 単語カードを書き出しています。お待ちください

        还没有查过的词
        繁 還沒有查過的詞
        en No words looked up yet
        ja まだ単語を調べていません

        这本书里还没有查过的词
        繁 這本書裡還沒有查過的詞
        en No words looked up in this book yet
        ja この本ではまだ単語を調べていません

        在书里双击、长按或拖选查词，查到释义的单词和短语会自动记下来，连同所在的句子和页码。
        繁 在書裡按兩下、長按或拖選查詞，查到釋義的單字和片語會自動記下來，連同所在的句子和頁碼。
        en Double-click, press and hold, or drag over a word in a book to look it up. Words and phrases with a definition are kept automatically, with their sentence and page number.
        ja 本の中でダブルクリック、長押し、ドラッグのどれかで単語を調べます。意味が見つかった単語や語句は、その文とページ番号と一緒に自動で記録されます。

        正在从维基词典补词源 {0}/{1}
        繁 正在從維基詞典補詞源 {0}/{1}
        en Adding etymologies from Wiktionary {0}/{1}
        ja ウィクショナリーから語源を追加中 {0}/{1}

        已导出 {0} 张生词卡
        繁 已匯出 {0} 張單字卡
        en {0} vocabulary {0|card|cards} exported
        ja 単語カードを{0}枚書き出しました

        文件：{0}\n在 Anki 里选「文件 › 导入…」，选这个文件，卡片会进入牌组「{1}」。同一个词再导入会更新原来的卡片，不会多出一张。
        繁 檔案：{0}\n在 Anki 裡選「檔案 › 匯入…」，選這個檔案，卡片會進入牌組「{1}」。同一個詞再匯入會更新原來的卡片，不會多出一張。
        en File: {0}\nIn Anki, choose File › Import… and pick this file. The cards go into the deck “{1}”. Importing the same word again updates its card instead of adding another.
        ja ファイル：{0}\nAnkiで「ファイル › 読み込む…」を選び、このファイルを指定すると、カードがデッキ「{1}」に入ります。同じ単語をもう一度読み込むと、カードは増えずに更新されます。

        \n\n{0} 个词没有词源。
        繁 \n\n{0} 個詞沒有詞源。
        en \n\n{0} {0|word has|words have} no etymology.
        ja \n\n{0}語には語源がありません。

        在「DD Reader › 联网功能」中打开「从维基词典查词源」后再导出，会联网补上。
        繁 在「DD Reader › 連網功能」中開啟「從維基詞典查詞源」後再匯出，會連網補上。
        en Turn on “Look up etymology in Wiktionary” in DD Reader › Online Features and export again to add them.
        ja 「DD Reader › オンライン機能」で「ウィクショナリーで語源を調べる」をオンにして書き出し直すと、追加されます。

        有 {0} 个词这次没连上维基词典，下次导出会再试。
        繁 有 {0} 個詞這次沒連上維基詞典，下次匯出會再試。
        en Wiktionary couldn't be reached for {0} {0|word|words}. The next export will try again.
        ja {0}語はウィクショナリーに接続できませんでした。次の書き出しでもう一度試します。

        这次最多补 60 个，还有 {0} 个下次导出时继续补。
        繁 這次最多補 60 個，還有 {0} 個下次匯出時繼續補。
        en Up to 60 are added at a time. The other {0} will follow with the next exports.
        ja 一度に追加できるのは60語までです。残り{0}語は次の書き出しで追加します。

        用 Anki 导入
        繁 用 Anki 匯入
        en Import into Anki
        ja Ankiで読み込む

        没能导出生词卡
        繁 沒能匯出單字卡
        en The vocabulary cards couldn't be exported
        ja 単語カードを書き出せませんでした

        重新选择…
        繁 重新選擇…
        en Choose Again…
        ja 選び直す…

        还没选 Obsidian 库文件夹。
        繁 還沒選 Obsidian 儲存庫檔案夾。
        en No Obsidian vault folder has been chosen yet.
        ja Obsidianの保管庫フォルダがまだ選ばれていません。

        找不到 Obsidian 库文件夹：{0}。可能被移动或改名了，请重新选择。
        繁 找不到 Obsidian 儲存庫檔案夾：{0}。可能被移動或改名了，請重新選擇。
        en Can't find the Obsidian vault folder: {0}. It may have been moved or renamed. Choose it again.
        ja Obsidianの保管庫フォルダが見つかりません：{0}。移動したか名前が変わった可能性があります。選び直してください。

        这本书还没有笔记。
        繁 這本書還沒有筆記。
        en This book has no notes yet.
        ja この本にはまだメモがありません。

        库里已经有很多叫「{0}」的文件，没有找到可用的文件名。
        繁 儲存庫裡已經有很多叫「{0}」的檔案，沒有找到可用的檔案名。
        en The vault already has many files named “{0}”, and no free name was found.
        ja 保管庫に「{0}」という名前のファイルがたくさんあり、使えるファイル名が見つかりませんでした。

        %% 这一段由 DD Reader 导出，再次导出时会整段替换。写在结束标记之外的内容会保留。 %%
        繁 %% 這一段由 DD Reader 匯出，再次匯出時會整段取代。寫在結束標記之外的內容會保留。 %%
        en %% This part was exported by DD Reader and is replaced as a whole on the next export. Anything written outside the end marker is kept. %%
        ja %% この部分はDD Readerが書き出したもので、次に書き出すとまるごと置き換わります。終わりの目印より外に書いた内容はそのまま残ります。 %%

        ### 便签和文本框
        繁 ### 便利貼和文字框
        en ### Sticky notes and text boxes
        ja ### 付箋とテキストボックス

        - PDF 第 {0} 页 · {1}：{2}
        繁 - PDF 第 {0} 頁 · {1}：{2}
        en - PDF page {0} · {1}: {2}
        ja - PDF {0}ページ · {1}：{2}

        **译文**{0}：{1}
        繁 **譯文**{0}：{1}
        en **Translation**{0}: {1}
        ja **訳文**{0}：{1}

        用这个文件夹
        繁 用這個檔案夾
        en Use This Folder
        ja このフォルダを使う

        选你的 Obsidian 库（vault）文件夹。每本书存成一个 .md 文件，再次导出会更新同一个文件。
        繁 選你的 Obsidian 儲存庫（vault）檔案夾。每本書存成一個 .md 檔案，再次匯出會更新同一個檔案。
        en Choose your Obsidian vault folder. Each book becomes one .md file, and exporting again updates the same file.
        ja Obsidianの保管庫（vault）フォルダを選んでください。1冊が1つの.mdファイルになり、もう一度書き出すと同じファイルを更新します。

        存到库里的文件夹：
        繁 存到儲存庫裡的檔案夾：
        en Folder in the vault:
        ja 保管庫内のフォルダ：

        留空就放在库的最外层
        繁 留空就放在儲存庫的最外層
        en Leave empty for the top of the vault
        ja 空なら保管庫のいちばん上に保存

        存到库里的文件夹
        繁 存到儲存庫裡的檔案夾
        en Folder in the vault
        ja 保管庫内のフォルダ

        带上译文
        繁 帶上譯文
        en Include translations
        ja 訳文も含める

        「{0}」看起来不是 Obsidian 库
        繁 「{0}」看起來不是 Obsidian 儲存庫
        en “{0}” doesn't look like an Obsidian vault
        ja 「{0}」はObsidianの保管庫ではないようです

        这个文件夹里没有 .obsidian 文件夹，Obsidian 可能还没打开过它。仍然用它吗？
        繁 這個檔案夾裡沒有 .obsidian 檔案夾，Obsidian 可能還沒開啟過它。仍然用它嗎？
        en There is no .obsidian folder inside. Obsidian may not have opened it yet. Use it anyway?
        ja この中に.obsidianフォルダがありません。まだObsidianで開いていない可能性があります。それでも使いますか？

        仍然使用
        繁 仍然使用
        en Use Anyway
        ja それでも使う

        先打开一本书，再导出它的笔记
        繁 先開啟一本書，再匯出它的筆記
        en Open a book first, then export its notes
        ja 先に本を開いてから、メモを書き出してください

        这本书还没有笔记
        繁 這本書還沒有筆記
        en This book has no notes yet
        ja この本にはまだメモがありません

        已导出
        繁 已匯出
        en Exported
        ja 書き出しました

        已更新
        繁 已更新
        en Updated
        ja 更新しました

        {0} {1} 条笔记到 Obsidian：{2}{3}
        繁 {0} {1} 則筆記到 Obsidian：{2}{3}
        en {0} {1} {1|note|notes} in Obsidian: {2}{3}
        ja メモ{1}件をObsidianに{0}：{2}{3}

        还没有笔记可以导出
        繁 還沒有筆記可以匯出
        en There are no notes to export yet
        ja 書き出すメモがまだありません

        「{0}」：{1}
        繁 「{0}」：{1}
        en “{0}”: {1}
        ja 「{0}」：{1}

        已导出 {0} 本书、{1} 条笔记到 Obsidian
        繁 已匯出 {0} 本書、{1} 則筆記到 Obsidian
        en {1} {1|note|notes} from {0} {0|book|books} exported to Obsidian
        ja {0}冊のメモ{1}件をObsidianに書き出しました

        文件在库里的「{0}」，每本书一个 .md。
        繁 檔案在儲存庫裡的「{0}」，每本書一個 .md。
        en The files are in “{0}” in the vault, one .md per book.
        ja ファイルは保管庫の「{0}」にあります。1冊につき.mdが1つです。

        最外层
        繁 最外層
        en the top folder
        ja いちばん上

        \n\n这些没导出：\n{0}
        繁 \n\n這些沒匯出：\n{0}
        en \n\nNot exported:\n{0}
        ja \n\n書き出せなかったもの：\n{0}

        没能导出到 Obsidian
        繁 沒能匯出到 Obsidian
        en Couldn't export to Obsidian
        ja Obsidianに書き出せませんでした

        PDF 第 {0} 页
        繁 PDF 第 {0} 頁
        en PDF page {0}
        ja PDF {0}ページ

        稍后弄懂
        繁 稍後弄懂
        en Review Later
        ja あとで理解する

        已弄懂
        繁 已弄懂
        en Resolved
        ja 理解済み

        稍后弄懂 ({0})
        繁 稍後弄懂 ({0})
        en Review Later ({0})
        ja あとで理解する ({0})

        第 {0} 页 · 印刷页 {1}
        繁 第 {0} 頁 · 印刷頁 {1}
        en Page {0} · Printed page {1}
        ja {0}ページ · 印刷ページ {1}

        已标为「稍后弄懂」
        繁 已標為「稍後弄懂」
        en Marked for later review
        ja 「あとで理解する」に追加しました

        此处已标为「稍后弄懂」
        繁 此處已標為「稍後弄懂」
        en Already marked for later review
        ja ここはすでに「あとで理解する」に追加済みです

        标为稍后弄懂
        繁 標為稍後弄懂
        en Mark for Later Review
        ja 「あとで理解する」に追加

        标成已弄懂
        繁 標成已弄懂
        en Mark as Resolved
        ja 理解済みにする

        重新打开「稍后弄懂」
        繁 重新開啟「稍後弄懂」
        en Reopen for Review
        ja 未解決に戻す

        重新打开
        繁 重新開啟
        en Reopen
        ja もう一度確認

        写答案
        繁 寫答案
        en Write Answer
        ja 答えを書く

        改答案
        繁 改答案
        en Edit Answer
        ja 答えを編集

        写下答案
        繁 寫下答案
        en Write Answer
        ja 答えを書く

        写下答案（⌘↩ 或失焦保存，Esc 取消）
        繁 寫下答案（⌘↩ 或按其他地方儲存，Esc 取消）
        en Write your answer (⌘↩ or click away to save, Esc to cancel)
        ja 答えを書く（⌘↩か欄外クリックで保存、Escで取り消し）

        写下弄懂后的答案… ⌘↩ 保存
        繁 寫下弄懂後的答案… ⌘↩ 儲存
        en Write what you learned… ⌘↩ to save
        ja 分かった答えを書く… ⌘↩で保存

        答：{0}
        繁 答：{0}
        en Answer: {0}
        ja 答え：{0}

        未分章
        繁 未分章
        en Unsectioned
        ja 章なし

        暂无待弄懂的内容。选中文字按 ⌥⌘L 即可先留个记号。
        繁 尚無待弄懂的內容。選取文字按 ⌥⌘L 即可先留個記號。
        en Nothing marked for later review yet. Select text and press ⌥⌘L to mark it quietly.
        ja あとで理解する項目はまだありません。文字を選んで⌥⌘Lを押すと印を付けられます。

        还没有标为已弄懂的内容。
        繁 還沒有標為已弄懂的內容。
        en No resolved items yet.
        ja 理解済みの項目はまだありません。

        - [ ] **稍后弄懂**
        繁 - [ ] **稍後弄懂**
        en - [ ] **Review Later**
        ja - [ ] **あとで理解する**

        - [x] **已弄懂**
        繁 - [x] **已弄懂**
        en - [x] **Resolved**
        ja - [x] **理解済み**

        **解答**：{0}
        繁 **解答**：{0}
        en **Answer**: {0}
        ja **答え**：{0}

        筛选笔记
        繁 篩選筆記
        en Filter Notes
        ja メモを絞り込む
        """#
}
