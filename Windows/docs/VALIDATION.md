# Windows development verification

2027-01-01 · Windows development version 0.9.0.

- The official .NET SDK 10.0.405 for macOS ARM64 was downloaded using Microsoft's release metadata; the archive SHA-512 was verified. Toolchain installed in an isolated temporary directory, not globally.
- Independent Release cross-build of the WPF app on macOS: 0 warnings, 0 errors. The Core synthetic regression runner: 99 assertions passed; Windows file-handle tests are explicitly skipped on non-Windows and will run in Windows CI.
- The original published four WebP atlases and three smooth-wave atlases were converted to PNG. All seven images retain the same dimensions, alpha bytes and visible RGB pixel values (zero differences). Four matching original masks and timing files are reused.
- Pure placement / click-policy tests (multi-monitor coordinates, multiple DPI, click/drag/hold) passed on macOS. They do not exercise a real Windows HWND.
- The offline WPF self-test uses STA controls and mock quota, writes optional synthetic preview PNGs, and does not load settings, start the production controller, read session data, attach global hooks, query an account or touch the registry.

Windows-specific CI and the real Codex client, account, DPI, signature, permissions, window calibration, installation/exit and startup acceptance are distinct gates. No 1.0.0 release before actual device acceptance.
