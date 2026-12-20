# PR #16 acceptance (feature/cjk-word-click @ 33aaefd)
Scratch build, own bundle id, temp data in /tmp/ddr-lang. Nothing merged, no source changed.
Tests: build OK; 434 non-Column tests: run1 3 issues (wordWrappedAtLineEndJoinsBothHalves), run2/run3 1 issue each (wordsMapBackAcrossLineBreaks); CJKWordTests alone 9/9 pass; ColumnTests 8/8. Flaky: see 09*.log.
UI notes: lookup is triggered by double-click (or press-hold); a plain click does nothing. Screenshots are numbered; names say what they show.
Not verifiable with the tooling: press-and-hold-then-slide (13 is a plain PDFKit drag; 14 is 同栏 mode drag), ⌥ hover.

## Round 2 (862d438, files prefixed r2-)
Build OK; 436 non-Column tests passed x3; ColumnTests 8/8; CJKWordTests 11/11.
UI: hint for punctuation/blank OK; wrapped word OK; mixed ja/zh: segmentation now right (机制/模型) but voice/dictionary/translation bar still Japanese (07, 08).

## Round 3 (35189bd, r3-)
Build OK; 437 non-Column pass; CJKWordTests 12/12; ColumnTests 1 crash (NSRangeException in DCSGetTermRangeInStringWithOptions via LocalDictionary.lookup) + 3 passes.
UI: mixed-doc zh words now putonghua + zhs bar; 模型 still shows Japanese dictionary entry (02).

## Round 4 (4dae2df, r4-)
Build OK; 437 non-Column pass; CJKWordTests 12/12; ColumnTests 5/5 runs all 8/8, no crash.
