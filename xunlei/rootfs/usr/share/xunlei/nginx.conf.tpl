# ==============================================================================
# 迅雷加载项 nginx 配置模板（由 start.sh 渲染到 /run/xunlei/nginx.conf）
#   直连端口 2345  →  location /webman  → xlp 面板（127.0.0.1:23450）
#   Ingress 端口 8099（不发布到宿主机，仅 Supervisor 访问）：
#     - 面板 HTML/JS 里写死的根路径 /webman、/websocket 加上 Ingress 前缀
#     - 上游 Location / Set-Cookie 同步改写，保证浏览器留在 Ingress 前缀内
#     - 自动注入面板 Basic Auth 凭据（HA 已完成登录，避免二次弹窗）
# ==============================================================================
worker_processes auto;
worker_rlimit_nofile 4096;
error_log /dev/stderr warn;
pid /run/xunlei/nginx.pid;

events {
    worker_connections 1024;
}

http {
    include       /etc/nginx/mime.types;
    default_type  application/octet-stream;

    access_log off;
    server_tokens off;

    # 关键：重定向使用相对地址，Ingress 子路径下不会把浏览器带回站点根路径
    absolute_redirect off;

    sendfile on;
    tcp_nopush on;
    keepalive_timeout 65;
    client_max_body_size 0;

    client_body_temp_path /tmp/nginx/client_body;
    proxy_temp_path       /tmp/nginx/proxy;
    fastcgi_temp_path     /tmp/nginx/fastcgi;
    uwsgi_temp_path       /tmp/nginx/uwsgi;
    scgi_temp_path        /tmp/nginx/scgi;

    # WebSocket 升级兼容（当前面板未使用，保留以防后续版本启用）
    map $http_upgrade $connection_upgrade {
        default upgrade;
        ''      close;
    }

    # ------------------------------------------------------------------
    # 1) 直连端口：http://<HA主机IP>:2345/
    #    与参考加载项一致，直接访问面板；认证由 xlp 面板自己做（Basic Auth 弹窗）
    # ------------------------------------------------------------------
    server {
        listen __APP_PORT__;
        server_name _;

        set $ing_prefix "";
        set $xl_auth "";

        include /run/xunlei/panel.conf;
    }

    # ------------------------------------------------------------------
    # 2) Home Assistant Ingress：/api/hassio_ingress/<token>/...
    #    Supervisor 剥掉前缀后转发到这里，并带上 X-Ingress-Path 头
    # ------------------------------------------------------------------
    server {
        listen __INGRESS_PORT__;
        server_name _;

        # Ingress 前缀：优先用 HA Core 注入的 X-Ingress-Path，兼容 X-Forwarded-Prefix
        set $ing_prefix $http_x_ingress_path;
        if ($ing_prefix = "") {
            set $ing_prefix $http_x_forwarded_prefix;
        }
        if ($ing_prefix ~ "^(.+)/$") {
            set $ing_prefix $1;
        }

        # 面板凭据（start.sh 渲染：启用认证时为 "Basic <base64>"，否则为空）
        # 为空时 nginx 不会发送 Authorization 头，由 xlp 自己决定是否要求认证
        set $xl_auth "__XL_BASIC_AUTH__";

        # 面板页面/内嵌 JS 里写死的根绝对路径统一加上 Ingress 前缀
        sub_filter_types text/css text/javascript application/javascript application/x-javascript application/json;
        sub_filter_once off;
        sub_filter '/webman' '$ing_prefix/webman';
        sub_filter '/websocket' '$ing_prefix/websocket';
        sub_filter '<base href="/"' '<base href="$ing_prefix/"';
        sub_filter "<base href='/'" "<base href='$ing_prefix/'";

        # 上游返回的 Location 头也加上 Ingress 前缀（直连时 $ing_prefix 为空，不改变）
        proxy_redirect ~^/(.*)$ $ing_prefix/$1;
        proxy_redirect ~*^https?://[^/]+(/.*)$ $ing_prefix$1;

        # Set-Cookie 的 Path 改写到 Ingress 前缀下，保证会话 Cookie 能随请求带上
        proxy_cookie_path / $ing_prefix/;

        include /run/xunlei/panel.conf;
    }
}
