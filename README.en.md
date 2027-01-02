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

## What is new in 1.5.0

**RemiMate 1.5.0** (formerly GPT Assistant / RemielleUsage) expands statistics, service tools and quota cards, and reduces package sizes. macOS Finder, application lists and About use the localized name; Windows tray, dialogs and product metadata use it too. The GitHub repository, release asset filenames, installed executable paths, internal identifiers and settings locations remain unchanged for seamless 1.2 upgrades. Do not rename the installed bundle manually.

The card menu supports manual or explicitly opted-in daily checks for official stable GitHub releases. The maintainer public verification key is pinned. On macOS, verify and download a new package, open the ZIP and double-click install.command; existing settings and a backup are retained. On Windows x64, verified downloads preserve your edition. Full updates to Full and Lite updates to Lite. Exit the old app, extract the entire ZIP to a new folder and launch the new app. Your settings carry over. Neither platform installs automatically or bypasses system security prompts. Neither Windows package includes an independent installation worker. See [Update signing and installation](docs/UPDATE-SIGNING.md). Existing locally authorized custom Lumen artwork is preserved outside the public package.

## 1.5 highlights

- Optional token details with conversation and task selection, six resizable columns, Plus exhaustion usage and local history.
- Adaptive quota cards keep vertical usage bars, complete metric labels and optional renewal/expiry dates near the pet.
- Separate utilities for public quota reset announcements, manual exit IP checks and official OpenAI service status.
- Smaller animation resources, improved Microsoft Store Codex CLI migration, privacy and verified updates; Windows Full and Lite editions.

## Statistics and plan

- Four independent card display choices: tok/s, current task tokens, conversation total and elapsed time. Concurrent tasks have individual and aggregate views; unknown data stays unknown, and cached/reasoning tokens are not counted twice.
- During a task, tok/s estimates output speed over the latest valid generation interval. After completion, 均 denotes the observed output-token average (reasoning is a subset of output) across valid generation intervals; 均* marks partial coverage. It is not total token usage divided by wall-clock time. Totals, charts and details round each original count half up to at most one decimal, omitting .0. The Chinese units 万, 千万 and 亿 mean 10 thousand, 10 million and 100 million. For example, 22,584,724 displays as 2.3千万 and 20,000,000 as 2千万.
- With local-session permission, explore daily or weekly token totals for 7, 30 or 90 days using bars, lines or both. Partial log coverage is not treated as zero.
- With online quota permission, Plus-only five-hour exhaustion counts cover today and the past 7/30/60/90 days, with an observed-day average. Each distinct quota window is counted once. The available reset count is display-only when returned by the official interface. Enter renewal/expiry dates manually.
- With the separate **Plus 5-hour exhaustion usage** option and both local-session and online quota permission, record only observed below-limit to exhausted transitions in the same verified Plus window. Explore 7/30/60/90-day window samples and averages of known local samples; missing logs and other devices cannot be measured. This is not a fixed plan allowance.
- With the independent **Token details statistics** option, select a conversation and a specific task or all its tasks, or inspect today and the past 7/30 days: cached input, uncached input, output (reasoning is a subset), cache hit ratio, observed model intervals and verifiable tools/wall intervals. Concurrent tasks are listed separately with their actual conversation titles and times (or an unnamed-session fallback); six table columns (conversation title, token usage, cache hit ratio, average output speed in tok/s, duration, and tool calls) can be resized by dragging. The authorized local title index is read only while the details window is open; titles are not persisted or uploaded. Request counts and time to first token are not inferred without reliable records. Only bounded local metadata is read. Utility statistics, announcements, IP check, and official status windows stay above ordinary windows without activating on background refresh. The manually saved renewal/expiry date can independently be shown on the usage card (on by default; no space is reserved without a valid date). These statistics are for reference only: locally readable records may be incomplete or estimated, and do not represent authoritative usage or plan deductions.
- The card, desktop pet and status menu use six consistent groups: appearance/pet, usage card, statistics/plan, services/tools, data/privacy and operation/updates. Permissions remain separate.
- New statistics and background reminders are off by default. The card date-display option defaults on, but occupies no space without a valid saved date. Card metrics and history do not enable one another. Public tools and reminders remain separate from local statistics.

## Services and tools

