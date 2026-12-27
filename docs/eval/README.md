# KoK 双语评测集（阶段二 T9）

50 条题目 + 一个评分脚本，让 KoK 和竞品（Typeless、Wispr Flow、Bob、系统自带翻译/听写）做**同一批题**，得到可比较的分数。

- 题库：[`docs/eval/dataset/`](dataset/)
- 评分脚本：[`scripts/eval/score.py`](../../scripts/eval/score.py)（只用 Python 标准库，不联网）
- 结果：[`docs/eval/results/`](results/)（`example.jsonl` 是**虚构示例**，仅用于演示脚本）
- 听写 20 条直接复用现有材料：[`docs/voice-eval-kit.md`](../voice-eval-kit.md)、[`docs/voice-eval-prompts.csv`](../voice-eval-prompts.csv)；指标口径参考 [`docs/voice-eval-report-2026-12-15.md`](../voice-eval-report-2026-12-15.md)

## 0. 三条命令

```bash
# 1) 听写：生成 KoK 离线跑批用的 manifest（音频在 /Users/kakar/Documents/kok-eval/audio）
python3 scripts/eval/prepare.py voice-manifest --dataset docs/eval/dataset --out /tmp/voice-manifest.json

# 2) 翻译 / OCR / 追问：生成待填模板，人工在 App 里跑完往里填
python3 scripts/eval/prepare.py template --dataset docs/eval/dataset --system "KoK 5.29" --out /tmp/kok.jsonl

# 3) 评分出报告
python3 scripts/eval/score.py --dataset docs/eval/dataset --results /tmp/kok.jsonl --out /tmp/kok-report.md
```

## 1. 目录

```
docs/eval/
  README.md                  本文
  dataset/
    dictation.csv            听写 20 条（复用 voice-eval-prompts.csv，原 5 列不变 + 4 列扩展）
    translation.csv          翻译 15 条（英译中 8 + 中译英 7）
    ocr.csv                  截图/OCR 8 条（文字描述 + 期望识别结果 + 期望译文）
    followup.csv             追问 7 条
    ocr-fixtures/O01…O08.svg 按 expected_ocr 排好的练习图（需要自己截图成 PNG）
    images/                  放自制截图（可选；存在时报告「图片」列显示“已提供”）
  results/
    example.jsonl            虚构示例结果（仅演示脚本，勿引用）
    README.md
scripts/eval/
  score.py                   评分 + 出 Markdown 报告
  prepare.py                 生成待填结果模板 / KoK 听写 manifest
  make_example_results.py    生成 example.jsonl（虚构数据）
  make_ocr_fixtures.py       生成 OCR 练习图（SVG）
```

## 2. 题库结构

| 文件 | 条数 | id | 一行是什么 |
|---|---:|---|---|
| `dictation.csv` | 20 | `S01`–`S04`、`N01`–`N06`、`F01`–`F03`、`M01`–`M03`、`Q01`、`B01`、`L01`–`L02` | 一段要念的台词 + 目标 App + 逐字参考 |
| `translation.csv` | 15 | `T-E01`–`T-E08`（英译中）、`T-Z01`–`T-Z07`（中译英） | 一段原文 + 参考译文 + 必须保住的数字/专名 |
| `ocr.csv` | 8 | `O01`–`O08` | 一张图的文字描述 + 期望识别结果 + 期望译文 |
| `followup.csv` | 7 | `A01`–`A07` | 选中的原文 + 用户追问 + 期望回答要点 |

每条都有：**唯一 id、类别、输入、参考/期望要点、评分重点（`focus`）**。

### 列说明

`dictation.csv`（前 5 列与 `docs/voice-eval-prompts.csv` 逐字一致，可直接喂旧工具）

| 列 | 含义 |
|---|---|
| `id` / `category` / `target_app` / `verbatim_reference` / `focus` | 原有 5 列（`category` 是子类型：short / normal / filler / self-correction / repetition / mixed / names / numbers / quiet / noisy / long） |
| `must_keep` | 必须保住的数字/术语/专名/人名（见下方分隔符约定） |
| `polished_reference` | 仅 F01–F03 有：合理清理后的目标文本（口水词/改口题用） |
| `condition` | 录音条件（小声、噪音、长段落） |
| `notes` | 已知坑（例如 B01 的参考偏差） |

`translation.csv`：`id`、`category`（固定 `translate`）、`subtype`（PRD / 邮件 / 论文摘要 / 报错信息 / 财报 / 聊天消息 / 测试结论）、`direction`（`en2zh` / `zh2en`）、`source_text`、`reference_translation`、`must_keep`、`focus`、`notes`。

`ocr.csv`：`id`、`category`（固定 `ocr`）、`subtype`、`direction`（含 `none`＝期望不翻译）、`image_desc`、`setup_hint`、`expected_ocr`、`expected_translation`、`must_keep`、`focus`、`notes`。

`followup.csv`：`id`、`category`（固定 `followup`）、`subtype`（解释一下 / 怎么回复 / 更礼貌 / 更短 / 翻译成英文 / 总结成三点 / 这段有没有风险）、`selected_text`、`user_question`、`expected_points`（给人看的要点）、`point_keywords`（给脚本的要点关键词）、`context_keywords`、`writeback_expected`（`yes` / `no`）、`writeback_keywords`、`length_rule`、`format_rule`、`focus`、`notes`。

### 约定（改题库前先看）

