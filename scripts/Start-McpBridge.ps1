<#
.SYNOPSIS
    Bridge that connects to MuLiN Creator's MCP server over stdio (standard input/output).

.DESCRIPTION
    Bridges between a client that talks to an MCP server only over stdio (such as Claude Code
    or Codex) and MuLiN Creator, which speaks HTTP. The bridge is the session's MCP server —
    it answers `initialize`, `tools/list`, and `ping` itself, immediately, using its own
    bundled tool catalog rather than asking Creator. Only `tools/call` is sent to Creator.

    The session holds the Creator windows it attached — start_creator starts one, and
    attach_creator attaches a running one by project, pid, or port. With exactly one window
    running, the first call attaches it on its own. With two or more attached, every call
    names its window with the "window" argument (Resolve-McpTarget). A window that goes away
    is reported, never replaced by another one.

    If no Creator is running (or none matches), a tools/call fails with a `creator.*` tool
    error instead of the bridge waiting or exiting — the client never restarts a dead stdio
    server, so the bridge must never exit or block on Creator's absence.

    Runs on Windows PowerShell 5.1, which ships with Windows by default — no need to
    install PowerShell 7 separately.

.PARAMETER Port
    Limits the automatic first attach to the Creator listening on this port. If omitted,
    checks the `MULIN_MCP_PORT` environment variable. Priority: -Port > MULIN_MCP_PORT.
    It does not affect attach_creator or start_creator. A pinned port that has no lock file
    or does not answer is not a startup error — the automatic attach reports
    `creator.not_running` for that port until it comes up.

.PARAMETER Doctor
    Instead of acting as a bridge, prints item by item whether it found a Creator to
    connect to, and if not, why — then exits. Most "the tool does not show up" problems
    are revealed here.

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Start-McpBridge.ps1
    Acts as a stdio bridge. This is how an MCP client invokes it.

.EXAMPLE
    powershell.exe -NoProfile -File Start-McpBridge.ps1 -Doctor
    Lets a human read and confirm whether there is a Creator to connect to, and if not, why.
#>
[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$Doctor
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Uses HttpClient — Windows PowerShell 5.1's Invoke-WebRequest decodes a JSON response whose
# character encoding is not stated as ISO-8859-1, which corrupts any non-ASCII text, and
# project paths and messages routinely carry it. Since System.Net.Http.* types are used as
# function parameter types, that type must already be loaded by the time the function
# definitions are parsed — Add-Type is placed before any function definition.
Add-Type -AssemblyName System.Net.Http

#region Lock files

<#
    The lock directory where Creator records connection info (port, token) when it starts.
    Located under the per-user local app data folder, and does not roam.
#>
function Get-McpLockDirectoryPath
{
    Join-Path $env:LOCALAPPDATA 'MXOn Corporation\MuLiN Creator\mcp'
}

<#
.SYNOPSIS
    Reads all *.lock files in the lock directory and returns them as an array of objects.
.DESCRIPTION
    Silently skips broken files (partially written, missing required fields). The returned
    objects carry the JSON fields of the lock file as-is
    (pid, port, token, transport, mcpUrl, projectPath, title, ready, appName, version, startedAt).
#>
function Get-McpLockInfos
{
    param([Parameter(Mandatory)][string]$LockDirectory)

    $infos = @()
    if (-not (Test-Path -Path $LockDirectory)) {
        return $infos
    }

    $files = @(Get-ChildItem -Path $LockDirectory -Filter '*.lock' -ErrorAction SilentlyContinue)
    foreach ($file in $files) {
        <#
            Parsing and field validation are both placed inside a single try. Set-StrictMode
            -Version Latest turns even a reference to a missing property into an exception —
            if validation sat outside the try, a single lock file missing a required field
            like port (created when Creator died mid-write) would kill this function, and,
            meeting $ErrorActionPreference = 'Stop', the whole bridge. This actually happens,
            so it is handled as something that actually happens.
        #>
        try {
            # Specify -Encoding UTF8 explicitly — projectPath can carry a Korean path, and the
            # file is UTF-8 without a BOM, so reading it with the default code page corrupts it.
            $lock = Get-Content -Path $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json

            # If the content is the JSON literal null (which should not normally happen), the
            # field access below dies under StrictMode — treat it as unreadable and skip.
            if ($null -eq $lock) {
                continue
            }

            # Check whether the required fields exist via PSObject.Properties first — reading a
            # missing property directly (under StrictMode) throws. Lock files with fields
            # missing entirely do actually occur.
            $hasAllFields = ($null -ne $lock.PSObject.Properties['port']) -and
                            ($null -ne $lock.PSObject.Properties['token']) -and
                            ($null -ne $lock.PSObject.Properties['pid']) -and
                            ($null -ne $lock.PSObject.Properties['mcpUrl'])
            if (-not $hasAllFields) {
                continue
            }

            # A field can exist yet still be empty or 0, in which case it is a file we cannot
            # connect to.
            if ((-not $lock.port) -or (-not $lock.token) -or (-not $lock.pid) -or (-not $lock.mcpUrl)) {
                continue
            }
            $infos += $lock
        } catch {
            continue # A file truncated by a mid-write crash, a malformed file, or an unexpected shape
        }
    }
    return $infos
}

#endregion

#region Port specification

<#
.SYNOPSIS
    Settles -Port and MULIN_MCP_PORT into a single port. Priority: -Port > environment variable.
.DESCRIPTION
    A non-numeric value in the environment variable is a human typo. Using `[int]$env:...`
    directly would die with a raw .NET cast exception (ErrorActionPreference = Stop), leaving
    no way to tell what went wrong. So the cast happens only in this one function, and failure
    is returned as a value — the bridge sends it to stderr, and diagnostics print it to the screen.
.OUTPUTS
    A pscustomobject holding Port (0 means unspecified = automatic selection) and Error
    ($null if there is no problem).
#>
function Resolve-McpPreferredPort
{
    param([int]$Port = 0)

    if ($Port -ne 0) {
        return [pscustomobject]@{ Port = $Port; Error = $null }
    }

    $text = $env:MULIN_MCP_PORT
    if ([string]::IsNullOrWhiteSpace($text)) {
        return [pscustomobject]@{ Port = 0; Error = $null }
    }

    $parsed = 0
    if (-not [int]::TryParse($text.Trim(), [ref]$parsed)) {
        return [pscustomobject]@{
            Port  = 0
            Error = "MULIN_MCP_PORT value '$text' is not a port number — enter digits only, such as 29500."
        }
    }
    if (($parsed -lt 1) -or ($parsed -gt 65535)) {
        return [pscustomobject]@{
            Port  = 0
            Error = "MULIN_MCP_PORT value '$text' is out of the port range (1-65535)."
        }
    }
    return [pscustomobject]@{ Port = $parsed; Error = $null }
}

#endregion

#region Choosing which Creator to connect to

<#
.SYNOPSIS
    Folds two paths into a shape that is easy to compare for "is this the same project".
.DESCRIPTION
    Creator tends to normalize paths with `/`, while a tool argument such as open_project's
    path or a lock file's projectPath can arrive with `\`. If the separators are not unified
    and case is not ignored (Windows paths are case-insensitive), the projectPath comparison
    would practically never match.
#>
function ConvertTo-ComparablePath
{
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) {
        return ''
    }
    return ($Path -replace '\\', '/').TrimEnd('/').ToLowerInvariant()
}

#endregion

#region Instance pinning

<#
.SYNOPSIS
    Whether two lock-file-shaped objects refer to the same MuLiN Creator process.
.DESCRIPTION
    Both port and pid must match. Matching by port alone would treat a new process that
    happens to reuse a port a dead one held as "the same instance" it was talking to before.
#>
function Test-McpInstanceMatches
{
    param($A, $B)

    if (($null -eq $A) -or ($null -eq $B)) {
        return $false
    }
    return (([int]$A.port) -eq ([int]$B.port)) -and (([int]$A.pid) -eq ([int]$B.pid))
}

<#
.SYNOPSIS
    Whether a process id is still running, without any network round trip.
.DESCRIPTION
    A closed port on Windows takes roughly two seconds to answer a connection attempt with
    "refused" (measured: Test-McpPing against a closed 127.0.0.1 port returns after
    2000-2245 ms), and every tools/call pings every lock file candidate at least once. Most
    stale lock files belong to a process that has already exited, and that is checkable
    locally and instantly — so it is checked first, and a dead pid never gets a ping at all.

    Only "no such process" is treated as dead. GetProcessById throws exactly
    System.ArgumentException for a pid nothing is running under — that, and HasExited being
    true, are the only two cases returned as $false. Any other exception (most notably a
    Win32Exception "Access is denied") is NOT evidence the process is gone — it means Creator
    is running as a different user or a higher elevation level than this bridge (for example
    started with "Run as administrator" while Claude Code/the bridge is not elevated), and
    HasExited can throw for that even though the process is very much alive. Treating "could
    not tell" as dead here would make that Creator unreachable on every call with no
    fallback, so this returns $true instead — the caller then falls through to the real ping,
    which still works across that boundary.
#>
function Test-McpProcessAlive
{
    param([Parameter(Mandatory)][int]$ProcessId)

    try {
        $process = [System.Diagnostics.Process]::GetProcessById($ProcessId)
        return -not $process.HasExited
    } catch [System.ArgumentException] {
        return $false
    } catch {
        return $true
    }
}

<#
.SYNOPSIS
    Whether a lock says its window has finished starting up. A lock with no "ready" field was
    written by a Creator that predates the field — it is treated as ready.
#>
function Test-McpLockReady
{
    param($Lock)

    if ($null -eq $Lock.PSObject.Properties['ready']) {
        return $true
    }
    return [bool]$Lock.ready
}

<#
.SYNOPSIS
    A lock's string field, or '' when the field is missing — older Creators write fewer fields.
#>
function Get-McpLockField
{
    param($Lock, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Lock.PSObject.Properties[$Name]) {
        return ''
    }
    return [string]$Lock.$Name
}

<#
.SYNOPSIS
    Reports {port, pid, projectPath, title, version, ready, alive, attachedBySession} for each
    lock. This is the shape list_creator_instances and the error details use.
