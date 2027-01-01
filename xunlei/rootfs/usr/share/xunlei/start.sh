#!/bin/bash
# ==============================================================================
# 迅雷 HA 加载项启动脚本
# 迅雷本体：cnk3x/xunlei v3.20.2 源码编译的 /usr/bin/xlp（内嵌官方 SPK）；
# 配置与行为参考 waxgourd/addons → xunlei 3.20.2：选项 download_path / user / password、
# 2345 直连端口，并增加 Home Assistant Ingress 支持。
#
# 运行时镜像：Ubuntu 20.04 + nginx + jq + /usr/bin/xlp。
# 本脚本负责：
#   1) 读取 /data/options.json（download_path / prevent_update / user / password）
#   2) 目录：/data/data 为数据目录（登录态 / 任务数据），download_path 为下载目录（单个，默认 /share）；
#      两者都通过环境变量 XL_DIR_DATA / XL_DIR_DOWNLOAD 交给 xlp，
#      由 xlp 在 chroot 内按相同路径自动 bind（面板里显示的也是真实路径）；
#   3) 渲染并启动 nginx：
#        2345  直连端口（Supervisor 映射 2345→2345，与参考加载项一致）
#        8099  Ingress 端口（不发布到宿主机，仅 Supervisor 访问）
#      nginx 反代 xlp 内置面板 127.0.0.1:23450，并在 Ingress 侧完成
#      /webman、/websocket 根路径 → /api/hassio_ingress/<token>/... 的前缀改写
#   4) 注入 XL_* 环境变量并前台运行 xlp。
# ==============================================================================
set -e

RUN_DIR="/run/xunlei"
JAIL="/xunlei"
DATA_ROOT="/data/data"
OPTS_FILE="/data/options.json"
APPLIED_FILE="/data/.download_path.applied"   # 记录上次生效的 download_path，用于检测变更

APP_PORT="2345"          # 直连端口（与 config.yaml 的 ports / webui 对应）
INGRESS_PORT="8099"      # 必须与 config.yaml 的 ingress_port 一致
XL_WEB_IP="127.0.0.1"    # xlp 内置面板只监听本机，外部一律经 nginx
XL_WEB_PORT="23450"

log()  { echo "[$(date '+%m/%d %H:%M:%S')] [xunlei] $*"; }
warn() { log "WARNING: $*"; }
fail() { log "ERROR: $*"; exit 1; }

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

normalize_path() {
    local p
    p="$(trim "$1")"
    while [ "${p}" != "/" ] && [ "${p%/}" != "${p}" ]; do
        p="${p%/}"
    done
    printf '%s' "$p"
}

# ------------------------------------------------------------------------------
# 1. 读取加载项配置（与参考加载项相同的三个选项）
# ------------------------------------------------------------------------------
command -v jq >/dev/null 2>&1 || fail "基础镜像缺少 jq"
[ -r "${OPTS_FILE}" ] || fail "找不到配置文件 ${OPTS_FILE}"

