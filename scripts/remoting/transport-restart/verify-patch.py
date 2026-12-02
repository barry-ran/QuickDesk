#!/usr/bin/env python3
"""Check the transport restart patch against a source tree or fixture."""

from __future__ import annotations

import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path


EXPECTED_FILES = {
    "remoting/quickdesk/client/cli/quickdesk_native_messaging_client.cc",
    "remoting/quickdesk/client/cli/quickdesk_native_messaging_client.h",
    "remoting/quickdesk/client/common/quickdesk_client.cc",
    "remoting/quickdesk/client/common/quickdesk_client.h",
}
GAP_MARKER = "[source line "


def run(command: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=cwd, text=True, capture_output=True)


def patch_files(patch: Path) -> set[str]:
    paths: set[str] = set()
    for line in patch.read_text(encoding="utf-8").splitlines():
        if line.startswith("+++ b/"):
            paths.add(line[6:])
    return paths


def check_git_tree(root: Path, patch: Path, reverse: bool) -> tuple[bool, str]:
    command = ["git", "apply", "--check", "--whitespace=error-all"]
    if reverse:
        command.append("--reverse")
    command.append(str(patch))
    result = run(command, root)
    if result.returncode:
        detail = result.stderr.strip().splitlines()
        return False, detail[-1] if detail else "git apply failed"
    return True, "git apply check passed"


def check_fixture(root: Path, patch: Path, reverse: bool) -> tuple[bool, str]:
    """Check a small source fixture without changing the fixture itself."""
    with tempfile.TemporaryDirectory(prefix="qd-transport-restart-") as temp:
        worktree = Path(temp)
        for relative in EXPECTED_FILES:
            source = root / relative
            if not source.is_file():
                return False, f"fixture is missing {relative}"
            destination = worktree / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)

        for command in (
            ["git", "init", "-q"],
            ["git", "add", "."],
            [
                "git",
                "-c",
                "user.name=QuickDesk patch check",
                "-c",
                "user.email=patch-check@invalid",
                "commit",
                "-qm",
                "fixture",
            ],
        ):
            result = run(command, worktree)
            if result.returncode:
                return False, result.stderr.strip() or "fixture setup failed"
        return check_git_tree(worktree, patch, reverse)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source-root",
        required=True,
        type=Path,
        help="Chromium source root, or a fixture containing the four remoting files",
    )
    parser.add_argument(
        "--patch",
        type=Path,
        default=Path(__file__).with_name("transport-restart.patch"),
    )
    parser.add_argument(
        "--reverse-check",
        action="store_true",
        help="Check an already patched tree with git apply --reverse --check",
    )
    parser.add_argument(
        "--allow-incomplete-fixture",
        action="store_true",
        help="Allow source-gap markers in a small analysis fixture",
    )
    args = parser.parse_args()
    root = args.source_root.resolve()
    patch = args.patch.resolve()

    if not root.is_dir():
        parser.error(f"source root does not exist: {root}")
    if not patch.is_file():
        parser.error(f"patch does not exist: {patch}")

    files = patch_files(patch)
    if files != EXPECTED_FILES:
        print(f"patch file set mismatch: {sorted(files)}")
        return 1
    if GAP_MARKER in patch.read_text(encoding="utf-8"):
        print("patch contains an analysis-fixture gap marker")
        return 1

    markers = []
    for relative in sorted(EXPECTED_FILES):
        source = root / relative
        if not source.is_file():
            print(f"source tree is missing {relative}")
            return 1
        if GAP_MARKER in source.read_text(encoding="utf-8", errors="replace"):
            markers.append(relative)
    if markers and not args.allow_incomplete_fixture:
        print("source contains analysis-fixture gap markers; use a complete tree")
        return 1

    if (root / ".git").exists():
        passed, detail = check_git_tree(root, patch, args.reverse_check)
        mode = "git-tree"
    else:
        passed, detail = check_fixture(root, patch, args.reverse_check)
        mode = "fixture-copy"
    print(
        f"status={'passed' if passed else 'failed'} mode={mode} "
        f"files={len(files)} gap_marked_files={len(markers)} detail={detail}"
    )
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
