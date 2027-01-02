# 1.5 软件更新与发布签名 / Update and release signing

1.5.0 提供验签下载及手动安装。用量卡右键「运行与更新 → 软件更新」：
- 检查更新：只读取官方 GitHub stable release 版本号，手动显示结果。
- 自动检查更新：默认关闭；明确同意后，每日最多一次后台检查，在检查更新菜单显示新版本。关闭即撤销后台检查；此授权不等于自动下载或安装。
- GitHub API 无需账户登录。不上传 Codex 会话、账户、额度、设备标识，不使用绑定账户的 Cookie/凭据。

**1.5 macOS: signed manual download only.** The independent public verification key is pinned. When the user chooses “验签下载”, the app authenticates the release manifest, verifies the exact archive size and SHA-256, checks the canonical archive layout, then extracts a private temporary validation copy to check application metadata, code signature and Apple Silicon architecture. Nothing is executed during validation. The verified original ZIP receives quarantine metadata and the user explicitly chooses to open it or reveal it in Finder. The user double-clicks install.command and handles any macOS security prompts. Existing settings and the previous-version backup are preserved by the installer. The 1.5 updater does not invoke the independent installation worker; Gatekeeper is never bypassed. No Apple developer certificate is claimed. See the separate signed worker/transaction research below; it is not a 1.5 unattended installation feature.

## 发行清单 / Signed release manifest

Generate the **unsigned** exact-byte JSON from CI-verified portable ZIPs; the tool refuses unsafe archive names, invalid archives, demo/private Mac bundles, version mismatch, and nonpublic icon pixels. Only pass vetted public deliverables. The archive name is versioned and the manifest schema identifies the exact repository and platform.

```sh
python3 scripts/create-update-manifest.py --version 1.5.0 --build 48 \
  --output /staging/update-manifest.json \
  /staging/GPT-Assistant-1.5.0-macOS-arm64.zip \
  /staging/GPT-Assistant-1.5.0-win-x64.zip \
  /staging/GPT-Assistant-1.5.0-win-x64-lite.zip
```

### Schema 1 and Windows editions

Keep `schema` at 1. The `assets` array retains its original one to three unique platforms (`macos-arm64`, `win-x64`, `win-arm64`). Windows 1.5 ships x64 only. Full keeps the canonical `win-x64` name so 1.3 and 1.4 clients can validate every array entry. Omit the final ZIP argument for a release without Lite.

Lite requires Full in the same manifest. Its metadata goes in a single top-level `liteAsset` object outside `assets`. The signature covers both editions, including the extension that older clients ignore.

| `liteAsset` field | Required value |
| --- | --- |
| `platform` | `win-x64-lite` |
| `filename` | `GPT-Assistant-{version}-win-x64-lite.zip` using the root version |
| `version` | Exact root version string |
| `bytes` | ZIP length in bytes, integer from 1 through 524288000 |
| `sha256` | SHA-256 of the original ZIP, 64 lowercase hexadecimal characters |

The generator checks both main PE32+ AMD64 executables and their file and product versions, paths, duplicate entries, ZIP CRCs and nonempty app files. In `GptAssistant.Windows.runtimeconfig.json`, `runtimeOptions.tfm` must be `net10.0`. Both editions declare exactly `Microsoft.NETCore.App` and `Microsoft.WindowsDesktop.App` at 10.0.x. Full uses `includedFrameworks` (for example 10.0.16), with `coreclr.dll`, `hostfxr.dll`, `hostpolicy.dll`, `System.Private.CoreLib.dll`, `PresentationFramework.dll` and `WindowsBase.dll` at the ZIP root. Lite uses `frameworks` (for example 10.0.0) and omits those DLLs.

### Keyless preflight for an independent signer

From the project root, use a reviewed copy of the generator to validate the exact manifest bytes. Validation raises `ValueError` on malformed input, duplicate fields or a schema mismatch.

```python
from pathlib import Path
from runpy import run_path

validate = run_path("scripts/create-update-manifest.py")["validate_manifest"]
raw = Path("/staging/update-manifest.json").read_bytes()
document = validate(raw)
```

This checks structure only. Verify the actual ZIPs with the generator and compare the reviewed version, build, filenames, sizes and hashes before signing. An integrated signer should sign the same validated `raw` bytes. Keep the staged file unchanged for the command-line workflow below.

Sign with an **independent** maintainer-controlled P-256 key using SHA-256 and the standard DER ECDSA signature encoding. Example with a pre-existing protected key:

```sh
openssl dgst -sha256 -sign /protected/maintainer-update-key.pem \
  -out /staging/update-manifest.sig /staging/update-manifest.json
openssl dgst -sha256 -verify /protected/maintainer-update-public.pem \
  -signature /staging/update-manifest.sig /staging/update-manifest.json
```

The release owner has provisioned an independent P-256 signing key on the owner’s device. Only the public uncompressed 65-byte X9.63 point is compiled into the app; the approved SPKI DER SHA-256 fingerprint is `8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5`. The private key is never stored in this repository, application, artifacts, or public source. The release owner controls signing, protected backup, and rotation. A downloaded key or environment override at runtime is never trusted. Do not reuse another project's signing key.

For 1.5 onward, stage exactly six manual Release assets in a clean directory. Include the three installer ZIPs above, a single `SHA256SUMS.txt` computed from those three final ZIPs, `update-manifest.json` and `update-manifest.sig`. The platform-specific `SHA256SUMS.txt` files are intermediate CI outputs. Never package or upload separate native pet ZIPs. Keep the four optional directories under `pets/` in the Mac installer and retain both Windows editions’ artwork. GitHub adds its source archives automatically.

