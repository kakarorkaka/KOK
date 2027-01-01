# KoK Relay

KoK 内置服务的服务端中转：客户端不保存任何上游 API Key，统一通过
`api.openvoice.top` 请求；服务端持有上游 Key，并把请求转发到 DeepSeek 的
OpenAI 兼容接口。

## 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| `POST` | `/v1/chat/completions` | OpenAI 兼容对话/翻译，支持 SSE 流式 |
| `POST` | `/v1/asr/hy/sign` | 签发混元 ASR 3.0 实时 WebSocket URL（不中转音频） |
| `GET` | `/v1/usage` | 当前设备的免费日额度（文字 install、语音 asrInstall）和 Pro 月额度（credits.chat、credits.asr）（需 `Authorization: Bearer <安装 UUID>`） |
| `POST` | `/v1/redeem` | 用兑换码开通 Pro / 充值本月额度 |
| `GET` | `/v1/models` | 公开模型 id |
| `GET` | `/healthz` | 健康检查 |

`/kok/v1/...` 也接受，方便挂在已有域名下的 `/kok/` 前缀后面。

客户端用随机安装 UUID 作为 `Authorization: Bearer`。这个 UUID 不是密钥，
只用于按设备限流；真正的限流兜底是按 IP 和全局每日上限。

### 混元 ASR 签名

在 `.env` 里填 `TENCENT_ASR_APPID`、`TENCENT_ASR_SECRET_ID`、`TENCENT_ASR_SECRET_KEY`
后，`POST /v1/asr/hy/sign` 会读取 `{ "voice_id": "<UUID>", "hotword_list": "词|8,..." }`
（两项都可省略），用腾讯云的 HMAC-SHA1 规则签一个最多 5 分钟有效的
`wss://asr.cloud.tencent.com/asr/v2/...` URL。客户端拿着它直连腾讯云传音频；
**这台服务器只签 URL，看不到录音，也不转发音频**。每日次数由
`ASR_DAILY_LIMIT_INSTALL` / `ASR_DAILY_LIMIT_IP` / `ASR_DAILY_LIMIT_GLOBAL`
单独限额（默认 30 / 60 / 500），和聊天额度互不占用。这个接口的凭证仍然只存在
服务器环境变量里，不会写进 App。

## 本地运行

```bash
cd server
cp .env.example .env
# 编辑 .env：填入 UPSTREAM_API_KEY，必要时改 UPSTREAM_URL / UPSTREAM_MODEL
node --env-file=.env server.mjs
```

需要 Node 18+（推荐 20）。测试流式请求：

```bash
curl -N http://127.0.0.1:8787/v1/chat/completions \
  -H 'Authorization: Bearer 00000000-0000-4000-8000-000000000001' \
  -H 'Content-Type: application/json' \
  -d '{"model":"kok-flash","messages":[{"role":"user","content":"Reply with pong"}],"stream":true}'
```

## 部署到 Ubuntu

服务器已有 Nginx 时，用 systemd 跑 relay、Nginx 反代最省资源：

```bash
sudo useradd --system --home /opt/kok-relay --shell /usr/sbin/nologin kokrelay
sudo mkdir -p /opt/kok-relay
sudo cp server.mjs package.json /opt/kok-relay/
sudo cp kok-relay.service /etc/systemd/system/kok-relay.service
sudo cp .env.example /etc/kok-relay.env
sudo chmod 600 /etc/kok-relay.env
sudo editor /etc/kok-relay.env
sudo systemctl daemon-reload
sudo systemctl enable --now kok-relay
```

确认 `node` 路径是 `/usr/bin/node`（若不是，改 `kok-relay.service` 的
`ExecStart`）。给 `api.openvoice.top` 配置证书和反代，可参考
`nginx.api.openvoice.top.conf`；先用 `nginx -t` 验证，再 `systemctl reload nginx`。

如果使用 Docker：

```bash
docker compose up -d --build
```

Compose 只把 relay 绑定到 `127.0.0.1:8787`，公网入口仍由 Nginx 终止 TLS。

## HTTPS 证书（DNS-01 / DNSPod）

如果 `api.openvoice.top` 的 HTTP-01 验证被 DNS 解析阻断（例如 DNSPod 在境外返回
webblock 页面），可以用 DNSPod 的 DNS API 做 DNS-01 验证，证书和后续续期都不再
依赖 port 80 的验证请求。

在 DNSPod 控制台创建一个 DNSPod Token（ID + Token），写到服务端仅 root 可读的
`/etc/kok-dnspod.env`：

```dotenv
DNSPOD_TOKEN_ID=...
DNSPOD_TOKEN=...
KOK_DNS_ZONE=openvoice.top
```

安装 `acme-dnspod.py` 和两个 hook 名称：

```bash
sudo install -o root -g root -m 755 acme-dnspod.py /usr/local/sbin/kok-acme-dnspod
sudo ln -sfn /usr/local/sbin/kok-acme-dnspod /usr/local/sbin/kok-acme-auth
sudo ln -sfn /usr/local/sbin/kok-acme-dnspod /usr/local/sbin/kok-acme-cleanup
```

签发（首次）：

```bash
sudo certbot certonly --manual --preferred-challenges dns \
  --manual-auth-hook /usr/local/sbin/kok-acme-auth \
  --manual-cleanup-hook /usr/local/sbin/kok-acme-cleanup \
  -d api.openvoice.top --cert-name api.openvoice.top \
  --agree-tos --register-unsafely-without-email --non-interactive
```

