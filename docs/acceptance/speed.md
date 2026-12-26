# 测速（给 Mac 上的会话，合并前删掉）

分支 `feature/speed-trial`，从 1.7.0（main 4fbe5e1）开，应用代码没有改，只多了 `Scripts/speed/`。先读 `Scripts/speed/speed.py` 开头的说明。

## 规矩

- 在 `/private/tmp` 下的临时 worktree 里做，脚本的产物都在 `/private/tmp/ddreader-speed`。不动已安装的 DD Reader、它的数据、设置和钥匙串，不改系统设置，不用 `sudo`，不合并，不打安装包。
- 不弹窗授权：如果系统问屏幕录制之类的权限，一律拒绝并写下来。脚本只看自己窗口的画面，没有画面时照样能量，只是少了「新页出现」和「页面画完」两项。
- 测的时候别同时编译或跑别的重活。正式测之前看一眼负载，明显有别的程序在忙就等一会儿，等不到就写明。
- 截图和 PDF 不推到 GitHub。

## 第 1 轮：量现在的 1.7.0

1. `python3 Scripts/speed/speed.py build base 4fbe5e1`。Swift 代码在云端没有编译过：`Scripts/speed/*.swift` 里的编译错误直接修，小步提交并推到 `feature/speed-trial`。不要改 `Sources/`。
2. `python3 Scripts/speed/speed.py samples`。会画 5 个 PDF，并从 progit 的 GitHub 发布页下载一本公开许可的书（19 MB，核对 SHA-256）。下载不成就不用这本。逐个打开看一眼第 1 页：有字、图不是空白。
3. `python3 Scripts/speed/speed.py run base --quick`，再 `report base`。检查：没有以 `!` 开头的行；`held`、`first`、`done` 都有数字，且 `held` 不大于 `done`；`scan-250.pdf` 的 `blank` 不是 100；查词的词是对的（`results.jsonl` 里的 `word`）。不对就先修脚本。
4. 正式测：`python3 Scripts/speed/speed.py run base --rounds 5`，估计要二三十分钟。窗口会自己弹到前面，其间不要碰。然后 `report base`。
5. `python3 Scripts/speed/speed.py profile base --only book-1500.pdf --only scan-250.pdf --only form-40.pdf`。在每份 `sample-*.txt` 里找主线程上最重的几条，写出 DDReader 自己的函数名和占的份额。
6. 把 `report.md` 整份打印出来，再写：改了脚本的哪里、机器和电源状态、哪些数字你觉得不可信、没做到什么。
7. 先留着 `/private/tmp/ddreader-speed`，下一轮要拿 `base` 和改过的版本轮流测。

## 读代码时怀疑的地方（等数据说话）

| 哪里 | 为什么 |
|---|---|
| `Reader.openInternal` | 在主线程上把整份文件读一遍算 SHA-256，文件越大越久 |
| 同上 | `PDFDocument(url:)` 开两次，第二次只为判断页面有没有文字层 |
| `FormFilling.restoreValues` 和 `values` | 有表单时把所有页走两遍 |
| `ReadingHistory.apply` | 文件改过内容时，在主线程上从头到尾找原来的句子。这一项脚本没有量 |
| `Reader.currentSelectionSnapshot` | 每查一个词都把整份目录走一遍，目录越长越慢 |
| `LanguageDetector.document` | 第一次查词时读前几页 |
| `OutlineSidebar` | 目录开着时一次建好并展开所有行 |
| `VocabularyStore.saveNow` | 每查一个词，在主线程上把整本生词写一遍 |
| `LibraryFiles` | 新文件打开后在后台再开一次、画封面，和正文抢磁盘 |
