# QuickDesk Signaling Server v1 API

> Updated: 2026-05-12 (v1 refactor; aligned with `docs/dev/信令服务器API重构方案.md` §2.2)
> All routes are version-prefixed under `/v1`. Pre-refactor `/api/v1/*` endpoints are removed.

This document is the canonical client-facing reference for the SignalingServer
HTTP/WS surface. Server source of truth lives in
[`SignalingServer/cmd/signaling/main.go`](../cmd/signaling/main.go); the design
rationale for every decision is in
[`QuickDesk/docs/dev/信令服务器API重构方案.md`](../../docs/dev/信令服务器API重构方案.md).

---

## Table of contents

See also [Temporary device invitations](#temporary-device-invitations).

1. [Conventions](#1-conventions)
2. [Authentication layers](#2-authentication-layers)
3. [Public surface](#3-public-surface)
4. [Auth (register / login / refresh / password reset)](#4-auth)
5. [Current user (`/v1/me/*`)](#5-current-user-v1me)
6. [Devices (host / client side)](#6-devices)
7. [WebSockets](#7-websockets)
8. [Admin surface](#8-admin-surface)
9. [Error format](#9-error-format)
10. [Rate limits](#10-rate-limits)
11. [Realtime event types](#11-realtime-event-types)

---

## 1. Conventions

### 1.1 Wire format

- All requests and responses are `application/json` unless noted.
- All field names on the wire are **`snake_case`** (`device_id`, `access_code`,
  `last_seen_at`, `next_cursor`, `device_count`, `channel_type`, `date_from`,
  …). i18n dictionary keys and language-internal identifiers may keep their
  native casing — only fields that cross the network boundary are normalized.
- Timestamps are RFC 3339 / ISO 8601 with timezone (`2026-05-12T08:52:39Z`).
- All non-2xx responses are RFC 7807 problem details with
  `Content-Type: application/problem+json` (see [§9](#9-error-format)).

### 1.2 Envelopes

- **Single object**: bare object — `{"id": 1, …}`.
- **List**: cursor-paginated — `{"items": [...], "next_cursor": "..." | null, "total": 123?}`.
- **Errors**: RFC 7807 (see §9).

### 1.3 Pagination

List endpoints accept:

- `cursor` — opaque token from the previous response's `next_cursor`. Empty/absent
  means "first page".
- `limit` — page size (default 20, max 100).

Server returns `next_cursor: null` when the cursor reaches the end. Cursors are
order-sensitive: changing sort/filter parameters invalidates the cursor stack —
clients should reset.

### 1.4 Request ID

Every HTTP request gets an `X-Request-ID` header:

- Client may send `traceparent` / `X-Request-ID`; server propagates it.
- Server-generated ULIDs otherwise.
- Error responses echo it as `trace_id` for correlation.

---

## 2. Authentication layers

Three orthogonal layers:

| Layer | Credential | Where it goes | Lifetime |
|---|---|---|---|
| **Server admission** | `X-API-Key` (compile-injected on official binaries; runtime overridable) | All `/v1/*` HTTP requests | Compile-time fixed (or admin override) |
| **Device identity** | `device_secret` (per-device, server-issued at provision time) | `Authorization: Bearer <device_secret>` (host-side device APIs only) | Permanent until rotation |
| **User identity** | `access_token` (short) + `refresh_token` (long) | `Authorization: Bearer <access_token>` (user APIs); refresh only at `POST /v1/auth/tokens:refresh` | access 2 h, refresh 30 d |

Notes:

- `X-API-Key` is the global "official binary admits to official server" gate.
  When the server has no API key configured, the middleware short-circuits to
  pass-through — self-hosted deployments work without any client config.
- WebSocket upgrades (`/v1/realtime/*`) are **not** subject to `X-API-Key`,
  because browsers can't attach custom headers to a WS handshake. They
  authenticate via first-frame auth (§7).
- `device_secret` and the user `access_token` are completely independent. An
  unbound device can connect host signaling without any user; a logged-in user
  can read their devices without any device's secret.
- The "client" role of access-code verify accepts **either** `X-API-Key`
  **or** an `Origin` in the admin-configured `allowed_origins` whitelist —
  this is what lets a browser-only WebClient call the verify endpoint.

---

## 3. Public surface

### 3.1 `GET /health`

Liveness + readiness probe. Public, no auth.

```json
{
  "status": "ok",
  "version": "v2.10.0",
  "components": {
    "postgres": "ok",
    "redis": "ok"
  }
}
```

Returns `503` with `status: "degraded"` if any component is non-`ok`. The
`version` value comes from the `Version` ldflag (`go build -ldflags
"-X main.Version=$(git describe --tags --always)"`); defaults to `"dev"` when
unset.

Use as Kubernetes readiness/liveness probe directly.

### 3.2 `GET /v1/preset`

Returns the unified preset bundle (announcements, links, WebClient URL,
minimum native-client version). Consumed by `PresetManager` in Qt and by the
WebClient bootstrap.

```json
{
  "announcement": { "zh_CN": "...", "en_US": "..." },
  "links":        { "zh_CN": [...], "en_US": [...] },
  "webclient_url": "https://web.quickdesk.cc",
  "min_version":   "2.10"
}
```

### 3.3 `GET /v1/settings/public`

Subset of the runtime settings safe for unauthenticated clients (site name,
brand, login logo URL, registration enabled flag, etc.).

### 3.4 `GET /v1/features`

Feature flag map.

```json
{
  "sms_enabled":      true,
  "register_enabled": true
}
```

### 3.5 `POST /v1/verification-codes`

Single entrypoint for all SMS scenarios. The legacy `/api/v1/sms/send` route is
removed.

Request:

```json
{ "phone": "13800138000", "scene": "login" }
```

Valid `scene` values: `login`, `register`, `reset_password`, `bind_phone`.

Response:

```json
{ "request_id": "vc_01H...", "expires_at": "2026-05-12T08:57:39Z" }
```

Rate limits per phone (Redis `qd:sms:rate:{phone}`):

- 1 / minute
- 3 / 10 minutes
- 10 / 24 hours

---

## 4. Auth

All endpoints under `/v1/auth/*` are public (no user token required) but still
sit behind `X-API-Key` when the server has one configured.

### 4.1 `POST /v1/auth/register`

Registers a new account and **automatically logs in** — the response carries
the same envelope as `/v1/auth/sessions` so the client doesn't need to
re-prompt for password.

Request:

```json
{
  "username":  "barry",
  "password":  "...",
  "phone":     "13800138000",
  "email":     "barry@example.com",
  "sms_code":  "123456"
}
```

`phone` / `email` / `sms_code` are optional unless the server requires phone
verification on register (see `/v1/features.register_enabled` semantics).

Response (200):

```json
{
  "user": {
    "id":         1,
    "username":   "barry",
    "phone":      "13800138000",
    "email":      "barry@example.com",
    "level":      "V1",
    "device_count": 0,
    "channel_type": "全球",
    "status":     true,
    "created_at": "2026-05-12T08:52:39Z",
    "updated_at": "2026-05-12T08:52:39Z"
  },
  "access_token":       "...",
  "access_expires_at":  "2026-05-12T10:52:39Z",
  "refresh_token":      "...",
  "refresh_expires_at": "2026-06-11T08:52:39Z"
}
```

### 4.2 `POST /v1/auth/sessions` — password login

```json
{ "identifier": "barry", "password": "..." }
```

`identifier` may be username, phone, or email. Response is identical to
`POST /v1/auth/register`.

### 4.3 `POST /v1/auth/sessions:sms` — SMS login

```json
{ "phone": "13800138000", "sms_code": "123456" }
```

Same response envelope.

### 4.4 `POST /v1/auth/tokens:refresh`

```json
{ "refresh_token": "..." }
```

Response:

```json
{
  "access_token":       "...",
  "access_expires_at":  "...",
  "refresh_token":      "...",
  "refresh_expires_at": "..."
}
```

**Rotation semantics**: the server invalidates the old refresh token
(Redis `GETDEL`) and issues a new one in the same family. Reusing a
previously rotated refresh token causes the entire family to be revoked and
returns `401 REFRESH_INVALID` — the leaked client must re-login.

### 4.5 `POST /v1/auth/password-resets`

```json
{ "phone": "13800138000" }
```

Sends an SMS code (scene `reset_password`).

### 4.6 `POST /v1/auth/password-resets:confirm`

```json
{ "phone": "13800138000", "sms_code": "123456", "new_password": "..." }
```

On success, every existing session of the user is revoked (clients receive a
`session.revoked` realtime event and must clear local credentials).

---

## 5. Current user (`/v1/me/*`)

Requires `Authorization: Bearer <access_token>`. On `401 TOKEN_EXPIRED`,
clients must silently call `/v1/auth/tokens:refresh` and retry once; a second
401 means the session has ended and the client should clear local state and
return to the login flow.

### 5.1 Profile

| Method | Path | Body | Notes |
|---|---|---|---|
| `GET` | `/v1/me` | — | Returns the user object (same shape as `register`). |
| `PUT` | `/v1/me/password` | `{old_password, new_password}` | Revokes all of the user's sessions. |
| `PUT` | `/v1/me/username` | `{username}` | |
| `PUT` | `/v1/me/phone` | `{phone, sms_code}` | SMS verification required. |
| `PUT` | `/v1/me/email` | `{email}` | |

### 5.2 Sessions

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/me/sessions` | Lists active sessions (`{id, user_agent, ip, last_seen_at, created_at}`). |
| `DELETE` | `/v1/me/sessions/current` | Logs out the current session. |
| `DELETE` | `/v1/me/sessions/:session_id` | Kicks another session. |

### 5.3 My devices

The unified envelope is `{items: [DeviceItem], next_cursor}`. Every
`DeviceItem` has the canonical shape:

```jsonc
{
  "device_id":   "176017615",
  "device_name": "Barry-PC",
  "remark":      "office desktop",
  "online":      true,    // derived: hb && wsconn — never persisted
  "logged_in":   true,    // derived: logged_in_intent && online
  "access_code": "633732",
  "os":          "win",
  "os_version":  "11",
  "app_version": "2.10.0",
  "last_seen_at":"2026-05-12T08:52:39Z"
}
```

| Method | Path | Body | Notes |
|---|---|---|---|
| `GET` | `/v1/me/devices?cursor=&limit=` | — | Cursor-paginated list. |
| `POST` | `/v1/me/devices` | `{device_id}` | Bind / take-over. Idempotent — re-binding a device already owned by `me` is a 200 no-op. Take-over publishes `device.ownership.lost` to the previous owner. |
| `GET` | `/v1/me/devices/:device_id` | — | One-shot device detail. |
| `PATCH` | `/v1/me/devices/:device_id` | `{remark?, device_name?}` | Partial update. |
| `DELETE` | `/v1/me/devices/:device_id` | — | Unbind (clears `user_id` and `logged_in_intent`). |
| `DELETE` | `/v1/me/devices/:device_id/session` | — | Marks `logged_in_intent = false` without unbinding. Used by the Qt logout flow. |

### 5.4 Connections (history)

| Method | Path | Body |
|---|---|---|
| `GET` | `/v1/me/connections?cursor=&limit=&since=` | — |
| `POST` | `/v1/me/connections` | `{device_id, duration, status: "success"\|"failed", error_msg?}` |
| `GET` | `/v1/me/recordings?cursor=&limit=` | — |
| `POST` | `/v1/me/recordings` | `{device_id, device_name?, session_id?, status, format?, artifact_path?, artifact_url?, thumbnail_path?, duration_seconds?, size_bytes?, started_at?, ended_at?}` |
| `GET` | `/v1/me/recordings/:id` | — |
| `PATCH` | `/v1/me/recordings/:id` | `{status?, format?, artifact_path?, artifact_url?, thumbnail_path?, duration_seconds?, size_bytes?, ended_at?}` |
| `DELETE` | `/v1/me/recordings/:id` | Deletes the row **and the stored media/preview files** it points at. |
| `POST` | `/v1/me/recordings/:id/artifact` | Media bytes. `multipart/form-data` with a `file` part, or a raw body plus `?ext=.mp4\|.mkv\|.webm\|.h264\|.grf`. |
| `GET` | `/v1/me/recordings/:id/artifact` | Streams the stored media back. Owner only. |
| `POST` | `/v1/me/recordings/:id/artifact-ticket` | Mints `{url, expires_at}` for playback without an `Authorization` header. |
| `POST` | `/v1/me/recordings/:id/thumbnail` | Preview image (JPEG or PNG) for the recordings list. `multipart/form-data` with a `file` part, or a raw body plus `?ext=.jpg\|.jpeg\|.png`. |
| `GET` | `/v1/me/recordings/:id/thumbnail` | Streams the stored preview back. Owner only. |
| `POST` | `/v1/me/recordings/:id/thumbnail-ticket` | Mints `{url, expires_at}` for the preview, same rules as the artifact ticket. |

`session_recordings` is the control-plane index for remote-session media. The
recording engine owns the artifact and reports its metadata through
`POST /v1/me/recordings`. The bytes themselves are pushed with
`POST /v1/me/recordings/:id/artifact` and read back through the matching `GET`
route — there is deliberately **no static directory mount**, every download is
ownership-checked.

Signed playback links: `<video src>`, `window.open` and `<a download>` cannot
carry an `Authorization` header, so those two routes have ticket variants.
`POST .../artifact-ticket` and `POST .../thumbnail-ticket` return a URL of the
form `/v1/recordings/:id/artifact?t=...` (or `/thumbnail?t=...`) signed with
`RECORDING_URL_SECRET` (falling back to `API_KEY`), valid for
`RECORDING_TICKET_TTL_SECONDS` (default `600`). The two routes live outside the
API-key and user-auth groups because a top-level browser navigation carries
neither header; the ticket is the credential. Each ticket is scoped to one
media kind, so a playback link cannot be replayed against the preview route.

Upload behaviour worth knowing:

- the stored file name is derived from `(user_id, recording_id)` and a
  whitelisted extension (`.mp4 .m4v .mkv .webm .h264 .grf`); the uploaded
  filename never reaches the filesystem, so traversal is not possible;
- bytes are written to `<name>.part` and renamed, so a dropped upload cannot
  leave a half-written artifact under the real name;
- the upload sets `artifact_url` (server-relative), `size_bytes` and `format`,
  and flips `status` from `recording` to `completed`. A `failed` status is left
  alone so a client can still report failure;
- the size limit is `RECORDING_MAX_UPLOAD_MB` (default `2048`), and files live
  under `RECORDING_DIR` (default `data/recordings`).

Previews follow the same storage rules with a much smaller budget: the cap is
2 MiB (`min(2 MiB, RECORDING_MAX_UPLOAD_MB)`), the file is named
`thumb-<recording_id>.<ext>` next to the media, and only `.jpg`/`.jpeg`/`.png`
are accepted. Unlike an artifact, the bytes are **sniffed** (JPEG `FF D8 FF`,
PNG signature) and the declared extension must match them, because the
recordings list renders this image inline. A successful upload writes
`thumbnail_url` and removes any preview left under the other extension. Only
the relative URL is stored, so `thumbnail_url` is never an absolute host and
the value survives a redeploy behind a different name.

Status lifecycle: a client opens the row as `recording`, uploads the bytes, and
the server flips it to `completed` when they arrive. If the upload never lands the
client marks the row `failed`. If a client dies mid-capture the row is repaired by
the stale sweep below, so `recording` is never a terminal state.

Retention is opt-in: `RECORDING_RETENTION_DAYS` (default `0` = keep media
forever) deletes media files older than the window while **keeping the index
row**; `artifact_path`/`artifact_url`/`size_bytes` are cleared, so playback
stops being offered and the artifact route answers `404`. A stored preview is
deleted by the same pass and `thumbnail_path`/`thumbnail_url` are cleared with
it, so a purge never leaves an image orphaned on disk. `RECORDING_STALE_MINUTES`
(default `240`) is how long `recording` may stay open before it is marked
`failed`. Both passes run every `RECORDING_SWEEP_INTERVAL_MINUTES` (default `30`)
and can be triggered on demand through the admin endpoints below.

Deleting a recording (`DELETE /v1/me/recordings/:id` or the admin equivalent)
drops the media and the preview along with the row. The same pass also reaps
**orphan files** - stored files under `RECORDING_DIR` whose index row is gone,
for example because an unlink failed earlier - once they are more than an hour
old. Upload temporaries (`.part`) are never matched, so an in-flight upload
cannot be reaped.

### 5.5 Favorites

| Method | Path | Body |
|---|---|---|
| `GET` | `/v1/me/favorites` | — |
| `POST` | `/v1/me/favorites` | `{device_id, device_name?, access_password?}` |
| `PATCH` | `/v1/me/favorites/:device_id` | `{device_name?, access_password?}` |
| `DELETE` | `/v1/me/favorites/:device_id` | — |

`FavoriteItem` shape: `{device_id, device_name, access_password, created_at}`.

---

## 6. Devices

These endpoints serve the **device side** (Chromium host, headless agents,
official Qt instances acting on behalf of the host). All require
`X-API-Key`; most additionally require `Authorization: Bearer <device_secret>`.

### 6.1 `POST /v1/devices:provision`

First-run provisioning. Allocates `(device_id, device_secret)` and persists
the secret hash.

Auth: `X-API-Key` only.

Request:

```json
{
  "device_uuid":  "01H...-deterministic-from-hardware",
  "os":           "win",
  "os_version":   "11",
  "app_version":  "2.10.0"
}
```

Response (200):

```json
{
  "device_id":     "176017615",
  "device_secret": "<plaintext, returned only here>",
  "device_uuid":   "01H...",
  "issued_at":     "2026-05-12T08:52:39Z"
}
```

Re-provisioning the same `device_uuid` is allowed and rotates the secret
(old secret becomes invalid). Owner / access-code / `logged_in_intent` are
preserved.

### 6.2 `POST /v1/devices/:device_id/heartbeat`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Request (all fields optional):

```json
{ "app_version": "2.10.0", "os": "win", "stats": { "cpu": 12.5 } }
```

Response:

```json
{
  "server_time":                "2026-05-12T08:52:39Z",
  "turn_config_version":        4,
  "suggested_heartbeat_interval_sec": 30
}
```

The server may set a `Retry-After: <n>` header to throttle the host. Clients
**must** honor it.

心跳、签发信令令牌和上传访问码使用同一套设备鉴权。仅在确认密钥不匹配或设备记录不存在时，主机才进入身份恢复流程。服务暂不可用时保留原设备身份，退避后重试。重新注册会轮换密钥。

```mermaid
flowchart TD
    A[校验设备身份] -->|密钥不匹配| B[401 DEVICE_SECRET_INVALID]
    A -->|设备记录不存在| C[404 DEVICE_NOT_FOUND]
    A -->|依赖服务异常| D[503 SERVICE_UNAVAILABLE]
    A -->|通过| E[更新心跳并核对在线状态]
    E -->|状态服务异常| F[503 PRESENCE_UNAVAILABLE]
    D --> G[保留凭据并退避重试]
    F --> G
    E -->|成功| H[按正常周期发送下一次心跳]
```

The host watches `turn_config_version` for changes; on bump, it re-fetches
`/v1/ice-config` (this is the only signal a host needs to pick up admin TURN
changes — see §2.19 of the design doc).

### 6.3 `POST /v1/devices/:device_id/signal-tokens`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Issues a one-shot `signal_token` valid for 300 seconds, used by the host to
authenticate its `/v1/realtime/signal` first frame. **Hosts must request a
fresh token before every WS connection — never cache.**

Response:

```json
{ "signal_token": "stk_01H...", "expires_at": "2026-05-12T08:57:39Z" }
```

### 6.4 `PUT /v1/devices/:device_id/access-code`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Reports the current plaintext access code. Issued by Qt (which receives the
`device_secret` over native-messaging from the Chromium host at process
startup; held only in Qt process memory, never persisted).

Request:

```json
{ "access_code": "633732" }
```

Response: `204 No Content`. Server publishes `device.access_code.changed` to
the owning user's realtime events stream (the event payload **never** contains
the plaintext code — only a `changed` flag).

### 6.5 `POST /v1/devices/:device_id/access-code:verify`

The **client-side** verify entrypoint. Used by the WebClient (browser) and Qt
to validate an access code and obtain a one-shot `signal_token`.

Auth: `X-API-Key` **or** `Origin` in the admin-configured `allowed_origins`
whitelist (whichever the request can satisfy). Browsers depend on the second
form.

Request:

```json
{ "code": "633732" }
```

Response (200):

```json
{ "signal_token": "stk_01H...", "expires_at": "2026-05-12T08:53:39Z" }
```

Error path:

| HTTP | `code` | Meaning |
|---|---|---|
| `404` | `DEVICE_NOT_FOUND` | No such `device_id` registered |
| `409` | `HOST_OFFLINE` | 已通过访问码校验，确认设备缺少有效心跳或信令连接 |
| `503` | `PRESENCE_UNAVAILABLE` | 无法判断设备是否在线，请稍后重试 |
| `503` | `SERVICE_UNAVAILABLE` | 访问码验证或签发信令令牌暂时不可用 |
| `403` | `INVALID_CODE` | Access code is wrong (counts toward rate-limit budget) |
| `403` | `TOO_MANY_ATTEMPTS` | Rate limit exceeded; honor the `Retry-After` header |

Rate limits (Redis `INCR`-based, 60-second windows):

- `(device_id, ip)` — 5 wrong attempts → 403 `TOO_MANY_ATTEMPTS`
- `ip` (any device) — 60 total attempts → 429
- `device_id` (any ip) — 30 wrong attempts → 403

### 6.6 `GET /v1/ice-config`

Returns the global ICE configuration. Auth: `X-API-Key` (or hosts may
additionally present `Authorization: Bearer <device_secret>`).

```json
{
  "ice_servers": [
    { "urls": ["stun:stun.l.google.com:19302"] },
    { "urls": ["turn:turn.example.com:3478"], "username": "...", "credential": "..." }
  ],
  "turn_config_version": 4
}
```

---

## 7. WebSockets

Two long-lived endpoints. Both authenticate via **first-frame auth** because
browsers can't attach custom headers to WS upgrades.

Both endpoints `close(4401)` connections that don't send a valid auth frame
within 5 seconds of the upgrade.

### 7.1 `GET /v1/realtime/events` — user event stream

Used by Qt and the WebClient to receive snapshot + incremental updates for
my devices and favorites.

Handshake:

```
1. Client opens WS.
2. Client sends:   {"type":"auth", "access_token":"...", "since_rev": 4217?}
3. Server replies: {"type":"auth_ok", "server_rev": 4218}
4. Server immediately sends a snapshot OR (if `since_rev` is recent enough)
  replays missed events from Redis stream `qd:events:user:{user_id}`.
5. Server sends:  {"type":"bootstrap_done", "server_rev":4218}
```

Snapshot frame:

```json
{
  "type": "snapshot",
  "server_rev": 4218,
  "data": {
    "devices":   [DeviceItem, ...],
    "favorites": [FavoriteItem, ...]
  }
}
```

Clients must **replace** local state on snapshot — never merge. Subsequent
events with `device.*` / `favorite.*` types are patches and must be applied
in-place. Clients must apply snapshot/replay/events only when their
`server_rev` is newer than the last applied revision; stale frames are ignored.
Clients must not depend on HTTP `/v1/me/devices` responses to order or repair
realtime state, because HTTP and WS frames can arrive in either order.

If the gap is too large (Redis stream has been trimmed), the server replies
`{type:"snapshot_required"}` and then sends a fresh authoritative `snapshot`
on the same connection. Clients may also choose to reconnect without
`since_rev`, but they must remain compatible with the same-connection snapshot
path.

`session.revoked` events on this stream mean the user's session has been
terminated by an admin (or family rotation detected a leak). Clients should
clear local credentials and exit to login.

### 7.2 `GET /v1/realtime/signal` — SDP/ICE relay

Used by hosts and clients (browser / native) for WebRTC signaling.

Handshake:

```
1. Client/host opens WS.
2. First frame:
   {"type":"auth", "signal_token":"...", "role":"host"|"client",
    "device_id":"176017615", "client_id":"cli-..." }     // client_id for clients only
3. Server replies: {"type":"auth_ok", "session_id":"..."} on success.
4. SDP/ICE relay begins (existing jingle envelope reused).
```

Sending SDP/ICE before `auth_ok` causes the server to drop and close the
connection. `signal_token` is single-use — it is `GETDEL`'d at first-frame
auth and may not be re-presented on a different WS.

A host that goes offline mid-session causes the server to push
`{"type":"error", "code":"PEER_DISCONNECTED"}` to all bound clients and close
their WS. The client should record a `connections` entry with
`status: "failed"`.

---

## 8. Admin surface

Mounted at `/v1/admin/*`. All endpoints require an admin access token; writes
additionally require 2FA-enabled super-admin (see §2.16 of the design doc).
The admin web SPA in [`SignalingServer/web/`](../web/) is the reference
consumer. Client implementers should consult the admin web source for exact
request shapes; this section documents only the route table.

### 8.1 Admin auth

| Method | Path | Body | Notes |
|---|---|---|---|
| `POST` | `/v1/admin/auth/sessions` | `{username, password, totp_code?}` | If account has 2FA enabled and `totp_code` is omitted, server returns `401 TOTP_REQUIRED` with `pre_token`. |
| `POST` | `/v1/admin/auth/sessions:totp` | `{pre_token, totp_code}` | Two-step completion. |
| `POST` | `/v1/admin/auth/tokens:refresh` | `{refresh_token}` | |
| `DELETE` | `/v1/admin/auth/sessions/current` | — | |

### 8.2 Admin accounts (CRUD over admins themselves)

| Method | Path |
|---|---|
| `GET` | `/v1/admin/admins` |
| `POST` | `/v1/admin/admins` |
| `GET` | `/v1/admin/admins/:id` |
| `PATCH` | `/v1/admin/admins/:id` |
| `DELETE` | `/v1/admin/admins/:id` |
| `POST` | `/v1/admin/admins/me/2fa/setup` |
| `POST` | `/v1/admin/admins/me/2fa/verify` |
| `DELETE` | `/v1/admin/admins/me/2fa` |

管理员列表返回 `current_admin_id`。管理账户写入时复核当前数据库中的超级管理员角色，最后一名启用的超级管理员不可停用、降级或删除。邮箱传空字符串可清空，省略则保留。权限或密码变更、停用、删除均撤销原有会话。两步验证操作只作用于本人，已启用时不能再次请求覆盖密钥。登录第二步的 `pre_token` 只能尝试一次。

### 8.3 Business users

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/users` | Filters: `channel_type`, `status`, `level`, `q`. |
| `POST` | `/v1/admin/users` | |
| `POST` | `/v1/admin/users:batch` | `{ids: [...], op: "enable"\|"disable"\|"delete"\|"set_level"}` |
| `GET` | `/v1/admin/users/:id` | |
| `GET` | `/v1/admin/users/:id/details` | Includes bound devices + active sessions. |
| `PATCH` | `/v1/admin/users/:id` | |
| `DELETE` | `/v1/admin/users/:id` | Cascades: `UPDATE devices SET user_id=NULL, logged_in_intent=false WHERE user_id=?`. |
| `POST` | `/v1/admin/users/:id/sessions:revoke` | Kicks every session of that user. |
| `PATCH` | `/v1/admin/users/:id/device-count` | `{device_count: N}`，允许 0。 |

新建和编辑账号使用 `device_count` 和 `status`，支持明确提交 0 和 false。用户详情中的设备不包含明文访问码。会话查询失败时返回 `sessions_available:false`，界面不可据此断言用户没有在线会话。切换列表排序或筛选条件要从第一页重新请求。

### 8.4 Devices

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/devices` | 设备列表，支持按在线状态排序和筛选。 |
| `POST` | `/v1/admin/devices:batch` | `{ids: [...], op: "delete"\|"assign_group"\|"remove_group"}` |
| `GET` | `/v1/admin/devices/:device_id` | 单台设备状态及最近 50 条连接历史。 |
| `DELETE` | `/v1/admin/devices/:device_id` | Hard delete. |
| `POST` | `/v1/admin/devices/:device_id/unbind` | Force-unbind, keep device record. |
| `POST` | `/v1/admin/devices/:device_id/secret:rotate` | 轮换设备密钥，原密钥失效。管理页应加 `?redact=1`，成功时仅返回 `device_id`。 |

#### 管理端设备列表

`GET /v1/admin/devices?sort=online&order=desc&limit=20` 将在线设备排在前面。将 `order` 改成 `asc` 可让离线设备优先。同一状态下按内部 `id` 降序排列。

| 参数 | 行为 |
|---|---|
| `sort` | 支持 `id`、`device_id`、`device_name`、`os`、`app_version`、`last_seen_at`、`created_at`、`updated_at`、`online`。省略或未知时按 `id` 排序。 |
| `order` | `asc` 升序或 `desc` 降序，默认降序。普通字段值相同时按相同方向的 `id` 排序。 |
| `online` | `true` 或 `1` 仅在线，`false` 或 `0` 仅离线，省略时不限。 |
| `search` | 不区分大小写，按设备号或设备名匹配字面子串。 |
| `group_id` | 分组的正整数 ID，可与搜索、系统和在线状态筛选同时使用。 |
| `os` | 不区分大小写，`Windows` 匹配 Win、Win32、Win64 等，`macOS` 匹配 Mac、OSX、Darwin 等。支持 Android、Linux 和其他原始值，`Unknown` 包含未上报的系统。 |
| `limit`、`cursor` | 每页默认 50，最多 200。后续请求原样带上响应的 `next_cursor`。改变条件时从第一页重新请求。 |

服务端先应用搜索和系统筛选。涉及在线条件时，批量读取全部候选设备的心跳与有效信令实例，使用同一份状态计算 `online`、排序、筛选和 `total`，再读取当前页详情。状态服务不可用时返回 HTTP 503 和 `presence_unavailable`。

在线排序或筛选时，游标记录已读设备的顺序和在线状态摘要。未读区域内的上下线或增删若未跨越翻页边界，后续页会使用最新结果和总数。若已读区域发生变化、上一页末项消失或下一页已空，接口返回 HTTP 409 和 `DEVICE_LIST_CHANGED`。此时请丢弃游标，从第一页重新加载。旧版仅含 ID 的游标仍可使用，但只能检测上一页末项是否仍在结果中以及后续页是否存在。

管理端设备列表和单台详情中的 `access_code` 固定为空字符串，`access_code_set` 表示已有且启用了访问码。普通主控的授权接口保持不变。

单台详情和列表依据同一组心跳、信令实例和连接租约判定在线状态，状态服务故障时均返回 HTTP 503。若仅连接历史读取失败，详情仍返回 HTTP 200、`history_available=false` 和空的 `connection_history`。当 `history_available=true` 时，空数组表示没有历史记录。

设备详情与密钥轮换使用 `Cache-Control: no-store`。旧调用未传 `redact=1` 时仍按原契约一次性返回 `device_secret`。设备不存在时返回 HTTP 404，不发布轮换成功事件。

#### 批量管理设备

`POST /v1/admin/devices:batch` 的 `ids` 是 1 至 1000 个不重复的九位设备号字符串。传入 `op=assign_group` 或 `op=remove_group` 时必须同时提供正整数 `group_id`。重复加入同组、移出非成员均按成功处理。删除使用 `op=delete`，删除设备时一并解除有效绑定、移除分组关系，保留历史记录。

操作成功返回 `{"status":"ok"}`。设备删除和分组写入各自按整批提交，删除或添加时遇到缺失设备、分组不存在或数据库写入失败时整批回滚。移出分组也可用来清理旧版遗留的失效成员。

### 8.5 Bindings / groups / stats / audit / preset / settings / webhooks

| Method | Path |
|---|---|
| `GET` | `/v1/admin/device-bindings` |
| `GET` `POST` `PATCH` `DELETE` | `/v1/admin/groups[/:id]` |
| `GET` `POST` `DELETE` | `/v1/admin/groups/:id/devices` |
| `GET` | `/v1/admin/branding`，使用管理端会话获取站点公开信息。 |
| `GET` | `/v1/admin/stats` |
| `GET` | `/v1/admin/system/status` |
| `GET` | `/v1/admin/connections` |
| `GET` | `/v1/admin/activity` |
| `GET` | `/v1/admin/trends?range=24h\|7d\|30d` |
| `GET` | `/v1/admin/audit-logs` （支持 `action`、`admin`、`date_from` 和 `date_before`，兼容 `date_to`） |
| `GET` `DELETE` | `/v1/admin/recordings[/:id]` (list filters `user_id` / `device_id` / `status` / `q`; delete writes audit action `recording.delete`) |
| `GET` | `/v1/admin/recordings/:id/artifact` (cross-user download; audit action `recording.download`) |
| `GET` | `/v1/admin/recordings/:id/thumbnail` (cross-user preview; audit action `recording.thumbnail.download`) |
| `GET` | `/v1/admin/recordings:storage` — `{artifact_count, total_bytes, retention_days, stale_after_minutes}` |
| `POST` | `/v1/admin/recordings:sweep` — runs the stale + retention + orphan pass now; returns `{stale_marked_failed, artifacts_purged, bytes_freed, orphans_removed}` and audits `recording.sweep` |
| `GET` `PUT` | `/v1/admin/preset` |
| `GET` `PUT` | `/v1/admin/settings` |
| `GET` `POST` `PATCH` `DELETE` | `/v1/admin/webhooks[/:id]` |
| `POST` | `/v1/admin/webhooks/:id/test` |

#### 业务监控、连接与筛选

- `GET /v1/admin/stats` 的在线状态不可读时返回 503，避免把状态服务故障误报为全部离线。今日数据以 UTC 零点为界。
- `GET /v1/admin/connections?summary=1` 跳过在线设备明细。返回 `signal_hosts`、`signal_clients`、`event_streams` 和总数 `websocket_connections`。旧别名 `current_connections` 仍然存在，不能用于推断成功的桌面会话数。
- `api_requests_today` 仍为单进程日累计。新字段 `api_window` 统计最近 300 秒内完成的业务 HTTP 请求。包含设备心跳和授权轮询，排除后台、预检、实时连接及未匹配路由。按实际已观察秒数计算 `rps`，返回 `observed_seconds`、`requests`、`failed`、`client_errors`、`server_errors`、`server_error_rate`（百分比）、`slow_threshold_ms`、`slow_requests`、`avg_ms` 和 `max_ms`。`trend` 由旧到新共 10 个 30 秒桶，每个含请求数和 5xx 数。`endpoints` 按请求方法和路由模板汇总，不含设备 ID 或查询字符串。
- `GET /v1/admin/trends` 返回 `interval` 及 `connections`、`users`、`devices` 三组等长数据。24h 以 UTC 小时分桶，7d 与 30d 按 UTC 日。每个点包含 `day` 时间戳和 `count`，无记录的时段补零。
- `GET /v1/admin/activity` 按客户端上报的连接记录分页。`date_range` 可选 today、7days、30days、all，`status` 可选 success、failed、timeout，`device_id` 可为 1 至 9 位数字。游标包含首次查询的时间上界，翻页不跨越本次查询的日期边界。
- 审计导出复用列表条件，`date_before` 是排他上界，日期时间使用 RFC 3339。导出超过 100000 行返回 `AUDIT_EXPORT_TOO_LARGE`，需缩小筛选范围。

#### 设置与预设

两个接口的读写响应都给出 `can_edit`，只允许在用的超级管理员保存。编辑时将读取到的 `updated_at` 原文作为 `expected_updated_at` 提交。冲突返回 409 `CONFIG_CHANGED`。旧客户端可省略该字段。配置更新只提交有改动的字段，空串和省略有不同含义。

新管理页面请求 `/v1/admin/settings?redact=1`，只读取 `secret_flags` 标记的密钥状态和本次请求的 `client_ip`。普通管理员即使不带该参数也只得到脱敏值。新版表单将未改动的密钥字段省略。明确清除才提交空串。白名单格式错误返回 `INVALID_ADMIN_IP`，新名单将排除当前 IP 时返回 409 `ADMIN_IP_EXCLUDED`，仅用户再次明确确认后可带 `confirm_ip_exclusion:true` 保存。

预设仍用 `notice` 和 `links` 两个语言映射的 JSON 字符串，另有 `min_version` 和 `webclient_url`。编辑器不会清掉未知语言。分组编辑支持将描述显式清空。

#### Webhook 接收端与投递

`GET /v1/admin/webhooks` 返回 `items` 和 `supported_events`。创建或编辑时传入事件名数组 `events`，读取时此字段仍为 JSON 数组字符串。未支持的旧事件保留原名，不会自动订阅其他事件。请先核对新事件的数据范围，再手动选择。

| 支持的事件 | 触发条件与公开字段 |
|---|---|
| `device.online.changed` | 已绑定设备的在线状态变化，包含 `device_id` 和布尔值 `online`。 |
| `device.secret.rotated` | 管理员轮换设备密钥，仅包含 `device_id`。 |
| `turn.config.changed` | TURN 配置变化，包含 `turn_config_version`。 |
| `session.revoked` | 会话撤销，仅通知事件发生，不包含账号或会话标识。 |

接收端收到 JSON 的 `event`、UTC 时间 `timestamp` 和 `data`。`data.type` 为事件名，其余字段按上表提供。设置签名密钥后，`X-Webhook-Signature` 是 `sha256=` 加上对原始请求体计算的 HMAC-SHA256 小写十六进制值。请勿记录签名密钥或完整接收地址。列表和详情中的 `url` 只显示协议、主机和端口，`url_fingerprint` 用于区分同一来源下的接收端，`secret_set` 表示已配置签名。编辑时省略 `url` 或 `secret` 可保留原值，显式传入空字符串 `secret` 会移除签名。

确认后调用 `POST /v1/admin/webhooks/:id/test`，可用 `X-Webhook-Fingerprint` 附上列表中的地址指纹。目标发生变化时返回 HTTP 409。测试仅向所选地址发送一次 `webhook.test`，停用中的配置也能测试。接收端返回 2xx 时，接口返回 `delivered=true`、`http_status`、`last_triggered` 和 `recorded`。失败时返回 HTTP 502，问题响应的 `result` 内有同样的字段和 `reason`。未收到 HTTP 响应时状态码为 0。`recorded=false` 表示结果未写入当前配置。正式投递单次超时 10 秒，网络故障、429 或 5xx 最多尝试三次。投递为尽力而为，并发达到上限时会记录跳过的事件。

**私有化部署升级**。默认仅允许公网 HTTP 和 HTTPS 目标，建议使用 HTTPS。需要内网投递时，在服务进程环境变量 `WEBHOOK_PRIVATE_CIDRS` 中填写逗号分隔的 RFC 1918 或 IPv6 ULA 子网，例如 `192.168.20.0/24,10.1.2.3/32`。修改后重启服务，容器部署需重新加载环境变量。旧地址仍保留，未放行的内网目标会报告 `blocked`。每次连接都会校验解析结果，不跟随重定向，不使用代理，不放行回环、链路本地或保留地址。

> **Why `webhooks/:id/test` and not `webhooks/:id:test`** — gin's httprouter
> cannot register a literal suffix on a wildcard segment. The AIP-136-style
> `:test` would silently fail to register. Sub-resource form is RESTful and
> consistent with what gin can express. See §6 W1 in the design doc for the
> historical record. All other "colon action" endpoints (`sessions:sms`,
> `tokens:refresh`, `users:batch`, `secret:rotate`, …) have a
> literal segment before the colon and work fine. The `2fa/setup` and
> `2fa/verify` endpoints are exceptions — they use sub-resource form because
> `2fa:setup` vs `2fa:verify` would be two competing wildcards on the same
> segment (same issue as `webhooks/:id:test`).

---

## 9. Error format

Every non-2xx response is RFC 7807 problem-details with
`Content-Type: application/problem+json`:

```json
{
  "type":     "https://quickdesk.io/problems/device-not-found",
  "title":    "Device not found",
  "status":   404,
  "detail":   "Device 176017615 is not registered",
  "instance": "/v1/me/devices/176017615",
  "code":     "DEVICE_NOT_FOUND",
  "trace_id": "01H..."
}
```

Common `code` values:

| Code | HTTP | When |
|---|---|---|
| `INVALID_REQUEST` | 400 | Body / query validation failed |
| `UNAUTHORIZED` | 401 | Missing or malformed auth |
| `DEVICE_SECRET_INVALID` | 401 | 设备密钥不匹配 |
| `TOKEN_EXPIRED` | 401 | `access_token` expired — try refresh once |
| `TOKEN_INVALID` | 401 | `access_token` revoked or never existed |
| `REFRESH_INVALID` | 401 | `refresh_token` expired / leaked / replayed |
| `TOTP_REQUIRED` | 401 | Admin login needs second factor |
| `FORBIDDEN` | 403 | Authenticated but not allowed |
| `INVALID_CODE` | 403 | Wrong access code (counts toward rate budget) |
| `TOO_MANY_ATTEMPTS` | 403 | Rate limit hit; see `Retry-After` |
| `DEVICE_NOT_FOUND` | 404 | No such `device_id` |
| `NOT_FOUND` | 404 | Resource not found |
| `CONFLICT` | 409 | Generic conflict |
| `HOST_OFFLINE` | 409 | Verify reached an offline host |
| `RATE_LIMITED` | 429 | IP-level rate limit |
| `INTERNAL` | 500 | Server bug — file an issue with `trace_id` |
| `SERVICE_UNAVAILABLE` | 503 | 服务暂不可用，保留凭据并退避重试 |
| `PRESENCE_UNAVAILABLE` | 503 | 设备状态暂不可读，保留上次成功取得的设备列表 |

Clients must read both `status` and `code`. Display `detail` to the user when
no localized i18n key matches `code`.

---

## 10. Rate limits

| Surface | Window | Quota |
|---|---|---|
| `POST /v1/verification-codes` per phone | 1 min / 10 min / 24 h | 1 / 3 / 10 |
| `POST /v1/devices/:id/access-code:verify` per `(device, ip)` (errors only) | 60 s | 5 |
| same per `ip` (any device) | 60 s | 60 |
| same per `device_id` (errors only, any ip) | 60 s | 30 |
| `POST /v1/devices/:id/heartbeat` per device | min interval | 1 s |
| `POST /v1/devices/:id/signal-tokens` per device | min interval | 1 s |

Hits return `403 TOO_MANY_ATTEMPTS` or `429 RATE_LIMITED` with `Retry-After`.

---

## 11. Realtime event types

Pushed over `/v1/realtime/events` to the owning user. Event payloads never
include access-code plaintext, `device_secret`, or `refresh_token`.

| `type` | When | Payload sketch |
|---|---|---|
| `device.online.changed` | 心跳和信令连接共同决定在线状态，状态变化时推送给设备所有者 | `{device_id, online, logged_in}` |
| `device.session.updated` | `logged_in_intent` flipped (bind / clear-session) | `{device_id, online, logged_in}` |
| `device.access_code.changed` | host reported a new code | `{device_id, changed: true}` (no plaintext) |
| `device.bound` / `device.added` | new device for this user | `{device_id}` (clients fetch detail once if not present) |
| `device.ownership.lost` | another account took over this device | `{device_id}` |
| `device.unbound` | unbound by user or admin | `{device_id}` |
| `device.remark.changed` / `device.display_name.changed` | `PATCH /v1/me/devices/:id` | `{device_id, remark?, device_name?}` |
| `favorite.added` / `favorite.updated` / `favorite.removed` | favorites mutated | `{device_id, ...}` |
| `recording.created` | `POST /v1/me/recordings` | `{recording_id, device_id, session_id, status, format}` |
| `recording.updated` | `PATCH /v1/me/recordings/:id` | `{recording_id, device_id, session_id, status}` |
| `recording.deleted` | `DELETE /v1/me/recordings/:id` | `{recording_id}` |
| `session.revoked` | this user's session was killed | `{}` |
| `device.secret.rotated` | 管理员已轮换密钥，通知设备所有者 | `{device_id}`，主机收到 `401 DEVICE_SECRET_INVALID` 后恢复身份 |

设备在线要求 90 秒内收到有效心跳，且至少一个存活的信令实例持有有效连接租约。服务端每 5 秒分批复查已知在线设备，补偿过期通知丢失。查不到状态或暂时无法确认设备所有者时保留原状态，离线变化由后续扫描复核，上线变化由后续心跳复核。复核期间已恢复的设备不会因旧的过期通知被标记离线。

通过 `/v1/realtime/signal` 建立连接时，服务端无法判断在线状态会返回错误帧 `PRESENCE_UNAVAILABLE`。令牌存储暂不可用时返回 `SERVICE_UNAVAILABLE`。客户端应保留现有凭据，稍后重新请求信令令牌。

Event envelope (always present):

```json
{
  "id":         "evt_01HXY...",
  "type":       "device.session.updated",
  "ts":         "2026-05-12T08:52:39Z",
  "server_rev": 4218,
  "data":       { ... }
}
```

`server_rev` increments per published event and supports the resume protocol
(§7.1).

---

## Appendix: removed pre-refactor routes

For migration awareness only. Do not call these on a v1 server — they 404.

```
/api/v1/user/register                  →  /v1/auth/register
/api/v1/user/login                     →  /v1/auth/sessions
/api/v1/user/login-sms                 →  /v1/auth/sessions:sms
/api/v1/user/logout                    →  DELETE /v1/me/sessions/current
/api/v1/user/reset-password            →  /v1/auth/password-resets[:confirm]
/api/v1/user/me                        →  /v1/me
/api/v1/user/devices                   →  /v1/me/devices
/api/v1/user/devices/unbind            →  DELETE /v1/me/devices/:id
/api/v1/user/devices/auto-bind         →  POST /v1/me/devices
/api/v1/user/devices/record            →  POST /v1/me/connections
/api/v1/user/devices/logs              →  GET /v1/me/connections
/api/v1/user/favorites                 →  /v1/me/favorites
/api/v1/devices/register               →  /v1/devices:provision
/api/v1/devices/:id/status             →  derived from realtime events
/api/v1/auth/verify                    →  /v1/devices/:id/access-code:verify
/api/v1/ice-config                     →  /v1/ice-config
/api/v1/sms/send                       →  /v1/verification-codes
/signal/:device_id                     →  /v1/realtime/signal (first-frame auth)
/host/:device_id                       →  /v1/realtime/signal
/client/:device_id/:access_code        →  /v1/realtime/signal (after :verify)
/api/v1/user/sync?token=               →  /v1/realtime/events (first-frame auth)
```

## Temporary device invitations

The three management routes use the existing user bearer session and
require current ownership of the device. They never change its permanent code.

| Route | Request and result |
| --- | --- |
| `POST /v1/me/devices/:device_id/invitations` | Send `role` (`view`, `file`, or `control`), `expires_in` (300, 1800, 3600, or 86400 seconds) and `max_uses` (1–20). The 201 response contains `id`, `role`, `expires_at` (UTC), `max_uses`, `remaining`, and the one-time display of `code`. |
| `GET /v1/me/devices/:device_id/invitations` | Returns `items` with the same metadata, excluding the code. |
| `DELETE /v1/me/devices/:device_id/invitations/:invitation_id` | Revokes new uses and returns 204. Running sessions stay connected. |

Submit the temporary code (`QDI1-` followed by 26 lowercase hexadecimal
characters) through the usual `POST /v1/devices/:device_id/access-code:verify`
route. Existing verification throttles apply. A valid response also carries
`invite_role`. A host without negotiated support returns 409
`INVITATION_UNSUPPORTED`. Invitation signal tickets authenticate one socket
only. Generate a new `client_id` beginning with `qdi_` and containing only
ASCII letters, digits, underscores, and hyphens for each attempt. This prefix
is reserved. Keep the same ID for that session.

The host declares `invite_support: true` during signal authentication. Only
the host receives a per-connection `invite_context`. On the first Jingle
`session-initiate`, the server rechecks ownership, expiration, revocation and
remaining uses before atomically spending a use and forwarding a host-only
`qd_invite` grant. Grants must match the authenticated host socket and client.
Never log codes, verifiers, signal tickets or invitation contexts. Unbinding
or transferring the device invalidates previously issued codes.

## 设备授权 V2

局域网专用码 QDL1- 及 qdl_ 会话标识只在指定局域网节点使用。信令服务器拒绝用局域网码、信任凭据或邀请作为安全密码。

### 限时可信设备

申请人指定 `trust_days`（0、1、7、30 天），设备本人可按申请时长批准或缩短期限，默认 0 仅限本次。
批准后轮询返回一次性凭据和可选 `trust` 对象（`id`、`secret`、`role`、`expires_at`）。服务端在首次有效的 Jingle `session-initiate` 认领该申请时激活信任，期限从申请创建时算起。

已有信任时，用 `POST /v1/devices/:device_id/access/connect` 提交 `method=trusted`、`trust_id`、`trust_secret`、`role`。
成功响应中的 `trust.secret` 必须替换本机旧值，同一条记录轮换凭据并更新最近使用时间，到期时间不变。远程控制权限可用于观看或文件传输，其他权限仅可用于对应操作。重放旧凭据、角色越界、过期、策略或所属账号变更返回 `TRUST_INVALID`。

需要重新申请信任时，主控可在 `POST /v1/devices/:device_id/access/requests` 的 JSON 请求体中附带同一目标的 `trust_id` 和 `trust_secret`。这两个可选字段只证明主控持有旧凭据，仍需被控端明确审批。服务端只在申请的内部记录中保留经校验的旧记录标识、摘要和到期时间。被控端的待审批列表不包含这些字段。请勿记录请求体或将凭据放入 URL。

- 被控端批准新的信任后，首次认领时会原子激活新记录并移除仍与旧证明匹配的那一条。权限和期限以本次批准为准。
- 仅批准本次、拒绝、取消或未完成认领均保留原信任。证明缺失、无效、已过期、已撤销或已轮换时按独立申请处理。服务端不会按名称、IP 或账号推断设备身份，也不会合并其他同名记录。

设备凭证或所有者账号通过 /v1/devices/:device_id/access/trusted 或 /v1/me/devices/:device_id/access/trusted
获取 items（仅 id、name、role、created_at、last_used_at、expires_at），DELETE 同一路径加 /:trust_id 撤销，既有会话不受影响。

部署时必须通过 HTTPS 和 WSS 提供公网访问。不要将 Go 服务的内部明文端口对公网开放，不依据请求端自行设置的 X-Forwarded-Proto 来判定传输安全性。仅回环地址允许本地明文联调。

同账号连接需要设备本人证明。首次绑定和换绑须在 POST /v1/me/devices 提交 device_id、device_secret、access_v2=true。
原账号可重新登录但无法仅凭设备 ID 创建 V2 证明。被控端也可使用设备凭证 PUT /access/settings 设置 account_id 为当前已登录的绑定账号 ID，0 关闭。
主控以用户 Bearer 向 POST /v1/me/devices/:device_id/access/connect 提交 role，服务端复核用户会话、设备所有者、登录状态、设备证明和策略版本。
新客户端请求设备列表和单台详情加 `?access_v2=1`，事件认证首帧加 `access_v2:true`，设备数据不含 access_code。
普通码验证、已绑定旧客户端的原快照兼容保留。授权拒绝时不得尝试云端旧码。

新版被控端信令 WS 在 auth 首帧同时声明 `invite_support:true` 与 `access_v2:true`。上一版能处理邀请，
但尚未发送设备本人证明。仅当在线被控端未声明 access_v2、有已登录的既有绑定、普通码可用，
并且未建立过新版设备本人证明和安全策略时，服务返回 `legacy_account:true`。旧设备同一所有者
退出再登录可继续使用。首次新绑定、换主、建立新版证明或设置过 V2 策略后永久退出该兼容模式。
退出登录、解绑会即时阻止账号授权。原有普通码和允许来源独立管理，换主时应在被控端主动更换普通码。

主控在请求账号授权之前检查 capabilities。只有明确不存在该路由的旧服务，或同时满足
`legacy_account:true`、`online:true` 与 `access_code_enabled:true` 的设备可读同一用户的旧版设备详情。
返回 401、403、设备不存在、超时或其他错误时不重试旧密码。切换服务、用户、设备或角色后须取消在途请求，
不得将上一服务的令牌和凭据传到新地址。新主控不根据 `host_supported` 或 `legacy_host` 单独推断账号兼容。

部署前运行 `migrations/002_device_access.sql`，新建库使用已合并字段的 `001_init.sql`。
所有接口沿用 /v1 的客户端鉴权。设备管理请求额外携带 `Authorization: Bearer <device_secret>`。

| 接口（前缀 `/v1/devices/:device_id/access`） | 行为 |
|---|---|
| GET /capabilities | 检查 version=2、online、host_supported、legacy_host、legacy_account、password_set、allow_requests、access_code_enabled。仅在支持且在线时发安全密码。 |
| GET 或 PUT /settings | 设备读取或修改策略。password 需 10–72 个 UTF-8 字节并包含字母和数字，空字符串关闭；access_code_enabled 单独控制原访问码，allow_requests 默认关闭。未提交的字段保留。 |
| POST /connect | 提交 method=password、password 与 role（view、file、control），失败沿用原验证码限流。 |

成功返回 session_code、signal_token、invite_role 和 expires_at。session_code 为一次性 SPAKE 密钥，
客户端直接以 qdi_ 前缀随机 ID 建连，无需再次调用验证码接口。票据有效期 60 秒，受控设备重连或策略改变后需重新授权。
保留 V1 普通码验证；仅在明确旧版时提供兼容选项，不在拒绝或超时后自动尝试其他凭据。

### 手动同意

在同一前缀下，主控 POST /requests 提交 name、role、trust_days，返回 id、poll_token、expires_at。
每台设备仅一个待处理请求，同设备有 5 秒冷却期，同一 IP 对同一设备有 15 秒冷却期。
设备凭证 GET /requests 取得待处理 items，POST /requests/:request_id/decision 发送 allow 和 trust_days，成功返回 204。
主控通过 POST /requests/:request_id/poll 携带 poll_token 获取 pending、denied 或 approved，授权只可领取一次。
POST /requests/:request_id/cancel 使用相同凭据取消。请求 60 秒内有效，切换主机连接、修改策略或取消会阻止尚未握手的请求。

```mermaid
sequenceDiagram
    主控->>服务端: 申请指定权限和期限，可附旧信任凭据
    被控->>服务端: 使用设备凭证读取并决定
    主控->>服务端: 轮询并领取单次授权
    主控->>服务端: 首次发送 session-initiate
    服务端->>服务端: 复核审批并认领
    opt 批准了新信任
        服务端->>服务端: 激活新记录，仅替换证明仍有效的旧记录
    end
    服务端->>被控: 转发单次授权
```
