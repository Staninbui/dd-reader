# PR #25 第 1 轮验收(提交 49c8369)

空白表:国税厅 2026bun_06_input.pdf(r1-blank-form.pdf)。填写内容全部是编造的。
测试期间分支推了新提交 45f29f2,本轮没有测。

## 结论:不通过
1. フリガナ看不全的原因:PDFKit 原样绘制时,字被自己这一格裁掉,不是被旁边格子盖住。
   格子高 9.98pt,字号 12pt,multiline=true;没有别的控件与它重叠(r1-kana-*)。
2. app 窗口里,离开格子后打的字上下颠倒(フリガナ、氏名、法人番号、住所)。r1-04、r1-05、r1-09。勾选框正常。
3. 存出的 PDF 在预览 / 系统 PDFKit 里每格两层字叠在一起。r1-11、r1-12、r1-report/saved-page1.png。
4. 打字时:フリガナ只露出上半截;已提交的那层和正在输入的叠在一起。r1-02、r1-03、r1-07。
5. Tab 顺序:フリガナ → 支払者の名称;氏名 → 法人番号(没有到住所)。
6. 单元测试 1 项失败:savingWritesACopyThatHoldsEveryValueAndLeavesTheFormAlone(.valuesLost)。
   临时加打印得知:单选钮(page 0 index 6)写 1 读回 0(r1-diag-valuesLost.log)。

通过:编译;⌘S 对应的菜单项存盘,读回的值正确,空白原表未改;关窗口前会问要不要存。

---

# 第 2 轮(提交 6a54596,macOS 27.0.1,Swift 6.4)

## 结论:不通过
界面里的问题都修好了(a–f、i 通过)。**存出的 PDF 里文字格仍然是两层字**(g、h 不通过):
r2-g3、r2-h5、r2-report/saved-page1.png、text-1.png、text-2.png。勾选框和下拉只有一层。

- 测试目标编译不过(FormFillingTests.swift:226,主线程隔离),本地加 `@MainActor` 后跑(r2-local-test-fix.diff),没有推代码。
- 修正后 477 个(不含 ColumnTests)有 3 项失败、共 5 处;ColumnTests 8 个通过。
- ways.txt:各种写单选钮的方式,存盘后读回都没有保住选中状态(示例表单);真实空白表的 lost.txt 是 lost 0。
- 文件:r2-a*…r2-i 对应验收步骤;r2-saved-1/2.pdf 是两次存盘结果。

---

# 第 3 轮(提交 8a5971e,macOS 27.0.1,Swift 6.4)

## 结论:不通过(只剩两处)
- 存出的文件重影已解决:预览里每格一层字,フリガナ完整,勾和下拉正确;重开、改、再存同样正常(r3-b*、r3-c*)。
- 不通过 1:空的下拉格在 app 里仍看不到 ▼(r3-a*);预览里看得到。
- 不通过 2:477 个测试(不含 ColumnTests)有 2 项失败:FormFillingTests.swift:372、:316(.valuesLost)。ColumnTests 8 个通过。
- 关窗口前的询问正常(r3-d)。
- 第 2 轮的 PDF 之前被 .gitignore 挡住没推上来,本次一并补上。

---

# 第 4 轮(提交 b30ae3b,macOS 27.0.1,Swift 6.4)

## 结论:不通过(单元测试 2 处失败;界面步骤通过,另有一处外观问题)
- 编译通过,没有本地修改(所以没有 r4-local-fix.diff)。
- 失败:FormFillingTests.swift:373(marked → 0)、:374,都在 savingWritesACopyThatHoldsEveryValueAndLeavesTheFormAlone。完整测试 478 个只有这一项失败;ColumnTests 8 个通过。
- 空下拉格的 ▼ 前台、后台都能看到(r4-a*、r4-b*);存盘件每格一层字,勾和下拉正确(r4-d*);重开、改、再存正常(r4-e*)。
- 外观问题:重开后被取消勾选的框,在第二次存盘件里变成细而浅的小方框(r4-e5、r4-e6);app 里正常(r4-e7)。
- 小现象:选了下拉项后,蓝色下拉控件点空白处和文字格不会收起,点另一个勾选框才收起(r4-b3、r4-b4)。

---

# 第 5 轮(提交 89fdba2,macOS 27.0.1,Swift 6.4)

## 结论:不通过
- 编译通过,没有本地修改。
- 测试:479 个(不含 ColumnTests)有 2 项失败:FormFillingTests.swift:397、:428。ColumnTests 8 个通过。
- a 通过(r5-a*):第一次存盘件勾、下拉、文字都对,每格一层字。
- b 不通过(r5-b4、r5-b5):重开后取消勾选的两个框,在第二次存盘件的预览里变成圆圈。新勾正确。
- r5-saved-2-appended.txt 是第二次存盘件末尾补写的内容:取消的两个框是 /N << /Off … >> /AS /Off。
- r5-saved-1/2.pdf、r5-report/*.pdf 都在本目录,供别的 PDF 引擎查看。

---

# 第 6 轮(提交 8335986,macOS 27.0.1,Swift 6.4)

## 结论:通过
- 编译通过,没有本地修改。
- 测试:479 个(不含 ColumnTests)全部通过,ColumnTests 8 个通过;FormFillingTests 过滤共 16 个通过(其中 FormReportTests 2 个)。
- FormReportTests 2 个通过,lost.txt:lost 0。
- a(r6-a*)、b(r6-b*)、c(r6-c*)均通过:取消勾选的框是方框,与其他空框一致,没有圆圈。
- r6-saved-1/2/3.pdf、r6-report/*.pdf 都在本目录,供别的 PDF 引擎查看。
