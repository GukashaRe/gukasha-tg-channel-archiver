#!/usr/bin/env bash
#
# nginx-pqc-builder 一键下载 & 安装 / 更新脚本
#
# 用法:
#   安装最新版(稳定分支):   curl -fsSL https://github.com/GukashaRe/nginx-pqc-builder/raw/refs/heads/main/install.sh | sudo bash
#   指定分支:               ... | sudo bash -s -- --branch mainline
#   指定版本:               ... | sudo bash -s -- --nginx 1.30.9 --openssl 4.1.1
#   更新:                   ... | sudo bash -s -- --update
#
# 选项:
#   --branch <stable|mainline>   选择 nginx 分支(默认 stable)
#   --nginx  <版本>              指定 nginx 版本
#   --openssl <版本>             指定 OpenSSL 版本
#   --update                     显式指定更新模式(默认就是:没有安装则安装，已安装则更新)
#   --install                    强制安装/重装(跳过“已安装才更新”的检测)
#   --uninstall                  卸载已安装的包
#   --method <deb|rpm|tar>       指定安装方式(默认自动: 有 dpkg 用 deb, 有 rpm 用 rpm, 否则 tar)
#   --prefix <路径>              tar 方式安装路径(默认 /usr/local/nginx)
#   --proxy <url>                通过本地代理下载(如 http://127.0.0.1:10808)
#   --help                       显示帮助
#
# 环境变量:
#   NGINX_PQC_REPO  默认 GukashaRe/nginx-pqc-builder
#   GITHUB_TOKEN    需要访问私有时使用(可选)
#   HTTPS_PROXY / HTTP_PROXY / ALL_PROXY  自动作为 curl 代理使用
#   （sudo 会清除环境变量，请用: ... | sudo -E bash）
#
set -euo pipefail

REPO="${NGINX_PQC_REPO:-GukashaRe/nginx-pqc-builder}"
BRANCH="stable"
NGINX_VER=""
OPENSSL_VER=""
UPDATE=0
FORCE_INSTALL=0
UNINSTALL=0
METHOD=""
PREFIX=""
PROXY_URL="${PROXY_URL:-${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-${all_proxy:-${ALL_PROXY:-}}}}}}}"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --branch)     BRANCH="${2:-}"; shift 2 ;;
        --nginx)      NGINX_VER="${2:-}"; shift 2 ;;
        --openssl)    OPENSSL_VER="${2:-}"; shift 2 ;;
        --method)     METHOD="${2:-}"; shift 2 ;;
        --prefix)     PREFIX="${2:-}"; shift 2 ;;
        --proxy)      PROXY_URL="${2:-}"; shift 2 ;;
        --update)     UPDATE=1; shift ;;
        --install)    FORCE_INSTALL=1; shift ;;
        --uninstall)  UNINSTALL=1; shift ;;
        --help|-h)    usage ;;
        *)            die "未知参数: $1 (--help 查看帮助)" ;;
    esac
done

# ---------- 代理配置 ----------
# 与 curl 自己的环境变量行为保持一致：优先 PROXY_URL（--proxy 参数），
# 否则自动读取 https_proxy / HTTPS_PROXY / http_proxy / HTTP_PROXY / ALL_PROXY。
# 通过 `... | sudo bash` 运行时 sudo 默认会清空环境变量，
# 这里再从父进程/祖先进程的 /proc/*/environ 里兜底找一次代理设置。
if [ -z "${PROXY_URL}" ]; then
    pid="${PPID:-0}"
    for _ in 1 2 3 4; do
        [ "${pid}" -gt 0 ] || break
        envfile="/proc/${pid}/environ"
        if [ -r "${envfile}" ]; then
            found=$(tr '\0' '\n' < "${envfile}" 2>/dev/null \
                | grep -iE '^(https?_proxy|all_proxy)=' | grep -iE 'https?_proxy' | head -1 || true)
            [ -n "${found}" ] || found=$(tr '\0' '\n' < "${envfile}" 2>/dev/null \
                | grep -iE '^all_proxy=' | head -1 || true)
            if [ -n "${found}" ]; then
                PROXY_URL="${found#*=}"
                break
            fi
        fi
        pid=$(awk '/^PPid:/ {print $2}' "/proc/${pid}/status" 2>/dev/null || echo 0)
    done
