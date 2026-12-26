# 测速（给 Mac 上的会话，不合并）

分支 `feature/speed-trial`：main 1.8.0（8c7d69e）加上改过的 `Scripts/speed/`。先读 `Scripts/speed/speed.py` 开头的说明。

## 规矩

- 在 `/private/tmp` 下的临时 worktree 里做，脚本的产物都在 `/private/tmp/ddreader-speed`。不动已安装的 DD Reader、它的数据、设置和钥匙串，不改系统设置，不用 `sudo`，不合并，不打安装包。
- 系统问屏幕录制之类的权限，一律拒绝并写下来。
- 测的时候别同时编译或跑别的重活。
- 截图、PDF 和报告不推到 GitHub。`Scripts/speed/` 里的错可以直接修，小步提交并推到 `feature/speed-trial`。不要改 `Sources/`。

## 第 2 轮：1.7.0 和 1.8.0 比

1. 两个版本都要重新编译，测量代码改过：
   `python3 Scripts/speed/speed.py build base 4fbe5e1`
   `python3 Scripts/speed/speed.py build fixed 8c7d69e`
2. `python3 Scripts/speed/speed.py samples`。没有目录的两本自制书会自动重画；`form-40.pdf` 没有 `/AcroForm` 时也要重画，没重画就删掉它再跑一次。确认：`book-300.pdf` 有 370 条目录，`book-1500.pdf` 有 1850 条，`form-40.pdf` 有 800 个框。
3. 试跑：`python3 Scripts/speed/speed.py run base fixed --quick`，再 `report base fixed`。检查：
   - 没有以 `!` 开头的行，`wait`、`first`、`done` 都有数字，查词的词是对的。
   - 用 `form-40.pdf` 时应用真的把它当表单（`part:2 form fields` 明显大于别的文件，或者看窗口里有没有存储表单的入口）。
   - `results.jsonl` 里 `word book, later` 这一行，`fixed` 的 `written` 是 `true`。
   不对就先修脚本。
4. 正式测。**屏幕锁着或关着时窗口画不出来，数字没有意义**：先确认没有锁屏、键盘鼠标空闲满 3 分钟再开始；锁着就每分钟看一次，最多等 3 小时，还锁着就停下写明。别替用户解锁。
   `python3 Scripts/speed/speed.py run base fixed --rounds 5 --only paper-12.pdf --only pro-git.pdf --only book-1500.pdf --only scan-250.pdf --only form-40.pdf`
   估计四五十分钟，窗口会自己弹到前面。然后 `report base fixed`。
5. `profile fixed --only book-1500.pdf --only scan-250.pdf --only form-40.pdf`，再 `profile base --only form-40.pdf`。在每份 `sample-*.txt` 里找主线程上最重的几条，写出 DDReader 自己的函数名和占的份额。
6. 把 `report.md` 整份打印出来，再写：
   - 两个版本的打开（`wait`）、查词（3000 个词时的 `wait` 和 `done`）、翻页、长目录、表单，各一行结论。1.8.0 比 1.7.0 慢 10% 且多出 5 毫秒以上的，全部列出来。
   - 改了脚本的哪里、机器和电源状态、哪些数字不可信、中途有没有人碰过电脑、没做到什么。
7. 先留着 `/private/tmp/ddreader-speed`，可能还要再比一次。
