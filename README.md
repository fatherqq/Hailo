# Home Assistant 加载项：迅雷（Xunlei）+ Ingress

基于 [cnk3x/xunlei](https://github.com/cnk3x/xunlei) **v3.20.2** 源码编译 `xlp` 启动器（内嵌官方迅雷 SPK）实现的迅雷加载项，**新增 Home Assistant Ingress 支持**：安装后可在侧边栏或加载项页面直接打开迅雷面板。

## 来源与关系

| 项 | 说明 |
| --- | --- |
| 迅雷启动器 `xlp` | 由本加载项 `Dockerfile` 从 [cnk3x/xunlei v3.20.2](https://github.com/cnk3x/xunlei/tree/v3.20.2) 源码静态编译，构建时下载官方 SPK 内嵌（首次启动无需联网） |
| 参考加载项 | 配置项、端口、挂载方式与 [waxgourd/addons → xunlei](https://gitcode.com/waxgourd/addons/tree/master/xunlei)（3.20.2）保持一致 |
| 运行时镜像 | Ubuntu 20.04 + nginx + jq + `xlp`，不依赖第三方预构建镜像 |
| 配置项 | `download_path`（单个目录，默认 `/share`）、`prevent_update`（默认 `true`，对应 `XL_PREVENT_UPDATE`）、`user`、`password` |
| 下载目录 | `<download_path>`（环境变量 `XL_DIR_DOWNLOAD`，由 xlp 在 chroot 内同路径 bind） |
| 数据持久化 | `/data/data`（环境变量 `XL_DIR_DATA`，由 xlp 在 chroot 内同路径 bind） |
| 共享目录映射 | `map:` → `- share:rw`、`- media:rw`（字符串形式；写 `- share: rw` 会被 Supervisor 静默跳过） |
| 端口 | 2345 直连（Supervisor 端口映射）+ **8099 Ingress**（侧边栏 / 打开 Web UI） |

## 完整功能

- **Ingress**：`ingress: true` / `ingress_port: 8099`，nginx 完成子路径改写（`/webman`、`/websocket`、`Location`、`Set-Cookie`），支持页面与接口全部走 `/api/hassio_ingress/<token>/`。
- **直连端口**：`http://<HA主机IP>:2345/`，与参考加载项一致。
- **下载目录可配**：`download_path` 为单个绝对路径（默认 `/share`，如 `/share/xunlei`、`/media`），文件落在真实目录，Samba 直接可见。请在加载项页面「配置」中修改（直接改 `config.yaml` 的 `options` 只是默认值，已保存过选项的加载项不会跟着变）；`XL_DIR_DOWNLOAD` 只是迅雷的候选目录，迅雷自己会记住上次选过的下载目录，改完需在迅雷面板里改选。旧版的多目录写法（如 `/media:/share`）启动时只取第一项并告警。
- **阻止自动更新**：`prevent_update`（默认 `true`）直接作为环境变量 `XL_PREVENT_UPDATE` 传给 xlp；开启时 xlp 把迅雷更新检查指向本机，保持内嵌官方 SPK 版本，避免迅雷自升级后与本加载项不兼容。
- **面板认证**：可选 `user` + `password`（HTTP Basic Auth）。Ingress 下由 HA 登录保护并自动携带凭据；直连时弹出浏览器登录框。

## 目录结构

```
.
├── repository.yaml            # 加载项仓库描述
├── README.md
└── xunlei/                    # 迅雷加载项
    ├── config.yaml            # 含 ingress / ingress_port 配置
    ├── Dockerfile             # 多阶段：编译 cnk3x/xunlei v3.20.2 xlp + 运行时镜像
    ├── apparmor.txt           # AppArmor 策略（沿用参考仓库，补充 nginx 与共享目录规则）
    ├── DOCS.md                # 使用说明（加载项页面「文档」页）
    ├── CHANGELOG.md
    ├── icon.png / logo.png
    ├── translations/          # zh-Hans / en
    └── rootfs/usr/share/xunlei/
        ├── start.sh           # 选项校验、启动 nginx、注入 XL_* 环境变量启动 xlp
        ├── nginx.conf.tpl     # 2345 直连 + 8099 Ingress 双 server
        └── panel-locations.tpl# 面板反代公共路由
```

## 安装

### 方式一：作为仓库添加（推荐）

1. 把本仓库推送到你的 Git 仓库（GitHub / GitCode 等）。
2. Home Assistant → **设置 → 加载项 → 加载项商店 → 右上角 ⋮ → 仓库**，填入仓库地址。
3. 刷新加载项商店，找到 **Xunlei(迅雷)** 并安装，然后在**配置**页设置 `download_path` 等选项并启动。

### 方式二：本地加载项

把 `xunlei` 目录复制到 HA 的 `/addons/xunlei/`（可通过 Samba 的 `addons` 共享或 SSH），刷新加载项商店即可看到本地加载项。

## 构建说明

`Dockerfile` 为多阶段构建，全部产物由本仓库定义：

```dockerfile
ARG GO_IMAGE="docker.m.daocloud.io/library/golang:1.22-bookworm"
ARG RUNTIME_IMAGE="docker.m.daocloud.io/library/ubuntu:20.04"
ARG XLP_VERSION="v3.20.2"
```

1. **builder 阶段（Go）**
   - 下载 `https://github.com/cnk3x/xunlei/archive/refs/tags/v3.20.2.tar.gz`（失败回退 `codeload.github.com`）；
   - 下载官方 SPK：amd64 为 `nasxunlei-DSM7-x86_64.spk`，arm64 为 `nasxunlei-DSM7-armv8.spk`（`https://down.sandai.net/nas/`），按源码 `go:embed` 约定命名放入 `spk/`；
   - `GOPROXY` 按 `goproxy.cn → mirrors.aliyun.com/goproxy/ → proxy.golang.org` 依次重试，`CGO_ENABLED=0` 静态编译 `./cmd/xlp`，版本号写入 `main.version`。
2. **runtime 阶段（Ubuntu 20.04）**
   - 重写 `/etc/apt/sources.list`，按 **阿里云 → 北外 → Ubuntu 官方**（arm64 用 `ubuntu-ports`）顺序回退，安装 `nginx jq ca-certificates tzdata`；任一源可用即继续，避免某镜像站在 HA 所在网络不可达时 `apt-get` 以退出码 100 失败；
   - 构建期用 `policy-rc.d` 阻止服务自启，`DEBIAN_FRONTEND=noninteractive`；
   - 拷贝 builder 产出的 `/out/xlp` 与 `rootfs/`（`start.sh` + nginx 模板）。

构建参数均可覆盖：`XLP_VERSION`、`GO_IMAGE`、`RUNTIME_IMAGE`、`APT_MIRROR`、`SPK_BASE_URL`。默认镜像站选用 `docker.m.daocloud.io`（直连 Docker Hub 在部分网络下不可达）；如你有其他可用镜像站或代理，改 `GO_IMAGE` / `RUNTIME_IMAGE` 即可。

## 访问方式

- **Ingress（推荐）**：加载项页面 → **打开 Web UI**，或在加载项页面右上角菜单开启 **在侧边栏显示**。
- **直连**：`http://<HA主机IP>:2345/`。

详细说明（选项、权限、Ingress 实现原理、常见问题）见 [`xunlei/DOCS.md`](xunlei/DOCS.md)。

## 说明

- 本加载项自行编译并运行上游 `xlp`，沿用参考仓库的 AppArmor/权限策略（`privileged: [SYS_ADMIN]` 用于 chroot 与 bind mount），仅在外部增加 nginx 做 Ingress 子路径适配；未修改迅雷程序本身，仅供学习研究测试使用。
- 共享目录挂载依赖 `config.yaml` 的 `map`，必须是 `- share:rw` / `- media:rw` 这种**字符串**形式；写成 `- share: rw` 是字典且缺 `type` 字段，Supervisor 会静默跳过（仅日志提示 `invalid map entry missing the 'type' field, skipping`），容器里就不会挂载 `/share`、`/media`。加载项启动时不再校验挂载点；下载完成但宿主机看不到文件时，请检查 Supervisor 日志中是否有上述提示。
- 直连端口固定为 2345（与参考加载项一致）；如需修改，可自行改为 `host_network: true` 并在 `start.sh` 中调整端口与端口映射。
