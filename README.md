# KoK

**AI where you work.** 在手边的应用里选中内容，说出想做的事。KoK 可以把想法写回光标处，也可以参考你选的文字或图片起草回复。

[下载 KoK 7.1 · DMG 11.1 MB](https://api.openvoice.top/updates/downloads/KoK-7.1.dmg) · [GitHub 备用下载](https://github.com/kakarorkaka/KOK/releases/tag/v7.1) · [Windows 7.1 安装包](https://github.com/kakarorkaka/KOK/releases/download/v7.1/KoK-7.1-Setup-x64.exe) · [English](README.en.md)

**7.1 听写更新**　说「周三，不对，周五开会」，标准整理会保留改口后的日期。部分常用短句在本机完成整理。[查看发布说明](docs/release-notes-7.1.md)

## 三项基础操作

| 基础操作 | Mac | Windows |
| --- | --- | --- |
| 语音输入与指令 | 点按 Fn 听写，按住 Fn 发指令 | 首次引导启用右 Ctrl，点按听写，按住发指令 |
| 划词翻译 | 选中文字，按 ⌘2 | 选中文字，按 Ctrl+2 |
| 选中提问 | 按 ⌘3 查看材料并输入问题 | 按 Ctrl+3 查看材料并输入问题 |

**截图后直接提问。** 启动 KoK 后，用微信、QQ 或系统截图工具复制一张截图到剪贴板，按提问键。KoK 优先带入刚复制的图片一次，无需再粘贴。也可以把鼠标停在一张图上，按住语音键说「这张图说明了什么？」。选不中时，在提问框点「框选补图」。请核对缩略图，带图提问需要支持图片的模型。

新安装默认不占用 ⌥C 或 Alt+C。升级保留已经配置的截图快捷键，可在高级设置中调整。Mac 上的朗读可从「发现」按需启用。反复使用的要求可以保存为自己的动作，再决定是否绑定快捷键。

[听写演示](website/assets/dictate-70.mp4) · [带图提问演示](website/assets/point-70.mp4) · [自定义动作演示](website/assets/action-70.mp4) · [使用示例](docs/7.0-preview.md) · [动作指南](docs/actions.md)

## 首次使用 Mac 版

需要 macOS 15.7 或更新版本，支持 Apple 芯片和 Intel。打开 DMG，将 KoK 拖到「应用程序」，启动后在菜单栏找到它。

在备忘录里选中 `See you next Friday.`，按 **⌘2**。按提示允许辅助功能后，再试一次。内置服务有每日免费额度，无需 API Key。也可以在设置中连接自己的服务商。

<img src="website/assets/translation.png" width="480" alt="KoK 翻译面板中的原文和译文">

翻译和提问会将相关内容发给所选服务。处理敏感内容前，请先查看[数据去向](docs/privacy.md)。

[翻译与追问演示 · 12 秒，无声](website/assets/demo.mp4) · [使用指南](docs/getting-started.md)

## 项目

- [从源码运行与贡献](CONTRIBUTING.md) · [架构](docs/architecture.md) · [发布记录](CHANGELOG.md)
- [Windows 使用说明](windows/README.md) · [Windows 免安装 ZIP](https://github.com/kakarorkaka/KOK/releases/download/v7.1/KoK-Windows-x64.zip)
- [反馈问题](https://github.com/kakarorkaka/KOK/issues/new/choose) · [私下报告安全问题](SECURITY.md)

[MIT License](LICENSE)
