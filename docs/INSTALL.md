# 安装、升级与卸载 / Installation, upgrade and removal

## macOS：只需一步

下载对应的 macOS 发布包并解压，双击 **install.command**。首次安装和升级用同一入口，无需管理员密码，也不必手动退出、移走或恢复旧助手。如果 Codex 已打开，安装完成后自动请求显示一次用量卡；否则先打开 Codex，需要时双击 `scripts/show-card.command`。不会从下载目录启动第二个助手。

桌宠请在 Codex 客户端选择已有角色。如果尚未导入所需桌宠，可按发布包或 [桌宠指南](../pets/README.md) 导入一次；安装/升级不会替换 `~/.codex/pets`，不会新增或覆盖同名角色，也不会修改云端记录。

- 安装程序核验 Bundle ID、版本及本地代码签名，拒绝降级、无效包或其他程序的启动规则。
- 按用户安装到 `~/Applications/RemielleUsage.app`，使用用户级 LaunchAgent。升级自动备份旧助手至 `~/Applications/GPT Assistant Backups/`；失败自动尝试回滚。
- 保留已有用户设置、隐私选择和暂停状态，不自动申请权限，也不修改 Codex 配置。首次安装的各项隐私权限遵循应用安全默认值。如旧版处于暂停状态，请在需要时运行 `scripts/resume.command`。
- 本地临时界面/程序签名不代表 Apple 公证，也不证明文件发布来源。仅从项目的正式发布页面获取文件并核对发布校验值。若系统阻拦，请核实来源后参阅 Apple 官方说明，不要关闭 Gatekeeper/SIP。

卸载：运行 `scripts/stop.command`，确认进程结束后，可移除仅属于本助手的 `~/Applications/RemielleUsage.app` 和 `~/Library/LaunchAgents/local.remielle.usage.plist.disabled`。按需在系统设置撤销授权。桌宠和原设置不会自动删除。

开发者：从源码构建前运行 `bash scripts/build.sh --assets assets/assistant`，然后使用 `bash scripts/install.sh`。默认离线演示包不可安装。运行 `python3 Tests/InstallScriptTests.py` 检验隔离安装事务；真实 Mac 上还需验证窗口、授权与撤销、launchd 生命周期及回滚。

当前 macOS 正式包面向 Apple Silicon (ARM64)，Intel Mac 未验证；Windows x64 见 [Windows 使用指南](../Windows/README.md)，Windows ARM64 仅保留源码与 CI。

## macOS: one step

Download and extract the macOS release archive, then double-click **install.command** for either a fresh installation or an upgrade. No administrator password or manual replacement is required. With Codex running, the installer requests the usage card once; otherwise open Codex and double-click `scripts/show-card.command` when needed.

Existing preferences, privacy choices and paused state are kept. Install/upgrade never imports, overwrites or creates native pet records; use the [pet guide](../pets/README.md) to import a missing pet separately. Upgrades preserve a copy of the previous app under `~/Applications/GPT Assistant Backups/` and attempt rollback if installation fails. Local code signing verifies integrity, not publisher identity or Apple notarization. Obtain packages from the project release page and check the published checksum.

To uninstall, run `scripts/stop.command`, confirm the helper has stopped, then remove its app and disabled launch rule described above. Native pets remain untouched. For source builds and isolated installer regression tests, see the commands above.
