# Orbit for macOS and Windows · 星轨

**See which AI agents are working and how much of your weekly quota remains.** Click the floating strip for reset times, task duration and context usage.

[Download for Apple silicon](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-1.8.0-macOS-arm64.zip) · [Windows x64 preview](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0-win.2/Orbit-1.8.0-win.2-Windows-x64.exe) · [Mac release notes and checksums](https://github.com/guo880211-afk/Orbit-macOS/releases/latest) · [简体中文](README.md) · [Suggest a feature](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=feedback.yml)

## Windows preview · 1.8.0-win.2

Download the unsigned Windows 10/11 x64 executable above. The UI is in Chinese. Click a row for details or right-click to connect a provider.

- **Codex** shows local activity, weekly quota, reset time and remaining context.
- **Antigravity** shows local activity. Connect a signed-in `agy.exe` for separate Gemini and Claude/GPT weekly and five-hour limits and resets.
- **Grok Build and Grok Bot** have independent activity indicators and a shared weekly balance. Connect `grok.exe` for quota and attributed cloud jobs. Bot also has an optional sidebar reader.
- **WorkBuddy** supports local activity, visible task badges, credits and usage windows. Enable sidebar access per app. Claude, Cursor and Gemini also have compatible list readers.

Windows tests use synthetic clients. Actual coverage depends on the client's accessible controls, CLI version and login. [Setup and limits](docs/windows.md#english) · [Download and SHA-256](https://github.com/guo880211-afk/Orbit-macOS/releases/tag/v1.8.0-win.2)

## macOS

![Orbit's compact strip and expanded panel showing three active tasks, weekly limits and reset times](docs/assets/orbit-en.png)

*Sample data. Grok Build and Grok Bot share one weekly balance. Only Bot has a green dot. The current app interface is in Chinese.*

### Read the strip

- A pulsing **green dot** marks a tool with an active task. Background helpers and quota checks alone do not light it up. Click the strip to restore the floating panel.
- Click the **percentages** for reset times in your local time zone. Antigravity has separate Gemini and third-party model groups, each with weekly and five-hour windows when available.
- Click a **task** for [context and token details](docs/assets/context.png). In the example, Codex has **72%** of the weekly quota left. **CTX 71%** belongs to a single session.

### Install on macOS

1. On an **Apple silicon Mac running macOS 14 or later**, unzip [Orbit 1.8.0](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-1.8.0-macOS-arm64.zip). Move `星轨 Orbit.app` to Applications.
2. Launch Orbit and use your regular AI tools. Drag the panel to reposition it. The top-right button collapses it into a small strip near the menu bar. Right-click the Orbit menu bar icon to refresh or launch at login.
3. For in-app status lists such as the Grok Bot sidebar, optionally install [Orbit Monitor 1.0.0](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/Orbit-Monitor-1.0.0-macOS-arm64.zip) on **macOS 27.3 or later**. Read [Per-app access](docs/guide.en.md#monitor) first.

> Both apps are ad hoc signed and have not been notarized by Apple. macOS may block downloaded builds. Check the [SHA-256 hashes](https://github.com/guo880211-afk/Orbit-macOS/releases/download/v1.8.0/SHA256SUMS.txt) or [build from source](docs/build.md). Keep system protections enabled. See [Apple's guide to opening apps safely](https://support.apple.com/en-us/102445).

### macOS coverage

| Tool | Activity | Quota |
| --- | --- | --- |
| Codex | Local sessions and explicit CLI runs | Weekly balance and reset from local session records |
| Antigravity | Desktop and CLI tasks | Weekly and five-hour limits per model group using an authenticated `agy` |
| Grok Build and Grok Bot | Separate indicators for local activity and identifiable cloud jobs. Optional Bot sidebar reader | One shared weekly balance and reset via a compatible Grok CLI |
| Claude Code, WorkBuddy, Cursor, Gemini | Selected logs, commands or authorized app lists | Compatible usage exports or visible meters |
| Copilot, Kimi, OpenCode, Qwen and others | Selected CLI commands. Optional Copilot integration via `gh` | Compatible local exports where available |

Missing values can appear as a dash or pending refresh. Cloud jobs can go undetected when a client hides its task list. Some integrations were tested with fixtures only. See [requirements and limitations](docs/guide.en.md#support).

### macOS privacy

Orbit uses local process and session data. Supported command-line tools may contact their own services using existing sign-ins for quota and cloud checks. Orbit runs without a developer-operated backend. Project names and paths can appear in the panel, so redact screenshots before sharing.

The optional **Orbit Monitor** requests access to individual apps. The OS grants control over each selected app. The component uses read-only queries for status and visible usage. **Do not grant whole-Mac access.** The monitor pauses reads if it detects that grant. [Data sources, permissions and removal](docs/guide.en.md)

## Feedback

If Orbit saves you a few window switches, a **Star** helps others find it. [Suggest a tool](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=feedback.yml) or [report a missed or false activity signal](https://github.com/guo880211-afk/Orbit-macOS/issues/new?template=bug.yml). Please leave out raw logs, credentials and conversations.

[简体中文](README.md) · [Build and test](docs/build.md) · [Releases](https://github.com/guo880211-afk/Orbit-macOS/releases)
