# Embedded by Orbit. The target and its approved executable path are passed
# on stdin. No screen capture, input simulation or desktop-wide tree search.
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$target = [Console]::ReadLine() | ConvertFrom-Json
$scopes = @{
    'Grok Bot'  = @('Bot 列表','Bots','Bot List','Pinned Bots','已置顶的 Bot','置顶 Bot','所有 Bot')
    'WorkBuddy' = @('任务列表','云端任务','云端任务列表','最近任务','tasks','task list','cloud tasks','recent tasks')
    'Claude'    = @('Sessions','Remote Sessions','Cloud Sessions','Code Sessions','会话列表','远程会话','云端会话')
    'Cursor'    = @('Agents','Agent List','Cloud Agents','Background Agents','智能体列表','云端智能体','后台智能体')
    'Gemini'    = @('Activity View','Task Activity','后台任务','活动视图','任务动态')
}
$quota = @('用量限制','使用量限制','额度用量','订阅和用量','套餐与积分','套餐与用量','usage','usage limits','plan & credits','plans and credits','plan usage','subscription and usage')
if (!$scopes.ContainsKey($target.Name)) { exit 2 }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$walk = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$badges = [Collections.ArrayList]::new()
$usage = [Collections.ArrayList]::new()
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:budget = 600
$script:seq = 0
function Visit($node, $zone, $key, $level, $parts) {
    if ($level -gt 18 -or $null -eq $node) { return }
    if (--$script:budget -lt 0 -or $clock.ElapsedMilliseconds -gt 4500) { throw 'Incomplete UI' }
    $v = $node.Current
    if ($v.ProcessId -ne $script:activeId -or $v.IsPassword -or $v.IsOffscreen) { return }
    $kind = $v.ControlType.ProgrammaticName.Split('.')[-1]
    # Some UIA bridges expose native WinForms controls as generic panes.
    # Only use known widget classes. Never treat an arbitrary pane as a status.
    if ($kind -eq 'Pane' -and $zone) {
        if ($v.ClassName -match '^WindowsForms[0-9]+[.]BUTTON[.]') { $kind = 'Button' }
        elseif ($v.ClassName -match '^WindowsForms[0-9]+[.]STATIC[.]') { $kind = 'Text' }
        elseif ($v.ClassName -match '^WindowsForms[0-9]+[.]EDIT[.]') { return }
    }
    if ($kind -in @('Edit','Menu','MenuItem','ToolBar','ComboBox')) { return }
    $style = $v.ClassName + ' ' + $v.AutomationId
    if ($style -match '(?i)(chat-messages|message-list|transcript|composer|editor|chat-pane|chat-message|group-header|section-header|scheduled-tasks|automations)') { return }
    if (!$zone -and $kind -in @('Group','Pane','List','Tree','Table','DataGrid','TabItem','Custom')) {
        $label = $v.Name.Trim()
        if ($label -in @('Chat','Messages','Conversation','聊天','对话','定时任务','消息')) { return }
        if ($label -in $scopes[$target.Name]) { $zone = 'list' }
        elseif ($label -in $quota -and $target.Name -ne 'Grok Bot') { $zone = 'usage' }
    }
    if ($zone -eq 'list') {
        if ($target.Name -eq 'Grok Bot' -and $kind -in @('Button','ListItem','TreeItem')) {
            $label = $v.Name
            if ($label -match '^(.{1,180})[,，]\s*([^,，]{1,30})$') {
                # Keep only an in-process equality key and the state suffix.
                $id = $Matches[1].Trim().GetHashCode()
                $state = $Matches[2].Trim()
                if ($state -in @('Working','Running','Idle','Waiting','待批准','工作中','运行中','空闲','待确认','等待确认','进行中')) {
                    [void]$badges.Add(@{key="bot$id";state=$state})
                }
            }
        }
        if (!$key -and ($kind -in @('ListItem','DataItem','TreeItem','Button') -or $style -match 'task-row|session-row|agent-row|task-item|session-item')) {
            $script:seq++
            $key = "row$script:seq"
            if ($v.AutomationId -match '^(task|session|agent)[-_][a-z0-9_-]{6,}$') { $key = 'id' + $v.AutomationId.GetHashCode() }
        }
        # Only accept text carrying its own explicit status label inside a row.
        # A bare title such as "Working" must not trigger the activity light.
        if ($key -and $kind -eq 'Text' -and $v.Name -match '^(?:任务状态|执行状态|Task status|Agent status)\s*[:：]\s*([^:：]{1,32})$') {
            [void]$badges.Add(@{key=$key;state=$Matches[1].Trim()})
            return
        }
        if ($key -and ($kind -eq 'Image' -or $style -match 'task-status|session-status|agent-status|status-badge|status-icon')) {
            $state = $v.Name.Trim()
            if ($state.Length -le 32) { [void]$badges.Add(@{key=$key;state=$state}) }
            return
        }
    }
    if ($kind -eq 'Text') {
        if ($zone -eq 'usage' -and $v.Name.Length -le 150) {
            if ($null -eq $parts) { [void]$usage.Add($v.Name) } else { [void]$parts.Add($v.Name) }
        }
        return
    }
    $group = $zone -eq 'usage' -and $null -eq $parts -and $level -gt 0 -and $kind -in @('Group','ListItem','DataItem','Custom','Pane') -and $v.Name -notin $quota
    if ($group) { $parts = [Collections.ArrayList]::new() }
    $child = $walk.GetFirstChild($node)
    while ($null -ne $child) {
        Visit $child $zone $key ($level+1) $parts
        $child = $walk.GetNextSibling($child)
    }
    if ($group -and $parts.Count -gt 0) {
        if ($parts.Count -le 6 -and (($parts -join '') -split '%').Count -le 2) { [void]$usage.Add(($parts -join ' ')) }
        else { foreach ($s in $parts) { [void]$usage.Add($s) } }
    }
}
foreach ($id in $target.PIDs) {
    try { $p = [Diagnostics.Process]::GetProcessById($id) } catch { continue }
    if ($p.Path -ne $target.Path -or $p.MainWindowHandle -eq 0) { continue }
    $script:activeId = $p.Id
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
    if ($root.Current.ProcessId -ne $p.Id -or $root.Current.IsOffscreen) { continue }
    $pattern = $null
    if ($root.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$pattern) -and $pattern.Current.WindowVisualState -eq 'Minimized') { continue }
    Visit $root '' '' 0 $null
}
@{badges=$badges.ToArray();usage=$usage.ToArray()} | ConvertTo-Json -Depth 5 -Compress
