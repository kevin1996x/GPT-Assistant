# Windows development verification

2027-01-01 · Windows 0.9.0 development acceptance used as the basis for 1.0.0.

- The official .NET SDK 10.0.405 for macOS ARM64 was downloaded using Microsoft's release metadata; the archive SHA-512 was verified. Toolchain installed in an isolated temporary directory, not globally.
- Independent Release cross-build of the WPF app on macOS: 0 warnings, 0 errors. The Core synthetic regression runner: 99 assertions passed; Windows file-handle tests are explicitly skipped on non-Windows and will run in Windows CI.
- The original published four WebP atlases and three smooth-wave atlases were converted to PNG. All seven images retain the same dimensions, alpha bytes and visible RGB pixel values (zero differences). Four matching original masks and timing files are reused.
- Pure placement / click-policy tests (multi-monitor coordinates, multiple DPI, click/drag/hold) passed on macOS. They do not exercise a real Windows HWND.
- The offline WPF self-test uses STA controls and mock quota, writes optional synthetic preview PNGs, and does not load settings, start the production controller, read session data, attach global hooks, query an account or touch the registry.

- GitHub Actions Windows x64 / ARM64 [run 53105731262](https://github.com/kevin1996x/GPT-Assistant/actions/runs/53105731262): each passed 110 assertions including actual Windows file handles, published self-contained packages, and generated 12 synthetic WPF previews. Both downloaded ZIPs passed SHA-256 and decompression checks.
- Physical Windows x64 (Microsoft Store Codex): the signed CLI has no PE version-resource fields; the old strict identity gate rejected it despite passing WinVerifyTrust and publisher verification. The fix additionally verifies the exact path of the registered, healthy Store-signed official package when both version strings are blank, retaining path, handle, signer, and trust validation. On the real device, the same identity check then accepted the CLI, auto-detection found it, and rejected the desktop host as a CLI. `Windows/tests/Verify-InstalledCodexCli.ps1` reproduces this gate without opening a session or launching the CLI. The patched physical Windows offline self-test rendered 12 previews successfully and the standalone process launched.
- Physical Windows x64 final core acceptance: the owner explicitly enabled online quota and local sessions; the read-only signed CLI query returned fresh quota, and bounded local historical quota parsing succeeded. The owner confirmed the displayed card was normal. A single read-only local test task returned OK; the actual session was parsed with the original authorization timestamp and yielded Start + Complete events and quota metadata. An isolated synthetic-file test of the production SessionPump on the physical device delivered Start=1 and Complete=1. No private account values or conversation text were recorded.

Core x64 acceptance is complete. Physical ARM64, native-host calibration, global mouse/screen opt-ins, arbitrary DPI/monitor arrangements, and all installation/startup/upgrade scenarios are not fully verified on physical machines. Native pet support depends on the host; the independent floating pet is the supported fallback. The application is not Authenticode-signed.

### Settings regression

The core suite covers local floating clicks without mouse consent, native click monitoring only with explicit consent and the trigger enabled, and click revocation without changing the other privacy grants. The offline WPF self-test checks legacy motion settings migration and a shared Xiaobai card label while loading each matching role atlas. Actual Windows native calibration, consent dialogs, click hooks, and UI interaction still require Windows validation.
