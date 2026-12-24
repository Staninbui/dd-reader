# 书库首页第 1 轮（78d90cc，草稿 PR #26）

## 结论：不通过。测试目标编译失败，按要求停在第一步。

| 步骤 | 结果 |
|---|---|
| swift build | 通过 |
| LibraryIdentityTests / LibraryQueryTests / LibraryStoreTests | 不通过：编译失败，一个都没跑 |
| 全部测试、ColumnTests | 未跑（同一个测试目标编译不过） |
| DDREADER_LIBRARY_SHOTS 出图 | 未做 |
| 屏幕 a–h | 未做，测试版没有启动 |

## 报错原文（swift build --build-tests，Apple Swift 6.4，macOS 27）

整个测试目标只有这一条编译错误（日志见 r1-build-tests-error.log）：

```
Tests/DDReaderTests/LibraryTests.swift:410:21: error: 'LibraryItem' is ambiguous for type lookup in this context
  DDReader.LibraryItem                  （Sources/DDReader/LibraryModel.swift:31）
  DeveloperToolsSupport.LibraryItem     （系统框架）
```

410 行是 `var opened: LibraryItem?`。写成 `DDReader.LibraryItem?` 应该能消除歧义（没有试，本轮不改代码）。同一文件 102 行的 `LibraryItem(...)` 没有报错。

这一处之外还有没有别的测试问题，要等编译通过后才知道。
