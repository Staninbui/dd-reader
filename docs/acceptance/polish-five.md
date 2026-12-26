# 五项打磨合成一版：验收步骤（临时文件，合并前删掉）

分支 `feature/polish-five`。里面有：查词卡片、问 AI、离线词典和生词本、夜间变暗和带密码的 PDF、便签进侧栏和精灵让位。代码是在没有 Swift 的机器上写和合并的，除查词卡片外都没有编译过。

## 规矩

- 在 `/private/tmp` 下的临时 worktree 里做。不动已安装的 DD Reader、它的数据、设置和钥匙串，不改系统设置和网络，不合并，不打安装包。
- 看界面用改了标识的副本，数据路径写进副本 Info.plist 的 `LSEnvironment`，全部指向临时文件夹；钥匙串用测试的服务名。
- 截图只留在本机 `~/Downloads/五项打磨验收/`，不推到 GitHub（仓库是公开的）。
- 编译错误直接修；笔误和写错的测试也可以修。小步提交，推到 `feature/polish-five`。涉及设计的不要改，记下来。
- 某一步做不了就跳过并写明原因，不要停在那里。时间或额度不够时按下面的顺序做，做到哪写到哪。
- 只连本机的假服务器（`Scripts/fake_ai_server.py`）。不要用真的 key，不要向真的云端服务发请求。

## 顺序

1. 准备词典，编译，全部测试。
2. 带密码的 PDF 能不能加密写回去（第 4 部分 B 的 8、9）。
3. 第 6 部分：五项之间的互相影响。
4. 第 1 到第 5 部分。
5. 四种语言、深浅两种外观、最窄窗口。

## 准备、编译、测试

1. `python3 Scripts/build-dictionary.py`。它只从 ECDICT 官方仓库（github.com/skywind3000/ECDICT，MIT）固定的一次提交下载一个 66 MB 的 csv，核对 SHA-256 后整理成 `Resources/Dictionary/ecdict.tsv`：56,872,979 字节，SHA-256 `0f9fbfb07d1e1c04be4ec78a857663752f977ac75f23507b5cf8b68550b84816`。别的什么都不装。这个文件不要提交。
2. `swift build`，再 `swift test`。写下总数和失败的原文。`theRealDictionaryAnswersAtOnce` 不应该被跳过。
3. 最可能编译不过：`PDFPassword.swift` 的 `accessPermissions`、`permissionsStatus`、`.accessPermissionsOption`；`NightPages.swift` 的 `SIMD3` 和 `CIFilter(name:parameters:)`。
4. `anAnnotatedCopyAsksForTheSamePassword`、`aFilledFormAsksForTheSamePassword` 如果失败，不要改，把错误原文写进报告。写不出去时应当报错、不留文件，绝不能去掉密码再存。

## 第 1 部分：查词卡片（第 1 轮没做完或没通过的）

1. 查询框里带换行时，卡片高度要跟上，底部按钮不能被切。
2. 单词、词组、长句、跨行、整段各一次；选区在页面顶部、中间、底部，双栏左右两栏。卡片不盖选区和紧接着的下一行。
3. 「详情」打开和收起，整句、恢复选区、调整起点终点、发音、高亮、记一笔、固定到侧栏再切回浮窗。

## 第 2 部分：问 AI

先设 README 里的环境变量到一个新的临时文件夹（至少 `DDREADER_AI_CONFIG_PATH`、`DDREADER_ASSISTANT_MODEL_PATH`、`DDREADER_ONLINE_ACCESS_PATH`、`DDREADER_AI_KEYCHAIN_SERVICE`、笔记和对话那几个），起 `Scripts/fake_ai_server.py`。

A. 没选过模型
1. 选一个词：卡片上只有「高亮」「记一笔」「问 AI」。点开「详情」，也没有别的 AI 按钮。
2. 点「问 AI」：下面写「还没有选 AI 模型…」和「去设置…」。点它，右侧打开DD助手，看得到五个服务。
3. 在「AI 设置…」里填假服务器地址和模型 fake，保存。卡片里的按钮变成「问 AI」，没有自己发出去；再点才解释。

