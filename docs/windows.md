# 星轨 Orbit · Windows x64 预览版

[下载 1.8.0-win.2](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0-win.2/Orbit-1.8.0-win.2-Windows-x64.exe) · [版本说明与 SHA-256](https://github.com/guo880211-afk/Orbit-macOS/releases/tag/v1.8.0-win.2) · [English](#english)

## 第一次使用

面向 Windows 10 / 11 x64。下载单个 `.exe`，对照发布页核对校验值。预览版未签名，无需管理员权限。请保留系统安全保护。若系统阻止运行，可以检查源码并自行构建。

```powershell
Get-FileHash .\Orbit-1.8.0-win.2-Windows-x64.exe -Algorithm SHA256
```

升级时，右键退出旧版再打开新程序。打开常用的 AI 客户端，拖动星轨标题栏移动浮窗。点击 **↗** 缩成小条，拖动小条左侧的星轨图标可移动，点击应用图标或百分比恢复。点击 **—** 隐藏到系统托盘，左键点托盘图标可恢复，右键可接入、刷新或退出。

- **看任务**　绿点随执行状态呼吸。等待确认、排队、待机和额度刷新本身不会点灯。「未确认」表示没有取得足够的列表信号，仍可能存在云端任务。
- **看额度**　小条只列周剩余。点开浮窗再点对应行，看各时段余额和本地重置时间。**—** 代表暂时没有有效值，**0%** 代表已用完。Codex 的 CTX 是最近活跃会话的上下文剩余。
- **体验示例**　以 `--demo` 参数运行可查看演示数据，演示不接入工具和账号。

## 连接自己的客户端

| 工具 | 操作 | 可用信号 |
| --- | --- | --- |
| Codex | 打开本地客户端并使用一次 | 会话事件、周额度与重置时间、CTX |
| Antigravity | 本地任务自动检测。右键选「接入反重力额度」，选择已登录的官方 `agy.exe` | Gemini、Claude/GPT 独立的周和 5 小时余额及重置时间。两组齐全时小条按此顺序排列 |
| Grok Build | 运行客户端，右键接入已登录的官方 `grok.exe` | 本地执行回合和可归类的云任务 |
| Grok Bot | 打开客户端，展开普通或置顶 Bot 列表。右键开启 Grok Bot 侧栏 | 本地执行器、可归类的云任务或可见 Bot 状态 |
| WorkBuddy | 打开客户端，右键单独开启 WorkBuddy 列表与用量。展开任务列表或用量面板 | 近期本地执行、云任务状态、明确标注的周、5 小时、日、月额度或积分及重置时间 |
| Claude、Cursor、Gemini | 分别开启列表与用量，在客户端展开对应区域 | 兼容的可见状态与用量。Claude 还会检查近期本地项目执行记录 |

Grok Build 和 Bot 各自亮灯，只查询一份共用的周额度和重置时间。请让 CLI 和客户端使用同一账号。只接入 Grok CLI 不会凭空显示两款 App。星轨运行期间识别过的 Grok App 关闭后，若仍然安装且连接了 CLI，可继续显示云端状态。服务未提供的小时额度不会补算。

右键可断开单个连接。如果客户端仍在运行，本地信号会继续显示。「立即刷新」可重查客户端并刷新已连接的查询工具。星轨不会索取登录密码。需要登录时，请在对应官方工具中完成。

## 故障排查

**没有额度**　首先在自己的终端确认工具支持下列命令。星轨只接受本机固定磁盘上的 `.exe`，不执行脚本包装器。工具、套餐或客户端版本不兼容时，可能只有部分字段。命令输出可能含个人信息，请勿公开原文。

```powershell
agy usage --json
grok usage --json
grok cloud list --status running --format json --limit 64
```

**有任务但没有绿点**　先确认窗口未最小化，相应列表已展开，状态图标对 Windows UI Automation 可见。网页、远程桌面、WSL、重命名的客户端、只在远端执行且未出现在列表中的任务、虚拟滚动隐藏的行，均可能无法识别。多来源任务取各来源确认数中的最大值，避免同一任务重复计数，独立任务可能少计。

**显示上次读数**　任务状态和额度分开刷新。本地约 2 秒，已开启的界面列表通常约 6–10 秒，Grok 云任务通常约 10–25 秒，CLI 额度通常每 5 分钟或在重置后刷新。网络超时或查询失败会延后重试。关闭面板后，同一进程的上次用量最多保留 5 分钟，已过重置时间的值失效。

## 权限与隐私

- 默认关闭界面读取与 CLI 连接。开启某个应用后，星轨使用独立的 Windows PowerShell 进程及系统 UI Automation，按选择的程序路径、进程和主窗口定位。读取控件结构、区域标签、任务状态和用量字段。Bot 按钮的可访问名称可能包含标签，仅在读取进程内用于去重。组件不点击、不输入、不截屏。限制由星轨代码实现，Windows 未提供此处所用的 macOS 单应用授权机制。无需关闭系统防护或授予管理员权限。
- CLI 由你手动选择。请核对程序来源。星轨记录路径和文件 SHA-256，文件改变后暂停调用，断开后可重新选择。哈希只能识别变化，无法确认发布者。已登录的工具会访问各自服务。星轨不向自建服务器发送记录。
- 星轨检查本次 Windows 会话中的进程和启动时间。按需读取用户目录下的 `.codex/sessions` 或 `CODEX_HOME`、`.gemini/antigravity*/brain`、`.grok/agent-host-daemon/lifecycle/heartbeat.json`、`.grokbot/local-exec-daemon.json` 和 `.workbuddy`、`.codebuddy`、`.claude` 的项目记录。会话记录可能包含聊天内容，星轨仅从中提取运行、时间和用量信息。采样有文件数、长度和时效限制，较长的静默任务可能提前熄灯，多进程异常退出可能短暂误报。
- 连接设置保存在 `%LOCALAPPDATA%\Orbit\connections.json`，常规升级可沿用。重新安装应用导致路径改变时，需要断开后重新开启。退出并删除下载文件即可卸载，另删该设置文件即可清除连接选择。

## 验证与构建

使用 Windows x64、Go 1.26 和系统 Windows PowerShell。构建脚本使用固定版本的 [rsrc](https://github.com/akavel/rsrc) 嵌入图标。测试会在临时目录启动模拟 CLI 和测试窗口，不使用个人账号。

```powershell
git clone https://github.com/guo880211-afk/Orbit-macOS.git
cd Orbit-macOS\windows
go test -v ./...
go vet ./...
.\build.ps1
.\Orbit.exe --demo
```

已有的 SwiftUI 和 AppKit 窗口依赖 macOS。对照 [CodexBar Windows](https://github.com/dontcallmejames/CodexBar-Windows)、[Walk](https://github.com/lxn/walk) 和 [FlaUI](https://github.com/FlaUI/FlaUI) 后，Windows 版保留 Go 和 Win32 单文件浮窗，采用系统 [UI Automation TreeWalker](https://learn.microsoft.com/en-us/dotnet/framework/ui-automation/navigate-among-ui-automation-elements-with-treewalker) 限定读取范围，避免额外部署自动化框架。上述开源项目只用于方案比较。

## English

Windows 10/11 x64 preview, Chinese UI. Check the SHA-256 before launching this unsigned executable. No elevation is needed. Keep Windows protections enabled.

- Right-click to connect a trusted, signed-in `agy.exe` or `grok.exe`. These optional tools contact their own services. Reconnect after the CLI binary changes. The hash detects changes and does not establish publisher identity.
- Codex shows local activity, weekly balance and context. Antigravity can show weekly and five-hour balances and reset times by model group. Grok Build and Bot use separate activity indicators and share weekly quota.
- Enable each visible sidebar separately for Grok Bot, WorkBuddy, Claude, Cursor or Gemini. Keep its task list or usage panel expanded. WorkBuddy can also show available credits. Windows PowerShell reads scoped UI Automation controls. Scope is enforced in Orbit code. It does not request administrator access.
- A green dot indicates recent execution. Click a row for details. A dash means unavailable. Hidden rows, cloud-only tasks, unsupported logs and incompatible CLI versions may be missed. Coverage is tested with synthetic Windows clients, not live subscriptions.

[报告问题 / Report a bug](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=bug.yml) · [返回项目 / Home](../README.md)
