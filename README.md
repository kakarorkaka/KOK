# KoK

Mac 上的划词翻译与语音输入工具。选中文字，按 **⌘2** 查看译文。有疑问，直接在卡片上追问。

[下载 KoK 6.0 · DMG 8.6 MB](https://api.openvoice.top/updates/downloads/KoK-6.0.dmg) · [GitHub 备用下载](https://github.com/kakarorkaka/KOK/releases/tag/v6.0) · [English](README.en.md)

<img src="website/assets/translation.png" width="480" alt="KoK 翻译面板中的原文和译文">

[开发版演示 · 12 秒，无声](website/assets/demo.mp4) · [使用指南](docs/getting-started.md) · [隐私说明](docs/privacy.md)

## 第一次使用

需要 macOS 15.7 或更新版本，支持 Apple 芯片和 Intel。打开 DMG，将 KoK 拖到「应用程序」，启动后在菜单栏找到它。

在备忘录里选中 `See you next Friday.`，按 **⌘2**。按提示允许辅助功能后，再试一次。内置服务有每日免费额度，无需 API Key；也可以在设置中连接自己的服务商。

| 默认快捷键 | 操作 |
| --- | --- |
| ⌘2 | 翻译选中文字。出现「替换原处」时，可按 ⌘↩ 替换选区 |
| ⌘3 | 点按打开提问，按住说话，松开时带上选中文字 |
| Fn | 按一次开始语音输入，再按一次结束 |
| ⌥C | 框选截图、标注或识别文字 |
| ⌥L | 用系统语音朗读选中文字 |

翻译和提问会将相关内容发给所选服务。处理敏感内容前，请先查看[数据去向](docs/privacy.md)。

## 项目

- [从源码运行与贡献](CONTRIBUTING.md) · [架构](docs/architecture.md) · [发布记录](CHANGELOG.md)
- [反馈问题](https://github.com/kakarorkaka/KOK/issues/new/choose) · [私下报告安全问题](SECURITY.md)
- [Windows 6.0 预览版](windows/README.md) 是独立的 WPF 客户端，支持 KoK Actions，功能与 Mac 版不同。查看 [Windows 发布与下载](https://github.com/kakarorkaka/KOK/releases?q=windows)。

[MIT License](LICENSE)
