# Orbit guide

[Back to Orbit](../README.en.md) · [简体中文](guide.md) · [Downloads](https://github.com/guo880211-afk/Orbit-macOS/releases/latest)

## Using the panel

Click the circular menu bar icon to switch between the panel and the strip. Right-click it to refresh, pin the panel, set launch at login, or quit. You can drag both views. The strip returns to its preferred location near the menu bar each time you collapse the panel.

| Interface | Meaning |
| --- | --- |
| Green dot | At least one detected task is running. The dot stays still with Reduce Motion enabled |
| Amber mark on Grok Bot | The sidebar is unavailable. Open the quota section for the current reason |
| 周剩余 / 5 小时剩余 | Remaining weekly / five-hour quota. 重置 means reset, shown in local time |
| CTX | Estimated context remaining in one session. Orbit uses a default capacity when the model's limit is missing |
| — / 待更新 / 旧 | No reading / awaiting a fresh reading / previous reading |
| 暂未检测到任务 | No confirmed task. At least one signal is incomplete |

Local checks run about every two seconds, so very short commands can be missed. Orbit shows up to eight tasks in the panel and counts all detected tasks for the strip.

<a id="monitor"></a>
## Optional per-app access

Codex, Antigravity and Grok Build work without the extra monitor. The optional reader is for status lists such as the Grok Bot sidebar. It requires **macOS 27.3 or later**. Older systems do not fall back to whole-Mac control.

1. Put `星轨 Orbit.app` and `星轨监测 Orbit Monitor.app` in `/Applications` without renaming them. Run the target app and show its task list.
2. Click the percentages in Orbit, then 监测设置… (Monitor settings). Open Orbit Monitor and click the button for the specific target, such as 仅授权 Grok Bot….
3. If no prompt appears, open System Settings → Privacy & Security → System & App Protection Override. Choose **星轨监测 Orbit Monitor** from recent requests under the outer **+**. Click **Choose Apps**.
4. In the **Orbit Monitor** sheet, use the inner **+** to select only **Grok Bot**. For background updates, you can select **At Any Time** for this target and click Done. **Ask First** can interrupt background checks.

```text
System & App Protection Override
└─ 星轨监测 Orbit Monitor      1 app
   └─ Grok Bot                 At Any Time
```

**Do not add Grok Bot to the outer list. Do not choose Bypass System Protections.** Cancel if the only available option grants whole-Mac control. The system grants control over the selected app. The monitor uses only read operations for status and visible usage. Choose 停用 to stop reading, or revoke the grant in System Settings. See [Apple's guidance](https://support.apple.com/en-us/149699).

You can close the settings panel once it displays an active count or 已连接 · 列表空闲 (connected, list idle).

<a id="support"></a>
## Compatibility and troubleshooting

Use a supported desktop app or CLI locally first. A browser tab, an old configuration directory or an idle helper does not establish activity.

| Provider | Requirements and limitations |
| --- | --- |
| Codex | Weekly limits come from local `token_count` events. Activity on other devices may take time to appear |
| Antigravity | Uses session summaries and recent execution records. Quotas require a recognized, signed and authenticated `~/.local/bin/agy` supporting `usage --json`. The two weekly values are Gemini and third-party models |
| Grok | Use the same account in the desktop apps and official CLI. Orbit 1.8.0 recognizes the signed Apple silicon CLI build 2.0.31. It is not bundled. Other builds may not provide quota or cloud data |
| Grok Build | Uses active local turns and identifiable cloud jobs. A running daemon alone does not count |
| Grok Bot | Combines local execution, attributed cloud jobs and an optional sidebar check. A cloud-only task can be absent from the CLI list. Keep regular and pinned Bot lists accessible. Identical labels may be merged |
| Claude Code and WorkBuddy | Some tasks rely on recent project records. WorkBuddy cloud checks require accessible task badges. Collapsed groups, queued jobs and pending confirmations may not register |
| Claude, Cursor and Gemini apps | Only recognized status badges inside compatible lists count. Conflicting bundle IDs, unexpected paths or signatures can prevent access |
| GitHub Copilot | Optional via 接入 gh and an authenticated Homebrew GitHub CLI. Queries your running agent tasks. Reconfirm the CLI after it changes |

Grok CLI lookup order is `~/Library/Application Support/com.yuan.AIStatusMiniBoard/Tools/grok`, `~/.local/bin/grok`, then `~/.grok/bin/grok`. Avoid downgrading a CLI for the sake of a quota display.

Antigravity and Grok quotas typically refresh every five minutes. Grok cloud checks cover up to 64 personal jobs, about every 25 seconds when idle and every 10 seconds while active. Bot and Build share a subscription balance. Missing fields remain unavailable.

Other providers can use existing exports, including `~/.claude/rate_limits.json` from a compatible Claude Code status line and the shared CLI cache from [CodexBar](https://github.com/steipete/CodexBar). Orbit uses recent, compatible records only.

**Test coverage.** Orbit 1.8.0 was tested on an Apple silicon Mac running macOS 27.3.1. Grok Bot per-app access, idle detection and monitor recovery were verified locally. Running cloud status was replayed with sample sidebar data. WorkBuddy and several other desktop integrations rely mainly on fixtures. Please report version-specific issues.

## Local data and removal

- The board inspects local processes, selected command arguments, working directories, Codex session files, Antigravity summaries and log tails, and supported third-party records. Records can contain conversation text. Orbit extracts status and usage locally and does not send session files to a developer backend.
- Compatible `agy`, `grok` and opt-in `gh` tools can contact their respective services with existing sign-ins. No Orbit account is required.
- Local preferences include panel position and recognized executable paths. Orbit Monitor writes a timestamp, process IDs, app names, activity counts, status and usage fields to `~/Library/Application Support/com.yuan.OrbitMonitor/status-v1.json`. The file excludes task titles and messages. Orbit ignores samples older than six seconds. Normal monitor exit clears the file.
- For ordinary updates, quit Orbit and replace the board only. Keep the existing monitor at its original path. Replacing or re-signing the monitor, or resetting system settings, may require a new grant.
- To uninstall, disable launch at login, quit Orbit and close the monitor window. Revoke Orbit Monitor access in System Settings and move the two apps to the Trash. Leave your AI clients' session files and sign-ins intact.
