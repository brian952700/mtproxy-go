# mtproxy-go

[![自动检查](https://github.com/brian952700/mtproxy-go/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/brian952700/mtproxy-go/actions/workflows/check.yml)

在 Debian VPS 上安装 [9seconds/mtg](https://github.com/9seconds/mtg) 和中文管理菜单。安装后输入 **`mt`** 查看状态、连接链接、诊断与卸载选项。

## 一键安装或升级

在使用 systemd 的 Debian 10 及以上系统中，以 root 运行。支持 AMD64 和 ARM64，需要可用的 Debian 软件源、`curl` 和 CA 证书。

```bash
curl -fsSL https://raw.githubusercontent.com/brian952700/mtproxy-go/main/install-mtg.sh -o install-mtg.sh && bash install-mtg.sh
```

[直接下载 install-mtg.sh](https://raw.githubusercontent.com/brian952700/mtproxy-go/main/install-mtg.sh) · [查看安装源码](install-mtg.sh) · [查看管理菜单](mt)

> **已有用户直接重跑上面的命令。** 无需卸载，无需重新导入 Telegram 链接。识别到本仓库的历史安装后，原样保留 `/etc/mtg.toml`、代理密钥、服务文件和开机启动设置。没有菜单的旧版本也会补装 `mt`。

| 场景 | 脚本行为 |
| --- | --- |
| 全新安装 | 安装 mtg v2.3.0、生成随机密钥、启用开机自启，显示可获取的 IPv4 / IPv6 链接 |
| 相同版本或已有更高版本 | 刷新菜单，跳过程序替换和重启，不降级 |
| 已有较旧版本 | 校验发行包、用候选程序读取原配置，再原子替换。运行中的服务会短暂重启，检查失败时恢复旧程序。已停止的服务保持停止 |
| 无法识别程序版本 | 跳过程序替换并提示，避免覆盖自定义版本 |
| 文件残缺、同名程序或服务定义冲突 | 停止自动处理，保留已有文件，先检查报错路径 |

安装器支持本项目旧版的静态 `mtg` 账户和 `DynamicUser` 服务。手动改过单元文件、增加 systemd 覆盖项或替换过已记录程序时，请先检查 `systemctl cat mtg`。不要通过删除配置或安装记录来强行重装。

## 首次安装的可选参数

默认端口为 **TCP 3128**，Fake TLS 域名为 **`addons.mozilla.org`**。在防火墙和服务商安全组放行所选 TCP 端口，双栈主机需要分别检查两种地址族。

下载后可以指定域名与端口，例如使用默认域名和 443 端口。

```bash
bash install-mtg.sh addons.mozilla.org 443
```

域名仅填写主机名，省略协议和路径。已有安装传入参数时会拒绝修改，请用菜单 8 或 9 完成变更。**连接链接包含代理密钥，请勿公开发送、截图或粘贴到 Issue。**

## 管理菜单

```bash
mt
```

首页显示实际程序版本、服务状态、开机启动、运行时间、内存、监听配置、域名、路由和时钟同步状态。首页只读取本机信息。

| 选项 | 功能 |
| --- | --- |
| 1 | 分别显示可用的 IPv4、IPv6 Telegram 链接 |
| 2 / 3 | systemd 详细状态 / 最近 30 条日志 |
| 4 / 5 / 6 | 启动 / 停止 / 重启，启动和重启后核验主进程与监听端口 |
| 7 | 检查时钟、回环 TCP、双栈出站，运行 `mtg doctor` |
| 8 | 修改端口，保留密钥，需更新客户端链接 |
| 9 | 修改 Fake TLS 域名，确认后生成新密钥，旧链接失效 |
| 10 / 11 | 从本仓库 main 获取安装器，分别更新至仓库指定的程序版本 / 更新管理菜单 |
| 99 / 0 | 完全卸载 / 退出 |

修改前需要输入 `CHANGE`。端口与域名编辑仅支持本安装器生成的标准格式。会先检查新配置，再替换目标文件。正常升级不执行这两项修改。

### 完全卸载

输入 `mt`，选择 **99**，输入 **`UNINSTALL`**。卸载会停止服务，移除程序、配置、密钥、服务单元、菜单、安装记录和本项目专用静态账户。动态账户交给 systemd 管理。

`/etc/mtg.toml.bak` 默认保留，只有额外输入 `DELETE-BACKUP` 并确认卸载才会删除。手动下载的安装脚本、系统共享依赖、时钟服务和系统日志保留。

## 连接排查

先在 `mt` 中选 **7**。本机 TCP 监听正常、能生成公网链接，都不能单独证明外网客户端可以连接。

| 现象 | 排查方法 |
| --- | --- |
| 服务在运行，Telegram 一直连接中 | 检查 `timedatectl status` 和 `mtg doctor /etc/mtg.toml` 的时间偏差。新装会识别现有时间服务，必要时尝试启用系统校时。升级只检查状态 |
| 有 IPv6 但没有链接 | 检查 `ip -6 addr show scope global` 和 `ip -6 route show default`。只有 `fe80::` 地址时联系服务商核对地址与网关 |
| 有链接但客户端不通 | 核对公网地址、NAT 映射和防火墙。通过另一台有对应网络的设备测试实际端口。代理的出站协议偏好与客户端入站协议相互独立 |
| SNI-DNS 地址不匹配 | 第三方域名的解析地址通常不同于 VPS 地址。结合时钟、TLS 证书与数据中心检查结果判断 |
| 菜单未写入或没有取得链接 | 已启动的代理会保留。修复磁盘或网络问题后，重跑安装命令或在菜单中选 1 |
| 老版本 Debian 安装依赖失败 | 先检查软件源和 CA 证书能否使用，脚本不会擅自替换软件源或关闭 TLS 校验 |

## 维护与测试

- 单文件安装器内含完整 `mt`。调整菜单时同步更新 `MT_MENU` 之间的内容，CI 会逐字比对。
- 发行包按架构固定版本与 SHA256。升级版本时请同步核对两个架构的官方发行包、路径和摘要。
- `bash check.sh` 运行 Bash 语法检查、ShellCheck、内嵌菜单与原安装命令检查。
- `bash check.sh --integration 12` 使用 Docker 在隔离的 Debian 12 容器内运行真实 mtg。CI 并行测试 Debian 10、11、12、13。只有 Debian 10 测试镜像使用归档源。systemd、时钟和下载在测试中模拟，无需在宿主机上安装代理。

## 更新记录

- **管理菜单与升级保护**　新增旧版识别、安装记录、更新回滚、独立菜单恢复、端口与域名确认修改，以及保留备份的卸载流程。
- **网络和可用性**　区分本机双栈路由、TCP 监听和外部连接。增加时钟同步检查、下载超时、固定摘要和按需诊断。
- **早期版本**　支持 Debian 10 及以上、自动打印 Telegram 链接、单文件内嵌管理菜单。
