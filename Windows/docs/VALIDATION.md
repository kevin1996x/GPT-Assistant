# Windows development verification

2027-01-01 · Windows development version 0.9.0.

- The official .NET SDK 10.0.405 for macOS ARM64 was downloaded using Microsoft's release metadata; the archive SHA-512 was verified. Toolchain installed in an isolated temporary directory, not globally.
- Independent Release cross-build of the WPF app on macOS: 0 warnings, 0 errors. The Core synthetic regression runner: 99 assertions passed; Windows file-handle tests are explicitly skipped on non-Windows and will run in Windows CI.
- The original published four WebP atlases and three smooth-wave atlases were converted to PNG. All seven images retain the same dimensions, alpha bytes and visible RGB pixel values (zero differences). Four matching original masks and timing files are reused.
- Pure placement / click-policy tests (multi-monitor coordinates, multiple DPI, click/drag/hold) passed on macOS. They do not exercise a real Windows HWND.
- The offline WPF self-test uses STA controls and mock quota, writes optional synthetic preview PNGs, and does not load settings, start the production controller, read session data, attach global hooks, query an account or touch the registry.

- GitHub Actions Windows x64 / ARM64 [run 53105731262](https://github.com/kevin1996x/GPT-Assistant/actions/runs/53105731262): each passed 110 assertions including actual Windows file handles, published self-contained packages, and generated 12 synthetic WPF previews. Both downloaded ZIPs passed SHA-256 and decompression checks.
- Physical Windows x64 (Microsoft Store Codex): the signed CLI has no PE version-resource fields; the old strict identity gate rejected it despite passing WinVerifyTrust and publisher verification. The fix additionally verifies the exact path of the registered, healthy Store-signed official package when both version strings are blank, retaining path, handle, signer, and trust validation. On the real device, the same identity check then accepted the CLI, auto-detection found it, and rejected the desktop host as a CLI. `Windows/tests/Verify-InstalledCodexCli.ps1` reproduces this gate without opening a session or launching the CLI. The patched physical Windows offline self-test rendered 12 previews successfully and the standalone process launched.
- Real account query, actual local session animation, independent consent, native pet calibration, and device interaction acceptance remain pending; on the test PC there was no local sessions directory before the first local task. The acceptance test did not read any account or session data.

Windows-specific CI and the real Codex client, account, DPI, signature, permissions, window calibration, installation/exit and startup acceptance are distinct gates. No 1.0.0 release before actual device acceptance.