- **id 全库唯一**，只用字母、数字、`-`、`_`。
- 关键词列（`must_keep` / `point_keywords` / `context_keywords` / `writeback_keywords`）：`|` 分隔条目，条目内 `/` 分隔可接受的写法。匹配时**去空白、忽略大小写、全角转半角**，是子串匹配。
  - 过短的写法（1 个字符）会被警告：子串匹配容易误命中。例如 `2` 会被 `28` 命中，所以 `T-Z07` 写成 `2 个/2 apps/2 fell back/two`。
  - 单位换算要写两种写法：`4.37/43.7`（billion ↔ 亿）。
- OCR 的 `expected_ocr` / `expected_translation` 里换行写成**字面量 `\n`**，保持 CSV 一行一条。
- 字段里有英文逗号 `,` 或引号时，用双引号把整个字段包起来。
- 题库指纹：`score.py` 会算 4 个 CSV 的 sha256 前 8 位写进报告。**只有指纹相同的两份报告才能横向比。**

### 考点覆盖

- 翻译：PRD、邮件、论文摘要、报错信息、财报、聊天消息；数字、专有名词、被动语态、长句都有。
- OCR：终端报错、系统设置界面、发票、论文 PDF、聊天记录、财报表格、低对比度小字、代码片段。
- 追问：解释一下、怎么回复、更礼貌、更短、翻译成英文、总结成三点、这段有没有风险。

## 3. 结果文件（JSONL）

一行一条 JSON。评分只看下面这些字段，其余一律忽略：

| 字段 | 必填 | 说明 |
|---|---|---|
| `id` | ✅ | 题库里的 id |
| `finalText` | ✅ | 工具最终给出的文本：听写＝落字文本；翻译＝译文；OCR＝译文；追问＝回答 |
| `ocrText` | OCR 必填 | OCR 识别出的原文。可以是空串（会警告，并只评译文） |
| `rawTranscript` | 选填 | 听写的原始转写（KoK 跑批会写；竞品看不到就省略） |
| `writebackText` | 选填 | 追问里“可以直接写回”的那段文本（工具单独给出时填） |
| `system` | 选填 | 系统名，会进报告标题 |
| `isExample` | 选填 | `true` 时报告顶部打示例警告 |
| `runMode` | 选填 | `offline-file` / `live` / `manual`，进「运行诊断」 |
| `manualLatencySeconds` | 选填 | 人工掐表的延迟（秒） |
| `humanRating` / `humanNotes` | 选填 | 人工 0–5 分与备注；单独成节，**不计入自动分** |
| `category` | 选填 | 填了就必须与题库一致（`dictation` / `translate` / `ocr` / `followup`，或听写的子类型） |

**KoK 的离线跑批输出可以直接喂进来。** 字段名以 `KoK/VoiceEvaluationRunner.swift` 的 `VoiceEvalRecord` 为准：
`id`、`file`、`targetApp`、`reference`、`rawTranscript`、`finalText`、`cleanupOutcome`、`cleanupError`、`polishLevel`、`polishRepairAttempted`、`rawGuardViolations`、`finalGuardViolations`、`modelName`、`disableThinking`、`aiEnabled`、`appToneEnabled`、`locale`、`sttBackend`、`audioDuration`、`sttLatency`、`llmLatency`、`totalLatency`、`promptChars`、`inputTokens`、`outputTokens`、`cachedInputTokens`、`reasoningTokens`、`rawChars`、`finalChars`、`createdAt`。
Swift 的 `JSONEncoder` 对 nil 的可选字段是**不写 key** 的，脚本按“缺 key ＝ 没有”处理，不会报错；`cleanupOutcome`、延迟、token 等会汇总进报告的「运行诊断」。

已用真实历史结果验证过（只读，未改动任何数据）：

- `/Users/kakar/Documents/kok-eval/results/baseline-ondevice-thinking-off.jsonl`：20/20 条直接吃下，`B01`、`L01` 的空识别被判 100% 错误，与旧报告一致。
- `/Users/kakar/Documents/kok-eval/results/speechanalyzer-5.10-default.jsonl`：术语保留 91.8%（旧报告 41/44 = 93.2%）。错误率与旧报告略有出入，因为主指标的切分口径不同（英文/数字整词算一个单位，另列了字符级 CER）。

## 4. 怎么给 KoK 跑

### 4.1 听写（20 条）：离线跑批

```bash
python3 scripts/eval/prepare.py voice-manifest --dataset docs/eval/dataset \
    --audio-dir /Users/kakar/Documents/kok-eval/audio --out /tmp/voice-manifest.json

KOK_EVAL_MANIFEST=/tmp/voice-manifest.json \
KOK_EVAL_OUTPUT=/tmp/kok-dictation.jsonl \
KOK_EVAL_LEVEL=standard \
build/ci/Build/Products/Debug/KoK.app/Contents/MacOS/KoK

python3 scripts/eval/score.py --dataset docs/eval/dataset \
    --results /tmp/kok-dictation.jsonl --out /tmp/kok-dictation.md
```

- 音频复用 `docs/voice-eval-kit.md` 那 20 条录音，现在就在 `/Users/kakar/Documents/kok-eval/audio/`（20 个 m4a 已确认存在）。
- `KOK_EVAL_LEVEL` 可选 `light` / `standard` / `formal`；`KOK_EVAL_STT` 可选 `sfspeech` / `speechanalyzer`；`KOK_EVAL_THINKING` 可选 `on` / `off`。这些都会写进 JSONL，报告的「运行诊断」会汇总。
- 跑批不启动快捷键 / HUD、不写历史、不插入文字（见 `VoiceEvaluationRunner.swift` 顶部注释）。
- **口径提醒**：这是**文件识别**，不是实时听写。实时路径（边说边识别、松手后再等一下）质量可能不同；要下“听写体验”的结论，必须再做一次实时对照（见 §5.1）。

### 4.2 翻译 / OCR / 追问：目前要人工操作

