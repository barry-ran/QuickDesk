<p align="center">
  <img src="docs/image/logo.png" alt="QuickDesk" width="104">
</p>

<h1 align="center">QuickDesk</h1>

<p align="center">
  <strong>内置 MCP 的开源远程桌面</strong><br>
  Windows · macOS · Android · Web　｜　局域网直连 · 多设备屏幕墙 · 私有化部署
</p>

<p align="center">
  <a href="https://github.com/barry-ran/QuickDesk/releases/latest"><img src="https://img.shields.io/github/v/release/barry-ran/QuickDesk" alt="最新版本"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-windows.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-windows.yml/badge.svg" alt="Windows 构建"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-macos.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-macos.yml/badge.svg" alt="macOS 构建"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-android.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-android.yml/badge.svg" alt="Android 构建"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/webclient.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/webclient.yml/badge.svg" alt="Web 构建"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/barry-ran/QuickDesk" alt="许可证"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>中文</strong>　｜　
  <a href="https://github.com/barry-ran/QuickDesk/releases/latest">下载</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="#屏幕墙">屏幕墙</a> ·
  <a href="#ai-与-mcp">MCP 接入</a> ·
  <a href="#私有化部署">自建服务</a> ·
  <a href="https://qm.qq.com/q/VON417Xdyo">QQ 交流群</a>
</p>

用 QuickDesk，你可以从手机连接自己的电脑，在浏览器里帮同事排查问题，或在一面屏幕墙上查看多台设备。只需要取文件时，选择**仅传文件**就能直接打开文件管理器。桌面端还提供 **MCP 服务器**，让 AI 助手在你授权的会话中读取画面、操作应用并核对结果。

![QuickDesk 桌面屏幕墙同时预览四台演示设备，分别展示文件管理、远程连接、访问设置与设备列表](docs/image/screenshot_wall_zh.png)

<p align="center">
  屏幕墙使用演示设备和示例画面 ·
  <a href="docs/image/screenshot_main_zh.png">主界面</a> ·
  <a href="docs/image/screenshot_devices_zh.png">设备列表</a> ·
  <a href="docs/image/screenshot_access_zh.png">访问设置</a> ·
  <a href="docs/image/screenshot_files_zh.png">文件管理</a>
</p>

## 快速开始

### 选择客户端

