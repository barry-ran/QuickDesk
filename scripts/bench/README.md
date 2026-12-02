# Repeat the Linux RAM measurements

Use `pss-inst.sh` to sample the QuickDesk processes assigned to one isolated `HOME`. The script reads process memory. It does not start an app, create a session, wait for a frame, or validate the executable build.

The [RAM footprint results](../../docs/dev/ram-footprint-results.md) record the December 1, 2026 measurements and their limits. Use the protocol below for a new comparison. A single sample or a later integration run does not reproduce the repeated RAM-only comparison.

## Prepare matched builds

1. Freeze a before source tree and an after source tree. Keep all unrelated source, portability patches, dependencies, and runtime files identical. Record the source manifests and intended differences.
2. Build both Qt products in Release mode with the same Qt version, compiler, and flags. The historical comparison used Qt 6.8.3 and one compiler job. For an already configured build, use `cmake --build "$build_dir" --parallel 1`.
3. Reuse the same approved prebuilt `quickdesk_host`, `quickdesk_client`, and companion runtime files on both sides. Keep the MIT baseline pinned at `v4.3.1.1`. Do not compile Chromium locally.
4. Record each Qt executable's SHA-256 and the prebuilt core hashes. Preserve fps, bitrate, boost, and other user-visible defaults. Record any explicit test configuration, including codec, screen resolution, display setup, and scene content.
5. Confirm that the launcher resolves to the intended Qt executable. An `AppRun` symlink is not proof of the target binary. The first attempted pair in the original comparison ran the packaged executable and had to be excluded.

The historical Linux builds used identical portability changes in private staged source trees. Those staging helpers and their SDK paths are not repository build entry points. Document the equivalent build setup when repeating the work elsewhere.

## Isolate the measured instance

1. Create a dedicated absolute home directory for the measured instance. Create different homes for the three peer instances. Normalize the paths before launching the processes.
2. Give each instance private application ports, configuration, and runtime directories. Confirm that the measured host and the peers register with the intended test signaling service.
3. Launch every process that belongs in the measured total with the measured instance's exact `HOME`. Do not share that home with another test instance.
4. Keep the workload, desktop scene, peer processes, and runtime environment consistent across variants. Record machine load and unrelated activity. Alternate the variants to reduce time-related bias.
5. Create a private result directory. Keep raw logs, screenshots, connection snapshots, and credentials out of version control and terminal output.

For memory-only output, run the helper from the repository root. Replace the paths with the actual isolated home and private result directory:

```sh
benchmark_home=/absolute/path/to/isolated-home
result_dir=/absolute/path/to/private-results
mkdir -p "$result_dir"
chmod 700 "$result_dir"
umask 077
scripts/bench/pss-inst.sh "$benchmark_home" > "$result_dir/idle-memory.json"
```

The JSON contains timestamps, the home path, process IDs, role counts, PSS, RSS, and `SwapPss` in KiB. Divide PSS by 1,024 to report MiB. Check the role counts before accepting the sample.

## Run five alternating pairs

Use an automation client for the local QuickDesk WebSocket API. The repository helper does not include a session-driving runner. The original private runner used `getStatus`, `getHostInfo`, `connectToHost`, `getConnectionInfo`, `screenshot`, `listConnections`, and `disconnectFromHost`.

1. Run before 1, after 1, before 2, after 2, through before 5, after 5. Restart the measured instance between runs. Refuse an existing result directory rather than overwriting a prior run.
2. Wait for the measured host to report connected host signaling. Wait three seconds, then wait for all three peers to report connected host signaling. Require zero outgoing sessions and record the `idle` stage.
3. Connect the first peer with `showWindow: true`. Wait for connected RTC. Require a nonempty screenshot response with width 1,920 and height 1,080. Wait five seconds, then record `sessions-1`.
4. Add the second peer with the same connection and frame checks. Keep the first session connected. Wait five seconds, then record `sessions-2`.
5. Add the third peer with the same checks. Keep the earlier sessions connected. Wait five seconds, then record `sessions-3`.
6. Disconnect all three outgoing sessions. Wait until the outgoing connection count is zero. Wait ten seconds, then record `disconnected-10s`.

