# Changelog

## 3.20.2（Ingress 增强版）

基于 [cnk3x/xunlei](https://github.com/cnk3x/xunlei) **v3.20.2** 实现（配置与行为参考 [waxgourd/addons → xunlei](https://gitcode.com/waxgourd/addons/tree/master/xunlei)），新增 Ingress 支持：

- **从上游源码构建 xlp**：`Dockerfile` 改为多阶段构建，不再依赖第三方预构建镜像：
  - builder 阶段（`GO_IMAGE`，默认 `docker.m.daocloud.io/library/golang:1.22-bookworm`）：下载
    `cnk3x/xunlei` `v3.20.2` 源码（`github.com` → `codeload.github.com` 回退），下载官方 SPK
    （`nasxunlei-DSM7-x86_64.spk` / `nasxunlei-DSM7-armv8.spk`）按 `go:embed` 约定放入 `spk/`，
    `GOPROXY` 按 goproxy.cn → 阿里云 → 官方 依次重试，`CGO_ENABLED=0` 静态编译 `xlp`
    （`-X main.version=v3.20.2`）；
  - runtime 阶段（`RUNTIME_IMAGE`，默认 `docker.m.daocloud.io/library/ubuntu:20.04`）：重写 apt 源并
    按 阿里云 → 北外 → 官方（arm64 用 `ubuntu-ports`）回退，安装 `nginx jq ca-certificates tzdata`，
    拷贝编译出的 `xlp` 与 `rootfs/`；
  - 构建参数均可覆盖：`XLP_VERSION`、`GO_IMAGE`、`RUNTIME_IMAGE`、`APT_MIRROR`、`SPK_BASE_URL`。
- **新增 Ingress**：`ingress: true`、`ingress_port: 8099`、`panel_icon: mdi:download`、
  `panel_title: 迅雷`，可在加载项页面或侧边栏直接打开面板。
  - nginx 8099 仅监听容器内（不发布到宿主机），由 Supervisor 反代；
  - 按 HA Core 附带的 `X-Ingress-Path` 前缀改写面板页面/内嵌 JS 中的 `/webman`、`/websocket`
    根路径，并改写 `Location`、`Set-Cookie` 的 Path，重定向保持相对地址；
  - 配置了 `user`/`password` 时，Ingress 请求自动注入面板 Basic Auth 凭据，不二次弹窗；
    2345 直连仍由面板弹出 Basic Auth。
- **保留参考加载项行为**：配置项仍为 `download_path`（默认 `/share`）、`user`、`password`；
  `/data/data` 持久化登录态；2345 端口直连；
  `apparmor.txt` 沿用参考仓库策略并补充 `/media/**`、`/share/**`、`/data/**` 与 nginx 所需规则。
- **新增 `prevent_update` 选项（对应 `XL_PREVENT_UPDATE`）**：默认 `true`（与 xlp 默认一致），
  开启时 xlp 给 `xunlei-pan-cli` 传 `-update_url http://127.0.0.1:<port>...` 阻止迅雷自动更新；
  设为 `false` 则允许迅雷自更新。启动脚本解析布尔值并导出 `XL_PREVENT_UPDATE`，日志中打印生效值。
- **下载目录支持多个**：`download_path` 改为以 `:` 分隔的多个绝对路径，默认 `/media:/share`
  （如 `/media:/share:/mnt`）；`start.sh` 逐项校验（必须绝对路径、不能是 `/`、不含 `.`/`..`/空格/引号、
  不在 `/xunlei` 内）、去重、去掉尾部 `/`，逐个创建后整串写入 `XL_DIR_DOWNLOAD`（xlp 的
  `PathList` 按系统路径分隔符拆分并分别 bind，面板中显示各项真实路径）。