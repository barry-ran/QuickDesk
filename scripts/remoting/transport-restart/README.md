# Native transport restart bridge

This folder contains an additive patch for the Linux `quickdesk_client` native messaging bridge. It forwards the existing ICE and SDP restart requests to a connected host and reports whether the local client accepted the request.

The patch does not change the QuickDesk MIT baseline at `v4.3.1.1`. It does not change fps, bitrate, boost, codec, or other user-facing defaults. It does not build Chromium or contain a Chromium source tree.

## Source pins

The patch applies on top of the Linux QuickDesk remoting patch stored in commit `137765b3a4f5f1a8e0d0440a8700c5f41dd9f44b` at `scripts/linux/patches/quickdesk-remoting-linux.patch`. Its SHA-256 is `007dad9bbc6d49d923fab8a8710882af9a8cee575432ddf04c38e1fe69c37064`.

That patch uses these source pins:

- `barry-ran/quickdesk-remoting` base: `0a502e844e10081c11c0a81eb40171466de252e4`.
- Chromium version recorded at that base: `140.0.7339.249`.
- The full source fork itself is pinned by the commit above. The recreated cloud checkout and its clean tracked state were verified at that commit.
- The fork's `DEPS` pins depot_tools at `7d1e2bdb9168718566caba63a170a67cdab2356b`. Source verification does not establish a successful dependency sync or build.

`transport-restart.patch` changes four client files. It does not change host code, authentication, signaling-token behavior, session defaults, or the signaling server.

## Response meaning

`helloResponse` advertises that this local bridge understands both restart request types. Those flags describe the bridge only. They do not confirm that a remote host supports a restart.

`transportRestartResponse` echoes `connectionId` and `requestId`. An accepted response means the local client sent an existing `PeerConnectionParameters` request over a ready control channel. The protocol has no host acknowledgement. `hostAcknowledged` therefore remains `false`, and `accepted: true` does not mean that ICE recovered, SDP renegotiated, or video resumed.

The request requires a connected session, a ready control channel, a host stub, and connected signaling. Missing identifiers, a missing session, or a session that is not ready produce a rejection. A failed control or signaling channel cannot be repaired by this request alone.

The host must be able to process the requested restart in its current WebRTC state. In particular, its transport handler accepts transport-info only in the expected signaling state. An SDP request sent while an ICE restart is still in progress may be ignored. Treat both request types as attempts that need independent runtime verification.

The signaling service currently validates client-role signal tokens without consuming them. Do not treat a client token as one-shot or rely on replay protection. This patch does not issue, rotate, revoke, or validate tokens. The Qt caller remains responsible for its current approval checks.

## Files

- `transport-restart.patch` adds the native bridge messages and readiness checks.
- `restart-bridge-smoke.py` checks the built bridge with no session and no supplied credentials.
- `verify-patch.py` checks patch application against a complete source tree or a small fixture.
- [`BUILD.md`](BUILD.md) describes the cloud-only build steps.
- [`VERIFY.md`](VERIFY.md) lists what the smoke check proves and what a connected test must still prove.

The source snapshots used during patch review were incomplete analysis fixtures. They are not source files and must not be copied into a Chromium tree. The patch was checked against the four stored original files, then applied in a temporary copy. Its resulting files matched the stored candidate files byte for byte. Use the complete existing cloud source tree for any build.