`VoiceEvaluationRunner` 只处理听写，这三类没有离线跑批入口，所以按下面的步骤在 App 里操作、把结果填进模板：

1. 生成模板：`python3 scripts/eval/prepare.py template --dataset docs/eval/dataset --system "KoK 5.29" --out /tmp/kok.jsonl`
   （每行已经带好 `sourceText` / `selectedText` / `userQuestion` / `imageDesc` / `setupHint`，方便复制；模板本身就能被评分，全空＝全 0 分。）
2. **翻译**（`T-*`）：把 `sourceText` 粘贴到任意可编辑 App → 选中 → 按 ⌘2 → 译文填 `finalText`。
3. **OCR**（`O-*`）：先按 §6 自制图片 → ⌥C 截取该图 → 识别出的原文填 `ocrText`、译文填 `finalText`。
4. **追问**（`A-*`）：粘贴 `selectedText` 并选中 → 按住 ⌘3 说出或输入 `userQuestion` → 回答填 `finalText`；如果回答里有一段可以直接写回的文本，把它单独填进 `writebackText`。
5. 每条顺手在 `notes` 里记一句（例如“需要手动复制”“回退到剪贴板”“写回按钮没出现”）。
6. 评分。

## 5. 怎么给竞品跑（真人操作步骤）

**通用规则**

- 同一批题、同一份图片、同一段台词、同一台机器、同一个房间；每条都记录**实际用的功能路径**。
- 只记录你亲眼看到的结果。**不要凭印象补分数，不要编造某个工具没有的能力。**
- 某条跑不了就在结果里**留空并在 `notes` 写原因**；不要填 0（0 表示“跑了但全错”）。
- 竞品的功能入口以你本机安装版本的官方说明为准。`docs/competitive-analysis-2026-12-27.md` 里对 Typeless / Wispr Flow Command Mode / Bob 的记录只是当时的公开信息，不是本次实测结论。
- 有条件的话每条两个人各跑一遍；至少对报告里「最差 5 条」人工复核。

### 5.1 听写（20 条）

竞品是实时听写工具，不能喂音频文件，所以：

1. 播放对应录音（或照 `verbatim_reference` 念；**念的内容必须和录音一致**，口水词 / 改口题要真的念出来）。
2. 在 `target_app` 对应的 App 里触发该工具的听写，等它落字。
3. 复制落字结果 → `finalText`；如果工具能看到“原始识别”和“整理后”两段，原始的填 `rawTranscript`。
4. `runMode` 填 `live`；`notes` 记是否需要手动复制、是否落到了光标。
5. **同一段台词给所有工具念同一遍**，包括 KoK 的实时听写——用来对齐 §4.1 离线跑批的口径。

### 5.2 翻译（15 条）

1. 把 `source_text` 粘贴到可编辑 App 并**选中**。
2. 用该工具的“翻译选中文字”功能（Bob 的划词 / 输入翻译、系统自带翻译、Typeless / Wispr Flow 的选中文本指令等；具体路径以实际为准）。
3. 译文填 `finalText`；`notes` 记是否需要手动复制、能不能替换原处。
4. 可以人工掐表填 `manualLatencySeconds`（从选中到译文出现）。

### 5.3 截图 / OCR（8 条）

1. 先按 §6 自制图片，**所有工具用同一张 PNG**。
2. 用该工具的截图 OCR / 翻译功能截这张图。
3. 识别出的原文填 `ocrText`，译文填 `finalText`。工具不显示原文时，`ocrText` 填空串并在 `notes` 说明（脚本会警告并只评译文）。
4. `direction=none` 的 `O08` 期望**不翻译**，`finalText` 填工具实际给出的内容。

### 5.4 追问（7 条）

1. 粘贴 `selected_text` 并选中。
2. 用该工具的“选中文本提问 / 指令”功能输入 `user_question`（Typeless / Wispr Flow 的 Command Mode 走语音；按实际路径操作并记在 `notes`）。
3. 回答填 `finalText`；工具给出了可直接写回的文本就填 `writebackText`。
4. `notes` 记是否真的写回了、写回到哪里、能不能撤销。

### 5.5 多份结果一起比

```bash
python3 scripts/eval/score.py --dataset docs/eval/dataset \
    --results docs/eval/results/kok-5.29.jsonl docs/eval/results/typeless.jsonl \
    --out /tmp/compare.md
```

报告会多一节「横向对比」（每个系统一行）。**只有题库指纹相同、覆盖条目相同的报告才能比。**

## 6. 自制 OCR 图片

题库里的 8 条 OCR 题只有文字描述和期望结果，没有真实图片（避免把别人的截图放进仓库）。自制步骤：

```bash
python3 scripts/eval/make_ocr_fixtures.py --dataset docs/eval/dataset \
    --out-dir docs/eval/dataset/ocr-fixtures
```

1. 用浏览器打开 `docs/eval/dataset/ocr-fixtures/O01.svg` … `O08.svg`（100% 缩放）。
2. 截整张图，存成 `docs/eval/dataset/images/O01.png`（文件名必须是 ID）。
3. 8 张都截完后，报告里「图片」列会从「需自制」变成「已提供」。
4. 不想用 SVG 也可以：按 `setup_hint` 在 TextEdit / Numbers / Xcode 里手工排版 `expected_ocr`，但**必须与 `expected_ocr` 逐字一致**，否则错误率没有意义。

注意：

- 字体取决于本机，SVG 渲染可能与预期有细微差别；截完请自己核一遍图上的字。
- 同一张 PNG 给所有被测工具用，不要给每个工具重新截。
- `O07` 是故意做难的低对比度题，用来看 OCR 下限，**不要用它下可用性结论**。

