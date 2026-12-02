# Build the restart bridge in the cloud

Build this patch only on an authorized cloud VM. Do not run a Chromium build on the QuickDesk development machine. The user explicitly authorized the SSH device `brother_windows` on December 1, 2026.

The source search found no surviving Chromium checkout on that VM. The isolated Linux container and volume `qd-restart-core-20261201` hold the build setup. The source root `/work/chromium/src` and `/work/depot_tools` match the pins below. Dependency sync, hooks, patch application, and focused GN generation succeeded. The complete target built successfully; after correcting the readiness gate, an incremental pass recompiled and linked `quickdesk_client`. The other three packaged artifacts were unchanged and their hashes still match that completed build. The connected native results are recorded in [`VERIFY.md`](VERIFY.md#connected-native-bridge-evidence).

## Check the tree

Before changing the VM, record its current branch, revision, and worktree state. Confirm that the tree already contains the remoting base named in [`README.md`](README.md), matching `depot_tools`, and the configured GN, Ninja, Clang, sysroot, and Chromium dependencies. Keep any existing worktree changes. Do not reset the tree to make the patch apply.

For a new tree, fetch `barry-ran/quickdesk-remoting` directly at `0a502e844e10081c11c0a81eb40171466de252e4`. That repository contains the Chromium source and the QuickDesk additions. Do not substitute a vanilla Chromium checkout. Its `DEPS` records depot_tools revision `7d1e2bdb9168718566caba63a170a67cdab2356b`.

Invoke the dependency installer with Python before applying the Linux patch. The fork stores the Python installer without an executable bit, and the Linux patch restores that bit.

```sh
python3 build/install-build-deps.py --no-prompt --no-arm --no-chromeos-fonts
```

The new tree uses a parent `.gclient` with `managed=False`, `target_os=["linux"]`, and `checkout_configuration="small"`. Keep the source revision guard after `gclient sync --nohooks --no-history --shallow --jobs=2`. Then run `gclient runhooks` with `DEPOT_TOOLS_UPDATE=0` and the pinned depot_tools directory on `PATH`.

The current container is capped at three CPUs, 5 GiB RAM, and 7 GiB combined RAM and swap. Start with one compiler job and inspect memory and exit status at each stage. The corrected incremental build used two jobs after a headroom check. Its container memory was about 1.1 GiB, and the VM had about 6.7 GiB available. The memory cap remains unchanged. The full link completed successfully in the earlier build; the corrected incremental link also completed successfully.

### Restore the pinned build helpers if absent

The fork omits `build/util/lastchange.py`, but its DEPS hook still invokes that file. It also omits `build/util/lastchange.gni`, which GN imports. If these files are absent, obtain them from the matching public Chromium tag, `140.0.7339.249`. Preserve their copyright and license notices.

The two source files and expected SHA-256 values are:

- [build/util/lastchange.py](https://chromium.googlesource.com/chromium/src/+/refs/tags/140.0.7339.249/build/util/lastchange.py): `c5bb7128d696dccfeae189215b267423e8c7d33dfa42249aead061890528656b`.
- [build/util/lastchange.gni](https://chromium.googlesource.com/chromium/src/+/refs/tags/140.0.7339.249/build/util/lastchange.gni): `63cb16e1cdd6632bab19f820e485dc88686d1fc31637d8539e0f40a1abe7117f`.

Copy each verified file to its original path in the disposable cloud tree. After a failed hook with dependency sync already complete, resume `gclient runhooks` with the same pins. The current build removed the temporary Python helper after hooks succeeded and retains the GNI helper for configuration. Keep these additions separate from the two QuickDesk patches. Do not restart dependency sync to repair a missing helper.

Retrieve the pinned Linux patch from its existing commit in this repository:

```sh
git show 137765b3a4f5f1a8e0d0440a8700c5f41dd9f44b:scripts/linux/patches/quickdesk-remoting-linux.patch > /tmp/quickdesk-remoting-linux.patch
```

When the cloud tree does not already contain that Linux layer, check and apply it:

```sh
git apply --check /path/to/quickdesk-remoting-linux.patch
git apply /path/to/quickdesk-remoting-linux.patch
```

If that patch is already present, check it without changing the tree:

```sh
git apply --reverse --check /path/to/quickdesk-remoting-linux.patch
```

Apply the restart patch after the Linux layer:

```sh
git apply --check /path/to/QuickDesk/scripts/remoting/transport-restart/transport-restart.patch
git apply /path/to/QuickDesk/scripts/remoting/transport-restart/transport-restart.patch
```

You can check the four files before applying the patch with `verify-patch.py`:

```sh
python3 /path/to/QuickDesk/scripts/remoting/transport-restart/verify-patch.py \
  --source-root /path/to/chromium/src
```

The verifier rejects the incomplete source snapshots used for analysis. Pass a complete Chromium source root for a build.

## Generate and build

Run the pinned GN binary directly from the source root. The depot_tools wrapper can try to bootstrap GN when its local marker is absent.

Select the QuickDesk root for generation and inspection. The default Chromium root reaches unrelated Chrome tests and a missing Screen AI target. Focused generation succeeded with 4,179 targets from 1,103 files. The same root options are required for `gn desc`.

Use the existing release arguments. `dcheck_always_on=false` is required because this tree creates more than one in-process network service during multi-session use. Omit `enable_nacl`; this pinned graph reports that argument as unused.

```sh
./buildtools/linux64/gn gen out/qd \
	--root-target=//remoting/quickdesk:quickdesk_all \
	--root-pattern=//remoting/quickdesk:quickdesk_all \
	--args='is_debug=false dcheck_always_on=false symbol_level=0 target_cpu="x64" proprietary_codecs=true ffmpeg_branding="Chrome"'
./buildtools/linux64/gn desc out/qd //remoting/quickdesk:quickdesk_all \
	--root-target=//remoting/quickdesk:quickdesk_all \
	--root-pattern=//remoting/quickdesk:quickdesk_all
```

Build the complete matching package for connected host and client checks:

```sh
./third_party/ninja/ninja -C out/qd -j2 remoting/quickdesk:quickdesk_all
```

The client target is `//remoting/quickdesk/client/cli:quickdesk_client`. Keep `quickdesk_host`, `quickdesk_client`, `libremoting_core.so`, and `icudtl.dat` from the same build output.

The current three-CPU, 5 GiB container uses two jobs after a memory headroom check. If memory pressure rises, use `-j1`. Before resuming a build, check the recorded PID, its live Ninja child, and the exit marker. Resume only after the existing invocation has stopped. Ninja reuses completed objects. Keep the source and GN arguments unchanged during that resume.

## Run the local bridge check

After the cloud build, run the smoke harness against the resulting executable:

```sh
python3 /path/to/QuickDesk/scripts/remoting/transport-restart/restart-bridge-smoke.py \
  --client /path/to/chromium/src/out/qd/quickdesk_client
```

The harness sends no access code, signal token, ICE credential, or other secret. It starts only the native client, captures its stderr in a temporary file, checks the advertised bridge flags, checks request correlation and safe no-session rejection, checks invalid request IDs, sends `disconnectAll`, and checks clean idle exit.
