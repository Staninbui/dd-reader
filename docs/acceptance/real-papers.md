# 真论文和真模型：第 1 轮（临时文件，合并前删掉）

分支 `fix/real-papers`。`main` 就是 1.7.0。分支上有两个要比较的提交：

- **A = `git log` 里标题以「真论文验收」开头的提交**：程序和 1.7.0 一样，只加了自动核对。
- **B = 分支最新**：多了两处修改。行末断词先查离线词典；正文行首的「Fig. 4 …」不再当成图注，图注第一行开头的句子能取整。

都是在没有 Swift 的机器上写的，没有编译过。

## 规矩

- 在 `/private/tmp` 下的临时 worktree 里做。不动已安装的 1.7.0、它的数据、设置和钥匙串：用户正在用它。不改系统设置，不合并，不打安装包。
- 看界面用改了标识、数据另放的副本，和前几轮一样。副本里不填任何云端 key，只选本机 Ollama。
- 模型只用本机 Ollama 里已有的 gemma4。没有就停在那一步写明，不要下载模型，不要装东西，不要改 Ollama 的设置。
- 截图和 PDF 只留在本机 `~/Downloads/真论文验收`，不推到 GitHub（仓库公开）。结果的文字可以推：别带用户名和本机路径。
- 某一步做不了就跳过并写明原因。

## 1. 准备

1. 下载三份 PDF 到 `~/Downloads/真论文验收/pdf`，文件名和许可见 `Tests/RealPapers/README.md`。只从那三个地址下。记下大小和 SHA-256。
2. 词典：`python3 Scripts/build-dictionary.py`（和上一轮一样；机器上已有那份 csv 或 tsv 就拷过来用）。
3. 看一眼 Ollama：`ollama --version`、`ollama list`、`ollama show <gemma4 的名字>`，记下模型全名、参数量、上下文长度。Mac 的芯片和内存也记下。

## 2. 选词（A 和 B 各一次）

1. 在 B 上 `swift build`、全部 `swift test`（不设 `DDREADER_REAL_PAPERS`）。编译错误、笔误、写错的测试可以直接修并推上来。写总数和失败原文。
2. 分别在 A 和 B 上：`DDREADER_REAL_PAPERS=… DDREADER_REAL_OUT=…/A（或 B） swift test --filter thirtyPlaces`。A 上编译不过的地方，把 B 上修好的测试文件拿过去用，不要拿程序代码。
3. 结果里写「标注要核对」的，打开那一页看原文，把 `Tests/RealPapers/cases.json` 的标注改对再跑。只改标注写错的地方，不要为了通过去改应有的答案。
4. 把 `places.md` 存成 `docs/acceptance/real-papers-r1/places-A.md`、`places-B.md`，提交推上来。

## 3. 真模型回答（B 上一次）

1. `DDREADER_REAL_PAPERS=… DDREADER_REAL_OUT=…/B DDREADER_REAL_MODEL=<全名> swift test --filter realAnswers`。共 19 题。先跑一题估一下时间也行；太慢就跑到哪算哪，`answers.md` 每答一题就写一次。
2. 跑的时候另开一个终端看 `ollama ps`，记下 CONTEXT 和用的是不是 GPU。跑完在 Ollama 的日志（`~/.ollama/logs/server.log`）里找 `truncat`，把这段时间里的几行贴进报告：输入有没有被截断、截到多少。
3. `answers.md` 存成 `docs/acceptance/real-papers-r1/answers.md`，提交推上来。对错由我照原文判，不用改写回答。

## 4. 界面（B 的副本，gemma4）

1. **真鼠标**：打开 `pointer-generator.pdf` 第 1 页，普通拖选左栏「However, these models have two」到「repeat themselves.」，再从左栏往右栏多拖一点。看选区有没有带进右栏的字，有没有提示。`gw150914.pdf` 第 5 页左栏随便拖三行，再试一次。
2. **查词卡片**：`gw150914.pdf` 第 1 页双击 interferome-/ters，第 4 页双击 maxi-/mize；`thinkstats2.pdf` 第 46 页双击 supermar-/kets。卡片第一眼是不是释义，有没有「请核对断词」。再查 ringdown、inspiral、abstractive、histogram 四个词，记下头两行写什么。
3. **DD助手**：`pointer-generator.pdf` 停在第 1 页，问「训练时用的是哪个优化器？学习率是多少？」。看等多久出第一个字，有没有一直显示进度；点回答里的页码，跳到的那一页有没有答案。再问一句追问「那 batch size 呢？」（答案 16，第 6 页右栏）。
4. **精灵**：`gw150914.pdf` 第 3 页，问「啁啾质量大概是多少？」。等待时有没有动静，气泡放不放得下，公式念得对不对。
5. **问 AI**：选中 `pointer-generator.pdf` 第 4 页「Note that the coverage loss is bounded」，在卡片里问 AI。
6. 路上看见的显示毛病都记下：公式里的字、连字（ﬁ、ﬀ）、上下标、引用链接上的双击。
7. 每项留一张图，主要的用 Read 逐张打开。

## 5. 报告

列表写每一步通过、不通过或没做；A 和 B 各对几处；`swift test` 总数和失败原文；模型全名、上下文、每题秒数；日志里的截断；改过的提交；没看到的部分。清理副本和 worktree，PDF 留着下一轮用。
