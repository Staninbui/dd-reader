DD Reader 1.0：读英文 PDF 的阅读器，双击查词、拖选看翻译、随手记笔记，再导出到 Obsidian 和 Anki。现在 Mac、Windows、Linux 都有安装包。

## 下载

| 系统 | 文件 |
| --- | --- |
| macOS 15 或更新（Apple 芯片和 Intel） | `DD-Reader-1.0.0-mac.dmg` |
| Windows 10 / 11（64 位） | `DD-Reader-1.0.0-win-x64-setup.exe`（安装程序，不需要管理员权限）或 `DD-Reader-1.0.0-win-x64.zip`（免安装） |
| Linux（x86_64） | `DD-Reader-1.0.0-linux-x86_64.AppImage`，或 Debian/Ubuntu 用 `DD-Reader-1.0.0-linux-amd64.deb` |

安装包没有付费签名：Mac 第一次打开要在「系统设置 › 隐私与安全性」里点「仍要打开」；Windows 如果提示「Windows 已保护你的电脑」，点「更多信息 › 仍要运行」。详细步骤见 [README](https://github.com/Staninbui/dd-reader#安装mac) 和 [Windows/Linux 说明](https://github.com/Staninbui/dd-reader/tree/main/desktop#下载和安装)。

## 主要功能

- **查词**：双击单词看释义和读音；Windows/Linux 版带离线英汉词典（常用度、考试标签、词形），按住 Ctrl 指向单词也能查；Mac 版用系统词典，按住 ⌥ 悬停查词。
- **读句子**：拖选一句话，看整句翻译和句子里的难词（Mac 用设备端翻译；Windows/Linux 接本机或云端 AI）。
- **AI 讲解（可选）**：本机模型（Ollama、LM Studio）免费不出本机，或用你自己的云端 API key。
- **标记和笔记**：五色高亮、下划线、删除线、写想法；笔记侧栏按阅读顺序列出，点一下回到原文。
- **导出**：Obsidian（再次导出只更新自己那一段）、Markdown、带批注的 PDF 副本（原文件不改）、Anki 生词卡（同一个词再导入不重复）。两个版本导出的格式一样。
- **新手友好**：第一次打开有快速上手，附带示例文档（简单小故事 + 两栏论文页）。

## 已知限制

- 只支持带文字层的 PDF，扫描件不能查词。
- Windows/Linux 版的整句翻译需要先接一个 AI 服务；不接时显示句子里的难词。
- 没有自动更新，新版本请回到这里下载。

校验和见 `SHA256SUMS.txt`。