At every stage, save the memory JSON and a private connection-state snapshot. Require the expected session count of 0, 1, 2, 3, and 0 in order. Check RTC state and resolution for every active session. Retain screenshot evidence if a later reviewer must assess image content, since a successful screenshot response alone does not preserve that evidence.

At every memory sample, resolve `/proc/<qt-pid>/exe` for the measured Qt process and hash that file. Reject a sample if the resolved path or hash differs from the expected variant. Save the fingerprint with the stage and memory record. Do not infer the build from the launcher path or command line.

Reject an incomplete run, a frame timeout, a process crash, an unexpected role count, or an executable mismatch. Record the exclusion and its reason. Check private launch logs for loader errors, fatal errors, QML exceptions, and binding loops without publishing raw lines. Treat signaling-state warnings separately from connected RTC. Do not turn a memory workload check into a signaling-recovery claim.

## Summarize the accepted samples

1. Require five accepted samples per variant at each of the five stages. Verify that timestamps follow the stage order and meet the settling intervals.
2. Check that each total PSS equals the sum of its role PSS values. Check `SwapPss` for every sample. Investigate process-count changes and missing roles.
3. Report each variant's median, minimum, and maximum PSS for each stage. Compute the difference as the after median minus the before median. Do not substitute a median of paired differences without labeling it.
4. For retained memory, subtract each run's own idle PSS from its post-disconnect PSS. Summarize those five increases per variant separately.
5. State the exclusions, warnings, build fingerprints, workload, and evidence gaps next to the results. If the active-session gap is small relative to run variation, report no meaningful active-session improvement.
6. Keep later integration checks separate. Test client recycling, partial disconnects, inbound-session continuity, reconnect, and trust behavior as lifecycle checks. Repeat the full matched protocol before attributing a final integrated product's memory difference to the RAM changes.

If admission behavior is part of a lifecycle check, distinguish code verification from reuse of an issued signaling token. The current server rejects a wrong or stale code at verification, but it can accept a previously issued client token after code rotation. Client authentication extends the reusable token's lifetime to ten minutes. Do not describe those tokens as one-shot or assume immediate revocation when the code changes. Record authentication-only probes separately from tests that create a remote session.

## Account for the helper's limits

`pss-inst.sh` scans Linux `/proc` and matches an exact `HOME` environment entry after normalizing the supplied path. It then recognizes the following roles:

| Role | Matching executable or process name |
|---|---|
| `qt` | Executable basename `QuickDesk` or `AppRun`, or process name `AppRun` |
| `host` | Executable basename `quickdesk_host` |
| `client` | Executable basename `quickdesk_client` |
| `mcp` | Executable basename `quickdesk-mcp` |
| `skill` | Executable basename `quickdesk-skill-host`, or an executable path containing `/skills/` |

The helper reads `Pss`, `Rss`, and `SwapPss` from each matched process's `smaps_rollup`. It sums all matches, not a process tree. A second QuickDesk instance with the same home enters the total. A child with another home, an unrecognized executable name, or an unreadable environment can be omitted. The helper fails if no role matches, but it does not require a complete expected role set.

Processes can exit during the scan, so a sample is not atomic. The helper skips processes that disappear. It skips environments it cannot read and fails if it cannot read memory for a process it has already matched. Confirm permissions, process counts, and expected roles in the runner.

PSS apportions shared pages across processes. RSS totals can count the same shared pages more than once. Neither total measures all machine RAM, kernel allocations, external services, or every GPU allocation. A zero `SwapPss` total applies to the matched processes only. The helper does not identify an allocator, prove a leak, measure latency, or validate native ICE or SDP restart success.
