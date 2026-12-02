# Session lifecycle checks

Install these files under `test/session-lifecycle/` in the QuickDesk checkout.
Run `python3 test/session-lifecycle/verify-recycle.py` from any directory. The
script finds the repository by walking up from its own location. When staged
outside a checkout, use `--source-root /path/to/QuickDesk`.

Requirements: Python 3, g++ with C++17, AddressSanitizer and UBSan support.
Compilation and execution use a temporary directory that is removed afterward.
No Qt SDK, product launch, network connection, credentials or checked-in binary
is needed. A failure propagates a nonzero exit code.

The script extracts current production C++ lifecycle bodies and state from the
checkout, combines them with deterministic Qt/process/IPC adapters, and runs 23
behavior checks. This catches lifecycle transitions and callback generation
regressions. It does not replace a real Qt build or real native IPC/signal tests.

`recycle-contract.cpp` is a standalone generated reference of the harness at
integration time. It has no external source-file dependencies. The Python script
is authoritative for rerunning against changed production code. Regenerate the
reference with `--keep-generated test/session-lifecycle/recycle-contract.cpp`.
