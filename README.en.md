# GPT Assistant

An independent macOS companion for Codex desktop pets: quota cards, task-state animation, and adaptive layout. It does not patch the Codex/ChatGPT client.

English · [简体中文](README.md)

## Animated pet and quota card previews

<table>
  <tr>
    <td align="center"><strong>Remielle</strong><br><img src="docs/preview-remielle.gif" width="420" alt="Remielle animated quota card preview"></td>
    <td align="center"><strong>Xiaobai A · Standing</strong><br><img src="docs/preview-xiaobai-a.gif" width="420" alt="Xiaobai A · Standing animated quota card preview"></td>
  </tr>
  <tr>
    <td align="center"><strong>Xiaobai B · Mist violet</strong><br><img src="docs/preview-xiaobai-b.gif" width="420" alt="Xiaobai B · Mist violet animated quota card preview"></td>
    <td align="center"><strong>Xiaobai C · Seated</strong><br><img src="docs/preview-xiaobai-c.gif" width="420" alt="Xiaobai C · Seated animated quota card preview"></td>
  </tr>
</table>

<sub>Four 8-second loops combine the existing character animation frames and current AppKit light/dark quota cards to illustrate working, waiting for approval, completed, waving and idle states. Quotas and reset times are synthetic examples, not real account data; these are offline composites, not live account recordings. See <a href="NOTICE.md">attribution and asset-use restrictions</a>.</sub>

## Features

- Independent five-hour and weekly quota bars, local reset times, countdowns, retry/backoff and themes.
- Local task animation and profile selection for four character layouts; click, drag and long-press handling.
- Five-second quota cards, notification avoidance and compact layout.
- Optional read-only quota query using a verified, installed Codex CLI.
- Four separately opt-in privacy controls, off by default.

## Platform support

| Platform | GPT Assistant | Native pets |
| --- | --- | --- |
| macOS 15+ (Apple silicon) | Supported, version 0.9.0 | Codex v2 |
| Windows | In development; the macOS app does not run on Windows | Codex v2 resource format; not tested on Windows |

Minimum deployment target macOS 15; validated on macOS 27.3.1. Client layouts, logs and CLI paths may change. The unified 1.0.0 is planned after Windows device acceptance. Not an official OpenAI product.

## Download and install (macOS)

Download the [latest release](https://github.com/kevin1996x/GPT-Assistant/releases/latest):

- `GPT-Assistant-0.9.0-macOS-arm64.zip`: helper, four matching atlases, installation and service scripts.
- `remielle-codex-v2.zip`, `xiaobai-a.zip`, `xiaobai-b.zip`, `xiaobai-c.zip`: native pet resources. See [pets](pets/).
- `SHA256SUMS.txt`: verify each archive.

1. Extract a pet ZIP and copy the directory containing `pet.json` and `spritesheet.webp` to `~/.codex/pets/`. Back up existing matching directories. Open Codex Settings → Pets, refresh and select the pet.
2. Extract the helper ZIP. Double-click `install.command` or run the following commands **from the extracted folder** while Codex is running:

```bash
bash scripts/install.sh
bash scripts/resume.command
bash scripts/show-card.command
```

3. Right-click the card and match your active pet. In the privacy permissions menu, enable each needed feature explicitly. Click the pet or run the show-card script; cards dismiss after about five seconds.
4. Use `stop.command` and `resume.command` to suspend/restart the helper; choose color appearance or animation from its card. For existing installations see [upgrade/uninstall](docs/INSTALL.md).

The application is ad-hoc signed, not Apple notarized. Verify the release checksum and source before following [Apple's per-app instructions](https://support.apple.com/en-us/102445). Never disable Gatekeeper/SIP; stop if macOS reports malware or a damaged file. Installation uses user-level paths and preserves existing installations.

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

The demo uses geometric fixtures and can only run offline tests; it does not access real sessions, network accounts or install a service. See [asset format](docs/ASSETS.md).

## Privacy

Open the card with the show-card script, right-click, match the pet and choose optional privacy settings:

- Local session support reads bounded excerpts of files that may contain conversation text. Only event state and quota are extracted; text is not saved or uploaded. Historical quota is not confirmed as belonging to the active account.
- Online quota uses the verified local Codex CLI and existing login, without reading tokens directly or submitting tasks.
- Mouse handling passively checks left mouse clicks/drags on verified pet windows; no keyboard monitoring or collection.
- Screen detection, separately opt-in plus macOS permission, examines a crop of the verified pet window for transparency only. No audio, image storage, or upload.

Disable any option at any time. Actual device layout, account refresh, screen permissions and installation must be tested separately. See [security](docs/SECURITY.md).

## Structure and contribution

`Sources/` contains AppKit and runtime logic, `Tests/` offline regressions, `scripts/` the build/test/install entry points, and `docs/` technical notes. Never commit credentials, real logs, personal images, or generated app bundles. Report reproducible issues using synthetic data. See the [validation record](docs/VALIDATION.md).

## Attribution and license

**Inspiration and credits:** The idea for the Remielle desktop-pet helper originated from [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet). Thanks to its creator for the pet concept and resource organization. GPT Assistant is not a code fork: its quota querying, task-state animation, AppKit cards, mouse interaction and privacy controls were independently developed. Both use the standard Codex v2 pet resource format.

Original helper code and independently generated test-fixture code are provided under the [PolyForm Noncommercial License 1.0.0](LICENSE); commercial use requires a separate authorization. Source code and artwork have separate rights. The historical Remielle design references [HanaAyane's pet project](https://github.com/HanaAyane/remielle-codex-pet), whose actions derive from HoYoverse event-page GIFs arranged, edited and AI-redrawn. Those rights remain with their owners; see its [asset terms](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) and [notice](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md). See [NOTICE](NOTICE.md). Character artwork and sprites are provided for noncommercial fan learning and display only under applicable rights-holder terms, separate from the source-code license. The original game icon is not bundled. Thanks to their creators and rights holders; this is not affiliated with OpenAI, HoYoverse, or other creators.