#>
function Get-McpInstanceCandidates
{
    param([array]$Locks, [Parameter(Mandatory)][scriptblock]$PingTest, [array]$Attached = @())

    return @($Locks | ForEach-Object {
        $lock = $_
        $held = @($Attached | Where-Object { Test-McpInstanceMatches $_ $lock })
        [pscustomobject]@{
            port              = [int]$lock.port
            pid               = [int]$lock.pid
            projectPath       = Get-McpLockField $lock 'projectPath'
            title             = Get-McpLockField $lock 'title'
            version           = Get-McpLockField $lock 'version'
            ready             = Test-McpLockReady $lock
            alive             = [bool](& $PingTest $lock)
            attachedBySession = ($held.Count -gt 0)
        }
    })
}

#endregion

#region Target resolution

<#
.SYNOPSIS
    The locks a "window" string names. Tried in order, and the first step that matches anything
    wins: (1) all digits — the port; (2) a project path — a project file (.mcproj, or the older .mdp) is compared by its parent
    directory, since a lock's projectPath is the project directory; (3) the project title,
    ignoring case.
#>
function Select-McpLocksByTarget
{
    param([array]$Locks, [Parameter(Mandatory)][string]$Target)

    $text = $Target.Trim()
    if ($text -match '^\d+$') {
        $byPort = @($Locks | Where-Object { [int]$_.port -eq [int]$text })
        if ($byPort.Count -gt 0) {
            return $byPort
        }
    }

    $pathText = $text
    if ($pathText -match '\.(mcproj|mdp)$') {
        $pathText = Split-Path -Parent $pathText
    }
    $wanted = ConvertTo-ComparablePath $pathText
    $byPath = @($Locks | Where-Object { (ConvertTo-ComparablePath (Get-McpLockField $_ 'projectPath')) -eq $wanted })
    if (($wanted -ne '') -and ($byPath.Count -gt 0)) {
        return $byPath
    }

    return @($Locks | Where-Object { (Get-McpLockField $_ 'title') -ne '' -and (Get-McpLockField $_ 'title') -ieq $text })
}

<#
.SYNOPSIS
    Decides which Creator window a tools/call goes to. Pure — no HTTP, no lock directory.
.DESCRIPTION
    The session holds the windows it attached to ($Attached: {port, pid, projectPath, title}).
    Rules, first match wins:
      0. target given  — the one attached window it names.
      1. two or more attached, no target — creator.window_required. There is no implicit
         "current" window: forgetting to say which window must fail, not edit the other one.
      2. one attached  — that window.
      3. none attached — attach automatically, but only if the session has never attached
         before ($AutoAttachAvailable) and exactly one ready window is running.
    An attached window whose process has exited is "gone": it is reported, never replaced by
    another window. Gone entries are returned in .Gone so the caller can drop them. A window
    whose lock could not be read or whose ping failed while its process still runs is only
    "not responding" (creator.not_responding) — Creator rewrites its lock atomically and a read
    can land in that moment, so one missed read must not drop the window for good.
.OUTPUTS
    {Target; Code; Message; Detail; AutoAttached; Gone}
