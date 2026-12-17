# quickdesk_android

QuickDesk Android 客户端（Flutter）：主控（控制桌面端/其它设备）与被控（被桌面端控制）双向。
代码覆盖 M1（主控跑通）、M2（主控完善）、M3（被控镜像）、M4（被控输入），待真机联调。

技术方案见 [`docs/dev/Android客户端技术方案.md`](../docs/dev/Android客户端技术方案.md)。

## 目录结构

```
lib/
├── main.dart                    # 入口（WebRTC field trial 注入 + 主题/语言）
├── core/                        # 公共工具：app_settings（服务器配置）/ rand_id / geometry
├── api/
│   ├── signaling_http.dart      # REST 公共层（ws→http、鉴权头、请求模板、ICE 解析）
│   ├── signaling_api.dart       # 主控 REST（access-code:verify / ice-config）
│   └── host_api.dart            # 被控 REST（provision / heartbeat / signal-tokens / access-code）
├── protocol/                    # 纯 Dart 协议栈（与 WebClient/js 对齐，可独立单测）
│   ├── auth/                    #   SPAKE2（edwards25519 + 认证状态机，Alice/Bob 双角色）
│   ├── proto/                   #   wire（protobuf 原语）+ Chromium Remoting 消息编解码
│   ├── signaling/               #   Jingle XML builder/parser + WS 传输（{client_id,payload} 封装）
│   ├── peer/                    #   会话公共构件：串行队列 / candidate 缓冲 / PC 工厂
│   ├── client_session.dart      #   主控端会话状态机（flutter_webrtc）
│   ├── host_session.dart        #   被控端会话状态机（Jingle responder + SPAKE2 Bob，两次协商）
│   ├── datachannel_handler.dart #   event/control DataChannel（client/host 角色共用）
│   ├── file_transfer.dart       #   文件传输（file_transfer.proto，独立 DataChannel）
│   └── host_input.dart          #   被控端输入事件模型
├── controller/                  # UI：连接页/被控页/首页 + 触控/键码/剪贴板/统计/历史
│   └── remote/                  #   远程桌面页（主页面/工具条/统计面板/传输弹层/光标）
├── host/                        # 被控端桥接：屏幕采集 / 输入注入 / 凭据 / 总控
├── l10n/                        # 轻量中英 i18n
└── theme/                       # Fluent 风格主题
```

被控端原生（Kotlin，`android/app/src/main/kotlin/...`）：屏幕采集前台服务、无障碍输入注入、
Shizuku 增强档（AIDL UserService + `injectInputEvent` 反射）、USB→Android 键码映射。

## 开发环境

- Flutter SDK stable **3.44.0**（与 CI 一致；3.50 要求不同的 Gradle 工具链）
- **JDK 17**：GraalVM / JDK 21 与 AGP 的 jlink 变换不兼容，需 `flutter config --jdk-dir "<jdk17>"` 指定
- Android SDK：platform-tools + platforms;android-36 + build-tools;36.0.0（NDK 由 Gradle 自动安装）
- 已内置 `compileSdk 36` / `minSdk 24`（插件依赖与被控输入 API 要求）

常用命令（在本目录执行）：

```bash
flutter pub get
flutter analyze            # 静态分析
flutter test               # 协议层单元测试（SPAKE2 / protobuf / Jingle）
flutter build apk --debug  # 构建 APK（产物在 build/app/outputs/flutter-apk/）
```

官方信令服务器 API Key 可在构建时注入，未注入时默认为空：

```bash
flutter build apk --release --dart-define=QUICKDESK_API_KEY=your-secret-key
```

> 注意：本工程不要放在网络映射盘（SMB/UNC 路径）上构建，Gradle/ninja/Kotlin
> 增量编译均无法在网络盘上正常工作。请将仓库克隆/复制到本地磁盘再构建。

## 使用

### 主控

在「主控」输入设备 ID 或局域网地址，点「继续」。选定控制、观看或文件模式后，页面只展示当前可用的验证方式。最近设备和收藏仍可单独进入观看或传输文件。

- 临时访问码和邀请码在同一输入框使用。临时邀请按签发权限建立会话，邀请码不记入历史或收藏。
- 在被控端启用固定安全密码后，可单独选择密码登录。密码包含字母和数字，按 UTF-8 计算为 10–72 字节。
- 对方开启申请功能后，可只提供设备 ID 请求连接。默认仅申请一次授权。如需再次连接，可另选信任 1、7 或 30 天，由对方明确同意。等待期间可以取消，60 秒未同意就会失效。
- 通过同一账户完成设备绑定、登录和设备身份验证后，在「我的设备」选择在线设备即可从新版服务器取得短期票据。账户登录本身不能证明设备归属。
- 自建服务器在「服务器设置」保存可信的 `wss://` 地址。若服务器要求 API Key，填入对应配置。只有服务器缺少新版能力接口，或明确标记设备在线、允许访问码且可用旧版账户验证时，才兼容原来的账户取码连接。拒绝、超时和其他网络错误不会自动切换验证方式。

#### 连接选路

默认由 WebRTC 自动选路。直连不稳定时，可在「主控 → 服务器设置」开启「强制使用 TURN 中继」并保存。偏好保存在本机，对下一次按设备 ID 发起的连接生效，包括从账户设备列表和收藏发起的会话。中继可能增加延迟。若连接失败，请检查[中继配置](../docs/TURN服务器部署.md)和网络，或关闭开关并保存后重连。本机被控不受影响。

