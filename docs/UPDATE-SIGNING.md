# 1.3 软件更新开发说明 / Update development

本分支是 **1.3.0 发布候选，非正式发布**。用量卡右键「软件更新」：
- 检查更新：只读取官方 GitHub stable release 版本号，手动显示结果。
- 自动检查更新：默认关闭；明确同意后，每日最多一次后台检查，在检查更新菜单显示新版本。关闭即撤销后台检查；此授权不等于自动下载或安装。
- GitHub API 无需账户登录。不上传 Codex 会话、账户、额度、设备标识，不使用绑定账户的 Cookie/凭据。

**1.3 macOS release candidate: signed manual download only.** The independent public verification key is pinned. When the user chooses “验签下载”, the app authenticates the release manifest, verifies the exact archive size and SHA-256, checks the canonical archive layout, then extracts a private temporary validation copy to check application metadata, code signature and Apple Silicon architecture. Nothing is executed during validation. The verified original ZIP receives quarantine metadata and the user explicitly chooses to open it or reveal it in Finder. The user double-clicks install.command and handles any macOS security prompts. Existing settings and the previous-version backup are preserved by the installer. The 1.3 updater does not invoke the independent installation worker; Gatekeeper is never bypassed. No Apple developer certificate is claimed. See the separate signed worker/transaction research below; it is not a 1.3 unattended installation feature.

## 发行清单 / Signed release manifest

Generate the **unsigned** exact-byte JSON from CI-verified portable ZIPs; the tool refuses unsafe archive names, invalid archives, demo/private Mac bundles, version mismatch, and nonpublic icon pixels. Only pass vetted public deliverables. The archive name is versioned and the manifest schema identifies the exact repository and platform.

```sh
python3 scripts/create-update-manifest.py --version 1.3.0 --build 28 \
  --output /staging/update-manifest.json \
  /staging/GPT-Assistant-1.3.0-macOS-arm64.zip \
  /staging/GPT-Assistant-1.3.0-win-x64.zip
```

1.3 Windows releases target x64 only; the public manual ZIP contains the main PE32+ AMD64 executable (matching file/product semantic version), with no Updater directory or automatic-install worker. The macOS bundle and independent worker are validated as described below. Keep the exact JSON bytes (do not reformat after signing). Sign with an **independent** maintainer-controlled P-256 key using SHA-256 and the standard DER ECDSA signature encoding. Example with a pre-existing protected key:

```sh
openssl dgst -sha256 -sign /protected/maintainer-update-key.pem \
  -out /staging/update-manifest.sig /staging/update-manifest.json
openssl dgst -sha256 -verify /protected/maintainer-update-public.pem \
  -signature /staging/update-manifest.sig /staging/update-manifest.json
```

The release owner has provisioned an independent P-256 signing key on the owner’s device. Only the public uncompressed 65-byte X9.63 point is compiled into the app; the approved SPKI DER SHA-256 fingerprint is `8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5`. The private key is never stored in this repository, application, artifacts, or public source. The release owner controls signing, protected backup, and rotation. A downloaded key or environment override at runtime is never trusted. Do not reuse another project's signing key.

Publish the stable ZIP and exact signed JSON/signature as matching Release assets, only after authorization and after validating the published ZIP bytes. The client verifies the manifest against a pinned key, version, build, exact repository, canonical filename/platform, size, and SHA-256. Network URLs are constructed locally; only GitHub Release storage HTTPS redirects are permitted and bounded streaming stops oversized transfers. Invalid staging is discarded. Signed preparation does not itself execute any package.

## macOS worker / macOS 升级事务

The 1.3 menu has no automatic-install control. “验签下载” performs the public-signature and archive verification and native Apple Silicon/code-signature checks described above, sets quarantine and offers an explicit “打开安装包” action. It neither invokes the worker nor executes scripts, and code-signature validation is not Gatekeeper trust/notarization. The worker implementation and its offline security tests are retained for later separately authorized, system-trusted installations.

