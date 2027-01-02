# RemiMate

一个独立的 macOS / Windows Codex 桌宠辅助工具：在桌宠旁查看额度、任务状态和动画联动。源码与角色素材分开管理；无需修改 Codex/ChatGPT 客户端。

简体中文 · [English](README.en.md)

## 角色与用量卡片动态预览

**小蕾米 · 工作中**

![小蕾米 · 工作中 · 动态用量卡片预览](docs/preview-remielle.gif)

**小白 A · 挥手**

![小白 A · 挥手 · 动态用量卡片预览](docs/preview-xiaobai-a.gif)

**小白 B · 任务完成**

![小白 B · 任务完成 · 动态用量卡片预览](docs/preview-xiaobai-b.gif)

**小白 C · 等待确认**

![小白 C · 等待确认 · 动态用量卡片预览](docs/preview-xiaobai-c.gif)

<sub>每个角色展示一个原有动作的短循环，搭配明暗主题用量卡片；额度和时间均为模拟数据，非真实账号录屏。素材使用限制见 <a href="NOTICE.md">来源与许可声明</a>。</sub>

## 1.3.0 发布候选（尚未发行）

**新名称 RemiMate**（原 GPT Assistant / RemielleUsage）。macOS 的 Finder/应用列表和「关于」使用新显示名称，Windows 托盘、对话框及应用产品名称同步更新。为了兼容 1.2 升级，现有 GitHub 仓库、发行包名称、安装路径、程序内部标识和设置位置保持不变，不需要手动重命名应用。

右键用量卡 → 软件更新，可手动检查或同意每日自动检查 GitHub 正式版。发布验签公钥已配置，发现新版后可选择验签下载、打开 ZIP，再双击 install.command 安装（保留设置、自动备份旧版）。Windows x64 同样支持验签下载，退出旧版后手动解压新 ZIP 并运行新程序（保留原设置）。两个平台均不自动安装或绕过系统安全确认；Windows 发行包不包含独立更新进程。详见 [更新签名及安装说明](docs/UPDATE-SIGNING.md)。升级时保留本机自定义流明图标，不纳入公开包。

## 运行方式

右键用量卡（Windows 也可右键浮动桌宠或托盘）→「运行方式」选择：

- **随 Codex 运行**：仅在经核验的官方桌面 Codex 真正退出后，RemiMate 才随之退出。隐藏、关闭小窗口、最小化、CLI 命令执行不会被当作桌面端退出；无法核验身份时保留运行并提示。
- **独立运行**：Codex 关闭后助手仍运行。Windows 保留独立桌宠/托盘；macOS 原生桌宠由 Codex 提供，宿主关闭时保留 RemiMate 菜单栏入口，可手动查看用量卡，重新打开 Codex 后恢复原生桌宠状态联动。

两个模式互斥，分别保留旧版默认（macOS 随 Codex、Windows 独立）。只控制助手生命周期，不改变任务状态、用量卡触发方式和已选数据授权。Mac 沿用原有 launchd WatchPaths（Codex 数据目录变化触发，不保证每次打开都自动唤醒；未出现可手动恢复），独立模式也可双击已安装应用或运行显示卡片/恢复命令；Windows 随 Codex 退出后，下一次打开 Codex 时须手动启动助手（原已启用的登录启动设置不变）。不新增开机启动、常驻保活或后台自启动服务。

## 功能

- 两档额度卡片：5 小时及 7 天余量、倒计时、当地重置时刻、独立配色、重置预估和失败退避。
- 本地任务联动：工作、检查、等待确认、完成、取消等状态；在授权本地任务状态后自动联动；小蕾米与小白两类卡片风格，小白 A/B/C 的动画仍可精确匹配。
- 自选用量卡弹出方式：任务完成、点击桌宠、按时间间隔，可独立开启、同时选择。支持 5 秒自动关闭及自动避让。
- 可选联网查询：通过本机官方签名 Codex CLI 的只读额度接口获取账户数据，不发起 AI 任务或消耗重置次数。
- 联网额度、本地任务状态和消息避让独立授权、默认关闭；点击联动在对应触发项中授权。Mac 启用消息避让时，系统录屏授权未生效、捕获帧缺失/过期、窗口切换等不确定情况均采用保守侧边或安全位置，只有确认当前窗口无头顶消息才回到顶部；同一设置项会提示待系统授权。

## 系统兼容性

- **macOS 15+（Apple silicon）**：原生 Codex v2 桌宠与 AppKit 辅助程序，1.0.0 已在 Apple 芯片的 macOS 27.3.1 执行离线回归；Intel 芯片的 Mac 尚未验证，也不提供 Intel 安装包。
- **Windows 10/11 x64**：原生 WPF 独立浮动助手，1.0.0 已在实际 Windows x64、Microsoft Store Codex 验证启动、额度查询、任务事件及卡片显示。
- **Windows 10/11 ARM64**：Windows ARM64 CI 编译、核心测试、离线界面和打包通过，尚未进行实体设备使用测试，保留源码与 CI，本版暂不提供 ARM64 预编译包。