## 7. 指标：哪些能自动算

### 听写

| 指标 | 怎么算 | 为什么这么算 | 测不出什么 |
|---|---|---|---|
| 目标文本错误率（主指标） | Levenshtein(参考单位, 输出单位) ÷ 参考单位数，上限 100%；单位＝**汉字逐字 + 英文/数字整词**（`V4.1`、`12.4s`、`2026-12-27T18:04:22Z` 各算一个）；比较前去掉空白与标点、全角转半角，默认不折叠大小写 | 中文按字、英文按词是团队一直用的口径；整词当一个单位，避免一个术语错一个字就按 5–10 个字符错计 | 同义改写算不算错、语气是否合适；数字写法不同（`九点半` vs `9:30`）会算错——这是有意的，事实是否保住看 `must_keep` |
| 逐字错误率 | 同上，但参考固定用 `verbatim_reference` | 与旧报告可比 | 同上 |
| 字符级 CER | 所有字母 / 数字 / 汉字逐字符比 | 最接近旧报告的 CER | 同上 |
| 原始错误率 | `rawTranscript` 对同一参考 | 看识别层 vs 整理层各错多少 | 竞品一般没有原始转写，会显示「—」 |
| 数字 / 术语保留率 | `must_keep` 命中率（子串、去空白、忽略大小写，任一写法命中即算） | 技术词、人名、数字是听写最伤可用性的部分，旧报告也是单独看的 | 术语被换成一个**看起来对**的词；意思变了但关键词还在 |

`--score-reference target|verbatim`（默认 `target`）：有 `polished_reference` 的题（F01–F03）用“合理清理后的目标文本”评分。
**为什么**：整理本来就会去口水词，拿逐字参考给整理后的文本打分，会把“清理得好”判成错。
**测不出**：清理得对不对（该删的删了没有、不该删的删了没有）——F01–F03 建议人工看。
想和旧报告对齐就加 `--score-reference verbatim`（报告会标出哪些题有 `polished_reference`）。

### 翻译

| 指标 | 怎么算 | 为什么这么算 | 测不出什么 |
|---|---|---|---|
| 数字 / 专名保留率 | `must_keep` 命中率 | 漏数字、漏专名是翻译最容易造成事故的错 | 单位换算是否正确（`$4.37 billion` ↔ `43.7 亿美元` 两种写法都给了替代）；术语译法是否地道 |
| 长度比 | 输出内容字符数 ÷ **参考译文**内容字符数；0.6–1.6 满分，0.3 以下 / 2.5 以上 0 分 | 用参考译文做分母，避免中英长度天然差异；长度比是筛“漏译 / 瞎编”最便宜的手段 | **等长但内容错**的译文；参考译文本身只是“一种合格写法” |
| 疑似未翻译 / 疑似拒答 | 目标语言字符占比过低（en2zh 汉字 < 30%，zh2en 拉丁字母 < 50%），或命中拒答词表 → 该条直接记 0 | 这两种是“整条废掉”，不该靠加权平均蒙混过去 | 翻了一半、翻得跑题但语言对 |
| 参考重合度（不进分） | 与参考译文的字符二元组重合度 | 只是提醒“和参考差得远” | 可能只是另一种译法 |
| 数字自动核对（只提示） | 参考里出现的阿拉伯数字串在输出里找不到就标记 | 兜底：怕 `must_keep` 漏写 | 单位换算会误报，以 `must_keep` 为准 |

### 截图 / OCR

| 指标 | 怎么算 | 测不出什么 |
|---|---|---|
| OCR 错误率 | 同听写的单位切分，参考是 `expected_ocr` | 版面 / 表格是否被还原；阅读顺序错会体现在错误率上，但不会被 `must_keep` 抓到（见 `O06`） |
| OCR 保留 / 译文保留 | `must_keep` 分别在 `ocrText` 和 `finalText` 里查（这些数字 / 专名两边都要在） | 数字被识别成“看起来像”的另一个数 |
| 译文长度比 | 同翻译 | 同翻译 |
| `direction=none` | 只评 OCR，不评译文；`finalText` 与 `ocrText` 不一致会打标记 | 需人工判断“给了译文算不算错” |

### 追问

| 指标 | 怎么算 | 为什么这么算 | 测不出什么 |
|---|---|---|---|
| 上下文未跑题（二值） | 回答里出现**任意一个** `context_keywords` 就算没跑题；命中比例仍显示在表里 | 这是“粗判”。回复类答案天然不会复述原文，按比例扣分不公平 | 是否真的理解对了；命中一个词也可能只是碰巧 |
| 要点覆盖 | `point_keywords` 每个要点（`|` 分隔）命中任一写法即算，按比例进分 | 自动能查的最接近“答得对不对”的东西 | 要点说对了但措辞不同（漏判）、说错了但关键词在（误判） |
| 可写回 | 只在 `writeback_expected=yes` 的题算：`writeback_keywords` 命中率 ≥ 60% 且没有拒答词 → 记“是”；优先看 `writebackText`，没有就看 `finalText`（报告写明判定来源） | 追问的价值在于“能直接用”，所以单独看 | **语气是否得体、是否真的能写回、写回会不会覆盖选区**——必须人工 |
| 长度 / 格式约束 | `length_rule`（`max:N` / `min:N`，按内容字符数）、`format_rule`（`bullets:N` / `max_sentences:N`） | “更短”“总结成三点”这类要求可以机械检查 | 压缩后有没有丢关键信息（靠要点覆盖 + 人工） |

### 汇总

