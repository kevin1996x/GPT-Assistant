# RemiMate for Windows 1.5.0

## Windows 下载 / Choose a Windows download

| 推荐 / Edition | 文件名 / Asset | 依赖 / Requirement |
|---|---|---|
| **完整版 / Full (recommended)** | `GPT-Assistant-1.5.0-win-x64.zip` | 自带 .NET，解压后运行 / no separate runtime installation |
| **轻量版 / Lite** | `GPT-Assistant-1.5.0-win-x64-lite.zip` | 已安装 **.NET Desktop Runtime 10 x64** / requires .NET Desktop Runtime 10 x64 |

轻量版并非功能精简版：与完整版功能、角色、设置完全相同，只省略 .NET 运行库。若尚未安装，请选择 [微软官方 .NET 10 下载页](https://dotnet.microsoft.com/zh-cn/download/dotnet/10.0) 的 **Desktop Runtime x64**（不是普通 .NET Runtime 或 ASP.NET Core Runtime），安装受支持的最新 10.x 补丁。缺少运行库时标准 .NET apphost 会提示，RemiMate 不自动安装运行库。无需额外依赖请选推荐的完整版。两版使用相同外置设置和单实例规则，不应同时运行；切换版本请退出旧版，再完整解压到新目录。如旧版已启用登录启动，需要在新版重新确认启动路径。

Both packages have the same features, settings and artwork. Lite relies on the installed x64 [.NET 10 Desktop Runtime](https://dotnet.microsoft.com/en-us/download/dotnet/10.0) (not the plain .NET Runtime). The normal .NET host reports a missing runtime; RemiMate does not install it automatically. Full remains recommended. Verified updates follow the running edition only; Lite does not silently fall back to Full. To switch, exit the other edition, extract to a new directory, and explicitly update login-startup if desired.

开发者 / developer: on Windows with the .NET 10 SDK and Desktop Runtime, run `Windows/tests/Build-Distributions.ps1` to build and offline-test both editions in one output folder. Candidate packages are not automatically published or signed.


这是 RemiMate 的独立 Windows 1.5.0 版（原 GPT Assistant）。此前核心功能已在 Windows x64 和 Microsoft Store Codex 实机验收；1.5.0 完整版和轻量版通过 Windows x64 原生离线回归，本版只提供 Windows x64 预编译包。ARM64 实体设备未验收，不作兼容承诺。Windows 10/11 为构建目标，不作所有设备的兼容保证。Windows 原生客户端可能存在自定义宠物加载问题（见 Codex 上游 [#20730](https://github.com/openai/codex/issues/20730) 与 [#33220](https://github.com/openai/codex/issues/33220)）；本项目不修改宿主，也不声称修复上游问题。

## 使用

1. 下载 Windows x64 ZIP，完整解压至自己选定的目录。不要只移动 EXE（它依赖同目录运行库和资产）。在任务管理器 / 系统信息确认 Windows x64。
2. 启动 `GptAssistant.Windows.exe`，默认显示独立浮动桌宠。轻点角色或托盘图标 →「用量卡」→「显示 / 刷新用量卡」弹出卡片；拖动独立桌宠可移动位置，卡片约 5 秒自动关闭。右键卡片、角色或托盘打开菜单。
3. 右键 →「外观与桌宠」→「匹配桌宠」选择小蕾米或小白子菜单中的实际角色；小白 A/B/C 使用同一用量卡样式，动画仍对应所选角色。「外观主题」可跟随系统或选浅色、深色。任务动作联动无需另行设置，授权本地会话日志后自动启用。独立桌宠不依赖 Codex 原生宠物加载；原生匹配是可选功能。在「外观与桌宠」→「高级：原生桌宠」中选择「校准已验证 Codex 桌宠」后 4 秒内将指针置于原生桌宠中心。签名或定位不能核验时保留独立浮动桌宠/手动卡片；必要时清除校准或重新选择大小。
4. 敏感权限均默认关闭，右键「数据与隐私」中按需开启两项独立授权：先运行一次本地 Codex 任务，启用「本地会话日志」才读取有界本机记录，启用「在线只读额度」后可确认使用自动识别的 Microsoft Store 官方 Codex，或手动选择可核验官方签名的 `codex.exe`，才尝试联网。无法核验签名则不会执行该文件。额度显示区分本地历史记录（账户未确认）与成功联网查询；过期额度显示待确认，不能把预估 100% 当成已到账。
5. 独立浮动桌宠点击无需全局鼠标权限；原生桌宠校准后若尚未授权，启用「点击桌宠时」需要单独确认全局鼠标监听。取消勾选会撤销该授权；未授权或关闭弹卡时不会启动监听。「数据与隐私」中的「消息避让（屏幕检测）」为独立授权，默认关闭，可随时撤销。启用局部采样只为辅助消息避让，不保存、上传像素或录制画面，失效时走保守布局。「运行与更新」→「登录时启动（仅当前用户）」仅当前用户，默认不注册；移动程序前关闭登录启动并退出，卸载时关闭启动项、退出并删除自己解压的目录。

发行包未进行 Authenticode 签名。只从可核验来源获取并对照 发行页的 `SHA256SUMS`，理解风险后试用；不关闭 SmartScreen、UAC、系统保护或安全软件。不可把单台实机验证和 CI 当成所有设备的兼容承诺。

## 用量卡弹出方式

右键角色、卡片或托盘的「用量卡」→「用量卡弹出方式」中，可独立勾选「任务完成时」（默认开启）、「点击桌宠时」（浮动桌宠默认开启；原生桌宠须明确授权）和「按时间间隔」（默认关闭）。定时间隔默认 15 分钟，可选 5 / 10 / 15 / 30 / 60 分钟，或自定义 1–1440 分钟。完成和定时可同时开启；全部关闭后，托盘「用量卡」→「显示 / 刷新用量卡」仍可使用。

任务完成仍会按授权刷新额度，即使不弹卡。在线刷新合并、约 60 秒限频，失败退避；未授权不会联网。睡眠期间不补弹；短时间重复触发合并。

## 构建与离线验证

安装微软 .NET 10 LTS SDK。在 Windows 运行：

```powershell
dotnet run --project Windows/GptAssistant.Core.Tests/GptAssistant.Core.Tests.csproj -c Release -- assets/assistant/remielle/timing.json assets/assistant/a/timing.json assets/assistant/b2/timing.json assets/assistant/seat/timing.json
dotnet publish Windows/GptAssistant.Windows/GptAssistant.Windows.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=false -o Windows/artifacts/app
```

ARM64 使用 `-r win-arm64`。离线应用自测仅使用虚构数据，不读取账号/session 或运行真正的 Codex CLI：

```powershell
$p = Start-Process Windows/artifacts/app/GptAssistant.Windows.exe -ArgumentList '--self-test' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "Offline smoke failed" }
```

源码为独立开发的 C# / WPF 应用；平台共用核心逻辑与合成测试、Windows 系统交互和 UI 分层。四角色 PNG 图集经过尺寸与画质验证的优化，保留角色外观、透明背景与动画帧时序，不声称逐像素无损，也不改变角色的原权利。代码采取非商业许可，图集遵循随包 NOTICE.md。ZIP 包内含许可和来源文件。

## 验收边界

Windows hosted CI 验证编译、合成核心回归和离线应用自检。实机 x64 已验证启动、真实额度、任务事件和用量卡片；下列扩展场景仍应在具体设备确认：
- 原生桌宠/独立桌宠显示、拖动、手动及自动弹卡；
- 本机真实会话与额度只读刷新、账户切换、重置、取消及并发；
- 150%/200% DPI、多显示器、任务栏、窗口遮挡、主题切换；
- 权限默认关闭及撤销后的行为、退出无残留、自启动、安装和卸载。

历史验收记录和范围见发行源码中的 [VALIDATION.md](https://github.com/kevin1996x/GPT-Assistant/blob/v1.5.0/Windows/docs/VALIDATION.md)；本次1.5.0实际 Windows x64 完整版/轻量版五入口隔离原生离线验收（870核心断言、附加日期夹具）通过，不代表全部物理设备、代理环境或真实账户均已实测。

## 1.3 软件更新与运行方式 / Update and run mode

- 默认独立运行；可选择随官方已核验 Codex 桌面进程退出，未检测到或无法核验时保持运行，不把 CLI 当桌面客户端。
- 右键「运行与更新」手动检查更新，或明确授权每日检查 GitHub 官方稳定版。检查不上传账号、额度或会话。
- 只有预置可信发行 P-256 公钥并完成发布签名后才允许验签下载。已预置发行方确认的公开 P-256 验签密钥；未来发布须提供匹配签名及清单，验签失败不下载。仅打开通过安全 ZIP 路径/类型、主程序版本与架构校验并写入验证 Windows Internet Zone.Identifier 标记后的 ZIP；安全检查失败不打开。已验签包由用户手动安装；不自动运行安装程序，不绕过 Authenticode、SmartScreen 或 UAC。保留完整旧版目录及原用户设置便于手动回滚。若原登录启动仍指向旧目录，从新版右键再次启用并明确确认替换旧路径；不会静默更改注册表。
- The default run mode is independent; linking to Codex exit requires a verified desktop process. Update checks are manual or opt-in daily. The owner-provisioned pinned release public key authenticates signed manifests. Invalid/missing signatures prevent package downloads. Unsafe ZIP paths, wrong main PE identity, or failed Internet Zone.Identifier verification prevent opening the ZIP. Installation remains user-controlled, with no bypass of Windows trust prompts.

## 可选统计 / Optional statistics

- 用量卡可独立选择 tok/s、本次 Token、完整对话累计 Token、运行时间；默认关闭。「套餐日期」独立默认开启，但只有已保存有效手动日期才显示续费/到期和本地自然日剩余（或今天/已过），不额外联网。按实际可见根任务和会话累计，缓存与推理不重复；并行整体以独立会话和墙钟区间并集统计。
- 统计图独立授权，近7、30、90日；日/周、柱/折线/组合；未知空缺或折线断开、0保留；明细仅显示至少一项有记录的日期/周，覆盖范围如实显示。
- 「Plus 5 小时触底次数」独立开启，按已验证当前账户的本地观察统计今日/7/30/60/90日及观察日均；非 Plus 或未知套餐不展示。「Plus 5 小时触底用量」另行选择，仅记录已触底窗口本机可见的 Token 消耗，每窗一次；未触底不纳入，均值只计有效数值样本，未知不等于零。订阅日期手动输入、可用重置次数仅官方只读返回。
- 统计和三个网络辅助工具独立选择，不自动启用相关后台请求。统计基于本机可读取的记录，可能存在遗漏或估算偏差，仅供参考，不代表官方准确用量及套餐扣减。安全验签下载及手动安装流程保持不变。

## 1.5 网络辅助工具 / Optional public network tools

- 检测出口 IP：入口始终可用，检测前每次明确同意 IPQuery 请求；仅显示该第三方看到的出口地址及其估计信息，默认隐藏地址、不保存历史，关闭后清除。不代表 Codex 的出口，风险值不能换算成其他服务的信任分。
- 特殊额度重置公告：手动查看时首次明确授权 NextReset 公开查询，后续手动查询无需重复确认；可在「数据与隐私」→「重置公告查询授权」撤销。后台公告提醒独立默认关闭，只有明确开启才轮询。手动刷新受速率限制。统计按本地自然年/滚动30天计算已核验公开记录，不代表个人到账或余额。
- OpenAI 服务状态：使用官方 status.openai.com summary 与 incidents；默认不发送后台请求，用户手动查询，或明确启用每15分钟一次的后台提醒，手动刷新至少间隔5分钟，失败退避。首次查询静默；失败、未知和陈旧缓存不显示为当前正常。
- IP query requires fresh per-request consent; addresses are hidden by default and kept only in memory. NextReset manual queries require one explicit, revocable grant and background checks are separately opt-in. Public reset announcements are not personal entitlements. OpenAI official status uses a 15-minute opt-in background interval and a 5-minute manual refresh cooldown, with backoff on failure. The first check is silent; stale or failed data is not a current operational result.

「统计与套餐」可分别选择统计功能；「服务与工具」提供 IP、公告与官方状态；「数据与隐私」管理授权。Token 详情支持会话与任务选择、今日/近 7/30 天，并显示会话标题、Token 用量、缓存命中率、输出速度 (tok/s)、运行时间、工具调用次数六列，拖动分隔线调整宽度。速度由可信有效生成阶段估算，* 表示部分，— 为空或未知；统计仅供参考。各统计/公告/IP/OpenAI 服务状态工具窗口置顶普通窗口，系统和应用授权模态对话框优先，仍可手动最小化及关闭。

Token Details provides six resizable columns and separate session/task selectors; rates are estimated from verified generation intervals, and `*` means partial. The independently configurable subscription-date card row is on by default and appears only for a valid manually saved date. Utility panels stay above normal windows; modal permissions take priority and all panels can still be minimized or closed.
