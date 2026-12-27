# 评测结果放这里

- **`example.jsonl` 是虚构的示例数据，不是任何真实评测的结果。**
  它由 `scripts/eval/make_example_results.py` 生成，只用来演示 `scripts/eval/score.py` 能跑通、报告长什么样。
  每条记录都带 `"isExample": true` 和带「示例」字样的 `system` 字段，`score.py` 会在报告顶部打醒目警告。
  **不要引用这份文件里的任何分数，也不要把它当成 KoK 或任何竞品的水平。**
- 真实结果请用新文件名放进来，例如：

  ```
  docs/eval/results/kok-5.29-2026-12-28.jsonl
  docs/eval/results/typeless-2026-12-28.jsonl
  ```

  文件名建议 `<系统>-<日期>.jsonl`；系统名同时写进每条记录的 `system` 字段（报告标题会用它）。
- 结果文件的字段说明见 [`../README.md`](../README.md) 的「结果文件（JSONL）」一节。
- 生成待填模板：`python3 scripts/eval/prepare.py template --dataset docs/eval/dataset --system "KoK 5.29" --out docs/eval/results/kok-5.29-2026-12-28.jsonl`
