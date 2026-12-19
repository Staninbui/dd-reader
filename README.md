# PR #14 acceptance (feature/anki-export @ c71e898)
Build OK. Tests: 410 run, 1 failed (VocabularyContextTests.closingQuoteStaysAndLinesJoin: "through-\nput" came out as "through- put"); ColumnTests 8/8 pass.
Anki is not installed, so import steps (5, 6-import) were not run.
No screenshot of vocabulary.json itself (Terminal cannot be typed into); the file is 07-vocabulary.json.

## Round 2 (5ffcfc3)
Build OK; 411 tests + ColumnTests 8 all pass. Hyphen fix works (sentence "repre- sentation" -> "representation").
Export alert has no "用 Anki 导入" button: code looks for bundle id net.ankiweb.dtop, installed Anki 26.11 is net.ankiweb.anki.
Anki steps (profile, import, card check, 2nd import) NOT done: Anki launched but showed no window (a macOS pop-up was waiting, not answered).

## Round 3 (b3516b2) — see round3/
Build OK. Export alert now has "用 Anki 导入" (opens Anki import window, note type 问答题, deck DD Reader 验收测试).
Test profile ddr-pr14-test; 8 cards imported, tags DD-Reader + DD-Reader::BERT; after a new word: 9 cards total (1 added, 2 "updated", 6 unchanged).
