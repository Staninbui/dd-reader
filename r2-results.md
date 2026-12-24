# 书库首页 第 2 轮验收（feature/library-home @ cade3d8）

**结论：不通过。** 书库的操作部分都能用；不通过的原因是加进来的 PDF 标题、作者缺字，单元测试里有同一类失败。

只测试，没改代码、没合并；没动已安装的 1.0.1 和它的数据（测试期间它没在运行）。测试版标识 `local.ddreader.library-test`，数据在 `/tmp`。

## 一、编译和测试

| 项 | 结果 |
|---|---|
| swift build | 通过 |
| LibraryIdentityTests | 通过（8/8） |
| LibraryQueryTests | 通过（8/8） |
| LibraryStoreTests | **不通过**：12 项，1 项失败（2 处断言） |
| 全部测试 `--skip ColumnTests` | **不通过**：507 项 / 50 组，只有上面这 2 处失败（该项在全量里用了 26 秒，单跑 0.24 秒） |
| ColumnTests | 通过（8/8） |
| 设 DDREADER_LIBRARY_SHOTS 再跑 LibraryStoreTests | 出了 4 张图（`r2-shot-*.png`），同一项仍失败 |

报错原文（日志 `r2-LibraryStoreTests.log`）：

```
✘ Test folderBecomesACollectionAndCopiesBecomeOneEntry() recorded an issue at LibraryTests.swift:299:9: Expectation failed: found.title == "Memory Bandwidth Ceilings in Column Stores"
↳   found.title → "Memory Bandwidth Ceilings in Column Store"
✘ Test folderBecomesACollectionAndCopiesBecomeOneEntry() recorded an issue at LibraryTests.swift:300:9: Expectation failed: found.authors == ["Eva Novak", "Ravi Iyer"]
↳   found.authors → ["Eva Novak", "Ravi Iy"]
```

## 二、屏幕

| 步 | 结果 | 现象 |
|---|---|---|
| a 旧记录 | 通过 | 5 份都在；页码进度对（31/140、10/19、99/160、1/14）；2503 和海岸线各 1 条笔记，和 notes.json 一致；deleted-later 显示「找不到文件」 |
| b 加文件 | **不通过** | 书有封面；论文的标题、作者缺字或缺失（见下） |
| c 数据库文件夹 | 通过 | 成为合集「数据库」，3 份；内容相同的两份只出现一次（保留的是 `download (7).pdf` 这个文件名）；broken.pdf 没加入，左下角提示打不开，没卡住 |
| d 分类和筛选 | 通过 | 论文 7 列表、书籍 4 封面、书籍+在读 2，左栏数字和结果一致 |
| e 搜索 | 要求的几项通过 | 「缓存」命中 1 条笔记；「seki」2 篇（正文）；不存在的词显示「没有找到」；Esc 清空。**附加发现**：搜论文真实标题 `Sparse Routing` 结果为 0（b 的连带问题） |
| f 阅读往返 | 通过 | 31→33 页，⌘B 回书库显示第 33/140 页、24%，再回去仍是 33 页；阅读时工具栏有「书库」。注：方向键在这本上没翻页，翻页是用滚动做的 |
| g 右键 | 通过 | 改标题和作者、标为读完、加入合集、移出书库（14→13，原 PDF 还在）都生效 |
| h 窄窗口 / 深色 / 重启 | 通过 | 520 宽：左栏收成下拉框，列表只留进度列，没有重叠；深色下封面网格和列表可读；重启后 13 项、改过的标题、读完标记、合集、列表视图都在 |

### b 的具体现象

| 文件 | 显示的标题 | 显示的作者 |
|---|---|---|
| 2503.01234v2.pdf | `arse Routing for Lo ng-Context Re` | 空 |
| p1187-weiss.pdf | `A Field Guide to C che-Friendly` | `Tolu Adeb` |
| S1000-9825-24.pdf | `多模态检索中的弱对齐问` | `题, 沈知远, 陈立 …` |
| main-final(3).pdf | `2021 How Childr en Le` | `An Eye-Tra` |
| chi22-0417.pdf | `ors Why Re ders Re` | 空 |
| download (7).pdf | `ors Memory B ndwidth Ceilings in Column` | 空 |
| vldb21-122.pdf | `, 2021 Query Pla nning Under Skewed` | 空 |
| sample-form.pdf | `類提出票（見本）`（少「書」） | — |
| The Lantern Compiler Book.pdf | 正确 | `Tess Brightw` |
| Designing Quiet Software | 正确 | 空（首页有作者名） |

**可能原因（推断，没改代码验证）**：这些样例 PDF 的 `PDFPage.string` 在词中间带换行（例如 `Sp\narse Routing for Long-\nContext Re\na`）。`LibraryFiles.swift` 的 `lines(of:box:)` 按 `\n` 切行，标题识别建立在它上面。样例是浏览器打印生成的，其他来源的 PDF 是否同样缺字没有测。

## 时间和滚动

- 一次加 10 份（6 份新的）：约 1–2 秒内全部显示，含封面；加文件夹约 1 秒。
- 滚动后截图时画面都已画好；帧率量不了，「卡不卡」只能说没看到卡顿迹象。

## 其他观察

- 「broken.pdf 打不开」的提示在之后的搜索、编辑操作里一直留在左下角，重启后消失。
- 图里的列表视图，「最近打开」的长日期会被截断（`2027年1月1…`）。

## 没做的和环境说明

- 读书精灵没点；测试中没出现系统弹窗。
- 应用没有自己的外观开关，单独给测试版写深色设置不生效，所以临时把系统外观从「自动」切到「深色」，看完已改回「自动」（当时为浅色）。
- 结束时已 `sh samples/start.sh cleanup`。
