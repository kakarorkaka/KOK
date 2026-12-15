# 语音输入评测报告

> **后续补充（同日）**：同一批 20 条用 macOS 26 的 `SpeechAnalyzer` 重跑后明显更好：识别成功 **20/20**，原始 CER **11.6%**，术语命中 **56.8% → 75.0%**。详情见 [SpeechAnalyzer 对照评测](voice-eval-speechanalyzer-2026-12-15.md)。5.10 起实时听写已接入 SpeechAnalyzer（macOS 26+），旧系统回落 SFSpeechRecognizer。

- 日期：2026-12-15 21:38–21:45（北京时间）
- App：KoK 5.9（本地构建）
- 测试集：20 条独立录音，共 253.6 秒（4.23 分钟），由用户用 Voice Memos 按 `docs/voice-eval-kit.md` 录制
- 当前配置：`zh-CN`、AI 整理开、按目标 App 调语气开、个人词典空、语音整理模型 **DeepSeek Flash**、thinking 默认关

## 结论摘要

1. **普通口语/邮件/笔记基本可用；技术词、英文、代码标识符、人名不可靠。**
   按“可以直接发送”的标准，当前默认路径约 **7/20** 条基本可用，13/20 需要修改或重录；其中本地 on-device 文件识别有 **2/20** 返回空。
2. **AI 整理主要价值在去口水词、补标点、邮件/聊天语气和格式，不是可靠的技术词纠错。**
   它能修回一部分 ASR 错误（如“除臭处理”→“错误处理”），但也会丢词、改意，英文场景甚至会产生不对应原文的内容。
3. **English 必须切 `en-US`。**
   同一段 N05，`zh-CN` 原始 WER 83.3%，`en-US` 原始 WER 11.1%。这是目前性价比最高的修复之一。
4. **打开 thinking 有帮助但不够稳，而且明显更贵/更慢。**
   术语命中率从 40.9% 提到 56.8%，但输出 token 从 506 增到 6,031（其中 5,520 为 reasoning token），20 条成本约 5.6 倍，LLM 延迟约 4 倍；仍有丢内容和改意。当前默认关闭是合理的，可按场景开启。
5. **服务端 STT 比本地 on-device 更稳。**
   服务端补回了 2 条空识别；全 20 条原始 CER 从 33.2% 降到 16.4%。代价是音频会交给 Apple 服务器，和当前“识别在本机完成”的隐私说明冲突，需要做成明确的选择。
6. **成本不是瓶颈。** 当前 20 条 4.23 分钟的整理成本约 **$0.00073**（低谷价），每条约 **$0.000037**；按 10 分钟/天估算，每月约 **$0.05**。

## 方法

- 使用和实时听写同一套配置：`SFSpeechRecognizer`、`addsPunctuation`、`taskHint = .dictation`、内置技术词 + 引擎词作为 `contextualStrings`、有本地模型时优先 on-device。
- 文件识别用 `SFSpeechURLRecognitionRequest`；同一批音频还跑了 `requiresOnDeviceRecognition = false` 的服务端识别作为对照。
- 整理使用与线上一致的 system prompt、目标 App 语气、个人词典、`VoicePolishPrompt`，以及同样的 **8 秒超时回退**。
- 3 组主要结果：默认关闭 thinking、开启 thinking、服务端 STT + 关闭 thinking；另补了 N05 的 en-US 小实验。
- 未启动快捷键/状态栏/HUD，不写语音历史，不插入文字。除补做的 N05 实验外，没有修改用户设置。

**注意：文件识别不是实时流式识别。** 实时听写是边说边识别、松手后最多再等 0.6 秒；这里是对已录好的文件整段识别。质量大致有参考性，但本地两条空结果仍需用实时听写确认。

## 数据结果

| 配置 | STT 成功 | 原始 CER* | 整理后 CER** | 术语命中（原始→整理） | 输入/输出/思考 tokens | LLM 延迟 P50/P95 | 20 条成本*** |
|---|---:|---:|---:|---:|---:|---:|---:|
| 当前：on-device，thinking 关 | 18/20 | 33.2% | 39.4% | 34.1% → 40.9% | 2,859 / 506 / 0 | 0.39 / 0.70 s | $0.00073 |
| on-device，thinking 开 | 18/20 | 33.2% | 41.5% | 34.1% → 56.8% | 3,309 / 6,031 / 5,520 | 1.56 / 3.28 s | $0.00412 |
| 服务端 STT，thinking 关 | 20/20 | 16.4% | 23.4% | 40.9% → 47.7% | 3,236 / 637 / 0 | 0.38 / 0.62 s | $0.00087 |

