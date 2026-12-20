# PR #16 acceptance (feature/cjk-word-click @ 33aaefd)
Scratch build, own bundle id, temp data in /tmp/ddr-lang. Nothing merged, no source changed.
Tests: build OK; 434 non-Column tests: run1 3 issues (wordWrappedAtLineEndJoinsBothHalves), run2/run3 1 issue each (wordsMapBackAcrossLineBreaks); CJKWordTests alone 9/9 pass; ColumnTests 8/8. Flaky: see 09*.log.
UI notes: lookup is triggered by double-click (or press-hold); a plain click does nothing. Screenshots are numbered; names say what they show.
Not verifiable with the tooling: press-and-hold-then-slide (13 is a plain PDFKit drag; 14 is 同栏 mode drag), ⌥ hover.
