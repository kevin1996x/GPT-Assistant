# RemiMate

An independent macOS / Windows companion for Codex desktop pets: quota cards, task-state animation, and adaptive layout. It does not patch the Codex/ChatGPT client.

English · [简体中文](README.md)

## Animated pet and quota card previews

**Remielle · Working**

![Remielle · Working · animated quota card preview](docs/preview-remielle.gif)

**Xiaobai A · Wave**

![Xiaobai A · Wave · animated quota card preview](docs/preview-xiaobai-a.gif)

**Xiaobai B · Completed**

![Xiaobai B · Completed · animated quota card preview](docs/preview-xiaobai-b.gif)

**Xiaobai C · Waiting**

![Xiaobai C · Waiting · animated quota card preview](docs/preview-xiaobai-c.gif)

<sub>One short loop per character, with light and dark quota cards. Quotas and times are synthetic examples, not live account recordings. See <a href="NOTICE.md">attribution and asset-use restrictions</a>.</sub>

## 1.4.0 · Statistics and plan enhancements

**RemiMate is the new display name** (formerly GPT Assistant / RemielleUsage). macOS Finder, application lists and About use the localized name; Windows tray, dialogs and product metadata use it too. The GitHub repository, release asset filenames, installed executable paths, internal identifiers and settings locations remain unchanged for seamless 1.2 upgrades. Do not rename the installed bundle manually.

The card menu supports manual or explicitly opted-in daily checks for official stable GitHub releases. The maintainer public verification key is pinned. On macOS, verify and download a new package, open the ZIP and double-click install.command; existing settings and a backup are retained. On Windows x64, verify and download the ZIP, exit the old app, manually extract and launch the new app; existing settings are retained. Neither platform installs automatically or bypasses system security prompts. The Windows release package does not include an independent installation worker. See [Update signing and installation](docs/UPDATE-SIGNING.md). Existing locally authorized custom Lumen artwork is preserved outside the public package.

## Statistics and plan

- Four independent card display choices: tok/s, current task tokens, conversation total and elapsed time. Concurrent tasks have individual and aggregate views; unknown data stays unknown, and cached/reasoning tokens are not counted twice. The live rate estimates the latest valid generation stage. After completion, the average divides observed output tokens (including reasoning) by the sum of verified generation-stage seconds; incomplete coverage is labeled partial.
- With local-session permission, explore daily or weekly token totals for 7, 30 or 90 days using bars, lines or both. Partial log coverage is not treated as zero.
- With online quota permission, Plus-only five-hour exhaustion counts cover today and the past 7/30/60/90 days, with an observed-day average. Each distinct quota window is counted once. The available reset count is display-only when returned by the official interface. Enter renewal/expiry dates manually.
- All new options default off. Card metrics and history do not enable one another. IP checks, public reset announcements and service status are not included in 1.4.

## Run mode

Open the card context menu (or the Windows floating pet/tray menu) → Run mode.

- **Follow Codex:** RemiMate exits only after a verified official desktop Codex process genuinely exits. Hiding/minimizing windows, closed auxiliary windows and CLI processes do not count. If identity cannot be verified, RemiMate stays running and reports the uncertainty.
- **Run independently:** RemiMate stays running when Codex closes. Windows retains the floating pet/tray; the native macOS pet belongs to Codex, so independent mode provides a RemiMate menu-bar entry and manual quota card while Codex is closed. Native linking resumes when Codex returns.

The choices are mutually exclusive, with legacy defaults preserved (macOS follows Codex, Windows runs independently). This only controls the assistant lifecycle, not task-state animation, quota-card triggers, or existing data permissions. macOS retains its existing launchd WatchPaths rule (a Codex data-directory change can trigger it; reopening is not guaranteed to automatically start the helper) and can be manually started using the installed app/show-card/resume entry points in independent mode. After a Windows follow-mode exit, manually start RemiMate when reopening Codex; existing optional logon startup is unchanged. No new boot-start or persistent monitor service is installed.

## Features

