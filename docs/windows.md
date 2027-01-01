# 星轨 Orbit · Windows x64 预览版

[下载 Windows 版](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0-win.1/Orbit-1.8.0-win.1-Windows-x64.exe) · [版本说明与 SHA-256](https://github.com/guo880211-afk/Orbit-macOS/releases/tag/v1.8.0-win.1) · [English](#english)

## 第一次使用

面向 Windows 10 / 11 x64。下载单个 `.exe`，核对校验值后双击运行。无需管理员权限、单独安装运行库或配置 Mac 监测组件。此预览版未签名，请保留 Windows 安全保护。若系统拦截，可检查源码并自行构建。

1. 打开 Codex 或 Antigravity，启动一条本地任务。星轨约每 4 秒刷新一次。客户端运行时才出现对应一行，空闲时绿点隐藏。
2. 拖动标题栏移动浮窗。点击 **↗** 收成小条，拖动小条左边的星轨图标可移动，点名称恢复。
3. 点击 Codex 行展开或收起详情。**周 72%** 表示剩余周额度，**CTX 71%** 表示最近活跃的 Codex 任务有 71% 的上下文空间可用。重置时间按本地时间显示。过期、缺少记录或没有活动会话时，对应的数值显示 **—**。
4. 点击 **—** 隐藏到系统托盘，左键单击托盘图标恢复。右键点击面板或托盘图标可切换模式或退出。退出后删除下载的文件即可卸载。

## 检测范围和限制

| 工具 | 识别依据 | 额度 |
| --- | --- | --- |
| Codex | 本地客户端进程与会话的开始、执行、等待、结束事件 | 本地记录中最近一次可用的周剩余与重置时间 |
| Antigravity | 本地桌面或 agy 进程，以及兼容记录中的规划和工具执行状态 | 暂未接入 |

当前版本不读取 Grok Bot 侧栏、Grok Build、WorkBuddy、Claude 等其他客户端，也不查询远端任务。Windows 版没有接入 macOS 的辅助功能授权。商店版、WSL、远程开发、不同客户端版本的进程名和日志格式可能导致漏报。

星轨在本机检查当前 Windows 会话的进程和创建时间，按需读取以下会话文件。记录可能包含聊天内容。星轨仅提取状态、时间和用量字段，不显示聊天原文，不上传记录，不请求账号密钥。

- Codex 使用 `%USERPROFILE%\.codex\sessions` 或绝对路径 `%CODEX_HOME%\sessions` 下最近几天的 JSONL 文件。
- Antigravity 使用 `%USERPROFILE%\.gemini` 下 `antigravity` 和 `antigravity-cli` 的 `brain\*\.system_generated\logs\transcript.jsonl`。

每个来源最多检查最近修改的 32 份记录。长文件只读取有限的开头和末尾。超过 90 秒没有可识别的活动，绿点熄灭。因此长时间静默的任务可能提前熄灯。多个同名进程并存时，日志和进程无法逐个对应，异常退出后可能短暂保留绿点。额度以客户端最近写入的记录为准。

## 验证与构建

在 PowerShell 中对照发布页提供的 SHA-256。若校验结果不同，请勿启动。

```powershell
Get-FileHash .\Orbit-1.8.0-win.1-Windows-x64.exe -Algorithm SHA256
```

源代码构建使用 Windows x64 和 Go 1.26。脚本会取得固定版本的 [rsrc](https://github.com/akavel/rsrc) 以嵌入星轨图标。演示模式只显示模拟数据。

```powershell
git clone https://github.com/guo880211-afk/Orbit-macOS.git
cd Orbit-macOS\windows
go test -v ./...
go vet ./...
.\build.ps1
.\Orbit.exe --demo
```

### 实现选择

已有的 SwiftUI 和 AppKit 窗口依赖 macOS。调研了 [CodexBar Windows](https://github.com/dontcallmejames/CodexBar-Windows) 的多服务额度面板与 [Walk](https://github.com/lxn/walk) 的 Windows 控件方案。首版重点是沿用星轨的任务判断规则和可拖动小条，便于单文件分发。采用 Go 标准库和 Win32 窗口、托盘与绘图接口，保留原有 Mac 工程。上述项目仅供方案比较。

## English

The Windows 10/11 x64 preview has a Chinese interface. Verify the SHA-256 above and launch the standalone unsigned executable. Keep Windows security protections enabled. No admin access or separate runtime is required.

- A pulsing green dot marks recent local activity in Codex or Antigravity. Click a Codex row for weekly reset time and remaining context. Quotas depend on recent Codex session data. A dash means unavailable.
- Drag the title to move the panel. Click **↗** to collapse, drag the Orbit icon to move the strip, or click the name to restore. **—** hides it in the tray. Right-click for exit.
- Orbit checks process names, start times and bounded local JSONL records. It does not upload them. Silent tasks may disappear after 90 seconds. Concurrent sessions can be ambiguous. WSL, cloud-only tasks, other providers and Antigravity quotas are outside this preview.

[报告问题 / Report a bug](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=bug.yml) · [返回项目 / Home](../README.md)
