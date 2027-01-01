# Xunlei(迅雷)

本加载项基于 [cnk3x/xunlei](https://github.com/cnk3x/xunlei) **v3.20.2** 源码编译 `xlp` 启动器实现（配置与行为参考 [waxgourd/addons → xunlei](https://gitcode.com/waxgourd/addons/tree/master/xunlei)），并新增 **Home Assistant Ingress** 支持。

- `xlp` 3.20.2 由加载项 `Dockerfile` 从 cnk3x/xunlei `v3.20.2` 源码静态编译，构建时下载官方迅雷 SPK 内嵌（首启无需联网下载）；运行时镜像为 Ubuntu 20.04 + nginx + jq。
- `xlp` 在 `/xunlei` 搭建 chroot 监狱并运行迅雷面板（内置 web，默认只监听本机）。
- 加载项叠加 nginx：**2345 直连**（与参考加载项一致）+ **8099 Ingress**（侧边栏/加载项页面打开）。
- 数据与下载目录：`/data/data` 通过环境变量 `XL_DIR_DATA` 交给 xlp，`download_path` 通过 `XL_DIR_DOWNLOAD` 交给 xlp（单个目录，默认 `/share`）；xlp 在 chroot 内按相同路径自动 bind（面板里显示的就是真实路径）。

## 配置项

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `download_path` | `/share` | 下载保存路径（**单个目录**，如 `/share`、`/share/xunlei`、`/media`）。必须是绝对路径（不能是 `/`，不能含 `.`/`..`/空格/引号，不能在 `/xunlei` 内），不存在会自动创建。该值直接写入环境变量 `XL_DIR_DOWNLOAD`，**迅雷面板内的下载路径就是该路径本身**。 |
| `prevent_update` | `true` | 是否阻止迅雷套件自动更新，对应环境变量 `XL_PREVENT_UPDATE`。开启时 xlp 把迅雷的更新检查指向本机（`-update_url http://127.0.0.1:<port>`），保持内嵌官方 SPK 版本；关闭后迅雷可在运行中自行升级（可能与本加载项不兼容，一般建议保持开启）。 |
| `user` | 空 | 可选。面板 HTTP Basic Auth 用户名，需与 `password` 同时设置才生效；`password` 有值而 `user` 留空时默认为 `admin`。 |
| `password` | 空 | 可选。面板 HTTP Basic Auth 密码，留空表示不启用面板认证。 |

> 从旧版升级时，若之前保存的 `download_path` 是多目录写法（如 `/media:/share`），启动脚本会打印告警并**只使用第一项**（`/media`），其余忽略；请在加载项页面的「配置」里改成单个目录后保存重启。要更换下载位置，修改该选项并重启加载项即可（旧目录中的文件不会自动迁移）。宿主机共享目录只有 `share`、`media` 在 `config.yaml` 的 `map` 里映射进了容器，填其他路径（如 `/mnt`）时该目录位于容器可写层，不会出现在宿主机共享中。
>
> 以上选项请都在加载项页面「配置」里修改（直接改 `config.yaml` 的 `options` 只是默认值，已保存过选项的加载项不会跟着变）。

## 访问面板

### 1. Ingress（推荐）

- 加载项页面 → **打开 Web UI**；或在加载项页面右上角菜单开启 **在侧边栏显示**（面板标题「迅雷」）。
- 入口：`/api/hassio_ingress/<token>/`，由 Home Assistant 负责登录认证；**仅管理员可见**（可在 `config.yaml` 中设置 `panel_admin: false` 对所有用户开放）。
- 若配置了 `user`/`password`，加载项在 Ingress 请求中自动携带凭据，**不会二次弹窗**；没有配置时任何人只要登录 HA 即可进入面板。
- 实现方式：HA Core 转发时附带 `X-Ingress-Path` 头（如 `/api/hassio_ingress/AbC...`），nginx 把面板页面与内嵌 JS 中写死的 `/webman/...`、`/websocket` 根路径改写为该前缀，同时改写 `Location` 与 `Set-Cookie` 的 Cookie Path，并把重定向保持为相对地址（`absolute_redirect off`），避免跳出 Ingress 前缀。

### 2. 2345 端口直连

- 浏览器访问 `http://<HA主机IP>:2345/`，与参考加载项的访问方式一致（Supervisor 将容器 2345 映射到宿主机 2345）。
- 加载项页面的「打开 Web UI」按钮指向 `http://[HOST]:[PORT:2345]/`。
- 若配置了 `password`，直连时浏览器会弹出 Basic Auth 登录框（由 xlp 面板校验）；未配置密码时直连无需登录，**请勿将 2345 端口暴露到公网**。

## 存储位置

| 内容 | 容器内路径 | 说明 |
| --- | --- | --- |
| 下载目录 | `<download_path>`（`XL_DIR_DOWNLOAD`） | 面板内显示的即该真实路径（chroot 内同路径 bind），`share` / `media` 下的文件落在宿主机共享目录，Samba / 媒体库直接可见 |
| 登录态 / 任务数据 | `/data/data`（`XL_DIR_DATA`） | 保存在加载项数据目录，容器重建不丢失；卸载加载项或清除数据会丢失 |
| 迅雷程序本体 | `/xunlei/var/packages/pan-xunlei-com` | 每次启动由 xlp 从内嵌 SPK 解包，无需持久化 |

## 权限说明

- `map`（`config.yaml`）：`- share:rw`、`- media:rw`，由 Supervisor 把宿主机的 `share`、`media` 目录挂进容器（容器的 `/share`、`/media`），下载文件才能真正落到宿主机。**必须写成字符串形式**（或字典 `{type: share, read_only: false}`）：写成 `- share: rw` / `- media: rw`（字典但没有 `type`）会被 Supervisor 判为「缺少 type 字段」**静默跳过**，容器里不会挂载。**`map` 的修改只有在 Supervisor 重建容器时才生效**（加载项商店重新加载 → 重启，或卸载重装）。
- `privileged: [SYS_ADMIN]`：`xlp` 需要 `chroot` 与 `bind mount` 搭建监狱并绑定下载目录，首次安装/升级时 HA 会提示安全确认。
- `apparmor: true`：使用加载项自带的 `apparmor.txt`（沿用参考仓库策略，另放行 `/media/**`、`/share/**`、`/data/**` 的挂载与 nginx 运行所需路径）。
- 未使用 `host_network`：2345 通过 Supervisor 端口映射发布；Ingress 的 8099 仅监听容器网络，不发布到宿主机。

启动脚本不再校验共享目录是否为挂载点（由 Supervisor 的 `map` 决定）；若下载完成但宿主机 `share`/`media` 里看不到文件，请优先检查 Supervisor 日志里的 `map` 解析结果（见下方 FAQ）。

## 常见问题

**构建时下载失败（源码 / SPK / Go 模块 / 镜像）？**
构建联网步骤及回退顺序（日志中以 `==> ` 开头，可直接看到停在哪一步）：
1. 拉取构建镜像 `GO_IMAGE`（默认 `docker.m.daocloud.io/library/golang:1.22-bookworm`）与 `RUNTIME_IMAGE`（默认 `docker.m.daocloud.io/library/ubuntu:20.04`）——直连 Docker Hub 在部分网络不可达，故默认走 daocloud 镜像站；
2. 下载 cnk3x/xunlei `v3.20.2` 源码：`github.com` → `codeload.github.com`；
3. 下载官方 SPK：`https://down.sandai.net/nas/nasxunlei-DSM7-x86_64.spk`（arm64 为 `nasxunlei-DSM7-armv8.spk`）；
4. Go 依赖：`goproxy.cn` → `mirrors.aliyun.com/goproxy/` → `proxy.golang.org`；
5. apt 安装 nginx/jq：阿里云 → 北外 → Ubuntu 官方（arm64 用 `ubuntu-ports`）。

**Ingress 打开白屏 / 跳回 HA 首页？**
先确认直连 `http://<HA主机IP>:2345/` 能正常看到面板：
- 直连也打不开 → 查看加载项日志中 `xlp` 的输出（首次启动需解包内嵌 SPK，等待约 10-30 秒）；
- 直连正常但 Ingress 不正常 → 查看日志中 nginx 是否有请求记录，并确认浏览器地址栏前缀为 `/api/hassio_ingress/<token>/`。

**面板里看不到我的下载？**
迅雷面板中下载路径显示为 `download_path` 的值（默认 `/share`），对应容器内同名的真实路径；其中 `/share`、`/media` 来自宿主机共享目录。到「文件编辑器 / Samba / 媒体浏览器」对应的 `share` / `media` 共享下查看即可。若填的是 `/mnt` 这类未在 `map` 中映射的路径，文件只存在于容器内，宿主机看不到。

**下载完成但宿主机 share / media 里看不到文件？**
本加载项启动时不再校验挂载点，这种情况说明 Supervisor 没有把共享目录挂进容器（`config.yaml` 的 `map` 未生效），下载只写进了容器临时层。原因是 `map` 写法不对时会被 Supervisor 静默丢弃，按顺序处理：
1. 打开 `/addons/xunlei/config.yaml`，确认是**字符串形式**（列表项是字符串，不是 `键: 值` 的字典）：
   ```yaml
   map:
     - share:rw
     - media:rw
   ```
   注意：写成 `- share: rw` / `- media: rw` 是 YAML 字典 `{share: rw}`，Supervisor 要求字典里必须有 `type` 字段，因此会**静默跳过**整条（Supervisor 日志里会出现 `invalid map entry missing the 'type' field, skipping`），容器里就没有 `/share`、`/media` 挂载。等价的字典写法是 `- type: share` + `read_only: false`。
2. 换个文件（如 `Dockerfile`）触发「重新加载」：**加载项商店 → 右上角 ⋮ → 检查更新**，然后到加载项页面**重新构建 / 重启**；
3. 仍不行：**卸载本加载项后重新安装**（卸载会清空 `/data`，登录态需重新扫码），`map` 会在重新安装时重新登记；
4. 若你改的是加载项页面「配置」里的选项，那只影响 `download_path`/`prevent_update`/`user`/`password`，`map`/端口/Ingress 等属于 `config.yaml`，必须在文件里改。

**修改 `download_path` 后没生效？**
先看加载项日志第一行 `读取 /data/options.json：download_path=...`，它打印的是启动脚本**实际读到**的值，据此分两种情况：
1. **日志里还是旧值** → 新值没传给加载项：
   - 正确改法是在加载项页面 → **配置** → 修改 `download_path` → 保存（Supervisor 会写入 `/data/options.json` 并重启加载项）。
   - 如果你改的是 `/addons/xunlei/config.yaml` 里的 `options.download_path`，那只是**安装时的默认值**；加载项一旦在「配置」页面保存过选项，Supervisor 会以保存的用户选项为准（合并时用户选项覆盖 YAML 默认值），之后再改 YAML 不生效。改 YAML 后还需商店 ⋮ → 检查更新（重新加载）才会被 Supervisor 重新读取。
   - 日志里出现 `检测到 download_path 变更：旧 → 新` 说明这次确实读到了新值。
2. **日志里已是新值** → 配置已生效，但迅雷没跟着变：`XL_DIR_DOWNLOAD` 是传给迅雷的**候选下载目录**（只含 `download_path` 一个目录，此时默认值即它）；迅雷会在自己的数据目录（`/data/data/.drive` 里的设备配置）和账号侧记住上次选择的下载目录，不会因为候选列表变了就自动切换。需要到迅雷面板里改选下载路径（新建任务时选择保存位置，或在面板的下载/设置中调整默认路径）。
3. 另外仅对新任务生效，已开始的任务仍保存在原目录。

**直连 2345 端口被占用？**
本加载项与参考加载项一样固定使用 2345 端口，Supervisor 会提示端口冲突，请先停用占用 2345 的其他加载项或服务。

**登录态丢失 / 需要重新扫码？**
登录态在 `/data/data`；卸载加载项、清除加载项数据或重建容器数据卷会丢失。

## 免责声明

迅雷套件版权归深圳市迅雷网络技术有限公司所有；本加载项仅封装运行官方程序，未修改迅雷程序本身，仅供学习研究测试使用。