- Exit IP: open locally and explicitly consent to each IPQuery request. Display available provider network, location and risk indicators without inventing missing values; hide or copy the address, and clear it when the window closes. This is not a ChatGPT availability or account-risk determination.
- Public quota reset notices: after one revocable consent, manually query independent public NextReset records without enabling reminders, or separately opt in to background reminders. View confirmed global-reset and reset-card events this year and in the last 30 days with original sources. Counts may be incomplete and are not personal credits.
- OpenAI service status: official public summary and incident endpoints, ChatGPT, Codex, Codex Desktop and API; failed refreshes present current status as unknown. Optional reminders poll every 15 minutes (manual query cooldown: 5 minutes) with longer intervals after repeated failures, silence the first baseline and deduplicate changes/recoveries.
- Public requests do not transmit account identifiers, tokens, usage or conversations. Background reminders default off, with quiet hours from 22:00 to 09:00; reusable utility windows remain open when switching apps.

## Run mode

Open the card context menu (or the Windows floating pet/tray menu) → Operation & updates → Run mode.

- **Follow Codex:** RemiMate exits only after a verified official desktop Codex process genuinely exits. Hiding/minimizing windows, closed auxiliary windows and CLI processes do not count. If identity cannot be verified, RemiMate stays running and reports the uncertainty.
- **Run independently:** RemiMate stays running when Codex closes. Windows retains the floating pet/tray; the native macOS pet belongs to Codex, so independent mode provides a RemiMate menu-bar entry and manual quota card while Codex is closed. Native linking resumes when Codex returns.

The choices are mutually exclusive, with legacy defaults preserved (macOS follows Codex, Windows runs independently). This only controls the assistant lifecycle, not task-state animation, quota-card triggers, or existing data permissions. macOS retains its existing launchd WatchPaths rule (a Codex data-directory change can trigger it; reopening is not guaranteed to automatically start the helper) and can be manually started using the installed app/show-card/resume entry points in independent mode. After a Windows follow-mode exit, manually start RemiMate when reopening Codex; existing optional logon startup is unchanged. No new boot-start or persistent monitor service is installed.

## Features

- Independent five-hour and weekly quota bars, local reset times, countdowns, retry/backoff and themes.
- Task animation is automatic after local-session consent. Two quota-card themes; the Xiaobai family shares one palette while retaining exact A/B/C motion profiles.
- Configurable quota-card triggers: task completion, pet click, and a timer, independently enabled; five-second display and notification avoidance.
- Optional read-only quota query using a verified, installed Codex CLI.
- Online quota, local task state and message avoidance each require separate consent and are off by default; click linking requests consent at its trigger. On macOS, enabling message avoidance uses a conservative side/safe position while system screen permission, current-window frames or freshness are uncertain; only a confirmed current empty head area returns the card to the top. Cards stay close to the pet, preserve vertical quota bars, and adapt their width to available space. If no safe adjacent position exists, the card may temporarily stay hidden rather than cover content or move far from the pet. The same setting indicates missing system permission.

## Platform support

- **macOS 15+ (Apple silicon):** native Codex v2 pets and an AppKit companion; 1.5.0 native regressions and installation tested on a physical Apple silicon Mac. Intel Macs have not been verified; no Intel Mac installer is provided.
- **Windows 10/11 x64:** native WPF floating companion; 1.5.0 Full and Lite launch, UI and regressions tested on a physical x64 Windows device; the Microsoft Store Codex compatibility path was tested.
- **Windows 10/11 ARM64:** source and CI configuration are retained. Earlier ARM64 build checks do not establish physical-device validation of this release; no prebuilt ARM64 package is included.

The independent Windows pet does not require native pet loading. Optional native-pet calibration depends on the host version, DPI and permissions. Not an official OpenAI product.

## Download

