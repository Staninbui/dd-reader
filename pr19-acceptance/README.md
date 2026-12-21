# PR #19 验收（页面便签和文本框，7a10000）r1-
- r1-build.log / r1-test-*.log：编译与测试。PageItemTests 9 项中 1 项失败（PageItemTests.swift:203），3 次一致。
- r1-a…j：界面截图（a 便签；b 文本框；c 点便签编辑；d 拖动与撤销；e 右键菜单、蓝色、删除与撤销；f ⌥⌘N/⌥⌘T；g 空文本框消失；h 重启后仍在；i 导出；j 补验 PR #18）。
- r1-i3：预览打开导出副本，含中文的文本框显示乱码；r1-i4：PDFKit 读出的注解内容（内容本身正确）。
- r1-sha-*.txt：原 PDF 导出前后 shasum 一致。

## 第二轮（a8f4987，r2-）
- 编译通过；457 项与 ColumnTests 8 项通过；PageItemTests ×3 均 9/9。
- ⌥⌘N、文本框高度随内容变化通过。
- 导出：含中文的文本框仍乱码（r2-10 预览，r2-11 PDFKit 渲染，r2-12 外观流）。r2-13 为独立 PingFang 绘制对照，显示正常。

## 第三轮（3e234dd，r3-）
- 编译通过；458 项与 ColumnTests 8 项通过；PageItemTests ×3 均 10/10。
- 导出副本三个文本框（中英混排、长中文、纯英文）在预览与 PDFKit 渲染中均正确（r3-03、r3-04）；外观流资源不含字体（r3-05）。
