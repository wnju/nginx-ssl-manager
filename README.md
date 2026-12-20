# Nginx 反向代理 + Let's Encrypt 证书管理脚本

一个菜单交互式的 Linux 脚本，用于快速配置 Nginx 反向代理、申请 Let's Encrypt 证书、部署自动续期，并提供站点与证书的日常管理。

---

## 功能概览

- **新增/更新站点**：一键完成 Nginx 反向代理配置 + 证书申请 + HTTPS 升级
- **查看状态**：列出所有站点、证书到期时间、续期定时器、Hook、`nginx -t` 结果
- **续期模拟测试**：`certbot renew --dry-run`，不写盘，验证续期链路
- **删除站点**：按编号删除配置，自动备份、失败回滚、可选删除证书
- **立即续期**：手动触发 `certbot renew`

---

## 环境要求

- **操作系统**：Debian / Ubuntu 或 CentOS / RHEL（自动识别包管理器）
- **权限**：必须以 `root` 身份运行
- **Nginx**：脚本会自动安装；HTTP/2 写法按版本自动适配（`>= 1.25.1` 用独立 `http2 on;`）
- **Certbot**：脚本会自动安装
- **网络**：
  - 域名 A/AAAA 记录已指向当前服务器公网 IP
  - 防火墙放行 **80** 和 **443** 端口
  - 服务器能访问 Let's Encrypt API（如在国内，需确保代理可用，见「常见问题」）

---

## 安装

### 1. 保存脚本

将脚本保存为 `nginx-ssl-manager.sh`，例如放在 `/root/` 下：

```bash
/root/nginx-ssl-manager.sh
```

### 2. 赋予执行权限

```bash
chmod +x /root/nginx-ssl-manager.sh
```

### 3. 注册快捷命令

复制到 `/usr/local/bin` 并起个短名字，之后可用 `sudo nsm` 直接运行：

```bash
install -m 755 /root/nginx-ssl-manager.sh /usr/local/bin/nsm
```

验证：

```bash
which nsm
```

> **说明**：`/usr/local/bin` 在 root 和普通用户的默认 `PATH` 中，`sudo nsm` 可直接生效。
> 不建议使用 shell `alias`，因为 `sudo` 后不会解析 alias。

如果不想移动原文件，可用软链接：

```bash
ln -sf /root/nginx-ssl-manager.sh /usr/local/bin/nsm
```

### 4. 一键安装命令（推荐）

### 直连（服务器能访问 GitHub）

**curl：**

```
curl -fsSL https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/install.sh | sudo bash
```

**wget：**

```
wget -qO- https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/install.sh | sudo bash
```

### 走代理（国内服务器，以 `ghproxy.net` 为例）

注意：**两层都要加代理前缀**——外层下载 `install.sh` 时加前缀，同时通过 `GITHUB_PROXY` 把前缀传给 `install.sh` 内部使用。

**curl：**

```
curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/install.sh | sudo env GITHUB_PROXY="https://ghproxy.net/" bash
```

**wget：**

```
wget -qO- https://ghproxy.net/https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/install.sh | sudo env GITHUB_PROXY="https://ghproxy.net/" bash
```

这里用 `sudo env GITHUB_PROXY="..." bash` 而不是 `sudo GITHUB_PROXY="..." bash`，是因为 `env` 显式设置环境变量更稳妥，不受 `sudoers` 中 `env_reset` 配置的影响。

****代理镜像****：

```text
https://ghproxy.net/

https://gh-proxy.com/

https://hub.gitmirror.com/
```

### 使用方法

以 `sudo nsm` 为例（未注册快捷命令时用 `sudo bash /root/nginx-ssl-manager.sh`）。

启动后会进入主菜单：

```text
=============================================
   Nginx 反向代理 + Let's Encrypt 证书管理
=============================================
  1) 新增/更新站点 (申请证书 + 配置反向代理)
  2) 查看站点与证书状态
  3) 续期模拟测试 (certbot renew --dry-run)
  4) 删除站点配置
  5) 立即续期 (certbot renew)
  0) 退出
=============================================
请选择操作:
```

---

### 功能 1：新增 / 更新站点

按提示依次输入：

