# GPT Assistant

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

## 功能

- 两档额度卡片：5 小时及 7 天余量、倒计时、当地重置时刻、独立配色、重置预估和失败退避。
- 本地任务联动：工作、检查、等待确认、完成、取消等状态；四角色样式可手动匹配，支持亮暗主题。
- 自选用量卡弹出方式：任务完成、点击桌宠、按时间间隔，可独立开启、同时选择。支持 5 秒自动关闭及自动避让。
- 可选联网查询：通过本机官方签名 Codex CLI 的只读额度接口获取账户数据，不发起 AI 任务或消耗重置次数。
- 四项隐私开关独立、默认关闭；开启前明确说明访问范围。

## 系统兼容性

- **macOS 15+（Apple silicon）**：原生 Codex v2 桌宠与 AppKit 辅助程序，1.0.0 已在 Apple 芯片的 macOS 27.3.1 执行离线回归；Intel 芯片的 Mac 尚未验证，也不提供 Intel 安装包。
- **Windows 10/11 x64**：原生 WPF 独立浮动助手，1.0.0 已在实际 Windows x64、Microsoft Store Codex 验证启动、额度查询、任务事件及卡片显示。
- **Windows 10/11 ARM64**：Windows ARM64 CI 编译、核心测试、离线界面和打包通过，尚未进行实体设备使用测试，保留源码与 CI，本版暂不提供 ARM64 预编译包。

Windows 可独立显示助手，不依赖 Codex 原生宠物加载。可选的原生宠物校准受宿主版本、DPI 和权限影响，不承诺所有客户端版本均可用。本项目非 OpenAI 官方项目。

## 下载

