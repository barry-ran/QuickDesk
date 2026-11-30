# Desktop remote workspace smoke checks

Use PySide6 6.8.x with no production credentials or remote device:

```sh
for test in test/workspace/*_smoke.py; do
    QT_QUICK_CONTROLS_STYLE=Basic QT_QPA_PLATFORM=offscreen python "$test" || exit 1
done
```

These tests load the real QuickDesk QML with fake native sessions. They cover
detaching, docking, saved window size, display offset, a stable input handoff,
and the close/transfer guard; the fixed wall slots, frame cadence and offline
states; and routing clicks, closing the wall, and retaining a file transfer
while the last display of a session closes. The main-window test may log
warnings for unrelated app services/resources not present in its test host.

Native Windows/macOS Debug follow-up (use authorized test machines):

1. Open two test devices, start a disposable transfer to A, and move A to a
   separate window. Confirm no fresh authentication, the chosen remote monitor
   and scaling remain intact, input works and the transfer continues.
2. Leave A on a second local monitor. Add up to four current sessions on the
   wall. On A's wall tile try keyboard, mouse wheel and file drop. None may
   control A or start a transfer. Use **Open Control** to focus A's one window.
3. Close the wall and confirm A remains usable with its active transfer. Move
   A back to tabs, and confirm the other tab is intact.
4. Reopen the wall; confirm the saved slots. Close A's control view, confirm A
   continues as a silent preview, then close the wall. Only an unused session
   can disconnect, and an in-flight transfer completes before it does.
5. Unplug the monitor used by a detached window, reopen that window, and check
   that it appears within the remaining desktop. This tests native window
   placement rather than just Qt's offscreen size restoration.