From [GitHub Releases](https://github.com/kevin1996x/GPT-Assistant/releases/latest):

- `GPT-Assistant-1.5.0-macOS-arm64.zip`: Mac companion, four matching atlases and optional native-pet directories.
- **Windows x64 Full (recommended default)** `GPT-Assistant-1.5.0-win-x64.zip` includes the .NET runtime and runs after extraction.
- **Windows x64 Lite** `GPT-Assistant-1.5.0-win-x64-lite.zip` has the same features and artwork and requires an existing .NET 10 Desktop Runtime x64 installation.
- `SHA256SUMS.txt` lists checksums for the three installers. The updater uses `update-manifest.json` and `update-manifest.sig` for verification.

All four optional native pets ship in the Mac package’s [pets/](pets/) directory. Separate pet ZIPs are no longer published starting from 1.4. GitHub generates the source archives automatically.

## Install and use on macOS

Extract the Mac helper ZIP and double-click `install.command` while Codex is running. The same entry point installs or upgrades, validates the app, backs up the old helper, and retains existing preferences and the user-level launch service. No administrator access is needed. Existing native pets are not overwritten or duplicated; new users may copy the chosen character directory from the included `pets/` to `~/.codex/pets/` and select it in Codex Settings → Pets.

Right-click the quota card and use Appearance & pet to match Remielle or an exact Xiaobai A/B/C variant (all Xiaobai cards share the same palette). Enable online quota and local task state as needed under Data & Privacy; task animation follows local-session authorization automatically. Enabling native pet click in the card display settings obtains mouse consent only if needed; disabling it stops the listener. Optional message avoidance (screen detection) is directly under Data & Privacy and requires separate consent. Cards dismiss after about five seconds.

If Codex is not running, open it and use `show-card.command` as the manual entry. `stop.command` and `resume.command` remain available. See [upgrade/uninstall](docs/INSTALL.md).

The application is ad-hoc signed, not Apple notarized. Verify the release checksum and source before following [Apple's per-app instructions](https://support.apple.com/en-us/102445). Never disable Gatekeeper/SIP; stop if macOS reports malware or a damaged file. Installation uses user-level paths, preserves settings and backs up an existing installation before replacement.

## Install and use on Windows

Choose Full if you are unsure which runtime you have. For Lite, select **.NET Desktop Runtime 10.0.x for Windows x64** on [Microsoft’s .NET 10 download page](https://dotnet.microsoft.com/zh-cn/download/dotnet/10.0). The base .NET Runtime (Core) or ASP.NET Core Runtime alone is insufficient for this desktop app. Lite never installs the runtime automatically.

1. Exit any previous version, extract the entire ZIP to a new folder and launch `GptAssistant.Windows.exe`. Keep the two editions in separate folders. The standalone floating pet and tray icon are available by default.
2. Click the pet or tray icon for the quota card. Right-click to choose the character and light/dark theme. Task animation runs automatically after session authorization. Drag the standalone pet; the card dismisses after about five seconds.
3. Enable local sessions and online read-only quota only if needed. Run a local Codex task first to create the session directory. The helper can detect and validate the official Microsoft Store Codex CLI. Personal-data permissions are off by default; native-pet settings are under Appearance & pet, and screen detection is under Data & privacy.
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

## Support the developer

If RemiMate is helpful, voluntary support for development and maintenance is welcome. A sponsorship payment link is not listed at this time. Starring the repository, reporting issues, contributing PRs and sharing the project are also appreciated. Sponsorship does not unlock any feature or restrict normal use.

## Attribution and license

**Inspiration and credits:** The idea for the Remielle desktop-pet helper originated from [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet). Thanks to its creator for the pet concept and resource organization. RemiMate (formerly GPT Assistant) is not a code fork: its quota querying, task-state animation, AppKit cards, mouse interaction and privacy controls were independently developed. Both use the standard Codex v2 pet resource format.

Original helper code and independently generated test-fixture code are provided under the [PolyForm Noncommercial License 1.0.0](LICENSE); commercial use requires a separate authorization. Source code and artwork have separate rights. The historical Remielle design references [HanaAyane's pet project](https://github.com/HanaAyane/remielle-codex-pet), whose actions derive from HoYoverse event-page GIFs arranged, edited and AI-redrawn. Those rights remain with their owners; see its [asset terms](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) and [notice](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md). See [NOTICE](NOTICE.md). Character artwork and sprites are provided for noncommercial fan learning and display only under applicable rights-holder terms, separate from the source-code license. The original game icon is not bundled publicly. For a personal build with a locally authorized PNG, explicitly add `--private-lumen LOCAL_PNG` to a `--assets` build; do not distribute the icon without permission. Thanks to their creators and rights holders; this is not affiliated with OpenAI, HoYoverse, or other creators.
