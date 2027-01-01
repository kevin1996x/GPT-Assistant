# GPT Assistant

An independent macOS companion for Codex desktop pets: quota cards, task-state animation, and adaptive layout. It does not patch the Codex/ChatGPT client.

English · [简体中文](README.md)


<img src="docs/preview.png" width="820" alt="Synthetic quota-card preview">

<sub>Synthetic quota-card preview rendered by the offline tests; original geometric icon and mock values, no third-party art or real account data.</sub>

## Features

- Independent five-hour and weekly quota bars, local reset times, countdowns, retry/backoff and themes.
- Local task animation and profile selection for four character layouts; click, drag and long-press handling.
- Five-second quota cards, notification avoidance and compact layout.
- Optional read-only quota query using a verified, installed Codex CLI.
- Four separately opt-in privacy controls, off by default.

Target: macOS 15+, Apple silicon tested development environment, compatible Codex desktop client. Client layout, local logs and CLI paths may change. Not an official OpenAI product.

## Build and test

Install Xcode or its Command Line Tools (Swift 6 toolchain / Swift 5 language mode) and Python 3. An active graphical macOS session is required for AppKit tests.

```bash
bash scripts/build.sh
bash scripts/test.sh
```

The default build generates original geometric offline test fixtures and can only run its test entry point. It does not install a service, read real sessions or query a real account. Test outputs include synthetic UI screenshots.

For local use with assets you are authorized to use:

```bash
bash scripts/build.sh --assets "/path/to/authorized-assets"
bash scripts/install.sh
bash scripts/resume.command
bash scripts/show-card.command
```

See [asset format](docs/ASSETS.md) and [installation](docs/INSTALL.md). The helper is ad-hoc signed, not Apple notarized. It will not overwrite an existing installation. Native pets must be obtained lawfully and installed separately through the client.

## Privacy

Open the card with the show-card script, right-click, match the pet and choose optional privacy settings:

- Local session support reads bounded excerpts of files that may contain conversation text. Only event state and quota are extracted; text is not saved or uploaded. Historical quota is not confirmed as belonging to the active account.
- Online quota uses the verified local Codex CLI and existing login, without reading tokens directly or submitting tasks.
- Mouse handling passively checks left mouse clicks/drags on verified pet windows; no keyboard monitoring or collection.
- Screen detection, separately opt-in plus macOS permission, examines a crop of the verified pet window for transparency only. No audio, image storage, or upload.

Disable any option at any time. Actual device layout, account refresh, screen permissions and installation must be tested separately. See [security](docs/SECURITY.md).

## Structure and contribution

`Sources/` contains AppKit and runtime logic, `Tests/` offline regressions, `scripts/` the build/test/install entry points, and `docs/` technical notes. Never commit credentials, real logs, private art, or generated app bundles. Report reproducible issues using synthetic data. See the [validation record](docs/VALIDATION.md).

## Attribution and license

**Inspiration and credits:** The idea for the Remielle desktop-pet helper originated from [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet). Thanks to its creator for the pet concept and resource organization. GPT Assistant is not a code fork: its quota querying, task-state animation, AppKit cards, mouse interaction and privacy controls were independently developed. Both use the standard Codex v2 pet resource format.

Original helper code and independently generated test-fixture code are provided under the [PolyForm Noncommercial License 1.0.0](LICENSE); commercial use requires a separate authorization. Source code and artwork have separate rights. The historical Remielle design references [HanaAyane's pet project](https://github.com/HanaAyane/remielle-codex-pet), whose actions derive from HoYoverse event-page GIFs arranged, edited and AI-redrawn. Those rights remain with their owners; see its [asset terms](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) and [notice](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md). See [NOTICE](NOTICE.md). Third-party character art, sprites, game icons and derived packages are not included and are not licensed by this project. Thanks to their creators and rights holders; this is not affiliated with OpenAI, HoYoverse, or other creators.
