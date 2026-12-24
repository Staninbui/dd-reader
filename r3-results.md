# 书库首页 第 3 轮验收（feature/library-home @ fba04c5）

**结论：不通过。** 比上一轮好很多，但 4 篇论文仍缺字或缺作者。

只测试，没改代码、没合并；没动已安装的 1.0.1 和它的数据。

## 一、编译和测试：全部通过

swift build 通过；LibraryIdentityTests 10/10；LibraryQueryTests 8/8；LibraryStoreTests 13/13；全部测试（`--skip ColumnTests`）510 项 / 50 组通过；ColumnTests 8/8。没有报错。

## 二、原因核实（数据见 `r3-pdfkit.txt`）

1. **上一轮的根因属实**：`characterBounds(at:)` 的序号不计换行。4 个样本里，按 `string` 的序号取字框都偏右几个字，减去前面的换行数才对上。`page.string` 在词中间带换行也属实。fba04c5 改用 `selectionsByLine()`，这一类错误没有了。
2. **剩下的错误**：`selectionsByLine()` 也在词中间切段，而且**落单的 `a` 有时排在它右边的片段之后**。例如 chi22 标题依次给出 `ders Rere`(x 148.8–225.0)、`d: B`(234.1–264.9)、`a`(264.9–274.1)…，缺口处的 `a`(224.9–234.1) 到后面才给。`PageLine.assemble` 按给出的顺序拼行，且只接受和行尾/行首相邻的片段，这个 `a` 就单独成了一行：标题变成 `Rere d`，作者行混进落单字母后认不出作者。
   - 我照抄拼行规则单独跑过（`r3-pdfkit.txt` 末尾），chi22 和 2503 的结果和这个解释一致；另两篇按同样现象推断。
   - 单元测试 `piecesOfOneLineArePutBackTogether` 喂的片段是从左到右排好的，所以没测到。

## 三、屏幕

### a 逐份对照第一页（见 `r3-first-pages.jpg`）

| 文件 | 标题 | 作者 | 年份 |
|---|---|---|---|
| p1187-weiss.pdf | ✅ A Field Guide to Cache-Friendly Hash Joins | ✅ Jonas Weiss, Tolu Adebayo, Lin Chen | ✅ 2019 |
| S1000-9825-24.pdf | ✅ 多模态检索中的弱对齐问题 | ✅ 沈知远, 陈立, 周念安 | ✅ 2024 |
| main-final(3).pdf | ✅ How Children Learn to Skim: An Eye-Tracking Study | ✅ Haruno Seki, Luc Petit | ✅ 2021 |
| 2503.01234v2.pdf | ✅ Sparse Routing for Long-Context Reading Models | ❌ **空**（应为 Mika Okada, Per Lindqvist, Asha Rao） | ✅ 2025 |
| chi22-0417.pdf | ❌ **Why Readers Rere d**: Backtracking in Technical PDFs（应为 Reread） | ❌ **空**（应为 Nora Solberg, Kei Yamane） | ✅ 2022 |
| download (7).pdf | ✅ Memory Bandwidth Ceilings in Column Stores | ❌ **Ev** Novák, Ravi Iyer（应为 Eva Novák） | ✅ 2023 |
| vldb21-122.pdf | ✅ Query Planning Under Skewed Workloads | ❌ **空**（应为 Tolu Adebayo, Eva Novák） | ✅ 2021 |
| Designing Quiet Software.pdf | ✅ | ✅ Mara Ellison | 2019（封面没印年份） |
| The Lantern Compiler Book.pdf | ✅ | ✅ Tess Brightwater | 2018（封面没印年份） |
| 海岸线上的数学.pdf | ✅ | ✅ 林若川 | 2020（封面没印年份） |
| b7781.pdf | ✅ 小城植物图鉴 | ✅ 周念安 | 无 |
| lec04.pdf | ✅ 分布式系统 | — | 无 |
| sample-form.pdf | ✅ 書類提出票（見本） | — | 无 |

### b 搜索：指定的三个通过

- `Sparse Routing` 1 条；`弱对齐` 1 条；`Weiss` 2 条（作者 1、笔记 1）。
- 另搜 `Why Readers Reread`：**找不到**（标题缺字的连带问题）。

### c broken.pdf 提示：通过

加完后左下角有「broken.pdf」打不开，换到「论文」后消失。

### d 截图和 520 宽：通过

论文列表、「全部」封面各一张；520 宽时左栏收成下拉框，没有重叠。

## 操作说明

- 一次加 10 份：先把「数据库」暂时挪出样例目录，面板里全选添加，再挪回来单独添加。截图时（4 秒后）两次都已全部显示。
- 面板的起始目录是往测试版自己的设置里写 `NSNavLastRootDirectory` 指定的；cleanup 时一起删了。
- 读书精灵没点；没出现系统弹窗。
- 结束时已 `sh samples/start.sh cleanup`。
