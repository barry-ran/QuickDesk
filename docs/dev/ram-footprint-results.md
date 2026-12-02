# RAM footprint results

The RAM-only changes reduced memory retained after disconnect in the December 1, 2026 Linux measurements. Across five alternating runs per variant, median proportional set size, or PSS, at disconnect plus 10 seconds fell from 261.1 MiB to 222.5 MiB. The difference is 38.7 MiB. The active-session results do not establish a meaningful memory reduction.

This report separates the repeated RAM-only comparison from later integration checks. The later checks include client-process recycling and other changes. They are single runs, not a repeated comparison of the final integrated product.

## Repeated RAM-only comparison

The comparison used two Release builds from frozen source trees. Both used Qt 6.8.3, the same prebuilt native core, and identical Linux portability and single-instance overlays. The source audit covered 659 files per tree, excluding generated translation files. It found 11 changed files, all in the RAM work. The files that define the existing user-visible defaults were identical.

The after variant added the allocator limit, allocator trimming, and session, frame, cursor, and remote-window cleanup. It did not include the later native-client recycling, diagnostics panel, or transport restart work. These measurements cannot assign the reduction to an individual change.

The runner checked the resolved Qt executable path and SHA-256 at every sample. The fingerprints were:

| Variant | Qt executable SHA-256 |
|---|---|
| RAM-only before | `d61f293b254b3fbb95f94574688be018e3fc61e2102651aa9760cceb928a8dcb` |
| RAM-only after | `142277bd53fe3a0878148c1dafea1a77d6d40e00655ee1f98814a8bb0beb0c6d` |

The ten runs occurred in the order before 1, after 1, before 2, after 2, through before 5, after 5. Each run started a fresh measured instance and recorded five stages. The runner required zero outgoing sessions at idle. For each added session, it required connected RTC and a nonempty 1920×1080 screenshot response, then waited five seconds before measuring. After all three sessions disconnected, it required a zero connection count and waited ten seconds.

The totals include the Qt, host, client, MCP, and skill processes matched by the measured instance's exact `HOME`. They exclude peer instances with other homes. PSS values use MiB, with 1 MiB equal to 1,024 KiB. The ranges below are the minimum and maximum of five samples per variant at each stage.

The difference column uses unrounded medians, so subtracting the displayed rounded values can differ by 0.1 MiB.

| Stage | Before median, MiB | Before range, MiB | After median, MiB | After range, MiB | After minus before median, MiB |
|---|---:|---:|---:|---:|---:|
| Idle | 212.3 | 207.3 to 212.9 | 204.8 | 203.1 to 209.7 | -7.4 |
| One session | 272.6 | 269.1 to 273.1 | 269.9 | 268.7 to 271.6 | -2.7 |
| Two sessions | 298.5 | 288.0 to 300.0 | 297.6 | 289.2 to 298.1 | -0.9 |
| Three sessions | 325.5 | 322.4 to 327.9 | 321.8 | 312.6 to 324.2 | -3.7 |
| All sessions disconnected, plus 10 seconds | 261.1 | 258.0 to 262.1 | 222.5 | 221.6 to 224.4 | -38.7 |

For each run, subtracting its own idle PSS from its post-disconnect PSS gives a median retained increase of 49.3 MiB before and 18.4 MiB after. The respective ranges are 47.6 to 53.9 MiB and 12.8 to 18.6 MiB. The after variant still retained memory above fresh idle.

All 50 samples recorded zero total `SwapPss` within the measured process scope. The differences during active sessions are small relative to run variation. This comparison supports lower retention after disconnect under this workload, not a general active-session memory savings claim.

## Exclusions and evidence limits

The initial `current-before-1` and `current-after-1` runs are invalid for this comparison. Their `AppRun` symlink resolved to the original packaged executable instead of the rebuilt variant. The private `INVALID-EXECUTABLE.txt` records identify the problem. Neither run contributes to the table.

The accepted evidence is the ten `current-before-verified-1` through `current-before-verified-5` and `current-after-verified-1` through `current-after-verified-5` directories. Their 50 measurement records reproduce the audit's medians and ranges. The audit checks stage completeness, executable fingerprints, role PSS sums, session counts, recorded resolution, RTC state, and settling intervals.

