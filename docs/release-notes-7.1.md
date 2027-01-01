# KoK 7.1 (78)

这次更新集中改进听写。说到一半改口、列清单，或在中文里夹着英文术语时，KoK 会尽量保留你最后确认的意思，减少重复整理的等待。

## Mac 与 Windows

- “收到”“好的”等常用短句可以在本机完成整理，省去一次模型请求。语音识别仍使用你选择的服务。
- 更好地区分明确改口与需要保留的数字，检查时间、否定表达和技术词。模型返回内容被截断或校验未通过时，保留转写原文。
- 改进录音结束时的处理。Mac 按顺序发送音频和最后一段语音，Windows 系统识别会等待最后的确认结果。

## Mac

- “周五下午三点，不对，四点开会”可以直接整理为“周五下午四点开会”。英文术语被识别成多个词时，也能匹配个人词典中的连写形式。
- 在「设置 → 高级 → 语音性能」查看上次听写的识别收尾、整理与写回耗时。
- 新增「设置 → 语音 → 更多整理选项 → 内置语音整理直连」，默认关闭。开启后，仅 KoK 内置服务的听写整理请求会跳过系统代理。需要代理才能联网时请保持关闭。

## 安装和升级

- **Mac** 支持 macOS 15.7 及以上的 Apple 芯片和 Intel 机型。可在旧版中检查更新，或下载 KoK-7.1.dmg 并拖入「应用程序」。
- **Windows** 支持 Windows 10 2004 及以上和 Windows 11 x64。请先从托盘退出旧版，下载 KoK-7.1-Setup-x64.exe 安装，或完整解压 KoK-Windows-x64.zip。Windows 安装包未签名，请核对随附的 SHA-256。

[上手指南](https://github.com/kakarorkaka/KOK/blob/main/docs/getting-started.md) · [Windows 使用说明](https://github.com/kakarorkaka/KOK/blob/main/windows/README.md) · [隐私说明](https://github.com/kakarorkaka/KOK/blob/main/docs/privacy.md)
