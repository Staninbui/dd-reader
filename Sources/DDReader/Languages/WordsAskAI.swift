// 问 AI, the one switch for the cloud and the one choice of a model.
extension LanguageTable {
    static let askAI = #"""
        AI（云端服务）
        繁 AI（雲端服務）
        en AI (Cloud)
        ja AI（クラウド）

        打开后，AI 可以用你选的云端服务回答。「问 AI」、DD助手和读书精灵都算在内，只问这一次。会发送：\n\n· 问 AI：你点它时，选中的文字、同一页前后各约 {0} 字原文，以及这段里出现的本书术语表条目（最多 30 条）。\n· DD助手：你提问时，你的问题和前面的对话、书名、当前这一页的文字、选中的文字、有关的几条记忆，以及里面出现的本书术语表条目（最多 30 条）。为了回答，它可能再读这本书的别的页，或者翻你的笔记、便签和文本框。在书库里还会用到文件的数量、书名、作者、合集、进度和开头约 240 字。\n· 读书精灵：你和精灵说话时，当前这一页的文字（约 {1} 字以内）、选中的文字、页码、最近几轮对话、「关于你的记忆」里有关的几条，以及里面出现的本书术语表条目（最多 30 条）。精灵主动搭话时也会发送，可以在精灵的右键菜单里关掉。\n\n填 key 和选模型时，会向填过 key 的服务要一次模型列表。不会发送 PDF 文件、文件路径，也不会发送密码。key 只交给它自己的服务。费用由你的服务账户承担，回答可能出错。本机模型不需要打开这个开关。
        繁 開啟後，AI 可以用你選的雲端服務回答。「問 AI」、DD助手和讀書精靈都算在內，只問這一次。會傳送：\n\n· 問 AI：你點它時，選取的文字、同一頁前後各約 {0} 字原文，以及這段裡出現的本書術語表條目（最多 30 條）。\n· DD助手：你提問時，你的問題和前面的對話、書名、目前這一頁的文字、選取的文字、有關的幾則記憶，以及裡面出現的本書術語表條目（最多 30 條）。為了回答，它可能再讀這本書的別的頁，或者翻你的筆記、便利貼和文字框。在書庫裡還會用到檔案的數量、書名、作者、收藏集、進度和開頭約 240 字。\n· 讀書精靈：你和精靈說話時，目前這一頁的文字（約 {1} 字以內）、選取的文字、頁碼、最近幾輪對話、「關於你的記憶」裡有關的幾條，以及裡面出現的本書術語表條目（最多 30 條）。精靈主動搭話時也會傳送，可以在精靈的右鍵選單裡關掉。\n\n填 key 和選模型時，會向填過 key 的服務要一次模型列表。不會傳送 PDF 檔案、檔案路徑，也不會傳送密碼。key 只交給它自己的服務。費用由你的服務帳號承擔，回答可能出錯。這部 Mac 的模型不需要開啟這個開關。
        en When this is on, the AI can answer through the cloud service you pick. It covers Ask AI, DD Assistant and the companion, and you are asked only this once. What is sent:\n\n· Ask AI: when you click it, the selected text, about {0} characters before and after it on the same page, and any matching terms from this book's glossary (up to 30).\n· DD Assistant: when you ask something, your question and the chat so far, the book's title, the text of the current page, the selected text, any related memories, and any matching terms from this book's glossary (up to 30). To answer, it may read other pages of this book or look through your notes, sticky notes and text boxes. In the library it also uses the number of files, titles, authors, collections, progress and roughly the first 240 characters.\n· Companion: when you talk to it, the text of the current page (up to about {1} characters), the selected text, the page number, the last few turns of the chat, the related items from What I Remember About You, and any matching terms from this book's glossary (up to 30). It sends these too when it speaks up on its own, which you can stop in its right-click menu.\n\nWhen you enter a key or pick a model, services that have a key are asked for their list of models. PDF files, file paths and passwords are never sent. A key goes only to its own service. The service charges your own account, and answers can be wrong. Models on this Mac don't need this switch.
        ja オンにすると、選んだクラウドサービスを使ってAIが回答できます。「AIに聞く」、DDアシスタント、マスコットのすべてが対象で、確認はこの1回だけです。送信する内容：\n\n· AIに聞く：クリックしたときに、選択したテキスト、同じページの前後それぞれ約{0}文字、およびその中に含まれるこの本の用語集の項目（最大30件）。\n· DDアシスタント：質問したときに、質問とこれまでの会話、本のタイトル、表示中のページのテキスト、選択したテキスト、関係のある記憶、およびその中に含まれるこの本の用語集の項目（最大30件）。回答のために、この本のほかのページや、メモ、付箋、テキストボックスを読むことがあります。ライブラリでは、ファイルの数、タイトル、著者、コレクション、進み具合、冒頭の約240文字も使います。\n· マスコット：話しかけたときに、表示中のページのテキスト（約{1}文字まで）、選択したテキスト、ページ番号、直近の会話、「あなたについての記憶」のうち関係のあるもの、およびその中に含まれるこの本の用語集の項目（最大30件）。マスコットが自分から話しかけるときにも送信します。これは右クリックメニューでオフにできます。\n\nキーの入力時とモデルの選択時には、キーを入力済みのサービスからモデルの一覧を取得します。PDFファイル、ファイルのパス、パスワードは送信しません。キーはそのサービスにだけ渡します。料金はご自身のアカウントに請求され、回答は間違うことがあります。このMacのモデルを使う場合、オンにする必要はありません。