B. 正常用（本机假模型）
4. 选一句话，点一次「问 AI」：不用开详情，答案就在卡片下面。短答案卡片不留大片空白，长答案能滚。
5. 再点一次「问 AI」：答案不变，假服务器没有第二次请求。点「重新解释」才再问。
6. 答案出来后点「接着问」：到DD助手，原文和答案都带过去。
7. 右键「问 AI」：三项「解释这段」「带去问DD助手」「带去问读书精灵」，各点一次。
8. 换一个选区：上一段的答案收起。在详情里改了查询文字、没按回车就点「问 AI」，问的是改过的文字。
9. 选区靠页面顶部、靠底部各试一次，答案出来后卡片仍完整在窗口里、不盖住选区。固定到右侧栏（280 宽）也试一次。
10. 选中 2000 字以上再点：打开DD助手，不报错。跨句待确认时「问 AI」是灰的。

C. 联网只同意一次
11. 把设置文件写成 `{"baseURL":"https://llm.invalid/v1","model":"m"}`（这个地址连不出去），钥匙串里用测试的服务名。没有 key 时点「问 AI」：先说缺 key，不问联网。
12. 存一个假 key 后点「问 AI」：出一次说明，写着三处各发什么。点「取消」：什么都不发，答案那块不出现。
13. 再点，选「打开」：显示连不上（正常）。接着去DD助手提问、和精灵说一句：都不再问同意。
14. 「DD Reader › 联网功能」只有两项。关掉「AI（云端服务）」：卡片里的答案收起；再点又会问。

D. 从旧版升级（每次先退出，写好文件再打开）
15. 联网文件写 `{"version":1,"enabled":["readingCompanion"]}`：菜单里「AI（云端服务）」是横杠；精灵照旧能聊；点「问 AI」要再同意一次，说明最上面写「你以前只允许过其中一部分」。从菜单点横杠，多一个「全部关掉」。
16. 写三个都有（`aiExplanation`、`readingCompanion`、`assistantLibraryAndPageNotes`）：直接打勾，哪里都不问。写旧的 `assistantAndLibrary` 代替最后一个：菜单是横杠，精灵和问 AI 照旧能用，DD助手要再同意一次（因为会多发便签和文本框）。
17. `ai-service.json` 是模型 A，`assistant-model.json` 是模型 B：打开后「问 AI」用 A，DD助手用 B，没有自己变。模型菜单里有「问 AI 和精灵也用 B」，点了以后三处都是 B，`assistant-model.json` 没了。
18. 设置窗口里自己填过的地址（比如 `http://127.0.0.1:11999/v1`），换成别的服务后，模型菜单里还找得到它。
19. 旧的 DeepSeek key 仍列出、能选。

E. 四种语言各看一眼卡片按钮、右键菜单、同意说明（说明在小屏幕上按钮不能掉出屏幕）、AI 设置窗口；深浅色各一次。

## 第 3 部分：离线词典和生词本

用改了标识、数据另放的副本，`DDREADER_VOCABULARY_PATH` 指到临时文件。

**词典**（目标语言简体中文，先关掉 Wi-Fi 再试 1 到 4；关网请用户自己做，不方便就跳过，代码里没有联网请求）
1. 双击 `throughput`：卡片先出「n. 生产量, 通过量」和音标。点「详情」有常用度、词形；macOS 词典有这个词时接在下面，中间有它的名字。
2. `models`、`ran`、`matrices`：给出 model、run、matrix，详情写明「models 是 model 的…」。`meeting` 仍是「会议」，并写「也是 meet 的现在分词」。`found`、`saw` 第一行是 find、see 的意思。
3. 拖选 `gradient descent`、`loss functions`、`in terms of`：都有释义。
4. `xzqq`：说没找到，不再叫人去装词典。
5. 目标语言换成日语、英语：离线词典只出英文释义，不出中文。换成繁体：释义是繁体。
6. 德文书里的词：不出离线词典。
7. 「词源」页签仍然正常。

**生词本**
8. 查过 3 个词后按 ⇧⌘B，再从书库左栏点「生词本」：都能打开，左栏的数字对得上。
9. 搜英文、中文释义、例句里的词；按书筛选；三种排序。
10. 「回到原文」：同一本书、另一本书、书库开着时，都跳到那一页并标出那个词。把书从书库移除后再点，下面提示找不到。
11. 「去掉」再「撤销」；去掉后退出重开，词没有回来。
12. 「全部释义」展开、收起；发音按钮。
13. 「导出到 Anki…」：选了某本书时只导出那本。
14. 用一份旧的 `vocabulary.json`（1.6.0 存的）打开：旧词都在，也有常用度。
15. 四种语言、深色浅色、窗口缩到最小：文字和按钮不被切。空的生词本有一句说明。

