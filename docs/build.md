# 构建与测试 · Build and test

[项目主页](../README.md) · [English overview](../README.en.md)

[Windows x64 构建与测试 · Windows build](windows.md)

## macOS 环境 · Requirements

- Apple Silicon，目标系统 macOS 14.0 及以上。主程序使用 SwiftUI、AppKit 与系统 SQLite。
- 构建监测组件或运行完整测试需要包含单应用辅助功能接口的 **macOS 27.3 SDK**。本次验证使用 Swift 6.4.4 和 macOS 27.3 SDK。使用 Xcode 或匹配的 Command Line Tools，无须下载第三方 Swift 包。
- The target is an Apple silicon Mac running macOS 14 or later. The optional monitor and the full test suite require the per-app Accessibility APIs in the macOS 27.3 SDK. The release was built with Swift 6.4.4 using Command Line Tools. There are no external Swift packages.

```bash
git clone https://github.com/guo880211-afk/Orbit-macOS.git
cd Orbit-macOS
xcrun --sdk macosx --show-sdk-version
xcrun swiftc --version
```

## 只构建看板 · Board only

```bash
./scripts/build_app.sh
codesign --verify --deep --strict "build/星轨 Orbit.app"
```

退出旧版，使用访达把 `build/星轨 Orbit.app` 拖到「应用程序」。只使用主程序不需要授予辅助功能权限。日常升级保留已安装的监测组件以及与其匹配的标识。

Quit Orbit before replacing it in Applications. The board requires no Accessibility grant. Ordinary board builds do not rebuild or replace the optional monitor.

## 从源码配对两个组件 · Build a matching pair

第一次构建完整版本时，在单独的干净副本中执行以下步骤。第二步会将本次编译的监测组件签名标识写到工作副本，随后重新构建看板。脚本不会更改已安装的 App 或系统权限。

Use a fresh working copy for a new pair. The second command updates the local pin for this particular build. The test then builds the board, checks that the monitor is unchanged, and inspects the binaries for unexpected Accessibility calls. Nothing is installed automatically.

```bash
monitor_dir="$(./scripts/build_monitor.sh)" &&
  cp "$monitor_dir/Monitor.cdhash" Resources/Monitor.cdhash &&
  ./scripts/test_monitor_split.sh "$monitor_dir/星轨监测 Orbit Monitor.app"
```

| App | 输出位置 · Output |
| --- | --- |
| Board | `build/星轨 Orbit.app` |
| Monitor | `$monitor_dir/星轨监测 Orbit Monitor.app` |

用访达将两者放入 `/Applications`，保留原名。仓库中的 `Resources/Monitor.cdhash` 对应已发布的监测组件。换工具链构建时，签名标识可能改变。若希望保持本地授权，保留自己的组件与匹配的标识，不要把本地标识提交给上游。

Move both apps to `/Applications` without renaming them. The checked-in pin matches the published monitor. Locally built monitors may differ. Keep your own pin paired with your build. Replacing an authorized monitor may require a new per-app grant. See [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/).

## 回归检查 · Regression checks

```bash
./scripts/test_activity.sh
```

1.8.0 的 339 项检查涵盖任务判定、额度、侧栏、单项授权策略、组件通信和过期状态。它们使用测试样例，不会创建付费任务。兼容性仍需以具体客户端表现为准。

The 339 checks in 1.8.0 use fixtures for detection, balances, sidebar status, permission policy, the local channel and stale samples. They do not create paid agent tasks. Fixture coverage does not guarantee compatibility with every client version.

## 核对下载 · Verify downloads

将所需 ZIP 与同版本的 [SHA256SUMS.txt](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/SHA256SUMS.txt) 放在同一目录。按实际下载的文件选择对应命令。

Place each archive beside the release checksum file and run the applicable line.

```bash
grep '  Orbit-1.8.0-macOS-arm64.zip$' SHA256SUMS.txt | shasum -a 256 -c -
grep '  Orbit-Monitor-1.0.0-macOS-arm64.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

校验值用于核对文件是否一致。两个应用使用临时签名，未经 Apple 公证。系统拦截时请先检查来源或自行构建。

Checksums verify file integrity. These builds are ad hoc signed and have not been notarized by Apple. Review the source or build locally if macOS blocks a download.
