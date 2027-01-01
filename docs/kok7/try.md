# macOS 语音动作原型试用

这是独立的本地体验包，标识为 `Translator-App.KoK.CreatorPreview`。不会替换 6.x，设置与授权独立，历史及诊断使用 KoK-CreatorPreview 子目录，自动更新关闭。请先退出其他 KoK 实例，避免抢占组合键。使用自己的测试文稿，首次只在预览模式试用。

## 三分钟完成一个动作

1. 在「设置 → AI 服务」核对文字和语音服务。打开「发现 → 创建动作」，在「从例子开始」里选「口述待办」，也可以用一句话描述需求。生成语音动作会将需求发给提问服务，可能消耗额度。
2. 可选原样转写、翻译成英文或整理成待办。选择「浮窗预览」，用虚构样例点「试运行」。这里只处理示例文字，不录音，也不复制或写回。翻译与待办会把文字发给提问服务。
3. 录制空闲组合键，点「存为新动作」。也可以暂不录键，之后在「我的动作」点「设置快捷键」启用。
4. 在空白文稿中按住组合键，等提示正在听写，再说「周五上午十点开会，下午提交报告」，松开。首次授权如果中途松开，授权后再试。预览中可复制，原应用不应有新增字符。
5. 要直接输入，请在「我的动作」点开已保存的语音动作，确认辅助功能权限后选「输入到光标处」并保存。也可选「复制到剪贴板」，成功时会替换剪贴板内容。

记录反馈时只需说明应用名称、步骤、预期和实际状态。不要附私人原文、语音、密钥或完整日志。

## 原生界面

用虚构动作离屏渲染。下图是已录制组合键的编辑状态，也可查看[深色外观](images/creator-dark.png)。

![语音转商务英文的处理方式、服务和试运行入口](images/creator-light.png)

## 上机验收矩阵

| 场景 | 操作 | 预期 |
|---|---|---|
| 缺少能力 | 要求抓取网页图片 | 提示当前范围，不能自动安装程序 |
| 按键冲突 | 尝试已占用组合 | 无法保存，旧绑定不变 |
| 重启 | 退出再打开体验包 | 已启用动作恢复，停用项不注册 |
| 取消 | 准备时松手、录音时按 Esc、翻译时再按一次动作键 | 本次不写回。Esc 依赖辅助功能权限 |
| 识别中断 | 中断识别或网络 | 标明部分转写，无自动写入 |
| 英译失败 | 提问服务超时或断流 | 只保留有说明的原始转写，拒绝半截译文 |
| 目标变化 | 松开后移动光标、切应用、选中文字 | 结果仅留在 KoK，不向新位置粘贴 |
| 服务变更 | 切换语音后端或英译、待办动作的提问模型 | 旧动作暂停，需重新核对保存 |
| 听写互斥 | 交叉按 Fn、动作键和提问键 | 单麦克风，其他键松开不结束本次录音 |

同一设备分别核对系统和云端识别。记录按下至就绪、松开至结果耗时，对照普通听写。英文检查仅筛选基础字符和传输完整性，语义、数字及否定仍需核对。应用不暴露空光标时只预览是预期保护行为。试用版使用本机 Apple Development 开发签名，未经公证，重编译后系统可能要求重新授权。

## 本地复验

在仓库根目录，按 CONTRIBUTING.md 准备 Xcode 与依赖。离线回归使用已缓存的包，排除真实内置中转测试。

```sh
mkdir -p build/kok7-shots
TEST_RUNNER_KOK_PREVIEW_DIR="$PWD/build/kok7-shots" xcodebuild -project KoK.xcodeproj -scheme KoK -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/studio-tests -clonedSourcePackagesDirPath "$PWD/build/dd/SourcePackages" -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO test -skip-testing:KoKTests/BuiltinRelayIntegrationTests
```

重点查看 VoiceActionRuntimeTests、ActionHotKeyTests、DesignContrastTests 的语音动作测试。测试使用模拟流、隔离存档和虚构文稿。它们无法替代麦克风、系统授权、真正的全局按键、在线模型或第三方应用写回验收。
