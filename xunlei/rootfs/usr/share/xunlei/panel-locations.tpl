# ==============================================================================
# 迅雷面板公共路由（由 start.sh 渲染为 /run/xunlei/panel.conf，
# 被「直连 server」与「Ingress server」共同 include）
#
# xlp 3.20.2 的内置 web 面板提供：
#   /webman/login.cgi                         等登录令牌接口
#   /webman/3rdparty/pan-xunlei-com/index.cgi/ 面板页面与 CGI 接口
# ==============================================================================

location /webman/ {
    proxy_pass http://__UPSTREAM__;
    proxy_http_version 1.1;

    proxy_set_header Host              $host;
    proxy_set_header X-Real-IP         $remote_addr;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header Upgrade           $http_upgrade;
    proxy_set_header Connection        $connection_upgrade;

    # 关闭上游压缩，保证 sub_filter 能改写响应体
    proxy_set_header Accept-Encoding "";

    # 直连 server 中 $xl_auth 为空（不发送该头，由面板弹 Basic Auth）；
    # Ingress server 中为注入的 "Basic ..." 凭据
    proxy_set_header Authorization $xl_auth;

    # 面板需在 HA 的 Ingress iframe 中显示，去掉可能阻止嵌入的响应头
    proxy_hide_header X-Frame-Options;

    proxy_connect_timeout 10s;
    proxy_read_timeout    3600s;
    proxy_send_timeout    3600s;
}

# 根路径与其他路径统一跳转到面板首页（$ing_prefix 为空即直连地址，否则带 Ingress 前缀）
location / {
    return 302 $ing_prefix/webman/3rdparty/pan-xunlei-com/index.cgi/;
}