先看：繁体释义（`Hans-Hant`）；生词本例句和全部释义在窄窗口里的换行高度；第一次查词要不要等。关 Wi-Fi 的步骤跳过。

## 第 4 部分：夜间变暗、带密码的 PDF

### 准备样例（假密码，现场生成）

存成 `make-samples.swift`，用 `swift make-samples.swift /tmp/dd-night` 跑：

```swift
import AppKit
import PDFKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

func draw(_ name: String, keys: [CFString: Any]?) {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(dir.appendingPathComponent(name) as CFURL, mediaBox: &box, keys as CFDictionary?)!
    for page in 1...4 {
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        func line(_ text: String, _ y: CGFloat, _ color: NSColor = .black, _ size: CGFloat = 14) {
            (text as NSString).draw(at: CGPoint(x: 50, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color])
        }
        line("Lantern report, page \(page)", 760, .black, 22)
        for row in 0..<8 { line("The lantern keeps a small light through the long night. Row \(row).", 720 - CGFloat(row) * 26) }
        line("https://example.org/lantern", 500, NSColor(srgbRed: 0.02, green: 0.27, blue: 0.68, alpha: 1))
        // Curves whose color matters.
        for (index, color) in [NSColor.red, .blue, NSColor(srgbRed: 0, green: 0.5, blue: 0, alpha: 1)].enumerated() {
            let curve = NSBezierPath()
            curve.move(to: CGPoint(x: 60, y: 300))
            curve.curve(to: CGPoint(x: 290, y: 330 + CGFloat(index) * 50), controlPoint1: CGPoint(x: 140, y: 480 - CGFloat(index) * 60),
                        controlPoint2: CGPoint(x: 200, y: 260 + CGFloat(index) * 40))
            color.setStroke(); curve.lineWidth = 2; curve.stroke()
        }
        // A picture: bright sky, dark ground.
        NSGradient(colors: [NSColor(srgbRed: 0.75, green: 0.88, blue: 1, alpha: 1), NSColor(srgbRed: 0.3, green: 0.55, blue: 0.9, alpha: 1)])!
            .draw(in: CGRect(x: 330, y: 340, width: 210, height: 110), angle: 90)
        NSColor(srgbRed: 0.15, green: 0.3, blue: 0.12, alpha: 1).setFill(); CGRect(x: 330, y: 290, width: 210, height: 50).fill()
        context.endPDFPage()
    }
    context.closePDF()
}
draw("普通样例.pdf", keys: nil)
draw("带密码样例.pdf", keys: [kCGPDFContextUserPassword: "sample-lantern-42", kCGPDFContextOwnerPassword: "sample-owner-77"])
draw("能读不能印.pdf", keys: [kCGPDFContextOwnerPassword: "sample-owner-77", kCGPDFContextAllowsPrinting: false])
```

再拿一份能填的表单（之前验收 1.0.1 用的那份），在「预览」里另存成加密的，密码同样用 `sample-lantern-42`。

### A. 夜间页面变暗

1. 深色界面打开「普通样例」。页面默认还是白纸，胶囊最右边有月亮。鼠标停上去说「把页面变暗 ⇧⌘M」。
2. 点月亮。量截图里的颜色：纸约 `#1B1C1F`，字约 `#DCDBD8`，页面外约 `#2A2B2F`（各差 6 以内）。
   - 纸如果是中灰（`#60` 上下），说明滤镜拿到的不是线性颜色：去掉 `filters()` 里头尾两个 `CIGammaAdjust` 再看。
   - 页面外如果很亮，说明画布没有经过滤镜：把 `PageLight.canvas` 直接换成 `surround` 的颜色。
