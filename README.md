# Marmot Android

<p align="center">
  <img src="docs/icon.png" width="128" alt="Marmot icon">
</p>

基于 [yamabiko](https://github.com/AFK-in-RL/yamabiko) 的安卓客户端。核心的完整文档：[简体中文](README.zh.md) · [English](README.upstream.md) · [日本語](README.ja.md)。Jetpack Compose 界面 + Flutter 业务层 + Kotlin `VpnService`：TUN 的每个包直接送进 gomobile 绑定的 Go 核心（`mobile.StartPacketTunnel` / `PacketFlow`），不经过 tun2socks，也没有本地 SOCKS 中转。

**服务端兼容性**：当前使用 [yamabiko 314.67](https://github.com/AFK-in-RL/yamabiko/commit/9e80629aa1fc72381b40dcb1618c39992d7042dc) 和 [tsubasa 314.67 后续修订版](https://github.com/AFK-in-RL/tsubasa/commit/e06cc89237427763668f77b8517386c28983a465)。握手协议仍为 v2，兼容 310–314 系列服务端。部分新功能需同步升级服务端。如果日志显示 `the peer speaks 1 to 1, this build 2 to 2`，请升级旧服务端。

## 切换界面风格

进入 **设置 → 界面风格**，点选后立即生效，下次启动沿用。切换外观不会切换节点或重启 VPN。原生界面覆盖仪表盘、流量、节点、设置四个标签页。导入链接、订阅管理、节点编辑、分流、分应用代理、目的地、直连候选、流量明细、日志和更新等详情页使用同一套 Compose 主题，返回时保留原标签页。

| 风格 | 主要区别 |
| --- | --- |
| [Material 3 Expressive](https://m3.material.io/)（默认） | 动态配色、分段按钮、宽松布局 |
| [ColorOS 17 · COUI](https://github.com/ItosEO/COUI-Kit) | 胶囊按钮、分段控件、开关和滑杆；Android 12 起可选 |
| [HyperOS 4 · Miuix](https://github.com/compose-miuix-ui/miuix) | 大标题、紧凑卡片、Miuix 开关和按钮 |
| 经典 Flutter | 恢复原有界面；也可从这里的设置切回 Compose |

三种 Compose 布局都集成了 [Mochi](https://github.com/feice11/mochi-compose) 按压形变、跟手和回弹反馈。**按住底栏左右滑动**，选中块会跟随手指，松手切到最近的标签页；也可以直接点按。

**设置 → 液态玻璃 · [LiquidDroid](https://github.com/NiladriHazra/LiquidDroid/tree/3896a6a96ae284210b48272cc05526c038095595/library/portable)** 在三种 Compose 布局中共用同一个开关。卡片透出渐变背景，悬浮底栏透出滚动内容，仍可滑动选页。Android 12 起支持实时模糊和底栏模糊调节，Android 13 起支持边缘折射。旧系统或软件渲染时改用带高光描边的实色表面。经典 Flutter 界面沿用自己的玻璃效果。

**设置 → 外观与主题** 可切换明暗模式、选择主题色。Compose 通过 [MaterialKolor](https://github.com/jordond/MaterialKolor) 生成配色；在「设计参数」中可调圆角、间距、字号和阴影。

在 **节点** 页拖动左侧手柄即可排序，松手后保存。不改变当前连接的节点。排序基于 [Reorderable](https://github.com/Calvin-LL/Reorderable)，搜索时需先清空筛选；使用读屏时可在手柄上选择「上移」或「下移」。

## 能做什么

- **隧道**：走 [tsubasa](https://github.com/AFK-in-RL/tsubasa) 协议，专治丢包链路——FEC 前向纠错（线路长时间无丢包时修复包降到约 1/100）、4 路并发、QUIC / TLS 伪装、Chrome QUIC 握手（`look=quic`，SNI 留空由核心选择）、端口跳跃（默认每 30 秒换一次端口）、MTU 可调。
- **传输**：Android 使用 UDP 连接服务端，隧道内仍支持 TCP 应用。导入 `faketcp`、`faketcp-auto` 和旧版 `tcp`、`auto` 链接时，客户端会使用服务端的 UDP 入口，不会建立原始 TCP 连接。请确认服务端已开放对应的 UDP 端口。
- **新版链接**：`ports=` 可指定 1 至 8 个不重复的 UDP 端口，例如 `ports=443,8443`。核心只使用列出的端口，请确认服务端在这些端口可达。可搭配 `also=` 备用地址；`via=` 中继与这两项互斥。使用这些参数或多通道分流时，不启用客户端定时跳端口。`ip=` 可以是固定 IPv4 地址或 `-multi` 服务端提供的 IPv4 网段。网段模式会为本次安装选择稳定的地址；若设备间地址冲突，请手动分配不同的地址。
- **分流**：`规则模式` / `全局模式` 一键切换。域名规则（后缀 / 域名 / 关键词 → 直连 / 隧道 / 拦截 / 通道）+ 域名试查 + 最近判定 + 实时连接。常驻规则包：10 个 Loyalsoldier 列表（广告拦截 216,499、GFW 4,493、代理常用 26,858、国内域名直连 108,294、Apple / Google / iCloud / 内网 / GreatFire / 非中国 TLD，共 35.7 万条），首次打开自动下载、每天检查更新；国内网段 4,100+ 条直连，7 天自动更新。自定义规则集可从 URL 导入 YAML / Clash / dnsmasq / 纯域名 / IPv4 CIDR，支持按条开关、24h 刷新，出口可选直连 / 隧道 / 拦截。
- **分应用代理**：不启用 / 仅选中 / 排除选中，从系统应用列表里勾；下次连接生效。
- **流量账本**：流量页可切 日 / 周 / 月（账本保留 30 天明细）；今日流量、流量分布、域名排行（最多 200 条，带搜索）、应用排行、直连候选（一键「设为直连」）、直连节省、时段分布。
- **多节点 / 订阅**：节点列表（选点、复制分享链接、编辑参数、拖动排序、菜单删除）、`tsubasa://` 链接导入、订阅 URL 拉取、节点测速（经隧道下载 10 MB）。
- **外观**：浅色 / 深色 / 跟随系统；7 套配色；三种 Compose 布局、独立玻璃开关和经典 Flutter 界面。
- **省电**：连接空闲时 TUN 读循环用 poll() 睡眠（之前空转吃满一个核）；呼吸光斑只在屏幕上时跑（8 fps），退后台停表；退到后台停止轮询，熄屏时 VPN 服务里的循环放慢；核心根据可用内存为并发连接分配共享缓冲预算。
- **吞吐**：TUN 读循环按批最多 128 包，一次 JNI 交给 Go 核心；前台 1 s 刷新，后台 15 s，仅降辅助心跳，数据面不降速。
- **快捷设置**：轻点 Android 控制中心的 Marmot 磁贴可开关 VPN，没有配置时自动打开 App；长按磁贴可直接打开 Marmot，不改变 VPN 状态。
- **诊断**：诊断日志、域名试查、IP 归属查询（ip-api.com 标注地址，Cloudflare 查询出口地区；可关闭，省电模式下均停用）、检查更新（GitHub Releases）。

## 截图（经典 Flutter）

| 仪表盘 | 流量 |
| --- | --- |
| ![仪表盘](docs/screenshots/app-dashboard.png) | ![流量](docs/screenshots/app-traffic.png) |
| **代理** | **设置** |
| ![代理](docs/screenshots/app-nodes.png) | ![设置](docs/screenshots/app-settings.png) |

## 下载安装

从 [GitHub Releases](https://github.com/lukar0610/marmot-android/releases/latest) 下载正式签名的 APK。绝大多数手机选 `arm64-v8a`，旧款 32 位设备选 `armeabi-v7a`，x86_64 模拟器选 `x86_64`。每个版本同时提供 `SHA256SUMS.txt` 和[应用内更新清单](https://github.com/lukar0610/marmot-android/releases/latest/download/yamabiko-android-update.json)。

需要 Android 7.0 及以上。装好后第一次连接会弹系统的 VPN 授权。若旧测试包签名不同，Android 会拒绝覆盖安装；请先备份节点和订阅，再卸载旧包。卸载会清除应用数据。

## APK 签名与发布

在仓库的 [Settings → Secrets and variables → Actions](https://github.com/lukar0610/marmot-android/settings/secrets/actions) 添加四个 **Repository secrets**：

| 名称 | 值 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 正式签名密钥库文件的单行 Base64，不是文件路径 |
| `ANDROID_KEYSTORE_PASSWORD` | 密钥库密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_KEY_PASSWORD` | 私钥密码；若与库密码相同，请再填一次 |

已发布过正式版时请复用原签名密钥。仅首次签名且没有密钥时，在自己的电脑上用 JDK 的 `keytool` 创建一次，并将密钥库和密码离线备份。以下命令在仓库外生成密钥库，使用 PKCS12 时两个密码相同：

```sh
keytool -genkeypair -keystore "$HOME/marmot-release.p12" -storetype PKCS12 \
  -alias marmot -keyalg RSA -keysize 3072 -validity 10000
# 已在本机登录 GitHub CLI 时，直接通过标准输入设置密钥库 Secret：
base64 < "$HOME/marmot-release.p12" | tr -d '\r\n' | gh secret set ANDROID_KEYSTORE_BASE64 -R lukar0610/marmot-android
```

1. 每次发版同时递增 `mobile/trial/pubspec.yaml` 的版本和构建号，例如 `2.10.0+72`，同步 `mobile/trial/lib/theme.dart` 中的 `kAppVersion` 为 `2.10.0`。
2. 新增 `docs/releases/<版本>.md`，包含 `## 简体中文` 和 `## English` 两节，参见 [2.10.0](docs/releases/2.10.0.md)。这份日志同时用于 Release 正文和应用内更新。
3. 推送到默认分支并命中 `apk` 工作流路径时自动发布，或在 [Actions → apk](https://github.com/lukar0610/marmot-android/actions/workflows/apk.yml) 选择默认分支手动运行。取消勾选 `publish` 只生成构建产物。发布使用工作流自带的 `GITHUB_TOKEN`，无需个人令牌。已有的 `v<版本>` 标签不会被覆盖。

构建和签名在不同的 runner 上执行。`intermediate-apks` 是临时测试包，正式安装请使用 Releases。四项密钥均缺失时，推送仅产生测试包，手动要求发布会报错；配置不全或签名校验失败时停止发布。

## 从源码构建

本分支使用 GitHub Actions：[apk](.github/workflows/apk.yml) 构建各 ABI 的 APK，产物名为 `marmot-android-apk`；[android](.github/workflows/android.yml) 运行测试和模拟器检查。工作流使用 `go.mod` 指定的 Go 版本、JDK 17、Android SDK `platforms;android-37.2` 和 Flutter 3.47.1。

1. 构建 Go 核心 AAR（在仓库根目录）：

        mobile/trial/tool/build_android_core.sh

2. 构建 APK：

        cd mobile/trial
        flutter pub get
        flutter build apk --release --split-per-abi

产物在 `build/app/outputs/flutter-apk/app-<abi>-release.apk`（arm64-v8a、armeabi-v7a、x86_64）。

## 代码在哪

- `mobile/trial/lib/` —— `shell_style.dart`（风格选择）、`compose_shell.dart`（状态和操作桥）、`main.dart`（入口和经典界面）、`pages/`（仪表盘 / 流量 / 代理 / 设置，以及分流规则、分应用代理、订阅等子页）、`app_state.dart`、`models.dart`、`theme.dart`、`design.dart`、`widgets.dart`、`glass.dart`。
- `mobile/trial/android/` —— `MainActivity.kt` 承载 Flutter 和 Compose；`MarmotShell.kt`、`ShellTheme.kt`、`ColorOs.kt`、`Overview.kt`、`Nodes.kt`、`Preferences.kt` 实现原生主界面；`YamabikoVpnService.kt` 连接 TUN 和核心。
- `mobile/trial/packages/yamabiko_core/` —— Go 核心的 MethodChannel 桥。
- `mobile/trial/tool/` —— AAR 构建脚本、更新清单脚本。
- `internal/`、`cmd/`、`gui/` —— 上游 yamabiko 的共享核心与桌面面板，未改动。

## 许可

[PolyForm Noncommercial License 1.0.0](LICENSE)，与上游一致：仅限非商业用途。上游要求保留的声明在 [NOTICE](NOTICE)（`Required Notice: Copyright 2026 AFK-in-RL`）。本仓库相对上游改了什么见 [NOTICE.md](NOTICE.md)。

上游核心的完整说明（配置、桌面面板、协议细节）在 [README.upstream.md](README.upstream.md)。
