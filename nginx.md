# Nginx 日常运维最常用的命令

---



## 一、版本与编译信息

```bash
nginx -v          # 简略版本，如 nginx/1.25.3
nginx -V          # 完整版本 + 编译参数 + 模块列表（看有没有 http_ssl_module、http_v2_module 等）
```

> `-V` 输出里能看到 `--with-http_ssl_module`、`--with-http_v2_module` 是否启用，排查 HTTPS/HTTP2 问题时很有用。

---

## 二、配置测试与调试

```bash
nginx -t                              # 测试默认配置语法
nginx -t -c /etc/nginx/nginx.conf     # 测试指定配置文件
nginx -T                              # 测试并输出合并后的完整配置（含 include 展开）
nginx -T | grep -n "server_name"      # 配合 grep 定位某个配置项
```

`nginx -T` 是排查「配置到底加载了什么」的利器——之前 `conflicting server name` 警告就是用它定位的。

---

## 三、启动 / 停止 / 重载

### systemd 方式（推荐）

```bash
systemctl start nginx        # 启动
systemctl stop nginx         # 停止
systemctl restart nginx      # 重启（先停后启，会断开连接）
systemctl reload nginx       # 重载配置（平滑，不中断连接）
systemctl status nginx       # 查看运行状态
systemctl enable nginx       # 设置开机自启
systemctl disable nginx      # 取消开机自启
systemctl is-active nginx    # 是否在运行，返回 active/inactive
```

### 信号方式（等价，适合脚本里用）

```bash
nginx -s reload      # 重载配置
nginx -s stop        # 快速停止
nginx -s quit        # 优雅停止（处理完当前请求再退出）
nginx -s reopen      # 重新打开日志文件（日志切割后使用）
```

> `stop` 与 `quit` 的区别：`stop` 立即终止，`quit` 等待现有连接处理完再退出。生产环境停服优先 `quit`。

### 关键原则

**任何 reload/restart 前先 `nginx -t`**：

```bash
nginx -t && systemctl reload nginx
```

配置有语法错误时 `reload` 会失败并保留旧配置继续运行，但显式 `-t` 能让你第一时间看到报错。

---

## 四、日志查看

```bash
# 错误日志（排查 502/504/证书问题首选）
tail -f /var/log/nginx/error.log
tail -n 100 /var/log/nginx/error.log

# 访问日志
tail -f /var/log/nginx/access.log
tail -f /var/log/nginx/access.log | grep " 502 "

# systemd 日志（服务启动失败时看这个）
journalctl -u nginx -n 50 --no-pager
journalctl -u nginx -f
```

日志路径以实际 `nginx.conf` 里的 `error_log` / `access_log` 为准，部分站点会在 `server` 块里单独指定。

---

## 五、端口与进程排查

```bash
ss -tlnp | grep nginx          # 查看 Nginx 监听的端口（替代 netstat）
ss -tlnp | grep ':80\|:443'    # 只看 80/443
ps -ef | grep nginx            # 查看进程（master + worker）
pgrep -a nginx                 # 同上，更简洁
```

---

## 六、前台调试（排查启动失败）

```bash
nginx -g "daemon off;"         # 前台运行，日志直接打到终端
```

适合 systemd 启动失败、看不到错误时手动跑一次定位问题。注意先停掉已有实例，否则端口冲突。

---

## 七、常用组合速查表

| 目的                  | 命令                                                           |
| ------------------- | ------------------------------------------------------------ |
| 改完配置后安全生效           | `nginx -t && systemctl reload nginx`                         |
| 查看实际加载的完整配置         | `nginx -T`                                                   |
| 看是否启用了 SSL/HTTP2 模块 | `nginx -V 2>&1 \| grep -o 'http_ssl_module\|http_v2_module'` |
| 排查 502/504          | `tail -f /var/log/nginx/error.log`                           |
| 看谁在监听 80/443        | `ss -tlnp \| grep -E ':80\|:443'`                            |
| 平滑停服                | `nginx -s quit`                                              |
| 日志切割后重开日志           | `nginx -s reopen`                                            |
| 服务启动失败看原因           | `journalctl -u nginx -n 50 --no-pager`                       |

---

## 八、与证书续期的配合

之前脚本里部署的续期 Hook 用的就是这条核心命令：

```bash
nginx -t && systemctl reload nginx
```

证书续期成功后必须 reload，否则 Nginx 进程仍持有旧证书的文件描述符。这也是为什么 Hook 里**不能**写成 `nginx -t || true; systemctl reload nginx`——配置有问题时应该让续期 Hook 失败并暴露出来，而不是静默吞掉。


