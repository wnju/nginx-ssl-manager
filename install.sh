#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -ne 0 ]] && { echo "请使用 sudo 运行"; exit 1; }

# 允许通过环境变量指定代理前缀，默认为空（直连）
PROXY_PREFIX="${GITHUB_PROXY:-}"

RAW_BASE="https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main"
FULL_URL="${PROXY_PREFIX}${RAW_BASE}/nginx-ssl-manager.sh"

TMP="$(mktemp)"
if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$FULL_URL" -o "$TMP"
elif command -v wget >/dev/null 2>&1; then
    wget -qO "$TMP" "$FULL_URL"
else
    echo "错误：系统缺少 curl 和 wget"; exit 1
fi

install -m 755 "$TMP" /usr/local/bin/nsm
rm -f "$TMP"
echo "✅ 安装完成，运行 sudo nsm 启动"
