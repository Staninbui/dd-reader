# PR #17 验收（查询面板布局，5bd838d）
改前 = main 1eb713c；改后 = feature/panel-layout 5bd838d。窗口为 macOS 全屏（约 1512×897，前后一致；后台工具无法缩放到 1400×900）。
临时数据 /tmp/ddr-panel/；测试词 people（make-test-pdf-pr17.swift 生成 en.pdf）。
- before-*：改前；after-*：改后（a 侧栏、b 侧栏+记一笔、c 浮窗+记一笔、d 展开/收起、e 展开+记一笔、f 换词、g 空白处点击）。
- test-*.log：全量(跳过 ColumnTests) / ColumnTests / PanelLayoutTests×3；*-build.log：编译。

## 第二轮（bb590ec，r2- 前缀）
同样的临时数据与全屏窗口；本轮 macOS 为浅色外观（上轮深色）。
- r2-build.log / r2-test-*.log：编译与测试。PanelLayoutTests 3 次均失败：`noteEditorTakesTheSidebarAndTheEntryStaysFolded()` PanelLayoutTests.swift:97:9 `Expectation failed: entry.frame.height > 300`（全量运行同样的 1 项失败，其余通过）。
- r2-a/b/b2/b3/c/d/d0/e/e2：UI 截图。b / e2 复现：新查词后第一次点「展开」，按钮变「收起」但释义不长高。

## 第三轮（6a5acd6，r3- 前缀）
同样的临时数据与全屏窗口，浅色外观。r3-build/test 日志：441 项（跳过 ColumnTests）、ColumnTests 8/8、PanelLayoutTests ×3 均 4/4 通过。
UI：a 首次展开 / b 收起 / c 新词首次展开 / d、d2 展开+笔记 / e、e2 关笔记后铺满，均通过。
