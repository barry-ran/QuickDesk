# TURN/STUN 服务器部署指南（coturn）

## 概述

QuickDesk 通过 ICE 在直连与中继候选之间选路。STUN 用于发现公网映射，TURN 在直连不可用时提供中继。本文以 coturn 为例，说明如何让 Qt、Web 和 Android 客户端使用同一组服务。

```mermaid
flowchart LR
    S["信令服务器"] -->|"GET /v1/ice-config 返回地址和短期凭据"| A["QuickDesk 端"]
    A -->|"3478 UDP 或 TCP<br/>5349 或 443 TCP + TLS"| T["coturn 监听端口"]
    T --- R["分配的 UDP 中继端口"]
    R <-->|"49152–65535 UDP"| B["远端设备或对端中继"]
    A -. ICE 也可选择直连 .-> B
```

## 选择连接方式

主控默认自动选路。直连不稳定、需要验证中继时，可要求新会话仅使用 TURN。设置保存在发起端，已建立的会话不受影响。中继可能增加时延和服务器流量。

| 主控 | 设置位置 |
|---|---|
| Qt 桌面 | 设置 → 网络 → 强制使用 TURN 中继 |
| Web | 设置 → 仅使用 TURN 中继 |
| Android | 主控 → 服务器设置 → 强制使用 TURN 中继，保存后生效 |

强制中继适用于通过信令服务新建的控制会话和屏幕墙预览。主控只使用本地中继候选，对端可以保留原有候选。若无法取得有效 TURN 配置或中继分配失败，连接停止，检查服务器配置或切换回自动模式后重试。显式局域网连接继续直连，本机作为被控端时不套用这项偏好。桌面主控需使用配套内核，旧内核未声明支持时会拒绝强制中继请求。

### 鉴权模式

| 模式 | coturn 配置 | 适用场景 |
|------|-------------|----------|
| REST API 临时凭据 | `use-auth-secret` 与 `static-auth-secret` | 推荐用于信令服务统一下发。客户端只接收有时限的用户名和签名。 |
| 长期静态凭据 | `lt-cred-mech` 与 `user=<用户名>:<密码>` | 独立测试，需手工配置客户端。 |

以下示例使用临时凭据。两种模式选择其一，切勿将共享密钥填入客户端密码栏。

---

## 系统要求

- CentOS 7/8/Stream、Rocky Linux 8+ 或 Ubuntu 20.04+
- 1GB+ 内存
- 公网 IP 地址（TURN 中继必须）
- 开放 UDP/TCP 端口（见防火墙章节）

---

## 1. 安装 coturn

### CentOS / Rocky Linux

```bash
sudo yum install -y epel-release
sudo yum install -y coturn
```

### Ubuntu / Debian

```bash
sudo apt update
sudo apt install -y coturn
```

### 验证安装

```bash
turnserver --version
```

---

## 2. 配置 coturn

用 `sudo systemctl cat coturn` 确认服务实际读取的配置文件。以下以 `/etc/turnserver.conf` 为例，若安装包使用 `/etc/coturn/turnserver.conf`，请相应替换路径。先备份，再编辑配置文件。

```bash
sudo cp /etc/turnserver.conf /etc/turnserver.conf.bak
sudoedit /etc/turnserver.conf
```

将 `turn.example.com` 替换为解析到服务器的域名。使用 `openssl rand -hex 32` 生成随机共享密钥，妥善保存并替换下面的占位符。仅允许管理员与服务账号读取包含密钥的文件及备份。

```ini
realm=turn.example.com
listening-port=3478
tls-listening-port=5349
cert=/etc/letsencrypt/live/turn.example.com/fullchain.pem
pkey=/etc/letsencrypt/live/turn.example.com/privkey.pem
no-dtls

use-auth-secret
static-auth-secret=<与信令服务器一致的共享密钥>
fingerprint

min-port=49152
max-port=65535
no-tcp-relay

# 仅在服务器位于 NAT 后时配置公网地址与实际中继网卡的映射
# external-ip=<公网IP>/<内网IP>

no-stdout-log
simple-log
log-file=/var/log/coturn/turn.log
```