Publish these six files together, only after authorization and after validating the published ZIP bytes. The client verifies the manifest against a pinned key, version, build, exact repository, canonical filename/platform, size, and SHA-256. Network URLs are constructed locally; only GitHub Release storage HTTPS redirects are permitted and bounded streaming stops oversized transfers. Invalid staging is discarded. Signed preparation does not itself execute any package.

## macOS worker / macOS 升级事务

The 1.5 menu has no automatic-install control. “验签下载” performs the public-signature and archive verification and native Apple Silicon/code-signature checks described above, sets quarantine and offers an explicit “打开安装包” action. It neither invokes the worker nor executes scripts, and code-signature validation is not Gatekeeper trust/notarization. The worker implementation and its offline security tests are retained for later separately authorized, system-trusted installations.

1. A separate worker, compiled and code-signed inside the application, is copied to a unique owner-only update staging directory. A uniquely named temporary launchd job is used instead of spawning the worker as a child of the assistant service. The application bundle is verified before copying the worker. No persistent LaunchAgent is written for the worker.
2. The worker verifies the release signature and target version/build independently, copies and hashes the archive again, parses every local and central ZIP entry, checks paths/types/duplicates/local offsets and bounded expanded size, then extracts with system ditto into a fresh private directory and scans the extracted tree for symlinks, hardlinks and unexpected file types.
3. Validate public app identifier, executable, version/build, non-demo/non-private-art flags, native ARM64 architecture, deep code-signature verification and Gatekeeper assessment. No disabling Gatekeeper, modifying quarantine, resigning the downloaded release or untrusted runtime key override. Gatekeeper rejection stops before installation.
4. Validate the installed app and current version/build immediately before invoking the authenticated bundled installer. The installer checks the expected old version again inside its installation lock and preserves settings, paused state and private artwork; stages on the destination filesystem, unloads old service, keeps a versioned backup outside Applications in the owner-only Application Support Backups directory (old bundle suffix .app.backup prevents duplicate app discovery), installs, restarts and rolls back on failures.
5. The temporary job records success/failure and logs, removes the large download and unlocks; it removes its own launchd job after writing the result. A crash during work can leave a lock and stage for inspection. Do not blindly remove a stale lock or backup when a job is active; inspect the worker label and installer recovery output first.

Verified locally: constrained ZIP preflight on actual public development package; signed synthetic transaction in a temporary HOME using actual ditto, ephemeral in-memory P-256 key, fake application and fixture-only installer; signature/hash corruption rejected, installer failures surfaced and transaction staging discarded. Existing installer tests exercise backup, rollback and settings using fake macOS system tools. **Not yet verified:** genuine launchd/Gatekeeper/restart cycle with a notarized release and pinned production key, abrupt system termination recovery, and a signed end-to-end GitHub update. No user installation is modified by these fixtures.

## Windows portable updater / Windows 便携版更新

默认推荐完整版 `GPT-Assistant-{version}-win-x64.zip`，自带运行库。轻量版 `GPT-Assistant-{version}-win-x64-lite.zip` 功能相同，需预装[微软 .NET 10 Desktop Runtime x64](https://dotnet.microsoft.com/zh-cn/download/dotnet/10.0)。仅有普通 .NET Runtime（Core）或 ASP.NET Core Runtime 不够。轻量版不会自动安装运行库。验签更新保持当前版型，缺少轻量包时不会切换到完整版。退出旧程序，将整个 ZIP 解压到新目录，再运行新版。

Full is the default self-contained package. Framework-dependent Lite requires the x64 .NET 10 Desktop Runtime and never installs it automatically. Manual or opt-in daily checks offer an explicit verified download for the running edition only. Lite requires a valid `liteAsset` and never falls back to Full. Both editions verify the signature, filename, byte count and SHA-256. Exit the old program, extract the entire ZIP into a new directory and launch the new executable. Existing settings at `%LOCALAPPDATA%\GPT Assistant\settings.json` remain outside the portable app folder. No updater worker is distributed or invoked; no unattended extraction/replacement, process termination, Authenticode trust claim or SmartScreen/UAC bypass is made. The separate managed-install worker and transaction fixtures are future research, not part of this release.

## Before enabling production automatic installation

- Use the owner-approved signing key for intended releases only; arrange a Gatekeeper-accepted distribution signature/notarization before a future unattended-install feature. 1.5 remains manual installation. No paid account or Apple signing certificate is claimed.
- Validate the independent launchd worker and rollback on a dedicated test installation/VM (never the user's working assistant).
- Windows: obtain appropriate trusted Authenticode-signed app and worker releases, and exercise the independent worker on a dedicated Windows test installation; confirm actual NTFS sharing, system trust evaluation, rollback and startup readiness. Never replace a shared Download directory or launch unsigned files.
- Test signed fixture upgrades, interrupted extraction, invalid signature/hash/size, wrong platform/version, version downgrade, locked files and real restart/rollback on Mac and Windows before opening UI installation controls. Verify GitHub Release publication and live end-to-end update using a dedicated test installation, not the user's active app.

## 本地图标

已明确授权仅本机使用的私有流明 PNG 在升级时独立存于 `~/Library/Application Support/GPT Assistant/Local Artwork/lumen.png`。旧 1.2.0 本地图标如果与公开候选不同，则在安装前做受限 PNG 校验、原子迁移，不覆盖现有独立本地图标，不改变签名后的公开应用。已标记本机私人小蕾米 ICNS 同样独立保留在 Local Artwork 及旧包备份，不修改正式签名包；公开包和签名清单拒绝私人 ICNS。Finder/Launchpad 图标需要私人重建才能维持。公开包、签名清单和源码不包含原游戏图标。未核实权利人公开再分发授权前保持此边界。