fi
CURL_PROXY=()
if [ -n "${PROXY_URL}" ]; then
    CURL_PROXY=(--proxy "${PROXY_URL}")
    # 同时 export 给本脚本会调用的所有子进程（curl 等），
    # 避免漏掉某个网络请求没有走代理。
    export HTTPS_PROXY="${PROXY_URL}" https_proxy="${PROXY_URL}" \
           HTTP_PROXY="${PROXY_URL}"  http_proxy="${PROXY_URL}" \
           ALL_PROXY="${PROXY_URL}"   all_proxy="${PROXY_URL}"
    export NO_PROXY="" no_proxy=""
    log "使用代理: ${PROXY_URL}"
fi

# ---------- 权限检查 ----------
if [ "$(id -u)" -ne 0 ]; then
    die "需要 root 权限运行，请用: curl -fsSL ... | sudo bash"
fi

# ---------- 选择安装方式 ----------
if [ -z "${METHOD}" ]; then
    if command -v dpkg >/dev/null 2>&1; then
        METHOD="deb"
    elif command -v rpm >/dev/null 2>&1; then
        METHOD="rpm"
    else
        METHOD="tar"
    fi
fi

# ---------- 卸载 ----------
if [ "${UNINSTALL}" -eq 1 ]; then
    log "卸载 nginx-pqc ..."
    case "${METHOD}" in
        deb) dpkg -r nginx-pqc 2>/dev/null || true ;;
        rpm) rpm -e nginx-pqc 2>/dev/null || true ;;
        tar)
            rm -rf "${PREFIX:-/usr/local/nginx}"
            rm -f /usr/local/bin/start-nginx /usr/local/bin/nginx /usr/local/bin/nginx-pqc
            ;;
    esac
    log "已卸载"
    exit 0
fi

# ---------- 检测本地是否已安装 ----------
INSTALLED=0
LOCAL_VER=""
if command -v dpkg >/dev/null 2>&1 && dpkg -s nginx-pqc >/dev/null 2>&1; then
    INSTALLED=1
    LOCAL_VER="$(dpkg-query -W -f='${Version}' nginx-pqc 2>/dev/null || true)"
elif command -v rpm >/dev/null 2>&1 && rpm -q nginx-pqc >/dev/null 2>&1; then
    INSTALLED=1
    LOCAL_VER="$(rpm -q --qf '%{VERSION}' nginx-pqc 2>/dev/null || true)"
elif [ -x "${PREFIX:-/usr/local/nginx}/nginx" ]; then
    INSTALLED=1
    LOCAL_VER="$("${PREFIX:-/usr/local/nginx}/nginx" -v 2>&1 | grep -oP 'nginx/\K[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
fi

if [ "${FORCE_INSTALL}" -eq 1 ]; then
    log "--install 指定：强制安装/重装"
elif [ "${INSTALLED}" -eq 1 ]; then
    # 已安装：只执行更新；是否真的需要下载由后面版本比较决定
    UPDATE=1
    log "检测到已安装版本: ${LOCAL_VER:-未知}"
else
    # 未安装：按需求给出提示并退出
    warn "未检测到本机已安装 nginx-pqc"
    echo "请先安装后再使用本脚本更新，例如:"
    echo "  curl -fsSL https://github.com/GukashaRe/nginx-pqc-builder/raw/refs/heads/main/install.sh | sudo bash"
    echo "  或使用 --install 强制安装 / --method deb|rpm|tar 手动安装 release 资产"
    exit 1
fi

# ---------- 解析版本 ----------
API="https://api.github.com"
AUTH=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
    AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

log "查询最新版本 (${REPO}, 分支: ${BRANCH})..."
if [ "${BRANCH}" = "stable" ]; then PARITY='$2 % 2 == 0'; else PARITY='$2 % 2 == 1'; fi

# 先查本仓库已发布的 Release（tag 形如 nginx-1.31.11-openssl-4.1.1），
# 这样安装器只会挑到确实存在的构建，而不是上游刚发布、我们还没构建的版本。
REPO_REL_TAGS=$(curl "${CURL_PROXY[@]}" -fsSL "${AUTH[@]}" "${API}/repos/${REPO}/releases?per_page=100" 2>/dev/null \
    | grep -oP '"tag_name":\s*"\K[^"]+' | sort -uV || true)

if [ -z "${NGINX_VER}" ]; then
    AVAILABLE=$(printf '%s\n' "${REPO_REL_TAGS}" | grep -oP '^nginx-\K[0-9]+\.[0-9]+\.[0-9]+' | sort -uV || true)
    NGINX_VER=$(printf '%s\n' "${AVAILABLE}" | awk -F. "${PARITY}" | tail -1)
    if [ -z "${NGINX_VER}" ]; then
        echo "本仓库还没有 ${BRANCH} 分支的 Release。已有版本:" >&2
        printf '%s\n' "${REPO_REL_TAGS}" | sed 's/^/    /' >&2 || true
        die "可改用 --branch mainline 或手动 --nginx <版本>"
    fi