DOWNLOAD_PATH="$(jq -r '.download_path // ""' "${OPTS_FILE}")"
PREVENT_UPDATE="$(jq -r 'if .prevent_update == null then "true" else (.prevent_update | tostring) end' "${OPTS_FILE}")"
USERNAME="$(jq -r '.user // ""' "${OPTS_FILE}")"
PASSWORD="$(jq -r '.password // ""' "${OPTS_FILE}")"
[ -n "${DOWNLOAD_PATH}" ] || fail "下载保存路径不能为空"
case "${DOWNLOAD_PATH}" in
    /*) ;;
    *) fail "下载保存路径必须是绝对路径（当前：${DOWNLOAD_PATH}）" ;;
esac
[ "${DOWNLOAD_PATH}" != "/" ] || fail "下载保存路径不能是根目录 /"
case "/${DOWNLOAD_PATH}/" in
    */../*|*/./*) fail "下载保存路径不允许包含 . 或 ..（当前：${DOWNLOAD_PATH}）" ;;
esac
case "${DOWNLOAD_PATH}" in
    /xunlei|/xunlei/*) fail "下载保存路径不能位于 /xunlei 内（chroot 监狱目录，当前：${DOWNLOAD_PATH}）" ;;
    *[[:space:]]*|*\"*|*\'*|*\\*)
        fail "下载保存路径不允许包含空格、引号或反斜杠（当前：${DOWNLOAD_PATH}）" ;;
esac

# 检测 download_path 是否相对上次生效值发生变化，给出可操作提示
PREV_DOWNLOAD=""
if [ -r "${APPLIED_FILE}" ]; then
    PREV_DOWNLOAD="$(cat "${APPLIED_FILE}" 2>/dev/null || true)"
fi
if [ -n "${PREV_DOWNLOAD}" ] && [ "${PREV_DOWNLOAD}" != "${DOWNLOAD_PATH}" ]; then
    log "检测到 download_path 变更：${PREV_DOWNLOAD} → ${DOWNLOAD_PATH}"
    warn "XL_DIR_DOWNLOAD 只是迅雷的候选下载目录；迅雷自身会在数据目录中记住已选的下载目录。"
    warn "若面板/下载仍指向旧目录：在迅雷面板的下载路径选择中改选新目录（或新建任务时选择保存位置）；旧目录已取消时迅雷可能回退失败。"
fi
printf '%s' "${DOWNLOAD_PATH}" > "${APPLIED_FILE}" 2>/dev/null || true

if [ ! -d "${DOWNLOAD_PATH}" ]; then
    mkdir -p "${DOWNLOAD_PATH}" || fail "无法创建下载目录 ${DOWNLOAD_PATH}"
fi

# 解析 prevent_update → XL_PREVENT_UPDATE（xlp 的布尔环境变量，默认 true）
case "${PREVENT_UPDATE}" in
    true|True|TRUE|1|yes|on|"") PREVENT_UPDATE="true" ;;
    false|False|FALSE|0|no|off) PREVENT_UPDATE="false" ;;
    *)
        warn "prevent_update 取值无法识别：${PREVENT_UPDATE}，按 true 处理"
        PREVENT_UPDATE="true"
        ;;
esac

# ------------------------------------------------------------------------------
# 3. 目录准备
#    数据与下载目录都不在这里 bind：直接把宿主机真实路径交给
#    XL_DIR_DATA / XL_DIR_DOWNLOAD，xlp 启动时会在 chroot 内按相同路径自动 bind
#    （见 cnk3x/xunlei xlp.go：Binds = DirDownload + DirData）。
# ------------------------------------------------------------------------------
mkdir -p "${DATA_ROOT}" "${JAIL}/data" "${RUN_DIR}" /tmp/nginx
log "数据目录：${DATA_ROOT} → 环境变量 XL_DIR_DATA（/xunlei 内同路径自动挂载）"
log "下载目录：${DOWNLOAD_PATH} → 环境变量 XL_DIR_DOWNLOAD（/xunlei 内同路径自动挂载）"
log "阻止自动更新：XL_PREVENT_UPDATE=${PREVENT_UPDATE}（true=禁止迅雷自更新，false=允许）"

# ------------------------------------------------------------------------------
# 4. 面板认证（xlp 自带 HTTP Basic Auth）
#    仅在设置了 password 时启用；user 留空默认 admin（参考加载项行为）
# ------------------------------------------------------------------------------
BASIC_AUTH=""
if [ -n "${PASSWORD}" ]; then
    [ -n "${USERNAME}" ] || USERNAME="admin"
    BASIC_AUTH="Basic $(printf '%s:%s' "${USERNAME}" "${PASSWORD}" | base64 | tr -d '\r\n')"
    log "面板认证已启用（用户名：${USERNAME}）"
elif [ -n "${USERNAME}" ]; then
    warn "已配置 user 但未配置 password，已忽略 user（启用认证需同时设置两者）"
fi

# ------------------------------------------------------------------------------
# 5. 渲染 nginx 配置并启动
# ------------------------------------------------------------------------------
render() { # render <模板> <输出>
    sed \
        -e "s|__APP_PORT__|${APP_PORT}|g" \
        -e "s|__INGRESS_PORT__|${INGRESS_PORT}|g" \
        -e "s|__UPSTREAM__|${XL_WEB_IP}:${XL_WEB_PORT}|g" \
        -e "s|__XL_BASIC_AUTH__|${BASIC_AUTH}|g" \
        "$1" > "$2"
}

render /usr/share/xunlei/nginx.conf.tpl      "${RUN_DIR}/nginx.conf"
render /usr/share/xunlei/panel-locations.tpl "${RUN_DIR}/panel.conf"

nginx -t -c "${RUN_DIR}/nginx.conf" || fail "nginx 配置校验失败"
nginx -g 'daemon off;' -c "${RUN_DIR}/nginx.conf" &
NGINX_PID=$!
log "nginx 已启动：直连端口 ${APP_PORT}，Ingress 端口 ${INGRESS_PORT} → xlp ${XL_WEB_IP}:${XL_WEB_PORT}"

# ------------------------------------------------------------------------------
# 6. 注入 XL_* 环境变量并前台运行 xlp（退出即容器停止，由 Supervisor 按 boot 策略重启）
#    xlp 启动时会解包内嵌的官方 SPK 到 ${JAIL}/var/packages/pan-xunlei-com，
#    在 ${JAIL} 搭建 chroot 监狱并运行迅雷，同时提供内置 web 面板。
# ------------------------------------------------------------------------------
export XL_CHROOT="${JAIL}"
export XL_DIR_DATA="${DATA_ROOT}"
export XL_DIR_DOWNLOAD="${DOWNLOAD_PATH}"
export XL_PREVENT_UPDATE="${PREVENT_UPDATE}"
export XL_DASHBOARD_IP="${XL_WEB_IP}"
export XL_DASHBOARD_PORT="${XL_WEB_PORT}"

# 同时设置规范名与 XL_BA_* 别名（参考加载项使用后者），避免不同版本取值顺序差异
if [ -n "${PASSWORD}" ]; then
    export XL_DASHBOARD_USERNAME="${USERNAME}"
    export XL_DASHBOARD_PASSWORD="${PASSWORD}"
    export XL_BA_USER="${USERNAME}"
    export XL_BA_PASSWORD="${PASSWORD}"
fi

log "启动迅雷（xlp）..."
/usr/bin/xlp &
XLP_PID=$!

cleanup() {
    kill "${XLP_PID}" "${NGINX_PID}" 2>/dev/null || true
}
trap cleanup TERM INT

# 以 xlp 为主进程：xlp 退出即结束容器（由 Supervisor 按 boot 策略重启/停止）
XLP_RC=0
wait "${XLP_PID}" || XLP_RC=$?
kill "${NGINX_PID}" 2>/dev/null || true
log "迅雷进程已退出（退出码 ${XLP_RC}），加载项结束"
exit "${XLP_RC}"
