# KoK 5.10 (46)

- **实时听写接入 macOS 26 SpeechAnalyzer**：系统语言模型就绪时，`⌥V` / Fn 的语音转写走 `SpeechAnalyzer` + `SpeechTranscriber`；macOS 15 或模型尚未准备好时自动回落到 `SFSpeechRecognizer`。
- **HUD 实时显示**：启用 SpeechTranscriber 的 `volatileResults + fastResults` 渐进模式，说话时约 1 秒就能看到文字；只用 `volatileResults` 时实测会等到整段话快结束才成批出现。代价是离线对照中最终 CER 从 8.8% 升到 9.0%，换取实时反馈。
- **语言切换**：设置 ▸ 语音新增识别语言（中文 zh-CN / English en-US），与通用设置里的选项同步；切换后后台预热对应模型。
- **模型预热**：App 启动和切语言时后台准备 SpeechAnalyzer 模型，降低第一次按下听写的冷启动；未就绪的首次录音会先用旧 API，准备结束后自动切换。
- **个人词典**：语音页维护的自定义词同时进入 SpeechAnalyzer 的上下文提示和 AI 整理提示。5.10 首次启动会一次性预置一批可删除的技术词（用户删除后不会再加回）。
- **更保守的语音整理提示**：只做去语气词/口头禅/重复、修正明显听错字、补标点和简单分点；其余原文内容、术语、数字、否定词和条件不得删改或重写。
- **识别引擎展示**：设置 ▸ 语音显示当前优先使用的识别引擎；首轮 20 条音频的对照结论见 [SpeechAnalyzer 评测](voice-eval-speechanalyzer-2026-12-15.md)。
- **HUD 准备状态**：按下快捷键到真正开始监听之间会短暂显示“正在准备语音识别…”，避免误以为要等系统授权。

已知事项：

- SpeechAnalyzer 的语言模型由系统管理；第一次使用某个语言可能需要下载模型，期间第一次录音会回落旧 API。
- 无法在旧 macOS 上使用 SpeechAnalyzer；保持 SFSpeechRecognizer 回落。
