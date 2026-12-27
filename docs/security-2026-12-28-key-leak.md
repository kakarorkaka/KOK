# 安全核查：仓库历史里的两个真实 API Key

- 核查日期：2026-12-28
- 对应 issue：[#1 Security heads-up: possible AI API key (Gemini) leak](https://github.com/kakarorkaka/KOK/issues/1)
- 结论：**告警属实，不是误报。** 两个 Key 曾经真实存在于公开仓库，必须视为已泄露。

> 本文刻意不写出完整 Key：仓库是公开的，把它们再写一遍等于再泄露一次。

---

## 1. 核实到的事实

| 项 | 结论 |
|---|---|
| 泄露的 Key | 一个 Google AI（Gemini）Key、一个 `sk-` 开头的 Key |
| 出现位置 | `KoK/TranslationService.swift`，首个提交 `79c9bc3`（2026-05-26） |
| 从工作区移除 | 2026-09-24（提交 `279ea2e` / `5036506`，"fix(security): 移除硬编码 API Key"） |
| 当前工作区 | 干净。`git grep` 扫不到任何真实形状的 Key |
| git 历史 | **仍然存在**。公开仓库的历史无法真正收回 |
| 已发布安装包 | 最早的一个发布是 v5.3（2026-10-28），晚于移除时间；已下载并挂载检查其 `KoK.app`，**不含**这两个 Key |
| 本机构建产物 | `build/` 下所有产物扫描均无命中 |

暴露窗口：2026-05-26 → 至今（历史里仍在）。任何克隆过仓库的人都能拿到这两个 Key。

## 2. 必须由账号持有人完成的事

1. **作废这两个 Key**（最关键，只有这一步能真正止损）：
   - Gemini Key → Google AI Studio / Google Cloud Console 删除或轮换；
   - `sk-` 开头的 Key → 到对应服务商控制台删除或轮换（看它当时接的是哪家）。
2. 检查这两个 Key 的用量记录，确认没有被人盗用。
3. 把作废结果填进下面的 issue 回复，再关闭 issue。

> 历史重写（`git filter-repo` + 强推）**不能**替代作废：公开仓库里被推过的 Key 一律按已泄露处理。
> 是否重写历史由你决定；它只能让仓库"看起来干净"，不能撤销已经发生的泄露。

## 3. 已经做完的防护

- 新增 `scripts/check-secrets.sh`：扫描工作区里形状像真实密钥的字符串（Gemini / `sk-` / 腾讯云 AKID / Slack / GitHub token）。
- 新增 CI job `secret scan`（`.github/workflows/ci.yml`）：几秒钟就能拦住"把真实 Key 提交进仓库"。
  命中时**只打印位置和前 6 位**，不会把完整密钥打进公开的 CI 日志。
- 脚本刻意只认"足够长的真实形状"，因此 README 里的正则示例、设置界面的 `AIza...` 占位符都不会误报。
- 本地用法：`bash scripts/check-secrets.sh`（已验证：干净时退出 0；放入一个真实形状的 Key 时退出 1 并只报前 6 位）。

## 4. 可直接粘贴的 issue 回复

> 下面这段里的「已作废」需要你在真的作废之后再发。发之前请把两处 Key 的状态确认一遍。

```text
Thanks for the report — confirmed, this was a real leak, not a false positive.

What we found
The initial commit (2026-05-26) contained two hard-coded API keys in
KoK/TranslationService.swift: one Google AI (Gemini) key and one sk- prefixed key.
Both were removed from the working tree on 2026-09-24, but they remain in git
history, so we treat them as compromised.

What we did
- Both keys have been revoked. (已作废后再发)
- Verified that no published release ships them: the oldest release (v5.3,
  2026-10-28) was built after the removal, and we inspected the shipped app
  bundle — no key material.
- Added scripts/check-secrets.sh plus a "secret scan" CI job that fails the build
  if a key-shaped string is committed again. It prints only the file, line and
  the first few characters, so CI logs never re-expose a key.

On history
We are not rewriting the public history: for a public repository, anything that
was ever pushed must be assumed public. Revocation — not history rewriting — is
what actually fixes a leaked key.

Closing as resolved.
```

## 5. 复查清单（下次发布前）

- [ ] 两个 Key 已作废，且用量记录无异常
- [ ] issue #1 已回复并关闭
- [ ] `bash scripts/check-secrets.sh` 在发布分支上通过
- [ ] CI 的 `secret scan` job 为绿
