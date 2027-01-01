# 迅雷 HA 加载项：基于 cnk3x/xunlei v3.20.2 源码编译 xlp，叠加 nginx 提供 Ingress。
#
# 构建流程：
#   1) builder（golang）：下载 https://github.com/cnk3x/xunlei 的 v3.20.2 源码，
#      下载官方迅雷 SPK 并按源码 go:embed 约定放好，静态编译 xlp（版本号写入 main.version）；
#   2) runtime（ubuntu 20.04）：安装 nginx / jq 等，拷贝 xlp 与 rootfs（start.sh + nginx 模板）。
#
# 可覆盖的构建参数：
#   XLP_VERSION    cnk3x/xunlei 版本 tag（默认 v3.20.2）
#   GO_IMAGE       Go 构建镜像（默认 daocloud 镜像站的 golang:1.22-bookworm）
#   RUNTIME_IMAGE  运行时基础镜像（默认 daocloud 镜像站的 ubuntu:20.04）
#   APT_MIRROR     优先尝试的 apt 源（如 http://mirrors.tuna.tsinghua.edu.cn/ubuntu）
#   SPK_BASE_URL   官方 SPK 下载地址前缀（默认 https://down.sandai.net/nas）

ARG GO_IMAGE="docker.m.daocloud.io/library/golang:1.22-bookworm"
ARG RUNTIME_IMAGE="docker.m.daocloud.io/library/ubuntu:20.04"
ARG XLP_VERSION="v3.20.2"
ARG APT_MIRROR=""
ARG SPK_BASE_URL="https://down.sandai.net/nas"

# ------------------------------------------------------------------------------
# 阶段 1：从 cnk3x/xunlei 源码编译 xlp（内嵌官方 SPK，CGO 关闭，静态链接）
# ------------------------------------------------------------------------------
FROM ${GO_IMAGE} AS builder

ARG XLP_VERSION
ARG SPK_BASE_URL

WORKDIR /src

# 拉取源码（github.com 与 codeload 两个入口，失败自动回退）
RUN set -eux; \
    ok=0; \
    for u in \
        "https://github.com/cnk3x/xunlei/archive/refs/tags/${XLP_VERSION}.tar.gz" \
        "https://codeload.github.com/cnk3x/xunlei/tar.gz/refs/tags/${XLP_VERSION}"; do \
        echo "==> fetch source: $u"; \
        if curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 -o /tmp/xunlei-src.tar.gz "$u"; then ok=1; break; fi; \
    done; \
    [ "$ok" = "1" ]; \
    tar -xzf /tmp/xunlei-src.tar.gz --strip-components=1 -C /src; \
    rm -f /tmp/xunlei-src.tar.gz; \
    grep -q '^module github.com/cnk3x/xunlei' go.mod

# 下载官方 SPK，按 spk/spk_amd64.go、spk/spk_arm64.go 中 go:embed 的文件名放置
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
        amd64) spk="nasxunlei-DSM7-x86_64.spk"; embed="nasxunlei-x86_64.spk" ;; \
        arm64) spk="nasxunlei-DSM7-armv8.spk"; embed="nasxunlei-armv8.spk" ;; \
        *) echo "ERROR: unsupported architecture: $arch"; exit 1 ;; \
    esac; \
    echo "==> fetch SPK: ${SPK_BASE_URL}/${spk}"; \
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 -o "spk/${embed}" "${SPK_BASE_URL}/${spk}"; \
    ls -lh "spk/${embed}"

# 静态编译 xlp（模块代理按 goproxy.cn → 阿里云 → 官方 依次尝试）
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    mkdir -p /out; \
    ok=0; \
    for proxy in "https://goproxy.cn,direct" "https://mirrors.aliyun.com/goproxy/,direct" "https://proxy.golang.org,direct"; do \
        echo "==> go build (GOPROXY=${proxy})"; \
        if GOPROXY="${proxy}" CGO_ENABLED=0 GOOS=linux GOARCH="${arch}" \
            go build -trimpath -ldflags "-s -w -X main.version=${XLP_VERSION}" -o /out/xlp ./cmd/xlp; then \
            ok=1; break; \
        fi; \
    done; \
    [ "$ok" = "1" ]; \
    go version -m /out/xlp || true; \
    ls -lh /out/xlp

# ------------------------------------------------------------------------------
# 阶段 2：运行时镜像（Ubuntu 20.04 + nginx + jq + xlp + 启动脚本）
# ------------------------------------------------------------------------------
FROM ${RUNTIME_IMAGE}

ARG APT_MIRROR

LABEL \
    io.hass.version="3.20.2" \
    io.hass.type="app" \
    io.hass.arch="aarch64|amd64"

ENV LANG=C.UTF-8 \
    LANGUAGE=zh_CN:zh \
    LC_ALL=C \
    TZ=Asia/Shanghai

# 安装 nginx（Ingress/直连反代）、jq（start.sh 读取选项）、ca-certificates 与 tzdata。
# 整体重写 sources.list，并按「阿里云 → 北外 → Ubuntu 官方」顺序回退，
# 避免某个镜像站在 HA 所在网络不可达时 apt 直接以 100 退出。
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
        amd64) mirrors="http://mirrors.aliyun.com/ubuntu http://mirrors.bfsu.edu.cn/ubuntu http://archive.ubuntu.com/ubuntu" ;; \
        arm64) mirrors="http://mirrors.aliyun.com/ubuntu-ports http://mirrors.bfsu.edu.cn/ubuntu-ports http://ports.ubuntu.com/ubuntu-ports" ;; \
        *) echo "ERROR: unsupported architecture: $arch"; exit 1 ;; \
    esac; \
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; \
    chmod +x /usr/sbin/policy-rc.d; \
    ok=0; \
    for m in ${APT_MIRROR:+$APT_MIRROR} $mirrors; do \
        echo "==> trying apt mirror: $m"; \
        printf '%s\n' \
            "deb $m focal main restricted universe multiverse" \
            "deb $m focal-updates main restricted universe multiverse" \
            "deb $m focal-backports main restricted universe multiverse" \
            "deb $m focal-security main restricted universe multiverse" \
            > /etc/apt/sources.list; \
        rm -rf /var/lib/apt/lists/*; \
        if apt-get \
                -o Acquire::Retries=3 \
                -o Acquire::http::Timeout=20 \
                -o Acquire::https::Timeout=20 \
                update; then \
            ok=1; \
            break; \
        fi; \
        echo "==> apt mirror failed: $m"; \
    done; \
    [ "$ok" = "1" ] || { echo "ERROR: all apt mirrors are unreachable"; exit 1; }; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        nginx jq ca-certificates tzdata; \
    rm -f /usr/sbin/policy-rc.d; \
    rm -rf /var/lib/apt/lists/* /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default; \
    ln -snf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime; \
    echo "Asia/Shanghai" > /etc/timezone; \
    mkdir -p /run/xunlei /tmp/nginx /xunlei

COPY --from=builder /out/xlp /usr/bin/xlp
COPY rootfs /
RUN chmod +x /usr/share/xunlei/start.sh

CMD ["/usr/share/xunlei/start.sh"]