        你以前只允许过其中一部分，那部分照旧能用。这次同意后，全部 AI 功能都能用，不再分开问。\n\n
        繁 你以前只允許過其中一部分，那部分照舊能用。這次同意後，全部 AI 功能都能用，不再分開問。\n\n
        en Earlier you allowed only some of this, and that part keeps working. If you agree now, all of the AI features can be used and you won't be asked for each one.\n\n
        ja 以前に許可したのは一部だけで、その部分はこれまでどおり使えます。今回許可すると、AIの機能がすべて使えるようになり、個別には確認しません。\n\n

        全部关掉
        繁 全部關掉
        en Turn All Off
        ja すべてオフにする

        AI 设置…
        繁 AI 設定…
        en AI Settings…
        ja AIの設定…

        AI 设置
        繁 AI 設定
        en AI Settings
        ja AIの設定

        问 AI
        繁 問 AI
        en Ask AI
        ja AIに聞く

        问 AI⟦按钮⟧
        繁 問 AI
        en Ask AI
        ja AIに聞く

        去设置…
        繁 去設定…
        en Set Up…
        ja 設定する…

        解释这段
        繁 解釋這段
        en Explain This
        ja この部分を解説

        带去问DD助手
        繁 帶去問DD助手
        en Ask DD Assistant About This
        ja DDアシスタントに聞く

        带去问读书精灵
        繁 帶去問讀書精靈
        en Ask the Companion About This
        ja マスコットに聞く

        让 AI 结合上下文解释选中的文字。右键可以带去问DD助手或读书精灵。
        繁 讓 AI 結合上下文解釋選取的文字。右鍵可以帶去問DD助手或讀書精靈。
        en The AI explains the selected text in its context. Right-click to take it to DD Assistant or the companion instead.
        ja 選択したテキストを前後の文に合わせてAIが解説します。右クリックで、DDアシスタントやマスコットに聞くこともできます。

