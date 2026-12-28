# 从一次翻译读懂 KoK

1. [KoKApp](../KoK/KoKApp.swift) 启动菜单栏和快捷键监听。[ChatPanelController](../KoK/ChatPanelController.swift) 管理面板的显示与焦点。
2. [SelectionProvider](../KoK/SelectionProvider.swift) 记住来源应用，借助剪贴板读取选中文字。不能把抓取失败当成用户确认没有选区。
3. [ChatViewModel](../KoK/ChatViewModel.swift) 发起任务，[TranslationService](../KoK/TranslationService.swift) 根据协议选择翻译实现。[LLMClient](../KoK/LLMClient.swift) 处理模型请求和流式结果。
4. [翻译卡片](../KoK/TranslationCard.swift)和[操作栏](../KoK/TranslationActionBar.swift)分别呈现结果和适合当前来源的动作。[WriteBackTarget](../KoK/WriteBackTarget.swift) 只在本轮记录来源控件、选区或光标，不能持久化。[WriteBack](../KoK/WriteBack.swift) 粘贴前复核，无法确认就停止自动写入。
5. [ConversationContextBuilder](../KoK/ConversationContextBuilder.swift) 在内存中按服务与主题构造完整问答对，和本地时间线分开。[ServiceActivity](../KoK/ServiceActivity.swift) 只记录服务状态，不记录请求内容。

语音输入从 [VoiceTypingController](../KoK/VoiceTypingController.swift) 开始。识别与文本整理是两个步骤。修改服务或请求内容时请同步[数据说明](privacy.md)。

[内置服务](../server/) 与 [Windows 预览版](../windows/) 独立构建，运行 macOS 单元测试不需要部署它们。
