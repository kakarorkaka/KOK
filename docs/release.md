# macOS 发布手册

日常开发和测试见[贡献指南](../CONTRIBUTING.md)，网站部署见[静态站说明](../website/README.md)。下面仅面向有发布权限的维护者。CI 不上传安装包，不持有签名凭据。

## 版本规则

- 应用版本来自 KoK Release target，测试 target 的版本不参与。`MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION` 都必须高于上次正式版。每个正式版本只对应一份完整公证过的 DMG。
- [appcast](appcast.xml) 的第一条是已发布的 macOS 稳定版本。未发布的界面或功能标作预览，不能提前把用户导向未上线的包。
- 下载链接、系统版本、DMG 十进制 MB 数值、GitHub 备用地址和[更新记录](../CHANGELOG.md)首条由 `scripts/release_info.py` 检查。版本发布后用 `--write` 同步，平时直接运行只检查不写文件。

## 1. 准备干净的发布提交

1. 更新 Release 与 Debug 的版本和构建号；写入 `docs/release-notes-<版本>.md`，首行必须是 `# KoK <版本> (<构建号>)`。把本次已发改动从「未发布」整理到发布说明中，暂不要改 appcast 或公开下载字段。
2. 跑完[本地验证](../CONTRIBUTING.md)，在两种外观下检查翻译、追问、设置与听写；检查更新、启动和快捷键时不要让旧实例常驻。
3. 审核提交后，用 `v<版本>` 标记这次提交并推送标签。只在受信任的发布机上使用配置好的 Developer ID Application 身份、Apple 公证描述文件及与客户端公钥相匹配的 Sparkle 工具。凭据不要写入命令历史或提交到仓库。

## 2. 打包与本地预检

在仓库根目录执行，先按本次发布填写环境变量 `VERSION`、`BUILD`、`NOTARY_PROFILE`、`SPARKLE_TOOLS`；可用 `DEVELOPER_ID_IDENTITY` 指定签名身份。

```sh
: "${VERSION:?}" "${BUILD:?}" "${NOTARY_PROFILE:?}" "${SPARKLE_TOOLS:?}"
scripts/build-dmg.sh
DMG="build/release/KoK-$VERSION.dmg"
scripts/publish-update.sh "$DMG" "$VERSION" "$BUILD"
```

打包脚本构建 Universal 应用，按从内到外的顺序签名 Sparkle 与主程序，检查麦克风/语音权限，生成 DMG，提交 Apple 公证并装订票据。没有公证条件时只能本机测试。

默认预检不会上传到 GitHub 或镜像。它挂载最终 DMG，检查应用标识、架构、签名、公证、版本、构建号，从包中读取系统要求，并在临时目录生成候选 appcast。无有效 `sign_update` 输出、大小不一致、缺少发布说明、新版本号未递增等情况都会停止。此阶段还需要在干净的 Mac 上验证首次启动，并用上一正式版验证 Sparkle 更新签名和升级后启动。不要在签名后重新打包。

## 3. 明确批准后发布

本步骤会公开文件。确认标签指向当前提交、工作区干净、GitHub CLI 指向目标仓库，且已配置 `UPDATE_MIRROR_HOST`、必要时的 `UPDATE_MIRROR_DIR` 和 `SSH_IDENTITY_FILE`。确认线上 appcast 与本地起点一致，任何时刻只运行一个发布任务。

```sh
gh release create "v$VERSION" "$DMG" --verify-tag --title "KoK $VERSION" --notes-file "docs/release-notes-$VERSION.md"
scripts/publish-update.sh "$DMG" "$VERSION" "$BUILD" --publish
```

脚本验证 GitHub 上同名资产的内容，再先上传镜像 DMG，确认能按公开地址完整取回后才切换镜像 appcast。最后核对线上 appcast 字节并更新工作树，不自动提交、推送或部署首页。逐项核对 `git diff`，提交公开元数据和官网改动，再按[网站说明](../website/README.md)部署。保留旧安装包，确认旧版能正常升级。

## 出错处理

- 预检失败：不发布。修复后从预检开始。签名、公证或包内容变化需要重新验包。
- 若 GitHub 已上线而镜像仍为旧版：保留同一份已签名 DMG，确认线上状态后重试 `--publish`，不覆盖同名 GitHub 资产。不同内容要使用新版本号。
- 镜像已切换但本地没同步：先核对线上实际 appcast、DMG 与预期版本和签名，确认无误后取回已核实的 appcast，再运行 `python3 scripts/release_info.py --write` 及全部页面检查。
- 必须撤回时，先恢复上一份已验证的 appcast 和静态站，再发布构建号更高的修复版。不要强制已升级用户降级。