在 [GitHub Releases](https://github.com/barry-ran/QuickDesk/releases/latest) 选择与你的系统和处理器匹配的安装包。**主控端**发起连接，**被控端**提供画面并决定允许哪些操作。

| 平台 | 最新正式版 [![QuickDesk 版本号](https://img.shields.io/github/v/release/barry-ran/QuickDesk?label=QuickDesk&display_name=tag)](https://github.com/barry-ran/QuickDesk/releases/latest) | 主控 | 被控 | 多设备屏幕墙 |
| --- | --- | :---: | :---: | :---: |
| [Windows x64](https://github.com/barry-ran/QuickDesk/releases/latest) | 下载以 `-setup.exe` 结尾的 Windows 安装包 | ✓ | ✓ | ✓ |
| [macOS](https://github.com/barry-ran/QuickDesk/releases/latest) | Apple 芯片选 `arm64`，Intel 选 `x64`，下载对应的 `.dmg` | ✓ | ✓ | ✓ |
| [Android](quickdesk-android/README.md) | 按设备架构下载 `arm64` 或 `arm32` [APK](https://github.com/barry-ran/QuickDesk/releases/latest) | ✓ | ✓ | — |
| [Web](WebClient/docs/设备接入与远控.md) | 打开已部署的网页，或下载 [QuickDesk WebClient 压缩包](https://github.com/barry-ran/QuickDesk/releases/latest) 自行部署 | ✓ | — | ✓ |

- **macOS 被控**需要按系统提示允许屏幕录制和辅助功能。
- **Android 被控**需要先启用无障碍服务，再点「开启被控」并同意屏幕采集。可选用 Shizuku 增强输入。手机作为被控端支持观看和控制，不提供文件服务。
- **浏览器**可直接发起连接。Web 主控页面与信令服务器的 `/admin/` 管理后台分开部署。

### 第一次连接

1. 在被控端打开 QuickDesk，确认「本机设备」显示在线。将 **9 位设备 ID** 和当前访问码通过可信渠道交给协助者。
2. 在主控端的「连接到远程」中选好权限，输入设备 ID 和访问码，点击「连接」。自建服务时，双方应使用同一个信令服务器。
3. 在被控端的「正在访问本机」中可以查看来访者并随时断开连接。需要自动更换访问码时，在「访问设置」中选择「最后一个连接断开后」或定时刷新。

| 连接权限 | 适合的场景 | 允许的操作 |
| --- | --- | --- |
| **远程控制** | 排查故障、操作应用 | 查看画面、发送键鼠输入，按授权使用剪贴板和文件功能 |
| **仅观看** | 观察任务进度、观看演示 | 查看画面和远端指针，不发送键鼠输入或剪贴板内容 |
| **仅传文件** | 上传资料、取回日志 | 直接浏览获准目录并传输文件，无需打开远程画面 |

受限权限需要被控端支持。切换会话模式时，被控端仍会核对权限。仅观看的邀请不能通过切换模式获得控制权。

## 连接与授权

桌面端的「设备列表」集中显示账号绑定的设备、收藏和连接日志。你可以为设备添加备注，或从最近连接记录中快速选择目标。被控端的「本机设备 → 访问设置」决定谁能连接、能做什么。

| 需要做什么 | 如何连接 |
| --- | --- |
| 连接自己的设备 | 双方登录同一账号，在「设备列表 → 我的设备」选择已绑定、已完成设备验证的在线设备 |
| 临时请人帮忙 | 在设备列表中为自己的设备创建临时邀请，指定权限、有效期和使用次数。对方输入设备 ID 和邀请码。用完可撤销 |
| 不分享密码 | 被控端开启「允许免密申请」。主控输入 ID，留空密码并申请连接。被控人核对身份和权限后，在 60 秒内决定是否同意 |
| 定期协助同一台设备 | 申请信任 1、7 或 30 天，被控人勾选信任并点击「允许并信任」。下次在桌面主控的「设备列表 → 已获授权的设备」中选择「直接连接」。被控人可在「访问设置 → 可信设备」中撤销 |
| 无人值守访问 | 设置独立安全密码。临时访问码可以单独关闭、手动更换、定时刷新或在最后一个会话结束后刷新 |
| 没有互联网 | 在被控端开启「局域网直连」，选择内网网卡。主控输入地址，例如 `192.168.1.20:53211`，再使用局域网专用码，或由双方核对 10 位校验码并确认 |

局域网直连无需云端信令或 TURN。局域网专用码与普通访问码分开使用。选择人工核对时，双方需在 90 秒内确认校验码一致。通过 HTTPS 打开的网页只能连接具有可信证书的 WSS 节点。内网节点仅提供 WS 时，请使用桌面端或 Android。

撤销云端信任或临时邀请会阻止后续连接。若要立即停止当前访问，还需断开现有会话。桌面被控端已有会话时会隐藏访问码并暂停新的人工审批。详见[连接授权、局域网配对与旧版兼容](docs/dev/连接授权与局域网直连.md)。

## 屏幕墙

桌面端和 Web 支持同时查看多台设备。桌面端从「远程会话」或「设备列表」打开**屏幕墙**。

1. 按用途**保存设备分组**，拖动调整位置，选择自动布局或固定网格。翻页、放大或还原预览时可保留已有连接。
2. 双击画面**放大预览**，确认目标显示器后再接管。按 `Esc` 释放当前接管，也可以打开独立控制窗口。桌面端的会话可以在标签与独立窗口之间移动，无需重连。
3. 使用**群控**时，先核对勾选的设备和权限，再开启键鼠同步。桌面端还可把文件或文件夹分发给多台已授权设备。
4. 在**异常列表**中定位离线、画面停滞或连接失败的设备，按需刷新或重试。预览画质会随可见数量、画面大小和网络状况调整。

设备状态为「未知」表示最近的在线信息无法确认。屏幕墙会跳过这些设备，避免误连。桌面主窗口或屏幕墙可见时，即使焦点移到其他应用也会定期校准。参见[屏幕墙操作与权限说明](docs/dev/屏幕墙交互设计与验收.md)。

## 远程桌面与文件

| 功能 | 用法 |
| --- | --- |
| 显示与输入 | 在全屏、缩放和多显示器之间切换，按需映射 Alt / Command。Android 支持触控、外接鼠标和软键盘 |
| 音视频 | 按设备记住画质和音频偏好。桌面端支持自动码率、帧率增强和 H.264、VP8、VP9、AV1 编码偏好，实际编码由双方协商 |
| 文件与剪贴板 | 在桌面双栏文件管理器中拖放、多选、排队传输。文件夹按 ZIP 传送。双方支持时，控制会话可交换文本和 PNG 图片 |
| 传输优先级 | 网络拥塞时文件传输自动降速。桌面端可以选择自动、远控优先或文件优先 |
| 会话录制 | 桌面主控从工具菜单或用 `Ctrl+Shift+R` 开始和停止录制。Web 主控可在支持 MediaRecorder 的浏览器中录制云端会话。登录 Web 端可通过缩略图查找并回放已上传的录像 |
| Windows 被控 | 支持隐私屏和虚拟显示器。两者需要 Windows 10 2004 或更高版本，虚拟屏还需要安装 IDD 驱动。支持自动锁屏的系统可设置在最后一个控制会话结束后锁屏 |

文件管理器只展示被控端允许访问的目录。macOS 被控端限定在当前图形用户的 `~/Downloads` 和 `~/Public` 内，并遵守系统权限。详见[文件传输与剪贴板](docs/dev/文件传输队列与剪贴板优化.md)。

### 连接诊断

- **连不上设备**时，查看连接进度，区分验证失败、信令不可用、被控端离线和首帧超时。桌面端可复制脱敏诊断报告。
- **能连接但画面卡顿**时，查看采集、编码、网络、解码和渲染耗时，以及帧率、码率和输入往返延迟。可先试自动码率或降低屏幕墙预览负载。
- **跨网直连不稳定**时，在主控端网络设置中启用强制 TURN 中继，再新建连接。桌面、Web 和 Android 均支持。此设置不改变已有会话或局域网直连，且需要可用的 [TURN 服务](docs/TURN服务器部署.md)。

## AI 与 MCP

桌面端内置 [MCP 服务器](docs/MCP接入指南.md)。接入 Cursor、Claude Desktop、Windsurf、VS Code 等客户端后，AI 助手可以在已授权的远程会话里读取屏幕、查找控件、执行操作和验证结果。

1. 点击 QuickDesk 底部状态栏的 **MCP**。单机使用可选默认的 `stdio`，将配置写入或复制到 AI 客户端后重启该客户端。
2. 建立远程会话，先让助手执行一个只读任务。例如，**“列出当前已连接设备，读取测试工作站上构建窗口的最后一条错误，先不要操作键盘或鼠标。”**
3. 多个 AI 客户端共用时可选 **HTTP/SSE**。本机默认地址为 `http://127.0.0.1:18080/mcp`。将 MCP 和桌面 WebSocket API 的网络访问限制在可信范围内。

桌面端提供 60 个 MCP 工具和 9 个提示模板。以下操作可以组合成一次远程任务。

- 通过 `list_connections` 确认目标，用 `get_ui_state` 和 `find_element` 进行 OCR 文字识别和控件定位。MCP 资源 `quickdesk://status` 和 `quickdesk://device/{deviceId}` 可查询连接与设备信息。
- 用 `wait_for_screen_change` 等待界面变化，再用 `verify_action_result` 检查结果。批量任务可以通过 `connect_device` 的 `show_window=false` 参数在后台建立会话。
- 可检索设备操作历史、录制工作流步骤、配置风险确认、急停和查看审计记录。被控端启用技能宿主后，可以加载系统信息、文件操作、Shell 等内置技能和自定义技能。

<details>
<summary>查看 MCP 配置界面与示例</summary>

![QuickDesk 的 MCP 模式和客户端配置入口](docs/image/screenshot_mcp_zh.jpg)

[接入指南](docs/MCP接入指南.md) · [典型场景](docs/典型场景Demo.md) · [工作流录制与回放](docs/dev/工作流录制与回放技术方案.md) · [人机协同与信任](docs/dev/人机协同与信任层技术方案.md)

</details>

## 私有化部署

通过设备 ID 跨网连接时，主控和被控端要使用同一套信令服务。信令镜像内含 Go 服务、管理后台、PostgreSQL 和 Redis。需要浏览器主控或跨网中继时，分别部署 WebClient 和 coturn。只用局域网直连时可跳过本节。

> [!IMPORTANT]
> **从 4.4 升级到 4.5** 时，先备份 PostgreSQL、Redis、录像和 `.env`，保留原数据目录。暂停旧服务写入，在已有数据库执行 [002_device_access.sql](SignalingServer/migrations/002_device_access.sql)，核对完成后再启动新服务。不要在同一数据目录同时运行两个实例。
>
> 建议使用包含[授权回执修复](https://github.com/barry-ran/QuickDesk/commit/670bd39e29714777d74176b18586d902044fe772)的 4.5.0.1 或更新版本，避免授权会话约 35 秒后断开。先更新信令服务，再更新被控端和主控端。

### 首次使用 Docker Compose

在 Linux x86-64 主机上准备 Docker、支持 `--wait` 的 Compose v2、curl 和 OpenSSL。以下命令会创建独立目录，生成数据库密码与管理员密码，并初始化空库。

```bash
(
  set -eu
  mkdir quickdesk-signaling
  cd quickdesk-signaling
  curl -fsSLO https://raw.githubusercontent.com/barry-ran/QuickDesk/master/SignalingServer/docker-compose.yml
  umask 077
  db_password=$(openssl rand -hex 24)
  admin_password=$(openssl rand -hex 24)
  printf '%s\n' DB_NAME=quickdesk_signaling "DB_PASSWORD=$db_password" \
    "ADMIN_PASSWORD=$admin_password" RUN_AUTO_MIGRATE=true DATA_DIR=./data > .env
  docker compose up -d --pull always --wait
  curl -fsS http://127.0.0.1:8000/health
)
```

1. 健康检查应显示 PostgreSQL 和 Redis 均为 `ok`。在服务器本机打开 `http://127.0.0.1:8000/admin/`。初始用户名为 `admin`，密码见 `quickdesk-signaling/.env` 的 `ADMIN_PASSWORD`。
2. 初始化成功后，将 `.env` 的 `RUN_AUTO_MIGRATE` 改为 `false`，在 `quickdesk-signaling` 目录执行 `docker compose up -d --wait`。保留 `.env` 和 `data/`。后续更改初始密码变量不会重置现有管理员。
3. 在后台「系统设置」中配置 API Key、允许的网页来源和 STUN/TURN。部署网页主控时，将完整来源（例如 `https://desk.example.com`）加入 Allowed Origins，不要把 API Key 写入网页资源。
4. 公网接入前，按 [TLS 配置指南](docs/信令服务器TLS升级指南.md) 为 `127.0.0.1:8000` 配置 HTTPS/WSS 反向代理并支持 WebSocket 升级。桌面端在「设置 → 网络」填写信令地址（例如 `wss://signal.example.com`）及对应的 API Key，重启后连接。

### 服务管理

- **管理后台**提供最近五分钟的 API 健康情况、连接趋势、实例资源、设备分组、用户与会话管理、管理员两步验证、审计导出和 Webhook 投递结果。使用 IP 白名单时请核对 `TRUSTED_PROXIES`，内部 Webhook 目标需核对 `WEBHOOK_PRIVATE_CIDRS`。详见[管理后台指南](SignalingServer/docs/管理后台.md)。
- **网页主控**需要将 WebClient 压缩包完整解压到 HTTPS 站点，保留 `remote.html` 和资源目录。客户端页面与后台 `/admin/` 用途不同。
- **跨网中继**可以配置多个 TURN 地址及短期凭据。网络限制 UDP 时可配置 TURN over TCP 或 TLS。参见 [TURN 部署指南](docs/TURN服务器部署.md)。

[信令服务器部署、离线安装与多实例](docs/信令服务器部署.md) · [服务端 API](SignalingServer/docs/user-api-docs.md) · [信令与在线状态设计](docs/dev/信令服务器API重构方案.md)

## 架构

设备 ID 模式下，信令服务负责注册、授权、会话协商和 ICE 配置分发。音视频、输入和文件通过 WebRTC 传输，优先直连，必要时经 TURN 中继。局域网模式由被控端在所选网卡上直接处理配对和信令。

```mermaid
flowchart TB
    AI["AI 客户端"] -->|stdio 或 HTTP/SSE| MCP["quickdesk-mcp"]
    MCP -->|WebSocket API| D["桌面主控"]
    D --> C["主控会话"]
    W["浏览器或 Android 主控"] --> C
    C <-->|HTTPS / WSS| S["信令服务与管理后台"]
    S <--> DB["PostgreSQL 与 Redis"]
    S <-->|HTTPS / WSS| H["Windows、macOS 或 Android 被控端"]
    C <-.->|局域网配对与信令| H
    C <-->|WebRTC 直连| H
    C <-->|中继| T["coturn"]
    T <-->|中继| H
```

| 目录 | 作用 |
| --- | --- |
| [QuickDesk](QuickDesk/) | Qt 6、QML 和 C++ 桌面端。通过原生消息与 Chromium Remoting 主控和被控进程通信，使用共享内存传递视频帧 |
| [WebClient](WebClient/) | Vue 3、Vite 和浏览器 WebRTC 主控 |
| [quickdesk-android](quickdesk-android/) | Flutter 客户端及 Android 原生采集和输入服务 |
| [SignalingServer](SignalingServer/) | Go、Gin、GORM、数据库迁移与[管理后台](SignalingServer/web/) |
| [quickdesk-mcp](quickdesk-mcp/) · [quickdesk-skill-host](quickdesk-skill-host/) | Rust MCP 桥接程序、被控端技能宿主和内置技能 |
| [quickdesk-virtual-display](quickdesk-virtual-display/) | Windows 虚拟显示器驱动 |
| [scripts](scripts/) · [test](test/) · [.github/workflows](.github/workflows/) | 构建打包、自动化测试和持续集成 |

## 从源码编译

在仓库根目录执行对应命令。桌面端使用 C++17 和 Qt 6，CI 使用 Qt 6.8.3，需安装 Multimedia 和 WebSockets 模块。CMake 会下载[匹配的 Remoting 预编译组件](cmake/quickdesk-remoting.cmake)。完整打包还需要 Rust/Cargo 和 Node.js/npm。

<details>
<summary><strong>Windows x64 构建与打包</strong></summary>

使用 Visual Studio 2022、MSVC、CMake 3.21+ 和 Inno Setup 6。在 cmd 中将 `ENV_QT_PATH` 设为包含 `msvc2022_64` 的目录。只编译 Qt 客户端时执行前两行即可。

```bat
set "ENV_QT_PATH=C:\Qt\6.8.3"
call scripts\build_qd_win.bat Release
call scripts\build_mcp_win.bat Release
call scripts\build_skill_host_win.bat Release
cmd /d /c scripts\build_webclient_win.bat
call scripts\publish_qd_win.bat Release
call scripts\package_qd_win.bat Release
```

`build_webclient_win.bat` 会切换工作目录，上例在独立的 cmd 中执行该步骤。参见 [Windows 构建工作流](.github/workflows/quickdesk-windows.yml)。

</details>

<details>
<summary><strong>macOS 构建与打包</strong></summary>

准备 Xcode Command Line Tools 和 CMake。将 `ENV_QT_PATH` 设为包含 `macos` 的目录。构建 Intel 版时将 `arch` 改为 `x64`，在 Apple 芯片上交叉编译还需添加 Rust 的 `x86_64-apple-darwin` 目标。

```bash
export ENV_QT_PATH="$HOME/Qt/6.8.3"
arch=arm64
bash scripts/build_qd_mac.sh Release "$arch"
bash scripts/build_mcp_mac.sh Release "$arch"
bash scripts/build_skill_host_mac.sh Release "$arch"
bash scripts/build_webclient_mac.sh
bash scripts/publish_qd_mac.sh Release "$arch"
bash scripts/package_qd_mac.sh Release
```

参见 [macOS 构建工作流](.github/workflows/quickdesk-macos.yml)。

</details>

<details>
<summary><strong>Web、Android 与信令服务</strong></summary>

各行在仓库根目录独立执行。Web CI 使用 Node.js 24。Android CI 使用 Flutter 3.44.0 和 JDK 17，编译需要 Android SDK 36 或更高版本。信令服务使用 Go 1.24+，编译前需构建内嵌的管理后台。

```bash
(cd WebClient && npm install && npm run build)
(cd quickdesk-android && flutter pub get && flutter test && flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64)
(cd SignalingServer/web && npm install && npm run build)
(cd SignalingServer && go test ./... && go build ./cmd/signaling)
```

网页产物位于 `WebClient/dist/`。Android 的 [Gradle 配置](quickdesk-android/android/app/build.gradle.kts) 当前为 Release 构建使用调试签名，正式分发前请配置自己的发布签名。更多信息见 [Android 使用与构建](quickdesk-android/README.md) 和 [Web 构建工作流](.github/workflows/webclient.yml)。

</details>

桌面端可在运行时填写 API Key，优先于编译时默认值。构建脚本支持通过 `ENV_QUICKDESK_API_KEY` 注入默认值。注意保护构建日志，不要将密钥提交到仓库。

<details>
<summary><strong>Windows 静默安装</strong></summary>

[安装脚本](scripts/installer/quickdesk.iss) 需要管理员权限。将下方文件名替换为实际安装包名。`/SILENT` 可显示进度，`/VERYSILENT` 隐藏进度。默认任务包括桌面快捷方式、开始菜单快捷方式和虚拟显示器驱动。第二条示例跳过驱动并指定安装目录。

```bat
QuickDesk-win-x64-setup.exe /VERYSILENT
QuickDesk-win-x64-setup.exe /VERYSILENT /TASKS="desktopicon,startmenuicon" /DIR="D:\QuickDesk"
```

静默安装会安装并启动 `QuickDeskHost` 服务，主界面不会自动打开。需要虚拟显示器时，在 `/TASKS` 中包含 `vdd`。

</details>

## 贡献与反馈

欢迎通过 [Issues](https://github.com/barry-ran/QuickDesk/issues) 反馈问题。请附上主控和被控端的系统、版本、连接方式、复现步骤和脱敏日志。安全问题请按[安全政策](SECURITY.md)私下报告。提交 PR 时请聚焦一项改动，运行对应测试，涉及界面时同步中英文文案。

[桌面交互测试](test/workspace/README.md) · [GitHub Actions](https://github.com/barry-ran/QuickDesk/actions) · [GitCode](https://gitcode.com/barry-ran/QuickDesk)

## 许可证与致谢

QuickDesk 自有代码采用 [MIT 许可证](LICENSE)。随附的 `quickdesk-remoting` 基于 [Chromium Remoting](https://chromium.googlesource.com/chromium/src/+/refs/tags/140.0.7339.249/remoting/)，遵循 BSD 3-Clause 许可证。感谢 [Qt](https://www.qt.io/)、[spdlog](https://github.com/gabime/spdlog) 和 [coturn](https://github.com/coturn/coturn) 等项目。详见[第三方许可证](THIRD_PARTY_LICENSES)和 [WebClient 声明](WebClient/THIRD_PARTY_NOTICES.md)。

## Star 历史

[![GitHub Stars](https://img.shields.io/github/stars/barry-ran/QuickDesk)](https://github.com/barry-ran/QuickDesk/stargazers) [![GitCode Stars](https://gitcode.com/barry-ran/QuickDesk/star/badge.svg)](https://gitcode.com/barry-ran/QuickDesk)

[![Star 历史](https://api.star-history.com/svg?repos=barry-ran/QuickDesk&type=Date)](https://star-history.com/#barry-ran/QuickDesk&Date)
