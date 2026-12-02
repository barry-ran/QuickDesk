# Quality diagnostics rendering checks

This suite loads the current production `VideoStatsOverlay.qml` by file URL,
including its real relative component, Theme and diagnostic-helper imports. It
uses Qt Quick Test offscreen with the software renderer. It does not launch
QuickDesk or its native core, use a device, contact a server, or interact with the
user's desktop.

Requirements: Python 3 and a matching Qt 6 runtime with `qmltestrunner`, Qt Quick,
Qt Quick Controls, Layouts and QtTest QML modules. Verified with Qt 6.8.3.
No Python Qt bindings or project build are required.

From any working directory:

```sh
python3 /path/to/QuickDesk/test/quality-diagnostics/run.py
```

The script finds the repository by walking up from its own location and finds
`qmltestrunner` on PATH. Overrides are available:

```sh
python3 test/quality-diagnostics/run.py \
  --source-root /path/to/QuickDesk \
  --qt-root /path/to/Qt/6.8.3/gcc_64 \
  --output-dir /path/to/test-output
```

`--qmltestrunner` or the `QMLTESTRUNNER` environment variable selects a runner
explicitly. `--qt-root` also selects its libraries, plugins and QML modules;
any additional platform dependency directories can remain in `LD_LIBRARY_PATH`.
A PATH-selected runner must have a matching runtime configured by its installer.

Without `--output-dir`, artifacts remain in a newly created OS temporary
directory, whose path is printed. The runner isolates HOME and XDG paths there.
The directory contains text/JUnit results, stdout/stderr, generated test QML,
seven PNG screenshots, and `result.json` with runtime version and production
source hashes. A nonzero exit reports a test failure, warning, missing image or
source change during the run.

The ten Qt Quick checks cover waiting/measured/stale presentation at maximum
320×600 and 280×320, the largest measured stage, unavailable/partial data,
disabled repair actions for a null manager, actual wheel scrolling and reaching
the lower sections. Screenshots use `Item.grabToImage`. An initial frame wait
and asynchronous capture completion are explicit; no network timing is involved.

Only the imported QuickDesk `RtcStatus` enum is stubbed. All statistics and
addresses are synthetic. The manager is null, so repair controls are hidden;
these checks do not verify native restart delivery, GPU rendering, live network
statistics or connected-manager controls. The waiting panel may use its natural
height below the maximum. Inspect captured images for visual quality when
changing the overlay or its components.
