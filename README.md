<p align="center">
  <img src="docs/image/logo.png" alt="QuickDesk" width="104">
</p>

<h1 align="center">QuickDesk</h1>

<p align="center">
  <strong>Open-source remote desktop with built-in MCP</strong><br>
  Windows · macOS · Android · Web &nbsp; | &nbsp; Direct LAN access · Screen wall · Self-hosting
</p>

<p align="center">
  <a href="https://github.com/barry-ran/QuickDesk/releases/latest"><img src="https://img.shields.io/github/v/release/barry-ran/QuickDesk" alt="Latest release"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-windows.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-windows.yml/badge.svg" alt="Windows build"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-macos.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-macos.yml/badge.svg" alt="macOS build"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-android.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/quickdesk-android.yml/badge.svg" alt="Android build"></a>
  <a href="https://github.com/barry-ran/QuickDesk/actions/workflows/webclient.yml"><img src="https://github.com/barry-ran/QuickDesk/actions/workflows/webclient.yml/badge.svg" alt="Web build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/barry-ran/QuickDesk" alt="License"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README_zh.md">中文</a> &nbsp; | &nbsp;
  <a href="https://github.com/barry-ran/QuickDesk/releases/latest">Download</a> ·
  <a href="#getting-started">Quick start</a> ·
  <a href="#screen-wall">Screen wall</a> ·
  <a href="#ai-and-mcp">MCP setup</a> ·
  <a href="#self-hosted-deployment">Self-hosting</a> ·
  <a href="https://t.me/+utsmSUhNLc1iNTY1">Telegram</a>
</p>

Use QuickDesk to reach your computer from a phone, help a teammate from a browser, or watch several devices on one screen. If you just need a file, choose **Files only** to open a file browser without sharing the desktop. The desktop app also includes an **MCP server** so an AI assistant can inspect the screen, operate apps, and verify results in sessions you authorize.

![QuickDesk screen wall with four demo devices showing file transfers, remote sessions, access settings, and the device list](docs/image/screenshot_wall.png)

<p align="center">
  Screen wall with sample sessions ·
  <a href="docs/image/screenshot_main.png">Home</a> ·
  <a href="docs/image/screenshot_devices.png">Device list</a> ·
  <a href="docs/image/screenshot_access.png">Access settings</a> ·
  <a href="docs/image/screenshot_files.png">File manager</a>
</p>

## Getting started

### Choose a client