The active-session snapshots record connected RTC, but their `signalingState` field reads `disconnected`. The audit reports these as warnings. The runner separately required host signaling registration before it opened sessions. These records establish the measured RTC workload, not signaling recovery. Screenshot bytes were checked during execution but were not retained, so the saved evidence cannot establish image content or visual quality.

PSS is not total machine RAM. The helper excludes unrelated processes, kernel memory, and memory outside the named roles. Shared-page attribution can change when other processes change. The records do not provide a statistical confidence interval, a long-duration leak test, or an archived machine-load trace. The comparison also does not prove which allocator or cache accounts for the retained memory.

The private owning evidence is `/tmp/qd-bench/ram-matrix-audit.json`, `/tmp/qd-bench/ram-matrix-audit.md`, and `/tmp/qd-bench/summarize-verified-ram.py`, together with the accepted measurement directories. Source and binary correspondence is recorded in `/tmp/qd-build-investigation/ram-source-audit.json`. These paths describe the original workspace evidence. They are not required repository files, and raw connection snapshots and launch logs can contain credentials.

## Separate earlier single-session check

An earlier integrated run checked one outgoing 1920×1080 session, client-process replacement after disconnect, and reconnect. Its checks recorded unchanged host identity and access code, connected host signaling, and zero scoped `SwapPss`. The recorded PSS was 149.73 MiB at idle, 219.28 MiB connected, 161.46 MiB after recycling, and 162.70 MiB at final idle.

This single run, stored in `/tmp/qd-bench/live-final/result.json`, is separate from both the repeated comparison and the final integration check below. Its values are not a before-and-after result for the RAM-only variants.

## Final integrated lifecycle check

The later `/tmp/qd-bench/live-integrated-multi/result.json` records one successful run of the final integrated Qt binary. The runner asserts the exact Qt SHA-256 `2d7697b49d595779d96ae8dd76eb0f8547644faf62f8a914fe918897f2329345`. Its recorded scope is four isolated homes, localhost signaling, the existing native core, and H264 at 1920×1080.

The run established three outgoing sessions while another instance maintained an inbound session to the measured host. It checked connected RTC and frame responses. Closing the first two outgoing sessions did not replace the client process. Closing the last outgoing session released the remote slot and replaced the client process. The inbound RTC session and frame survived. Host identity, access code, and connected signaling remained unchanged, and a later outgoing reconnect produced a frame.

The run also checked two manual-confirmation paths. A pending request stayed unapproved and returned `session-window-closed` when its session closed. After recycling, another manual request timed out without approval. These checks do not establish every trust or admission path.

| Final integration stage | PSS, MiB |
|---|---:|
| Idle | 152.52 |
| Inbound session only | 258.62 |
| Inbound session and one outgoing session | 313.62 |
| Inbound session and two outgoing sessions | 354.61 |
| Inbound session and three outgoing sessions | 375.78 |
| All outgoing sessions disconnected, inbound retained, plus 10 seconds | 259.99 |
| All sessions disconnected, plus 10 seconds | 163.59 |

All seven stages recorded zero scoped `SwapPss`. This is one lifecycle integration check with an inbound workload and different test conditions. It is not a matched memory comparison with the earlier table, and it is not a full repeated matrix of the final integrated build.

## Separate admission check and token limitation

The isolated authentication check in `/tmp/qd-bench/live-admission/result.json` passed without creating a remote session. Wrong and stale access codes returned HTTP 403 without a token. Missing, invalid, and wrong-device WebSocket tokens were denied. A token issued for the current code authenticated, and host registration remained intact. These were HTTP verification and WebSocket client-authentication probes, not Jingle or remote-control session tests.

The same live check confirmed a pre-existing limitation. A previously issued client signaling token still authenticated after the host access code rotated. The server's `ValidateAndExtendSignalToken` reads the token without consuming it and extends its lifetime to ten minutes. The access-code update does not revoke those tokens. Client signaling tokens are therefore reusable during their validity window, and code rotation does not immediately revoke an issued token.

The owning source is [token_service.go](../../SignalingServer/internal/service/token_service.go), [realtime_handler.go](../../SignalingServer/internal/handler/realtime_handler.go), and [host_handler.go](../../SignalingServer/internal/handler/host_handler.go). No server change accompanies these measurements. The results do not establish one-shot client tokens or immediate revocation on code rotation.

