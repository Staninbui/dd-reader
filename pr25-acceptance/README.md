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