- 公网地址直接配置在网卡上时通常无需 `external-ip`。经过 NAT 时填写映射，并将 UDP 中继端口按原端口号转发到该内网地址。
- **TLS 证书**的完整证书链必须受客户端信任，证书中的域名必须匹配 `turns:` 地址。确认 coturn 服务账号可以读取证书和私钥，续期后让服务加载新证书。若只部署普通 TURN，去掉 TLS 监听与证书三行，启用 `no-tls` 并保留 `no-dtls`，同时移除客户端配置中的 `turns:` 地址。
- `no-tcp-relay` 关闭面向对端的 TCP 中继分配。客户端仍可通过 TCP 或 TLS 连接 coturn，QuickDesk 在中继侧使用 UDP，因此不要启用 `no-udp-relay`。

---

## 3. 创建日志目录

```bash
sudo mkdir -p /var/log/coturn
sudo chown turnserver:turnserver /var/log/coturn
```

---

## 4. 启用并启动服务

初次部署按系统执行下面的命令。若服务已经运行，修改配置后需在维护窗口执行 `sudo systemctl restart coturn`，重启会中断正在使用的中继连接。

### CentOS / Rocky Linux

```bash
sudo systemctl enable coturn
sudo systemctl start coturn

# 查看状态
sudo systemctl status coturn
```

### Ubuntu / Debian

```bash
# 需要先在 /etc/default/coturn 中启用服务
sudo sed -i 's/^#TURNSERVER_ENABLED=1/TURNSERVER_ENABLED=1/' /etc/default/coturn

sudo systemctl enable coturn
sudo systemctl start coturn

# 查看状态
sudo systemctl status coturn
```

---

## 5. 配置防火墙

按实际启用的监听方式配置主机防火墙、云安全组和 NAT 转发。下表中的域名仅作示例。

| 客户端使用的地址 | 服务器入站端口 | 用途 |
|---|---|---|
| `stun:turn.example.com:3478` | 3478/UDP | 查询公网映射 |
| `turn:turn.example.com:3478?transport=udp` | 3478/UDP | 客户端通过 UDP 访问 TURN |
| `turn:turn.example.com:3478?transport=tcp` | 3478/TCP | 客户端通过普通 TCP 访问 TURN |
| `turns:turn.example.com:5349?transport=tcp` | 5349/TCP | 客户端通过 TLS 访问 TURN |
| `turns:turn.example.com:443?transport=tcp` | 443/TCP | TLS 备用入口，需单独配置监听或四层转发 |
| 所有上述 TURN 入口共用 | 49152–65535/UDP | 为对端分配的中继端口，范围与 `min-port`、`max-port` 一致 |

若使用 443，可将 `tls-listening-port` 调整为 443，或将专用公网入口的 443/TCP 透传至 5349/TCP。请避开同一地址上已有的 HTTPS 服务。普通 HTTP 反向代理无法转发 TURN，且仅放行 HTTPS 的代理可能仍会阻止 TURN over TLS。

使用 firewalld 时，以下命令对应 3478 和 5349 两个监听端口。

```bash
sudo firewall-cmd --permanent --add-port=3478/udp
sudo firewall-cmd --permanent --add-port=3478/tcp
sudo firewall-cmd --permanent --add-port=5349/tcp
sudo firewall-cmd --permanent --add-port=49152-65535/udp
sudo firewall-cmd --reload
sudo firewall-cmd --list-ports
```

使用 ufw 时，执行以下命令。

```bash
sudo ufw allow 3478/udp
sudo ufw allow 3478/tcp
sudo ufw allow 5349/tcp
sudo ufw allow 49152:65535/udp
sudo ufw reload
```

## 6. 与 QuickDesk 信令服务器集成

首次部署时可在信令服务器 `.env` 中设置以下变量。已有部署请在管理后台的「系统设置 → ICE / TURN / STUN」修改。启动时环境变量用于初始化缺失的设置，已有数据库配置优先。详见[信令服务器部署指南](信令服务器部署.md)。

