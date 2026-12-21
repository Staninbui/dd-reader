# PR #18 验收（PDF 批注，85ea675）r1-
- r1-build.log / r1-test-*.log：编译与测试（PDFMarkupTests 7 项中 2 项失败，共 4 处断言，3 次一致）。
- r1-a…h：界面截图。a 绿色高亮；b 下划线/删除线与 ⇧⌘H；c 右键「改为」/蓝色/⌘Z；d 高亮按钮右键 7 个样式；e 浅色/深色（应用级外观，重启后标记仍在）；f 导出与预览；g 覆盖原文件被拒；h 笔记框空白处点击。
- r1-sha-*.txt：原 PDF 导出前后、覆盖尝试后的 shasum，均为 f617c525…。
- r1-exported-book-annotated.pdf 为导出的副本，r1-book-original.pdf 为原测试 PDF。

## 第二轮（3184e62，r2-）仅编译与测试
构建通过；448 项（跳过 ColumnTests）全部通过；ColumnTests 8/8；PDFMarkupTests ×3 均 7/7 通过。
