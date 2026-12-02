# Verify transport restart behavior

The local bridge smoke test does not open a remote session. A passing result proves that the built native client advertises the bridge, correlates replies, rejects invalid or unknown sessions, acknowledges `disconnectAll`, and exits cleanly when stdin closes. It does not prove that a connected restart reaches the host or restores video.

Run the smoke test after each cloud build:

```sh
python3 restart-bridge-smoke.py --client /path/to/out/qd/quickdesk_client
```

Expected output has `status` set to `bridge_smoke_passed`, `connected_restart` set to `not_exercised`, and `host_acknowledgement` set to `not_available`. Exit code `2` with `status` set to `unavailable` means that the executable does not advertise the bridge. A nonzero exit code otherwise indicates a failed check. The script prints the error type, not native stderr.

## Check a connected session

Run this only in an authorized test environment with disposable test sessions. Keep the host and client on matching builds. Preserve the current approval checks and do not print access codes, signal tokens, ICE credentials, or secret-bearing logs.

1. Confirm that a session connects and renders frames before testing a restart.
2. Send one ICE request with a unique request ID. Match the response to its connection and request IDs.
3. Treat `accepted: true` as local dispatch only. Confirm host-side renegotiation, continued input, continuing frames, and the selected route independently.
4. Repeat with a separate SDP request after the first repair attempt has settled. An SDP request during ICE restart may be ignored by the host's current transport state.
5. Keep two or more sessions active. Confirm that a restart request affects only its target session and that other sessions continue to render and accept input.
6. Test requests before control readiness and after terminal disconnect. Both must reject instead of reporting an accepted restart.
7. Test an unavailable or disconnected signaling path. The request must not imply that it can repair the signaling connection.

The host transport source handles restart requests only for its server role and expected signaling state. The native response has no host ACK. Record observed negotiation and media behavior as separate evidence from the local response.

## Existing browser evidence

The [RAM and integration report](../../../docs/dev/ram-footprint-results.md#live-browser-restart-checks) records live browser checks against the existing host. A separate ICE request and a fresh-session SDP request each produced a real host offer, completed negotiation, and further decoded frames. The browser control channel bypasses this native JSON bridge, so those results do not verify this patch.

A sequential SDP request after ICE produced no new host offer within twenty seconds while video continued. Keep that sequence as an outstanding host-state check. Do not use the successful fresh-session SDP result to claim that ICE-then-SDP escalation repairs a failed transport.

## Connected native bridge evidence

The native bridge was built on the authorized `brother_windows` cloud VM from
the pinned QuickDesk remoting source and Chromium 140.0.7339.249. The corrected
patch removes the video-packet activity readiness gate. The remaining request
guard requires a connected session, host control stub, and connected signaling
strategy. The cloud build completed successfully and linked the rebuilt client;
the rebuilt executable passed `restart-bridge-smoke.py`.

The production Qt `ClientManager`, `ProcessManager`, and `NativeMessaging` were
then exercised with the rebuilt client and an isolated loopback signaling
proxy/host. ICE and SDP were tested in separate fresh sessions. In each run the
bridge returned a correlated `accepted: true`, `transportReady: true`,
`sent: true` response with `hostAcknowledged: false`. The proxy observed a new
host offer and client answer, RTC returned to connected, and decoded 1920×1080
frames continued:

| Request | Host offer | ICE credentials | SDP revision | Decoded frames |
|---|---|---|---|---|
| ICE restart | Observed, answer completed | Changed | Changed | 3 to 5 |
| SDP restart on a fresh session | Observed, answer completed | Unchanged | Changed | 3 to 5 |

Both runs acknowledged `disconnectAll`. The probe then closed the native
process through the existing `ProcessManager` shutdown path; its three-second
grace period expired and the process was terminated with exit code 15. This
cleanup fallback does not negate the observed host negotiation and media
recovery, but the probe's strict clean-exit assertion therefore reports a
cleanup failure. The result files are private test artifacts under
`/tmp/qd-native-restart-live/runs/native-ice-fixed/` and
`/tmp/qd-native-restart-live/runs/native-sdp-fresh/`; they include identifiers
and should not be published.

These checks establish manual restart behavior on a healthy session, not repair
after a signaling outage, input continuity, or restart isolation across
multiple simultaneous sessions. They also do not change the documented host
limitation for sequential ICE-then-SDP requests; an SDP request during an ICE
restart should not be treated as a reliable escalation path.
