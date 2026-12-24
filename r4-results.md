# 书库首页 第 4 轮验收（feature/library-home @ 20e6896）

**结论：通过。** 上一轮缺字、缺作者的 4 份全部正确，其余没有变坏。

只测试，没改代码、没合并；没动已安装的 1.0.1 和它的数据。

## 一、编译和测试：全部通过

swift build 通过；LibraryIdentityTests 11/11；LibraryQueryTests 8/8；LibraryStoreTests 13/13；全部测试 519 项 / 51 组通过；ColumnTests 8/8。没有报错。

## 二、屏幕

### a 逐份对照第一页（对照图沿用 `r3-first-pages.jpg`，样例文件没换）

| 文件 | 标题 | 作者 | 年份 |
|---|---|---|---|
| chi22-0417.pdf | ✅ Why Readers Reread: Backtracking in Technical PDFs | ✅ Nora Solberg, Kei Yamane | 2022 |
| 2503.01234v2.pdf | ✅ Sparse Routing for Long-Context Reading Models | ✅ Mika Okada, Per Lindqvist, Asha Rao | 2025 |
| vldb21-122.pdf | ✅ Query Planning Under Skewed Workloads | ✅ Tolu Adebayo, Eva Novák | 2021 |
| download (7).pdf | ✅ Memory Bandwidth Ceilings in Column Stores | ✅ Eva Novák, Ravi Iyer | 2023 |
| p1187-weiss.pdf | ✅ A Field Guide to Cache-Friendly Hash Joins | ✅ Jonas Weiss, Tolu Adebayo, Lin Chen | 2019 |
| S1000-9825-24.pdf | ✅ 多模态检索中的弱对齐问题 | ✅ 沈知远, 陈立, 周念安 | 2024 |
| main-final(3).pdf | ✅ How Children Learn to Skim: An Eye-Tracking Study | ✅ Haruno Seki, Luc Petit | 2021 |
| Designing Quiet Software.pdf | ✅ | ✅ Mara Ellison | 2019 |
| The Lantern Compiler Book.pdf | ✅ | ✅ Tess Brightwater | 2018 |
| 海岸线上的数学.pdf | ✅ | ✅ 林若川 | 2020 |
| b7781.pdf | ✅ 小城植物图鉴 | ✅ 周念安 | 无 |
| lec04.pdf | ✅ 分布式系统 | — | 无 |
| sample-form.pdf | ✅ 書類提出票（見本） | — | 无 |

列表和封面里放不下的长标题、作者会用「…」截断显示，保存的数据是完整的（读测试版的 library.json 核对过）。
书籍的年份第一页上没印，这里只记录显示值。
数据库/3583780.pdf 和 download (7).pdf 内容完全相同，只收一份；broken.pdf 提示打不开。

### b 搜索：全部找得到

`Why Readers Reread` 1 条；`Okada` 1 条；`Novák` 2 条。

### c 截图

`r4-c-papers-list.jpg`；`r4-c-all-covers-1~3.jpg`（14 个一屏放不下，分三张）。

没有剩下的错误，所以没有生成 r4-pdfkit.txt。

## 操作说明

- 一次加 10 份：先把「数据库」暂时挪出样例目录，面板里用菜单「编辑 > 全选」后添加，再挪回来单独添加。这一轮全程后台操作，没有接管屏幕。
- 读书精灵没点；没出现系统弹窗。
- 结束时已 `sh samples/start.sh cleanup`。