#>
function Resolve-McpTarget
{
    param(
        [array]$Locks,
        [Parameter(Mandatory)][scriptblock]$PingTest,
        [array]$Attached = @(),
        [bool]$AutoAttachAvailable = $true,
        [string]$Target = '',
        [int]$PinnedPort = 0,
        [scriptblock]$ProcessAliveTest = { param($processId) $false }
    )

    $alive = @($Locks | Where-Object { & $PingTest $_ })
    $held = @()
    $gone = @()
    $unreachable = @()
    foreach ($entry in $Attached) {
        $lock = @($alive | Where-Object { Test-McpInstanceMatches $entry $_ }) | Select-Object -First 1
        if ($null -ne $lock) {
            $held += $lock
            continue
        }
        # Another process answering on the same port means this one is certainly gone.
        $replaced = @($alive | Where-Object { [int]$_.port -eq [int]$entry.port }).Count -gt 0
        if ((-not $replaced) -and (& $ProcessAliveTest ([int]$entry.pid))) {
            $unreachable += $entry
        } else {
            $gone += $entry
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Target)) {
        $hits = @(Select-McpLocksByTarget -Locks $held -Target $Target)
        if ($hits.Count -eq 1) {
            return New-McpTargetResult -Target $hits[0] -Gone $gone
        }
        if ($hits.Count -gt 1) {
            return New-McpTargetResult -Gone $gone -Code 'creator.target_ambiguous' -Message (
                "window '$Target' matches more than one attached MuLiN Creator window. Use the port as window instead.") `
                -Detail ([ordered]@{ candidates = @(Get-McpInstanceCandidates -Locks $hits -PingTest $PingTest -Attached $Attached) })
        }
        $unreachableHits = @(Select-McpLocksByTarget -Locks $unreachable -Target $Target)
        if ($unreachableHits.Count -gt 0) {
            return New-McpNotRespondingResult -Entry $unreachableHits[0] -Gone $gone
        }
        $goneHits = @(Select-McpLocksByTarget -Locks $gone -Target $Target)
        if ($goneHits.Count -gt 0) {
            return New-McpWindowGoneResult -Entry $goneHits[0] -Gone $gone
        }
        $unheld = @(Select-McpLocksByTarget -Locks $alive -Target $Target)
        return New-McpTargetResult -Gone $gone -Code 'creator.window_not_attached' -Message (
            "window '$Target' is not a window this session has attached. If it is the right window, " +
            'call attach_creator first, then retry this call.') `
            -Detail ([ordered]@{
                attached   = @(Get-McpInstanceCandidates -Locks $held -PingTest $PingTest -Attached $Attached)
                candidates = @(Get-McpInstanceCandidates -Locks $unheld -PingTest $PingTest -Attached $Attached)
            })
    }

    if (@($Attached).Count -ge 2) {
        return New-McpTargetResult -Gone $gone -Code 'creator.window_required' -Message (
            'This session has more than one MuLiN Creator window attached. Add "window" (project name, ' +
            'project path, or port) to say which window this call is for, and send it again. Do not guess.') `
            -Detail ([ordered]@{ attached = @(@($Attached) | ForEach-Object {
                $entry = $_
                [ordered]@{ port = [int]$entry.port; pid = [int]$entry.pid; projectPath = $entry.projectPath
                    title = $entry.title; gone = (@($gone | Where-Object { Test-McpInstanceMatches $_ $entry }).Count -gt 0) }
            }) })
    }

    if (@($Attached).Count -eq 1) {
        if ($held.Count -eq 1) {
            return New-McpTargetResult -Target $held[0] -Gone $gone
        }
        if ($unreachable.Count -eq 1) {
            return New-McpNotRespondingResult -Entry $unreachable[0] -Gone $gone
        }
        return New-McpWindowGoneResult -Entry $gone[0] -Gone $gone
    }

    if (-not $AutoAttachAvailable) {
        return New-McpTargetResult -Gone $gone -Code 'creator.window_not_attached' -Message (
            'This session has no MuLiN Creator window attached. Use attach_creator (with the project ' +
            'the user named) or start_creator, then retry this call.') `
            -Detail ([ordered]@{ candidates = @(Get-McpInstanceCandidates -Locks $alive -PingTest $PingTest) })
    }

    $ready = @($alive | Where-Object { Test-McpLockReady $_ })
    if ($PinnedPort -ne 0) {
        $ready = @($ready | Where-Object { [int]$_.port -eq $PinnedPort })
        if ($ready.Count -eq 0) {
            return New-McpTargetResult -Code 'creator.not_running' -Detail ([ordered]@{ pinnedPort = $PinnedPort }) -Message (
                "This session is pinned to port $PinnedPort (MULIN_MCP_PORT or -Port), and no MuLiN Creator " +
                'answers there. Ask the user to start Creator or fix the port, then retry this call.')
        }
    }
    if ($ready.Count -eq 1) {
        $result = New-McpTargetResult -Target $ready[0]
        $result.AutoAttached = $true
        return $result
    }
    if ($ready.Count -eq 0) {
        return New-McpTargetResult -Code 'creator.not_running' -Message (
            'No MuLiN Creator is running. Ask the user to start it, or use start_creator if starting ' +
            'Creator fits the task, then retry this same call. Do not work around it by editing project ' +
            'files or using other tools.')
    }
    return New-McpTargetResult -Code 'creator.target_ambiguous' -Message (
        'Several MuLiN Creator windows are running and this call cannot tell which one is meant. ' +
        'If the user named a project, call attach_creator with it. Otherwise show the user the ' +
        'candidates (project and port), ask which one to use, then call attach_creator. Do not guess.') `
        -Detail ([ordered]@{ candidates = @(Get-McpInstanceCandidates -Locks $alive -PingTest $PingTest) })
}

function New-McpTargetResult
{
    param($Target = $null, [string]$Code = $null, [string]$Message = $null, $Detail = $null, [array]$Gone = @())

    if ([string]::IsNullOrEmpty($Code)) {
        $Code = $null
        $Message = $null
    }
    return [pscustomobject]@{ Target = $Target; Code = $Code; Message = $Message; Detail = $Detail
        AutoAttached = $false; Gone = @($Gone) }
}

function New-McpWindowGoneResult
{
    param([Parameter(Mandatory)]$Entry, [array]$Gone = @())

    return New-McpTargetResult -Gone $Gone -Code 'creator.window_gone' -Message (
        "The MuLiN Creator window this session attached (port $($Entry.port), project " +
        "'$($Entry.projectPath)') is gone. This call was not sent. Do not move to another window on your " +
        'own. If the user''s instruction still applies, attach_creator with the same project or ' +
        'start_creator, then retry.') `
        -Detail ([ordered]@{ port = [int]$Entry.port; pid = [int]$Entry.pid; projectPath = $Entry.projectPath })
}

function New-McpNotRespondingResult
{
    param([Parameter(Mandatory)]$Entry, [array]$Gone = @())

    return New-McpTargetResult -Gone $Gone -Code 'creator.not_responding' -Message (
        "The MuLiN Creator window this session attached (port $($Entry.port)) is still running but did " +
        'not answer just now. This call was not sent, and the window stays attached. Retry the same ' +
        'call in a moment.') `
        -Detail ([ordered]@{ port = [int]$Entry.port; pid = [int]$Entry.pid; projectPath = $Entry.projectPath })
}

#endregion

#region Local protocol

# Kept in step with Creator's g_mcpProtocolSupported (McpServer.cpp) — the bridge now answers
# initialize itself, but the tools/call bodies it forwards are still Creator's to interpret.
$script:McpProtocolSupported = @('2025-03-26', '2025-06-18')
$script:McpProtocolLatest = '2025-06-18'

function Get-McpCatalogPath
{
    Join-Path (Split-Path -Parent $PSScriptRoot) 'catalog/tools.json'
}

<#
.SYNOPSIS
    Reads the bundled tool catalog without parsing the tools array.
.DESCRIPTION
    The catalog is a few hundred KB of descriptions and schemas, and Windows PowerShell 5.1's
    ConvertFrom-Json is slow enough on that to eat into the client's startup timeout. The file's
    contract is that "tools" is its last key, so the array text is cut out as-is and spliced into
    the tools/list response. Only creatorVersion is pulled out, from the part before the array.
#>
function Read-McpCatalog
{
    param([Parameter(Mandatory)][string]$Path)

    $fail = { param($why) [pscustomobject]@{ ToolsJson = '[]'; CreatorVersion = ''; Error = $why } }

    if (-not (Test-Path -LiteralPath $Path)) {
        return (& $fail "The bundled tool catalog is missing ($Path) — reinstall the plugin.")
    }
    try {
        $text = [IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        return (& $fail "The bundled tool catalog could not be read: $($_.Exception.Message)")
    }

    $key = $text.IndexOf('"tools":[')
    $end = $text.LastIndexOf(']')
    if (($key -lt 0) -or ($end -lt $key)) {
        return (& $fail 'The bundled tool catalog has no "tools" array — reinstall the plugin.')
    }
    $arrayStart = $key + '"tools":'.Length
    $toolsJson = $text.Substring($arrayStart, $end - $arrayStart + 1)

    $version = ''
    $match = [regex]::Match($text.Substring(0, $key), '"creatorVersion"\s*:\s*"([^"]*)"')
    if ($match.Success) {
        $version = $match.Groups[1].Value
    }
    return [pscustomobject]@{ ToolsJson = $toolsJson; CreatorVersion = $version; Error = $null }
}

<#
    What the model is told about this server, in its system prompt. Carries over the three
    working rules Creator's own initialize used to deliver (g_mcpInstructions) — the bridge
    answers initialize now, so those would otherwise be lost — plus the connection rules. Kept
    under 2,000 UTF-8 bytes; the client truncates beyond that (the tests measure it).
#>
function Get-McpServerInstructions
{
    return (
        'Remote control for MuLiN Creator, a PLC ladder IDE. ' +
        'Connection: this session attaches Creator windows; with exactly one window running, the ' +
        'first call attaches it. Check the connection with list_creator_instances, never by guessing. ' +
        'To use a window the user named, call attach_creator with its project. Start Creator only ' +
        'with start_creator, never with a shell command (the window would not be attached). ' +
        'With two or more windows attached, every call needs "window" (project name, path, or port). ' +
        'Never tell the user to reconnect /mcp or restart this session; retry the same call instead. ' +
        'creator.not_running: ask the user to start Creator or use start_creator; do not work around ' +
        'it by editing files or using other tools. ' +
        'creator.target_ambiguous: use the project the user named, or show the candidates and ask. ' +
        'creator.connection_lost: the result is unknown; query the state before sending anything again. ' +
        'creator.tool_unsupported: that Creator version lacks the tool; tell the user. ' +
        'Editing: ladder edits go through the open editor''s undo stack, so a person can undo them ' +
        'with Ctrl+Z; call open_page (for example "/pou/prg/<name>") before editing (reading does not ' +
        'need it). Use coordinates (n) and revision exactly as returned by get_ld_networks. ' +
        'A failed tool result (isError) carries an error code and what to do next; follow it.'
    )
}

function ConvertTo-McpIdJson
{
    param($Id)

    if ($null -eq $Id) {
        return 'null'
    }
    return ($Id | ConvertTo-Json -Compress)
}

function New-McpInitializeJson
{
    param($Id, [string]$RequestedVersion, [string]$PluginVersion)

    $negotiated = $script:McpProtocolLatest
    if ($script:McpProtocolSupported -contains $RequestedVersion) {
        $negotiated = $RequestedVersion
    }
    $response = [ordered]@{
        jsonrpc = '2.0'
        id      = $Id
        result  = [ordered]@{
            protocolVersion = $negotiated
            # tools is an empty object on purpose — listChanged is not declared, because the
            # tool list never changes within a session (the catalog is bundled).
            capabilities    = [ordered]@{ tools = [ordered]@{} }
            serverInfo      = [ordered]@{ name = 'mulin-creator'; version = $PluginVersion }
            instructions    = (Get-McpServerInstructions)
        }
    }
    return ($response | ConvertTo-Json -Depth 10 -Compress)
}

function New-McpToolsListJson
{
    param($Id, [Parameter(Mandatory)][string]$CatalogToolsJson)

    $extra = @(Get-McpBridgeExtraTools | ForEach-Object { $_ | ConvertTo-Json -Depth 20 -Compress }) -join ','
    $inner = $CatalogToolsJson.Trim()
    $inner = $inner.Substring(1, $inner.Length - 2).Trim()
    $items = $extra
    if ($inner -ne '') {
        $items = "$inner,$extra"
    }
    $items = $items -replace "`r", '' -replace "`n", ''
    return '{"jsonrpc":"2.0","id":' + (ConvertTo-McpIdJson $Id) + ',"result":{"tools":[' + $items + ']}}'
}

function New-McpRpcErrorJson
{
    param($Id, [Parameter(Mandatory)][int]$Code, [Parameter(Mandatory)][string]$Message)

    $response = [ordered]@{ jsonrpc = '2.0'; id = $Id; error = [ordered]@{ code = $Code; message = $Message } }
    return ($response | ConvertTo-Json -Depth 5 -Compress)
}

<#
    Creator answers a tools/call for a tool it does not have with JSON-RPC -32602 (McpServer.cpp)
    — the one place it uses that code. Does not depend on "code" being the first key inside the
    error object — a JSON object's member order is not guaranteed by the writer (PowerShell's own
    ConvertTo-Json over an unordered hashtable has been observed to emit "message" before "code"),
    so this matches "code" anywhere inside the error object's braces, not just right after "error":.
    Still requires unescaped quotes, so the same text inside a tool result (where quotes are
    escaped) does not match.
#>
function Test-McpUnknownToolResponse
{
    param([string]$Line)

    if ([string]::IsNullOrEmpty($Line)) {
        return $false
    }
    return [regex]::IsMatch($Line, '"error"\s*:\s*\{[^{}]*"code"\s*:\s*-32602\b')
}

#endregion

#region HTTP

<#
.SYNOPSIS
    Sends a ping to determine whether Creator is alive. Doing it this way instead of matching
    process ids avoids mistakenly connecting to a lock file left behind by a dead Creator.
#>
function Test-McpPing
{
    param(
        [Parameter(Mandatory)][System.Net.Http.HttpClient]$HttpClient,
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Token,
        [int]$TimeoutMilliseconds = 3000
    )

    try {
        $bodyBytes = [Text.Encoding]::UTF8.GetBytes('{"jsonrpc":"2.0","id":0,"method":"ping"}')
        $content = New-Object System.Net.Http.ByteArrayContent(, $bodyBytes)
        $content.Headers.ContentType = New-Object System.Net.Http.Headers.MediaTypeHeaderValue('application/json')

        $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $Url)
        $request.Content = $content
        $request.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $Token)

        # The judgment itself must not wait long — session startup must not stall because one
        # unresponsive lock delays the selection step. This limit is not applied to the actual
        # request send (Send-McpBody) — cutting off a slow request is up to the client.
        $cts = New-Object System.Threading.CancellationTokenSource
        $cts.CancelAfter($TimeoutMilliseconds)

        $response = $HttpClient.SendAsync($request, $cts.Token).GetAwaiter().GetResult()
        return $response.IsSuccessStatusCode
    } catch {
        return $false
    }
}

<#
.SYNOPSIS
    Builds a ping callback that checks a lock's process id before ever sending a ping, and
    remembers the answer for the rest of one call.
.DESCRIPTION
    One tools/call can ping the same port more than once — Resolve-McpTarget's own alive
    filter, then Get-McpInstanceCandidates again for a target_ambiguous error
    detail, then once more on a connection-refused retry — and each ping against a closed port
    costs about two seconds on Windows (see Test-McpProcessAlive). Memoizing means that cost is
    paid at most once per port for the request being handled.

    The cache is deliberately scoped to a single call — the caller builds a fresh one for the
    next line read from stdin — because a lock that answered a moment ago can stop being true a
    moment later, and staleness carried across separate tool calls would be wrong, not just slow.
.OUTPUTS
    A pscustomobject with Test (the scriptblock to pass as -PingTest) and Cache (the backing
    hashtable, keyed by port) — Cache is exposed so the caller can force one port to "not
    alive" after a connection-refused retry, rather than trusting a cached "was alive a moment
    ago" answer for the immediate re-resolve.
#>
function New-McpMemoizingPingTest
{
    param([Parameter(Mandatory)][System.Net.Http.HttpClient]$HttpClient)

    $cache = @{}
    $test = {
        param($lock)
        $port = [int]$lock.port
        if ($cache.ContainsKey($port)) {
            return $cache[$port]
        }
        $alive = $false
        if (Test-McpProcessAlive -ProcessId ([int]$lock.pid)) {
            $alive = Test-McpPing -HttpClient $HttpClient -Url $lock.mcpUrl -Token $lock.token
        }
        $cache[$port] = $alive
        return $alive
    }.GetNewClosure()

    return [pscustomobject]@{ Test = $test; Cache = $cache }
}

<#
.SYNOPSIS
    The full path of an existing project file, or $null. A relative path is taken against the
    session's working directory — Creator starts in its own folder and would read it from there.
#>
function Resolve-McpProjectArgument
{
    param([Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][string]$BaseDirectory)

    $full = $Project
    if (-not [IO.Path]::IsPathRooted($full)) {
        $full = Join-Path $BaseDirectory $full
    }
    $full = [IO.Path]::GetFullPath($full)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        return $null
    }
    return $full
}

<#
.SYNOPSIS
    Sends the given UTF-8 bytes as the HTTP body.
.DESCRIPTION
    The body is the line received from the client, unchanged unless the bridge removed its own
    "window" argument from it. Besides Authorization and Content-Type it sends the session
    headers (-Headers, from New-McpSessionHeaders) — Creator uses them only to show who is
    connected in its status bar, never to route.
#>
function Send-McpBody
{
    param(
        [Parameter(Mandatory)][System.Net.Http.HttpClient]$HttpClient,
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][byte[]]$BodyBytes,
        [int]$TimeoutMilliseconds = 0,
        [System.Collections.IDictionary]$Headers = $null
    )

    $content = New-Object System.Net.Http.ByteArrayContent(, $BodyBytes)
    $content.Headers.ContentType = New-Object System.Net.Http.Headers.MediaTypeHeaderValue('application/json')

    $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $Url)
    $request.Content = $content
    $request.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $Token)
    if ($null -ne $Headers) {
        foreach ($name in $Headers.Keys) {
            [void]$request.Headers.TryAddWithoutValidation([string]$name, [string]$Headers[$name])
        }
    }

    <#
        -TimeoutMilliseconds is 0 (no timeout) by default — the caller also sets HttpClient.Timeout
        to infinite, because a tool that takes a long time (such as a build) does not respond
        within minutes, and how long to wait on an ordinary tools/call is up to the client, not
        this bridge. The one exception is forwarding notifications/cancelled: that send has no
        request id and nothing is waiting on its result, so a Creator that has hung must not be
        allowed to block the bridge's next line forever — the caller passes a short
        -TimeoutMilliseconds there instead.
    #>
    if ($TimeoutMilliseconds -gt 0) {
        $cts = New-Object System.Threading.CancellationTokenSource
        $cts.CancelAfter($TimeoutMilliseconds)
        $response = $HttpClient.SendAsync($request, $cts.Token).GetAwaiter().GetResult()
    } else {
        $response = $HttpClient.SendAsync($request).GetAwaiter().GetResult()
    }

    # The response is received as bytes and decoded as UTF-8 by the caller directly —
    # ReadAsByteArrayAsync does not corrupt Korean text whether or not the response states a
    # character encoding.
    $bytes = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()

    return [pscustomobject]@{
        StatusCode = [int]$response.StatusCode
        Bytes      = $bytes
    }
}

<#
.SYNOPSIS
    Determines whether a send failure is a "connection refused". Only connection-refused
    failures are retried; other failures such as timeouts are not — because a tool that
    changes something may already be running.
#>
function Test-IsConnectionRefused
{
    param($ErrorRecord)

    $exception = $ErrorRecord.Exception
    while ($null -ne $exception) {
        if ($exception -is [System.Net.Sockets.SocketException]) {
            return ($exception.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionRefused)
        }
        $exception = $exception.InnerException
    }
    return $false
}

<#
.SYNOPSIS
    Produces the JSON-RPC error response (code -32001) the bridge builds on its own.
.DESCRIPTION
    This object is newly built, not a re-wrap of Creator's response. It is shallow and fixed
    in size, so there is no risk of content being truncated during serialization.
#>
function New-McpErrorJson
{
    param($Id, [Parameter(Mandatory)][string]$Message)

    $errorObject = [ordered]@{
        jsonrpc = '2.0'
        id      = $Id
        error   = [ordered]@{ code = -32001; message = $Message }
    }
    return ($errorObject | ConvertTo-Json -Depth 5 -Compress)
}

<#
.SYNOPSIS
    Decides, from the status code and body, the one line to write to the client (or nothing
    at all).
.DESCRIPTION
    Creator can emit errors in a shape that is not JSON-RPC (`{"error":{"code":...,
    "message":...}}`, with no jsonrpc/id). Passing that through as-is would be a protocol
    violation for the client, and the original request, which carries an id, would never get
    a response and would stay blocked until the client's own timeout runs out. So only
    non-2xx responses are touched by the bridge and turned into a JSON-RPC error, while
    normal responses (2xx) are carried through as-is (not rebuilt).
.PARAMETER StatusCode
    HTTP status code.
.PARAMETER BodyText
    The response body (a string already decoded as UTF-8). May contain line breaks.
.PARAMETER RequestId
    The id of the original request (used only when HasId is true).
.PARAMETER HasId
    Whether the original request had an id (false for a notification) — if false, there is
    no response to build and attach.
.OUTPUTS
    A pscustomobject holding only Line (the line to write to the client, $null if there is
    nothing to write).
#>
function Resolve-McpResponseLine
{
    param(
        [Parameter(Mandatory)][int]$StatusCode,
        [string]$BodyText,
        $RequestId,
        [bool]$HasId
    )

    if ($StatusCode -eq 202) {
        # A notification (no id) response — Creator receives it as 202 with no body. Write nothing.
        return [pscustomobject]@{ Line = $null }
    }

    # Transmission is line-based — if the response body contains line breaks, strip them so it
    # becomes one line.
    $text = $BodyText -replace "`r", '' -replace "`n", ''

    if (($StatusCode -ge 200) -and ($StatusCode -le 299)) {
        if ([string]::IsNullOrWhiteSpace($text)) {
            # A successful response with no body — an empty line is not a protocol-level
            # message, so it is not forwarded, but if the request had an id, it is not left
            # without any response either — it is reported as an error.
            if ($HasId) {
                return [pscustomobject]@{
                    Line = (New-McpErrorJson -Id $RequestId `
                        -Message "MuLiN Creator sent a response with no body (HTTP $StatusCode).")
                }
            }
            return [pscustomobject]@{ Line = $null }
        }
        # Does not rebuild the body — just forwards the line it received.
        return [pscustomobject]@{ Line = $text }
    }

    # Not 2xx. If Creator already sent a JSON-RPC error (it has a jsonrpc field), pass it
    # through as-is — so that if Creator later starts sending proper JSON-RPC even on errors,
    # the bridge does not spoil it. Only reads it, never rewrites it, and checks via
    # PSObject.Properties first so it does not die on a missing property under StrictMode.
    $isJsonRpc = $false
    try {
        $parsedBody = $text | ConvertFrom-Json
        $isJsonRpc = ($null -ne $parsedBody) -and ($null -ne $parsedBody.PSObject.Properties['jsonrpc'])
    } catch {
        $isJsonRpc = $false
    }
    if ($isJsonRpc) {
        return [pscustomobject]@{ Line = $text }
    }

    if (-not $HasId) {
        # Does not build a response for a notification.
        return [pscustomobject]@{ Line = $null }
    }

    $bodyForMessage = $text
    if ([string]::IsNullOrWhiteSpace($bodyForMessage)) {
        $bodyForMessage = '(no body)'
    } elseif ($bodyForMessage.Length -gt 500) {
        # The body can be very long — truncate it so one error line does not flood the log.
        $bodyForMessage = $bodyForMessage.Substring(0, 500) + '…'
    }
    return [pscustomobject]@{
        Line = (New-McpErrorJson -Id $RequestId `
            -Message "MuLiN Creator rejected the request with HTTP ${StatusCode}: $bodyForMessage")
    }
}

#endregion

#region Bridge-handled tools

<#
.SYNOPSIS
    Builds the JSON-RPC success line for a tool this bridge answers on its own — never sent
    to Creator. Mirrors the {content, structuredContent, isError} shape Creator's own tool
    results use (McpServer.cpp's toolResultJson), so a client that only reads content/text
    sees the same shape it would from a server-answered tool.
#>
function New-McpToolResultJson
{
    param($Id, $Value)

    $text = ($Value | ConvertTo-Json -Depth 20 -Compress)
    $result = [ordered]@{
        content           = @([ordered]@{ type = 'text'; text = $text })
        structuredContent = $Value
        isError           = $false
    }
    $response = [ordered]@{ jsonrpc = '2.0'; id = $Id; result = $result }
    return ($response | ConvertTo-Json -Depth 20 -Compress)
}

<#
.SYNOPSIS
    Builds the JSON-RPC failure line for a tool this bridge answers on its own. Mirrors
    Creator's toolErrorJson shape (isError: true, with error.code/message/detail inside
    structuredContent) rather than the bridge's own protocol-level New-McpErrorJson — this is
    a tool failure the model can read and act on, not a transport failure.
#>
function New-McpToolErrorJson
{
    param($Id, [Parameter(Mandatory)][string]$Code, [Parameter(Mandatory)][string]$Message, $Detail = $null)

    $errorObject = [ordered]@{ code = $Code; message = $Message }
    if ($null -ne $Detail) {
        $errorObject.detail = $Detail
    }
    $payload = [ordered]@{ error = $errorObject }
    $text = ($payload | ConvertTo-Json -Depth 20 -Compress)
    $result = [ordered]@{
        content           = @([ordered]@{ type = 'text'; text = $text })
        structuredContent = $payload
        isError           = $true
    }
    $response = [ordered]@{ jsonrpc = '2.0'; id = $Id; result = $result }
    return ($response | ConvertTo-Json -Depth 20 -Compress)
}

<#
.SYNOPSIS
    The bridge's own tool definitions, in the same shape Creator's tools/list entries use
    (name/description/inputSchema). New-McpToolsListJson appends these to the bundled catalog.
#>
function Get-McpBridgeExtraTools
{
    return @(
        [ordered]@{
            name        = 'list_creator_instances'
            description = 'Shows how this session is connected to MuLiN Creator: the plugin ' +
                'version, the Creator version its tool list was taken from, the windows this ' +
                'session has attached, and every Creator window found (port, pid, open project and ' +
                'its title, version, whether it has finished starting, whether it answers). Use it ' +
                'whenever the connection is in doubt instead of guessing. A window stuck behind a ' +
                'dialog still appears and can be attached so list_dialogs / click_dialog_button can ' +
                'close it. catalogMatch is false for a window whose version differs from the one the ' +
                'tool list was taken from — some tools may then be missing or unsupported.'
            inputSchema = [ordered]@{
                type                 = 'object'
                properties           = [ordered]@{}
                additionalProperties = $false
            }
        },
        [ordered]@{
            name        = 'attach_creator'
            description = 'Attaches a running MuLiN Creator window to this session. Give the ' +
                'project the user named (its name or path), or the pid or port of a window found ' +
                'with list_creator_instances; every clue given must match, and exactly one window ' +
                'must match. A session can attach several windows (for example to copy from one ' +
                'project into another); once two or more are attached, every tool call must say ' +
                'which one with the "window" argument. Other sessions may use the same window at ' +
                'the same time. The result carries a warning when the window''s Creator version ' +
                'differs from the one this plugin''s tool list was taken from.'
            inputSchema = [ordered]@{
                type                 = 'object'
                properties           = [ordered]@{
                    project   = [ordered]@{ type = 'string'; description = 'Project name or project path (.mcproj file, older .mdp file, or its folder) open in the window.' }
                    pid       = [ordered]@{ type = 'integer'; description = 'Process id of the window.' }
                    port      = [ordered]@{ type = 'integer'; description = 'Port of the window, from list_creator_instances.' }
                }
                additionalProperties = $false
            }
        },
        [ordered]@{
            name        = 'start_creator'
            description = 'Starts a new MuLiN Creator window (optionally opening a project), waits ' +
                'until it has finished starting, and attaches it to this session. Use it when the ' +
                'task calls for a Creator of its own; this is the only way to start Creator. The ' +
                'result lists dialogs already open in the new window (for example a recovery ' +
                'prompt) — handle them with list_dialogs / click_dialog_button. Close the window ' +
                'with close_creator when done. The result carries a warning when the window''s ' +
                'Creator version differs from the one this plugin''s tool list was taken from.'
            inputSchema = [ordered]@{
                type                 = 'object'
                properties           = [ordered]@{
                    project = [ordered]@{ type = 'string'; description = 'Path of a project file (.mcproj, or the older .mdp) to open in the new window.' }
                }
                additionalProperties = $false
            }
        },
        [ordered]@{
            name        = 'detach_creator'
            description = 'Lets go of a Creator window this session attached. The window stays open. ' +
                'Use close_creator to close a window instead.'
            inputSchema = [ordered]@{
                type                 = 'object'
                properties           = [ordered]@{
                    window = [ordered]@{ type = 'string'; description = 'Project name, project path, or port of the attached window. May be omitted when only one window is attached.' }
                }
                additionalProperties = $false
            }
        }
    )
}

<#
.SYNOPSIS
    A warning when a Creator window is not the version this plugin's tool list was taken from, or $null.
.DESCRIPTION
    The bridge answers tools/list from the bundled catalog, not from the window. When the versions
    differ, tools added after the catalog's Creator are not offered and tools since removed answer
    creator.tool_unsupported — nothing else would tell the caller. Either version unknown: no warning.
#>
function Get-McpCatalogMismatch
{
    param([string]$CreatorVersion = '', [string]$CatalogVersion = '')

    if ([string]::IsNullOrWhiteSpace($CreatorVersion) -or [string]::IsNullOrWhiteSpace($CatalogVersion) -or
            ($CreatorVersion -eq $CatalogVersion)) {
        return $null
    }
    return [ordered]@{
        code                  = 'catalog.version_mismatch'
        message               = ("This plugin's tool list was taken from MuLiN Creator $CatalogVersion, but this window is " +
                                 "$CreatorVersion. Tools added since are not offered, and tools since removed answer " +
                                 'creator.tool_unsupported. If a tool the user expects is missing, tell them; a plugin ' +
                                 'version that matches their Creator resolves it.')
        creatorVersion        = $CreatorVersion
        catalogCreatorVersion = $CatalogVersion
    }
}

<#
.SYNOPSIS
    Implements list_creator_instances as a pure function of the lock files, a ping callback,
    and the windows this session has attached.
#>
function Invoke-McpListCreatorInstancesTool
{
    param([array]$Locks, [Parameter(Mandatory)][scriptblock]$PingTest, [array]$Attached = @(),
          [string]$PluginVersion = '', [string]$CatalogVersion = '')

    $instances = @(Get-McpInstanceCandidates -Locks $Locks -PingTest $PingTest -Attached $Attached | ForEach-Object {
        [ordered]@{
            port              = $_.port
            pid               = $_.pid
            projectPath       = $_.projectPath
            title             = $_.title
            version           = $_.version
            catalogMatch      = ($null -eq (Get-McpCatalogMismatch -CreatorVersion $_.version -CatalogVersion $CatalogVersion))
            ready             = $_.ready
            alive             = $_.alive
            attachedBySession = $_.attachedBySession
        }
    })
    $attachedValue = @(@($Attached) | ForEach-Object {
        [ordered]@{ port = [int]$_.port; pid = [int]$_.pid; projectPath = $_.projectPath; title = $_.title }
    })
    return [ordered]@{
        pluginVersion         = $PluginVersion
        catalogCreatorVersion = $CatalogVersion
        attached              = $attachedValue
        instances             = $instances
    }
}

<#
.SYNOPSIS
    Implements attach_creator's choice — the one answering window that matches every clue given.
.OUTPUTS
    {Ok; Instance; Code; Message; Detail}
#>
function Invoke-McpAttachCreatorTool
{
    param([array]$Locks, [Parameter(Mandatory)][scriptblock]$PingTest,
          [string]$Project = '', [int]$ProcessId = 0, [int]$Port = 0)

    if ([string]::IsNullOrWhiteSpace($Project) -and ($ProcessId -eq 0) -and ($Port -eq 0)) {
        return [pscustomobject]@{ Ok = $false; Instance = $null; Code = 'params.invalid'; Detail = $null
            Message = 'attach_creator needs at least one of "project", "pid", or "port".' }
    }

    $matching = @($Locks | Where-Object { & $PingTest $_ })
    if ($Port -ne 0) {
        $matching = @($matching | Where-Object { [int]$_.port -eq $Port })
    }
    if ($ProcessId -ne 0) {
        $matching = @($matching | Where-Object { [int]$_.pid -eq $ProcessId })
    }
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        # Only the path and title steps — a project is never a port number.
        $byProject = @(Select-McpLocksByTarget -Locks $matching -Target $Project)
        $matching = @($byProject | Where-Object { -not (([string]$Project).Trim() -match '^\d+$' -and [string]$_.port -eq ([string]$Project).Trim()) })
    }

    if ($matching.Count -eq 1) {
        return [pscustomobject]@{ Ok = $true; Instance = $matching[0]; Code = $null; Message = $null; Detail = $null }
    }
    $candidates = @(Get-McpInstanceCandidates -Locks $Locks -PingTest $PingTest)
    if ($matching.Count -gt 1) {
        return [pscustomobject]@{ Ok = $false; Instance = $null; Code = 'creator.target_ambiguous'
            Message = 'More than one MuLiN Creator window matches. Add the port to choose one, or ask the user which one.'
            Detail = [ordered]@{ candidates = @(Get-McpInstanceCandidates -Locks $matching -PingTest $PingTest) } }
    }
    return [pscustomobject]@{ Ok = $false; Instance = $null; Code = 'creator.instance_not_found'
        Message = 'No answering MuLiN Creator window matches. Check the candidates; if the window the user means is not running, ask them or use start_creator.'
        Detail = [ordered]@{ candidates = $candidates } }
}

#endregion

#region Starting Creator

<#
.SYNOPSIS
    The MuLiN Creator executable start_creator launches, or $null.
.DESCRIPTION
    In order: MULIN_CREATOR_EXE (a developer pointing at their own build), the folder the
    current installer records, then the folder the older InstallShield installer recorded.
    Candidates whose file does not exist are skipped. -RegistryReader is param($key, $name) and
    returns the value or $null — the tests replace it.
#>
function Get-McpCreatorExecutablePath
{
    param([scriptblock]$RegistryReader = {
        param($key, $name)
        try {
            return (Get-ItemProperty -LiteralPath $key -Name $name -ErrorAction Stop).$name
        } catch {
            return $null
        }
    })

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:MULIN_CREATOR_EXE)) {
        $candidates += $env:MULIN_CREATOR_EXE
    }
    $sources = @(
        @('HKLM:\SOFTWARE\MXOn Corporation\MuLiN Creator', 'InstallFolder'),
        @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\InstallShield_{BA57CF96-D14A-4425-9EBA-0CB90D37C0CC}', 'InstallLocation')
    )
    foreach ($source in $sources) {
        $folder = & $RegistryReader $source[0] $source[1]
        if (-not [string]::IsNullOrWhiteSpace([string]$folder)) {
            $candidates += (Join-Path ([string]$folder).TrimEnd('\') 'MuLiN Creator.exe')
        }
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    return $null
}

<#
.SYNOPSIS
    Waits until the lock file of a process says ready (or has no "ready" field — an older
    Creator), polling every 250 ms.
.OUTPUTS
    {Lock (the last lock seen for that pid, or $null); TimedOut}
#>
function Wait-McpLockReady
{
    param([Parameter(Mandatory)][string]$LockDirectory, [Parameter(Mandatory)][int]$ProcessId,
          [int]$TimeoutSeconds = 120, [switch]$RequireProject)

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $lock = $null
    while ($true) {
        $lock = @(Get-McpLockInfos -LockDirectory $LockDirectory | Where-Object { [int]$_.pid -eq $ProcessId }) | Select-Object -First 1
        $hasProject = ($null -ne $lock) -and ((Get-McpLockField $lock 'projectPath') -ne '')
        if (($null -ne $lock) -and (Test-McpLockReady $lock) -and ($hasProject -or -not $RequireProject)) {
            return [pscustomobject]@{ Lock = $lock; TimedOut = $false }
        }
        if ((Get-Date) -ge $deadline) {
            return [pscustomobject]@{ Lock = $lock; TimedOut = $true }
        }
        Start-Sleep -Milliseconds 250
    }
}

#endregion

#region Session identity

<#
.SYNOPSIS
    Who this session is, for Creator's status bar — made once per bridge
    process, which is once per client session.
#>
function New-McpSessionIdentity
{
    $startedAt = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
    return [pscustomobject]@{
        SessionId       = [guid]::NewGuid().ToString()
        BridgePid       = $PID
        BridgeStartedAt = $startedAt
        Cwd             = (Get-Location).ProviderPath
    }
}

<#
.SYNOPSIS
    The session headers sent with every request to Creator. Client name, client version and the
    working folder are percent-encoded UTF-8 — header values are ASCII.
#>
function New-McpSessionHeaders
{
    param([Parameter(Mandatory)]$Identity, [string]$ClientName = '', [string]$ClientVersion = '')

    return [ordered]@{
        'X-Mulin-Session' = [string]$Identity.SessionId
        'X-Mulin-Client'  = [Uri]::EscapeDataString($ClientName) + '/' + [Uri]::EscapeDataString($ClientVersion)
        'X-Mulin-Bridge'  = "$($Identity.BridgePid);$($Identity.BridgeStartedAt)"
        'X-Mulin-Cwd'     = [Uri]::EscapeDataString([string]$Identity.Cwd)
    }
}

<#
.SYNOPSIS
    Takes the bridge's own "window" argument out of a parsed tools/call. Creator never sees it.
.OUTPUTS
    {Window (string, '' when absent); BodyBytes (the rebuilt body, or $null when unchanged)}.
    The body is rebuilt only when the argument was there, so every other call is forwarded
    byte for byte.
#>
function Remove-McpWindowArgument
{
    param([Parameter(Mandatory)]$Parsed)

    $params = $null
    if ($null -ne $Parsed.PSObject.Properties['params']) {
        $params = $Parsed.params
    }
    if (($null -eq $params) -or ($null -eq $params.PSObject.Properties['arguments']) -or ($null -eq $params.arguments)) {
        return [pscustomobject]@{ Window = ''; BodyBytes = $null }
    }
    $arguments = $params.arguments
    if ($null -eq $arguments.PSObject.Properties['window']) {
        return [pscustomobject]@{ Window = ''; BodyBytes = $null }
    }
    $window = [string]$arguments.window
    $arguments.PSObject.Properties.Remove('window')
    $json = $Parsed | ConvertTo-Json -Depth 100 -Compress
    return [pscustomobject]@{ Window = $window; BodyBytes = [Text.Encoding]::UTF8.GetBytes($json) }
}

<#
.SYNOPSIS
    Whether a tools/call response line is a successful tool result.
#>
function Test-McpToolResultOk
{
    param([string]$Line)

    if ([string]::IsNullOrEmpty($Line)) {
        return $false
    }
    return [regex]::IsMatch($Line, '"isError"\s*:\s*false') -and -not [regex]::IsMatch($Line, '^\s*\{[^{]*"error"\s*:')
}

<#
.SYNOPSIS
    Sends one of Creator's own session methods (mulin/detach) — best effort,
    with a short timeout, never throwing.
#>
function Send-McpSessionMethod
{
    param([Parameter(Mandatory)][System.Net.Http.HttpClient]$HttpClient, [Parameter(Mandatory)]$Lock,
          [Parameter(Mandatory)][string]$Method, [System.Collections.IDictionary]$Headers)

    try {
        $body = [Text.Encoding]::UTF8.GetBytes('{"jsonrpc":"2.0","id":0,"method":"' + $Method + '"}')
        Send-McpBody -HttpClient $HttpClient -Url $Lock.mcpUrl -Token $Lock.token -BodyBytes $body `
            -TimeoutMilliseconds 2000 -Headers $Headers | Out-Null
        return $true
    } catch {
        return $false
    }
}