| 输入项  | 示例                      | 说明                               |
|:---- |:----------------------- |:-------------------------------- |
| 域名   | `www.abc.com`           | 只允许字母、数字、`.`、`-`                 |
| 后端地址 | `http://127.0.0.1:8080` | 必须以 `http://` 或 `https://` 开头    |
| 证书邮箱 | `admin@example.com`     | 可留空；填写后 Let's Encrypt 会在临近过期时发提醒 |

脚本流程：

1. 检查并安装 Nginx、Certbot

2. 覆盖检测（若同名配置文件已存在）

3. **同名** `server_name` **冲突检测**（扫描 `conf.d` 与 `sites-enabled`，列出冲突文件并确认）

4. 写入 HTTP 阶段配置 → `nginx -t` → 重载

5. 用 webroot 方式申请证书（不中断现有服务）

6. 升级为 HTTPS 反向代理，`80` 端口 `301` 跳转 HTTPS

7. 部署续期 Hook（`/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh`）

8. 启用自动续期（`certbot.timer` 或 `crontab` 兜底）

完成后会输出访问地址、后端地址、配置文件路径、证书路径。

---

### 功能 2：查看状态

一次性展示以下信息：

- 所有站点配置文件及对应的 `server_name`
- 已签发证书列表及到期时间
- 自动续期定时器 / crontab / 续期 Hook
- `nginx -t` 当前结果

适合快速巡检，确认续期链路完整。

---

### 功能 3：续期模拟测试

执行 `certbot renew --dry-run`，**不写盘**，仅模拟续期流程。用于验证：

- webroot 路径与权限是否正常
- 域名解析是否仍指向本机
- 续期 Hook 是否会被触发

建议每次新增站点后都跑一次。

---

### 功能 4：删除站点配置

按编号删除 `/etc/nginx/conf.d/` 下的配置文件：

1. 列出所有配置文件及 `server_name` 供选择
2. 确认删除前自动备份为 `*.bak.YYYYMMDDHHMMSS`
3. 删除后执行 `nginx -t`
4. 若测试失败，可立即恢复备份
5. 询问是否同时删除 Let's Encrypt 证书（`certbot delete --cert-name`）

---

### 功能 5：立即续期

手动执行 `certbot renew`。适用于：

证书临近过期、想主动续期

定时器被禁用或环境变更后手动触发

> 正常情况下无需手动执行，`certbot.timer` 每天检查两次，仅在剩余不足 `30` 天时续期。

---

### 生成的配置文件

| 路径                                                      | 说明                                  |
|:------------------------------------------------------- |:----------------------------------- |
| `/etc/nginx/conf.d/<域名>.conf`                           | 站点反向代理配置（由脚本生成）                     |
| `/var/www/certbot`                                      | ACME 验证 webroot 目录                  |
| `/etc/letsencrypt/live/<域名>/`                           | 证书文件（`fullchain.pem`、`privkey.pem`） |
| `/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh` | 续期成功后的 Nginx 重载 Hook                |

---

## 证书续期机制

- Let's Encrypt 证书有效期 **90 天**

- `certbot.timer` 每天检查两次，剩余不足 30 天时自动续期

- 续期成功后触发 deploy Hook，执行 `nginx -t && systemctl reload nginx`

- 若系统没有 systemd timer，脚本会写入 crontab 兜底

**重要**：证书续期成功但浏览器仍显示旧证书，通常是 Nginx 未重载。本脚本已通过 deploy Hook 自动处理；若修改 Hook，请保留 `nginx -t && systemctl reload nginx` 且不要加 `|| true` 吞掉错误。

---

## 常见问题

### 1. `certbot` 报错 `Missing dependencies for SOCKS support`

**原因**：当前环境设置了 `all_proxy` / `ALL_PROXY` 等代理变量，`certbot` 内部的 `requests` 库尝试走 SOCKS 代理，但缺少 `PySocks`。

**解决**：

- 若**不需要代理**，清理环境变量后重试：

  ```bash
  unset all_proxy ALL_PROXY http_proxy https_proxy
  certbot renew --dry-run
  ```

- 若**需要代理**，安装 `PySocks`：

  ```bash
  apt install -y python3-pysocks
  # 若 certbot 使用独立 venv，用对应 pip：
  # /opt/certbot/bin/pip install pysocks
  ```

---

[Acme.sh 使用手册](acme.md)

[Cerbot 使用手册](cerbot.md)

[Nginx 使用手册](nginx.md)

[Let's Encrypt 介绍](Let's Encrypt.md)