- 各类别平均分 ＝ 该类所有有条目分的算术平均；**总分 ＝ 四类平均分的算术平均**（四类都有数据才算）。
- **最差 5 条**：按条目分升序（并列按 id），跨类别取前 5，并给出主要失分项和标记。
- 条目分权重（报告「分数口径」一节也会写）：
  - 听写 ＝ 0.6 ×（1 − 目标错误率）＋ 0.4 × 数字/术语保留率（没有 `must_keep` 的条目只算错误率）
  - 翻译 ＝ 0.6 × 数字/专名保留率 ＋ 0.4 × 长度分
  - OCR ＝ 0.45 ×（1 − OCR 错误率）＋ 0.2 × OCR 保留 ＋ 0.25 × 译文保留 ＋ 0.1 × 译文长度分
  - 追问 ＝ 0.3 × 上下文未跑题 ＋ 0.4 × 要点覆盖 ＋ 0.2 × 可写回 ＋ 0.1 × 约束
  - 不适用的项不参与，权重重新归一。

## 8. 哪些必须人工看

| 看什么 | 为什么自动算不了 | 建议怎么记 |
|---|---|---|
| 听写的语气、能否“直接发出去”、口水词删得对不对 | 逐字 / 关键词都不懂语气 | `humanRating` + `humanNotes` |
| 中英混说是否需要切语言 | 脚本不知道工具的语言设置 | `notes` |
| 译文是否自然、术语是否地道、条件句有没有译反、有没有编造 | 长度比和关键词只筛明显异常 | 人工读一遍，尤其「最差 5 条」 |
| 自制图片是否与 `expected_ocr` 一致、表格 / 分栏版面、勾选框等符号 | 脚本只看文本 | 截图后自己核一遍 |
| 追问的语气、是否越界编造、是否真的可写回（写回位置、是否覆盖选区、⌘Z 能否撤销） | 「可写回」只是关键词粗判 | `humanRating` + `notes` |
| 真实插入成功率、延迟体感、隐私提示是否清楚 | 脚本完全看不到这些 | 单独的人工记录表 |

建议把人工判断写回结果文件的 `humanRating`（0–5）和 `humanNotes`：报告会单独成节，**不混进自动分**。

## 9. 这套评测测不了什么（别把高分当体验好）

- **真实插入 / 写回成功率**：文字有没有落到光标、有没有覆盖选区、剪贴板有没有被破坏、⌘Z 能不能撤销——脚本只看文本。
- **语气是否得体**、是否“像人写的”。
- **延迟体感**：离线跑批的 `sttLatency` / `llmLatency` 是文件模式耗时，不等于实时“松手到落字”；竞品要人工掐表填 `manualLatencySeconds`。
- **漏译 / 瞎编的语义判断**：长度比和关键词只能筛出明显异常；等长但内容错、同义改写、事实替换仍需人工读。
- **OCR 版面还原**（表格、分栏、勾选框）。
- **多轮 / 长上下文的稳定性、长时间使用的漂移、成本与隐私**。
- **统计显著性**：50 条（每类 7–20 条）只能看趋势，个位数波动很大，不要用一次跑分下结论。

## 10. 怎么读报告

1. **顶部**：是不是示例数据、题库指纹、覆盖了多少条、系统名、听写评分口径。
2. **汇总**：四类平均分 + 关键指标 + 总分（总分只看趋势）。
3. **最差 5 条**：优先修这些；每行都带主要失分项和标记。
4. **明细表的「标记」列**：空输出、丢数字 / 术语、长度异常、疑似未翻译 / 拒答、约束不满足。
5. **运行诊断**：`cleanupOutcome`、`sttBackend`、`modelName`、延迟 P50/P95、token——用来说明“这次跑的是什么配置”，**不是质量分**。
6. **人工评分**（如果有）与 **「这份报告测不出什么」**。
7. **横向对比**：多份结果一起跑；先确认指纹一致、覆盖一致，差异大的类别先人工复核再下结论。

## 11. 示例输出（实际跑出来的）

```bash
python3 scripts/eval/score.py --dataset docs/eval/dataset \
    --results docs/eval/results/example.jsonl --out /tmp/example-report.md
```

下面是完整输出。**`example.jsonl` 是虚构示例数据，分数只用来演示脚本能跑通**：


> ⚠️ **示例数据**：本次结果文件标记为示例/虚构数据（`isExample=true` 或 system 含“示例”）。下面的分数只用来演示脚本能跑通，**不得引用为真实评测结论，更不代表任何竞品的水平**。

- 生成时间：2026-12-28 00:38:45
- 题库：`docs/eval/dataset`（指纹 `8d7b6c85`，共 50 条：听写 20 / 翻译 15 / 截图/OCR 8 / 追问 7）
- 听写评分口径：`--score-reference target`（整理后参考优先，没有就用逐字参考）
- 大小写：不折叠（默认，代码标识符大小写算错）
- 结果文件：`docs/eval/results/example.jsonl`（系统标记：示例数据（虚构，勿引用；不是真实评测结果））

### 汇总（示例数据（虚构，勿引用；不是真实评测结果））

| 类别 | 条目 | 覆盖 | 平均分 | 关键指标 |
|---|---:|---:|---:|---|
| 听写 | 20 | 20/20 | 88.3 | 目标错误率 9.8% / 数字术语保留 90.8% |
| 翻译 | 15 | 15/15 | 84.1 | 数字专名保留 83.3% / 长度比中位 1.00 / 有标记 3 条 |
| 截图/OCR | 8 | 8/8 | 93.6 | OCR 错误率 6.5% / 译文保留 92.9% |
| 追问 | 7 | 7/7 | 95.2 | 未跑题 7/7 / 要点覆盖 95.2% / 可写回 5/5 |
| **总分** | 50 | 50/50 | 90.3 | 四类平均分的算术平均，仅用于看趋势 |