- Independent five-hour and weekly quota bars, local reset times, countdowns, retry/backoff and themes.
- Task animation is automatic after local-session consent. Two quota-card themes; the Xiaobai family shares one palette while retaining exact A/B/C motion profiles.
- Configurable quota-card triggers: task completion, pet click, and a timer, independently enabled; five-second display and notification avoidance.
- Optional read-only quota query using a verified, installed Codex CLI.
- Online quota, local task state and message avoidance each require separate consent and are off by default; click linking requests consent at its trigger. On macOS, enabling message avoidance uses a conservative side/safe position while system screen permission, current-window frames or freshness are uncertain; only a confirmed current empty head area returns the card to the top. The same setting indicates missing system permission.

## Platform support

- **macOS 15+ (Apple silicon):** native Codex v2 pets and an AppKit companion; 1.0.0 offline regressions on Apple silicon macOS 27.3.1. Intel Macs have not been verified; no Intel Mac installer is provided.
- **Windows 10/11 x64:** native WPF floating companion; 1.0.0 launch, quota, task events and card display verified on a real x64 device with Microsoft Store Codex.
- **Windows 10/11 ARM64:** Windows ARM64 CI build, core tests, offline UI and packaging passed; a physical device has not been tested. The source and CI are retained, but no prebuilt ARM64 package is included in this release.

The independent Windows pet does not require native pet loading. Optional native-pet calibration depends on the host version, DPI and permissions. Not an official OpenAI product.

## Download