```mermaid
flowchart LR
    A[输入局域网地址] --> B[仅用局域网直连]
    C[通过设备 ID 连接] --> D{强制使用中继}
    D -->|关闭| E[自动选择直连或中继]
    D -->|开启| F{可用的 TURN 线路}
    F -->|有| G[仅通过中继连接]
    F -->|无| H[提示失败，停止连接]
```

### 被控

在「被控」点「开启被控」，按提示开启无障碍服务、授权屏幕采集。首次成功注册后，设备 ID 和访问码会显示在本页。访问码默认遮挡，支持主动复制。输入默认使用无障碍服务，安装并授权 Shizuku 后可切换增强模式。

展开「访问与安全」可停用或重新启用临时访问码、单独设置或移除固定密码、允许或关闭按 ID 申请。停止被控后可刷新临时码。也可选择最后一个客户端断开后自动刷新。若直接停止了仍有连接的被控端，会在下次启动时完成刷新。以上操作都不更改固定密码。申请默认关闭，开启后请保持被控端在线并在前台查看申请。为防止远端代替本机确认，已有设备连入时会暂时隐藏访问码、审批和设置，仍可断开或撤销信任。核实申请方、来源 IP、请求权限后再批准，可仅允许此次连接，也可同意不超过申请期限的信任。Android 被控端支持观看和控制，不提供文件服务。

「受信任设备」可从被控页和账户设备页进入，支持查看权限、最后使用时间、到期时间和撤销。撤销会阻止新连接。需要结束当前会话时，请手动断开对应的已连接设备。信任凭据按服务器和目标隔离，存入系统保护的安全存储并随登录轮换；失效后须重新申请。

### 局域网

被控端点「仅在局域网被控」，选择本机内网 IPv4 地址和监听端口，完成系统权限授权。主控端在同一个目标框输入该地址，可加端口，例如 `192.168.1.8:53211`。默认端口为 53211，输入被控页本次生成的局域网专用码即可连接。

局域网监听默认关闭。此模式不扫描网络，不调用外部信令、账户验证或 STUN/TURN，仅使用内网主机候选。局域网地址和专用码不进入连接历史或云端收藏。专用码默认每次开启时更新，可选择通过本机安全存储保留，也可在被控页手动刷新。请只在可信内网使用。两个设备都需要支持新版局域网协议，接入点隔离或本地防火墙可能阻止连接。

局域网可选用离线申请和信任。被控端需在开启监听时显式允许局域网申请，并保持应用在前台。主控端选择「请对方同意」后，双方应在 90 秒内当面或通过电话核对两个屏幕上的十位校验码、权限和信任天数，完全一致才勾选确认。被控端无法接受要求的权限或时长时，请拒绝，改由主控重新申请。申请默认只允许一次。已有客户端连入时，手机被控端不受理新的配对申请。

同意信任后，主控端可在相同地址、端口和角色下选择「使用局域网信任」。信任使用本机安全存储，不随连接自动延期。双方在「局域网信任」中可以撤销，手机被控端会断开使用该授权的连接。主控端离线删除时无法确认对方是否撤销，请在另一端核实。关闭新申请不影响之前建立的信任。

## 离屏布局检查

`flutter test test/access_layout_test.dart` 使用模拟设备和权限数据检查中英文连接与授权布局，不访问远端。在已安装微软雅黑的 Windows 开发机上，运行 `flutter test --dart-define=ANDROID_ACCESS_SCREENSHOTS=true test/access_layout_test.dart` 可将 390 宽度标准字体、320 宽度 135% 字体的浅色中文和深色英文截图写入 `build/access-screens/`。截图使用测试字体，实际设备的字形与字号可能略有差异。

## 真机联调关注点（尚未验证）

- 手机与 Qt 的局域网双向连接、不同 ROM 对本地网络和后台授权提示的限制
- 被控端与 Qt 桌面端 / WebClient 的两次协商互通
- Android 14 MediaProjection 前台服务时序、锁屏终止投影
- Shizuku `injectInputEvent` 在不同 ROM/版本的兼容性
- 旋转后主控端坐标对齐

## 账户、设备与收藏

首页新增「账户」页：沿用服务器设置，支持密码/SMS 登录、注册、会话恢复、
我的设备、云端收藏及云端历史查询。修改服务器配置后需点「保存」；账户令牌
使用安全存储并按服务器配置隔离，不会转移到另一台服务器。

请配置 `wss://` / `https://`；Release 构建不允许明文服务器。账户登录不等于
绑定本机：需开启被控完成注册后，在账户页明确确认本机 ID、账户、服务器及归属转移。
Host 凭据按服务器/API key 隔离；旧无来源凭据不迁移，升级后首次开启被控会生成新 ID。
退出时本地账户缓存立即清空；网络不可达时会提示服务端撤销未确认。

三端设备/收藏排序规则及尚未对齐项见
[App 账户设备功能对齐](../docs/dev/App账户设备功能对齐.md) 和
[排序契约](../docs/dev/Device-list-ordering.md)。

连接尝试会按当前账户/服务器记录成功、失败及已连接时长；未登录不写云记录。
后端不支持幂等键，网络/5xx 的不确定提交不自动重试，离线或进程退出可能丢记录。
忘记密码沿用服务器 preset 配置的 WebClient 页面，确认地址后由外部浏览器打开。
