#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -ne 0 ]] && { echo "请使用 sudo 运行"; exit 1; }
URL="https://raw.githubusercontent.com/wnju/nginx-ssl-manager/refs/heads/main/nginx-ssl-manager.sh"
curl -fsSL "$URL" -o /usr/local/bin/nsm
chmod +x /usr/local/bin/nsm
echo "✅ 安装完成，运行 sudo nsm 启动"