3. 红线还是红、蓝线还是蓝、绿线还是绿，链接是浅蓝。图片明暗反过来，这是预期的。
4. 页面边上有没有一圈发亮的光晕（页面阴影变亮）。有就记下来，附图。
5. 页码、缩放、滚动位置在点之前和之后都不动。来回点 5 次也不动。
6. 五种颜色的高亮、下划线、删除线各一处，加一个便签、一个文本框：都看得见，字读得清，五种颜色分得开。切换两次，颜色回到原样。
7. 暗页上新加一处高亮，颜色和已有的一致。选中一段文字，选区里的字读得清。
8. ⌘F 搜 `lantern`：当前这处和其他处分得开，字读得清。切换亮暗时跟着变。
9. 表单：填一格，输入框是深底浅字；正在输入时切换，已打的字还在。勾选框、单选、下拉看得清。
10. 点笔记跳回原文，蓝框看得清；提示条、查词卡片、搜索条、精灵的颜色没有跟着反。
11. 换一本打开，还是暗的。退出再开，还是暗的。
12. 切到浅色界面：页面是白纸（各记各的）。切回深色：又变暗。
13. 暗着导出带批注的 PDF，用「预览」打开：白纸，标记颜色正常。
14. 侧栏打开、窗口缩到最窄：胶囊不溢出，月亮还在，和精灵不打架。
15. 快速滚动、放大到 400%：不卡、不闪白。和白纸时比一比。
16. 四种语言各看一次月亮的提示、菜单「导航 › 页面变暗」和切换后的提示条，没有被切掉。
17. 回到书库：菜单项变灰；书库的封面不受影响。

### B. 带密码的 PDF

1. 打开「带密码样例」：弹出密码框，光标已在里面，「打开」是灰的。
2. 按「取消」：什么都没变，原来打开的那本还在原处。
3. 输错：说「密码不对，再试一次」，框是空的。再错一次，还能再输。
4. 输 `sample-lantern-42`：能读，查词、翻译、搜索、高亮、笔记都正常。
5. 从这几个入口各开一次，都要问密码：⌘O、拖进窗口、书库里点、最近打开、访达里双击。
6. 读到第 3 页，换一本，再回来：重新问密码，输对后回到第 3 页，标记还在。
7. 有没存的表单时去开带密码的文件：先问要不要存，再问密码。
8. 导出带批注的 PDF：保存面板和完成提示都说要用同一个密码。用「预览」打开副本：要密码，输对后标记在。
9. 加密表单：填好按 ⌘S，提示「密码和原文件一样」。副本要密码，填的内容在，勾选还在。再改一次再存，更新的是同一份。
10. 把文件拖进书库（先不打开）：按文件名显示，不算「打不开」。打开过之后也没有封面图；缓存的 covers 文件夹里没有它的图。
11. 用所有者密码 `sample-owner-77` 也能打开。
12. 「能读不能印」不问密码，和以前一样。
13. 在应用的数据文件夹和偏好设置里搜 `sample-lantern-42`、`sample-owner-77`：一处都没有。
14. 导出文件夹里没有留下以 `.ddreader-` 结尾的临时文件。
15. 让 DD助手打开这本书：弹密码框，不会说已经打开了。

## 第 5 部分：便签进侧栏、精灵让位

### 一、笔记侧栏（⇧⌘L）
1. 开一本书，加 1 条笔记、2 个便签、1 个文本框，分在不同页。打开侧栏：4 条都在，按页码和页内位置排，数字是 4。
2. 点便签卡片：跳到那一页，便签闪一下；用后退能回到原来的位置。双击不会跳两次。
3. 搜「便签」「文本框」、便签里的字、页码：各自只剩对应的。
4. 点铅笔：跳过去并打开编辑框，改完侧栏跟着变。
5. 删一个便签，再按 ⌘Z：回来了，颜色、位置、文字不变。
6. 边界：
   - 只有便签没有笔记的书：侧栏不是空的，导出按钮能点，书库里的笔记数和搜索也算上它。
   - 超过 4 行的长便签在最窄的侧栏里：只显示 4 行，不盖住按钮。
   - 空白便签：不出现在侧栏里。
   - 把原文件挪走再看：能看、能删，点卡片不跳也不报错，能去找文件。
   - 深色和浅色、四种语言各看一眼。

### 二、DD助手
1. 便签里写一句别处没有的话，问 DD助手「我在哪里写过……」：找得到，出处写着「便签」，点它跳到那个便签。
2. 便签在另一本书里：点出处会打开那本书再跳过去。
3. 关掉「我的笔记」再问：找不到便签。
4. 让它改或删这个便签：它说要你自己动手，便签没变。
5. 用一份以前同意过云端服务的设置：第一次提问会重新弹同意，文字里写明便签和文本框。点取消就什么都不发。