fi
# 若只指定了 nginx 版本，从匹配 tag 里取对应的 OpenSSL 版本
if [ -z "${OPENSSL_VER}" ]; then
    TAG=$(printf '%s\n' "${REPO_REL_TAGS}" | grep -E "^nginx-${NGINX_VER}-openssl-" | head -1 || true)
    if [ -n "${TAG}" ]; then
        OPENSSL_VER="${TAG#*-openssl-}"
    else
        OPENSSL_VER=$(curl "${CURL_PROXY[@]}" -fsSL "${AUTH[@]}" "${API}/repos/openssl/openssl/releases" 2>/dev/null \
            | grep -oP '"tag_name":\s*"\K[^"]+' | grep -viE 'alpha|beta|pre' | head -1 || true)
    fi
fi
[ -n "${NGINX_VER}" ]   || die "无法获取 nginx 版本"
[ -n "${OPENSSL_VER}" ] || die "无法获取 OpenSSL 版本"
OPENSSL_VER="${OPENSSL_VER#openssl-}"
TAG="nginx-${NGINX_VER}-openssl-${OPENSSL_VER}"
log "目标版本: nginx ${NGINX_VER} + OpenSSL ${OPENSSL_VER} (tag: ${TAG})"

# ---------- 比较本地版本：已是最新/更新则不下载 ----------
if [ "${FORCE_INSTALL}" -eq 0 ] && [ "${INSTALLED}" -eq 1 ]; then
    LOCAL_NGINX=""
    LOCAL_OPENSSL=""
    case "${LOCAL_VER}" in
        "") ;;
        *)
            LOCAL_NGINX=$(printf '%s' "${LOCAL_VER}" | grep -oP '^[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
            if [ -n "${LOCAL_NGINX}" ]; then
                REST="${LOCAL_VER#${LOCAL_NGINX}}"
                REST="${REST#[~.]}"
                LOCAL_OPENSSL=$(printf '%s' "${REST}" | grep -oP '^[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
            fi
            ;;
    esac
    # 对 tar 安装方式，从 nginx -V 提取编译进去的 OpenSSL 版本
    if [ -x "${PREFIX:-/usr/local/nginx}/nginx" ]; then
        [ -n "${LOCAL_NGINX}" ] || LOCAL_NGINX=$("${PREFIX:-/usr/local/nginx}/nginx" -v 2>&1 | grep -oP 'nginx/\K[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
        LOCAL_OPENSSL=$("${PREFIX:-/usr/local/nginx}/nginx" -V 2>&1 | grep -oP 'built with OpenSSL \K[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
    fi
    [ -n "${LOCAL_NGINX}" ] || LOCAL_NGINX=$(printf '%s' "${LOCAL_VER}" | grep -oP '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
    log "本地版本: nginx ${LOCAL_NGINX:-未知} + OpenSSL ${LOCAL_OPENSSL:-未知}"
    if [ "${LOCAL_NGINX}" = "${NGINX_VER}" ] && [ "${LOCAL_OPENSSL}" = "${OPENSSL_VER}" ]; then
        log "已是最新版本，无需更新"
        exit 0
    fi
fi

# ---------- 解析 Release 资产 ----------
# 不按文件名硬编码猜测：直接查询该 tag 的 release 资产列表，按后缀挑选。
# （nFPM 会把版本号里的 ~ 等字符规范化，文件名和 tag 里的版本号不一定完全一致）
REL_JSON="$(curl "${CURL_PROXY[@]}" -fsSL "${AUTH[@]}" "${API}/repos/${REPO}/releases/tags/${TAG}" 2>/dev/null || true)"
if [ -z "${REL_JSON}" ]; then
    die "找不到 Release ${TAG}。可能该版本尚未发布，请检查:
    https://github.com/${REPO}/releases/tag/${TAG}"
fi
ASSETS="$(printf '%s' "${REL_JSON}" | grep -oP '"name":\s*"\K[^"]+' || true)"
case "${METHOD}" in
    deb) ASSET="$(printf '%s\n' "${ASSETS}" | grep -E '\.deb$' | head -1)" ;;
    rpm) ASSET="$(printf '%s\n' "${ASSETS}" | grep -E '\.rpm$' | head -1)" ;;
    tar) ASSET="$(printf '%s\n' "${ASSETS}" | grep -E '\.tar\.gz$' | head -1)" ;;
    *)   die "未知安装方式: ${METHOD}" ;;
esac
[ -n "${ASSET}" ] || die "Release ${TAG} 里没有 ${METHOD} 资产，可用资产:
$(printf '%s\n' "${ASSETS}" | sed 's/^/    /')"

TMPDIR="$(mktemp -d -t nginx-pqc.XXXXXX)"
cleanup() {
    rm -rf "${TMPDIR}" 2>/dev/null || true
    # 清理上次异常中断残留的临时目录（只清理本脚本创建的）
    find /tmp -maxdepth 1 -type d -name 'nginx-pqc.*' -mmin +60 -exec rm -rf {} + 2>/dev/null || true
}
trap cleanup EXIT INT TERM

log "下载 ${ASSET} ..."
BASE="https://github.com/${REPO}/releases/download/${TAG}"
if ! curl "${CURL_PROXY[@]}" -fsSL --retry 3 --retry-delay 2 -o "${TMPDIR}/${ASSET}" "${BASE}/${ASSET}"; then
    die "下载失败。可能该版本尚未发布，请检查:
    https://github.com/${REPO}/releases/tag/${TAG}"
fi
# 下载校验和(存在则校验)
# 注意：SHA256SUMS 里的文件名可能与 GitHub Release 实际资产名不完全一致
# （例如 nFPM 打包时版本号里的 ~ 会被规范化成 .）。所以按「扩展名」在
# SHA256SUMS 里找到对应行，再比对下载文件的 sha256。
if curl "${CURL_PROXY[@]}" -fsSL --retry 3 -o "${TMPDIR}/SHA256SUMS" "${BASE}/SHA256SUMS" 2>/dev/null; then
    log "校验文件完整性 ..."
    case "${METHOD}" in
        deb) SUM_PAT="\.deb$" ;;
        rpm) SUM_PAT="\.rpm$" ;;
        tar) SUM_PAT="\.tar\.gz$" ;;
    esac
    EXPECTED=$(grep -E "${SUM_PAT}" "${TMPDIR}/SHA256SUMS" | awk '{print $1}' | head -1 || true)
    [ -n "${EXPECTED}" ] || die "SHA256SUMS 里找不到 ${METHOD} 类型的校验和"
    ACTUAL=$(sha256sum "${TMPDIR}/${ASSET}" | awk '{print $1}')
    if [ "${EXPECTED}" != "${ACTUAL}" ]; then
        die "SHA256 校验失败：期望 ${EXPECTED}，实际 ${ACTUAL}"
    fi
    log "SHA256 校验通过"
