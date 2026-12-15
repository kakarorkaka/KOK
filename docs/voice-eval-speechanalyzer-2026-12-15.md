# SpeechAnalyzer 对照评测

> **后续**：KoK 5.10 已把 SpeechAnalyzer 接入实时听写（macOS 26+，旧系统回落 SFSpeechRecognizer）；本报告主体指标来自同一批音频的离线文件识别；实时路径中间结果另用 TTS 验证，最终质量仍待人工听写测试。

- 日期：2026-12-15
- 对比对象：当前 `SFSpeechRecognizer`（本地 / 服务端）与 macOS 26 的 [`SpeechAnalyzer`](https://developer.apple.com/documentation/speech/speechanalyzer) + [`SpeechTranscriber`](https://developer.apple.com/documentation/speech/speechtranscriber)
- 测试集：同一批 20 条录音，共 253.6 秒
- 配置：`zh-CN`、AI 整理开、按 App 调语气开、个人词典空、`DeepSeek Flash`、thinking 关
- 方法：文件识别；SpeechAnalyzer 用 `SpeechTranscriber` + `SpeechAnalyzer.analyzeSequence(from:)`，上下文词与旧 API 一样传入内置词和引擎词；没有改整理 prompt。

## 结论

**是，SpeechAnalyzer 的效果明显更好。** 之前那批结果里，旧 `SFSpeechRecognizer` 的本地识别确实是主要瓶颈之一；新 API 把 20/20 条都识别出来了，技术术语命中、CER、N05 英文和识别耗时都有明显改善。沿用上一轮“能否直接发送”的人工标准，约 **11–12/20** 基本可用，旧版是 7/20（B01 的实际用词待确认，N02 仍有漏词）。

但它不是“一键完美”：

- 专有名词/公司名仍有错，比如 `SenseVoice`、`V4.1 Flash`、`深言科技/月之暗面/硅基流动`；
- `loadUserProfile` 被拆成 `load user profile`；
- AI 整理仍会删内容，比如 N02 的“尾款”、Q01 的“这是一段小声说话的内容”。

所以下一步应该是：**接入 SpeechAnalyzer 提升识别层，同时继续补词典和保守化整理。**

## 指标对照

| 配置 | STT 成功 | 原始 CER（20 条） | 常规 15 条 raw / final CER | 术语命中 raw / final | STT 延迟 P50/P95 | LLM 延迟 P50/P95 | 输入 / 输出 tokens | 20 条成本* |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| SFSpeech 本地（当前） | 18/20 | 33.2% | 18.9% / 23.9% | 34.1% / 40.9% | 0.57 / 1.64 s | 0.38 / 0.70 s | 2,859 / 506 | $0.00073 |
| SFSpeech 服务端 | 20/20 | 16.4% | 16.9% / 24.0% | 40.9% / 47.7% | 0.56 / 1.84 s | 0.38 / 0.62 s | 3,236 / 637 | $0.00087 |
| **SpeechAnalyzer** | **20/20** | **11.6%** | **12.8% / 14.9%** | **56.8% / 75.0%** | **0.34 / 0.63 s** | 0.40 / 0.72 s | 3,258 / 638 | $0.00087 |

\* DeepSeek Flash 低谷价估算；峰值为 2 倍。Apple STT 不收费。

说明：

- 原始 CER 的“全 20 条”把空识别按错误计；旧本地有 2 条空结果，因此这个数会特别高。
- “常规 15 条”排除故意包含口水词/自我纠正的 F01–F03 和旧本地空识别的 B01、L01，只用于同口径比较。
- 整理后的 CER 仍对照“逐字参考”计算；整理本来会改语气、删口语词，所以这不是唯一的最终质量分数。

## 变好了什么

- **不再有空识别**：B01、L01 两条都识别出文字；旧本地 API 曾返回空。
- **raw 术语命中从 34.1% 提到 56.8%**，整理后从 40.9% 提到 75.0%。
- **识别错误更少**：常规 15 条 raw CER 18.9% → 12.8%；整理后 23.9% → 14.9%。
- **N05 英文明显改善**：`zh-CN` 下 raw WER 83.3% → 44.4%，整理后 55.6% → 16.7%；最终能写出 “PR / speech cleanup prompt / token accounting”。
- **识别更快**：文件模式 STT P50 0.57s → 0.34s，P95 1.64s → 0.63s；端到端 P50 0.98s → 0.74s，P95 1.98s → 1.34s。
- 一些之前无法恢复的词能恢复了：M01 的 `DeepSeek Flash / SenseVoice / Apple Speech`、N06 的 `build / DMG`、L01 的 `SFSpeechRecognizer / SenseVoice`。

## 还没解决的

| 例子 | 问题 | 归属 |
|---|---|---|
| S04 | `loadUserProfile` → “load user profile”，整理后仍是错的 | 识别 + 词典 |
| N01 | “识别服务” → “十月服务” | 识别 |
| N02 | 整理后“尾款”不见了 | 整理 |
| N03 | `SenseVoice` → “Sinsel.oice” | 识别 |
| F02 | `V4.1 Flash`、`SenseVoice` 仍乱 | 识别 + 词典 |
| M02 | “王小明”仍变成“王晓明” | 识别 + 词典 |
| M03 | 深言科技/月之暗面/硅基流动 仍错 | 识别 + 词典 |
| Q01 | 整理删掉“这是一段小声说话的内容……” | 整理 |

所以 SpeechAnalyzer 解决的是“识别层”的大头，但**剩余问题已经不是只换 STT 就能全部消失**。

## 语言与冷启动

- N05 还试了 `en-US`：SpeechAnalyzer raw 只有 “pull request” 被听成 “poll request”，WER 11.1%，整理没有修回；语言切换仍然重要。
- **冷启动成本**：第一次 zh-CN 文件识别约 4.0 秒；第一次切 en-US 的单条文件识别约 11.9 秒；模型热起来后 20 条 STT P50 只有 0.34 秒。若接入实时听写，需要：
  - 在 App 启动或语言切换时预热；
  - 预先安装/保留对应语言 asset；
  - 观察首次使用是否会让用户等太久。

## 建议

1. **把 SpeechAnalyzer 接入真实时听写**（macOS 26+），旧系统继续回落到 `SFSpeechRecognizer`；用同一套 20 条做实时 A/B。
2. **词典仍然要做**：把 `SenseVoice`、`V4.1 Flash`、`深言科技`、`月之暗面`、`硅基流动`、`王小明`、`loadUserProfile` 等加入个人词典，再测一次。
3. **整理 prompt 增强约束**：不要删除原文中的名词/术语；对 Q01 这种元叙述句也要保留。当前清理会主动删掉这类内容。
4. **语言切换/自动检测**：en-US 仍比 zh-CN 更合适；可以考虑自动检测或按 App/场景切换。
5. **继续评估 SenseVoice**：SpeechAnalyzer 已是明显提升，但公司名和技术词仍未完全解决；SenseVoice 可以作为下一项对照，但要注意云端隐私。

## 5.10 补充：保守提示词 + 预置词典

同一批 20 条音频，SpeechAnalyzer + 新保守整理提示 + 预置词典（DeepSeek Flash，thinking 关）：

- 整理后 CER：**15.4% → 8.8%**
- 术语命中：**33/44 → 41/44（75.0% → 93.2%）**
- 识别仍 20/20 成功；原始转写基本没变（词典没有明显改善这批 raw）。

修回来的典型：

- S04：`loadUserProfile` 不再被拆开；
- F02：`V4.1 Flash`、`SenseVoice` 恢复；
- N06：`build` 恢复；
- M02：`JSON` 恢复；
- M03：深言科技/月之暗面/硅基流动恢复；
- Q01：保留了“这是一段小声说话的内容”首句。

仍缺：

- N01：“识别服务”仍成了“十月服务”；
- N03：`SenseVoice` 仍识别为 `Sinsel.oice`；
- M02：“王小明”仍成了“王晓明”。

保守提示的取舍：F01 保留了“我想说的是”“然后”等少量口头语；N02 的“验收”仍被听成“延收”。这是“不猜、不删”的代价，需要继续靠词典和更好的识别解决，而不是让整理模型自由改写。

### 实时 HUD 与 fastResults

实时 HUD 需要说话过程中就出现文字。本机用同一段 12.6 秒 TTS 验证：

- 只用 `.volatileResults`：中间结果在约 12 秒后才成批出现，说话过程中看不到实时文字。
- 同时启用 `.volatileResults` + `.fastResults` 后：中间结果约 1 秒开始、约每秒更新，HUD 能实时显示。

同一批 20 条文件模式只切 fastResults 的对照：

| 模式 | raw CER | 整理后 CER | 术语命中 |
|---|---:|---:|---:|
| 精度模式（无 fastResults） | 11.6% | 8.8% | 41/44 |
| fastResults | 11.8% | 9.0% | 40/44 |

实时路径默认启用 fastResults（Apple 的 `progressiveTranscription` preset 也是 volatile+fast），接受很小的精度取舍换取实时反馈。

## 产物

- 本次 20 条 SpeechAnalyzer JSONL：`/Users/kakar/Documents/kok-eval/results/speechanalyzer-thinking-off.jsonl`
- 5.10 默认（精度模式 + 新提示 + 词典）：`/Users/kakar/Documents/kok-eval/results/speechanalyzer-5.10-default.jsonl`
- 5.10 fastResults 对照：`/Users/kakar/Documents/kok-eval/results/speechanalyzer-5.10-fast.jsonl`
- N05 en-US：`/Users/kakar/Documents/kok-eval/results/speechanalyzer-n05-en-US.jsonl`
- 三条路线逐条对照 CSV：`/Users/kakar/Documents/kok-eval/results/speechanalyzer-summary.csv`
- 旧报告：[voice-eval-report-2026-12-15.md](voice-eval-report-2026-12-15.md)
- 录音单：[voice-eval-kit.md](voice-eval-kit.md)
