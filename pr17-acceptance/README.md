# PR #17 验收（查询面板布局，5bd838d）
改前 = main 1eb713c；改后 = feature/panel-layout 5bd838d。窗口为 macOS 全屏（约 1512×897，前后一致；后台工具无法缩放到 1400×900）。
临时数据 /tmp/ddr-panel/；测试词 people（make-test-pdf-pr17.swift 生成 en.pdf）。
- before-*：改前；after-*：改后（a 侧栏、b 侧栏+记一笔、c 浮窗+记一笔、d 展开/收起、e 展开+记一笔、f 换词、g 空白处点击）。
- test-*.log：全量(跳过 ColumnTests) / ColumnTests / PanelLayoutTests×3；*-build.log：编译。