Download the package for your operating system and processor from [GitHub Releases](https://github.com/barry-ran/QuickDesk/releases/latest). The **controller** starts the connection. The **host** shares its screen or files and decides which actions to allow.

| Platform | Latest release [![QuickDesk version](https://img.shields.io/github/v/release/barry-ran/QuickDesk?label=QuickDesk&display_name=tag)](https://github.com/barry-ran/QuickDesk/releases/latest) | Controller | Host | Screen wall |
| --- | --- | :---: | :---: | :---: |
| [Windows x64](https://github.com/barry-ran/QuickDesk/releases/latest) | Choose the Windows installer ending in `-setup.exe` | ✓ | ✓ | ✓ |
| [macOS](https://github.com/barry-ran/QuickDesk/releases/latest) | Choose the `arm64` DMG for Apple silicon or `x64` for Intel | ✓ | ✓ | ✓ |
| [Android](quickdesk-android/README.md) | Download the [APK](https://github.com/barry-ran/QuickDesk/releases/latest) for your device (`arm64` or `arm32`) | ✓ | ✓ | — |
| [Web](WebClient/docs/设备接入与远控.md) | Open a deployed Web Client or host the [QuickDesk WebClient ZIP](https://github.com/barry-ran/QuickDesk/releases/latest) yourself | ✓ | — | ✓ |

- **macOS hosts** need Screen Recording and Accessibility permissions. Follow the system prompts.
- **Android hosts** require the accessibility service. Start hosting and approve screen capture on the phone. Shizuku is optional for enhanced input. Android hosts support viewing and control but do not serve files.
- **Browser users** can start a session without installing a desktop app. The Web Client is deployed separately from the signaling server's `/admin/` console.

### Make your first connection

1. Open QuickDesk on the host and check that **This device** is online. Share its **9-digit device ID** and current access code with the person assisting you over a trusted channel.
2. On the controller, choose a mode under **Connect to Remote**, enter the ID and code, and select **Connect**. If you self-host, both devices must use the same signaling server.
3. On the host, review or disconnect visitors under **Incoming sessions**. In **Access settings**, choose **After the last session** or a schedule to rotate the access code automatically.

| Mode | Use it for | What it allows |
| --- | --- | --- |
| **Control** | Troubleshooting or using an app | View the screen and send keyboard and mouse input. Clipboard and files depend on permissions |
| **View only** | Following a demo or checking progress | See the screen and remote pointer without sending input or clipboard content |
| **Files only** | Sending documents or retrieving logs | Browse permitted folders and transfer files without opening the remote desktop |

Restricted modes require a compatible host. The host checks permission changes during a session, so a view-only invitation cannot grant control.

## Access and permissions

On desktop, **Device List** brings together devices linked to your account, favorites, and connection logs. Give devices recognizable names or choose a recent connection to get back to work. On the host, open **This device → Access settings** to manage who can connect and what they can do.

| Scenario | How to connect |
| --- | --- |
| Your own devices | Sign in to the same account on both devices. Choose an online device linked to your account and verified by the host under **Device List → My Devices** |
| Temporary help | In the device list, create an invitation for one of your devices. Choose a mode, an expiration time, and a use limit. Share the ID and invitation code, then revoke the invitation when finished |
| Approval without a password | Enable **Allow requests without a password** on the host. On the controller, enter the ID, leave the password blank, and request access. The host has 60 seconds to check the request and approve or decline |
| Recurring support | Request trust for 1, 7, or 30 days. The host checks the trust option and selects **Allow and trust**. Next time, choose **Device List → Devices you can access → Connect directly** on the desktop controller. The host can revoke access under **Access settings → Trusted devices** |
| Unattended access | Set a separate security password. You can turn off the temporary access code, change it manually, or rotate it on a schedule or after the last session |
| Offline LAN | Enable LAN access on the host and choose a network interface. Enter an address such as `192.168.1.20:53211` on the controller. Use the dedicated LAN code or compare the 10-digit verification code on both devices before approving |

LAN connections work without cloud signaling or TURN. The LAN code is separate from the regular access code. For manual pairing, both people have 90 seconds to verify that their codes match. An HTTPS page requires a LAN endpoint with a trusted WSS certificate. Use the desktop or Android client if the endpoint only offers WS.

Revoking a cloud invitation or a trusted device blocks future connections. To end an active session, disconnect it as well. While someone is connected, the desktop host hides the access code and pauses manual approvals. See the [access, LAN pairing, and compatibility guide](docs/dev/连接授权与局域网直连.md) (Chinese).

## Screen wall

On desktop or the Web, use the screen wall to monitor several devices at once. From the desktop app, open **Screen wall** under **Remote sessions** or **Device List**.

1. **Organize devices** into saved groups, drag tiles into place, and choose an adaptive layout or a fixed grid. Switch pages or enlarge a preview without reconnecting.
2. **Take control** of one device. Double-click to enlarge a preview, check the selected monitor, then take over. Press `Esc` to release control. On desktop, move a session between tabs and a separate window without reconnecting.
3. **Work with a group** by checking the selected devices and their permissions before synchronizing keyboard and mouse input. Desktop users can also send files or folders to several authorized devices at once.
4. **Find devices that need attention** in the incident list. Jump to a stalled preview, refresh it, or retry a failed connection. Preview quality adjusts to tile size, the number of visible devices, and network conditions.

**Status unknown** means QuickDesk cannot confirm the latest device status. The wall skips those devices when starting a group connection. The desktop app keeps checking while the main window or wall is visible, even if another app has focus. See the [screen wall guide](docs/dev/屏幕墙交互设计与验收.md) (Chinese).

## Desktop sessions and files

| Feature | How it works |
| --- | --- |
| Displays and input | Switch monitors, zoom, go full screen, and map Alt and Command. Android supports touch, physical mice, and the on-screen keyboard |
| Audio and video | Save quality and audio preferences per device. Desktop supports automatic bitrate, frame rate boost, and H.264, VP8, VP9, or AV1 preferences. Both ends negotiate the codec |
| Files and clipboard | Drag files between the two desktop file panes, select multiple items, and queue transfers. Folders travel as ZIP archives. Control sessions can exchange text and PNG images when both ends support them |
| Transfer priority | File transfers slow down during congestion. On desktop, choose automatic priority or favor remote control or file transfers |
| Session recording | On desktop, use the tools menu or `Ctrl+Shift+R`. The Web Client can record cloud sessions in browsers with MediaRecorder. Sign in to the Web Client to browse thumbnails and play back uploaded recordings |
| Windows hosts | Privacy mode and virtual displays require Windows 10 version 2004 or later. Virtual displays also require the IDD driver. Supported Windows editions can lock the host when the last control session ends |

On macOS hosts, the file browser is limited to the current console user's `~/Downloads` and `~/Public` folders, subject to system permissions. See [file transfers and clipboard support](docs/dev/文件传输队列与剪贴板优化.md) (Chinese).

### Connection diagnostics

- **Connection failed?** Check the connection stage to distinguish authentication errors, signaling failures, an offline host, and a first-frame timeout. The desktop app can copy a redacted diagnostic report.
- **Video lagging?** Inspect capture, encoding, network, decoding, and rendering times alongside frame rate, bitrate, and input latency. Try automatic bitrate or reduce preview load.
- **Direct connections unstable?** Enable forced TURN relay in the controller's network settings and start a new connection. This option is available on desktop, Web, and Android. It requires a working [TURN server](docs/turn-server-deployment.md) and leaves existing sessions and direct LAN connections unchanged.

## AI and MCP

The desktop app includes a [Model Context Protocol (MCP) server](docs/mcp-integration.md). Connect Cursor, Claude Desktop, Windsurf, VS Code, or another MCP client to inspect and operate an authorized remote session.

1. Select **MCP** in the desktop status bar. For a single local client, choose the default `stdio` mode. Write or copy the configuration and restart the AI client.
2. Connect to a remote device. Try a read-only task first. **“List connected devices and read the last error in the build window on the test workstation. Leave the mouse and keyboard untouched.”**
3. For multiple clients, choose **HTTP/SSE**. The desktop app's default local endpoint is `http://127.0.0.1:18080/mcp`. Restrict network access to MCP and the desktop WebSocket API to trusted systems.

The bridge includes 60 tools and 9 prompt templates. You can combine them in a single task.

- Choose the target with `list_connections`. Use `get_ui_state` and `find_element` to read text with OCR and locate controls. The MCP resources `quickdesk://status` and `quickdesk://device/{deviceId}` provide connection and device details.
- Wait for the screen to change with `wait_for_screen_change`, then check the outcome with `verify_action_result`. For background jobs, pass `show_window=false` to `connect_device`.
- Search device history, record workflow steps, configure confirmation prompts, stop automation, and review audit logs. The optional skill host loads built-in system information, file operations, and shell skills as well as custom skills.

<details>
<summary>MCP configuration and examples</summary>

![MCP transport and AI client configuration in QuickDesk](docs/image/screenshot_mcp.jpg)

[Integration guide](docs/mcp-integration.md) · [Example scenarios](docs/demo-scenarios.md) · [Workflows](docs/dev/工作流录制与回放技术方案.md) · [Human approval and trust](docs/dev/人机协同与信任层技术方案.md)

</details>

## Self-hosted deployment

For connections by device ID, point both ends at the same signaling server. The Docker image bundles the Go service, admin console, PostgreSQL, and Redis. Deploy the Web Client and coturn separately if you need browser access or relaying. You can skip this section for LAN-only use.

> [!IMPORTANT]
> **Upgrading from 4.4 to 4.5?** Back up PostgreSQL, Redis, recordings, and `.env`. Keep the original data directory. Pause writes from the old service, apply [002_device_access.sql](SignalingServer/migrations/002_device_access.sql) to the existing database, and verify the migration before starting the new service. Never run two instances against the same data directory.
>
> Use signaling server 4.5.0.1 or later for the [acknowledgment fix](https://github.com/barry-ran/QuickDesk/commit/670bd39e29714777d74176b18586d902044fe772) that prevents authorized sessions from disconnecting after about 35 seconds. Update the signaling service first, then the host and controller.

### First deployment with Docker Compose

Start with a new directory on Linux x86-64. Install Docker, Compose v2 with `--wait` support, curl, and OpenSSL. These commands generate separate database and administrator passwords and initialize an empty database.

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

1. Check that PostgreSQL and Redis both report `ok`. Open `http://127.0.0.1:8000/admin/` on the server. The initial username is `admin` and the password is the `ADMIN_PASSWORD` value in `quickdesk-signaling/.env`.
2. Once initialization succeeds, set `RUN_AUTO_MIGRATE=false` in `.env` and run `docker compose up -d --wait` from `quickdesk-signaling`. Keep `.env` and `data/` for upgrades. Changing the initial password variable does not reset an existing administrator's password.
3. Configure the API key, allowed origins, and STUN/TURN settings in the admin console. For the Web Client, add the full site origin, such as `https://desk.example.com`, to **Allowed Origins**. Keep API keys out of browser assets.
4. Before accepting public connections, set up an [HTTPS/WSS reverse proxy](docs/信令服务器TLS升级指南.md) to `127.0.0.1:8000` with WebSocket upgrades enabled. Under **Settings → Network**, enter the signaling address (for example, `wss://signal.example.com`) and the matching API key, then restart the desktop app.

### Operating the service

- In the **admin console**, inspect API health over the past five minutes, connection trends, and instance resources. Manage device groups, users, sessions, two-factor authentication, audit exports, and webhook deliveries. Check `TRUSTED_PROXIES` for IP allowlists and `WEBHOOK_PRIVATE_CIDRS` for internal webhook targets. See the [admin guide](SignalingServer/docs/管理后台.md) (Chinese).
- To deploy the **Web Client**, extract the entire ZIP and serve the files over HTTPS, including `remote.html` and its assets. Use that site for browser sessions and `/admin/` for server administration.
- For **TURN relay**, configure multiple TURN URLs and short-lived credentials. Where UDP is restricted, configure TURN over TCP or TLS. See the [TURN guide](docs/turn-server-deployment.md).

[Deployment, offline installation, and multiple instances](docs/signaling-server-deployment.md) · [Server API](SignalingServer/docs/user-api-docs.md) · [Signaling and device presence](docs/dev/信令服务器API重构方案.md)

## Architecture

For device ID sessions, the signaling server handles registration, authorization, session negotiation, and ICE configuration. Video, audio, input, and files travel over WebRTC, directly when possible or through TURN. In LAN mode, the host handles pairing and signaling on the selected local interface.

```mermaid
flowchart TB
    AI["AI client"] -->|stdio or HTTP/SSE| MCP["quickdesk-mcp"]
    MCP -->|WebSocket API| D["Desktop controller"]
    D --> C["Controller session"]
    W["Browser or Android controller"] --> C
    C <-->|HTTPS / WSS| S["Signaling service and admin console"]
    S <--> DB["PostgreSQL and Redis"]
    S <-->|HTTPS / WSS| H["Windows, macOS or Android host"]
    C <-.->|LAN pairing and signaling| H
    C <-->|Direct WebRTC| H
    C <-->|Relay| T["coturn"]
    T <-->|Relay| H
```

| Directory | Contents |
| --- | --- |
| [QuickDesk](QuickDesk/) | Qt 6, QML, and C++ desktop app. It communicates with the Chromium Remoting host and client processes through native messaging and shares video frames through shared memory |
| [WebClient](WebClient/) | Vue 3 and Vite controller using browser WebRTC |
| [quickdesk-android](quickdesk-android/) | Flutter client and native Android capture and input services |
| [SignalingServer](SignalingServer/) | Go, Gin, GORM, database migrations, and the [admin console](SignalingServer/web/) |
| [quickdesk-mcp](quickdesk-mcp/) · [quickdesk-skill-host](quickdesk-skill-host/) | Rust MCP bridge, host-side skill runtime, and built-in skills |
| [quickdesk-virtual-display](quickdesk-virtual-display/) | Windows virtual display driver |
| [scripts](scripts/) · [test](test/) · [.github/workflows](.github/workflows/) | Packaging, automated tests, and continuous integration |

## Build from source

Run the commands from the repository root. The desktop app uses C++17 and Qt 6. CI uses Qt 6.8.3 with Multimedia and WebSockets. CMake downloads the [matching prebuilt Remoting components](cmake/quickdesk-remoting.cmake). Full packages also require Rust/Cargo and Node.js/npm.

<details>
<summary><strong>Windows x64 build and packaging</strong></summary>

Use Visual Studio 2022 with MSVC, CMake 3.21+, and Inno Setup 6. In cmd, point `ENV_QT_PATH` to the directory containing `msvc2022_64`. To build only the Qt app, run the first two lines.

```bat
set "ENV_QT_PATH=C:\Qt\6.8.3"
call scripts\build_qd_win.bat Release
call scripts\build_mcp_win.bat Release
call scripts\build_skill_host_win.bat Release
cmd /d /c scripts\build_webclient_win.bat
call scripts\publish_qd_win.bat Release
call scripts\package_qd_win.bat Release
```

The Web Client script changes the working directory, so the example runs it in a separate cmd process. See the [Windows workflow](.github/workflows/quickdesk-windows.yml).

</details>

<details>
<summary><strong>macOS build and packaging</strong></summary>

Install Xcode Command Line Tools and CMake. Point `ENV_QT_PATH` to the directory containing `macos`. For Intel, set `arch=x64`. When cross-compiling on Apple silicon, add the Rust target `x86_64-apple-darwin`.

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

See the [macOS workflow](.github/workflows/quickdesk-macos.yml).

</details>

<details>
<summary><strong>Web, Android, and signaling server</strong></summary>

Run each line from the repository root. Web CI uses Node.js 24. Android CI uses Flutter 3.44.0 and JDK 17. Install Android SDK 36 or newer for compilation. The signaling service requires Go 1.24+ and a built copy of the admin console.

```bash
(cd WebClient && npm install && npm run build)
(cd quickdesk-android && flutter pub get && flutter test && flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64)
(cd SignalingServer/web && npm install && npm run build)
(cd SignalingServer && go test ./... && go build ./cmd/signaling)
```

The browser bundle is written to `WebClient/dist/`. The Android [Gradle configuration](quickdesk-android/android/app/build.gradle.kts) currently uses the debug signing key for release builds. Configure your own release signing key before distribution. See the [Android guide](quickdesk-android/README.md) and [Web workflow](.github/workflows/webclient.yml).

</details>

A runtime API key in desktop settings takes precedence over the build default. The desktop scripts accept `ENV_QUICKDESK_API_KEY` for build-time configuration. Protect build logs and keep keys out of source control.

<details>
<summary><strong>Windows silent installation</strong></summary>

The [installer](scripts/installer/quickdesk.iss) requires administrator privileges. Substitute your downloaded filename. `/SILENT` allows a progress window and `/VERYSILENT` hides it. The default tasks include desktop and Start menu shortcuts and the virtual display driver. The second example skips the driver and specifies an installation directory.

```bat
QuickDesk-win-x64-setup.exe /VERYSILENT
QuickDesk-win-x64-setup.exe /VERYSILENT /TASKS="desktopicon,startmenuicon" /DIR="D:\QuickDesk"
```

Silent installation installs and starts the `QuickDeskHost` service without opening the main window. Include `vdd` in `/TASKS` if you need the virtual display driver.

</details>

## Contributing

When [reporting a problem](https://github.com/barry-ran/QuickDesk/issues), include both operating systems and versions, the connection method, steps to reproduce, and redacted logs. Report security issues privately through the [security policy](SECURITY.md). Keep pull requests focused on one change, run the relevant tests, and update both English and Chinese UI strings.

[Desktop interaction tests](test/workspace/README.md) · [GitHub Actions](https://github.com/barry-ran/QuickDesk/actions) · [GitCode](https://gitcode.com/barry-ran/QuickDesk)

## License and acknowledgments

QuickDesk's own code is licensed under the [MIT License](LICENSE). The bundled `quickdesk-remoting` component is based on [Chromium Remoting](https://chromium.googlesource.com/chromium/src/+/refs/tags/140.0.7339.249/remoting/) and uses the BSD 3-Clause License. Thanks to [Qt](https://www.qt.io/), [spdlog](https://github.com/gabime/spdlog), and [coturn](https://github.com/coturn/coturn). See [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) and the [Web Client notices](WebClient/THIRD_PARTY_NOTICES.md).

## Star history

[![GitHub Stars](https://img.shields.io/github/stars/barry-ran/QuickDesk)](https://github.com/barry-ran/QuickDesk/stargazers)

[![Star history](https://api.star-history.com/svg?repos=barry-ran/QuickDesk&type=Date)](https://star-history.com/#barry-ran/QuickDesk&Date)