1. A separate worker, compiled and code-signed inside the application, is copied to a unique owner-only update staging directory. A uniquely named temporary launchd job is used instead of spawning the worker as a child of the assistant service. The application bundle is verified before copying the worker. No persistent LaunchAgent is written for the worker.
2. The worker verifies the release signature and target version/build independently, copies and hashes the archive again, parses every local and central ZIP entry, checks paths/types/duplicates/local offsets and bounded expanded size, then extracts with system ditto into a fresh private directory and scans the extracted tree for symlinks, hardlinks and unexpected file types.
3. Validate public app identifier, executable, version/build, non-demo/non-private-art flags, native ARM64 architecture, deep code-signature verification and Gatekeeper assessment. No disabling Gatekeeper, modifying quarantine, resigning the downloaded release or untrusted runtime key override. Gatekeeper rejection stops before installation.
4. Validate the installed app and current version/build immediately before invoking the authenticated bundled installer. The installer checks the expected old version again inside its installation lock and preserves settings, paused state and private artwork; stages on the destination filesystem, unloads old service, keeps a versioned backup outside Applications in the owner-only Application Support Backups directory (old bundle suffix .app.backup prevents duplicate app discovery), installs, restarts and rolls back on failures.
5. The temporary job records success/failure and logs, removes the large download and unlocks; it removes its own launchd job after writing the result. A crash during work can leave a lock and stage for inspection. Do not blindly remove a stale lock or backup when a job is active; inspect the worker label and installer recovery output first.

Verified locally: constrained ZIP preflight on actual public development package; signed synthetic transaction in a temporary HOME using actual ditto, ephemeral in-memory P-256 key, fake application and fixture-only installer; signature/hash corruption rejected, installer failures surfaced and transaction staging discarded. Existing installer tests exercise backup, rollback and settings using fake macOS system tools. **Not yet verified:** genuine launchd/Gatekeeper/restart cycle with a notarized release and pinned production key, abrupt system termination recovery, and a signed end-to-end GitHub update. No user installation is modified by these fixtures.

## Windows portable updater / Windows 便携版更新

1.3 Windows x64 permits manual checking, opt-in automatic checking, and explicit signed download. It verifies the independent release signature, canonical platform and archive byte size/SHA-256. The user opens the downloaded package, exits the old program, extracts it manually and launches the new executable; existing settings at `%LOCALAPPDATA%\GPT Assistant\settings.json` remain outside the portable app folder. No updater worker is distributed or invoked; no unattended extraction/replacement, process termination, Authenticode trust claim or SmartScreen/UAC bypass is made. The separate managed-install worker and transaction fixtures are future research, not part of this release.

## Before enabling production automatic installation

- Use the owner-approved signing key for intended releases only; arrange a Gatekeeper-accepted distribution signature/notarization before a future unattended-install feature. 1.3 remains manual installation. No paid account or Apple signing certificate is claimed.
- Validate the independent launchd worker and rollback on a dedicated test installation/VM (never the user's working assistant).
- Windows: obtain appropriate trusted Authenticode-signed app and worker releases, and exercise the independent worker on a dedicated Windows test installation; confirm actual NTFS sharing, system trust evaluation, rollback and startup readiness. Never replace a shared Download directory or launch unsigned files.
- Test signed fixture upgrades, interrupted extraction, invalid signature/hash/size, wrong platform/version, version downgrade, locked files and real restart/rollback on Mac and Windows before opening UI installation controls. Verify GitHub Release publication and live end-to-end update using a dedicated test installation, not the user's active app.

## 本地图标

已明确授权仅本机使用的私有流明 PNG 在升级时独立存于 `~/Library/Application Support/GPT Assistant/Local Artwork/lumen.png`。旧 1.2.0 本地图标如果与公开候选不同，则在安装前做受限 PNG 校验、原子迁移，不覆盖现有独立本地图标，不改变签名后的公开应用。已标记本机私人小蕾米 ICNS 同样独立保留在 Local Artwork 及旧包备份，不修改正式签名包；公开包和签名清单拒绝私人 ICNS。Finder/Launchpad 图标需要私人重建才能维持。公开包、签名清单和源码不包含原游戏图标。未核实权利人公开再分发授权前保持此边界。