```dotenv
STUN_URLS=stun:turn.example.com:3478
TURN_URLS=turn:turn.example.com:3478?transport=udp,turn:turn.example.com:3478?transport=tcp,turns:turn.example.com:5349?transport=tcp
TURN_AUTH_SECRET=<与coturn相同的共享密钥>
TURN_CREDENTIAL_TTL=86400
```

- `TURN_URLS` 通过逗号分隔多个地址，管理后台也支持按行填写。可追加 `turns:turn-backup.example.com:443?transport=tcp` 等独立节点。一次响应中的全部 TURN 地址共用同一组临时凭据，各节点必须使用相同的共享密钥，提供 TLS 的节点还要分别配置与域名匹配的证书。
- `turns:` 使用 TLS over TCP。证书校验失败时该地址不会自动降级为普通 TCP 或 UDP。QuickDesk 不支持 `turns:` 搭配 `transport=udp`。如果要求所有 TURN 连接都使用 TLS，只发布 `turns:` 地址。混合配置时，ICE 仍可选择显式发布的 `turn:` 地址，也可能直连。
- Qt 桌面端已有的手工 ICE 服务器列表会覆盖信令服务下发的列表，只有 STUN 的手工列表也会影响 TURN。要恢复服务端配置，请清空手工列表并重启客户端。纯局域网模式不使用公网 STUN/TURN。

桌面端主控和被控都要使用支持 TURN/TLS 的 Remoting 内核。Windows 本地打包时，核对 `quickdesk_client.exe`、`quickdesk_host.exe` 和 `quickdesk_core.dll` 来自同一构建。独立构建若仍使用预编译的 v1.0.5，需先发布新内核并更新 `cmake/quickdesk-remoting.cmake` 的依赖版本。

`GET /v1/ice-config` 返回示例如下。`urls` 是数组，`lifetime_duration` 以秒表示配置有效期，默认 `86400s`。信令服务使用到期时间生成用户名，使用共享密钥进行 HMAC-SHA1 签名并将结果编码为 Base64。以下凭据均为占位符。

```json
{
  "ice_servers": [
    {
      "urls": ["stun:turn.example.com:3478"]
    },
    {
      "urls": [
        "turn:turn.example.com:3478?transport=udp",
        "turn:turn.example.com:3478?transport=tcp",
        "turns:turn.example.com:5349?transport=tcp"
      ],
      "username": "<到期时间戳>:quickdesk",
      "credential": "<临时签名>"
    }
  ],
  "turn_config_version": 1,
  "lifetime_duration": "86400s"
}
```

若响应只有 STUN 条目，检查管理后台的 TURN 地址和共享密钥是否都已配置。请勿把完整响应粘贴到日志、公开工单或第三方测试页面。

## 7. 验证部署

按顺序检查以下各层。只看到前一层成功，还需要继续验证后面的步骤。

| 检查项 | 验证方式 | 成功意味着什么 |
|---|---|---|
| 监听与握手 | 从客户端所在网络测试目标端口，使用下方命令校验 TLS 证书 | 该网络能连接目标监听端口，TLS 检查通过时证书链及主机名有效 |
| TURN 分配 | 对照 coturn 的成功分配记录和 QuickDesk 的 `relay` 候选 | 该端已取得中继地址，ICE 仍可能选择直连 |
| 实际选路 | 查看当前选中的候选对，或桌面内核日志中的 `Relay connection: true` | 选中候选对至少一侧为 `relay`，本次连接正在使用中继 |
| 数据传输 | 在隔离测试网络中发起会话，确认持续有画面、输入响应和双向流量 | 中继数据路径可用 |

```bash
# TCP 端口连通性
nc -vz turn.example.com 3478

# TLS 握手与证书校验。使用 443 入口时同步修改端口
openssl s_client -connect turn.example.com:5349 -servername turn.example.com \
  -verify_hostname turn.example.com -verify_return_error </dev/null
```

