#!/usr/bin/env bash
# ============================================================
# Nginx 反向代理 + Let's Encrypt 证书管理（菜单交互式）
# 用法: sudo bash nginx-ssl-manager.sh
# ============================================================

set -uo pipefail

# 清理可能残留的代理环境变量，避免 certbot 因缺 PySocks 报错
unset all_proxy ALL_PROXY http_proxy https_proxy HTTP_PROXY HTTPS_PROXY 2>/dev/null || true

# ---- 全局配置 ----
WEBROOT="/var/www/certbot"
NGINX_CONF_DIR="/etc/nginx/conf.d"
SITES_ENABLED="/etc/nginx/sites-enabled"
HOOK_DIR="/etc/letsencrypt/renewal-hooks/deploy"

# ---- 颜色 ----
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

info() { echo -e "${BLUE}[INFO]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()  { echo -e "${RED}[ERR]${NC} $*" >&2; }

# ---- 权限检查 ----
if [[ $EUID -ne 0 ]]; then
    err "请以 root 身份运行本脚本"
    exit 1
fi

# ============================================================
# 辅助函数
# ============================================================

nginx_reload() {
    if systemctl is-active --quiet nginx 2>/dev/null; then
        systemctl reload nginx
    else
        systemctl start nginx
        systemctl enable nginx >/dev/null 2>&1 || true
    fi
}

nginx_version() {
    nginx -v 2>&1 | sed -n 's#.*nginx/\([0-9.]\+\).*#\1#p'
}

# Nginx >= 1.25.1 用 "http2 on;" 独立指令，否则用 "listen 443 ssl http2;"
nginx_supports_http2_directive() {
    local ver maj min pat
    ver=$(nginx_version)
    [[ -z "$ver" ]] && return 1
    IFS=. read -r maj min pat <<< "$ver"
    maj=${maj:-0}; min=${min:-0}; pat=${pat:-0}
    (( maj > 1 )) && return 0
    (( maj == 1 && min > 25 )) && return 0
    (( maj == 1 && min == 25 && pat >= 1 )) && return 0
    return 1
}

https_listen_block() {
    if nginx_supports_http2_directive; then
        printf '    listen 443 ssl;\n    http2 on;\n'
    else
        printf '    listen 443 ssl http2;\n'
    fi
}

detect_pkg_mgr() {
    if [[ -f /etc/debian_version ]]; then
        echo "apt"
    elif [[ -f /etc/redhat-release ]]; then
        echo "yum"
    else
        echo ""
    fi
}

install_dependencies() {
    local pkg_mgr
    pkg_mgr=$(detect_pkg_mgr)
    if [[ -z "$pkg_mgr" ]]; then
        err "不支持的发行版，请手动安装 nginx 与 certbot"
        return 1
    fi

    if command -v nginx >/dev/null 2>&1 && command -v certbot >/dev/null 2>&1; then
        ok "Nginx 与 Certbot 已安装"
        return 0
    fi

    info "安装 Nginx 与 Certbot..."
    if [[ "$pkg_mgr" == "apt" ]]; then
        apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx certbot python3-certbot-nginx
    else
        yum install -y -q epel-release || true
        if grep -q "CentOS Linux 7" /etc/redhat-release 2>/dev/null; then
            yum install -y -q nginx certbot python2-certbot-nginx
        else
            yum install -y -q nginx certbot python3-certbot-nginx
        fi
    fi
    ok "依赖安装完成"
}

# 精确判断某个域名是否已在某配置文件中作为 server_name 出现
file_declares_domain() {
    local file="$1" domain="$2"
    awk -v d="$domain" '
        /^[[:space:]]*server_name[[:space:]]/ {
            gsub(/;/, "")
            for (i = 2; i <= NF; i++)
                if ($i == d) { found = 1; exit }
        }
        END { exit !found }
    ' "$file" 2>/dev/null
}

# ============================================================
# 功能 1：新增/更新站点
# ============================================================

cmd_setup() {
    local domain backend email

    read -rp "请输入域名 (如 qt.tomtalk.top): " domain
    domain="${domain//[[:space:]]/}"
    [[ -z "$domain" ]] && { err "域名不能为空"; return 1; }
    if [[ ! "$domain" =~ ^[a-zA-Z0-9.-]+$ ]]; then
        err "域名格式不正确"
        return 1
    fi

    read -rp "请输入后端地址 (如 http://127.0.0.1:8080): " backend
    backend="${backend//[[:space:]]/}"
    [[ -z "$backend" ]] && { err "后端地址不能为空"; return 1; }
    if [[ ! "$backend" =~ ^https?:// ]]; then
        err "后端地址应以 http:// 或 https:// 开头"
        return 1
    fi

    read -rp "证书邮箱 (用于到期提醒，可留空): " email
    email="${email//[[:space:]]/}"

    install_dependencies || return 1

    mkdir -p "$WEBROOT"
    chown -R www-data:www-data "$WEBROOT" 2>/dev/null || \
    chown -R nginx:nginx "$WEBROOT" 2>/dev/null || true

    local conf_file="${NGINX_CONF_DIR}/${domain}.conf"

    # 覆盖检测
    if [[ -f "$conf_file" ]]; then
        warn "已存在配置文件: $conf_file"
        read -rp "是否覆盖? [y/N]: " ans
        case "$ans" in
            y|Y|yes|YES) ;;
            *) info "已取消"; return 0 ;;
        esac
    fi

    # 同名 server_name 冲突检测（扫描 conf.d 与 sites-enabled）
    local conflict_files=() f
    for f in "$NGINX_CONF_DIR"/*.conf; do
        [[ -e "$f" ]] || continue
        [[ "$f" == "$conf_file" ]] && continue
        if file_declares_domain "$f" "$domain"; then
            conflict_files+=("$f")
        fi
    done
    if [[ -d "$SITES_ENABLED" ]]; then
        for f in "$SITES_ENABLED"/*; do
            [[ -e "$f" ]] || continue
            [[ -L "$f" ]] && f=$(readlink -f "$f")
            if file_declares_domain "$f" "$domain"; then
                conflict_files+=("$f")
            fi
        done
    fi

    if (( ${#conflict_files[@]} > 0 )); then
        warn "以下文件也声明了 server_name ${domain}，可能导致 conflicting server name 警告:"
        printf '  %s\n' "${conflict_files[@]}"
        read -rp "是否继续? [y/N]: " ans
        case "$ans" in
            y|Y|yes|YES) ;;
            *) info "已取消"; return 0 ;;
        esac
    fi

    # ---- 阶段 1：HTTP 临时配置 ----
    info "写入 HTTP 阶段配置 (供证书验证)..."
    cat > "$conf_file" <<EOF
# 该文件由 nginx-ssl-manager.sh 生成
server {
    listen 80;
    server_name ${domain};

    location ^~ /.well-known/acme-challenge/ {
        root ${WEBROOT};
    }

    location / {
        proxy_pass ${backend};
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        client_max_body_size 20m;
        proxy_read_timeout 60s;
    }
}
EOF

    if ! nginx -t; then
        err "Nginx 配置测试失败，已中止"
        return 1
    fi
    nginx_reload

    # ---- 阶段 2：申请证书 ----
    info "申请 Let's Encrypt 证书..."
    local -a args=(certonly --webroot -w "$WEBROOT" -d "$domain"
                   --non-interactive --agree-tos --no-eff-email)
    if [[ -n "$email" ]]; then
        args+=(--email "$email")
    else
        args+=(--register-unsafely-without-email)
    fi

    if ! certbot "${args[@]}"; then
        err "证书申请失败，请检查域名解析与 80 端口可达性"
        return 1
    fi

    local ssl_dir="/etc/letsencrypt/live/${domain}"
    if [[ ! -f "${ssl_dir}/fullchain.pem" ]]; then
        err "证书文件未生成: ${ssl_dir}/fullchain.pem"
        return 1
    fi

    # ---- 阶段 3：升级为 HTTPS ----
    info "升级为 HTTPS 反向代理配置..."
    local listen_block
    listen_block=$(https_listen_block)

    cat > "$conf_file" <<EOF
# HTTPS 反向代理（由 nginx-ssl-manager.sh 生成）
server {
    listen 80;
    server_name ${domain};

    location ^~ /.well-known/acme-challenge/ {
        root ${WEBROOT};
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
${listen_block}
    server_name ${domain};

    ssl_certificate     ${ssl_dir}/fullchain.pem;
    ssl_certificate_key ${ssl_dir}/privkey.pem;
    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;

    client_max_body_size 20m;

    location / {
        proxy_pass ${backend};
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 60s;
    }
}
EOF

    if ! nginx -t; then
        err "HTTPS 配置测试失败"
        return 1
    fi
    nginx_reload

    # ---- 部署续期 Hook ----
    mkdir -p "$HOOK_DIR"
    cat > "${HOOK_DIR}/reload-nginx.sh" <<'HOOK'
#!/bin/sh
set -e
nginx -t && systemctl reload nginx
HOOK
    chmod +x "${HOOK_DIR}/reload-nginx.sh"
    ok "已部署续期 Hook: ${HOOK_DIR}/reload-nginx.sh"

    # ---- 启用自动续期定时器 ----
    if systemctl list-unit-files 2>/dev/null | grep -q '^certbot\.timer'; then
        systemctl enable --now certbot.timer >/dev/null 2>&1 || true
        ok "已启用 certbot.timer"
    else
        if ! crontab -l 2>/dev/null | grep -q 'certbot renew'; then
            (crontab -l 2>/dev/null; echo "0 3 * * * /usr/bin/certbot renew --quiet") | crontab -
            ok "已写入 crontab 续期任务"
        else
            ok "crontab 中已存在续期任务"
        fi
    fi

    echo
    ok "配置完成！"
    echo "  访问地址:   https://${domain}"
    echo "  反向代理至: ${backend}"
    echo "  配置文件:   ${conf_file}"
    echo "  证书路径:   ${ssl_dir}"
}

# ============================================================
# 功能 2：查看状态
# ============================================================

cmd_status() {
    echo
    echo "========== 反向代理配置 =========="
    local found=0 f
    for f in "$NGINX_CONF_DIR"/*.conf; do
        [[ -e "$f" ]] || continue
        found=1
        local sn
        sn=$(awk '/^[[:space:]]*server_name[[:space:]]/{gsub(/;/,""); printf "%s ", $2}' "$f" 2>/dev/null | xargs)
        printf "  %-30s  ->  %s\n" "$(basename "$f")" "${sn:-未知}"
    done
    (( found == 0 )) && echo "  (无)"

    echo
    echo "========== 已签发证书 =========="
    if command -v certbot >/dev/null 2>&1; then
        certbot certificates 2>/dev/null | grep -E 'Certificate Name:|Domains:|Expiry Date:' | \
            sed 's/^/  /' || echo "  (无证书)"
    else
        echo "  (certbot 未安装)"
    fi

    echo
    echo "========== 自动续期 =========="
    if systemctl list-timers --all 2>/dev/null | grep -qi certbot; then
        systemctl list-timers --all 2>/dev/null | grep -i certbot | sed 's/^/  /'
    else
        echo "  未发现 certbot.timer"
    fi
    if crontab -l 2>/dev/null | grep -q certbot; then
        echo "  crontab:"
        crontab -l 2>/dev/null | grep certbot | sed 's/^/    /'
    fi
    echo "  续期 Hook:"
    if [[ -d "$HOOK_DIR" ]]; then
        ls -1 "$HOOK_DIR" 2>/dev/null | sed 's/^/    /'
        [[ -z "$(ls -A "$HOOK_DIR" 2>/dev/null)" ]] && echo "    (空)"
    else
        echo "    (未创建)"
    fi

    echo
    echo "========== Nginx 配置测试 =========="
    nginx -t 2>&1 | sed 's/^/  /'
}

# ============================================================
# 功能 3：续期测试
# ============================================================

cmd_renew_test() {
    info "执行 dry-run 续期测试 (不写盘)..."
    if certbot renew --dry-run; then
        ok "dry-run 测试通过"
    else
        err "dry-run 测试失败，请查看上方输出"
    fi
}

# ============================================================
# 功能 4：删除站点
# ============================================================

cmd_remove() {
    echo
    echo "========== 现有站点配置 =========="
    local -a files=()
    local i=1 f
    for f in "$NGINX_CONF_DIR"/*.conf; do
        [[ -e "$f" ]] || continue
        files+=("$f")
        local sn
        sn=$(awk '/^[[:space:]]*server_name[[:space:]]/{gsub(/;/,""); printf "%s ", $2}' "$f" 2>/dev/null | xargs)
        printf "  [%d] %-30s  (%s)\n" "$i" "$(basename "$f")" "${sn:-未知}"
        ((i++))
    done
    if (( ${#files[@]} == 0 )); then
        info "没有可删除的配置文件"
        return 0
    fi

    read -rp "请输入要删除的编号 (0 取消): " idx
    [[ "$idx" == "0" || -z "$idx" ]] && return 0
    if ! [[ "$idx" =~ ^[0-9]+$ ]] || (( idx < 1 || idx > ${#files[@]} )); then
        err "无效编号"
        return 1
    fi

    local target="${files[$((idx-1))]}"
    local domain
    domain=$(basename "$target" .conf)

    read -rp "确认删除 ${target} ? [y/N]: " ans
    case "$ans" in
        y|Y|yes|YES) ;;
        *) info "已取消"; return 0 ;;
    esac

    local backup="${target}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$target" "$backup"
    rm -f "$target"
    info "已删除（备份于 ${backup}）"

    if nginx -t 2>/dev/null; then
        nginx_reload
        ok "Nginx 已重载"
    else
        err "Nginx 配置测试失败"
        read -rp "是否恢复配置? [y/N]: " ans
        case "$ans" in
            y|Y|yes|YES)
                mv "$backup" "$target"
                nginx_reload
                info "已恢复"
                return 1
                ;;
            *) return 1 ;;
        esac
    fi

    # 询问是否删除证书
    if [[ -d "/etc/letsencrypt/live/${domain}" ]]; then
        read -rp "是否同时删除 Let's Encrypt 证书 (${domain})? [y/N]: " ans
        case "$ans" in
            y|Y|yes|YES)
                if certbot delete --cert-name "$domain" --non-interactive 2>/dev/null; then
                    ok "已删除证书"
                else
                    warn "自动删除证书失败，可手动执行: certbot delete --cert-name ${domain}"
                fi
                ;;
        esac
    fi
}

# ============================================================
# 功能 5：手动续期
# ============================================================

cmd_renew_now() {
    info "执行 certbot renew ..."
    if certbot renew; then
        ok "续期完成"
    else
        err "续期失败"
    fi
}

# ============================================================
# 主菜单
# ============================================================

show_menu() {
    echo
    echo -e "${CYAN}=============================================${NC}"
    echo -e "${CYAN}   Nginx 反向代理 + Let's Encrypt 证书管理${NC}"
    echo -e "${CYAN}=============================================${NC}"
    echo "  1) 新增/更新站点 (申请证书 + 配置反向代理)"
    echo "  2) 查看站点与证书状态"
    echo "  3) 续期模拟测试 (certbot renew --dry-run)"
    echo "  4) 删除站点配置"
    echo "  5) 立即续期 (certbot renew)"
    echo "  0) 退出"
    echo -e "${CYAN}=============================================${NC}"
}

while true; do
    show_menu
    read -rp "请选择操作: " choice
    echo
    case "$choice" in
        1) cmd_setup ;;
        2) cmd_status ;;
        3) cmd_renew_test ;;
        4) cmd_remove ;;
        5) cmd_renew_now ;;
        0|q|Q) info "退出"; exit 0 ;;
        *) warn "无效选择: $choice" ;;
    esac
    echo
    read -rp "按回车返回主菜单..." _ || true
done
