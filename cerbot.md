#Cerbot

---

[Certbot](https://certbot.eff.org/) 是一款由电子前沿基金会（EFF）开发的免费开源命令行工具，用来自动申请、部署和续期由 Let's Encrypt 提供的免费 SSL/TLS 证书，帮网站轻松开启 HTTPS 加密。 [[1](https://certbot.openssl.ac.cn/pages/about), [2](https://certbot.eff.org/), [3](https://www.runoob.com/http/ssl-certbot.html)]

核心特点

- **自动签发与续期**：Let's Encrypt 证书有效期为 90 天，Certbot 可以自动验证域名所有权并在到期前自动续签，不用手动折腾。 

- **支持多种服务器与验证方式**：支持 Nginx、Apache、HAProxy 等常见 Web 服务器，也支持通配符证书（通过 DNS 验证）。

- **完全免费**：搭配 Let's Encrypt 证书使用，无需购买商业证书。

---

## 一、安装与验证

Debian/Ubuntu 上直接用发行版自带的包，不要从第三方站点拉安装脚本：

```bash
sudo apt install certbot python3-certbot-nginx
certbot --version
```

`python3-certbot-nginx` 不是可选项：它让 Certbot 能直接读写 Nginx 配置。如果你坚持只用 webroot 模式、不让 Certbot 碰配置，也可以只装 `certbot`，但 Nginx 的 ACME 验证路径需要自己维护。

---

## 二、核心子命令总览

Certbot 的用法是 `certbot [子命令] [选项]`。最常用的子命令如下：

| 子命令            | 作用                                    |
| -------------- | ------------------------------------- |
| `certonly`     | 只签发/续期证书，**不修改** Web 服务器配置            |
| `renew`        | 续期所有**临近到期**的证书                       |
| `certificates` | 列出 Certbot 管理的所有证书                    |
| `revoke`       | 撤销证书（需 `--cert-name` 或 `--cert-path`） |
| `delete`       | 删除证书文件及相关配置（需 `--cert-name`）          |
| `reconfigure`  | 更新已有证书的配置（如增删域名、换验证方式）                |

不指定子命令时，`certbot -d example.com` 的默认行为是**获取并安装**证书，它会尝试自动改 Nginx/Apache 配置。

---

## 三、申请证书：四种方式怎么选

### 3.1 webroot（你脚本用的方式，最推荐用于已有 Nginx 配置）

Certbot 把验证文件写入 Web 根目录下的 `.well-known/acme-challenge/`，由你**现有的 Nginx** 对外提供，验证完成后自动删除。全程不碰 Nginx 配置，不中断服务。

```bash
sudo certbot certonly --webroot -w /var/www/certbot \
  -d example.com -d www.example.com
```

前提：Nginx 中必须有对应的 location，让 `/.well-known/acme-challenge/` 能命中 webroot 目录：

```nginx
location ^~ /.well-known/acme-challenge/ {
    root /var/www/certbot;
}
```

### 3.2 `--nginx`（全自动，适合新站点）

Certbot 直接与 Nginx 通信：临时改写配置完成验证，签发后自动写入 SSL 配置并 reload。

```bash
sudo certbot --nginx -d example.com -d www.example.com
```

缺点是**会改你的 Nginx 配置**。如果站点配置已经手工精心调整过，webroot 更可控。`--nginx` 也支持回滚：`certbot --nginx rollback`。

### 3.3 `--standalone`（80 端口空闲时可用）

Certbot 自己临时起一个 80 端口服务完成验证。**必须停掉占用 80 端口的 Nginx**，否则绑定失败。适合新机器第一次上 HTTPS、还没有 Nginx 配置的场景。

### 3.4 DNS 插件（通配符证书的唯一选择）

HTTP-01 验证**无法签发通配符证书**（`*.example.com`），因为通配符只能通过 DNS-01 验证。DNS 插件不在默认安装包里，需要单独安装（如 `python3-certbot-dns-cloudflare`），然后用对应插件的凭据文件申请。

```bash
sudo certbot certonly --dns-cloudflare \
  --dns-cloudflare-credentials ~/.secrets/certbot/cloudflare.ini \
  -d example.com -d "*.example.com"
```

### 3.5 `--manual`：能用，但**不推荐用于需要自动续期的场景**

`--manual` 需要你手工在另一台机器上放置验证文件或 TXT 记录。关键限制：**用 `--manual` 创建的证书默认不支持自动续期**，除非配合 `--manual-auth-hook` 脚本把验证步骤自动化。能用 webroot 或 DNS 插件，就不要用 manual。

---

## 四、自动续期：机制、定时器与 Hook

### 4.1 `renew` 的阈值行为

`renew` 只对**剩余有效期小于阈值**的证书执行续签。Certbot 4.0.0 之前这个阈值固定为 **30 天**；4.0.0 及以后阈值可能随证书有效期调整，但核心逻辑不变：**每天跑 `renew` 是安全的**，不会每天真正续期。Let's Encrypt 证书有效期 90 天，所以自动续期是唯一现实的做法。

### 4.2 systemd timer（Debian 包默认自带）

```bash
systemctl list-timers --all | grep certbot
```

正常会看到 `certbot.timer`，每日触发两次。如果 timer 不存在或未启用：

```
sudo systemctl enable --now certbot.timer
```

### 4.3 cron 兜底

没有 systemd timer 的环境可以写 cron：

```
0 3 * * * /usr/bin/certbot renew --quiet --deploy-hook "systemctl reload nginx"
```

`--quiet` 只输出错误，适合 cron；`--deploy-hook` 只在**真正续期成功后**触发，避免每天无意义 reload。

### 4.4 Hook 类型与关键区别

| Hook            | 触发时机            | 典型用途                |
| --------------- | --------------- | ------------------- |
| `--pre-hook`    | 续期**前**         | 停服务、释放 80 端口        |
| `--post-hook`   | 续期**后**（无论成功失败） | 恢复服务                |
| `--deploy-hook` | **仅续期成功**后      | reload Nginx / 部署证书 |

**核心原则**：重载 Web 服务一定要用 `--deploy-hook`，不要用 `--post-hook`。证书没有实际续期时，reload 是多余的；用 `--post-hook` 会导致每天重启一次服务。

你之前脚本里放在 `/etc/letsencrypt/renewal-hooks/deploy/` 下的脚本，属于**全局 deploy hook**，所有证书续期成功都会触发，效果等价于命令行 `--deploy-hook`，且不需要在 cron 里重复写。

---

## 五、证书查看、撤销与删除

### 5.1 查看

```bash
sudo certbot certificates
```

输出包含 Certificate Name、Domains、Expiry Date、证书路径。**后续所有 `--cert-name` 操作都依赖这里的名字**。

### 5.2 撤销 vs 删除

撤销（`revoke`）是告诉 CA 这张证书不再使用；删除（`delete`）是清理本地 Certbot 管理的文件。

```bash
# 撤销
sudo certbot revoke --cert-name example.com
# 或按路径
sudo certbot revoke --cert-path /etc/letsencrypt/live/example.com/cert.pem

# 删除本地证书及配置
sudo certbot delete --cert-name example.com
```

**不要手动删除 `/etc/letsencrypt/` 下的文件**，否则 Certbot 的状态会不一致。如果私钥没有泄露，撤销不是强制要求，但撤销后 CA 不会再发送到期提醒。

### 5.3 改域名 / 合并证书

想给已有证书追加域名，用 `--expand` 或 `reconfigure`，不要直接新建一张同名证书：

```bash
sudo certbot certonly --webroot -w /var/www/certbot \
  --cert-name example.com --expand \
  -d example.com -d www.example.com -d api.example.com
```

---

## 六、测试：`--dry-run` 与 staging

**任何时候改完验证路径、Hook 或续期配置，先跑 dry-run**：

```bash
sudo certbot renew --dry-run
```

它会走完整的 ACME 流程，但**不替换磁盘上的真实证书**，用来验证 webroot 可达性、Hook 是否正常。`--test-cert` 则用于申请一张**测试证书**（同样不写正式证书），适合在正式申请前确认整个流程。

注意速率限制：**每个域名每周最多申请 5 张重复证书**。测试时用 `--dry-run` 或 `--test-cert`，不要拿正式域名反复折腾。

---

## 七、常见问题排查（结合你踩过的坑）

### 7.1 `Missing dependencies for SOCKS support`

原因：环境里残留了 `all_proxy` / `ALL_PROXY` 等代理变量，`certbot` 内部的 Python `requests` 尝试走 SOCKS 代理但缺少 `PySocks`。

不需要代理时，清掉变量即可：

```bash
unset all_proxy ALL_PROXY http_proxy https_proxy
```

确实需要 SOCKS 代理时安装 `PySocks`：`apt install python3-pysocks`，或对 certbot 实际使用的 Python 执行 `pip install pysocks`。

### 7.2 webroot 校验返回 404，续期失败

最常见的原因是 **80 端口被 301 强制跳转到 HTTPS**，ACME 验证请求被重定向后拿到 404。Nginx 中必须给验证路径放行，且放在跳转规则之前：

```nginx
location ^~ /.well-known/acme-challenge/ {
    root /var/www/certbot;
    default_type "text/plain";
}
location / {
    return 301 https://$host$request_uri;
}
```

另外，如果前面有 CDN，需要确认 CDN 对 `/.well-known/` 路径**不缓存、不拦截**。

### 7.3 续期成功了，浏览器还是旧证书

磁盘上的 `fullchain.pem` 已更新，但 Nginx worker 仍持有旧证书的文件描述符。用以下命令对比线上与磁盘的到期时间：

```bash
echo | openssl s_client -connect example.com:443 -servername example.com 2>/dev/null \
  | openssl x509 -noout -dates
```

如果与 `/etc/letsencrypt/live/example.com/fullchain.pem` 的日期不一致，就是没有 reload。检查 deploy hook 是否存在且可执行：

```bash
ls -l /etc/letsencrypt/renewal-hooks/deploy/
```

Hook 里应保留 `nginx -t && systemctl reload nginx`，且**不要加 `|| true`**，否则配置错误会被静默吞掉。

### 7.4 `renew` 提示“没有需要续期的证书”

这不是错误。说明所有证书剩余有效期都大于阈值，Certbot 不会做任何事。如果你确实想强制续期（比如测试），用：

```
sudo certbot renew --force-renewal
```

但**不要在 cron 里使用 `--force-renewal`**，会迅速撞上速率限制。

---

## 八、速查表

| 目的          | 命令                                                                            |
| ----------- | ----------------------------------------------------------------------------- |
| 查看所有证书      | `certbot certificates`                                                        |
| webroot 申请  | `certbot certonly --webroot -w /var/www/certbot -d example.com`               |
| Nginx 全自动申请 | `certbot --nginx -d example.com`                                              |
| 测试续期链路      | `certbot renew --dry-run`                                                     |
| 手动续期        | `certbot renew`                                                               |
| 强制续期        | `certbot renew --force-renewal`                                               |
| 查看 timer    | `systemctl list-timers --all \| grep certbot`                                 |
| 查看证书到期      | `openssl x509 -enddate -noout -in /etc/letsencrypt/live/example.com/cert.pem` |
| 撤销证书        | `certbot revoke --cert-name example.com`                                      |
| 删除证书        | `certbot delete --cert-name example.com`                                      |
| 调试日志        | `tail -f /var/log/letsencrypt/letsencrypt.log`                                |

脚本中已经把这套流程封装成了菜单操作；上面这些原生命令主要用于排障、手动干预，以及理解脚本背后到底在做什么。