要单独验证 TLS 中继，可在隔离环境中只发布一个 `turns:` 地址，限制测试两端的直连路径，并保留 coturn 的 UDP 中继端口。查看 coturn 连接日志，或在浏览器的 WebRTC 统计中检查选中本地中继候选的 `relayProtocol`，确认第一跳使用 TLS。候选中的 `protocol=udp` 可能表示中继到对端的传输协议，不能据此判定 TLS 未生效。

---

## 8. 查看日志

```bash
# 实时跟踪日志文件
sudo tail -f /var/log/coturn/turn.log

# 通过 systemd journal 查看
sudo journalctl -u coturn -f

# 筛选错误日志
sudo grep -i "error\|fail\|denied" /var/log/coturn/turn.log
```

---

## 9. 日志轮转配置

```bash
sudo tee /etc/logrotate.d/coturn > /dev/null << 'EOF'
/var/log/coturn/turn.log {
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    postrotate
        /bin/kill -HUP $(cat /var/run/coturn.pid 2>/dev/null) 2>/dev/null || true
    endscript
}
EOF
```

---

## 故障排查

### 401 鉴权失败

首次 TURN 分配出现 401 可能是正常的鉴权质询。先看后续请求是否分配成功。若持续失败，重新获取临时凭据，检查信令服务器与各 coturn 节点的共享密钥、系统时间及凭据到期时间。静态凭据模式另行检查用户名和密码。

```bash
timedatectl status
```

### 握手失败或未生成中继候选

- 若出现 `ICE config fetch failed`，先检查 HTTP 状态码。遇到 403 时核对信令服务的访问策略、应用 API Key 与反向代理配置。不要把 TURN 共享密钥用作 API Key。
- 桌面内核日志中的 `TURN TCP server address unresolved or invalid`、`bind failed` 分别指向地址解析和本地地址绑定。检查 DNS、地址族及本机路由。WSL、Hyper-V 或 VPN 会增加网卡候选，一张网卡失败时仍要检查其余网卡是否获得中继地址。
- 桌面端发现同一地址族的多张可用网卡，且配置了匹配的 TURN/TCP 或 TURN/TLS 时，会保留各网卡候选，并额外让操作系统选择出口。WebRTC 将这组候选作为备用，可能增加 STUN 请求与 TURN 分配次数。禁止中继、限制网卡或纯局域网连接时不启用此策略。出现 `gathering a system route backup` 只表示发起了额外尝试，实际选路仍以选中候选对为准。
- 看到 `TURN TCP setup failed` 或 `TURN TLS setup failed` 时，保留 `net_error`，从同一网络检查端口、证书链、域名、VPN 路由和代理放行规则。普通 TCP 握手成功不能证明 TLS 认证成功。
- 有候选但未选中时，检查最新的 `Selected candidate-pair changed` 及双方候选类型。出现私网地址或虚拟网卡名称不足以判断路由异常。若直连可用，ICE 可以优先选择直连。

### 已选中中继但无流量

确认 `min-port` 至 `max-port` 对应的 UDP 端口在主机防火墙、云安全组与 NAT 上均可达，并检查 `external-ip` 映射。即使客户端使用 443/TCP 连接 TURN，对端仍需访问分配的 UDP 中继端口。

### 服务无法启动

```bash
# 核对配置文件路径与服务账号
sudo systemctl cat coturn

# 查看启动错误
sudo journalctl -u coturn -n 50 --no-pager
```

### 端口被占用

```bash
sudo lsof -i:3478
```

---

## 安全建议

1. 使用临时凭据，限制共享密钥与证书私钥的读取权限。轮换共享密钥时同步更新信令服务和全部中继节点。
2. 按部署范围配置 `denied-peer-ip`，限制中继访问内部服务。
3. 仅开放正在使用的监听端口与配置的 UDP 中继范围。要求 TLS 时检查所有已发布的 TURN 地址。
4. 监控分配数量、流量和鉴权失败率。对外提供排障日志前，遮盖凭据、设备标识及真实网络地址。