#endregion

#region Diagnostics (-Doctor)

<#
.SYNOPSIS
    Prints, in six items, whether it found a Creator to connect to, and if not, why. Does not
    act as a bridge.
#>
# The plugin's own version, read straight from its manifest. Derived from this script's
# location rather than $env:CLAUDE_PLUGIN_ROOT: that variable is expanded by the client when
# it builds the command line out of .mcp.json, and is not guaranteed to exist in the process
# environment. Diagnostics must never fail over a missing or malformed manifest, so anything
# unreadable reports as 'unknown' rather than throwing.
function Get-PluginVersion
{
    $manifest = Join-Path (Split-Path -Parent $PSScriptRoot) '.claude-plugin/plugin.json'
    if (-not (Test-Path -LiteralPath $manifest)) {
        return 'unknown'
    }
    try {
        $version = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).version
    } catch {
        # -Version Latest turns a missing 'version' property into an exception too, so this
        # covers both unparsable JSON and a manifest without the field.
        return 'unknown'
    }
    if ([string]::IsNullOrWhiteSpace($version)) {
        return 'unknown'
    }
    return $version
}

function Invoke-McpDoctor
{
    param(
        [int]$Port = 0,
        [string]$LockDirectory = (Get-McpLockDirectoryPath)
    )

    <#
        Pins stdout to UTF-8. Windows PowerShell sends redirected output through the console
        code page (CP949 on Korean Windows), which corrupts Korean text for anything reading
        it as UTF-8 (shell capture, log files). -Doctor is diagnostic text meant for a human,
        so pinning it here is safe — bridge mode takes a different path that never touches
        the console.
    #>
    [Console]::OutputEncoding = [Text.Encoding]::UTF8

    Write-Host '=== MuLiN MCP Bridge Diagnostics ===' -ForegroundColor Cyan
    Write-Host ''

    # Which plugin this bridge came out of. Read together with the Creator versions in
    # section 2, this is what tells whether the two are a matching set — CHANGELOG.md at the
    # repository root records which Creator each plugin release needs.
    Write-Host "Plugin: mulin-creator $(Get-PluginVersion)"
    $catalog = Read-McpCatalog -Path (Get-McpCatalogPath)
    Write-Host "Catalog: Creator $($catalog.CreatorVersion)"
    if ($null -ne $catalog.Error) {
        Write-Host "   $($catalog.Error)"
    }
    Write-Host ''

    # 1. Does the lock directory exist
    Write-Host '1. Lock directory' -ForegroundColor Yellow
    Write-Host "   $LockDirectory"
    $directoryExists = Test-Path -Path $LockDirectory
    if ($directoryExists) {
        Write-Host '   Exists'
    } else {
        Write-Host '   Does not exist — Creator may never have been started, or the MCP server may be off.'
    }
    Write-Host ''

    # 2. *.lock listing — port, pid, project, version, start time
    # Wrapped in @() — if there are 0 or 1 candidates, PowerShell returns $null or a scalar
    # instead of an array, and .Count access fails under StrictMode.
    $locks = @(Get-McpLockInfos -LockDirectory $LockDirectory)
    Write-Host "2. Lock file list ($($locks.Count) found)" -ForegroundColor Yellow
    if ($locks.Count -eq 0) {
        Write-Host '   None'
    } else {
        foreach ($lock in $locks) {
            Write-Host "   port $($lock.port) - pid $($lock.pid) - project '$(Get-McpLockField $lock 'title')' at '$($lock.projectPath)' - ready $(Test-McpLockReady $lock) - version $($lock.version) - started $($lock.startedAt)"
        }
    }
    Write-Host ''

    $httpClient = New-Object System.Net.Http.HttpClient
    $httpClient.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

    # 3. Ping each candidate — does it respond
    Write-Host '3. Ping response' -ForegroundColor Yellow
    $pingResults = @{}
    if ($locks.Count -eq 0) {
        Write-Host '   No targets'
    }
    foreach ($lock in $locks) {
        # The pid check is local and instant; a dead process never gets a ping at all (see
        # Test-McpProcessAlive) — most stale lock files are exactly this case.
        $alive = $false
        if (Test-McpProcessAlive -ProcessId ([int]$lock.pid)) {
            $alive = Test-McpPing -HttpClient $httpClient -Url $lock.mcpUrl -Token $lock.token
        }
        $pingResults[[int]$lock.port] = $alive
        $mark = 'no response'
        if ($alive) {
            $mark = 'responded'
        }
        Write-Host "   port $($lock.port): $mark"
    }
    Write-Host ''

    # 4. Is MULIN_MCP_PORT set
    Write-Host '4. Port specification' -ForegroundColor Yellow
    $portResolution = Resolve-McpPreferredPort -Port $Port
    if ($Port -ne 0) {
        Write-Host "   Specified via -Port: $Port"
    } elseif ($null -ne $portResolution.Error) {
        # Diagnostics do not stop here — report that the value is wrong and keep going with
        # automatic selection. A human needs to know that "the specification was ignored" too.
        Write-Host "   $($portResolution.Error)"
        Write-Host '   Ignoring the specification and falling back to automatic selection.'
    } elseif ($portResolution.Port -ne 0) {
        Write-Host "   Specified via the MULIN_MCP_PORT environment variable: $($portResolution.Port)"
    } else {
        Write-Host '   Not specified (automatic selection)'
    }
    Write-Host ''

    # 5. Where a tools/call would go right now
    $preferredPort = $portResolution.Port
    $pingTest = {
        param($lock)
        $key = [int]$lock.port
        if ($pingResults.ContainsKey($key)) {
            return $pingResults[$key]
        }
        return $false
    }
    $selection = Resolve-McpTarget -Locks $locks -PingTest $pingTest -Attached @() -AutoAttachAvailable $true `
        -PinnedPort $preferredPort

    Write-Host '5. Target resolution' -ForegroundColor Yellow
    if ($null -ne $selection.Target) {
        Write-Host "   Choosing port $($selection.Target.port) (pid $($selection.Target.pid))."
    } elseif ($null -ne $selection.Code) {
        Write-Host "   $($selection.Message)"
    }
    Write-Host ''

    # 6. One line on what to do next
    Write-Host '6. Next step' -ForegroundColor Yellow
    if ($null -ne $selection.Target) {
        Write-Host '   Ready — tool calls go to this window. Nothing to do.'
    } elseif ($selection.Code -eq 'creator.not_running') {
        Write-Host '   Start MuLiN Creator. The session does not need to be restarted — the next tool call connects.'
    } else {
        Write-Host '   Several windows — tell the AI which project to use; it attaches that window.'
    }
}

#endregion

#region Bridge body

<#
.SYNOPSIS
    The bridge body. Answers initialize/tools/list/ping itself, immediately, and resolves a
    target Creator window fresh for every tools/call — never waits for or exits over a
    missing Creator (design §4).
#>
function Start-McpBridgeLoop
{
    param([int]$Port = 0)

    <#
        None of stdin, stdout, or stderr pass through the console code page. A UTF-8 (no BOM)
        StreamReader/StreamWriter is laid directly over OpenStandardInput/Output/Error, with
        AutoFlush turned on. [Console]::InputEncoding assignment is not used — it throws on
        some hosts when the input is a pipe.
    #>
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $utf8NoBom)
    $writer = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), $utf8NoBom)
    $errWriter = New-Object System.IO.StreamWriter([Console]::OpenStandardError(), $utf8NoBom)
    $writer.AutoFlush = $true
    $errWriter.AutoFlush = $true

    <#
        The line terminator is pinned to LF — StreamWriter's Windows default is CRLF. Since
        MCP separates messages only by line breaks, a leftover CR can look like a stray byte
        stuck after the JSON, depending on the client. LF is kept because it is safe for any
        client.
    #>
    $writer.NewLine = "`n"
    $errWriter.NewLine = "`n"

    $httpClient = New-Object System.Net.Http.HttpClient
    $httpClient.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

    <#
        A bad -Port / MULIN_MCP_PORT is reported, but the bridge does not exit — an exit is
        recorded by the client as "failed to connect" and cached, so the session would have no
        tools at all. The typo is ignored and automatic resolution is used instead.
    #>
    $portResolution = Resolve-McpPreferredPort -Port $Port
    if ($null -ne $portResolution.Error) {
        $errWriter.WriteLine("$($portResolution.Error) Ignoring it and choosing the Creator window automatically.")
    }
    $pinnedPort = $portResolution.Port
    $lockDirectory = Get-McpLockDirectoryPath
    $pluginVersion = Get-PluginVersion

    $catalog = Read-McpCatalog -Path (Get-McpCatalogPath)
    if ($null -ne $catalog.Error) {
        $errWriter.WriteLine($catalog.Error)
    }

    <#
        Session state. $attached holds the windows this session attached ({port, pid,
        projectPath, title}); there is no implicit "current" window (design D4). Automatic
        attaching is allowed only until the session first holds a window.
    #>
    $identity = New-McpSessionIdentity
    $clientName = ''
    $clientVersion = ''
    $attached = @()
    $autoAttachAvailable = $true

    while ($null -ne ($line = $reader.ReadLine())) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $hasId = $false
        $requestId = $null
        try {
            # A fresh memoizing ping callback for this line only — never carried over to the
            # next one (see New-McpMemoizingPingTest).
            $pingHarness = New-McpMemoizingPingTest -HttpClient $httpClient
            $pingTest = $pingHarness.Test
            $processAliveTest = { param($processId) Test-McpProcessAlive -ProcessId $processId }
            $sessionHeaders = New-McpSessionHeaders -Identity $identity -ClientName $clientName -ClientVersion $clientVersion

            $parsed = $null
            try {
                $parsed = $line | ConvertFrom-Json
            } catch {
                $writer.WriteLine((New-McpRpcErrorJson -Id $null -Code -32700 -Message 'Parse error: the line is not JSON.'))
                continue
            }
            if ($null -eq $parsed) {
                continue
            }

            $hasId = $null -ne $parsed.PSObject.Properties['id']
            $requestId = $null
            if ($hasId) {
                $requestId = $parsed.id
            }
            $rpcMethod = ''
            if ($null -ne $parsed.PSObject.Properties['method']) {
                $rpcMethod = [string]$parsed.method
            }
            $params = $null
            if ($null -ne $parsed.PSObject.Properties['params']) {
                $params = $parsed.params
            }

            # Notifications carry no id and get no answer. Only a cancellation is worth passing
            # on — to every window this session holds, since the bridge does not track which
            # one a request id went to. A window that does not know the id ignores it.
            if (-not $hasId) {
                if ($rpcMethod -eq 'notifications/cancelled') {
                    foreach ($entry in $attached) {
                        $lock = @(Get-McpLockInfos -LockDirectory $lockDirectory | Where-Object { Test-McpInstanceMatches $entry $_ }) | Select-Object -First 1
                        if (($null -eq $lock) -or -not (Test-McpProcessAlive -ProcessId ([int]$lock.pid))) {
                            continue
                        }
                        try {
                            # A short timeout — nothing waits on a notification's result.
                            Send-McpBody -HttpClient $httpClient -Url $lock.mcpUrl -Token $lock.token `
                                -BodyBytes ([Text.Encoding]::UTF8.GetBytes($line)) -TimeoutMilliseconds 2000 -Headers $sessionHeaders | Out-Null
                        } catch {
                            # Best effort — the call it cancels reports its own outcome.
                        }
                    }
                }
                continue
            }

            if ($rpcMethod -eq 'initialize') {
                $requested = ''
                if (($null -ne $params) -and ($null -ne $params.PSObject.Properties['protocolVersion'])) {
                    $requested = [string]$params.protocolVersion
                }
                if (($null -ne $params) -and ($null -ne $params.PSObject.Properties['clientInfo']) -and ($null -ne $params.clientInfo)) {
                    if ($null -ne $params.clientInfo.PSObject.Properties['name']) {
                        $clientName = [string]$params.clientInfo.name
                    }
                    if ($null -ne $params.clientInfo.PSObject.Properties['version']) {
                        $clientVersion = [string]$params.clientInfo.version
                    }
                }
                $writer.WriteLine((New-McpInitializeJson -Id $requestId -RequestedVersion $requested -PluginVersion $pluginVersion))
                continue
            }
            if ($rpcMethod -eq 'ping') {
                $writer.WriteLine('{"jsonrpc":"2.0","id":' + (ConvertTo-McpIdJson $requestId) + ',"result":{}}')
                continue
            }
            if ($rpcMethod -eq 'tools/list') {
                $writer.WriteLine((New-McpToolsListJson -Id $requestId -CatalogToolsJson $catalog.ToolsJson))
                continue
            }
            if ($rpcMethod -ne 'tools/call') {
                $writer.WriteLine((New-McpRpcErrorJson -Id $requestId -Code -32601 -Message "Method not supported: $rpcMethod"))
                continue
            }

            $toolName = ''
            $toolArgs = $null
            if ($null -ne $params) {
                if ($null -ne $params.PSObject.Properties['name']) {
                    $toolName = [string]$params.name
                }
                if ($null -ne $params.PSObject.Properties['arguments']) {
                    $toolArgs = $params.arguments
                }
            }

            if ($toolName -eq 'list_creator_instances') {
                $value = Invoke-McpListCreatorInstancesTool -Locks @(Get-McpLockInfos -LockDirectory $lockDirectory) `
                    -PingTest $pingTest -Attached $attached -PluginVersion $pluginVersion -CatalogVersion $catalog.CreatorVersion
                $writer.WriteLine((New-McpToolResultJson -Id $requestId -Value $value))
                continue
            }

            if ($toolName -eq 'attach_creator') {
                $projectArg = ''
                $pidArg = 0
                $portArg = 0
                if ($null -ne $toolArgs) {
                    if ($null -ne $toolArgs.PSObject.Properties['project']) {
                        $projectArg = [string]$toolArgs.project
                    }
                    if ($null -ne $toolArgs.PSObject.Properties['pid']) {
                        [void][int]::TryParse([string]$toolArgs.pid, [ref]$pidArg)
                    }
                    if ($null -ne $toolArgs.PSObject.Properties['port']) {
                        [void][int]::TryParse([string]$toolArgs.port, [ref]$portArg)
                    }
                }

                $outcome = Invoke-McpAttachCreatorTool -Locks @(Get-McpLockInfos -LockDirectory $lockDirectory) `
                    -PingTest $pingTest -Project $projectArg -ProcessId $pidArg -Port $portArg
                if (-not $outcome.Ok) {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code $outcome.Code -Message $outcome.Message -Detail $outcome.Detail))
                    continue
                }
                $instance = $outcome.Instance
                if (@($attached | Where-Object { Test-McpInstanceMatches $_ $instance }).Count -eq 0) {
                    $attached += [pscustomobject]@{ port = [int]$instance.port; pid = [int]$instance.pid
                        projectPath = (Get-McpLockField $instance 'projectPath'); title = (Get-McpLockField $instance 'title') }
                }
                $autoAttachAvailable = $false
                $value = Invoke-McpListCreatorInstancesTool -Locks @() -PingTest $pingTest -Attached $attached `
                    -PluginVersion $pluginVersion -CatalogVersion $catalog.CreatorVersion
                $answer = [ordered]@{ attached = $value.attached }
                $mismatch = Get-McpCatalogMismatch -CreatorVersion (Get-McpLockField $instance 'version') -CatalogVersion $catalog.CreatorVersion
                if ($null -ne $mismatch) {
                    $answer['warning'] = $mismatch
                }
                $writer.WriteLine((New-McpToolResultJson -Id $requestId -Value $answer))
                continue
            }

            if ($toolName -eq 'start_creator') {
                # A session that asked for its own window never falls back to someone else's, even
                # when starting fails.
                $autoAttachAvailable = $false
                $projectArg = ''
                if (($null -ne $toolArgs) -and ($null -ne $toolArgs.PSObject.Properties['project'])) {
                    $projectArg = [string]$toolArgs.project
                }
                if ($projectArg -ne '') {
                    $fullProject = Resolve-McpProjectArgument -Project $projectArg -BaseDirectory (Get-Location).ProviderPath
                    if ($null -eq $fullProject) {
                        $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'project.file_not_found' -Message (
                            "No project file at '$projectArg'. Give the path of an existing project file (.mcproj or .mdp), or omit project.")))
                        continue
                    }
                    $projectArg = $fullProject
                }
                $exePath = Get-McpCreatorExecutablePath
                if ($null -eq $exePath) {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.executable_not_found' -Message (
                        'MuLiN Creator does not seem to be installed on this PC, so it cannot be started. Tell the user.')))
                    continue
                }
                $startArgs = @{ FilePath = $exePath; WorkingDirectory = (Split-Path -Parent $exePath); PassThru = $true }
                if ($projectArg -ne '') {
                    $startArgs.ArgumentList = '"' + $projectArg + '"'
                }
                $process = Start-Process @startArgs
                $waited = Wait-McpLockReady -LockDirectory $lockDirectory -ProcessId $process.Id -TimeoutSeconds 120
                if (($null -eq $waited.Lock) -or $waited.TimedOut) {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.start_timeout' -Message (
                        "MuLiN Creator was started (pid $($process.Id)) but did not finish starting within 120 seconds. " +
                        'It was left running. Check list_creator_instances, and tell the user if it does not appear.') `
                        -Detail ([ordered]@{ pid = [int]$process.Id })))
                    continue
                }
                $lock = $waited.Lock
                if ($projectArg -ne '') {
                    <#
                        "ready" means the main window is up; Creator opens the project given on its
                        command line a moment later. Wait for it to show in the lock, so the result
                        names the project — but not for long: a startup dialog (a recovery prompt)
                        can hold the opening until the user answers, and the dialogs are reported below.
                    #>
                    $withProject = Wait-McpLockReady -LockDirectory $lockDirectory -ProcessId $process.Id -TimeoutSeconds 15 -RequireProject
                    if ($null -ne $withProject.Lock) {
                        $lock = $withProject.Lock
                    }
                }
                $attached += [pscustomobject]@{ port = [int]$lock.port; pid = [int]$lock.pid
                    projectPath = (Get-McpLockField $lock 'projectPath'); title = (Get-McpLockField $lock 'title') }

                # Dialogs already open in the new window (a recovery prompt, a crash notice) —
                # reported, not answered: they are the user's decisions.
                $dialogs = $null
                try {
                    $dialogBody = [Text.Encoding]::UTF8.GetBytes('{"jsonrpc":"2.0","id":0,"method":"tools/call","params":{"name":"list_dialogs","arguments":{}}}')
                    $dialogResult = Send-McpBody -HttpClient $httpClient -Url $lock.mcpUrl -Token $lock.token `
                        -BodyBytes $dialogBody -TimeoutMilliseconds 10000 -Headers $sessionHeaders
                    $dialogParsed = [Text.Encoding]::UTF8.GetString($dialogResult.Bytes) | ConvertFrom-Json
                    if (($null -ne $dialogParsed.PSObject.Properties['result']) -and ($null -ne $dialogParsed.result.PSObject.Properties['structuredContent'])) {
                        $dialogs = $dialogParsed.result.structuredContent
                    }
                } catch {
                    $dialogs = $null
                }
                $answer = [ordered]@{
                    port        = [int]$lock.port
                    pid         = [int]$lock.pid
                    projectPath = Get-McpLockField $lock 'projectPath'
                    title       = Get-McpLockField $lock 'title'
                    dialogs     = $dialogs
                }
                $mismatch = Get-McpCatalogMismatch -CreatorVersion (Get-McpLockField $lock 'version') -CatalogVersion $catalog.CreatorVersion
                if ($null -ne $mismatch) {
                    $answer['warning'] = $mismatch
                }
                $writer.WriteLine((New-McpToolResultJson -Id $requestId -Value $answer))
                continue
            }

            if ($toolName -eq 'detach_creator') {
                $windowArg = ''
                if (($null -ne $toolArgs) -and ($null -ne $toolArgs.PSObject.Properties['window'])) {
                    $windowArg = [string]$toolArgs.window
                }
                $chosen = @()
                if ([string]::IsNullOrWhiteSpace($windowArg)) {
                    if (@($attached).Count -eq 1) {
                        $chosen = @($attached)
                    }
                } else {
                    $chosen = @(Select-McpLocksByTarget -Locks $attached -Target $windowArg)
                }
                if ($chosen.Count -ne 1) {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.window_not_attached' -Message (
                        'Name exactly one attached window with "window" (project name, project path, or port). ' +
                        'list_creator_instances shows the attached windows.')))
                    continue
                }
                $entry = $chosen[0]
                $lock = @(Get-McpLockInfos -LockDirectory $lockDirectory | Where-Object { Test-McpInstanceMatches $entry $_ }) | Select-Object -First 1
                if ($null -ne $lock) {
                    [void](Send-McpSessionMethod -HttpClient $httpClient -Lock $lock -Method 'mulin/detach' -Headers $sessionHeaders)
                }
                $attached = @($attached | Where-Object { -not (Test-McpInstanceMatches $_ $entry) })
                $autoAttachAvailable = $false
                $writer.WriteLine((New-McpToolResultJson -Id $requestId -Value ([ordered]@{ detached = [ordered]@{ port = [int]$entry.port; pid = [int]$entry.pid } })))
                continue
            }

            $strip = Remove-McpWindowArgument -Parsed $parsed
            $windowArg = $strip.Window
            $bodyBytes = $strip.BodyBytes
            if ($null -eq $bodyBytes) {
                $bodyBytes = [Text.Encoding]::UTF8.GetBytes($line)
            }
            $resolution = $null
            $sendResult = $null
            $sendError = $null

            <#
                At most two attempts. The second happens only after connection-refused — the
                request never reached anyone, so re-resolving and sending again cannot apply
                anything twice. Any other failure is not retried: Creator may already be running
                the call.
            #>
            for ($attempt = 0; $attempt -lt 2; $attempt++) {
                $resolution = Resolve-McpTarget -Locks @(Get-McpLockInfos -LockDirectory $lockDirectory) `
                    -PingTest $pingTest -Attached $attached -AutoAttachAvailable $autoAttachAvailable `
                    -Target $windowArg -PinnedPort $pinnedPort -ProcessAliveTest $processAliveTest
                if (($resolution.Code -eq 'creator.not_responding') -and ($attempt -eq 0)) {
                    # The lock was probably read mid-rewrite — read it once more with a fresh ping.
                    Start-Sleep -Milliseconds 200
                    $pingHarness.Cache.Remove([int]$resolution.Detail.port)
                    continue
                }
                if ($null -eq $resolution.Target) {
                    break
                }
                $sendError = $null
                try {
                    $sendResult = Send-McpBody -HttpClient $httpClient -Url $resolution.Target.mcpUrl `
                        -Token $resolution.Target.token -BodyBytes $bodyBytes -Headers $sessionHeaders
                } catch {
                    $sendError = $_
                }
                if (($null -eq $sendError) -or (-not (Test-IsConnectionRefused $sendError))) {
                    break
                }
                # Connection refused — the port just failed, so it is not "alive" any more no
                # matter what the memoized cache says from a moment ago.
                $pingHarness.Cache[[int]$resolution.Target.port] = $false
            }
            # Refused means the request reached no one, however many sends there were (a
            # not_responding retry above re-resolves without sending).
            $sendRefused = ($null -ne $sendError) -and (Test-IsConnectionRefused $sendError)

            # Windows found gone are dropped for good — the session never follows a window to
            # another process (design D6).
            foreach ($gone in @($resolution.Gone)) {
                $attached = @($attached | Where-Object { -not (Test-McpInstanceMatches $_ $gone) })
            }

            if ($null -eq $resolution.Target) {
                $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code $resolution.Code -Message $resolution.Message -Detail $resolution.Detail))
                continue
            }

            $target = $resolution.Target
            if ($null -ne $sendError) {
                if ($sendRefused) {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.connection_lost' -Message (
                        "This call did not reach MuLiN Creator (port $($target.port), pid $($target.pid) refused the " +
                        'connection) — nothing was applied. Retry the same call.') `
                        -Detail ([ordered]@{ port = [int]$target.port; pid = [int]$target.pid; reason = $sendError.Exception.Message })))
                } else {
                    $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.connection_lost' -Message (
                        "The connection to MuLiN Creator (port $($target.port), pid $($target.pid)) broke during this call, " +
                        'so whether it took effect is unknown. Query the current state (for example ' +
                        'get_creator_status or the matching get_* tool) before sending it again.') `
                        -Detail ([ordered]@{ port = [int]$target.port; pid = [int]$target.pid; reason = $sendError.Exception.Message })))
                }
                continue
            }

            # The call reached Creator. An automatically chosen window becomes attached now.
            if ($resolution.AutoAttached) {
                $attached += [pscustomobject]@{ port = [int]$target.port; pid = [int]$target.pid
                    projectPath = (Get-McpLockField $target 'projectPath'); title = (Get-McpLockField $target 'title') }
                $autoAttachAvailable = $false
            }

            $text = [Text.Encoding]::UTF8.GetString($sendResult.Bytes)
            $resolved = Resolve-McpResponseLine -StatusCode $sendResult.StatusCode -BodyText $text -RequestId $requestId -HasId $true

            if (Test-McpUnknownToolResponse $resolved.Line) {
                $windowVersion = Get-McpLockField $target 'version'
                $writer.WriteLine((New-McpToolErrorJson -Id $requestId -Code 'creator.tool_unsupported' -Message (
                    "The MuLiN Creator this call went to (version $windowVersion) does not have the tool '$toolName'. " +
                    "This plugin's tool list was taken from Creator $($catalog.CreatorVersion). Tell the user; " +
                    'updating Creator (or using a plugin version that matches it) resolves it.') `
                    -Detail ([ordered]@{ tool = $toolName; creatorVersion = $windowVersion; catalogCreatorVersion = $catalog.CreatorVersion })))
                continue
            }

            # The window was closed on request — this session no longer holds it.
            $dropTarget = ($toolName -eq 'close_creator') -and (Test-McpToolResultOk -Line $resolved.Line)
            if ($dropTarget) {
                $attached = @($attached | Where-Object { -not (Test-McpInstanceMatches $_ $target) })
                $autoAttachAvailable = $false
            } else {
                <#
                    Re-read the window's lock now: an open_project/save_project_as in this very
                    call may have changed its project, and the attached entry carries the project
                    path and title that "window" matches against once the window is gone.
                #>
                $fresh = @(Get-McpLockInfos -LockDirectory $lockDirectory | Where-Object { Test-McpInstanceMatches $target $_ }) | Select-Object -First 1
                if ($null -ne $fresh) {
                    foreach ($entry in $attached) {
                        if (Test-McpInstanceMatches $entry $fresh) {
                            $entry.projectPath = Get-McpLockField $fresh 'projectPath'
                            $entry.title = Get-McpLockField $fresh 'title'
                        }
                    }
                }
            }

            if ($null -ne $resolved.Line) {
                $writer.WriteLine($resolved.Line)
            }
        } catch {
            if ($hasId) {
                $writer.WriteLine((New-McpRpcErrorJson -Id $requestId -Code -32603 -Message "Bridge internal error: $($_.Exception.Message)"))
            }
            $errWriter.WriteLine($_.ScriptStackTrace)
        }
    }

    # stdin closed — the client session ended. Let go of every window (best effort); a window
    # that misses this notices on its own once this process is gone.
    $finalHeaders = New-McpSessionHeaders -Identity $identity -ClientName $clientName -ClientVersion $clientVersion
    foreach ($entry in $attached) {
        $lock = @(Get-McpLockInfos -LockDirectory $lockDirectory | Where-Object { Test-McpInstanceMatches $entry $_ }) | Select-Object -First 1
        if ($null -ne $lock) {
            [void](Send-McpSessionMethod -HttpClient $httpClient -Lock $lock -Method 'mulin/detach' -Headers $finalHeaders)
        }
    }
}

#endregion

<#
    This only actually runs when the file is executed directly. When dot-sourced
    (`. Start-McpBridge.ps1`) just to load the functions above, nothing runs — if what
    follows ran then, it would wait on stdin or terminate the process.
#>
if ($MyInvocation.InvocationName -ne '.') {
    if ($Doctor) {
        Invoke-McpDoctor -Port $Port
        exit 0
    }
    Start-McpBridgeLoop -Port $Port
}
