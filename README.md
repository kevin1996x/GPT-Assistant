# GPT Assistant

一个独立的 macOS Codex 桌宠辅助工具：在桌宠旁查看额度、任务状态和动画联动。源码与角色素材分开管理；无需修改 Codex/ChatGPT 客户端。

简体中文 · [English](README.en.md)


<img src="docs/preview.png" width="820" alt="Synthetic quota-card preview">

<sub>上图为源码中离线模拟测试生成的额度卡片，采用原创几何图标与虚拟额度，不含第三方角色或真实账户数据。</sub>

## 功能

- 两档额度卡片：5 小时及 7 天余量、倒计时、当地重置时刻、独立配色、重置预估和失败退避。
- 本地任务联动：工作、检查、等待确认、完成、取消等状态；四角色样式可手动匹配，支持亮暗主题。
- 点击桌宠弹卡、5 秒自动关闭、拖动/长按过滤、自动避让消息及紧凑布局。
- 可选联网查询：通过本机官方签名 Codex CLI 的只读额度接口获取账户数据，不发起 AI 任务或消耗重置次数。
- 四项隐私开关独立、默认关闭；开启前明确说明访问范围。

**兼容性**：macOS 15+（构建目标），需要支持自定义桌宠的 Codex 桌面客户端；仅在开发机 Apple silicon 环境进行验证。桌宠窗口布局、CLI 位置和事件结构可能随客户端更新变化。非 OpenAI 官方项目。

## 安装与体验

本仓库仅含辅助程序代码、测试和原创几何测试资源生成器，**不附带未确认公开分发授权的第三方角色图片、精灵图、安装包或游戏图标**。详细来源与素材使用限制见 [NOTICE.md](NOTICE.md)。

### 先试用离线演示

需要 Xcode Command Line Tools 或 Xcode（Swift 6 工具链，Swift 5 语言模式）、Python 3、已登录的 macOS 图形会话：

```bash
bash scripts/build.sh
bash scripts/test.sh
```

默认构建使用原创几何测试图，独立 bundle ID，仅可运行离线模拟测试；不会读取真实账号、会话或安装服务。测试输出目录包含模拟气泡 PNG 和日志。已有构建会被保留。

### 私有授权资源构建

如果你持有有权使用的角色素材，参考 [资源目录格式](docs/ASSETS.md)，在仓库外准备资源目录。不要把第三方图像提交到仓库。

```bash
bash scripts/build.sh --assets "/path/to/authorized-assets"
```

得到 `build/private/RemielleUsage.app`（ad-hoc 签名，非公证）。新安装前先阅读源码和权限说明，确认没有旧版本或禁用的启动项，再执行：

```bash
bash scripts/install.sh
bash scripts/resume.command
bash scripts/show-card.command
```

安装脚本仅使用当前用户目录，不提权、不覆盖已有安装。原生桌宠的 `pet.json` 与 `spritesheet.webp` 须自行合法取得并按客户端说明安装。助手不修改客户端、原生桌宠目录或安全设置。已有安装请先备份并按 [维护指南](docs/INSTALL.md) 手动升级。

## 使用与隐私

首次使用双击显示卡片脚本；在气泡上右键，选择「匹配桌宠」「隐私与功能授权」并按需逐项开启。

| 可选授权 | 访问范围 |
| --- | --- |
| 本地会话 | 只在启用后读取本机会话日志的有界片段，其中可能包含正文；提取任务状态和历史额度，正文不保存或上传。历史数据不保证属于当前登录账户。 |
| 联网额度 | 通过核验签名的本机 Codex CLI 请求只读额度；需联网，不直接读取登录令牌。最近一次成功查询不等于实时数据。 |
| 鼠标联动 | 被动监听左键按下、拖动与松开，判定桌宠窗口命中；不拦截鼠标、不监听键盘、不保存点击。 |
| 屏幕检测 | 仅在用户同意和系统授权时，分析已核验桌宠窗口局部透明度，用于避让消息；不保存或上传图像、不采集声音。 |

可以随时关闭各项功能；屏幕权限也可从系统设置撤销。未授权的功能不可用，卡片仍可通过手动入口打开。宏观窗口位置依赖现有布局，其他进程也可能触发同一桌面会话内的本地显示通知，非身份认证边界。详见 [隐私与发布说明](docs/SECURITY.md)。

## 测试与二次开发

- `Sources/`：AppKit 页面、任务状态、额度解析与查询、局部屏幕检测。
- `Tests/`：额度/复位、任务状态、文件安全、透明度、原有角色测试。
- `scripts/`：构建、离线自测、原创几何 fixture、可选用户级安装。
- `docs/`：安装、资产输入、隐私、发布边界。

仅运行 `bash scripts/test.sh` 即可使用隔离 fixture 进行回归；不要将真实账户日志、凭据、私有角色素材或构建产物提交到仓库。实际 Codex 窗口与真账号端到端行为需要在目标机另行验证。见 [功能与安全验收记录](docs/VALIDATION.md)。

## 许可、素材来源与致谢

**原创代码：** [PolyForm Noncommercial License 1.0.0](LICENSE)，允许遵照条款非商业使用、修改和共享；商业用途需另行授权。它是非商业源码许可，不是 MIT，也不覆盖第三方素材。

**开发灵感与致谢：** 小蕾米桌宠辅助功能的开发想法来自 [HanaAyane / remielle-codex-pet](https://github.com/HanaAyane/remielle-codex-pet)。感谢原作者的桌宠创意与资源整理。GPT Assistant 并非该仓库的代码分叉；额度查询、任务状态联动、AppKit 气泡、鼠标交互、权限控制等辅助功能和程序代码均独立重新开发。两者遵循共同的 Codex v2 桌宠资源格式，不意味着继承其软件代码。

**小蕾米素材来源：** 参考 [HanaAyane / 小蕾米](https://github.com/HanaAyane/remielle-codex-pet)；上游动作来自米哈游 HTML 活动页面的 GIF，经整理、逐帧编辑及 AI 辅助重绘而形成衍生图集。原始素材、角色及视觉权利归米哈游及相关权利人；AI 重绘不转移这些权利。请遵守上游 [素材使用说明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/ASSET-USAGE.md) 与 [版权声明](https://github.com/HanaAyane/remielle-codex-pet/blob/main/NOTICE.md)。本项目不声称取得长期公开分发或商业授权。

**小白素材来源：** 本地造型参考用户提供的图片及 [風-隐的白龙娘桌宠视频](https://www.bilibili.com/video/BV1vwJ16MEQ5/)，衍生角色权利需独立确认。

代码和美术是不同权利范围。请阅读 [来源与许可声明](NOTICE.md)；原本的角色外观参考及图标不在本仓库的再分发范围内。感谢相关作者与原权利人，项目与 OpenAI、米哈游及素材作者不存在官方关联、不暗示授权。