### 三、精灵
1. 把精灵放在右下角，打开 DD助手让底部工具栏移到她下面：她往旁边让开，工具栏每个按钮都能点。
2. 查一个词让卡片盖到她：她让开；关掉卡片约 0.6 秒后她回到原位。
3. 卡片开着时滚动页面、连着查几个词：她不来回跳。
4. 她说话时：气泡也不盖卡片和工具栏。打开「问精灵」输入框：同样不盖。
5. 把她拖到工具栏上松手：她挪开一点。把她拖到别处，移动和缩放窗口、重开应用：还在你放的地方。
6. 边界：
   - 窗口缩到最窄（520）：实在没有空处时先保证卡片不被挡，不会跑出屏幕。
   - 卡片固定到右侧后：她不再为它让位。
   - 回书库：她回到自己的位置。
   - 系统打开「减弱动态效果」：直接换位置，不滑动。
   - 她的右键菜单、大小调整、按住说话都照常。

## 第 6 部分：互相影响

**同意和发送**
1. 联网文件写旧的三样（`aiExplanation`、`readingCompanion`、`assistantAndLibrary`）：DD助手第一次提问弹同意，说明里写着「便签和文本框」。点取消，什么都不发；点打开，三处都不再问。
2. 用本机假服务器：便签里写一句别处没有的话，问 DD助手，看假服务器收到的内容里有它。关掉「我的笔记」再问，收到的内容里没有。

**带密码的文件**
3. 只放进书库、没打开过：问 DD助手书库里有什么，假服务器收到的内容里只有文件名，没有正文。
4. 打开它，加一个便签、一条笔记、查两个词。侧栏里都在。换一本书后从侧栏的全部笔记、书库搜索、DD助手的出处点这个便签：要么先问密码，要么说明在哪本书第几页，不能崩、不能静默没反应。
5. 生词本里点这个词的「回到原文」：先问密码，输对后停在那个词并标出来。再试一次点取消：原来那本书还在原处。输错一次再输对，也要停在那个词。
6. 让 DD助手导出带批注的 PDF：副本要密码，便签和文本框都在里面。
7. 密码框的说明比以前长（写明查过的词也存在本机）：四种语言都不能被切，按钮在屏幕内。

**夜间变暗**
8. 暗页上：便签和侧栏里的颜色条对得上；从侧栏、DD助手、生词本跳过去时的标记看得清；查词卡片、生词本窗口、精灵的颜色没有跟着反。
9. 底部胶囊多了月亮：窗口最窄、侧栏打开、精灵在右下角时，每个按钮都能点，精灵让开后不抖。

**卡片和精灵**
10. 卡片会躲精灵，精灵也会躲卡片：把精灵放在选区旁边，查词，点「详情」，点「问 AI」等长答案出来，再滚动、连查五个词。两边不能来回跳，卡片始终完整在窗口里。
11. 右键「问 AI」›「带去问读书精灵」：输入框打开后，卡片和输入框不重叠。

**词典、卡片和问 AI**
12. 查 `throughput`：卡片先给离线词典的一两行；「详情」里词条很长时卡片能滚、不出屏幕；再点「问 AI」，答案在词条下面，按钮还在。固定到 280 宽的侧栏再看一遍。
13. 查一句话：不出词典，先出译文；点「问 AI」后再点「详情」，不错位。

**菜单**
14. ⇧⌘B、⇧⌘M、⌘J、⇧⌘L、⌘D 各管各的。书库里「页面变暗」是灰的，「生词本…」能用。帮助里的快捷键表有这几条。

## 截图和报告

- 每项留几张：查词卡片（单词、句子）、问 AI 的答案、同意说明、生词本、夜间页面、密码框、笔记侧栏里的便签、精灵让开前后。简体、宽 1000，浅色为主，夜间的用深色。请用 Read 逐张打开这些，其余拼成总览也用 Read 打开。
- 最后列一张表：每一步通过、不通过或没做，附原因；测试总数和失败原文；改过的提交；没看到的部分。
- 做完清理副本和 worktree，截图留着。
