# Desktop remote workspace smoke checks

The tests use synthetic sessions. Run every smoke script to include the role gate, monitor handoff, acknowledged resume, file-only ownership, temporary invitations, media settings and connection diagnostics. The dialog test samples rendered pixels to detect invisible controls under software rendering. These tests do not contact a remote device.

Use PySide6 6.8.x with no production credentials or remote device:

```sh
for test in test/workspace/*_smoke.py; do
    QT_QUICK_CONTROLS_STYLE=Basic QT_QPA_PLATFORM=offscreen python "$test" || exit 1
done
```

These are interaction acceptance checks with production QML and synthetic
sessions. They do not require a server, physical device or GitHub Actions.
The smoke also compiles the project's English and Simplified Chinese
catalogs with the PySide6 Qt Linguist tool. It exercises themed modal
buttons in light and dark, scrollable 100-target reviews at the wall's
minimum size, and an idle scrollbar for an overflowing My Devices list.
They cover search and multiselect, placement and swapping, explicit batch
connect, partial failure and retry, workspace isolation, read-only zoom,
visible-tile frame sampling, and the explicit route to a single control view.
They also exercise the session tools menu, restoring original tab order and
clamping a saved off-screen window, input-owner handoff, and retaining a
transfer when closing the wall. The main-window test can log warnings for
unrelated app services/resources missing from its test host.

Fresh groups use automatic layout. The fixed presets range from 1 × 1
to 4 × 4, with custom grids up to 6 × 6. Free zoom virtualizes scrolled
rows. Group layouts retain slot indices even when unused cells are hidden.
The layout smoke covers aspect ratios, footer sizing, zoom continuity, marquee
selection, monitor mode, focus thumbnails, pinning and layout restoration.

Paging keeps the connection, attempts and transfers alive. Hidden views release local subscriptions and request a video pause on
wall-owned sessions. A legacy local helper falls back to 1 fps. Shared control
windows retain independent input and display ownership. The stream smoke uses synthetic
traffic and checks stale-frame labels and soft budget feedback. It does not
establish a live-stream capacity limit. The routing smoke also verifies that
switching the source pauses group input, replacing a session invalidates its
review, and F12 releases the group.

Batch connection uses the same access-code verification as Remote Control.
When a code is missing or invalid, enter it from the affected wall card; it is
not stored in the layout. Verifying and connecting attempts can be canceled
individually. Saved wall groups keep their slot positions within the current
account and server. Switching groups does not auto-connect. Connect Group
targets that group's devices on all pages, and leaves ongoing control and
transfers alone. The group summary separates connected, known-offline, failed,
connecting and access-code states. Retry Failed does not retry an offline or
code-required card. Stop Group Previews preserves the layout and skips active
controls, transfers and sessions not owned by the wall.
Wall file transfers use the existing per-connection upload queue. Check
devices, choose local files, and confirm the target list. Disconnected and
unsupported devices are shown as skipped, and a changed session cannot receive
a transfer confirmed for the previous connection. The current batch stays
visible across wall reopen within the same workspace. Retry is per device and
resends only definite failures, not completed or unconfirmed deliveries.
The offscreen smoke supplies the native file picker's result with synthetic
URLs and exercises the real wall buttons, not a real remote transfer.
For multi-monitor hosts, select the display on the card. A dedicated preview
can subscribe to one stream. On a shared control, a secondary local renderer
can show a different display independently. Stale display lists and mismatched
group input targets must be rejected. Neither path changes the desktop size.
After moving a device to a separate window, its next manual control open
restores that window and placement. Moving it back to tabs clears the
preference. The setting is local to the account, server and device; it neither
opens windows automatically nor changes API-driven window defaults. A uniquely
named local monitor is matched first and the window is clamped on a remaining
screen if its previous display is unavailable.
There is no separate transport event for remote-side confirmation in this
interface; the UI does not infer one from a prolonged connection attempt.

Optional native follow-up for platform behavior and performance claims
(use authorized Windows/macOS Debug test machines):

1. Open two test devices, start a disposable transfer to A, and move A to a
   separate window. Confirm no fresh authentication, the chosen remote monitor
   and scaling remain intact, input works and the transfer continues.
2. Leave A on a second local monitor. Add enough devices to fill a second page;
   verify that unopened devices do not connect until explicitly requested. On A's wall tile try keyboard, mouse wheel and file drop. None may
   control A or start a transfer. Use **Open Control** to focus A's one window.
3. Close the wall and confirm A remains usable with its active transfer. Move
   A back to tabs, and confirm the other tab is intact.
4. Reopen the wall; confirm the saved slots. Close A's control view, confirm A
   continues as a silent preview, then close the wall. Only an unused session
   can disconnect, and an in-flight transfer completes before it does.
5. Unplug the monitor used by a detached window, reopen that window, and check
   that it appears within the remaining desktop. This tests native window
   placement rather than just Qt's offscreen size restoration.


Before making performance claims about larger pages, record a four-device
baseline and repeat with six and nine devices, wall closed/open/closed. Measure receiver CPU and
working set, network receive rate, time to first wall frame, and foreground
control latency (median and p95), including a direct and a relayed run. Run
long enough to spot sustained growth, and record resolution and motion of
each device. The 200 ms preview interval caps local frame sampling, not the
sender bitrate or decoding load; a mock cannot validate those measurements.
