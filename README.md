# 星轨 Orbit

**在 macOS 和 Windows 上，一眼看出哪些 AI 还在执行任务，Codex 本周还剩多少额度。** 点开浮窗查看上下文和重置时间。

[下载 macOS · Apple Silicon](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-1.8.0-macOS-arm64.zip)　·　[下载 Windows x64 预览版](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0-win.2/Orbit-1.8.0-win.2-Windows-x64.exe)　·　[Mac 版本说明与校验值](https://github.com/guo880211-afk/Orbit-macOS/releases/latest)　·　[English](README.en.md)　·　[提个建议](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=feedback.yml)

## Windows 预览版 · 1.8.0-win.2

下载单个程序，打开日常使用的 AI 客户端。小条显示应用图标和周剩余，绿点表示正在执行。点小条恢复浮窗，再点对应行查看详情。

| 工具 | Windows 可显示的内容 | 如何接入 |
| --- | --- | --- |
| Codex | 本地任务、周剩余、重置时间、CTX | 自动读取兼容的会话记录 |
| 反重力 | 本地任务，Gemini 和 Claude/GPT 两组周剩余、5 小时剩余及各自重置时间 | 右键接入已登录的 `agy.exe` |
| Grok Build、Grok Bot | 两个独立状态，合用一份周剩余和重置时间。支持明确标记的云任务 | 右键接入 `grok.exe`，Bot 还能单独开启侧栏 |
| WorkBuddy | 本地执行、可见云任务状态、面板中可识别的额度、积分和重置时间 | 右键开启 WorkBuddy 列表与用量 |
| Claude、Cursor、Gemini | 兼容的任务列表和用量面板 | 逐个开启 |

面向 Windows 10 / 11 x64，未签名。已用模拟客户端在 Windows 测试，真实客户端版本和登录状态会影响识别。云端状态缺失时显示「未确认」。[设置与限制](docs/windows.md) · [下载与校验](https://github.com/guo880211-afk/Orbit-macOS/releases/tag/v1.8.0-win.2)

## macOS 版

![星轨的菜单栏小条和浮窗。Codex、反重力与 Grok Bot 在执行任务，Grok Build 空闲。](docs/assets/orbit.png)

*界面使用演示数据。Grok Build 和 Grok Bot 共用 87.5% 的周余额，只有正在执行的 Bot 亮绿点。*

### 从菜单栏到任务详情

- **看绿点。** 把任务交给几个助手后，可以切回编辑器。图标旁的绿点随执行状态呼吸，任务停止后消失。后台待机和额度查询本身不会点亮它。
- **点百分比。** 小条只显示周剩余。展开后，反重力的 Gemini 和第三方模型分开显示，每组还有 5 小时余额和本地重置时间。
- **点任务行。** 上图的 Codex **72%** 是本周剩余额度，任务里的 **CTX 71%** 是这次会话还剩多少上下文。点开可查看输入、缓存命中、输出和工作目录。

<details>
<summary>展开看一次 Codex 会话的详情</summary>

<img src="docs/assets/context.png" alt="示例会话的上下文、Token 计数、目录与权限" width="360">

</details>

### 第一次使用

1. 在 **Apple Silicon Mac，macOS 14 或更高版本** 上，下载 [Orbit 1.8.0](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-1.8.0-macOS-arm64.zip)，解压并把 `星轨 Orbit.app` 拖入「应用程序」。
2. 启动星轨，照常使用 Codex 或反重力。把浮窗拖到顺手的位置，点右上角收进菜单栏附近。点小条恢复，右键点菜单栏圆环可刷新或设置开机自启。
3. 要查看 Grok Bot 侧栏等界面状态，再按需安装 [可选监测组件 1.0.0](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-Monitor-1.0.0-macOS-arm64.zip)。这项功能需要 **macOS 27.3 或更高版本**。先看 [单应用授权与排查](docs/guide.md#monitor)。

> 两份下载均为本地临时签名，未经 Apple 公证，macOS 可能阻止打开。可先核对 [SHA-256](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/SHA256SUMS.txt) 或[从源码构建](docs/build.md)。请保留系统安全保护，参阅 [Apple 的安全打开说明](https://support.apple.com/en-us/102445)。

### macOS 支持哪些工具

| 工具 | 运行状态 | 可用额度 |
| --- | --- | --- |
| Codex | 本机会话和明确执行的 CLI 任务 | 周剩余、重置时间，跟随本机会话记录更新 |
| Antigravity 反重力 | 本机桌面与 CLI 任务 | 使用已登录的 `agy` 查看各模型组的周和 5 小时剩余 |
| Grok Build / Grok Bot | 分开显示本地与可确认的云任务。Bot 可补充读取侧栏 | 同一订阅共用周剩余和重置时间，依赖兼容的 Grok CLI |
| Claude Code、WorkBuddy、Cursor、Gemini | 按客户端读取执行记录、命令或已授权的列表 | 取决于本地用量导出或可见的额度面板 |
| Copilot、Kimi、OpenCode、Qwen 等 | 部分 CLI 命令。Copilot 可另行接入 `gh` | 有受支持的本地导出时显示 |

星轨按本机工具和可用信号显示内容。**缺失数据以「—」或「待更新」表示。** 云端列表不可见时可能漏报，尤其是只在远端执行的 Bot。部分客户端适配仅用样例测试，详见[兼容条件与已知限制](docs/guide.md#support)。

### macOS 权限与隐私

主程序从本机进程和会话记录判断任务状态。额度和部分云任务查询会通过已登录的命令行工具访问对应服务。星轨没有自建数据接收服务。任务详情可能露出项目名和目录，分享截图前请遮挡。

可选的 **星轨监测 Orbit Monitor** 只向系统申请你选择的目标 App。系统授予的是该 App 的控制能力，组件只读取列表状态和可见用量。**不要授予整台 Mac 的控制权限。** 检测到整机授权时，组件会暂停读取。[了解数据来源、权限和卸载方法](docs/guide.md)

## 欢迎试用

如果星轨让你少切了几次窗口，欢迎点一个 **Star**。也欢迎告诉我[最想接入的工具](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=feedback.yml)，或[报告一次误报、漏报](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=bug.yml)。只需写明工具版本、当时的状态和星轨显示的结果，无需上传会话日志。

[English](README.en.md) · [构建与测试](docs/build.md) · [所有版本](https://github.com/guo880211-afk/Orbit-macOS/releases)