主站也可以用同一套 hook：把 `-d` 换成 `-d openvoice.top -d www.openvoice.top`，
并把 `--cert-name` 改成 `openvoice.top`。签发后让 Nginx 的 `ssl_certificate` /
`ssl_certificate_key` 指向 `/etc/letsencrypt/live/<cert-name>/fullchain.pem` 与
`privkey.pem`；上面的 deploy hook 会在续期后自动重载 Nginx。

certbot 会把两个 hook 写进续期配置；再安装一个 Nginx 重载 hook：

```bash
sudo install -d /etc/letsencrypt/renewal-hooks/deploy
printf '#!/bin/sh\nsystemctl reload nginx\n' | \
  sudo tee /etc/letsencrypt/renewal-hooks/deploy/reload-nginx >/dev/null
sudo chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx
```

最后按 `nginx.api.openvoice.top.conf` 里的 `ssl_certificate` / `ssl_certificate_key`
路径配置 Nginx。`nginx -t` 通过后再重载。

> DNSPod 的 TXT 变更通常几秒钟生效。不要在短时间内反复失败重试：ACME 验证器的
> 递归解析器可能缓存 NXDOMAIN（由 zone SOA 的 minimum TTL 决定），等缓存过期后
> 再试成功率更高。hook 会在创建 TXT 后等待它出现在所有权威 NS 上；多域名订单
> 某个域名失败时，已通过域名的有效授权可能被复用，只需重新验证失败的那个。

## 额度与兑换码（Pro）

现阶段不接支付：用**人工发的兑换码**开通 Pro，验证有人愿意付费。

- 免费账号仍走原来的「三层日限额」（`DAILY_LIMIT_*` / `ASR_DAILY_LIMIT_*`）。
- 兑换码开通的 Pro 账号改走**本月额度**（`MONTHLY_PRO_CHAT_CREDITS` / `MONTHLY_PRO_ASR_CREDITS`）：
  不占日限额，**每月 1 日重置**，到期（`proDays`）自动回落成免费。
- 额度按「安装 UUID 的哈希」记在 `accounts.json`；**不存明文 UUID、不存正文**。
- 兑换码只存哈希（`redeem-codes.json`）；明文码只在生成时打印一次。
- 兑换入口：客户端「设置 ▸ 模型配置 ▸ KoK 内置 ▸ 兑换码」，或直接
  `POST /v1/redeem`（`Authorization: Bearer <安装 UUID>`，body `{"code":"..."}`）。
- 一个码只能用一次；重复使用返回 409，无效码返回 404，错误里带中文说明。

单进程部署：新兑换将 `redeemed` 收据和权益一起原子替换到 `accounts.json`，写失败返回 503，不消费码。旧码的 `usedBy` 继续有效。发码文件另存兼容镜像；镜像失败时以账户收据为准，回滚旧版前必须核对并补齐镜像。损坏的账户文件会阻止启动，停服后从同一份完整备份恢复账户、码表、用量及盐，不要用空文件覆盖。发码与在线兑换错开，勿让多个实例共写。本变更不提供跨进程事务，也不改变日常扣费的延迟保存策略。

### 升级与回退检查（宿主机离线执行）

1. 停服务和发码任务，保留同一时点的账户、码表、用量、原盐及原版本备份。使用 `KOK_HASH_SALT` 的环境需保持原配置。已有数据但缺少盐、盐文件为空或不可读时，新版拒绝启动，不能用新生成的盐代替。
2. 用隔离副本启动新版并核对权益。回退旧版前，先停止新版并重新备份**最新**状态；旧版保存账户会舍弃 `redeemed` 字段。以下命令从仓库根目录运行，参数均指向离线副本：

```sh
node server/check-rollback.mjs snapshot/accounts.json snapshot/redeem-codes.json
# 仅当退出码为 2：另存补齐的码表，随后复检
node server/check-rollback.mjs snapshot/accounts.json snapshot/redeem-codes.json snapshot/reconciled.json
node server/check-rollback.mjs snapshot/accounts.json snapshot/reconciled.json
```

3. 无输出路径时，退出码 0 表示新版收据已在码表中，2 表示存在漏记，1 表示输入损坏、冲突或读取失败。校验不证明旧版历史本身完整。缺少收据对应的码、归属冲突或复检失败时停止回退，不覆盖原件。复检通过后，用最新账户和已核对码表的副本演练旧版启动、核对余额及已用码拒绝，再决定上线。严禁把升级前旧备份直接覆盖已有新增交易的状态。

### 发码（需要与服务端相同的 salt）

```bash
node server/make-redeem-codes.mjs --count 10 --label 内测第一批 --chat 3000 --asr 600 --days 30
```

**现在没退的只有一种情况**：请求已经正常开始返回（HTTP 200 已发出）之后断流。
在它之前的所有失败（上游 4xx/5xx、网络错误、超时、空响应）都会把预扣的那一次退回去——
上游失败不应该算用户用掉的额度。

## 限额、日志与隐私

- 默认每个安装 UUID 每天 50 次、每个 IP 每天 150 次、全局每天 2000 次；
  用 `.env` 调整，`0` 表示不限。
- 单次请求正文上限 2 MB，单次输出上限 2048 tokens（服务端强制）。
- 请求正文不落盘、不写日志；用量文件只保存哈希后的安装 ID / IP 和当日计数。
- `accounts.json` / `redeem-codes.json` 同样只存哈希和计数，文件权限 0600。
- 服务端只把 `messages`、`stream`、`thinking`、`temperature`、`top_p` 和限制后的
  `max_tokens` 转给上游。
- 上游错误只返回通用提示，不泄露上游账号/余额信息。
- 这是公共端点，限流不是身份认证；不要把它当私有 API 使用。
