# DD Reader

读英文技术资料用的原生 macOS PDF 阅读器:在同一个窗口里查词、读懂长句、记下想法,然后从原来那一行接着读。

A native macOS PDF reader for English technical papers and books, with in-place lookup, translation and notes. The interface is in Simplified Chinese.

> 个人项目,仍在早期试用阶段。没有签名或公证过的安装包,需要从源码构建。

## 功能

- **查词**:双击单词直接查;长按左键滑查,松开固定;按住 `⌥` 把指针停在词上即可查词,不用点击;`⌥` 单击取词或在同栏拖选。悬停用的键可以在「查询 › 悬停查词」里换成 `⌃`、`fn` 或关闭。使用 macOS 系统词典,可发音。
- **拖选即查**:普通拖选一段文字,松开鼠标就显示查询,四个词以上自动翻译。不需要时在「查询 › 拖选松手即查询」里关掉。
- **词源**:查词面板可切到「词源」。本地英文词典带 ORIGIN 段时直接显示;在「DD Reader › 联网功能」里打开「从维基词典查词源」后,会并列显示维基词典的英语词源并附词条链接。默认关闭。
- **AI 解释(可选)**:选中文字后,在查询面板点「AI 解释」,结合上下文解释。在「DD Reader › AI 解释设置…」里选来源:**本机模型**(Ollama、LM Studio、llama.cpp,自动查找正在运行的服务,不需要 key,不出本机,没有查询费用)或**云端服务**(DeepSeek、OpenAI、OpenRouter 等兼容 OpenAI 接口的服务,用你自己的 API key,需要勾选允许联网)。模型从服务列出的清单里选,也可以手动输入。默认关闭,只有点按钮才发送。
- **双栏版面**:选区默认锁定起始栏,处理换行连字符,尽量不把两栏文字拼在一起。
- **整句与翻译**:一键扩展到整句,用系统的设备端翻译(需要本机已下载对应语言包)。
- **导航**:目录、页码跳转、内链往返、文内搜索、最近阅读和续读。
- **笔记**:高亮、摘录、写想法,从笔记列表回到原文位置。原 PDF 不会被改写。
- **Notion(可选)**:把选中的单条笔记写入指定数据库,支持离线排队、限流重试和重复写入保护。

目前只支持带文字层的 PDF。扫描件可以浏览,但不能查词。EPUB、OCR 等见 [docs/feature-prompts.md](docs/feature-prompts.md) 里的 M3、M4。

## 环境要求

- macOS 15 或更新版本
- Swift 6.0 工具链或更新(建议安装 Xcode)
- 没有第三方依赖

开发和实测环境是 macOS 27、Swift 6.4,更早的版本尚未实际验证。

## 构建与运行

```bash
git clone https://github.com/Staninbui/dd-reader.git
```

```bash
cd dd-reader
```

```bash
sh Scripts/run.sh
```

脚本会编译并在 `.build/DD Reader.app` 生成应用后打开。重新构建后,macOS 可能会再次询问钥匙串访问权限,因为应用没有固定的开发者签名。

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 打开文件 | `⌘O` |
| 查找 / 下一处 / 上一处 | `⌘F` / `⌥⌘G` / `⇧⌥⌘G` |
| 后退 / 前进 | `⌘[` / `⌘]` |
| 目录 | `⌘T` |
| 前往页 | `⌘G` |
| 查询选区 / 整句 | `⌘D` / `⇧⌘D` |
| 高亮选区 | `⇧⌘H` |
| 笔记侧栏 | `⇧⌘L` |
| 保存笔记 | `⌘↩` |
| 设置 | `⌘,` |

## 连接 Notion(可选)

不连接 Notion 也能使用全部阅读和本地笔记功能。

1. 在 Notion 创建一个内部连接(internal integration),只开启读取和插入内容权限。
2. 建一个数据库,并把它(只把它)授权给这个连接。建议的列:

   | 列名 | 类型 |
   | --- | --- |
   | `Name` | 标题(必需) |
   | `Book` | 文本或单选 |
   | `Page` | 文本 |
   | `Quote` | 文本 |
   | `Thought` | 文本 |
   | `Local ID` | 文本(建议保留,用于核对是否重复写入) |

3. 在应用里按 `⌘,`,粘贴令牌并选择目标。令牌保存在 macOS 钥匙串。

## 读书精灵 Live2D 原型(试验)

用 Live2D 官方示例模型试一个站在阅读窗口右下角的角色:她跟着阅读窗口移动,翻页和选中文字时会看过去,眼睛跟着鼠标,口型跟着系统语音动,能换表情和动作,并显示帧率、内存和模型体积。设计草案在 PR #7。