From [GitHub Releases](https://github.com/kevin1996x/GPT-Assistant/releases/latest):

- `GPT-Assistant-1.4.0-macOS-arm64.zip`: Mac companion, four matching atlases and optional native-pet directories.
- `GPT-Assistant-1.4.0-win-x64.zip`: Windows x64 companion (Intel / AMD).
- Native pet resources are bundled in the macOS archive's `pets/` directory and available in the source [pets](pets/) directory. Separate pet ZIPs are no longer published starting from 1.4.
- `SHA256SUMS.txt`: verify each archive.

## Install and use on macOS

Extract the Mac helper ZIP and double-click `install.command` while Codex is running. The same entry point installs or upgrades, validates the app, backs up the old helper, and retains existing preferences and the user-level launch service. No administrator access is needed. Existing native pets are not overwritten or duplicated; new users may copy the chosen character directory from the included `pets/` to `~/.codex/pets/` and select it in Codex Settings → Pets.

Right-click the quota card to match Remielle or an exact Xiaobai A/B/C variant (all Xiaobai cards share the same palette). Enable online quota and local task state as needed under Data & Privacy; task animation follows local-session authorization automatically. Enabling native pet click in the card display settings obtains mouse consent only if needed; disabling it stops the listener. Optional message avoidance (screen detection) is directly under Data & Privacy and requires separate consent. Cards dismiss after about five seconds.

If Codex is not running, open it and use `show-card.command` as the manual entry. `stop.command` and `resume.command` remain available. See [upgrade/uninstall](docs/INSTALL.md).

The application is ad-hoc signed, not Apple notarized. Verify the release checksum and source before following [Apple's per-app instructions](https://support.apple.com/en-us/102445). Never disable Gatekeeper/SIP; stop if macOS reports malware or a damaged file. Installation uses user-level paths, preserves settings and backs up an existing installation before replacement.

## Install and use on Windows

1. Extract the entire Windows x64 ZIP to a dedicated directory and launch `GptAssistant.Windows.exe`. The standalone floating pet and tray icon are available by default; no separate .NET installation is needed.
2. Click the pet or tray icon for the quota card. Right-click to choose the character and light/dark theme. Task animation runs automatically after session authorization. Drag the standalone pet; the card dismisses after about five seconds.
3. Enable local sessions and online read-only quota only if needed. Run a local Codex task first to create the session directory. The helper can detect and validate the official Microsoft Store Codex CLI. Personal-data permissions are off by default; native-specific options live in the advanced menu.
4. Optional native-pet calibration depends on client support; the standalone pet and tray remain available as a fallback.

The Windows application is not Authenticode-signed. Verify release provenance and SHA-256; never disable SmartScreen, UAC or antivirus. See the [Windows guide](Windows/README.md).

## Quota-card triggers

Right-click a quota card (or the Windows tray icon) and open the card display options.

| Trigger | Default | Behavior |
| --- | --- | --- |
| Task completion | On | Shows after a local task completes, if local session access is granted |
| Pet click | On for standalone pets; native requires consent | Requests native mouse consent at this setting; turning it off stops the listener |
| Timer | Off | Shows every 5 / 10 / 15 / 30 / 60 minutes or a custom 1–1440 minutes; the default interval is 15 minutes |

All three settings are independent. Completion and timer may both be enabled. Even with all disabled, the explicit Mac `show-card.command` and Windows tray commands still open the card. Automatic bursts are coalesced and missed sleep intervals are not replayed. Completion refreshes authorized quota independently of display settings: online requests are coalesced and throttled to about 60 seconds, with retry backoff; no online request occurs without consent.

## Build and test

Install Xcode/Command Line Tools (Swift 6 toolchain / Swift 5 language mode) and Python 3, with a graphical macOS session. The normal helper build uses the published atlases:

```bash
bash scripts/build.sh --assets assets/assistant
bash scripts/install.sh
```

For the isolated offline test demo:

```bash
bash scripts/build.sh
bash scripts/test.sh
```

The demo uses geometric fixtures and can only run offline tests; it does not access real sessions, network accounts or install a service. See [asset format](docs/ASSETS.md). Windows builds use .NET 10 SDK; see the [Windows guide](Windows/README.md).

## Privacy

Open the card with the show-card script, right-click, match the pet and choose optional privacy settings:

- Local session support reads bounded excerpts of files that may contain conversation text. Only event state and quota are extracted; text is not saved or uploaded. Historical quota is not confirmed as belonging to the active account.
- Online quota uses the verified local Codex CLI and existing login, without reading tokens directly or submitting tasks.
- Mouse handling passively checks left mouse clicks/drags on verified pet windows; no keyboard monitoring or collection.
- Screen detection is separately opt-in: on macOS it examines a crop of the verified pet window for transparency with system permission; on Windows it samples a small client-area pixel region of the verified, calibrated window for conservative avoidance. No audio, image storage, or upload.

Disable any option at any time. Actual device layout, account refresh, screen permissions and installation must be tested separately. See [security](docs/SECURITY.md).

## Structure and contribution

`Sources/` contains macOS AppKit and runtime logic, `Tests/` offline regressions, `scripts/` the Mac build/test/install entry points, `Windows/` the native WPF app and core tests, and `docs/` technical notes. Never commit credentials, real logs, personal images, or generated app bundles. Report reproducible issues using synthetic data. See the [macOS validation record](docs/VALIDATION.md) and [Windows validation record](Windows/docs/VALIDATION.md).

## Attribution and license

**Inspiration and credits:** The idea for the Remielle desktop-pet helper originated from [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet). Thanks to its creator for the pet concept and resource organization. RemiMate (formerly GPT Assistant) is not a code fork: its quota querying, task-state animation, AppKit cards, mouse interaction and privacy controls were independently developed. Both use the standard Codex v2 pet resource format.

Original helper code and independently generated test-fixture code are provided under the [PolyForm Noncommercial License 1.0.0](LICENSE); commercial use requires a separate authorization. Source code and artwork have separate rights. The historical Remielle design references [HanaAyane's pet project](https://github.com/HanaAyane/remielle-codex-pet), whose actions derive from HoYoverse event-page GIFs arranged, edited and AI-redrawn. Those rights remain with their owners; see its [asset terms](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) and [notice](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md). See [NOTICE](NOTICE.md). Character artwork and sprites are provided for noncommercial fan learning and display only under applicable rights-holder terms, separate from the source-code license. The original game icon is not bundled publicly. For a personal build with a locally authorized PNG, explicitly add `--private-lumen LOCAL_PNG` to a `--assets` build; do not distribute the icon without permission. Thanks to their creators and rights holders; this is not affiliated with OpenAI, HoYoverse, or other creators.
