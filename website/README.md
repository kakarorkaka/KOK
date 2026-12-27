# KoK 官网（静态页）

单文件静态站：`index.html`。无构建步骤、无外部依赖、无统计脚本，
不向任何第三方请求资源（字体用系统字体栈）。

## 本地预览

```bash
open website/index.html          # 直接用浏览器打开
```

## 部署到 openvoice.top

### 现状（2026-12-28 已在服务器上核实）

- `openvoice.top` / `www.openvoice.top` 的 DNS 已经指向 `119.29.76.84`。
- 这台机器上 nginx 已有 `openvoice.top` 的 Let's Encrypt 证书（覆盖 apex 与 www，到 2027-03-16），
  配置文件在 `/etc/nginx/sites-available/openvoice.conf`。
- **现在返回 404 的原因**：那份配置把 `location /` 反代到了 `127.0.0.1:8080`——
  8080 是 `kaikou-account-api`（它自己用的是 `http://119.29.76.84/kaikou-account`，不依赖本域名）。
  所以不用动 DNS、不用重签证书、也不用碰 `api.openvoice.top`；只要把 `openvoice.conf`
  换成静态站点即可。

已备好的配置：[`server/nginx.openvoice.top.conf`](../server/nginx.openvoice.top.conf)。

### 五步部署

下面的命令在仓库根目录执行；SSH 用现成的 `kaikou_deploy_ed25519` 密钥，`ubuntu` 用户免密 sudo。

**1）上传静态文件**

```bash
ssh -i ~/.ssh/kaikou_deploy_ed25519 ubuntu@119.29.76.84 'sudo mkdir -p /var/www/kok-site'
rsync -avz --delete -e "ssh -i ~/.ssh/kaikou_deploy_ed25519" website/ ubuntu@119.29.76.84:/tmp/kok-site/
ssh -i ~/.ssh/kaikou_deploy_ed25519 ubuntu@119.29.76.84 \
  'sudo rsync -a --delete /tmp/kok-site/ /var/www/kok-site/ && sudo chown -R root:root /var/www/kok-site && sudo chmod -R a+rX /var/www/kok-site'
```

**2）备份旧配置，换上新配置**

```bash
scp -i ~/.ssh/kaikou_deploy_ed25519 server/nginx.openvoice.top.conf ubuntu@119.29.76.84:/tmp/openvoice.conf
ssh -i ~/.ssh/kaikou_deploy_ed25519 ubuntu@119.29.76.84 \
  'sudo cp /etc/nginx/sites-available/openvoice.conf /etc/nginx/sites-available/openvoice.conf.bak-$(date +%F) && sudo cp /tmp/openvoice.conf /etc/nginx/sites-available/openvoice.conf'
```

**3）检查并重载**

```bash
ssh -i ~/.ssh/kaikou_deploy_ed25519 ubuntu@119.29.76.84 'sudo nginx -t && sudo systemctl reload nginx'
```

**4）验证**

```bash
curl -sSI https://openvoice.top/ | head -1                       # 期望 HTTP/2 200
curl -sS https://openvoice.top/ | grep -o '<title>[^<]*</title>'  # 期望 KoK — 选中就译…
curl -sSI https://www.openvoice.top/ | head -1                   # 期望 301 → openvoice.top
curl -sS https://api.openvoice.top/healthz                       # 期望 {"ok":true,...}
curl -sSI https://openvoice.top/landing/bilingual-reply.html | head -1   # 期望 200
```

**5）出问题怎么回滚**

```bash
ssh -i ~/.ssh/kaikou_deploy_ed25519 ubuntu@119.29.76.84 \
  'sudo cp /etc/nginx/sites-available/openvoice.conf.bak-<日期> /etc/nginx/sites-available/openvoice.conf && sudo nginx -t && sudo systemctl reload nginx'
```

### 备选：CDN / GitHub Pages

如果以后不走这台机器，把 `website/` 作为 GitHub Pages 根目录再把域名解析指过去即可。
但当前这条链路已经可用，换托管没有收益。

## 上线前必须核对

- [ ] 下载按钮指向的 Releases 页面可访问，且最新 DMG 已公证
- [ ] 页面上的每一条功能描述都与当前版本一致（改版后要回来核对）
- [ ] 价格区在 Pro 真正上线时同步更新
- [ ] 页脚 ICP 备案号与域名一致（粤ICP备2026216163号-1）
- [ ] 「你的内容去了哪里」在隐私策略变化时同步更新（例如将来加了授权式统计）

## 页面里刻意没有的东西

- 没有统计脚本、没有第三方字体：打开官网本身不该被第三方看到。
- 没有「即将推出」的空洞承诺：只写了当前版本真实可用的能力。
- 没有夸张对比：没有写「比 X 快 N 倍」这类无法验证的说法。