fi

# ---------- 安装 / 更新 ----------
case "${METHOD}" in
    deb)
        if [ "${UPDATE}" -eq 1 ] || dpkg -s nginx-pqc >/dev/null 2>&1; then
            log "更新 nginx-pqc (${TAG}) ..."
            dpkg -i "${TMPDIR}/${ASSET}"
        else
            log "安装 nginx-pqc (${TAG}) ..."
            dpkg -i "${TMPDIR}/${ASSET}"
        fi
        ;;
    rpm)
        log "安装 nginx-pqc (${TAG}) ..."
        if command -v dnf >/dev/null 2>&1; then
            dnf install -y "${TMPDIR}/${ASSET}"
        else
            rpm -Uvh "${TMPDIR}/${ASSET}"
        fi
        ;;
    tar)
        DEST="${PREFIX:-/usr/local/nginx}"
        log "解压到 ${DEST} ..."
        mkdir -p "${DEST}"
        tar -xzf "${TMPDIR}/${ASSET}" -C "${TMPDIR}"
        cp -a "${TMPDIR}/nginx-pqc/usr/local/nginx/." "${DEST}/"
        install -m 0755 "${TMPDIR}/nginx-pqc/start-nginx.sh" /usr/local/bin/start-nginx
        ln -sf "${DEST}/nginx" /usr/local/bin/nginx
        ln -sf "${DEST}/nginx" /usr/local/bin/nginx-pqc
        id -u nginx >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin nginx || true
        chown -R nginx:nginx "${DEST}/logs" "${DEST}"/*_temp 2>/dev/null || true
        rm -rf "${TMPDIR}"/nginx-pqc 2>/dev/null || true
        ;;
esac

# ---------- 验证 ----------
log "验证安装 ..."
command -v nginx >/dev/null 2>&1 && nginx -V 2>&1 | head -1 || true
if [ -z "${NGINX_VER}" ]; then
    install_ver="${OPENSSL_VER}"
fi
log "完成! nginx ${NGINX_VER} + OpenSSL ${OPENSSL_VER} 已就绪"
echo
echo "常用命令:"
echo "  nginx -t                 配置语法检查"
echo "  nginx -s reload          热重载配置"
echo "  systemctl start nginx-pqc  (deb/rpm) 启动服务"
echo "  或直接: nginx"
