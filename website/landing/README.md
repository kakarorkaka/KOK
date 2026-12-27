# 落地页（渠道实验用）

5 条不同主张各一页，由 `claims.json` + `template.html` 生成，**不要手改生成的 `.html`**：
改文案改 `claims.json`，改版式改 `template.html`，然后重新生成。

```bash
python3 scripts/build-landing.py            # 生成 / 覆盖 5 个页面
python3 scripts/build-landing.py --check    # 只校验磁盘上的页面与输入一致（CI 用，不写文件）
python3 scripts/build-landing.py --prune    # 顺带删除 claims.json 里已不存在的旧页面
```

脚本只用 Python 标准库，输出稳定（同样输入 → 逐字节相同的文件）。
生成后会做校验，任何一条不通过就报错退出、不写文件：

- `claims.json` 结构：每条主张必须有 id、主标题、副标题、适用人群、恰好 3 个支撑点、
  行动按钮文案、`wrong_when`（这条主张在什么情况下是错的）、`why_try`、`how_to_verify`；
  id 唯一且只能是小写字母、数字、连字符；下载链接必须是 `https://`。
- 生成结果：`<title>` 与 `<h1>` 非空、下载按钮存在且指向 `site.download_url`、
  页脚有备案号、有隐私说明、支撑点卡片正好 3 张、没有未替换的 `{{…}}` 占位符、
  页面自包含（没有 `<script>` / `<link>` / `<img>` / `src=` / `@import` / `url()`，
  链接之外不出现任何 http(s) 地址）。

## claims.json 字段

| 字段 | 含义 |
|---|---|
| `site.*` | 全站共用：名称、下载链接、GitHub、官网首页、系统要求、隐私说明、备案号 |
| `claims[].id` | 同时是文件名 `website/landing/<id>.html` 和渠道码里的主张标识 |
| `claims[].angle` | 这条主张的角度（按人群 / 按任务 / 按痛点 / 按隐私 / 按替代方案），便于复盘 |
| `claims[].eyebrow` | 主标题上方的一行小字 |
| `claims[].headline` | 主标题；`\n` 会渲染成 `<br>` |
| `claims[].subheadline` | 副标题 |
| `claims[].audience` | 适用人群 |
| `claims[].points[3]` | 三个支撑点，每条 `title` + `detail` |
| `claims[].cta_text` | 行动按钮文案 |
| `claims[].wrong_when` | **这条主张在什么情况下是错的**（页面上会原样显示） |
| `claims[].why_try` | 为什么还值得一试 |
| `claims[].how_to_verify` | 用户怎么自己验证这条主张 |
| `claims[].channel_fit` | 建议先在哪些渠道测这条主张（只是提示，实验设计见 `docs/growth/channel-experiment.md`） |

文案里用反引号包起来的按键（如 `` `⌘2` ``）会渲染成 `<kbd>`，其余文本一律 HTML 转义。

## 页面刻意没有的东西

- 没有统计脚本、没有第三方字体、没有外链图片：打开落地页本身不该被第三方看到。
  渠道归因靠 URL 上的渠道参数 + 服务端访问日志，不靠页面脚本。
- 没有「最快」「最准」「比 X 快 N 倍」这类无法验证的说法。
- 没有竞品贬低：`you-might-not-need-kok` 只陈述公开页面上能查到的能力。
- 没有用户评价、下载量、媒体报道——目前一条都没有，不编。

## 部署

落地页与官网同一套静态目录即可（见 `website/README.md` 的 Nginx / GitHub Pages 两种方式），
路径为 `/landing/<id>.html`。部署后逐页核对：下载按钮指向的 Releases 可访问、
每条功能描述与当前版本一致、备案号与域名一致。
