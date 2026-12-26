# 真论文验收

`swift test` 平时跳过这一组。要跑，先把三份 PDF 放进一个文件夹（不要放进仓库），文件名照下表：

| 文件名 | 来源 | 许可 |
|---|---|---|
| `pointer-generator.pdf` | See, Liu, Manning, *Get To The Point* (ACL 2017), https://aclanthology.org/P17-1099.pdf | CC BY 4.0 |
| `gw150914.pdf` | Abbott et al., *Observation of Gravitational Waves from a Binary Black Hole Merger* (PRL 116, 061102), https://arxiv.org/pdf/1602.03837 | CC BY 3.0 |
| `thinkstats2.pdf` | Allen B. Downey, *Think Stats*, 2nd ed., version 2.2.1, https://greenteapress.com/thinkstats2/thinkstats2.pdf | CC BY-NC-SA 4.0 |

```sh
python3 Scripts/build-dictionary.py            # 没有离线词典时先跑一次
export DDREADER_REAL_PAPERS=/path/to/pdfs
swift test --filter thirtyPlaces               # 30 处选词，写出 places.md
DDREADER_REAL_MODEL=gemma4 swift test --filter realAnswers   # 只问本机 Ollama，写出 answers.md
```

`cases.json` 里是 30 处标注和 19 道题，答案是照着页面看的，不是从文字层抄的。结果写到 `DDREADER_REAL_OUT`，没设就写在 PDF 旁边。
