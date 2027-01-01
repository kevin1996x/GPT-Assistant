# 安装、升级与卸载

首次实验请先运行仓库的离线演示和隐私检查。真正安装依赖自己有权使用的角色资源与 Codex 桌面客户端。

- 构建私有版本后手动执行 scripts/install.sh。脚本在用户应用目录和 LaunchAgents 下创建固定路径，拒绝覆盖现有应用、启用或禁用的规则，失败则回滚新创建项。无需 sudo。
- 执行 scripts/resume.command 后客户端运行期间助手可常驻。scripts/show-card.command 请求当前助手显示卡片；不要从 Downloads 直接运行实体助手以免双监听。
- 升级前关闭旧程序，先运行 scripts/stop.command，再将旧 `~/Applications/RemielleUsage.app` 移到独立备份目录。检查新包（相同 Bundle ID 和必要资源）后手动复制回原位置，再执行恢复脚本。不要同时运行两个版本。
- 卸载时先停用，确认进程结束后，移除仅属于该助手的 App 和 `~/Library/LaunchAgents/local.remielle.usage.plist.disabled`，按需在 macOS 设置撤销屏幕权限。原生桌宠保留或由客户端另行管理。
- 本地签名不等于 Apple 公证。若出现系统安全警告，请核实来源并阅读 Apple 官方说明，不要关闭 Gatekeeper/SIP。仅允许单应用例外且自担风险。

正式发行前应在目标设备验证客户端窗口、账户切换、真实授权与撤销、launchd 生命周期及升级回滚；离线测试不替代这些验证。
