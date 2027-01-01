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



**直连 2345 端口被占用？**
本加载项与参考加载项一样固定使用 2345 端口，Supervisor 会提示端口冲突，请先停用占用 2345 的其他加载项或服务。

**登录态丢失 / 需要重新扫码？**
登录态在 `/data/data`；卸载加载项、清除加载项数据或重建容器数据卷会丢失。

## 免责声明

迅雷套件版权归深圳市迅雷网络技术有限公司所有；本加载项仅封装运行官方程序，未修改迅雷程序本身，仅供学习研究测试使用。