        会把选中文字和同页前后少量原文（共约 {0} 字）发送到 {1}，按服务商价格计费。不会发送文件名、路径、笔记或其他页面。
        繁 會把選取文字和同頁前後少量原文（共約 {0} 字）傳送到 {1}，按服務商價格計費。不會傳送檔案名、路徑、筆記或其他頁面。
        en Sends the selected text and a little around it on the same page (about {0} characters in all) to {1}, at the service's price. File names, paths, notes and other pages are never sent.
        ja 選択したテキストと同じページの前後の原文（合計約{0}文字）を{1}に送信し、サービスの料金がかかります。ファイル名、パス、メモ、ほかのページは送信しません。

        还没有选 AI 模型。选一次，「问 AI」、DD助手和读书精灵就都能用。
        繁 還沒有選 AI 模型。選一次，「問 AI」、DD助手和讀書精靈就都能用。
        en No AI model has been picked yet. Pick one once, and Ask AI, DD Assistant and the companion can all use it.
        ja AIのモデルがまだ選ばれていません。一度選ぶと、「AIに聞く」、DDアシスタント、マスコットのすべてで使えます。

        完整词条、改选区和重新翻译
        繁 完整詞條、調整選取範圍和重新翻譯
        en The whole entry, the edges of the selection and translating again
        ja 項目の全文、選択範囲の調整、再翻訳

        问 AI、DD助手和精灵都用它
        繁 問 AI、DD助手和精靈都用它
        en Used by Ask AI, DD Assistant and the Companion
        ja AIに聞く、DDアシスタント、マスコットで共通

        问 AI 和精灵也用 {0}
        繁 問 AI 和精靈也用 {0}
        en Use {0} for Ask AI and the Companion Too
        ja 「AIに聞く」とマスコットでも{0}を使う

        允许 AI 联网（云端服务需要）
        繁 允許 AI 連網（雲端服務需要）
        en Let the AI go online (needed for cloud services)
        ja AIの通信を許可（クラウドサービスに必要）

        停用 AI
        繁 停用 AI
        en Turn Off the AI
        ja AIをオフにする

        「问 AI」、DD助手和读书精灵都用这里的模型，选一次就行。在DD助手输入框的左下角也能换，换了就一起换。
        繁 「問 AI」、DD助手和讀書精靈都用這裡的模型，選一次就行。在DD助手輸入框的左下角也能換，換了就一起換。
        en Ask AI, DD Assistant and the companion all use the model you pick here, so you pick it once. You can also change it at the lower left of DD Assistant's input box, and it changes for all of them.
        ja 「AIに聞く」、DDアシスタント、マスコットは、すべてここで選んだモデルを使います。選ぶのは一度だけです。DDアシスタントの入力欄の左下でも変更でき、全部まとめて変わります。

        DD助手现在单独用 {0}。在这里点「保存」后，三个都用同一个模型。
        繁 DD助手現在單獨用 {0}。在這裡點「儲存」後，三個都用同一個模型。
        en DD Assistant still uses {0} on its own. Once you click Save here, all three use the same model.
        ja DDアシスタントは現在、別に{0}を使っています。ここで「保存」をクリックすると、3つとも同じモデルになります。

        列出云端模型要先勾选「允许 AI 联网」。也可以直接输入模型名称。
        繁 列出雲端模型要先勾選「允許 AI 連網」。也可以直接輸入模型名稱。
        en To list cloud models, first check “Let the AI go online”. You can also type the model name.
        ja クラウドのモデルを表示するには、先に「AIの通信を許可」にチェックを入れてください。モデル名を直接入力することもできます。

        已保存。勾选上方「允许 AI 联网」后就能使用。
        繁 已儲存。勾選上方「允許 AI 連網」後就能使用。
        en Saved. Check “Let the AI go online” above to start using it.
        ja 保存しました。上の「AIの通信を許可」にチェックを入れると使えます。

        已停用。再点「问 AI」时会请你重新选模型。钥匙串里的 key 保留，需要时可以删除。
        繁 已停用。再點「問 AI」時會請你重新選模型。鑰匙圈裡的 key 保留，需要時可以刪除。
        en Turned off. The next time you click Ask AI, you'll be asked to pick a model again. The key stays in the keychain, and you can delete it if you like.
        ja オフにしました。次に「AIに聞く」をクリックすると、モデルを選び直すように案内します。キーチェーンのキーは残っています。必要なら削除できます。