前往 [GitHub Releases](https://github.com/kevin1996x/GPT-Assistant/releases/latest)：

- `GPT-Assistant-1.1.0-macOS-arm64.zip`：Mac 辅助程序及四角色图集。
- `GPT-Assistant-1.1.0-win-x64.zip`：Windows x64 独立程序（Intel / AMD）。
- `remielle-codex-v2.zip`、`xiaobai-a.zip`、`xiaobai-b.zip`、`xiaobai-c.zip`：四款 Codex v2 原生桌宠资源。
- `SHA256SUMS.txt`：下载完整性校验。

## macOS 安装与使用

### 1. 安装原生桌宠

解压所选桌宠 ZIP，找到直接包含 `pet.json` 与 `spritesheet.webp` 的角色目录。在 Finder 按 ⇧⌘G 前往 `~/.codex/pets/`（不存在则创建），将**整个角色目录**放入其中。已有同名目录请先备份，勿直接覆盖或移除其他桌宠。四款均可共存。

打开 Codex 桌面端，在「设置 → 宠物」刷新并选择对应角色。仅使用原生桌宠不需运行辅助程序。仓库内也提供 [原生桌宠图集](pets/)。

### 2. 安装辅助程序

解压 `GPT-Assistant-1.1.0-macOS-arm64.zip`，首次安装在解压目录中双击 `install.command`；也可在终端进入解压目录执行：

```bash
bash scripts/install.sh
bash scripts/resume.command
bash scripts/show-card.command
```

先保持 Codex 正常运行，再执行恢复、显示卡片。安装到 `~/Applications/RemielleUsage.app`，启动规则为当前用户级 LaunchAgent，不需要管理员权限，不覆盖旧安装。已有相同应用/启动项时请按 [升级与卸载指南](docs/INSTALL.md) 备份和升级。

**安全提醒：** 本版采用 ad-hoc 签名，未经 Apple 公证。仅在核验官方 Release 来源和 SHA-256、理解风险后按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 允许单个可信应用；不要关闭 Gatekeeper 或 SIP。若提示恶意软件、损坏或组织策略阻止，请停止使用。

### 3. 开始使用

1. 双击 `show-card.command`（或执行上述命令）显示用量卡。
2. 在卡片上右键，选择「匹配桌宠」，与 Codex 当前显示的角色保持一致。
3. 在「隐私与功能授权」中按需启用本地会话、在线额度、左键点击和屏幕检测。四项默认关闭；如需消息自动避让，再单独授予系统屏幕录制权限。
4. 右键选择明暗主题、任务联动及「用量卡弹出方式」。卡片显示约 5 秒后收起；可随时关闭敏感功能。
5. 暂停助手使用 `stop.command`，恢复使用 `resume.command`。切换角色时重新匹配即可。

### 从源码构建

需要 Xcode Command Line Tools 或 Xcode（Swift 6 工具链、Swift 5 语言模式）、Python 3 和已登录的 macOS 图形会话。

```bash
bash scripts/build.sh --assets assets/assistant
bash scripts/install.sh
```

默认 `bash scripts/build.sh` 仍构建独立几何测试版，仅允许运行离线 `--test`。完整联动版使用 [图集目录](assets/assistant/) 或按 [资产格式](docs/ASSETS.md) 自行提供资源。

## Windows 安装与使用

1. 下载 Windows x64 ZIP，完整解压至独立目录，双击 `GptAssistant.Windows.exe`。独立桌宠默认显示，也可从系统托盘操作；无需另装 .NET。
2. 点击角色或托盘图标显示用量卡。右键选择角色、明暗主题、任务动画和弹卡方式；可拖动独立桌宠，卡片约 5 秒收起。
3. 在右键菜单中按需开启「本地会话日志」和「在线只读额度」。先执行一次本地 Codex 任务以生成会话目录；在线额度可自动识别并核验微软商店版官方 Codex CLI。四项隐私权限均默认关闭。
4. 如需与原生桌宠联动，可选用窗口校准；若宿主不支持或未授权，仍可使用独立浮动助手和手动卡片。

Windows 开发者签名（Authenticode）尚未配置；只从本仓库 Release 获取，并先核对 SHA-256。不要关闭 SmartScreen、UAC 或防护软件。详细步骤见 [Windows 使用指南](Windows/README.md)。

## 用量卡弹出方式

在用量卡右键菜单（Windows 也可通过托盘）选择「用量卡弹出方式」：

| 选项 | 默认 | 效果 |
| --- | --- | --- |
| 任务完成时 | 开启 | 已授权本地会话监听时，检测到本地任务完成后自动显示 |
| 点击桌宠时 | 开启 | 单击匹配的桌宠显示，原生桌宠需鼠标联动权限 |
| 按时间间隔 | 关闭 | 按 5 / 10 / 15 / 30 / 60 分钟或自定义 1–1440 分钟显示，默认间隔 15 分钟 |

三项可独立切换，任务完成和定时可以同时开启。关闭所有选项后，仍可用 Mac 的 `show-card.command` 或 Windows 托盘手动显示。短时间重复触发会合并，睡眠期间不补弹。任务完成时即使关闭弹卡，已授权的额度刷新仍会触发；联网刷新合并并以约 60 秒限频，失败按退避策略重试，未授权不会联网。

## 使用与隐私

四项隐私权限均按需启用，以下是具体访问范围：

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

**开发灵感与致谢：** 小蕾米桌宠辅助功能的开发想法来自 [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet)。感谢原作者的桌宠创意与资源整理。GPT Assistant 并非该仓库的代码分叉；额度查询、任务状态联动、AppKit 气泡、鼠标交互、权限控制等辅助功能和程序代码均独立重新开发。两者遵循共同的 Codex v2 桌宠资源格式，不意味着继承其软件代码。

**小蕾米素材来源：** 参考 [HanaAyane / 小蕾米](https://github.com/HanaAyane/remielle-codex-pet)；上游动作来自米哈游 HTML 活动页面的 GIF，经整理、逐帧编辑及 AI 辅助重绘而形成衍生图集。原始素材、角色及视觉权利归米哈游及相关权利人；AI 重绘不转移这些权利。请遵守上游 [素材使用说明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) 与 [版权声明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md)。素材仅供非商业学习、展示及同人交流；禁止商业使用，须保留来源及原权利人声明。

**小白素材来源：** 本地造型参考用户提供的图片及 [風-隐的白龙娘桌宠视频](https://www.bilibili.com/video/BV1vwJ16MEQ5/)，原画与角色权利归相关权利人，衍生资源仅供非商业使用。

代码和美术是不同权利范围。请阅读 [来源与许可声明](NOTICE.md)；角色与图集不适用代码许可证；原游戏图标已替换为原创几何图标。感谢相关作者与原权利人，项目与 OpenAI、米哈游及素材作者不存在官方关联、不暗示授权。