### 最差 5 条（示例数据（虚构，勿引用；不是真实评测结果））

| 排名 | id | 类别 | 分数 | 主要失分项 | 标记 |
|---:|---|---|---:|---|---|
| 1 | `B01` | 听写 | 0.0 | 目标文本错误率 | 输出为空；输出明显变短（0.00 倍），可能漏内容 |
| 2 | `T-E03` | 翻译 | 0.0 | 数字/专名保留 | 疑似未翻译（目标语言字符占比过低）；长度比 2.82 偏长，疑似扩写/瞎编 |
| 3 | `T-Z06` | 翻译 | 0.0 | 数字/专名保留 | 疑似未翻译（目标语言字符占比过低）；疑似拒答/要原文；丢失数字/专名：下周四/next Thursday、两点/2 点/2 pm/2pm/2 p.m.；长度比 0.20 偏短，疑似漏译；数字自动核对未命中（仅提示，可能是单位换算）：2 |
| 4 | `T-E08` | 翻译 | 61.4 | 数字/专名保留 | 丢失数字/专名：19.00/19、14 个工作日/14 business days/14；长度比 0.54 偏短，疑似漏译；数字自动核对未命中（仅提示，可能是单位换算）：19.00、14 |
| 5 | `O07` | 截图/OCR | 62.5 | OCR 错误率 | OCR 丢失：Command-Z/⌘Z；译文丢失：Command-Z/⌘Z |

### 听写明细（示例数据（虚构，勿引用；不是真实评测结果））

| id | 子类型 | 目标 App | 分数 | 目标错误率 | 逐字错误率 | 字符级 CER | 原始错误率 | 单位 | 数字术语保留 | 缺失 | 标记 |
|---|---|---|---:|---:|---:|---:|---:|---|---:|---|---|
| `S01` | short | 微信 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字 | 1/1 | — | — |
| `S02` | short | 邮件 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字 | — | — | — |
| `S03` | short | 备忘录 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字 | 2/2 | — | — |
| `S04` | short | Xcode | 89.4 | 17.6% | 17.6% | 6.5% | 23.5% | 字+词 | 1/1 | — | — |
| `N01` | normal | 微信 | 100.0 | 0.0% | 0.0% | 0.0% | 6.9% | 字+词 | 2/2 | — | — |
| `N02` | normal | 邮件 | 73.5 | 21.9% | 21.9% | 21.9% | 21.9% | 字 | 2/3 | 十个工作日/10个工作日 | 丢失数字/术语：十个工作日/10个工作日 |
| `N03` | normal | 备忘录 | 78.9 | 1.9% | 1.9% | 3.2% | 1.9% | 字+词 | 1/2 | SenseVoice | 丢失数字/术语：SenseVoice |
| `N04` | normal | Xcode | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字+词 | 3/3 | — | — |
| `N05` | normal | Slack | 83.3 | 5.6% | 5.6% | 1.0% | 16.7% | 词 | 2/3 | pull request | 丢失数字/术语：pull request |
| `N06` | normal | Terminal | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字+词 | 2/2 | — | — |
| `F01` | filler | 微信 | 100.0 | 0.0% | 38.3% | 0.0% | 0.0% | 字 | 2/2 | — | — |
| `F02` | self-correction | 备忘录 | 88.2 | 6.2% | 18.9% | 4.3% | 6.2% | 字+词 | 4/5 | SenseVoice | 丢失数字/术语：SenseVoice |
| `F03` | repetition | 微信 | 98.1 | 3.1% | 13.9% | 3.1% | 3.1% | 字 | 1/1 | — | — |
| `M01` | mixed | 邮件 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字+词 | 4/4 | — | — |
| `M02` | names | 微信 | 90.5 | 2.6% | 2.6% | 1.8% | 2.6% | 字+词 | 4/5 | 王小明 | 丢失数字/术语：王小明 |
| `M03` | numbers | 备忘录 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字+词 | 5/5 | — | — |
| `Q01` | quiet | 备忘录 | 66.7 | 33.3% | 33.3% | 33.3% | 33.3% | 字 | — | — | — |
| `B01` | noisy | 微信 | 0.0 | 100.0% | 100.0% | 100.0% | 100.0% | 字 | — | — | 输出为空；输出明显变短（0.00 倍），可能漏内容 |
| `L01` | long | 备忘录 | 97.4 | 4.3% | 4.3% | 1.8% | 2.9% | 字+词 | 5/5 | — | — |
| `L02` | long | 邮件 | 100.0 | 0.0% | 0.0% | 0.0% | 0.0% | 字 | 5/5 | — | — |

### 翻译明细（示例数据（虚构，勿引用；不是真实评测结果））

