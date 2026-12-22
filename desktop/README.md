# DD Reader · Windows 和 Linux 版

读英文 PDF 用的阅读器:双击查词,拖选看翻译和难词,随手高亮、记笔记,再导出到 Obsidian 和 Anki。

这是 DD Reader 的跨平台版本,和 macOS 原生版(仓库根目录)功能对应、数据格式一致:导出到 Obsidian 的笔记文件、Anki 生词卡的卡片 id 都和 Mac 版相同,两边导出的同一本书会更新同一个文件、同一张卡。

## 下载和安装

| 系统 | 文件 | 说明 |
| --- | --- | --- |
| Windows 10 / 11(64 位) | `DD-Reader-版本-win-x64-setup.exe` | 安装程序,不需要管理员权限,装在你自己的账户下 |
| Windows(免安装) | `DD-Reader-版本-win-x64.zip` | 解压后双击 `DD Reader.exe` |
| Linux(大多数发行版) | `DD-Reader-版本-linux-x86_64.AppImage` | 右键「属性 › 允许作为程序执行」,或 `chmod +x` 后双击 |
| Debian / Ubuntu | `DD-Reader-版本-linux-amd64.deb` | `sudo apt install ./DD-Reader-版本-linux-amd64.deb` |

**Windows 第一次打开时**:安装程序没有付费的代码签名,Windows 可能显示「Windows 已保护你的电脑」。点「更多信息」,再点「仍要运行」。

**Linux 的 AppImage** 需要 FUSE。Ubuntu 22.04 以后如果双击没反应,装一下 `libfuse2`(`sudo apt install libfuse2t64`,22.04 是 `libfuse2`),或者改用 deb 包。

安装后在 PDF 文件上右键「打开方式」就能选 DD Reader,不会改动你原来默认的 PDF 软件。

## 怎么用

第一次打开,点「先用示例试试」:示例文档第一页是一段简单的英文小故事,第二页是一篇论文格式的短文,可以把下面几件事都试一遍。随时按 `F1` 看快速上手。

- **查词**:双击单词,右边显示中文意思、音标、常用度(五颗星最常用)、考试标签(中考、高考、四级、六级、考研、托福、雅思、GRE)和词形变化。选中 `flies`、`studies` 这样的变形会自动找到原形。词典随软件附带,不联网也能用。
- **看句子**:按住鼠标拖过一句话再松开,右边显示整句翻译和句子里的难词,点难词能看详细释义。双击单词时也会显示它所在的原句,点「查整句的意思」把选区扩到整句。
- **AI 讲解**:两档。「讲简单点」用最简单的话和生活里的例子讲;「深入解析」先一句话说清在讲什么,再拆长句结构和术语,适合读论文。讲解可以「存为笔记」。
- **高亮和笔记**:选中后点「高亮」,或用五种颜色、下划线、删除线;点「记一笔」写想法(`Ctrl+Enter` 保存)。点页面上已有的标记可以换颜色、写想法、复制原文或删除,删除和标记都能撤销。
- **笔记侧栏**:按阅读顺序列出这本书的所有笔记,可以搜索、只看写了想法的、点一下回到原文并闪一下位置。
- **生词本**:双击查过的词自动记下来,保留最近 3 个例句和出处,可以看这本书的或全部书的。
- **复制引用**:`Ctrl+Shift+C` 复制选中的文字,后面带上书名和页码,写论文、做读书笔记时直接粘贴。
- **接着读**:每本书读到哪里会自动记住,首页「最近读过」显示进度。
- **其他**:目录、页码跳转(可以输入印刷页码如 `iv`)、文内查找、后退和前进(`Alt+←`/`Alt+→`)、`Ctrl+滚轮`缩放、夜间阅读(把页面变暗)、深色界面、界面放大(标准、大、特大)。

## 翻译和 AI(可选)

单词释义不需要 AI。整句翻译和 AI 讲解需要接一个 AI 服务,在「设置 › 翻译和 AI」里选:

- **本机模型(免费)**:装 [Ollama](https://ollama.com/download),运行 `ollama pull qwen3:4b` 下载一个中英文都好的小模型,DD Reader 会自动找到它。文字不出这台电脑。LM Studio、llama.cpp 也能自动找到。
- **云端服务**:DeepSeek、硅基流动、OpenAI、OpenRouter,或任何兼容 OpenAI 接口的服务。填你自己的 API key,费用由你的账号承担。key 用系统钥匙串加密保存。

设置页有「测试一下」按钮,能马上知道配好了没有。

## 导出

- **Obsidian**:「设置 › 导出」选库文件夹。每本书一个 `书名.md`,开头是 YAML 属性,每条笔记有页码、章节、引文、想法、译文和块链接 id。再次导出只替换 `<!-- dd-reader:start -->` 和 `<!-- dd-reader:end -->` 之间的部分,你在 Obsidian 里写的其他内容会保留。
- **Markdown 文件**:不用 Obsidian 也可以把一本书的笔记存成一个 `.md` 文件。
- **带批注的 PDF**:另存一份副本,标记写成标准的 PDF 高亮、下划线、删除线批注,想法和译文写在批注里,Acrobat、浏览器、手机上的 PDF 软件都能看到。原文件不会改动。
- **Anki 生词卡**:每个词一张卡,正面是单词和例句,背面是释义、词源和出处。在 Anki 里「文件 › 导入」选导出的 `.txt`。同一个词再导入会更新原来的卡片。需要 Anki 2.1.55 或更新。

## 数据和隐私

- 笔记、生词、阅读记录、设置都存在这台电脑上:Windows 在 `%APPDATA%\DD Reader\data`,Linux 在 `~/.config/DD Reader/data`。菜单「帮助 › 打开数据文件夹」能直接打开。卸载时不会删除,重装后笔记还在。
- 没有统计或遥测。只有三种情况会联网:你打开了「从维基词典查词源」并在查词面板展开「词源」(只发这个单词);电脑没有英文朗读声音、你打开了「联网取单词读音」并点了喇叭(只发这个单词);你设置了云端 AI 服务并点了翻译或讲解(发选中的文字和本页前后约 800 字)。
- 打开 PDF 时会算一个文件指纹(SHA-256),用来在文件改名或换位置后认出是同一本书。

## 从源码构建

需要 Node.js 22。

```bash
cd desktop
npm install
npm start                 # 构建并运行
npm test                  # 单元测试
npm run e2e               # 界面自动测试(Linux 上用 xvfb-run npm run e2e)
npm run dist:linux        # 打 AppImage 和 deb
npm run dist:win          # 打 Windows 安装程序和 zip(在 Linux 上也能打)
```

第一次构建会从 GitHub 下载 ECDICT 词典数据(固定版本,校验 SHA-256),生成 `resources/dict/ecdict.tsv.gz`。

## 技术说明

- Electron + [pdf.js](https://github.com/mozilla/pdf.js) 显示 PDF,TypeScript,没有前端框架。
- 词典:[ECDICT](https://github.com/skywind3000/ECDICT)(MIT),从 77 万词条里保留了约 17 万个有中文释义且常用或常见的词条。
- 带批注的 PDF:[pdf-lib](https://github.com/Hopding/pdf-lib)(MIT)。
- 窗口进程不能直接读文件或联网,所有文件、词典和网络请求都在主进程里,API key 不会进入窗口。
