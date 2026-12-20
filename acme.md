# acme.sh

---

[acme.sh](http://acme.sh/) 是<mark class="b6AQX">一个用纯 Unix Shell 脚本编写的开源 ACME 客户端，用来自动申请、部署和续期免费的 HTTPS（SSL/TLS）证书</mark>。它能对接 ZeroSSL、Let's Encrypt 等证书颁发机构（CA），并内置定时任务自动续签，省去手动换证的麻烦。 

核心特点

- **轻量少依赖**：纯脚本实现，通常不需要额外装庞大的运行时环境，安装后文件主要集中在 `~/.acme.sh/`，对系统改动小。

- **支持泛域名与多种验证**：通过 DNS API 自动添加/清理 TXT 记录，适合签发 `*.example.com` 通配符证书，也支持内网或未开放 80 端口的场景。

- **自动部署与重载**：支持把证书拷贝到指定目录并触发服务重载（如 Nginx），避免续期后旧证书仍在生效。

- **多 CA 切换**：v3 起默认走 ZeroSSL，也可按需切到 Let's Encrypt 等支持的 CA。



和 Certbot 相比，`acme.sh` 最大的特点是**纯 Shell 实现、零 Python 依赖，并且内置了超过 100 家 DNS 服务商的 API**。如果你的场景是 Nginx 反向代理、需要通配符证书，或者服务器 80 端口不方便暴露，`acme.sh` 往往比 Certbot 更顺手。

---

## 一、安装：一条命令，自动注册续期任务

```bash
curl https://get.acme.sh | sh -s email=you@example.com
```

安装过程只改动 `~/.acme.sh/` 目录，**不会污染系统其他文件**，并自动创建 bash alias 和每日运行的 cron 任务。安装后建议执行 `source ~/.bashrc` 让 alias 生效。

### 关键一步：切换默认 CA

`acme.sh` 默认使用 **ZeroSSL** 而不是 Let's Encrypt。如果你希望签发 Let's Encrypt 证书，需要显式切换：

```bash
acme.sh --set-default-ca --server letsencrypt
```

可用 CA 包括 Let's Encrypt、ZeroSSL、Google Public CA、[SSL.com](https://ssl.com/) 等。

---

## 二、验证模式怎么选

`acme.sh` 支持的模式比 Certbot 更丰富，和你的 Nginx 反向代理场景直接相关的有三种。

### 模式一：Webroot（最可控，适合已有 Nginx 配置）

和 Certbot 的 webroot 完全等价：把验证文件放到网站根目录的 `.well-known/acme-challenge/` 下，由你现有的 Nginx 对外提供。**不修改 Nginx 配置，不中断服务**。

```bash
acme.sh --issue -d example.com -d www.example.com -w /var/www/html
```

前提是 Nginx 中有一个 `location ^~ /.well-known/acme-challenge/` 指向该 webroot，且**不能被 301 强制跳转拦截**。如果站点做了全站 HTTPS 跳转，验证路径必须单独放行。

### 模式二：Nginx 模式（免指定 webroot，但需要 root）

```bash
acme.sh --issue --nginx -d example.com -d www.example.com
```

`acme.sh` 会**临时修改 Nginx 配置**完成验证，验证结束后**自动恢复原状**。好处是不用手动配 webroot；代价是需要 root/sudo 权限，且验证期间会短暂触碰 Nginx 配置。它**不会帮你写入 SSL 配置**，HTTPS 的 server 块仍需自己维护。

### 模式三：DNS 模式（通配符证书的唯一选择）

HTTP-01 验证**无法签发通配符证书**，`*.example.com` 只能走 DNS-01。`acme.sh` 的优势在这里最突出：它内置了阿里云、腾讯云、Cloudflare、DNSPod、AWS Route53 等大量服务商的 API，**自动添加和清理 TXT 记录**，无需手动干预。

以阿里云为例，先导出 API 凭据（建议使用**仅授权 DNS 权限的子账号**，不要用主账号）：

```bash
export Ali_Key="你的AccessKeyId"
export Ali_Secret="你的AccessKeySecret"
acme.sh --issue --dns dns_ali -d example.com -d '*.example.com'
```

Cloudflare 同理，使用 `CF_Token` 或 `CF_Key`/`CF_Email`，验证方式参数为 `--dns dns_cf`。DNS 模式的另一个实用场景：**服务器在内网、80 端口不可达，或防火墙不放行 80 端口时，依然可以完成续期**。

---

## 三、证书安装到 Nginx：不要让 acme.sh 改你的配置

`--issue` 只负责**签发**，证书文件在 `~/.acme.sh/` 下的内部目录里。**推荐做法是用 `--install-cert` 把证书复制到 Nginx 使用的固定路径**，并同时配置 reload 命令：

```
acme.sh --install-cert -d example.com \
  --key-file       /etc/nginx/ssl/example.com.key \
  --fullchain-file /etc/nginx/ssl/example.com.crt \
  --reloadcmd      "systemctl reload nginx"
```

几个要点：

- **用 `--fullchain-file` 而不是 `--cert-file`**，否则证书链不完整，部分客户端会报错。

- **`--reloadcmd` 必须写 `reload`，不要写 `restart`**。`reload` 平滑加载新证书，`restart` 会瞬断连接，每次续期都会造成一次不必要的服务中断。

- `--install-cert` 会把**安装路径和 reload 命令记录到证书配置中**，后续自动续期时会自动复用这套部署逻辑，不需要你在 cron 里重复写。

之后在 Nginx 的 HTTPS server 块中引用固定路径即可：

```nginx
ssl_certificate     /etc/nginx/ssl/example.com.crt;
ssl_certificate_key /etc/nginx/ssl/example.com.key;
```

---

## 四、自动续期：机制与验证

`acme.sh` 安装时**已经自动写入 cron**，每天执行 `--cron`，检查所有证书，剩余有效期**不足约 30 天时自动续期**，续期成功后自动执行 `--install-cert` 时记录的 `--reloadcmd`。

验证续期链路：

```bash
# 确认 cron 存在
crontab -l | grep acme

# 查看所有证书及下次续期时间
acme.sh --list
```

如果 cron 被误删或迁移服务器，重新注册：

```bash
acme.sh --install-cronjob
```

手动触发一次续期检查（不强制）：

```bash
acme.sh --cron
```

---

## 五、常用命令速查

| 目的               | 命令                                                                                                               |
| ---------------- | ---------------------------------------------------------------------------------------------------------------- |
| 安装               | `curl https://get.acme.sh \| sh -s email=you@example.com`                                                        |
| 切换 Let's Encrypt | `acme.sh --set-default-ca --server letsencrypt`                                                                  |
| webroot 签发       | `acme.sh --issue -d example.com -w /var/www/html`                                                                |
| Nginx 模式签发       | `acme.sh --issue --nginx -d example.com`                                                                         |
| DNS 签发通配符        | `acme.sh --issue --dns dns_ali -d example.com -d '*.example.com'`                                                |
| 安装证书并 reload     | `acme.sh --install-cert -d example.com --key-file ... --fullchain-file ... --reloadcmd "systemctl reload nginx"` |
| 查看证书列表           | `acme.sh --list`                                                                                                 |
| 手动触发续期           | `acme.sh --cron`                                                                                                 |
| 重新注册 cron        | `acme.sh --install-cronjob`                                                                                      |
| 强制续期（慎用）         | `acme.sh --renew -d example.com --force`                                                                         |
| 撤销证书             | `acme.sh --revoke -d example.com`                                                                                |

---

## 六、和 Certbot 的关键差异（结合你的场景）

| 维度         | Certbot              | acme.sh                              |
| ---------- | -------------------- | ------------------------------------ |
| 实现语言       | Python               | 纯 Shell，零依赖                          |
| 默认 CA      | Let's Encrypt        | **ZeroSSL**（需手动切换）                   |
| DNS API    | 需额外安装插件              | **内置 100+ 服务商**                      |
| 通配符        | 需 DNS 插件             | 原生支持，配置更直接                           |
| Nginx 配置修改 | `--nginx` 会写入 SSL 配置 | Nginx 模式只临时验证，**不写 SSL 配置**          |
| 续期后部署      | deploy hook          | **`--install-cert --reloadcmd` 一体化** |

**一个容易忽略的静默失败风险**：Cron 的执行环境极简，可能缺少 `nginx`、`systemctl` 等命令的 PATH，导致 `--reloadcmd` 静默失败。`--reloadcmd` 中建议使用**绝对路径**，或写成 `systemctl reload nginx` 而非依赖 PATH 的裸 `nginx -s reload`。续期成功后，仍建议用 `openssl s_client` 对比线上与磁盘证书的到期时间，确认 reload 确实生效。

---

> **给你的建议**：你之前已经用 Certbot 搭好了自动续期链路，如果当前运行正常，**不必为了切换而切换**。只有当你遇到「80 端口无法暴露」「需要通配符证书」「大量域名需要 DNS 自动验证」这几个场景时，`acme.sh` 的 DNS API 能力才真正体现出不可替代的价值。
