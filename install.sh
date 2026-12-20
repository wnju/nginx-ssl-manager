#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -ne 0 ]] && { echo "请使用 sudo 运行"; exit 1; }

URL="https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/nginx-ssl-manager.sh"
TMP="$(mktemp)"

if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$URL" -o "$TMP"
elif command -v wget >/dev/null 2>&1; then
    wget -qO "$TMP" "$URL"
else
    echo "错误：系统缺少 curl 和 wget，无法下载脚本"; exit 1
fi

install -m 755 "$TMP" /usr/local/bin/nsm
rm -f "$TMP"
echo "✅ 安装完成，运行 sudo nsm 启动"
