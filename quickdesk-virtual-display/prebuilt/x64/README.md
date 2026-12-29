# Prebuilt Virtual Display Driver

Place the following files here after building and signing:

- `quickdesk_display.dll` — UMDF IDD driver binary (EV signed)
- `quickdesk_display.inf` — Driver installation information file
- `quickdesk_display.cat` — Driver catalog (EV signed, generated from signed DLL + INF)
- `nefconw.exe` — Nefarius device node management tool

These files are bundled into the Windows installer by `publish_qd_win.bat`.

## How to update

```bat
REM 1. Build the driver
scripts\build_vdd_win.bat Release
xcopy /Y output\x64\Release\drivers\vdd\* quickdesk-virtual-display\prebuilt\x64\

REM 2. Sign the DLL with your EV certificate
signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 /sha1 <thumbprint> quickdesk-virtual-display\prebuilt\x64\quickdesk_display.dll

REM 3. Regenerate .cat (must be done AFTER signing DLL)
scripts\gen_vdd_cat.bat

REM 4. Sign the .cat with the same EV certificate
signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 /sha1 <thumbprint> quickdesk-virtual-display\prebuilt\x64\quickdesk_display.cat
```

Then commit the updated binaries.

### Recommended: Microsoft Partner Center Attestation Signing

To avoid untrusted-publisher prompts or silent installation failures (`/VERYSILENT`) on Windows 10/11, submit the unsigned driver package (`quickdesk_display.dll` + `quickdesk_display.inf`) to Microsoft Partner Center for Hardware Attestation Signing:

1. Build the unsigned driver with `scripts\build_vdd_win.bat Release`.
2. Package `quickdesk_display.dll` and `quickdesk_display.inf` inside a subdirectory (e.g. `amd64\`) of a `.cab` file using `makecab`, and sign the `.cab` with your EV certificate.
3. Submit the signed `.cab` to Microsoft Partner Center Hardware Dashboard and download the signed `amd64` output (`quickdesk_display.dll`, `quickdesk_display.inf`, `quickdesk_display.cat`).
4. Copy those three files verbatim into `quickdesk-virtual-display\prebuilt\x64\` without re-signing them.
5. Verify signatures and catalog hashes with `signtool verify /pa /all /v` and `signtool verify /pa /c quickdesk_display.cat`.