        我还不能聊天哦。在「DD Reader › AI 设置」里配一个模型就好，本机的 Ollama 也可以。
        繁 我還不能聊天哦。在「DD Reader › AI 設定」裡設定一個模型就好，這部 Mac 的 Ollama 也可以。
        en I can't chat yet. Set up a model in DD Reader › AI Settings. Ollama on this Mac works too.
        ja まだおしゃべりできないの。「DD Reader › AIの設定」でモデルを設定してね。このMacのOllamaでも大丈夫。

        云端服务还没有 API key，在「AI 设置」里填一下吧。
        繁 雲端服務還沒有 API key，在「AI 設定」裡填一下吧。
        en The cloud service has no API key yet. Enter one in AI Settings.
        ja クラウドサービスのAPIキーがまだないよ。「AIの設定」で入力してね。

        还没有为这个云端服务保存 API key。请在「AI 设置」里填写。
        繁 還沒有為這個雲端服務儲存 API key。請在「AI 設定」裡填寫。
        en No API key is saved for this cloud service. Enter one in AI Settings.
        ja このクラウドサービスのAPIキーがまだ保存されていません。「AIの設定」で入力してください。

        读取钥匙串里的 API key 失败。可以在「AI 设置」里重新保存。
        繁 讀取鑰匙圈裡的 API key 失敗。可以在「AI 設定」裡重新儲存。
        en Couldn't read the API key from the keychain. You can save it again in AI Settings.
        ja キーチェーンのAPIキーを読み取れませんでした。「AIの設定」で保存し直せます。

        key 存好了，但没拿到模型列表。在「AI 设置」里填上模型名称就能用。
        繁 key 存好了，但沒拿到模型列表。在「AI 設定」裡填上模型名稱就能用。
        en The key is saved, but the list of models couldn't be fetched. Enter the model name in AI Settings to use it.
        ja キーは保存しましたが、モデルの一覧を取得できませんでした。「AIの設定」でモデル名を入力すると使えます。

        术语：{0}
        繁 術語：{0}
        en Glossary: {0}
        ja 用語：{0}

        {0} 条术语（{1}）
        繁 {0} 條術語（{1}）
        en {0} glossary {0|term|terms} ({1})
        ja 用語{0}件（{1}）

        会把选中文字、前后少量原文和 {0} 条术语（约 {1} 字）交给本机模型，不出本机，不收费。
        繁 會把選取文字、前後少量原文和 {0} 條術語（約 {1} 字）交給這部 Mac 的模型，不會離開這部 Mac，不收費。
        en Gives the selected text, a little around it and {0} glossary {0|term|terms} (about {1} characters) to the model on this Mac. Nothing leaves this Mac, and it's free.
        ja 選択したテキスト、前後の原文、用語{0}件（約{1}文字）をこのMacのモデルに渡します。外部には送信せず、料金もかかりません。

        会把选中文字、同页前后少量原文和 {0} 条术语（共约 {1} 字）发送到 {2}，按服务商价格计费。不会发送文件名、路径、笔记或其他页面。
        繁 會把選取文字、同頁前後少量原文和 {0} 條術語（共約 {1} 字）傳送到 {2}，按服務商價格計費。不會傳送檔案名、路徑、筆記或其他頁面。
        en Sends the selected text, a little around it on the same page and {0} glossary {0|term|terms} (about {1} characters in all) to {2}, at the service's price. File names, paths, notes and other pages are never sent.
        ja 選択したテキスト、同じページの前後の原文、用語{0}件（合計約{1}文字）を{2}に送信し、サービスの料金がかかります。ファイル名、パス、メモ、ほかのページは送信しません。
        """#
}