\* 原始 CER 对全部 20 条计算，本地空结果按完全错误计；只看成功转写的 18 条，local 原始 CER 为 18.6%，服务端全部成功的 20 条为 16.4%。
\*\* 整理后 CER 仍然对照“逐字参考”计算。整理本来就会去口水词、改正式语气和加格式，所以这不是纯质量分数，只能看趋势。
\*\*\* 按 DeepSeek Flash 官方价与本次低谷时段估算 [DeepSeek 定价](https://api-docs.deepseek.com/quick_start/pricing)；峰值为低谷 2 倍。输出 token 包含 thinking 的 reasoning token（见 [Thinking Mode](https://api-docs.deepseek.com/guides/thinking_mode/) 和 [Chat Completion usage](https://api-docs.deepseek.com/api/create-chat-completion/)）。

补充：

- **人工可用性**（按逐字参考和“能否直接发出去”判断）：当前约 7/20 基本可用；开启 thinking 约 10/20，但代价和改写风险明显增加。
- **术语命中**是用 44 个指定术语/人名/数字/代码标识符做的自动检查，不是完整语义评分。
- **超时**：所有 LLM 请求都没有触发 8 秒回退。
- **文本规范化**：CER 去掉空白与标点；英文 N05 另外按词计算 WER。

### 本地空识别

On-device 文件识别在 **B01**（带背景噪音）和 **L01**（37.7 秒长段）返回空。两条音频都有明显语音：

- Voice Memos 自带听写在 B01 能读出“我现在旁边有点吵……保留声音和人名”；
- 服务端 STT 两条都识别出了文字。

Live 实时听写是否同样失败还未验证；如果实时路径也偶发空，就值得做 on-device 失败后自动再试一次的兜底。

### 参考偏差

B01 的录音单写的是“重点是保留**时间**和人名”，但 Voice Memos 听写和服务端识别都得到“**声音**和人名”。如果你当时确实说的是“声音”，该条 CER 会受参考文本影响，请以实际录音为准。

## 质量细节

### 做得好的地方

- **去口水词**：F01 从“呃，那个，我想说的是……”整理成“明天如果下雨的话，我们就改到线上会议……”，明显可读。
- **补标点/分句**：S01–S03、N02、L02 的句末标点和句子边界基本正确。
- **按目标 App 调语气**：S02/N02/L02 的邮件改成了“您/将/发送/如”等正式表达；N03 整理成编号列表；聊天目标更简短。
- **修掉一部分 ASR 错误**：N04 把“除臭处理/从事最多两次病人请求放大”修成“错误处理/重试最多两次，避免请求放大”；L01 把“SFB是re recognize”修成 `SFSpeechRecognizer`（服务端结果），N01 把“剪辑版恢复”修成“剪贴板恢复”。
- **格式**：N03 在 thinking 关时输出编号列表；L02 在 thinking 开时输出时间段日程；邮件语气明显更正式。

### 主要问题

| 类型 | 例子 | 影响 |
|---|---|---|
| 代码/产品名识别失败 | `loadUserProfile` → “楼的 use Profile” / “给 useProfile”；`SenseVoice` → “Sans Voice”/“sans voice”；`DMG` → “DM机”；`build` → “bill”；`DeepSeek` → “disk flash” | 技术场景必须人工检查 |
| 英文语言设置 | N05 在 `zh-CN` 下 raw WER 83.3%，最终文本近乎胡写；`en-US` 下 raw WER 11.1% | 英文听写需要单独语言选择/自动检测 |
| 术语被清理掉 | F02 丢了 `V4.1 Flash` 和 `SenseVoice`；M02 丢 `API Key`、人名“王小明”变“王晓明”，还把“你帮我跟张三说”改成“张三，……”；M03 三家公司名全错 | 整理比原始更远离原意 |
| 改意/增词 | F03 的“先发一版”变成“先发一半”；N05 的英文整理出现“Chelsea”“I promise”等不对应原文的词 | 不能把 AI 整理当作事实纠错 |
| 空结果 | B01、L01 在 on-device 文件模式为空 | 当前本地路径可能整条丢话 |
| 考试句被当成指令 | Q01 的“这是一段小声说话的内容……”被整理删掉；服务端 raw 有首句，整理后丢失 | 含元叙述的句子要谨慎；这类句子也说明清理会主动删内容 |

English 补充实验：

| N05 条件 | raw WER | final WER |
|---|---:|---:|
| 当前 `zh-CN`，thinking 关 | 83.3% | 55.6%（语义仍错） |
| `en-US`，thinking 关 | 11.1% | 11.1%（且加了原文没有的 “parts”） |
| `en-US`，thinking 开 | 11.1% | 5.6%（但 “prompt” 仍变成 “pro”） |

所以 **en-US 是必须的，但仍需词典/更保守的清理**。

## A/B：thinking 开关

- 输入：每次开启 thinking 多约 **25 个输入 token**（本次 18 次 AI 调用共多 450）。
- 输出：平均从 **25.3** 增至 **301.6** token/次；其中 reasoning 平均 **276**。
- 延迟：LLM P50 **0.39→1.56 s**，P95 **0.70→3.28 s**；仍未触发 8 秒超时。
- 质量：术语命中 **40.9%→56.8%**，确实修回了部分技术词（如 N03 的 SenseVoice、N06 的 build/DMG、M01 的 DeepSeek & Apple Speech、N01 的“耗时/token”）。但 N05 少了大量内容，F02 变得更乱，N02 的邮件语气也被改写，且全局来看“逐字对照 CER”反而更高。

结论：**thinking 不是简单的“质量更好”，而是“更主动地改，可能修对，也可能删错”**。默认关闭适合追求稳和快；长/技术听写可以试开，但要配合词典和人工检查。

## 成本

当前测试的实际用量（DeepSeek Flash，低谷价）：

- 20 条、12.68 秒/条平均：输入 2,859 tokens，输出 506 tokens。
- **总计 $0.00073**；每条平均 **$0.000037**；每分钟 **$0.00017**。
- 开启 thinking：20 条 **$0.00412**（约 5.6 倍）；每分钟 **$0.00097**。
- 按同样短的听写模式外推：
  - 10 分钟/天 × 30 天：当前约 **$0.05/月**；thinking 约 **$0.29/月**。
  - 30 分钟/天 × 30 天：当前约 **$0.16/月**；thinking 约 **$0.88/月**。
  - 峰值为以上 2 倍。Apple STT 本身不收费。
- 这意味着：**不要为了省 token 牺牲准确率；当前 tokens 成本几乎可以忽略。** 真正的成本是错误插入后的返工。

## 建议的下一步（按优先级）

1. **个人词典**（最快）：把本次高频技术词加入「设置 ▸ 语音 ▸ 个人词典」，至少包括：
   `loadUserProfile`、`SenseVoice`、`SFSpeechRecognizer`、`DeepSeek`、`thinking`、`Flash`、`Apple Speech`、`DMG`、`build`、`API Key`、`JSON`、`README`、`V4.1 Flash`、`深言科技`、`月之暗面`、`硅基流动`、`Fn`、`pull request`、`prompt`、`token accounting`。
   然后再跑同一批 20 条，和本次基线对比。词典会同时进识别提示和整理提示，通常比切换 thinking 更稳。
2. **语言**：English 听写必须先切 `en-US`；优先做“按语言/自动检测”而不是继续让 zh-CN 硬识别英文。
3. **整理保守化**：增加一个更保守的清理档位，只做去口水词和标点，不主动重写；或者把 temperature 调低，并加“禁止新增/删除专有名词、数字、代码标识符”的约束。重点验证 F02、F03、M02、N05。
4. **STT 可靠性**：用实时听写验证 B01/L01 是否也偶尔空；如果是，增加 on-device 失败后的服务端重试（需明确告知用户会发送音频），或者直接评测 SenseVoice。服务端对照说明 raw 技术词和长音频准确率还有明显提升空间。
5. **先不动默认 thinking**：保留开关，默认关闭；在技术长听写里可以开启做 A/B。开启时注意输出长度和删改风险。

## 可复现产物

- 评测工具：源码中新增开发用离线评测入口（环境变量 `KOK_EVAL_MANIFEST` 触发，不启动快捷键/状态栏、不写历史）；实时 App 不受影响。
- 汇总表：`/Users/kakar/Documents/kok-eval/results/eval-summary.csv`
- 三组原始 JSONL：
  - `/Users/kakar/Documents/kok-eval/results/baseline-ondevice-thinking-off.jsonl`
  - `/Users/kakar/Documents/kok-eval/results/baseline-ondevice-thinking-on.jsonl`
  - `/Users/kakar/Documents/kok-eval/results/server-stt-thinking-off.jsonl`
- N05 补充：`/Users/kakar/Documents/kok-eval/results/n05-en-US-*.jsonl`
- 评测题与录音规范：[voice-eval-kit.md](voice-eval-kit.md)
- 机器可读题目：[voice-eval-prompts.csv](voice-eval-prompts.csv)