| id | 场景 | 方向 | 分数 | 数字专名保留 | 缺失 | 长度比 | 长度分 | 参考重合 | 标记 |
|---|---|---|---:|---:|---|---:|---:|---:|---|
| `T-E01` | PRD | en2zh | 100.0 | 2/2 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E02` | 邮件 | en2zh | 100.0 | 3/3 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E03` | 论文摘要 | en2zh | 0.0 | 2/2 | — | 2.82 | 0.0% | 10.5% | 疑似未翻译（目标语言字符占比过低）；长度比 2.82 偏长，疑似扩写/瞎编 |
| `T-E04` | 报错信息 | en2zh | 100.0 | 5/5 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E05` | 财报 | en2zh | 100.0 | 5/5 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E06` | 聊天消息 | en2zh | 100.0 | 1/1 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E07` | PRD | en2zh | 100.0 | 2/2 | — | 1.00 | 100.0% | 100.0% | — |
| `T-E08` | 邮件 | en2zh | 61.4 | 2/4 | 19.00/19、14 个工作日/14 business days/14 | 0.54 | 78.6% | 54.7% | 丢失数字/专名：19.00/19、14 个工作日/14 business days/14；长度比 0.54 偏短，疑似漏译；数字自动核对未命中（仅提示，可能是单位换算）：19.00、14 |
| `T-Z01` | PRD | zh2en | 100.0 | 1/1 | — | 1.00 | 100.0% | 100.0% | — |
| `T-Z02` | 邮件 | zh2en | 100.0 | 3/3 | — | 1.00 | 100.0% | 100.0% | — |
| `T-Z03` | 论文摘要 | zh2en | 100.0 | 2/2 | — | 1.00 | 100.0% | 100.0% | — |
| `T-Z04` | 报错信息 | zh2en | 100.0 | 5/5 | — | 1.00 | 100.0% | 100.0% | — |
| `T-Z05` | 财报 | zh2en | 100.0 | 5/5 | — | 1.00 | 100.0% | 100.0% | — |
| `T-Z06` | 聊天消息 | zh2en | 0.0 | 0/2 | 下周四/next Thursday、两点/2 点/2 pm/2pm/2 p.m. | 0.20 | 0.0% | 0.0% | 疑似未翻译（目标语言字符占比过低）；疑似拒答/要原文；丢失数字/专名：下周四/next Thursday、两点/2 点/2 pm/2pm/2 p.m.；长度比 0.20 偏短，疑似漏译；数字自动核对未命中（仅提示，可能是单位换算）：2 |
| `T-Z07` | 测试结论 | zh2en | 100.0 | 3/3 | — | 1.00 | 100.0% | 100.0% | — |

### 截图/OCR 明细（示例数据（虚构，勿引用；不是真实评测结果））

| id | 场景 | 方向 | 分数 | OCR 错误率 | OCR 保留 | 译文保留 | 译文长度比 | 图片 | 标记 |
|---|---|---|---:|---:|---:|---:|---:|---|---|
| `O01` | 终端报错 | en2zh | 100.0 | 0.0% | 4/4 | 4/4 | 1.00 | 需自制 | — |
| `O02` | 系统设置界面 | en2zh | 97.6 | 5.3% | 3/3 | 3/3 | 1.00 | 需自制 | — |
| `O03` | 发票 | en2zh | 93.0 | 4.5% | 3/4 | 4/4 | 1.00 | 需自制 | OCR 丢失：1,280.00/1280.00/1,280 |
| `O04` | 论文 PDF | en2zh | 100.0 | 0.0% | 3/3 | 3/3 | 1.00 | 需自制 | — |
| `O05` | 聊天记录 | zh2en | 100.0 | 0.0% | 6/6 | 6/6 | 1.00 | 需自制 | — |
| `O06` | 财报表格 | en2zh | 95.9 | 9.1% | 8/8 | 8/8 | 1.00 | 需自制 | — |
| `O07` | 低对比度小字 | en2zh | 62.5 | 33.3% | 1/2 | 1/2 | 0.62 | 需自制 | OCR 丢失：Command-Z/⌘Z；译文丢失：Command-Z/⌘Z |
| `O08` | 代码片段 | none | 100.0 | 0.0% | 4/4 | — | — | 需自制 | — |

### 追问明细（示例数据（虚构，勿引用；不是真实评测结果））

| id | 场景 | 分数 | 上下文命中 | 要点覆盖 | 可写回 | 判定来源 | 约束 | 标记 |
|---|---|---:|---:|---:|---|---|---:|---|
| `A01` | 解释一下 | 100.0 | 3/3 | 4/4 | — | — | — | — |
| `A02` | 怎么回复 | 100.0 | 1/3 | 4/4 | 是 | writebackText | — | — |
| `A03` | 更礼貌 | 100.0 | 3/3 | 4/4 | 是 | finalText | — | — |
| `A04` | 更短 | 90.0 | 5/5 | 4/4 | 是 | finalText | 0.0% | 未满足约束：内容字符数 82 ≤ 80；未满足约束：句数 4 ≤ 2 |
| `A05` | 翻译成英文 | 100.0 | 4/4 | 5/5 | 是 | finalText | — | — |
| `A06` | 总结成三点 | 76.7 | 5/5 | 4/6 | 是 | finalText | 0.0% | 未满足约束：条目数 2 ≥ 3；缺少要点：SFSpeechRecognizer、专有名词/专名/人名/proper nouns |
| `A07` | 这段有没有风险 | 100.0 | 2/4 | 5/5 | — | — | — | — |

### 运行诊断（示例数据（虚构，勿引用；不是真实评测结果），来自结果文件，不计入质量分）

- `cleanupOutcome`：success×19、sttEmpty×1
- `sttBackend`：sfspeech×20
- `modelName`：example-model×20
- `polishLevel`：standard×20
- `locale`：zh-CN×20
- `runMode`：manual×30、offline-file×20
- `aiEnabled`：true×20
- `appToneEnabled`：true×20
- `disableThinking`：true×20
- `sttLatency`（秒）：P50 0.50 / P95 0.70 / 最大 0.70（20 条）
- `llmLatency`（秒）：P50 0.56 / P95 0.84 / 最大 0.84（20 条）
- `totalLatency`（秒）：P50 1.08 / P95 1.47 / 最大 1.49（20 条）
- `manualLatencySeconds`（秒）：P50 1.80 / P95 2.40 / 最大 2.40（2 条）
- token 合计：inputTokens 9430 / outputTokens 2890 / reasoningTokens 0 / cachedInputTokens 0

### 人工评分（示例数据（虚构，勿引用；不是真实评测结果），不计入自动分）

平均人工分：4.50（2 条）

- `A02`：4.0　备注：语气得体，可直接发送；人工确认过没写死时间
- `A07`：5.0　备注：两处风险都点到了，没有编造第三处

### 分数口径（自动部分）

| 类别 | 条目分 = 100 × 加权平均 | 备注 |
|---|---|---|
| 听写 | 0.6 ×（1 − 目标文本错误率）+ 0.4 × 数字/术语保留率 | 没有 must_keep 的条目只算错误率 |
| 翻译 | 0.6 × 数字/专名保留率 + 0.4 × 长度分 | 疑似未翻译或拒答直接记 0 |
| 截图/OCR | 0.45 ×（1 − OCR 错误率）+ 0.2 × OCR 保留 + 0.25 × 译文保留 + 0.1 × 译文长度分 | ocrText 为空或 direction=none 时只算适用项并重新归一 |
| 追问 | 0.3 × 上下文未跑题 + 0.4 × 要点覆盖 + 0.2 × 可写回 + 0.1 × 长度/格式约束 | 不适用的项不参与并重新归一 |

- 错误率 = Levenshtein 距离 ÷ 参考长度，上限 100%（空输出按全错）；主指标切分为「汉字逐字 + 英文/数字整词」，字符级 CER 另列。
- 长度比 = 输出内容字符数 ÷ 参考译文内容字符数；0.6–1.6 之间满分，0.3 以下或 2.5 以上记 0。
- must_keep / 关键词是子串匹配（忽略空白与大小写），命中任一替代写法即算保住。

### 这份报告测不出什么

- **真实插入/写回成功率**：脚本只看文本，不看文字有没有落到光标、有没有覆盖选区、⌘Z 能不能撤销。
- **语气是否得体**：邮件/聊天/代码场景的语气只能人工看；追问的“可写回”只做了关键词粗判。
- **延迟体感**：离线跑批的 `sttLatency`/`llmLatency` 是文件模式耗时，不等于实时听写的松手到落字；竞品要人工掐表填 `manualLatencySeconds`。
- **漏译/瞎编的语义判断**：长度比和关键词只能筛出明显异常，同义改写、事实替换仍需人工读。
- **OCR 版面**：脚本按纯文本顺序比对，不评价表格/分栏是否被还原成正确版面。
完整口径见 `docs/eval/README.md`。

## 12. 常见报错

| 报错 | 原因 | 怎么办 |
|---|---|---|
| `缺少必填字段 finalText` | 那一行还没填结果 | 补上；或加 `--skip-bad` 跳过坏行继续评分 |
| `id 'XXX' 不在题库里` | id 拼错，或题库换过 | 对照 `docs/eval/dataset` |
| `id 'XXX' 重复` | 同一个 id 写了两行 | 删掉重复行 |
| `不是合法 JSON` | 行尾多了逗号、用了单引号、或文件不是 UTF-8 | 用 `python3 -m json.tool` 单行检查 |
| `字段 ocrText 应为字符串，实际是 int` | 填了数字 / 对象 | 改成字符串 |
| `题库错误：… 列数比表头多 / 少` | CSV 逗号没对齐 | 字段里有英文逗号时用双引号包起来 |
| `题库错误：… 缺少必填列` | 表头被改坏 | 按 §2 的列名恢复 |
| `没有任何可评分的条目`（退出码 4） | 结果文件是空的，或 id 全不匹配 | 检查文件 |

退出码：`0` 报告已生成（可能有警告）；`2` 题库有问题；`3` 结果文件有问题（默认中止并列出**全部**问题，加 `--skip-bad` 改成跳过坏行）；`4` 没有可评分的条目。

其它选项：`--score-reference target|verbatim`、`--fold-case`（比较时折叠英文大小写；默认不折叠，代码标识符大小写算错）、`--system`（覆盖单份结果的系统名）、`--out -`（写到标准输出）。

## 13. 怎么加题、改题

- 直接改 CSV：保持列名不变、id 唯一、字段里的英文逗号加引号、OCR 换行写字面量 `\n`。
- 改完重新跑一次 `score.py`：报告里的**题库指纹会变**，旧报告就不能和新报告直接比了。
- 加题后可以先跑 `python3 scripts/eval/score.py --dataset docs/eval/dataset --results docs/eval/results/example.jsonl --out /tmp/x.md` 确认题库仍能被解析（新题会显示为“未覆盖”）。
- 想让示例数据也覆盖新题：改 `scripts/eval/make_example_results.py` 里的 `*_OVERRIDE` 字典后重新生成。

## 14. 已知取舍

- 听写 20 条**完全复用**旧题：id、`category`、`target_app`、`verbatim_reference`、`focus` 与 `docs/voice-eval-prompts.csv` 逐字一致，只多了 `must_keep` / `polished_reference` / `condition` / `notes` 四列。
- F01–F03 的 `polished_reference` 是按“合理清理”写的目标文本，属于**人工判断**，团队可以改（改完指纹会变）。
- 追问的「上下文」做成二值而不是比例，是为了不惩罚“不复述原文”的回复类答案；命中比例仍在表里。
- 「可写回」是关键词粗判，**不是写回成功率的替代**。
- 权重（0.6 / 0.4 等）是先验设定，不是标定结果；要调就改 `score.py` 里 `s.add(...)` 的权重，并同步改报告口径表与本文。
- 数字写法差异（`九点半` vs `9:30`）会同时体现在错误率和 `must_keep` 上：前者看文本一致性，后者看事实是否保住。
