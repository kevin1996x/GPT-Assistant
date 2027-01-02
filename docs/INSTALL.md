# 安装、升级与卸载 / Installation, upgrade and removal

## macOS：只需一步

下载对应的 macOS 发布包并解压，双击 **install.command**。首次安装和升级用同一入口，无需管理员密码，也不必手动退出、移走或恢复旧助手。如果 Codex 已打开，安装完成后自动请求显示一次用量卡；否则先打开 Codex，需要时双击 `scripts/show-card.command`。不会从下载目录启动第二个助手。

桌宠请在 Codex 客户端选择已有角色。如果尚未导入所需桌宠，可按发布包或 [桌宠指南](../pets/README.md) 导入一次；安装/升级不会替换 `~/.codex/pets`，不会新增或覆盖同名角色，也不会修改云端记录。

- 安装程序核验 Bundle ID、版本及本地代码签名，拒绝降级、无效包或其他程序的启动规则。
- 按用户安装到 `~/Applications/RemielleUsage.app`，使用用户级 LaunchAgent。升级自动备份旧助手至 `~/Library/Application Support/GPT Assistant/Backups/`；旧包以 `RemielleUsage.app.backup` 后缀存放，避免 Launchpad 重复显示；失败自动尝试回滚。
- 保留已有用户设置、隐私选择和暂停状态，不自动申请权限，也不修改 Codex 配置。首次安装的各项隐私权限遵循应用安全默认值。如旧版处于暂停状态，请在需要时运行 `scripts/resume.command`。
- 本地临时界面/程序签名不代表 Apple 公证，也不证明文件发布来源。仅从项目的正式发布页面获取文件并核对发布校验值。若系统阻拦，请核实来源后参阅 Apple 官方说明，不要关闭 Gatekeeper/SIP。

卸载：运行 `scripts/stop.command`，确认进程结束后，可移除仅属于本助手的 `~/Applications/RemielleUsage.app` 和 `~/Library/LaunchAgents/local.remielle.usage.plist.disabled`。按需在系统设置撤销授权。桌宠和原设置不会自动删除。

开发者：从源码构建前运行 `bash scripts/build.sh --assets assets/assistant`，然后使用 `bash scripts/install.sh`。默认离线演示包不可安装。运行 `python3 Tests/InstallScriptTests.py` 检验隔离安装事务；真实 Mac 上还需验证窗口、授权与撤销、launchd 生命周期及回滚。

当前 macOS 正式包面向 Apple Silicon (ARM64)，Intel Mac 未验证；Windows x64 见 [Windows 使用指南](../Windows/README.md)，Windows ARM64 仅保留源码与 CI。

## macOS: one step

Download and extract the macOS release archive, then double-click **install.command** for either a fresh installation or an upgrade. No administrator password or manual replacement is required. With Codex running, the installer requests the usage card once; otherwise open Codex and double-click `scripts/show-card.command` when needed.

Existing preferences, privacy choices and paused state are kept. Install/upgrade never imports, overwrites or creates native pet records; use the [pet guide](../pets/README.md) to import a missing pet separately. Upgrades preserve a copy of the previous app under `~/Library/Application Support/GPT Assistant/Backups/` using the non-application suffix `RemielleUsage.app.backup` to avoid duplicate Launchpad entries, and attempt rollback if installation fails. Local code signing verifies integrity, not publisher identity or Apple notarization. Obtain packages from the project release page and check the published checksum.

To uninstall, run `scripts/stop.command`, confirm the helper has stopped, then remove its app and disabled launch rule described above. Native pets remain untouched. For source builds and isolated installer regression tests, see the commands above.

### 私人应用图标 / Private application icon

仅本地已有合法使用素材，可按需将 ICNS 传给私人构建：

```sh
bash scripts/build.sh --assets assets/assistant --private-app-icon /private/path/Remielle-AppIcon.icns
```

为防止开发副本被 macOS 误当作已安装应用，生产标识的本地构建和签名暂存均使用非应用后缀，输出以 `build/private/RemielleUsage.app.backup` 保留；安装脚本会验证并恢复实际应用后缀，公开包也只交付 ZIP。该构建使用私人图标标记，禁止公开打包或签名清单生成。升级会把已标记私人图标原样保留在 `~/Library/Application Support/GPT Assistant/Local Artwork/Remielle-AppIcon.icns` 及旧包备份，不修改新的签名应用。Finder/Launchpad 静态图标若需保持，须使用私人重建的 App；正式签名更新本身不会修改 bundle 来套用私人图标。

The optional private ICNS flag is for local artwork only. Public packaging rejects it. Upgrades retain the existing icon bytes outside the signed bundle and in the complete backup; keeping the custom Finder/Launchpad icon requires a separately rebuilt private app.

### 1.3 名称兼容 / 1.3 name compatibility

Finder 的本地化名称、应用列表和「关于」显示 RemiMate。原始 Info.plist 名称与实际 `RemielleUsage.app` 文件名匹配，由本地化 InfoPlist.strings 覆盖；安装程序、旧服务标识和设置路径完全不变。不要手动重命名已安装 App。

RemiMate is the localized display name; the physical bundle remains `RemielleUsage.app`. This preserves existing launch rules, settings, permissions, public release asset names, and update compatibility.

### 运行方式 / Run mode

macOS 默认「随 Codex 运行」。在用量卡右键菜单切换「独立运行」后，Codex 关闭时保留 RemiMate 菜单栏及手动卡片入口，原生桌宠由 Codex 自己提供，宿主重新开启后恢复原联动。独立模式可手动打开已安装应用或使用 `scripts/show-card.command` / `scripts/resume.command`，现有 launchd WatchPaths 规则不变（只在数据路径发生变化时触发，不能保证每次重开 Codex 都自动唤醒；未出现可手动启动/恢复），不新增开机自启动；若明确停用服务，请使用 `scripts/stop.command`。随 Codex 模式在签名核验后的宿主退出时才退出；如果首次没有 Codex，它保持旧版不常驻行为，先打开 Codex 再切换。

Windows 默认独立运行。随 Codex 模式仅追踪通过官方签名/Store 身份验证的 GUI 桌面进程，在真正退出后关闭助手；若身份未知或未曾发现可验证宿主，则保留运行并提示。退出后重新打开 Codex 时需要手动启动 RemiMate（除原先由用户启用的登录启动外，无额外启动服务）。

macOS independent mode keeps a menu-bar/card entry without the Codex-owned native pet. The existing launchd rule is retained; the show-card/resume commands and explicit app launch work with this mode. Windows follow mode observes verified GUI desktop processes without relying on window size or visibility; after exiting, restart the helper manually. Neither choice changes data consent or installs a new startup service.

### macOS 消息避让 / Message avoidance

已开启消息避让时，系统录屏未授予/被撤销、尚未收到有效窗口帧、帧陈旧或窗口/进程切换，均采用保守侧边布局；窄屏无安全位置时不遮住原生消息，仍刷新额度。只有当前已核验窗口的近期明确空白帧才可回到头顶。菜单「消息避让（待系统授权）」提示系统权限未生效，用户可按需再次授权；不会自动申请或扩大采屏。关闭消息避让后恢复普通布局，并停止该检测。

With message avoidance enabled, missing/revoked system screen-recording permission, absent/stale/invalid frames or a changed verified window/process use conservative side/safe placement. If no safe geometry exists, the card does not cover the native message; quota refresh continues. Only a recent explicit empty sample from the current verified window permits top placement. The existing setting indicates pending system authorization; no automatic permission request or wider capture is added.