Windows 可独立显示助手，不依赖 Codex 原生宠物加载。可选的原生宠物校准受宿主版本、DPI 和权限影响，不承诺所有客户端版本均可用。本项目非 OpenAI 官方项目。

## 下载

前往 [GitHub Releases](https://github.com/kevin1996x/GPT-Assistant/releases/latest)：

- `GPT-Assistant-1.3.0-macOS-arm64.zip`：Mac 辅助程序及四角色图集，包含可选原生桌宠目录。
- `GPT-Assistant-1.3.0-win-x64.zip`：Windows x64 独立程序（Intel / AMD）。
- `remielle-codex-v2.zip`、`xiaobai-a.zip`、`xiaobai-b.zip`、`xiaobai-c.zip`：四款 Codex v2 原生桌宠资源。
- `SHA256SUMS.txt`：下载完整性校验。

## macOS 安装与使用

### 一键安装或升级

解压 Mac 安装 ZIP，保持 Codex 正常运行，双击 `install.command` 即可安装或升级。程序会核验新包、备份旧程序并保留原来的设置和用户级启动项，无需管理员权限。已有原生桌宠不会重复导入或覆盖；新用户可将安装包 `pets/` 中所选桌宠的整个角色目录复制到 `~/.codex/pets/`，再到 Codex「设置 → 宠物」选择。

安装后右键用量卡：在「匹配桌宠」选择小蕾米或小白组中的实际角色（同组小白共享配色）；在「数据与隐私」按需开启联网额度、本地任务状态。任务动作自动联动，无独立开关。「用量卡弹出方式 → 点击桌宠时」首次开启时单独取得鼠标授权；关闭该项立即停止全局鼠标联动。「数据与隐私 → 消息避让（屏幕检测）」需独立授权。卡片约 5 秒自动关闭。

如果 Codex 还没运行，先打开再使用 `show-card.command` 手动显示卡片。暂停/恢复仍可使用 `stop.command` / `resume.command`，升级、备份和卸载见 [安装指南](docs/INSTALL.md)。

**安全提醒：** 本版采用 ad-hoc 签名，未经 Apple 公证。仅在核验官方 Release 来源和 SHA-256、理解风险后按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 允许单个可信应用；不要关闭 Gatekeeper 或 SIP。若提示恶意软件、损坏或组织策略阻止，请停止使用。

### 从源码构建

需要 Xcode Command Line Tools 或 Xcode（Swift 6 工具链、Swift 5 语言模式）、Python 3 和已登录的 macOS 图形会话。

```bash
bash scripts/build.sh --assets assets/assistant
bash scripts/install.sh
```

默认 `bash scripts/build.sh` 仍构建独立几何测试版，仅允许运行离线 `--test`。完整联动版使用 [图集目录](assets/assistant/) 或按 [资产格式](docs/ASSETS.md) 自行提供资源。

## Windows 安装与使用

1. 下载 Windows x64 ZIP，完整解压至独立目录，双击 `GptAssistant.Windows.exe`。独立桌宠默认显示，也可从系统托盘操作；无需另装 .NET。
2. 点击角色或托盘图标显示用量卡。右键选择桌宠匹配、明暗主题和弹卡方式；任务动画随本地会话授权自动启用；可拖动独立桌宠，卡片约 5 秒收起。
3. 在右键菜单中按需开启「本地会话日志」和「在线只读额度」。先执行一次本地 Codex 任务以生成会话目录；在线额度可自动识别并核验微软商店版官方 Codex CLI。涉及个人数据的权限均默认关闭；原生桌宠和屏幕设置放在高级入口。
4. 如需与原生桌宠联动，可选用窗口校准；若宿主不支持或未授权，仍可使用独立浮动助手和手动卡片。

Windows 开发者签名（Authenticode）尚未配置；只从本仓库 Release 获取，并先核对 SHA-256。不要关闭 SmartScreen、UAC 或防护软件。详细步骤见 [Windows 使用指南](Windows/README.md)。

## 用量卡弹出方式

在用量卡右键菜单（Windows 也可通过托盘）选择「用量卡弹出方式」：

| 选项 | 默认 | 效果 |
| --- | --- | --- |
| 任务完成时 | 开启 | 已授权本地会话监听时，检测到本地任务完成后自动显示 |
| 点击桌宠时 | 独立桌宠开启；原生桌宠需授权 | 选择此项时按需征询全局鼠标授权，取消后停止监听 |
| 按时间间隔 | 关闭 | 按 5 / 10 / 15 / 30 / 60 分钟或自定义 1–1440 分钟显示，默认间隔 15 分钟 |

三项可独立切换，任务完成和定时可以同时开启。关闭所有选项后，仍可用 Mac 的 `show-card.command` 或 Windows 托盘手动显示。短时间重复触发会合并，睡眠期间不补弹。任务完成时即使关闭弹卡，已授权的额度刷新仍会触发；联网刷新合并并以约 60 秒限频，失败按退避策略重试，未授权不会联网。

## 使用与隐私

四种访问范围仍保持独立授权，菜单已精简；以下为具体访问范围：

| 可选授权 | 访问范围 |
| --- | --- |
| 本地会话 | 只在启用后读取本机会话日志的有界片段，其中可能包含正文；提取任务状态和历史额度，正文不保存或上传。历史数据不保证属于当前登录账户。 |
| 联网额度 | 通过核验签名的本机 Codex CLI 请求只读额度；需联网，不直接读取登录令牌。最近一次成功查询不等于实时数据。 |
| 鼠标联动 | 被动监听左键按下、拖动与松开，判定桌宠窗口命中；不拦截鼠标、不监听键盘、不保存点击。 |
| 屏幕检测 | 独立授权后，macOS 在系统权限允许时检测已核验桌宠窗口局部透明度；Windows 仅对已校准窗口局部客户端区域采样少量像素。用于消息避让，不保存或上传图像、不采集声音。 |

可以随时关闭各项功能；屏幕权限也可从系统设置撤销。未授权的功能不可用，卡片仍可通过手动入口打开。宏观窗口位置依赖现有布局，其他进程也可能触发同一桌面会话内的本地显示通知，非身份认证边界。详见 [隐私与发布说明](docs/SECURITY.md)。

## 测试与二次开发

- `Sources/`：macOS AppKit 页面、任务状态、额度解析与查询、局部屏幕检测。
- `Windows/`：WPF Windows 助手、跨平台核心逻辑和实机/CI 测试。
- `Tests/`：额度/复位、任务状态、文件安全、透明度、原有角色测试。
- `scripts/`：构建、离线自测、原创几何 fixture、可选用户级安装。
- `docs/`：安装、资产输入、隐私、发布边界。

仅运行 `bash scripts/test.sh` 即可使用隔离 fixture 进行回归；不要将真实账户日志、凭据、个人素材或构建产物提交到仓库。Windows 使用 .NET 10 SDK，可从 [Windows 使用指南](Windows/README.md) 执行构建及自测。核心实机验收与未验证范围见 [macOS 验收记录](docs/VALIDATION.md)、[Windows 验收记录](Windows/docs/VALIDATION.md)。

## 许可、素材来源与致谢

**原创代码：** [PolyForm Noncommercial License 1.0.0](LICENSE)，允许遵照条款非商业使用、修改和共享；商业用途需另行授权。它是非商业源码许可，不是 MIT，也不覆盖第三方素材。

**开发灵感与致谢：** 小蕾米桌宠辅助功能的开发想法来自 [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet)。感谢原作者的桌宠创意与资源整理。RemiMate（原 GPT Assistant）并非该仓库的代码分叉；额度查询、任务状态联动、AppKit 气泡、鼠标交互、权限控制等辅助功能和程序代码均独立重新开发。两者遵循共同的 Codex v2 桌宠资源格式，不意味着继承其软件代码。

**小蕾米素材来源：** 参考 [HanaAyane / 小蕾米](https://github.com/HanaAyane/remielle-codex-pet)；上游动作来自米哈游 HTML 活动页面的 GIF，经整理、逐帧编辑及 AI 辅助重绘而形成衍生图集。原始素材、角色及视觉权利归米哈游及相关权利人；AI 重绘不转移这些权利。请遵守上游 [素材使用说明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) 与 [版权声明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md)。素材仅供非商业学习、展示及同人交流；禁止商业使用，须保留来源及原权利人声明。

**小白素材来源：** 本地造型参考用户提供的图片及 [風-隐的白龙娘桌宠视频](https://www.bilibili.com/video/BV1vwJ16MEQ5/)，原画与角色权利归相关权利人，衍生资源仅供非商业使用。

代码和美术是不同权利范围。请阅读 [来源与许可声明](NOTICE.md)；角色与图集不适用代码许可证；公开发行版的原游戏图标已替换为原创几何图标。有权使用自有本地 PNG 的用户可用 `--assets 路径 --private-lumen 本地PNG路径` 构建个人版本，勿未经许可分发。感谢相关作者与原权利人，项目与 OpenAI、米哈游及素材作者不存在官方关联、不暗示授权。
