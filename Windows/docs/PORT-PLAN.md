# GPT Assistant Windows port (historical 0.9.0 development plan)

> This is the original development plan, not current release status. See [current Windows validation](VALIDATION.md) and [usage](../README.md) for 1.0.0 scope and remaining limitations.

**Goal:** Deliver a native Windows companion with comparable user-facing behavior to macOS 0.9.0, without modifying or injecting code into Codex, changing its permissions, or accessing account/session data without explicit consent.

## Architecture

Use .NET 10 LTS and WPF on Windows. Port platform-independent quota parsing and calculation, rate-limit refresh/backoff, bounded session event parsing, four independent default-off privacy controls, animation timings and task arbitration into a separate Core project. A Windows adapter owns window detection, tray, non-activating overlay, DPI, monitor placement, optional click detection and signed CLI integrations. Runtime assets are PNG conversions of the four current published WebP atlases; no additional third-party artwork is fetched.

## Verification gates

1. **Core:** compile with warnings as errors; run deterministic synthetic quota, reset, event parsing, concurrent task, privacy and reparse/path-safety regression fixtures. No accounts or actual session paths.
2. **Windows app:** build x64 and ARM64 self-contained distributions. Run Windows-hosted offline UI/layout smoke tests (no screen capture, actual Codex, mouse global hook or account). Validate file manifests and SHA-256.
3. **Real-client acceptance:** with approval, use a Windows 10/11 device running the official Codex app. Verify native pet loading, window ownership and anchor/calibration across DPI and monitors, mouse selection and manual tray fallback, real task events and quota query, explicit permissions and revocation, lifecycle, optional startup and install/uninstall.
4. **Release:** no 1.0.0 until the real-client acceptance gate passes on the supported architecture(s). The currently public 0.9.0 macOS release remains unchanged; any Windows CI artifacts are development-only.

## Scope boundaries

No hidden functionality, no admin requirement, no credential extraction, no bypass of operating-system restrictions or client security. Use verified native APIs and safe manual selection when automatic pet-window recognition is not available. Data access defaults off and can be revoked. Do not infer a live quota from expired local data or assume historical data is the current account. Screen and window-monitoring behavior must be explained precisely, including any manual calibration or missing permission. Document differences honestly.

## Toolchain

.NET SDK 10.0.405 LTS (verified official Mac SDK for cross-build; GitHub Windows-hosted standard x64/ARM64 runners for Windows-specific regression). All packages are development artifacts until device acceptance.