## Build evidence and remaining scope

The RAM-only binaries came from Qt-only builds that reused the prebuilt native core. Their source manifests had no post-build mismatches. The final integrated Qt build also completed with exit code 0 at one compiler job. Its audit checked 672 staged files and found no source drift. It recorded zero compiler warnings, three nonfatal CMake warning blocks, and no build errors. No local Chromium build was used.

The final integrated transport contract suite passed 17 cases, including setup and cleanup, against the current Qt sources. That suite uses local fake native-messaging responses. Neither the RAM comparison nor those contract tests demonstrate `requestIceRestart` or `requestSdpRestart` repairing a live session through a compatible native core.

The current diagnostics overlay also passed ten cases on Qt 6.8.3 with no QML warnings. The runner loaded the production QML file and its real theme and diagnostics helper directly, with the disk cache disabled. It checked waiting, measured, and stale states at 320×600 and 280×320, unavailable and partial timing data, actual wheel scrolling, and access to the bottom of the panel. Seven rendered images were saved and reviewed. Only the `RtcStatus` enum was supplied by a test module. The null manager leaves repair controls disabled, so this check does not verify a native repair request. The [runnable rendering suite](../../test/quality-diagnostics/README.md) reproduces these checks. Its Qt 6.8.3 evidence is `/tmp/qd-qt68-diagnostics-durable/result.json`.

The [native restart bridge package](../../scripts/remoting/transport-restart/README.md) preserves the additive patch, source pins, patch verifier, smoke checker, and cloud build instructions. The corrected patch passed forward and reverse checks against the pinned cloud source and the client linked successfully on `brother_windows`. The rebuilt client passed the bridge smoke check. Connected native probes through the production Qt managers verified ICE restart and fresh-session SDP restart separately, including host offers, client answers, expected credential/revision changes, connected RTC, and continuing 1920×1080 frames. Full details and the shutdown caveat are in the [native restart verification notes](../../scripts/remoting/transport-restart/VERIFY.md#connected-native-bridge-evidence).

## Live browser restart checks

Two later checks used the production browser `Session` and `DataChannelHandler` modules against an isolated host with the existing prebuilt native core. An ephemeral localhost server supplied the real modules and their installed Noble dependencies. Playwright launched the installed Chrome in a fresh profile. No application session, authentication, control channel, SDP exchange, or video track was mocked. These browser requests go directly over the WebRTC control channel and do not use the missing Qt native JSON bridge.

Both checks first required authenticated RTC, an open control channel, and decoded 1920×1080 video. The observations were:

| Request and starting state | Host negotiation | Media observation | Result |
|---|---|---|---|
| ICE request on a healthy connection | Host offer count rose from two to three. ICE credentials and SDP revision changed, and answer processing completed. | Decoded frames rose from four to eleven with connected RTC and stable signaling. | Verified manual ICE restart. |
| SDP request on a separate fresh healthy connection | Host offer count rose from two to three. SDP revision changed, ICE credentials stayed the same, and answer processing completed. | Decoded frames rose from two to six with connected RTC and stable signaling. | Verified manual SDP restart. |
| SDP request after the first check's ICE restart | The local send succeeded, but no additional host offer arrived within twenty seconds. | Decoded frames continued to increase, reaching twenty-four. | No SDP renegotiation observed for this sequence. |

The first runner exited nonzero because the expected second negotiation did not arrive. Its result is `/tmp/qd-browser-restart-live/result.json`. The separate SDP-first runner passed and released its host slot. Its result is `/tmp/qd-browser-restart-live/sdp-fresh/result.json`. Both runs closed their browsers and localhost servers and stopped only their isolated peer processes. Private logs and credentials are not repository artifacts.

These are healthy, single-session request checks. They do not prove repair after a network outage, automatic recovery, input continuity, or restart isolation across several simultaneous sessions. In particular, the browser's bounded ICE-then-SDP escalation remains an attempted recovery path, not a verified guarantee. The native bridge's separate connected ICE and SDP checks do not establish that escalation sequence or recovery after signaling loss.

The [benchmark README](../../scripts/bench/README.md) defines the measurement scope and requirements for another comparison.
