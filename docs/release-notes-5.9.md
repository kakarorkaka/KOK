# KoK 5.9

这一版重点是把语音输入从「看起来快」变成「可测量」。

## 性能与用量账本

- 每次语音输入记录：`speechDuration`、`sttLatency`、`llmLatency`、`insertLatency`、`totalLatency`。
- 解析 provider 返回的 token `usage`：输入/输出、缓存输入、reasoning token。
- 记录目标 App、模型名、是否关闭 thinking、是否启用 AI 整理、最终结果（插入/回退/空转写）。
- 不记录转写文字、不记录音；数据只在 `~/Library/Application Support/KoK/voice-metrics.jsonl`。
- 「设置 ▸ 语音 ▸ 性能与用量」显示最近 30 天汇总：次数、成功/回退、输入/输出 token、缓存/思考 token、P50/P95。

## 语音整理更快/更省

- 设置里可以给语音整理单独固定一个模型，不再必须用对话当前模型。
- 默认对 **DeepSeek 官方 API** 的语音整理请求关闭 thinking（`{"thinking":{"type":"disabled"}}`）；
  有其他 provider 不会被塞不认识的字段。
- 该开关可在「设置 ▸ 语音」切换，便于做质量/延迟 A/B。

## 插入链路

- 去掉了插入后固定等待 1.2 秒恢复剪贴板的阻塞：粘贴事件发出后 HUD 立即显示已插入，剪贴板在后台恢复。
- 安全输入/无辅助功能/找不到目标窗口的兜底不变。

## 注意事项

- 使用数据是**客户端能看到的 usage**；超时/被取消的请求如果 provider 已经计费但没返回 usage，账本会少记。
- token 成本需要按 provider 单价另算；账本只给 token 数和耗时，不内置可能过期的价格表。
- 旧版本没有打点，历史听写不会补记账。
- 识别仍是 `SFSpeechRecognizer`，长听写仍受约 1 分钟限制；SenseVoice 接入后再扩展。

## 下一步

[语音评测录音单](voice-eval-kit.md)（见 docs）用于收集 20 条标准音频，供后续评测当前系统、
切换 thinking、换整理模型以及接入 SenseVoice 后做同一组对照。