仓库里不含任何 Live2D 的代码或模型,需要你自己下载并接受 Live2D 的许可:

1. 从 Live2D 官网下载「Cubism SDK for Web」(https://www.live2d.com/en/sdk/download/web/),阅读并接受它的许可后解压。示例模型适用「Free Material License」,个人和年营收 1000 万日元以下的公司可以用,要注明出处。
2. 安装 Node.js(`brew install node`),然后运行:

   ```sh
   Scripts/setup-live2d.sh 解压后的SDK文件夹
   ```

   默认复制 Hiyori、Mao、Haru 三个模型,也可以在后面写别的模型名,或写 `all`。文件装在 `~/Library/Application Support/DDReader/Live2D/`,设置环境变量 `DDREADER_LIVE2D_DIR` 可以换位置。
3. 运行应用,在「精灵」菜单选「显示或隐藏精灵(Live2D 原型)」(`⌘⇧J`)。拖动角色可以放到任何位置,滚轮调整大小,双击让她做个动作,右键打开控制栏和其他选项。

内存一栏的「网页进程」读的是 WebKit 未公开的进程号,只用于这个原型;显卡进程的占用要在活动监视器里看。

## 数据与隐私

- 笔记、阅读记录、Notion 配置、发送队列和联网开关保存在本机 `~/Library/Application Support/DDReader/`。这些文件包含你摘录的原文、想法和 PDF 的本地路径。
- 查词和翻译使用系统能力,应用本身不把文本发给第三方服务。下载语言包由 macOS 处理。
- 联网功能默认全部关闭,开关保存在本机。打开「从维基词典查词源」后,只有在查词面板切到「词源」时,才会把当前查询的单词或短语发送到 `en.wiktionary.org`。不发送整句、笔记、PDF 或文件路径;变量名、公式、数字等查询词不会发送。维基词典内容采用 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) 许可,面板会标明来源并提供词条链接。
- 只有在你点「AI 解释」时,才会把选中的文字和同一页前后各约 400 字原文交给你设置的模型。不发送文件名、路径、笔记或其他页面。按钮的提示里能看到将发送的全部内容。本机模型(127.0.0.1 / localhost)只在这台 Mac 上处理,不需要联网开关;设置窗口查找本机服务时只访问本机端口 11434、1234、8080。云端服务需要先打开「AI 解释(云端服务)」联网开关,且只接受 https。API key 只存在本机钥匙串(不同步),按服务地址分开保存,不会被发到别的地址;服务地址和模型名保存在 `ai-service.json`。云端费用由你的服务账户承担,AI 的解释可能出错。
- 只有在你确认发送后,笔记内容才会写入 Notion。PDF 文件和本地路径不会发送。
- 应用没有统计或遥测。

## 开发

```bash
swift build
```

测试使用 Swift Testing,会创建真实的 AppKit 窗口,需要在登录的图形会话中运行。一次跑完全部测试可能卡住,建议按套件运行,例如:

```bash
swift test --filter NotionF16Tests
```

下列环境变量用于把开发数据和日常数据分开:

| 变量 | 作用 |
| --- | --- |
| `DDREADER_NOTES_PATH` | 笔记文件 |
| `DDREADER_HISTORY_PATH` | 阅读记录文件 |
| `DDREADER_LOOKUP_GESTURES_PATH` | 查词手势设置文件 |
| `DDREADER_NOTION_CONFIG_PATH` | Notion 配置文件 |
| `DDREADER_NOTION_QUEUE_PATH` | 发送队列文件 |
| `DDREADER_KEYCHAIN_SERVICE` | 钥匙串服务名 |
| `DDREADER_NOTION_BASE_URL` | 本地模拟服务地址,只接受回环地址 |
| `DDREADER_ONLINE_ACCESS_PATH` | 联网功能开关文件 |
| `DDREADER_AI_CONFIG_PATH` | AI 服务地址和模型文件 |
| `DDREADER_AI_KEYCHAIN_SERVICE` | AI key 的钥匙串服务名 |

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `Sources/DDReader/` | 应用源码(AppKit、PDFKit) |
| `Tests/DDReaderTests/` | 测试 |
| `Scripts/` | 运行脚本、图标生成、测试样例生成 |
| `Resources/` | 应用图标 |
| `docs/` | 产品规划与分功能的开发、验收清单 |

## 参与

欢迎提 issue。提交改动前请说明复现步骤或要解决的阅读场景,并附上跑过的检查。请不要在 issue 或测试样例中放入受版权保护的文档、真实令牌或个人笔记。

## 许可证

[MIT](LICENSE)

本项目与 Notion Labs 没有从属或背书关系。
