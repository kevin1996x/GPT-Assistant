# 发布前验证 / Release readiness

2027-01-01 · Apple silicon，macOS 27.3.1 开发环境，Swift 5 语言模式。以下均为离线或模拟测试，不是所有设备的兼容承诺。

| 检查 | 结果 |
| --- | --- |
| 本地完整四角色原内部 1.19（构建 23）回归 | 通过；任务开始/等待/完成/失败/取消、并发、去重、重置、配色、鼠标点击/拖动/长按、图集与预览。通过预解压最新 ZIP 解决原测试入口的展开目录缺失问题。 |
| 三套小白预览 | 无头 Chrome：30 组动作、16 向视线、变速、切换、键盘、连播、损坏资源恢复、8 种宽度；通过。 |
| 原生宠物包 | 四个 ZIP 完整性通过；各图集 74 有效格、14 空格及 16 向视线。 |
| AppKit 模拟窗口 | 16,170 个底边位置；四角色、五秒收起、边界、双栏、两档重置与真实定时器、FSEvents 等通过。 |
| 公开代码候选 | 四项隐私授权默认关闭，撤销、取消 CLI 调用、有界文件读取，越界、符号链接、FIFO、硬链接等测试通过。原创几何 demo 单元及 AppKit 离线回归通过。 |
| 私有资源输入 | 原本地资源仅在隔离工作目录构建，通过 ad-hoc 签名及新代码 AppKit 模拟回归；离线验证使用本地原角色资源，未操作真实安装。 |

测试入口：`bash scripts/test.sh`，已在独立 demo bundle 运行并以退出码 0 完成。测试不读取真实 Codex 会话或账户、不安装或启动正式服务、不改变当前宠物。

仍需实际设备验证：新授权的系统权限、已登录账号的实时额度 RPC、真实 Codex 客户端窗口匹配与缩放、launchd 安装/升级/卸载。未公证。素材来源和非商业约束另见 NOTICE.md，测试不构成版权法律意见。Mac 0.9.0 的历史内部构建号为 23，统一 1.0.0 构建 24。Windows x64 已完成实机核心验收，ARM64 通过 Windows CI；见 [独立 Windows 验收记录](../Windows/docs/VALIDATION.md)。

This record is a focused review and regression check, not proof of complete security or all-device compatibility.
