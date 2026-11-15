# Windows Sandbox agent: runs inside the sandbox (interactive user session),
# polls <Bridge>\inbox for JSON requests and writes JSON responses to <Bridge>\outbox.
# Exit codes: 0 = restart requested (launcher restarts it), 99 = stop for good.
param([string]$Bridge = 'C:\Bridge')

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$AgentVersion = '1.0.0'
$Utf8 = New-Object System.Text.UTF8Encoding $false

$Dirs = @{}
foreach ($d in 'inbox', 'outbox', 'shots', 'files', 'jobs', 'logs') {
    $Dirs[$d] = Join-Path $Bridge $d
    if (-not (Test-Path $Dirs[$d])) { New-Item -ItemType Directory -Force -Path $Dirs[$d] | Out-Null }
}
$StatusFile = Join-Path $Bridge 'status.json'
$LogFile = Join-Path $Dirs.logs 'agent.log'

function Log([string]$msg) {
    try { [IO.File]::AppendAllText($LogFile, ('{0:yyyy-MM-dd HH:mm:ss.fff} {1}{2}' -f (Get-Date), $msg, "`r`n"), $Utf8) } catch {}
}

# ---------------------------------------------------------------- native layer
$nativeSrc = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'native.cs'))
if (-not ('SbxNative' -as [type])) { Add-Type -TypeDefinition $nativeSrc -Language CSharp }
[SbxNative]::MakeDpiAware()
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
# Secure-desktop support (UAC / lock screen / Ctrl+Alt+Del). Loaded for input-desktop detection
# and for arming the SYSTEM helper; see secure-agent.ps1 / secure-broker.ps1.
$secureSrc = Join-Path $PSScriptRoot 'secure.cs'
if ((Test-Path $secureSrc) -and -not ('SbxSecure' -as [type])) {
    try { Add-Type -TypeDefinition ([IO.File]::ReadAllText($secureSrc)) -ReferencedAssemblies System.Drawing } catch {}
}
$script:IsElevated = $false
try {
    $wi = [Security.Principal.WindowsIdentity]::GetCurrent()
    $script:IsElevated = (New-Object Security.Principal.WindowsPrincipal $wi).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}
$script:UiaLoaded = $false
function Use-Uia {
    if (-not $script:UiaLoaded) {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        Add-Type -AssemblyName WindowsBase
        $script:UiaLoaded = $true
    }
}

# ---------------------------------------------------------------- helpers
function Write-JsonFile([string]$path, $obj) {
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 12 -Compress), $Utf8)
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

$script:LastBeat = [DateTime]::MinValue
function Update-Heartbeat([string]$state = 'idle', [switch]$Force) {
    $now = Get-Date
    if (-not $Force -and ($now - $script:LastBeat).TotalSeconds -lt 2) { return }
    $script:LastBeat = $now
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    try {
        Write-JsonFile $StatusFile ([ordered]@{
            agent = $AgentVersion; pid = $PID; state = $state; time = $now.ToString('o'); utc = [DateTime]::UtcNow.ToString('o')
            user = $env:USERNAME; computer = $env:COMPUTERNAME
            screen = @{ x = $vs.X; y = $vs.Y; width = $vs.Width; height = $vs.Height }
        })
    } catch {}
}

function P($p, [string]$name, $default = $null) {
    if ($null -ne $p -and ($p.PSObject.Properties.Name -contains $name) -and $null -ne $p.$name -and "$($p.$name)" -ne '') { return $p.$name }
    return $default
}
function Need($p, [string]$name) {
    $v = P $p $name
    if ($null -eq $v) { throw "Missing required parameter '$name'" }
    return $v
}
function B($v) { return ($v -eq $true -or "$v" -match '^(?i:true|1|yes|on)$') }

# ---------------------------------------------------------------- exec
function New-ScriptFile([string]$shell, [string]$command, [string]$id) {
    $tmpDir = Join-Path $env:TEMP 'sbx'
    if (-not (Test-Path $tmpDir)) { New-Item -ItemType Directory -Force $tmpDir | Out-Null }
    if ($shell -eq 'cmd') {
        $f = Join-Path $tmpDir "$id.cmd"
        [IO.File]::WriteAllText($f, "@echo off`r`nchcp 65001 >nul`r`n$command`r`n", $Utf8)
        return @{ file = 'cmd.exe'; args = "/d /c `"$f`""; path = $f }
    }
    $f = Join-Path $tmpDir "$id.ps1"
    $body = "[Console]::OutputEncoding = [Text.Encoding]::UTF8`r`n`$OutputEncoding = [Text.Encoding]::UTF8`r`n`$ProgressPreference = 'SilentlyContinue'`r`n" +
            "$command`r`nif (`$LASTEXITCODE) { exit `$LASTEXITCODE }`r`n"
    [IO.File]::WriteAllText($f, $body, (New-Object System.Text.UTF8Encoding $true))
    return @{ file = 'powershell.exe'; args = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$f`""; path = $f }
}

function Stop-Tree([int]$procId) { try { & taskkill.exe /T /F /PID $procId 2>&1 | Out-Null } catch {} }

# ---- self-protection: the agent, its launcher and the secure helper are all powershell.exe, so a
# plain `kill -name powershell` (or a tree kill of one of their ancestors) would take the agent down
# with no way back short of a reboot. Identify them and keep kill away from them.
function Get-ProcTable {
    $t = @{}
    foreach ($p in @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate -ErrorAction SilentlyContinue)) {
        $t[[int]$p.ProcessId] = $p
    }
    return $t
}
function Get-ParentPid($t, [int]$procId) {
    $p = $t[$procId]; if (-not $p) { return $null }
    $ppid = [int]$p.ParentProcessId
    if ($ppid -eq $procId -or $ppid -eq 0) { return $null }
    $pp = $t[$ppid]; if (-not $pp) { return $null }
    if ($pp.CreationDate -and $p.CreationDate -and $pp.CreationDate -gt $p.CreationDate) { return $null }  # parent PID was reused
    return $ppid
}
$CriticalProcs = 'CExecSvc.exe', 'csrss.exe', 'wininit.exe', 'winlogon.exe', 'services.exe', 'lsass.exe', 'smss.exe'
# pid -> role (agent | launcher | secure) for the skill's own processes, 'system' for critical OS ones.
function Get-AgentRoles($t) {
    $roles = @{}
    foreach ($id in @($t.Keys)) {
        # Killing these ends the whole sandbox session (CExecSvc is the launcher's parent).
        if ($id -le 4 -or $t[$id].Name -in $CriticalProcs) { $roles[$id] = 'system'; continue }
        if ($t[$id].Name -notin 'powershell.exe', 'pwsh.exe') { continue }  # e.g. a cmd /c wrapper that mentions launcher.ps1
        $cl = [string]$t[$id].CommandLine
        if ($cl -match '(?i)[\\/]launcher\.ps1') { $roles[$id] = 'launcher' }
        elseif ($cl -match '(?i)[\\/](secure-agent|secure-broker)\.ps1') { $roles[$id] = 'secure' }
        elseif ($cl -match '(?i)[\\/]agent\.ps1') { $roles[$id] = 'agent' }
    }
    $roles[[int]$PID] = 'agent'
    # The launcher is the agent's powershell parent even if its command line cannot be read.
    $pp = Get-ParentPid $t $PID
    if ($null -ne $pp -and -not $roles.ContainsKey($pp) -and $t[$pp].Name -eq 'powershell.exe') { $roles[$pp] = 'launcher' }
    # The SYSTEM helper's command line is unreadable at Medium integrity; its heartbeat names its pid.
    try {
        $beat = Join-Path $Bridge 'secure\secure.status.json'
        if (Test-Path $beat) { $hp = [int](([IO.File]::ReadAllText($beat, $Utf8) | ConvertFrom-Json).pid); if ($t.ContainsKey($hp)) { $roles[$hp] = 'secure' } }
    } catch {}
    return $roles
}

function Stop-Guarded([int[]]$targets, [bool]$unprotect) {
    $t = Get-ProcTable; $roles = Get-AgentRoles $t
    $protected = @{}
    foreach ($k in @($roles.Keys)) { if ($k -eq $PID -or -not $unprotect) { $protected[$k] = $roles[$k] } }
    # Ancestors of a protected process: `taskkill /T` there would kill the protected one too.
    $anc = @{}
    foreach ($k in @($protected.Keys)) { $c = Get-ParentPid $t $k; $n = 0; while ($null -ne $c -and $n -lt 64) { $anc[$c] = $true; $c = Get-ParentPid $t $c; $n++ } }
    $kids = @{}
    foreach ($id in @($t.Keys)) { $pp = Get-ParentPid $t $id; if ($null -ne $pp) { if (-not $kids.ContainsKey($pp)) { $kids[$pp] = New-Object System.Collections.Generic.List[int] }; $kids[$pp].Add($id) } }
    $killed = @(); $skipped = @(); $notFound = @()
    foreach ($id in @($targets | Select-Object -Unique)) {
        if (-not $t.ContainsKey($id)) { $notFound += $id; continue }
        if ($protected.ContainsKey($id)) {
            $why = if ($id -eq $PID) { 'this is the agent itself; use restart_agent or stop_agent' } else { "protected $($protected[$id]) process; pass unprotect=true to kill it anyway" }
            $skipped += [ordered]@{ pid = $id; name = $t[$id].Name; role = $protected[$id]; reason = $why }; continue
        }
        if ($anc.ContainsKey($id)) {
            # Kill the subtree by hand, without descending into protected branches; leaves first.
            $order = New-Object System.Collections.Generic.List[int]
            $stack = New-Object System.Collections.Generic.Stack[int]; $stack.Push($id)
            while ($stack.Count -gt 0) {
                $x = $stack.Pop(); $order.Add($x)
                if ($kids.ContainsKey($x)) { foreach ($c in $kids[$x]) { if (-not $protected.ContainsKey($c)) { $stack.Push($c) } } }
            }
            for ($i = $order.Count - 1; $i -ge 0; $i--) { try { Stop-Process -Id $order[$i] -Force -ErrorAction Stop } catch {} }
        } else { Stop-Tree $id }
        $killed += $id
    }
    $res = [ordered]@{ killed = $killed; skipped = $skipped }
    if ($notFound.Count) { $res.notFound = $notFound }
    return $res
}

function Limit([string]$s, [int]$max) {
    if ($null -eq $s) { return @('', $false) }
    if ($s.Length -le $max) { return @($s, $false) }
    return @(($s.Substring($s.Length - $max)), $true)
}

function Invoke-Exec($p, [string]$id) {
    $shell = (P $p 'shell' 'powershell').ToString().ToLowerInvariant()
    $cmd = [string](Need $p 'command')
    $timeout = [int](P $p 'timeout' 120)
    $max = [int](P $p 'maxChars' 200000)
    $cwd = [string](P $p 'cwd' $env:USERPROFILE)
    $s = New-ScriptFile $shell $cmd $id

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $s.file; $psi.Arguments = $s.args; $psi.WorkingDirectory = $cwd
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = $Utf8; $psi.StandardErrorEncoding = $Utf8
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.Close()
        $outT = $proc.StandardOutput.ReadToEndAsync(); $errT = $proc.StandardError.ReadToEndAsync()
        $timedOut = $false
        while (-not $proc.WaitForExit(1000)) {
            Update-Heartbeat 'busy'
            if ($sw.Elapsed.TotalSeconds -ge $timeout) { $timedOut = $true; Stop-Tree $proc.Id; break }
        }
        $proc.WaitForExit(5000) | Out-Null
        [void]$outT.Wait(5000); [void]$errT.Wait(5000)
        $o = Limit $outT.Result $max; $e = Limit $errT.Result $max
        $code = $null; if ($proc.HasExited) { $code = $proc.ExitCode }
        return [ordered]@{ exitCode = $code; timedOut = $timedOut; durationMs = $sw.ElapsedMilliseconds
            stdout = $o[0]; stderr = $e[0]; truncated = ($o[1] -or $e[1]) }
    } finally {
        # release the process handle and its pipes now instead of whenever the finalizer runs
        if ($proc) { $proc.Dispose() }
        Remove-Item -LiteralPath $s.path -Force -ErrorAction SilentlyContinue
    }
}

$script:Jobs = @{}
function Start-Job2($p, [string]$id) {
    $shell = (P $p 'shell' 'powershell').ToString().ToLowerInvariant()
    $cmd = [string](Need $p 'command')
    $cwd = [string](P $p 'cwd' $env:USERPROFILE)
    $s = New-ScriptFile $shell $cmd $id
    $out = Join-Path $Dirs.jobs "$id.out.txt"; $err = Join-Path $Dirs.jobs "$id.err.txt"
    $proc = Start-Process -FilePath $s.file -ArgumentList $s.args -WorkingDirectory $cwd -WindowStyle Hidden `
        -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $null = $proc.Handle  # cache handle so ExitCode is readable later
    $script:Jobs[$id] = @{ proc = $proc; pid = $proc.Id; out = $out; err = $err; script = $s.path; command = $cmd; started = (Get-Date).ToString('o') }
    Update-Jobs
    return [ordered]@{ jobId = $id; pid = $proc.Id; stdoutFile = $out; stderrFile = $err }
}

# Finished jobs keep only their exit code and file paths: the Process object (handle, wait
# thread) and the temp script go as soon as the job is seen to have exited. Only the newest
# $MaxFinishedJobs finished entries are remembered; their output files stay in jobs\.
$MaxFinishedJobs = 100
function Update-Jobs {
    foreach ($k in @($script:Jobs.Keys)) {
        $j = $script:Jobs[$k]
        if ($j.proc -and $j.proc.HasExited) {
            $j.exitCode = $j.proc.ExitCode; $j.ended = (Get-Date).ToString('o')
            $j.proc.Dispose(); $j.proc = $null
            Remove-Item -LiteralPath $j.script -Force -ErrorAction SilentlyContinue
        }
    }
    $done = @($script:Jobs.Keys | Where-Object { -not $script:Jobs[$_].proc } | Sort-Object { $script:Jobs[$_].ended })
    for ($i = 0; $i -lt $done.Count - $MaxFinishedJobs; $i++) { $script:Jobs.Remove($done[$i]) }
}

function Read-Tail([string]$path, [int]$max) {
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
    try {
        $sr = New-Object IO.StreamReader($fs, $Utf8)
        return (Limit $sr.ReadToEnd() $max)[0]
    } finally { $fs.Dispose() }
}

function Get-Job2($p) {
    $max = [int](P $p 'maxChars' 20000)
    $jid = P $p 'id'
    Update-Jobs
    $ids = if ($jid) { @($jid) } else { @($script:Jobs.Keys) }
    $res = @()
    foreach ($k in $ids) {
        $j = $script:Jobs[$k]
        if (-not $j) { throw "Unknown job '$k' (finished jobs beyond the newest $MaxFinishedJobs are forgotten; output stays in jobs\$k.out.txt)" }
        $done = -not $j.proc
        $r = [ordered]@{ jobId = $k; pid = $j.pid; running = (-not $done); command = $j.command; started = $j.started }
        if ($done) { $r.exitCode = $j.exitCode; $r.ended = $j.ended }
        if ($jid) { $r.stdout = Read-Tail $j.out $max; $r.stderr = Read-Tail $j.err $max }
        $res += $r
    }
    if ($jid) { return $res[0] }
    return @{ jobs = $res }
}

function Stop-Job2($p) {
    $jid = Need $p 'id'; $j = $script:Jobs[$jid]
    if (-not $j) { throw "Unknown job '$jid'" }
    if ($j.proc -and -not $j.proc.HasExited) { Stop-Tree $j.pid; [void]$j.proc.WaitForExit(3000) }
    Update-Jobs
    return @{ jobId = $jid; stopped = $true }
}

# ---------------------------------------------------------------- screen
function Get-ScreenInfo {
    $screens = @()
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
        $screens += @{ name = $s.DeviceName; primary = $s.Primary; x = $s.Bounds.X; y = $s.Bounds.Y; width = $s.Bounds.Width; height = $s.Bounds.Height }
    }
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $pt = New-Object SbxNative+POINT; [void][SbxNative]::GetCursorPos([ref]$pt)
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $dpi = $g.DpiX; $g.Dispose()
    return [ordered]@{ virtual = @{ x = $vs.X; y = $vs.Y; width = $vs.Width; height = $vs.Height }; screens = $screens; dpi = $dpi; cursor = @{ x = $pt.X; y = $pt.Y } }
}

# Visible windows inside the capture region that opted out of screen capture with
# SetWindowDisplayAffinity. CopyFromScreen does not fail for them: they come out black
# (WDA_MONITOR) or missing (WDA_EXCLUDEFROMCAPTURE). DRM video and other protection that does
# not use display affinity is not detected.
function Get-CaptureBlockedWindows([int]$x, [int]$y, [int]$w, [int]$h) {
    $res = @()
    foreach ($hw in [SbxNative]::TopWindows($true)) {
        if (-not [SbxNative]::IsWindowVisible($hw) -or [SbxNative]::IsIconic($hw)) { continue }
        $a = [SbxNative]::DisplayAffinity($hw)
        if ($a -eq 0) { continue }
        $r = New-Object SbxNative+RECT; [void][SbxNative]::GetWindowRect($hw, [ref]$r)
        if ($r.Right -le $x -or $r.Bottom -le $y -or $r.Left -ge ($x + $w) -or $r.Top -ge ($y + $h)) { continue }
        $procId = [uint32]0; [void][SbxNative]::GetWindowThreadProcessId($hw, [ref]$procId)
        $pn = try { (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { $null }
        $res += [ordered]@{ hwnd = $hw.ToInt64(); title = [SbxNative]::WindowText($hw); process = $pn; pid = [int]$procId
            affinity = $(switch ($a) { 1 { 'monitor' } 17 { 'excludeFromCapture' } default { '0x{0:x}' -f $a } })
            rect = @{ x = $r.Left; y = $r.Top; width = $r.Right - $r.Left; height = $r.Bottom - $r.Top } }
    }
    return $res   # callers wrap in @()
}

function Save-Screenshot($p, [string]$id) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $x = [int](P $p 'x' $vs.X); $y = [int](P $p 'y' $vs.Y)
    $w = [int](P $p 'width' ($vs.Width - ($x - $vs.X))); $h = [int](P $p 'height' ($vs.Height - ($y - $vs.Y)))
    $hw = P $p 'hwnd'; $title = P $p 'title'
    if ($hw -or $title) {
        $win = Resolve-Window $p
        $r = New-Object SbxNative+RECT; [void][SbxNative]::GetWindowRect($win, [ref]$r)
        $x = $r.Left; $y = $r.Top; $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    }
    $scale = [double](P $p 'scale' 1.0)
    $name = [string](P $p 'name' ("shot_{0:yyyyMMdd_HHmmss_fff}.png" -f (Get-Date)))
    if ($name -notmatch '\.(png|jpg|jpeg)$') { $name += '.png' }
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size $w, $h))
    $pt = New-Object SbxNative+POINT; [void][SbxNative]::GetCursorPos([ref]$pt)
    if ((B (P $p 'cursor' $true))) {
        $cx = $pt.X - $x; $cy = $pt.Y - $y
        if ($cx -ge 0 -and $cy -ge 0 -and $cx -lt $w -and $cy -lt $h) {
            $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::Red), 2
            $g.DrawEllipse($pen, $cx - 8, $cy - 8, 16, 16); $g.DrawLine($pen, $cx - 12, $cy, $cx + 12, $cy); $g.DrawLine($pen, $cx, $cy - 12, $cx, $cy + 12)
            $pen.Dispose()
        }
    }
    $g.Dispose()
    if ($scale -gt 0 -and $scale -ne 1.0) {
        $nw = [Math]::Max(1, [int]($w * $scale)); $nh = [Math]::Max(1, [int]($h * $scale))
        $small = New-Object System.Drawing.Bitmap $nw, $nh
        $g2 = [System.Drawing.Graphics]::FromImage($small)
        $g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g2.DrawImage($bmp, 0, 0, $nw, $nh); $g2.Dispose(); $bmp.Dispose(); $bmp = $small
    }
    $out = Join-Path $Dirs.shots $name
    $fmt = if ($name -match '\.jpe?g$') { [System.Drawing.Imaging.ImageFormat]::Jpeg } else { [System.Drawing.Imaging.ImageFormat]::Png }
    $bmp.Save($out, $fmt); $bmp.Dispose()
    $res = [ordered]@{ file = "shots/$name"; sandboxPath = $out; region = @{ x = $x; y = $y; width = $w; height = $h }; scale = $scale; cursor = @{ x = $pt.X; y = $pt.Y }
        note = 'Image pixel (px,py) -> screen (region.x + px/scale, region.y + py/scale)' }
    $blocked = @(try { Get-CaptureBlockedWindows $x $y $w $h } catch { })
    if ($blocked.Count) {
        $res.blockedWindows = $blocked
        $res.warning = "$($blocked.Count) window(s) block screen capture and are black or missing in this image; use host_screenshot (or screenshot -cross) to see them."
    }
    return $res
}

# ---------------------------------------------------------------- mouse
function Move-Mouse([int]$x, [int]$y, [int]$steps = 0, [int]$durationMs = 0) {
    if ($steps -gt 1) {
        $pt = New-Object SbxNative+POINT; [void][SbxNative]::GetCursorPos([ref]$pt)
        for ($i = 1; $i -le $steps; $i++) {
            [void][SbxNative]::SetCursorPos([int]($pt.X + ($x - $pt.X) * $i / $steps), [int]($pt.Y + ($y - $pt.Y) * $i / $steps))
            if ($durationMs -gt 0) { Start-Sleep -Milliseconds ([Math]::Max(1, [int]($durationMs / $steps))) }
        }
    }
    [void][SbxNative]::SetCursorPos($x, $y)
}
function Get-Cursor { $pt = New-Object SbxNative+POINT; [void][SbxNative]::GetCursorPos([ref]$pt); return @{ x = $pt.X; y = $pt.Y } }

# ---------------------------------------------------------------- input fallbacks
# SendInput can be refused or silently dropped: UIPI (target more elevated than the agent, e.g. an
# elevated installer while UAC is on and the agent runs at medium), BlockInput, a clipped cursor,
# or apps that ignore injected input. Each mouse action can therefore go through several methods:
#   input   - SendInput from the agent (real cursor; default)
#   secure  - the SYSTEM helper's SendInput (crosses UIPI; also the only way onto the secure desktop)
#   uia     - UI Automation pattern on the element at the point (Invoke/Toggle/Select/Expand)
#   message - window messages to the window at the point (BM_CLICK for buttons, else WM_*BUTTON*)
$script:VerifySettleMs = 400
$script:AgentIL = -1; try { $script:AgentIL = [SbxNative]::IntegrityOf(0) } catch {}
function Get-IlName([int]$rid) {
    if ($rid -lt 0) { return 'unknown' }
    foreach ($e in @(@(0x5000, 'protected'), @(0x4000, 'system'), @(0x3000, 'high'), @(0x2100, 'medium+'), @(0x2000, 'medium'), @(0x1000, 'low'))) { if ($rid -ge $e[0]) { return $e[1] } }
    return 'untrusted'
}
function Get-PointTarget([int]$x, [int]$y) {
    $h = [SbxNative]::WindowAt($x, $y)
    $t = [ordered]@{ x = $x; y = $y; hwnd = $null }
    if ($h -eq [IntPtr]::Zero) { return $t }
    $root = [SbxNative]::GetAncestor($h, 2)   # GA_ROOT
    if ($root -eq [IntPtr]::Zero) { $root = $h }
    $procId = [uint32]0; [void][SbxNative]::GetWindowThreadProcessId($h, [ref]$procId)
    $pname = $null; try { $pname = (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch {}
    $il = [SbxNative]::IntegrityOf([int]$procId)
    $t.hwnd = $h.ToInt64(); $t.class = [SbxNative]::ClassOf($h); $t.text = [SbxNative]::WindowText($h)
    $t.enabled = [SbxNative]::IsWindowEnabled($h)
    $t.root = [ordered]@{ hwnd = $root.ToInt64(); title = [SbxNative]::WindowText($root); class = [SbxNative]::ClassOf($root); enabled = [SbxNative]::IsWindowEnabled($root) }
    $t.pid = $procId; $t.process = $pname
    $t.integrity = Get-IlName $il; $t.agentIntegrity = Get-IlName $script:AgentIL
    # UIPI: unknown target level (OpenProcess refused) almost always means a more privileged process
    $t.uipiBlocked = ($script:AgentIL -ge 0 -and ($il -gt $script:AgentIL -or ($il -lt 0 -and $script:AgentIL -lt 0x3000)))
    $t.foreground = ([SbxNative]::GetForegroundWindow() -eq $root)
    return $t
}
function Get-InputFacts {
    $c = New-Object SbxNative+RECT; [void][SbxNative]::GetClipCursor([ref]$c)
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $clipped = ($c.Left -gt $vs.Left -or $c.Top -gt $vs.Top -or $c.Right -lt $vs.Right -or $c.Bottom -lt $vs.Bottom)
    $f = [ordered]@{ cursor = (Get-Cursor); cursorClipped = $clipped; inputDesktop = (Get-InputDesktopName); secureHelper = (Test-SecureHelperAlive); agentIntegrity = (Get-IlName $script:AgentIL) }
    if ($clipped) { $f.clipRect = @{ x = $c.Left; y = $c.Top; width = $c.Right - $c.Left; height = $c.Bottom - $c.Top } }
    return $f
}
# MD5 of the screen pixels of a rect, for -verify (did anything visibly change?)
function Get-AreaHash($rect) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $l = [Math]::Max($rect.x, $vs.Left); $t = [Math]::Max($rect.y, $vs.Top)
    $r = [Math]::Min($rect.x + $rect.width, $vs.Right); $b = [Math]::Min($rect.y + $rect.height, $vs.Bottom)
    if ($r -le $l -or $b -le $t) { return '' }
    $bmp = New-Object System.Drawing.Bitmap ($r - $l), ($b - $t)
    try {
        $g = [System.Drawing.Graphics]::FromImage($bmp); try { $g.CopyFromScreen($l, $t, 0, 0, $bmp.Size) } finally { $g.Dispose() }
        $ms = New-Object IO.MemoryStream; try { $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Bmp); $md5 = [Security.Cryptography.MD5]::Create(); try { return [BitConverter]::ToString($md5.ComputeHash($ms.ToArray())) } finally { $md5.Dispose() } } finally { $ms.Dispose() }
    } catch { return '' } finally { $bmp.Dispose() }
}
function Get-VerifyRect($target, [int]$x, [int]$y) {
    if ($target.root -and $target.root.hwnd) {
        $r = New-Object SbxNative+RECT
        if ([SbxNative]::GetWindowRect([IntPtr][int64]$target.root.hwnd, [ref]$r) -and ($r.Right - $r.Left) -gt 0) { return @{ x = $r.Left; y = $r.Top; width = $r.Right - $r.Left; height = $r.Bottom - $r.Top } }
    }
    return @{ x = $x - 200; y = $y - 150; width = 400; height = 300 }
}
function Test-CursorAt([int]$x, [int]$y) {
    $c = Get-Cursor
    if ([Math]::Abs($c.x - $x) -gt 1 -or [Math]::Abs($c.y - $y) -gt 1) {
        $why = 'the cursor is clipped (ClipCursor), input is blocked (BlockInput), or the point is off-screen'
        throw "SetCursorPos($x,$y) left the cursor at ($($c.x),$($c.y)): $why"
    }
}

# Element at a point that a UIA pattern can act on (the element itself or a near ancestor), or $null.
function Get-UiaActionable([int]$x, [int]$y) {
    Use-Uia
    $el = [System.Windows.Automation.AutomationElement]::FromPoint((New-Object System.Windows.Point $x, $y))
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    for ($i = 0; $null -ne $el -and $i -lt 4; $i++) {
        foreach ($pat in @([System.Windows.Automation.InvokePattern]::Pattern, [System.Windows.Automation.TogglePattern]::Pattern, [System.Windows.Automation.SelectionItemPattern]::Pattern, [System.Windows.Automation.ExpandCollapsePattern]::Pattern)) {
            $obj = $null; if ($el.TryGetCurrentPattern($pat, [ref]$obj)) { return @{ element = $el; pattern = $pat; obj = $obj } }
        }
        $el = $walker.GetParent($el)
    }
    return $null
}
function Invoke-UiaPattern($a) {
    switch ($a.pattern.ProgrammaticName) {
        'InvokePatternIdentifiers.Pattern' { $a.obj.Invoke() }
        'TogglePatternIdentifiers.Pattern' { $a.obj.Toggle() }
        'SelectionItemPatternIdentifiers.Pattern' { $a.obj.Select() }
        'ExpandCollapsePatternIdentifiers.Pattern' { if ($a.obj.Current.ExpandCollapseState -eq 'Collapsed') { $a.obj.Expand() } else { $a.obj.Collapse() } }
    }
    return ($a.pattern.ProgrammaticName -replace 'PatternIdentifiers.Pattern', '')
}

# Runs $ops (ordered name -> scriptblock) until one succeeds; with $verify, a method that leaves the
# target area's pixels unchanged counts as "no effect" and the next one is tried. Throws if all fail.
function Invoke-WithFallback([System.Collections.Specialized.OrderedDictionary]$ops, $target, [bool]$verify, [string]$what) {
    $attempts = New-Object System.Collections.ArrayList
    $vr = $null; if ($verify) { $vr = Get-VerifyRect $target $target.x $target.y }
    foreach ($name in @($ops.Keys)) {
        $before = if ($verify) { Get-AreaHash $vr } else { $null }
        try {
            $detail = & $ops[$name]
            $a = [ordered]@{ method = $name; ok = $true }; if ($detail) { $a.detail = $detail }
            if ($verify) {
                Start-Sleep -Milliseconds ([int]$script:VerifySettleMs)
                $after = Get-AreaHash $vr
                $a.changed = ($before -eq '' -or $after -eq '' -or $before -ne $after)
                if (-not $a.changed) { $a.ok = $false; $a.error = 'no visible change in the target window'; [void]$attempts.Add($a); continue }
            }
            [void]$attempts.Add($a)
            return @{ method = $name; attempts = $attempts.ToArray() }
        } catch {
            [void]$attempts.Add([ordered]@{ method = $name; ok = $false; error = $_.Exception.Message })
        }
    }
    $summary = ($attempts | ForEach-Object { "$($_.method): $($_.error)" }) -join ' | '
    $ex = New-Object Exception "$what failed with every method ($summary). Run 'hit_test -x $($target.x) -y $($target.y)' to see what is at the point; 'host_click' sends the click from the host instead."
    throw $ex
}

# Method order for a mouse action. Explicit -method wins; auto skips what cannot work.
function Get-MouseMethods($p, $target, [string[]]$supported) {
    $m = ([string](P $p 'method' 'auto')).ToLowerInvariant()
    if ($m -ne 'auto') {
        if ($m -notin $supported) { throw "method '$m' is not available here (use one of: auto, $($supported -join ', '))" }
        return @($m)
    }
    $order = @('input', 'secure', 'uia', 'message') | Where-Object { $_ -in $supported }
    if ($target.uipiBlocked) {
        # the agent's SendInput/messages/UIA are dropped by UIPI; only the SYSTEM helper gets through
        $order = @($order | Where-Object { $_ -eq 'secure' }) + @($order | Where-Object { $_ -ne 'secure' })
    }
    if (-not (Test-SecureHelperAlive)) { $order = @($order | Where-Object { $_ -ne 'secure' }) }
    return @($order)
}

function Invoke-Click($p) {
    $hasXY = ($null -ne (P $p 'x') -and $null -ne (P $p 'y'))
    $c = Get-Cursor; $x = if ($hasXY) { [int]$p.x } else { $c.x }; $y = if ($hasXY) { [int]$p.y } else { $c.y }
    $btn = [string](P $p 'button' 'left')
    $count = [int](P $p 'count' 1); if (B (P $p 'double' $false)) { $count = 2 }
    $mods = Get-Vks ([string](P $p 'modifiers' ''))
    $target = Get-PointTarget $x $y
    $supported = @('input', 'secure', 'uia', 'message')
    if ($mods.Count -gt 0) { $supported = @('input', 'message') }            # helper/UIA cannot hold modifiers
    elseif ($btn -ne 'left' -or $count -ne 1) { $supported = @('input', 'secure', 'message') }
    $methods = Get-MouseMethods $p $target $supported
    $ops = [ordered]@{}
    foreach ($m in $methods) {
        switch ($m) {
            'input' { $ops.input = {
                if ($hasXY) { Move-Mouse $x $y; Start-Sleep -Milliseconds 30; Test-CursorAt $x $y }
                if ($target.uipiBlocked) { throw "target '$($target.process)' runs at $($target.integrity) integrity, above the agent ($($target.agentIntegrity)); Windows (UIPI) drops the agent's input to it" }
                foreach ($k in $mods) { [SbxNative]::KeyEvent($k, $true) }
                try {
                    for ($i = 0; $i -lt $count; $i++) { [SbxNative]::MouseButton($btn, $true); Start-Sleep -Milliseconds 20; [SbxNative]::MouseButton($btn, $false); if ($i -lt $count - 1) { Start-Sleep -Milliseconds 60 } }
                } finally { $r = @($mods); [array]::Reverse($r); foreach ($k in $r) { [SbxNative]::KeyEvent($k, $false) } }
            } }
            'secure' { $ops.secure = { Invoke-Secure 'click' @{ x = $x; y = $y; button = $btn; count = $count } | Out-Null; 'SYSTEM helper SendInput' } }
            'uia' { $ops.uia = {
                $a = Get-UiaActionable $x $y
                if (-not $a) { throw 'no element at the point supports Invoke/Toggle/SelectionItem/ExpandCollapse' }
                $how = Invoke-UiaPattern $a; "$how on '$($a.element.Current.Name)' ($($a.element.Current.ControlType.ProgrammaticName -replace '^ControlType\.', ''))"
            } }
            'message' { $ops.message = {
                if (-not $target.hwnd) { throw 'no window at the point' }
                $h = [IntPtr][int64]$target.hwnd
                if ($target.class -match '(^|\.)button(\.|$)' -and $btn -eq 'left' -and $count -eq 1 -and $mods.Count -eq 0) { [SbxNative]::ButtonClick($h); return 'BM_CLICK' }
                [SbxNative]::MessageClick($h, $x, $y, $btn, $count, [SbxNative]::ModFlags($mods)); 'WM_*BUTTON* messages'
            } }
        }
    }
    $r = Invoke-WithFallback $ops $target (B (P $p 'verify' $false)) 'click'
    $res = [ordered]@{ cursor = (Get-Cursor); button = $btn; count = $count; method = $r.method; target = $target }
    if (@($r.attempts).Count -gt 1 -or $r.method -ne 'input') { $res.attempts = $r.attempts }
    if ($r.method -in 'uia', 'message') { $res.note = "Clicked without moving the cursor ($($r.method)). Take a screenshot to confirm the effect." }
    return $res
}

function Invoke-Drag($p) {
    $btn = [string](P $p 'button' 'left'); $steps = [int](P $p 'steps' 20); $dur = [int](P $p 'duration' 300)
    $x1 = [int](Need $p 'x1'); $y1 = [int](Need $p 'y1'); $x2 = [int](Need $p 'x2'); $y2 = [int](Need $p 'y2')
    $target = Get-PointTarget $x1 $y1
    $ops = [ordered]@{}
    foreach ($m in (Get-MouseMethods $p $target @('input', 'message'))) {
        if ($m -eq 'input') { $ops.input = {
            if ($target.uipiBlocked) { throw "target '$($target.process)' runs at $($target.integrity) integrity, above the agent; UIPI drops its input" }
            Move-Mouse $x1 $y1; Start-Sleep -Milliseconds 50; Test-CursorAt $x1 $y1
            [SbxNative]::MouseButton($btn, $true); Start-Sleep -Milliseconds 80
            try { Move-Mouse $x2 $y2 $steps $dur; Start-Sleep -Milliseconds 80 } finally { [SbxNative]::MouseButton($btn, $false) }
        } }
        if ($m -eq 'message') { $ops.message = {
            if (-not $target.hwnd) { throw 'no window at the start point' }
            [SbxNative]::MessageDrag([IntPtr][int64]$target.hwnd, $x1, $y1, $x2, $y2, $btn, $steps, $dur, 0); 'WM_MOUSEMOVE/BUTTON messages to the window at the start point'
        } }
    }
    $r = Invoke-WithFallback $ops $target (B (P $p 'verify' $false)) 'drag'
    $res = [ordered]@{ cursor = (Get-Cursor); method = $r.method }
    if (@($r.attempts).Count -gt 1 -or $r.method -ne 'input') { $res.attempts = $r.attempts; $res.target = $target }
    return $res
}

function Invoke-Scroll($p) {
    $hasXY = ($null -ne (P $p 'x') -and $null -ne (P $p 'y'))
    $c = Get-Cursor; $x = if ($hasXY) { [int]$p.x } else { $c.x }; $y = if ($hasXY) { [int]$p.y } else { $c.y }
    $clicks = [int](P $p 'clicks' -3); $hz = B (P $p 'horizontal' $false)
    $target = Get-PointTarget $x $y
    $ops = [ordered]@{}
    foreach ($m in (Get-MouseMethods $p $target @('input', 'message'))) {
        if ($m -eq 'input') { $ops.input = {
            if ($target.uipiBlocked) { throw "target '$($target.process)' runs at $($target.integrity) integrity, above the agent; UIPI drops its input" }
            if ($hasXY) { Move-Mouse $x $y; Start-Sleep -Milliseconds 30; Test-CursorAt $x $y }
            [SbxNative]::Wheel($clicks, $hz)
        } }
        if ($m -eq 'message') { $ops.message = {
            if (-not $target.hwnd) { throw 'no window at the point' }
            [SbxNative]::MessageWheel([IntPtr][int64]$target.hwnd, $x, $y, $clicks, $hz, 0); 'WM_MOUSEWHEEL'
        } }
    }
    $r = Invoke-WithFallback $ops $target (B (P $p 'verify' $false)) 'scroll'
    $res = [ordered]@{ cursor = (Get-Cursor); clicks = $clicks; method = $r.method }
    if (@($r.attempts).Count -gt 1 -or $r.method -ne 'input') { $res.attempts = $r.attempts; $res.target = $target }
    return $res
}

function Invoke-HitTest($p) {
    $c = Get-Cursor
    $x = [int](P $p 'x' $c.x); $y = [int](P $p 'y' $c.y)
    $t = Get-PointTarget $x $y
    $res = [ordered]@{ target = $t; input = (Get-InputFacts) }
    try {
        Use-Uia
        $el = [System.Windows.Automation.AutomationElement]::FromPoint((New-Object System.Windows.Point $x, $y))
        if ($el) { $res.uia = ConvertTo-UiNode $el }
        $a = Get-UiaActionable $x $y
        if ($a) { $res.uiaActionable = [ordered]@{ pattern = ($a.pattern.ProgrammaticName -replace 'PatternIdentifiers.Pattern', ''); element = (ConvertTo-UiNode $a.element) } }
    } catch { $res.uiaError = $_.Exception.Message }
    $hints = @()
    if (-not $t.hwnd) { $hints += 'No window at this point (off-screen or the desktop is not ours).' }
    if ($t.uipiBlocked) { $hints += $(if ($res.input.secureHelper) { "Target runs at $($t.integrity) integrity, above the agent ($($t.agentIntegrity)): click auto-routes through the SYSTEM helper (-method secure)." } else { "Target runs at $($t.integrity) integrity, above the agent ($($t.agentIntegrity)), and the SYSTEM helper is not running: use host_click (input from the host), or restart the sandbox so the helper is armed." }) }
    if ($t.hwnd -and -not $t.enabled) { $hints += 'The control at this point is disabled; clicks will be ignored until it is enabled.' }
    if ($t.root -and -not $t.root.enabled) { $hints += 'Its window is disabled, usually because a modal dialog is open; find and answer that dialog first.' }
    if ($res.input.cursorClipped) { $hints += 'The cursor is clipped (ClipCursor): SendInput clicks outside clipRect land at its edge; use -method message or uia.' }
    if ($res.input.inputDesktop -ne 'Default') { $hints += "Input desktop is '$($res.input.inputDesktop)' (UAC / lock / Ctrl+Alt+Del): use secure-shot / secure-click." }
    if ($hints.Count -eq 0) { $hints += 'Nothing here blocks SendInput. If a click still has no effect, the app may ignore injected input: try -method uia, -method message, or host_click.' }
    $res.hints = $hints
    return $res
}

# ---------------------------------------------------------------- keyboard
$KeyMap = @{
    'ctrl' = 0x11; 'control' = 0x11; 'lctrl' = 0xA2; 'rctrl' = 0xA3; 'alt' = 0x12; 'menu' = 0x12; 'lalt' = 0xA4; 'ralt' = 0xA5
    'shift' = 0x10; 'lshift' = 0xA0; 'rshift' = 0xA1; 'win' = 0x5B; 'lwin' = 0x5B; 'rwin' = 0x5C; 'super' = 0x5B; 'cmd' = 0x5B; 'meta' = 0x5B
    'enter' = 0x0D; 'return' = 0x0D; 'tab' = 0x09; 'esc' = 0x1B; 'escape' = 0x1B; 'space' = 0x20; 'spacebar' = 0x20
    'backspace' = 0x08; 'bksp' = 0x08; 'back' = 0x08; 'delete' = 0x2E; 'del' = 0x2E; 'insert' = 0x2D; 'ins' = 0x2D
    'home' = 0x24; 'end' = 0x23; 'pageup' = 0x21; 'pgup' = 0x21; 'pagedown' = 0x22; 'pgdn' = 0x22
    'up' = 0x26; 'down' = 0x28; 'left' = 0x25; 'right' = 0x27
    'capslock' = 0x14; 'numlock' = 0x90; 'scrolllock' = 0x91; 'printscreen' = 0x2C; 'prtsc' = 0x2C; 'pause' = 0x13
    'apps' = 0x5D; 'contextmenu' = 0x5D; 'hangul' = 0x15; 'hanja' = 0x19; 'kana' = 0x15
    'volumemute' = 0xAD; 'volumedown' = 0xAE; 'volumeup' = 0xAF; 'medianext' = 0xB0; 'mediaprev' = 0xB1; 'mediastop' = 0xB2; 'mediaplay' = 0xB3
    'browserback' = 0xA6; 'browserforward' = 0xA7; 'browserrefresh' = 0xA8
    'multiply' = 0x6A; 'add' = 0x6B; 'subtract' = 0x6D; 'decimal' = 0x6E; 'divide' = 0x6F
    'plus' = 0xBB; 'minus' = 0xBD; 'comma' = 0xBC; 'period' = 0xBE
}
for ($i = 1; $i -le 24; $i++) { $KeyMap["f$i"] = 0x6F + $i }
for ($i = 0; $i -le 9; $i++) { $KeyMap["num$i"] = 0x60 + $i; $KeyMap["numpad$i"] = 0x60 + $i }

function Get-Vk([string]$name) {
    $n = $name.Trim()
    if ($n -eq '') { throw 'Empty key name' }
    $l = $n.ToLowerInvariant()
    if ($KeyMap.ContainsKey($l)) { return [uint16]$KeyMap[$l] }
    if ($l -match '^0x[0-9a-f]+$') { return [uint16]([Convert]::ToInt32($l.Substring(2), 16)) }
    if ($n.Length -eq 1) {
        $c = [char]$n.ToLowerInvariant()
        if ($c -match '[a-z0-9]') { return [uint16][int][char]$n.ToUpperInvariant() }
        $r = [SbxNative]::CharToVk($c)
        if ($r -ne -1) { return [uint16]($r -band 0xFF) }
    }
    throw "Unknown key '$name'"
}
function Get-Vks([string]$combo) {
    $list = New-Object System.Collections.Generic.List[uint16]
    if ([string]::IsNullOrWhiteSpace($combo)) { return , $list.ToArray() }
    # split on '+' but allow literal '+' key written as 'plus'
    foreach ($part in ($combo -split '\+')) { if ($part -ne '') { $list.Add((Get-Vk $part)) } }
    return , $list.ToArray()
}

function Invoke-Keys($p) {
    $keys = [string](Need $p 'keys')
    $repeat = [int](P $p 'repeat' 1); $delay = [int](P $p 'delay' 50)
    $sent = @()
    for ($r = 0; $r -lt $repeat; $r++) {
        foreach ($combo in ($keys -split '\s+' | Where-Object { $_ -ne '' })) {
            [SbxNative]::Chord((Get-Vks $combo)); $sent += $combo
            Start-Sleep -Milliseconds $delay
        }
    }
    return @{ sent = $sent }
}
function Invoke-KeyState($p, [bool]$down) {
    $vks = Get-Vks ([string](Need $p 'keys'))
    if (-not $down) { [array]::Reverse($vks) }
    foreach ($v in $vks) { [SbxNative]::KeyEvent($v, $down) }
    return @{ keys = $p.keys; down = $down }
}

# ---------------------------------------------------------------- windows
function Get-WindowInfo([IntPtr]$h) {
    $r = New-Object SbxNative+RECT; [void][SbxNative]::GetWindowRect($h, [ref]$r)
    $procId = [uint32]0; [void][SbxNative]::GetWindowThreadProcessId($h, [ref]$procId)
    $pname = $null; try { $pname = (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch {}
    return [ordered]@{ hwnd = $h.ToInt64(); title = [SbxNative]::WindowText($h); class = [SbxNative]::ClassOf($h); pid = $procId; process = $pname
        x = $r.Left; y = $r.Top; width = $r.Right - $r.Left; height = $r.Bottom - $r.Top
        minimized = [SbxNative]::IsIconic($h); maximized = [SbxNative]::IsZoomed($h); foreground = ([SbxNative]::GetForegroundWindow() -eq $h) }
}

function Find-Windows($p) {
    $title = [string](P $p 'title' ''); $proc = [string](P $p 'process' ''); $cls = [string](P $p 'class' '')
    $all = B (P $p 'all' $false)
    $res = @()
    foreach ($h in [SbxNative]::TopWindows($all)) {
        $i = Get-WindowInfo $h
        if ($title -and -not ($i.title -like $title -or $i.title -like "*$title*")) { continue }
        if ($proc -and -not ($i.process -like $proc -or "$($i.process).exe" -like $proc)) { continue }
        if ($cls -and -not ($i.class -like $cls)) { continue }
        $res += $i
    }
    return $res   # callers wrap in @(); 'return ,@()' would count as one element
}

function Resolve-Window($p) {
    $hw = P $p 'hwnd'
    if ($hw) { $h = [IntPtr][int64]$hw; if (-not [SbxNative]::IsWindow($h)) { throw "hwnd $hw is not a window" }; return $h }
    $w = @(Find-Windows $p)
    if ($w.Count -eq 0) { throw "No window matches title='$(P $p 'title')' process='$(P $p 'process')'" }
    return [IntPtr][int64]$w[0].hwnd
}

function Invoke-WindowOp($p) {
    $op = [string](Need $p 'op'); $h = Resolve-Window $p
    switch ($op.ToLowerInvariant()) {
        'focus' { $ok = [SbxNative]::Focus($h) }
        'minimize' { $ok = [SbxNative]::ShowWindow($h, 6) }
        'maximize' { $ok = [SbxNative]::ShowWindow($h, 3) }
        'restore' { $ok = [SbxNative]::ShowWindow($h, 9) }
        'close' { $ok = [SbxNative]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }
        'move' {
            $r = New-Object SbxNative+RECT; [void][SbxNative]::GetWindowRect($h, [ref]$r)
            $ok = [SbxNative]::MoveWindow($h, [int](P $p 'x' $r.Left), [int](P $p 'y' $r.Top), [int](P $p 'width' ($r.Right - $r.Left)), [int](P $p 'height' ($r.Bottom - $r.Top)), $true)
        }
        default { throw "Unknown window op '$op' (focus|minimize|maximize|restore|close|move)" }
    }
    Start-Sleep -Milliseconds 150
    $info = $null; if ([SbxNative]::IsWindow($h)) { $info = Get-WindowInfo $h }
    return @{ ok = [bool]$ok; window = $info }
}

function Wait-Window($p) {
    $timeout = [double](P $p 'timeout' 30); $gone = B (P $p 'gone' $false)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
        $w = @(Find-Windows $p)
        if (-not $gone -and $w.Count -gt 0) { return @{ found = $true; window = $w[0]; waitedMs = $sw.ElapsedMilliseconds } }
        if ($gone -and $w.Count -eq 0) { return @{ gone = $true; waitedMs = $sw.ElapsedMilliseconds } }
        Update-Heartbeat 'busy'; Start-Sleep -Milliseconds 250
    }
    throw "Timed out after $timeout s waiting for window title='$(P $p 'title')' process='$(P $p 'process')' gone=$gone"
}

# ---------------------------------------------------------------- UI Automation
function Get-UiaRoot($p) {
    Use-Uia
    if ((P $p 'hwnd') -or (P $p 'title') -or (P $p 'process')) { return [System.Windows.Automation.AutomationElement]::FromHandle((Resolve-Window $p)) }
    $fg = [SbxNative]::GetForegroundWindow()
    return [System.Windows.Automation.AutomationElement]::FromHandle($fg)
}
function ConvertTo-UiNode($el) {
    $c = $el.Current; $r = $c.BoundingRectangle
    $n = [ordered]@{ name = $c.Name; type = $c.ControlType.ProgrammaticName -replace '^ControlType\.', ''; id = $c.AutomationId; class = $c.ClassName; enabled = $c.IsEnabled }
    if (-not $r.IsEmpty -and -not [double]::IsInfinity($r.X)) { $n.rect = @{ x = [int]$r.X; y = [int]$r.Y; width = [int]$r.Width; height = [int]$r.Height }; $n.center = @{ x = [int]($r.X + $r.Width / 2); y = [int]($r.Y + $r.Height / 2) } }
    try { $vp = $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern); $n.value = $vp.Current.Value } catch {}
    return $n
}
function Get-UiTree($p) {
    $root = Get-UiaRoot $p; $depth = [int](P $p 'depth' 3); $max = [int](P $p 'max' 400)
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $script:uiCount = 0
    function Walk($el, [int]$d) {
        $node = ConvertTo-UiNode $el; $script:uiCount++
        if ($d -lt $depth -and $script:uiCount -lt $max) {
            $kids = @(); $ch = $walker.GetFirstChild($el)
            while ($null -ne $ch -and $script:uiCount -lt $max) { $kids += (Walk $ch ($d + 1)); $ch = $walker.GetNextSibling($ch) }
            if ($kids.Count) { $node.children = $kids }
        }
        return $node
    }
    return @{ tree = (Walk $root 0); count = $script:uiCount; truncated = ($script:uiCount -ge $max) }
}
function Find-UiElements($p) {
    $root = Get-UiaRoot $p
    $name = [string](P $p 'name' ''); $aid = [string](P $p 'id' ''); $type = [string](P $p 'type' ''); $max = [int](P $p 'max' 50)
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    $res = New-Object System.Collections.ArrayList
    foreach ($el in $all) {
        $c = $el.Current
        if ($name -and -not ($c.Name -like $name)) { continue }
        if ($aid -and -not ($c.AutomationId -like $aid)) { continue }
        if ($type -and -not (($c.ControlType.ProgrammaticName -replace '^ControlType\.', '') -like $type)) { continue }
        [void]$res.Add($el); if ($res.Count -ge $max) { break }
    }
    return , $res   # ArrayList: comma keeps it intact (Count is correct even when empty)
}
function Invoke-UiFind($p) { $els = Find-UiElements $p; return @{ count = $els.Count; elements = @($els | ForEach-Object { ConvertTo-UiNode $_ }) } }
function Get-OneUi($p) {
    if (-not ((P $p 'name') -or (P $p 'id') -or (P $p 'type'))) { throw "Specify name, id or type of the element" }
    $els = Find-UiElements $p; $idx = [int](P $p 'index' 0)
    if ($els.Count -le $idx) { throw "No UI element matches name='$(P $p 'name')' id='$(P $p 'id')' type='$(P $p 'type')'" }
    return $els[$idx]
}
function Invoke-UiInvoke($p) {
    $el = Get-OneUi $p; $how = $null
    foreach ($pat in @([System.Windows.Automation.InvokePattern]::Pattern, [System.Windows.Automation.TogglePattern]::Pattern, [System.Windows.Automation.SelectionItemPattern]::Pattern, [System.Windows.Automation.ExpandCollapsePattern]::Pattern)) {
        $obj = $null
        if ($el.TryGetCurrentPattern($pat, [ref]$obj)) {
            switch ($pat.ProgrammaticName) {
                'InvokePatternIdentifiers.Pattern' { $obj.Invoke() }
                'TogglePatternIdentifiers.Pattern' { $obj.Toggle() }
                'SelectionItemPatternIdentifiers.Pattern' { $obj.Select() }
                'ExpandCollapsePatternIdentifiers.Pattern' { if ($obj.Current.ExpandCollapseState -eq 'Collapsed') { $obj.Expand() } else { $obj.Collapse() } }
            }
            $how = $pat.ProgrammaticName -replace 'PatternIdentifiers.Pattern', ''; break
        }
    }
    if (-not $how) {
        $r = $el.Current.BoundingRectangle
        if ($r.IsEmpty) { throw 'Element has no supported pattern and no bounding rectangle' }
        Invoke-Click ([pscustomobject]@{ x = [int]($r.X + $r.Width / 2); y = [int]($r.Y + $r.Height / 2) }) | Out-Null; $how = 'Click'
    }
    return @{ method = $how; element = (ConvertTo-UiNode $el) }
}
function Invoke-UiSetValue($p) {
    $el = Get-OneUi $p; $val = [string](Need $p 'value'); $obj = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$obj)) { $obj.SetValue($val); $how = 'ValuePattern' }
    else { $el.SetFocus(); Start-Sleep -Milliseconds 100; [SbxNative]::Chord(@([uint16]0x11, [uint16]0x41)); [SbxNative]::TypeText($val, 0); $how = 'Typed' }
    return @{ method = $how; element = (ConvertTo-UiNode $el) }
}

# ---------------------------------------------------------------- files / processes / system
function Resolve-BridgePath([string]$rel) { return (Join-Path $Bridge ($rel -replace '/', '\')) }

function Get-Listing($p) {
    $path = [string](P $p 'path' $env:USERPROFILE)
    $items = Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop | Select-Object -First ([int](P $p 'max' 500))
    return @{ path = (Resolve-Path -LiteralPath $path).Path; items = @($items | ForEach-Object {
        [ordered]@{ name = $_.Name; dir = $_.PSIsContainer; size = $(if ($_.PSIsContainer) { $null } else { $_.Length }); modified = $_.LastWriteTime.ToString('s') } }) }
}

function Invoke-Copy($p) {
    $src = [string](Need $p 'src'); $dst = [string](Need $p 'dst')
    if ($src -like 'bridge:*') { $src = Resolve-BridgePath $src.Substring(7) }
    if ($dst -like 'bridge:*') { $dst = Resolve-BridgePath $dst.Substring(7) }
    $parent = Split-Path -Parent $dst
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force $parent | Out-Null }
    Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
    return @{ src = $src; dst = $dst }
}

function Get-SysInfo {
    $os = Get-CimInstance Win32_OperatingSystem
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $admin = (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -ne '127.0.0.1' } | ForEach-Object { $_.IPAddress })
    return [ordered]@{ agent = $AgentVersion; computer = $env:COMPUTERNAME; user = $id.Name; elevated = $admin; os = $os.Caption; version = $os.Version
        memoryMB = [int]($os.TotalVisibleMemorySize / 1024); freeMemoryMB = [int]($os.FreePhysicalMemory / 1024); ipv4 = $ips
        psVersion = $PSVersionTable.PSVersion.ToString(); screen = (Get-ScreenInfo); bridge = $Bridge }
}

# ---------------------------------------------------------------- secure desktop
$SecureDir = Join-Path $Bridge 'secure'
$PolicyKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'

function Get-InputDesktopName {
    if (-not ('SbxSecure' -as [type])) { return 'Default' }
    try { $n = [SbxSecure]::InputDesktop(); if ($n) { return $n } } catch {}
    # OpenInputDesktop is refused from the user session while a secure desktop (Winlogon: UAC,
    # lock, Ctrl+Alt+Del) is the input desktop, so a failure here means "not ours". Ask the
    # SYSTEM helper, which can open it; without a helper report it as Unknown, never Default.
    if (Test-SecureHelperAlive) {
        try { $d = (Invoke-Secure 'desktop' @{} 4).desktop; if ($d) { return [string]$d } } catch {}
    }
    return 'Unknown'
}
function Test-SecureHelperAlive {
    $beat = Join-Path $SecureDir 'secure.status.json'
    for ($i = 0; $i -lt 5; $i++) {   # retry: a read can collide with the helper replacing the file
        if (-not (Test-Path $beat)) { return $false }
        try { $s = [IO.File]::ReadAllText($beat, $Utf8) | ConvertFrom-Json
            return (([DateTime]::UtcNow - [DateTime]::Parse($s.time).ToUniversalTime()).TotalSeconds -lt 12) } catch { Start-Sleep -Milliseconds 50 }
    }
    return $false
}
# Route an input/capture op to the secure helper when the current input desktop is not Default
# (UAC / lock / Ctrl+Alt+Del), unless the caller forces direct. Honours an explicit -secure flag.
function Test-UseSecure($p) {
    if (B (P $p 'direct' $false)) { return $false }
    if (B (P $p 'secure' $false)) { return $true }
    if ((Get-InputDesktopName) -ne 'Default') { return $true }
    return $false
}
# Keyboard input goes to the foreground window; when that belongs to a more elevated process UIPI
# drops the agent's SendInput without an error, so send it through the SYSTEM helper instead.
function Test-ForegroundAboveAgent($p) {
    if ((B (P $p 'direct' $false)) -or $script:AgentIL -lt 0) { return $false }
    $fg = [SbxNative]::GetForegroundWindow(); if ($fg -eq [IntPtr]::Zero) { return $false }
    $procId = [uint32]0; [void][SbxNative]::GetWindowThreadProcessId($fg, [ref]$procId)
    $il = [SbxNative]::IntegrityOf([int]$procId)
    if (-not ($il -gt $script:AgentIL -or ($il -lt 0 -and $script:AgentIL -lt 0x3000))) { return $false }
    if (Test-SecureHelperAlive) { Log "keyboard: foreground pid $procId is above the agent's integrity; routing through the secure helper"; return $true }
    throw "The foreground window (pid $procId) runs at a higher integrity level than the agent, so Windows drops the agent's keystrokes (UIPI), and the SYSTEM helper is not running. Restart the sandbox so the helper is armed, or pass -direct to send anyway."
}
function Invoke-Secure($op, $params, [double]$timeoutSec = 15) {
    if (-not (Test-SecureHelperAlive)) {
        throw "Secure helper is not running. It must be armed while the agent is elevated (start/restart the sandbox, or run action 'secure_arm' before raising UAC). Input desktop is '$(Get-InputDesktopName)'."
    }
    $in = Join-Path $SecureDir 'inbox'; $out = Join-Path $SecureDir 'outbox'
    foreach ($d in $in, $out) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null } }
    $sid = '{0:yyyyMMddHHmmssfff}_{1}' -f (Get-Date), ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $req = [ordered]@{ id = $sid; op = $op }
    foreach ($k in @($params.PSBase.Keys)) { $req[$k] = $params[$k] }
    $tmp = Join-Path $in "$sid.tmp"
    [IO.File]::WriteAllText($tmp, ($req | ConvertTo-Json -Compress -Depth 8), $Utf8)
    Move-Item -LiteralPath $tmp -Destination (Join-Path $in "$sid.json") -Force
    $outFile = Join-Path $out "$sid.json"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        if (Test-Path -LiteralPath $outFile) {
            Start-Sleep -Milliseconds 20
            try { $txt = [IO.File]::ReadAllText($outFile, $Utf8) } catch { Start-Sleep -Milliseconds 40; continue }
            Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
            $r = $txt | ConvertFrom-Json
            if (-not $r.ok) { throw "secure helper: $($r.error)" }
            return $r.result
        }
        Update-Heartbeat 'busy'; Start-Sleep -Milliseconds 60
    }
    throw "Timed out after $timeoutSec s waiting for secure helper op '$op'."
}

# Translate a space/plus key spec (e.g. 'ctrl+alt+del') to a flat VK array for one chord.
function ConvertTo-VkArray([string]$keys) {
    $out = New-Object System.Collections.Generic.List[int]
    foreach ($combo in ($keys -split '\s+' | Where-Object { $_ -ne '' })) {
        foreach ($v in (Get-Vks $combo)) { $out.Add([int]$v) }
    }
    return , $out.ToArray()
}

function Initialize-Secure {
    # Idempotent. Registers + starts the SYSTEM helper task (AtStartup so it survives the reboot
    # into UAC-enabled mode). Needs elevation; at Medium integrity it logs and relies on an
    # existing AtStartup task from an earlier elevated boot.
    $broker = Join-Path $PSScriptRoot 'secure-broker.ps1'
    if (-not (Test-Path $broker)) { return @{ armed = $false; reason = 'secure-broker.ps1 missing' } }
    $existing = $null; try { $existing = Get-ScheduledTask -TaskName 'SbxSecure' -ErrorAction SilentlyContinue } catch {}
    # AtStartup fires before the mapped bridge folder is mounted, so the task waits (up to 10 min)
    # for the broker script to appear instead of failing once and never coming back after a reboot.
    $bootArg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command `"for (`$i = 0; `$i -lt 600 -and -not (Test-Path '$broker'); `$i++) { Start-Sleep 1 }; & '$broker' -Bridge '$Bridge'`""
    if ($existing -and $script:IsElevated -and $existing.Actions[0].Arguments -ne $bootArg) { $existing = $null }   # re-register an older definition
    if (-not $existing) {
        if (-not $script:IsElevated) { Log 'secure: not elevated and no SbxSecure task; cannot arm'; return @{ armed = $false; reason = 'not elevated' } }
        try {
            $arg = $bootArg
            $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
            $pr = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            $trg = New-ScheduledTaskTrigger -AtStartup
            $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1)
            Register-ScheduledTask -TaskName 'SbxSecure' -Action $act -Principal $pr -Trigger $trg -Settings $set -Force | Out-Null
            Log 'secure: registered SbxSecure task'
        } catch { Log "secure: register failed: $($_.Exception.Message)"; return @{ armed = $false; reason = $_.Exception.Message } }
    }
    try { if (-not (Test-SecureHelperAlive)) { Start-ScheduledTask -TaskName 'SbxSecure' -ErrorAction Stop } } catch { Log "secure: start failed: $($_.Exception.Message)" }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 8 -and -not (Test-SecureHelperAlive)) { Start-Sleep -Milliseconds 300 }
    return @{ armed = (Test-SecureHelperAlive); registered = $true }
}

function Get-SecureStatus {
    $beat = Join-Path $SecureDir 'secure.status.json'; $s = $null
    if (Test-Path $beat) { try { $s = [IO.File]::ReadAllText($beat, $Utf8) | ConvertFrom-Json } catch {} }
    $task = $null; try { $task = (Get-ScheduledTask -TaskName 'SbxSecure' -ErrorAction SilentlyContinue).State } catch {}
    return [ordered]@{ armed = (Test-SecureHelperAlive); alive = (Test-SecureHelperAlive); task = $task
        inputDesktop = (Get-InputDesktopName); elevated = $script:IsElevated; helper = $s }
}

function Set-UacPolicy($p) {
    if (-not $script:IsElevated) { throw "Setting UAC policy needs an elevated agent. Restart the sandbox (fresh boot is elevated) and run this before raising UAC." }
    $mode = ([string](P $p 'mode' 'prompt')).ToLowerInvariant()
    # mode -> EnableLUA, ConsentPromptBehaviorAdmin, PromptOnSecureDesktop
    $cfg = switch ($mode) {
        'off'     { @{ lua = 0; consent = 5; secure = 1 } }  # sandbox default: fully elevated, no prompts
        'prompt'  { @{ lua = 1; consent = 5; secure = 1 } }  # real UAC on the secure desktop (helper handles it)
        'desktop' { @{ lua = 1; consent = 5; secure = 0 } }  # UAC on the normal desktop (agent clicks directly)
        'allow'   { @{ lua = 1; consent = 0; secure = 0 } }  # elevate without prompting, UAC subsystem on
        default   { throw "Unknown uac mode '$mode' (off|prompt|desktop|allow)" }
    }
    $before = (Get-ItemProperty $PolicyKey).EnableLUA
    Set-ItemProperty $PolicyKey -Name EnableLUA -Value $cfg.lua -Type DWord
    Set-ItemProperty $PolicyKey -Name ConsentPromptBehaviorAdmin -Value $cfg.consent -Type DWord
    Set-ItemProperty $PolicyKey -Name PromptOnSecureDesktop -Value $cfg.secure -Type DWord
    $needReboot = ($before -ne $cfg.lua)
    $res = [ordered]@{ mode = $mode; enableLua = $cfg.lua; consentPromptBehaviorAdmin = $cfg.consent; promptOnSecureDesktop = $cfg.secure; rebootRequired = $needReboot }
    if ($needReboot -and (B (P $p 'reboot' $true))) {
        if ($mode -ne 'off') { try { Initialize-Secure | Out-Null } catch {} }  # ensure AtStartup helper survives the reboot
        $res.rebooting = $true
        $script:PendingReboot = $true
    }
    return $res
}

# ---------------------------------------------------------------- network on/off
# Disables/enables the guest's network adapter(s). The bridge is a mapped folder (not the NIC),
# so the agent keeps working while the network is off. Loopback is unaffected.
function Get-NetAdapters {
    $a = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
    if ($a.Count -eq 0) { $a = @(Get-NetAdapter -ErrorAction SilentlyContinue) }
    return $a
}
function Get-GuestIpv4 {
    return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and "$($_.AddressState)" -eq 'Preferred' } | ForEach-Object { $_.IPAddress })
}
function Test-TcpProbe([string]$probe, [int]$ms = 2000) {
    $hostName, $port = $probe -split ':', 2; if (-not $port) { $port = 443 }
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync($hostName, [int]$port).Wait($ms) -and $c.Connected) } catch { return $false } finally { $c.Dispose() }
}
# --- selective blocking (Windows Firewall + hosts file; both live inside the disposable guest)
# internet-off: one outbound block rule over every public address range. Private ranges (which hold
# the host's NAT gateway and its DNS proxy), loopback and link-local stay reachable. Block rules
# always win over allow rules, so this holds whatever else the firewall allows.
$NetGroup = 'sbx-network'
$InternetRule = 'sbx-internet-off'
$PublicRanges = @('1.0.0.0-9.255.255.255', '11.0.0.0-126.255.255.255', '128.0.0.0-169.253.255.255',
    '169.255.0.0-172.15.255.255', '172.32.0.0-192.167.255.255', '192.169.0.0-223.255.255.255', '2000::/3')
$HostsFile = Join-Path $env:windir 'System32\drivers\etc\hosts'
$HostsTag = '# sbx-block'

function Get-TargetList($v) {
    if ($null -eq $v) { return @() }
    return @(@($v) | ForEach-Object { "$_" -split '[,;\s]+' } | Where-Object { $_ } | ForEach-Object { $_.Trim() })
}
function ConvertTo-BlockTarget([string]$t) {
    # -> @{ kind = 'address'|'domain'; value = ... }  (URLs are reduced to their host name)
    $s = $t.Trim().ToLowerInvariant()
    if ($s -match '^[a-z][a-z0-9+.-]*://([^/?#]+)') { $s = $Matches[1] }
    if ($s -match '^\[([0-9a-f:.]+)\](:\d+)?$') { $s = $Matches[1] }               # [v6]:port
    elseif ($s -match '^([^:]+):\d+$') { $s = $Matches[1] }                          # host:port / v4:port
    $ip = $null
    if ([Net.IPAddress]::TryParse($s, [ref]$ip)) { return @{ kind = 'address'; value = $ip.ToString() } }
    if ($s -match '^(.+)/(\d{1,3})$' -and [Net.IPAddress]::TryParse($Matches[1], [ref]$ip)) { return @{ kind = 'address'; value = $s } }
    if ($s -match '^(.+)-(.+)$') { $a = $null; $b = $null; if ([Net.IPAddress]::TryParse($Matches[1], [ref]$a) -and [Net.IPAddress]::TryParse($Matches[2], [ref]$b)) { return @{ kind = 'address'; value = $s } } }
    if ($s -like '*`**') { throw "Wildcards are not supported ('$t'). List each host name, e.g. example.com,www.example.com" }
    if ($s -match '^(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$') { return @{ kind = 'domain'; value = $s } }
    throw "Not an IP address, CIDR, range or host name: '$t'"
}
function Get-HostsLines { if (Test-Path $HostsFile) { return @([IO.File]::ReadAllLines($HostsFile)) }; return @() }
function Set-HostsLines([string[]]$lines) {
    [IO.File]::WriteAllText($HostsFile, (($lines -join "`r`n") + "`r`n"), [Text.Encoding]::ASCII)
    try { Clear-DnsClientCache } catch {}
}
function Get-BlockedDomains {
    return @(Get-HostsLines | Where-Object { $_ -like "*$HostsTag" } | ForEach-Object { ($_ -split '\s+')[1] } | Select-Object -Unique)
}
function Get-BlockRules { return @(Get-NetFirewallRule -Group $NetGroup -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'sbx-block:*' }) }
function Get-BlockedList {
    $rules = Get-BlockRules
    $byName = @{}; foreach ($r in $rules) { $byName[$r.Name] = @(($r | Get-NetFirewallAddressFilter).RemoteAddress) }
    return [ordered]@{
        domains = @(Get-BlockedDomains | ForEach-Object { $ips = $byName["sbx-block:$_"]; if ($ips) { [ordered]@{ name = $_; resolvedIps = $ips } } else { [ordered]@{ name = $_ } } })
        addresses = @($rules | Where-Object { (Get-BlockedDomains) -notcontains ($_.Name -replace '^sbx-block:', '') } | ForEach-Object { $_.Name -replace '^sbx-block:', '' })
    }
}
function Add-Block([string]$t, [bool]$resolve) {
    $x = ConvertTo-BlockTarget $t
    $name = "sbx-block:$($x.value)"
    if ($x.kind -eq 'address') {
        Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
        New-NetFirewallRule -Name $name -DisplayName $name -Group $NetGroup -Direction Outbound -Action Block -RemoteAddress $x.value | Out-Null
        return [ordered]@{ target = $x.value; kind = 'address' }
    }
    $out = [ordered]@{ target = $x.value; kind = 'domain' }
    if ($resolve) {
        # resolve before the hosts entry exists, then block those IPs too (catches apps that bypass hosts)
        $ips = @(Resolve-DnsName $x.value -DnsOnly -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress } | Select-Object -Unique)
        if ($ips.Count) {
            Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
            New-NetFirewallRule -Name $name -DisplayName $name -Group $NetGroup -Direction Outbound -Action Block -RemoteAddress $ips | Out-Null
        }
        $out.resolvedIps = $ips
    }
    $lines = @(Get-HostsLines | Where-Object { -not ($_ -like "*$HostsTag" -and ($_ -split '\s+')[1] -eq $x.value) })
    Set-HostsLines ($lines + "0.0.0.0 $($x.value) $HostsTag" + ":: $($x.value) $HostsTag")
    return $out
}
function Remove-Block([string]$t) {
    if ($t -in 'all', '*') {
        $n = @(Get-BlockRules).Count + @(Get-BlockedDomains).Count
        Get-BlockRules | Remove-NetFirewallRule -ErrorAction SilentlyContinue
        Set-HostsLines @(Get-HostsLines | Where-Object { $_ -notlike "*$HostsTag" })
        return [ordered]@{ target = 'all'; removed = $n }
    }
    $x = ConvertTo-BlockTarget $t
    $hadRule = [bool](Get-NetFirewallRule -Name "sbx-block:$($x.value)" -ErrorAction SilentlyContinue)
    Remove-NetFirewallRule -Name "sbx-block:$($x.value)" -ErrorAction SilentlyContinue
    $hadHosts = (Get-BlockedDomains) -contains $x.value
    if ($hadHosts) { Set-HostsLines @(Get-HostsLines | Where-Object { -not ($_ -like "*$HostsTag" -and ($_ -split '\s+')[1] -eq $x.value) }) }
    return [ordered]@{ target = $x.value; removed = ($hadRule -or $hadHosts) }
}
function Test-InternetRule { return [bool](Get-NetFirewallRule -Name $InternetRule -ErrorAction SilentlyContinue) }
function Set-InternetRule([bool]$on) {
    $has = Test-InternetRule
    if ($on -and -not $has) { New-NetFirewallRule -Name $InternetRule -DisplayName $InternetRule -Group $NetGroup -Direction Outbound -Action Block -RemoteAddress $PublicRanges | Out-Null; return $true }
    if (-not $on -and $has) { Remove-NetFirewallRule -Name $InternetRule; return $true }
    return $false
}

function Invoke-Network($p) {
    $want = ([string](P $p 'state' 'status')).ToLowerInvariant() -replace '_', '-'
    if ($want -in 'enable', 'enabled', 'up', 'true', '1') { $want = 'on' }
    if ($want -in 'disable', 'disabled', 'down', 'false', '0') { $want = 'off' }
    if ($want -in 'local', 'nointernet', 'no-internet', 'internetoff', 'lan') { $want = 'internet-off' }
    if ($want -notin 'on', 'off', 'internet-off', 'status') { throw "Unknown network state '$want' (on|off|internet-off|status)" }
    $blockList = Get-TargetList (P $p 'block'); $unblockList = Get-TargetList (P $p 'unblock')
    $adapters = Get-NetAdapters
    $sw = [Diagnostics.Stopwatch]::StartNew(); $changed = $false; $ready = $null
    if ($want -ne 'status' -or $blockList.Count -or $unblockList.Count) {
        if (-not $script:IsElevated) { throw 'Changing the network needs an elevated agent (the default sandbox agent is elevated; it is not after uac prompt|desktop|allow + reboot).' }
        if ($adapters.Count -eq 0 -and $want -ne 'status') {
            if ($want -eq 'off') { $want = 'status' }  # nothing to block: already offline
            else { throw 'This sandbox has no network adapter (it was started with -noNetwork). Networking cannot be added at runtime: stop it and start again without -noNetwork.' }
        }
    }
    if ($want -eq 'off') {
        $todo = @($adapters | Where-Object { "$($_.Status)" -ne 'Disabled' })
        if ($todo.Count) { $todo | Disable-NetAdapter -Confirm:$false; $changed = $true; Log "network: disabled $(@($todo | ForEach-Object Name) -join ', ')" }
    } elseif ($want -in 'on', 'internet-off') {
        if (Set-InternetRule ($want -eq 'internet-off')) { $changed = $true; Log "network: internet rule -> $want" }
        $todo = @($adapters | Where-Object { "$($_.Status)" -eq 'Disabled' })
        if ($todo.Count) { $todo | Enable-NetAdapter -Confirm:$false; $changed = $true; Log "network: enabled $(@($todo | ForEach-Object Name) -join ', ')" }
        # wait for DHCP to hand back an address
        $limit = [double](P $p 'timeout' 30); $ready = $false
        while ($sw.Elapsed.TotalSeconds -lt $limit) { if ((Get-GuestIpv4).Count) { $ready = $true; break }; Start-Sleep -Milliseconds 300 }
    }
    $removed = @($unblockList | ForEach-Object { Remove-Block $_ })
    $added = @($blockList | ForEach-Object { Add-Block $_ (B (P $p 'resolve' $false)) })
    if ($added.Count -or $removed.Count) { $changed = $true; Log "network: block +[$(@($added | ForEach-Object { $_.target }) -join ',')] -[$(@($removed | ForEach-Object { $_.target }) -join ',')]" }
    $adapters = Get-NetAdapters
    $state = if ($adapters.Count -eq 0) { 'none' } elseif (-not @($adapters | Where-Object { "$($_.Status)" -ne 'Disabled' }).Count) { 'off' } elseif (Test-InternetRule) { 'internet-off' } else { 'on' }
    $res = [ordered]@{ state = $state; changed = $changed
        adapters = @($adapters | ForEach-Object { [ordered]@{ name = $_.Name; description = $_.InterfaceDescription; status = "$($_.Status)" } })
        ipv4 = @(Get-GuestIpv4)
        blocked = (Get-BlockedList) }
    if ($added.Count) { $res.added = $added }
    if ($removed.Count) { $res.removed = $removed }
    if ($null -ne $ready) { $res.ready = $ready }
    if (B (P $p 'check' $true)) {
        $probe = [string](P $p 'probe' '1.1.1.1:443')
        $res.internet = if ($state -eq 'none') { $false } else { Test-TcpProbe $probe }  # real probe, also when off
        $res.probe = $probe
    }
    $res.ms = $sw.ElapsedMilliseconds
    return $res
}

# ---------------------------------------------------------------- dispatch
$script:ExitCode = $null
$script:PendingReboot = $false
function Invoke-Action($req) {
    $p = $req.params; $id = [string]$req.id
    switch ([string]$req.action) {
        'ping' { return @{ pong = $true; agent = $AgentVersion; pid = $PID } }
        'info' { return (Get-SysInfo) }
        'exec' { return (Invoke-Exec $p $id) }
        'job_start' { return (Start-Job2 $p $id) }
        'job_status' { return (Get-Job2 $p) }
        'job_stop' { return (Stop-Job2 $p) }
        'launch' {
            $args2 = P $p 'args'; $sp = @{ FilePath = [string](Need $p 'path'); PassThru = $true }
            if ($args2) { $sp.ArgumentList = $args2 }
            if (P $p 'cwd') { $sp.WorkingDirectory = [string]$p.cwd }
            if (B (P $p 'admin' $false)) { $sp.Verb = 'RunAs' }
            $pr = Start-Process @sp
            try {
                if (B (P $p 'waitWindow' $false)) {
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    while ($sw.Elapsed.TotalSeconds -lt [double](P $p 'timeout' 20)) { $pr.Refresh(); if ($pr.MainWindowHandle -ne [IntPtr]::Zero) { break }; Start-Sleep -Milliseconds 200 }
                }
                return @{ pid = $pr.Id; name = $(try { $pr.ProcessName } catch { $null }) }
            } finally { if ($pr) { $pr.Dispose() } }
        }
        'screen' { return (Get-ScreenInfo) }
        'screenshot' {
            if (Test-UseSecure $p) {
                $r = Invoke-Secure 'shot' @{ name = ([string](P $p 'name' "sec_$id.png")) }
                $r | Add-Member -NotePropertyName via -NotePropertyValue 'secure' -Force
                $r | Add-Member -NotePropertyName note -NotePropertyValue 'Captured on the secure desktop (full screen; scale/region/cursor options are ignored).' -Force
                return $r
            }
            return (Save-Screenshot $p $id)
        }
        'cursor' { return (Get-Cursor) }
        'move' {
            if (Test-UseSecure $p) { return (Invoke-Secure 'move' @{ x = [int](Need $p 'x'); y = [int](Need $p 'y') }) }
            Move-Mouse ([int](Need $p 'x')) ([int](Need $p 'y')) ([int](P $p 'steps' 0)) ([int](P $p 'duration' 0)); return @{ cursor = (Get-Cursor) }
        }
        'click' {
            if (Test-UseSecure $p) { return (Invoke-Secure 'click' @{ x = [int](Need $p 'x'); y = [int](Need $p 'y'); button = ([string](P $p 'button' 'left')); count = ([int]$(if (B (P $p 'double' $false)) { 2 } else { P $p 'count' 1 })) }) }
            return (Invoke-Click $p)
        }
        'mouse_down' { if ($null -ne (P $p 'x')) { Move-Mouse ([int]$p.x) ([int]$p.y) }; [SbxNative]::MouseButton([string](P $p 'button' 'left'), $true); return @{ cursor = (Get-Cursor) } }
        'mouse_up' { if ($null -ne (P $p 'x')) { Move-Mouse ([int]$p.x) ([int]$p.y) }; [SbxNative]::MouseButton([string](P $p 'button' 'left'), $false); return @{ cursor = (Get-Cursor) } }
        'drag' { return (Invoke-Drag $p) }
        'scroll' { return (Invoke-Scroll $p) }
        'hit_test' { return (Invoke-HitTest $p) }
        'type' {
            $t = [string](Need $p 'text')
            if ((Test-UseSecure $p) -or (Test-ForegroundAboveAgent $p)) { return (Invoke-Secure 'type' @{ text = $t }) }
            [SbxNative]::TypeText($t, [int](P $p 'delay' 0)); return @{ typed = $t.Length }
        }
        'keys' {
            if ((Test-UseSecure $p) -or (Test-ForegroundAboveAgent $p)) {
                $keys = [string](Need $p 'keys'); $sent = @()
                for ($r = 0; $r -lt [int](P $p 'repeat' 1); $r++) {
                    foreach ($combo in ($keys -split '\s+' | Where-Object { $_ -ne '' })) {
                        # Get-Vks returns its array as one pipeline object; unroll it before mapping.
                        Invoke-Secure 'key' @{ vks = @((Get-Vks $combo) | ForEach-Object { [int]$_ }) } | Out-Null; $sent += $combo
                        Start-Sleep -Milliseconds ([int](P $p 'delay' 50))
                    }
                }
                return @{ sent = $sent; via = 'secure' }
            }
            return (Invoke-Keys $p)
        }
        'key_down' { return (Invoke-KeyState $p $true) }
        'key_up' { return (Invoke-KeyState $p $false) }
        'secure_arm' { return (Initialize-Secure) }
        'secure_status' { return (Get-SecureStatus) }
        'secure_sas' { return (Invoke-Secure 'sas' @{ asUser = (B (P $p 'asUser' $false)) }) }
        'uac' { return (Set-UacPolicy $p) }
        'network' { return (Invoke-Network $p) }
        'windows' { return @{ windows = @(Find-Windows $p) } }
        'window' { return (Invoke-WindowOp $p) }
        'wait_window' { return (Wait-Window $p) }
        'foreground' { $h = [SbxNative]::GetForegroundWindow(); if ($h -eq [IntPtr]::Zero) { return @{ window = $null } }; return @{ window = (Get-WindowInfo $h) } }
        'ui_tree' { return (Get-UiTree $p) }
        'ui_find' { return (Invoke-UiFind $p) }
        'ui_invoke' { return (Invoke-UiInvoke $p) }
        'ui_set_value' { return (Invoke-UiSetValue $p) }
        'clipboard_get' { return @{ text = (Get-Clipboard -Raw) } }
        'clipboard_set' { Set-Clipboard -Value ([string](Need $p 'text')); return @{ ok = $true } }
        'ls' { return (Get-Listing $p) }
        'read_text' {
            $path = [string](Need $p 'path'); $max = [int](P $p 'maxChars' 200000)
            $t = [IO.File]::ReadAllText($path); $l = Limit $t $max
            return @{ path = $path; text = $l[0]; truncated = $l[1]; length = $t.Length }
        }
        'write_text' {
            $path = [string](Need $p 'path'); $parent = Split-Path -Parent $path
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force $parent | Out-Null }
            if (B (P $p 'append' $false)) { [IO.File]::AppendAllText($path, [string]$p.text, $Utf8) } else { [IO.File]::WriteAllText($path, [string]$p.text, $Utf8) }
            return @{ path = $path; bytes = (Get-Item -LiteralPath $path).Length }
        }
        'copy' { return (Invoke-Copy $p) }
        'delete' { Remove-Item -LiteralPath ([string](Need $p 'path')) -Recurse -Force; return @{ deleted = $p.path } }
        'ps' {
            $name = [string](P $p 'name' '*')
            $roles = @{}; try { $roles = Get-AgentRoles (Get-ProcTable) } catch {}
            return @{ processes = @(Get-Process -Name $name -ErrorAction SilentlyContinue | Sort-Object -Property WorkingSet64 -Descending | Select-Object -First ([int](P $p 'max' 200)) | ForEach-Object {
                $o = [ordered]@{ pid = $_.Id; name = $_.ProcessName; title = $_.MainWindowTitle; memMB = [int]($_.WorkingSet64 / 1MB); cpu = $(try { [math]::Round($_.CPU, 1) } catch { $null }) }
                if ($roles.ContainsKey($_.Id)) { $o.role = $roles[$_.Id] }
                $o }) }
        }
        'kill' {
            if (-not ((P $p 'pid') -or (P $p 'name'))) { throw "Specify pid or name" }
            $targets = @()
            if (P $p 'pid') { $targets += [int]$p.pid }
            if (P $p 'name') { $targets += @(Get-Process -Name ([string]$p.name) -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) }
            return (Stop-Guarded $targets (B (P $p 'unprotect' $false)))
        }
        'sleep' { Start-Sleep -Milliseconds ([int](P $p 'ms' 1000)); return @{ ok = $true } }
        'restart_agent' { $script:ExitCode = 0; return @{ restarting = $true } }
        'stop_agent' { $script:ExitCode = 99; return @{ stopping = $true } }
        'shutdown' { $script:ExitCode = 98; return @{ shuttingDown = $true } }
        default { throw "Unknown action '$($req.action)'" }
    }
}

# ---------------------------------------------------------------- memory
# The agent and its launcher live as long as the sandbox. After a burst of requests (screenshots,
# UI trees, big exec output) the .NET heap keeps its high-water mark and the pages stay resident,
# so once the agent has been idle for a moment: drop finished jobs' handles, run a full GC that
# also compacts the large-object heap, and hand the resident pages of the agent and the launcher
# back to Windows. Also runs every $TrimEverySec while idle, for the heartbeat's small garbage.
$TrimIdleSec = 3; $TrimEverySec = 600
$script:Dirty = $true; $script:LastWork = [DateTime]::UtcNow; $script:LastTrim = [DateTime]::UtcNow
$script:LauncherPid = $null
try { $lp = (Get-CimInstance Win32_Process -Filter "ProcessId = $PID" -Property ParentProcessId).ParentProcessId
      if ((Get-Process -Id $lp -ErrorAction SilentlyContinue).ProcessName -eq 'powershell') { $script:LauncherPid = [int]$lp } } catch {}
function Invoke-Trim {
    try { Update-Jobs } catch {}
    [Runtime.GCSettings]::LargeObjectHeapCompactionMode = [Runtime.GCLargeObjectHeapCompactionMode]::CompactOnce
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
    try { [void][SbxNative]::TrimWorkingSet(0) } catch {}
    if ($script:LauncherPid) { try { [void][SbxNative]::TrimWorkingSet($script:LauncherPid) } catch {} }
    $script:Dirty = $false; $script:LastTrim = [DateTime]::UtcNow
}

# ---------------------------------------------------------------- main loop
Log "agent $AgentVersion started pid=$PID user=$env:USERNAME bridge=$Bridge elevated=$script:IsElevated"
Update-Heartbeat 'idle' -Force
# Arm the secure-desktop helper (best-effort; needs elevation to register, which the default
# sandbox boot has). An AtStartup trigger keeps it running after a reboot into UAC-enabled mode.
try { $armRes = Initialize-Secure; Log "secure arm: $($armRes | ConvertTo-Json -Compress)" } catch { Log "secure arm error: $($_.Exception.Message)" }
# The mapped folder is served over vSMB: plain polling sees new files only after the SMB directory
# cache expires (~10-20 s). An active change-notify watcher invalidates that cache, so new requests
# are seen in milliseconds. WaitForChanged doubles as the idle sleep.
$watcher = New-Object System.IO.FileSystemWatcher $Dirs.inbox, '*.json'
$watcher.NotifyFilter = [IO.NotifyFilters]'FileName, LastWrite'
$watcher.EnableRaisingEvents = $true
while ($true) {
    Update-Heartbeat 'idle'
    $files = @(Get-ChildItem -LiteralPath $Dirs.inbox -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($files.Count -eq 0) {
        $now = [DateTime]::UtcNow
        if (($script:Dirty -and ($now - $script:LastWork).TotalSeconds -ge $TrimIdleSec) -or ($now - $script:LastTrim).TotalSeconds -ge $TrimEverySec) { Invoke-Trim }
        [void]$watcher.WaitForChanged([IO.WatcherChangeTypes]'Created, Renamed, Changed', 500); continue
    }
    foreach ($f in $files) {
        $work = "$($f.FullName).work"
        try { Move-Item -LiteralPath $f.FullName -Destination $work -ErrorAction Stop } catch { continue }  # still being written / taken
        $script:Dirty = $true; $script:LastWork = [DateTime]::UtcNow
        $req = $null; $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $resp = [ordered]@{ id = $id; ok = $false }
        try {
            $req = [IO.File]::ReadAllText($work, $Utf8) | ConvertFrom-Json
            if ($req.id) { $id = [string]$req.id; $resp.id = $id }
            $resp.action = $req.action
            Update-Heartbeat 'busy' -Force
            $resp.result = Invoke-Action $req
            $resp.ok = $true
        } catch {
            $resp.error = $_.Exception.Message
            $resp.where = "$($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line)".Trim()
            Log "ERROR $id $($req.action): $($_.Exception.Message)"
        }
        $resp.ms = $sw.ElapsedMilliseconds
        try { Write-JsonFile (Join-Path $Dirs.outbox "$id.json") $resp } catch { Log "WRITE FAIL $id $($_.Exception.Message)" }
        Remove-Item -LiteralPath $work -Force -ErrorAction SilentlyContinue
        $script:LastWork = [DateTime]::UtcNow
        if ($script:PendingReboot) {
            Log 'uac policy change: rebooting'
            Update-Heartbeat 'stopped' -Force
            Start-Sleep -Milliseconds 500; & shutdown.exe /r /t 1 /f; exit 0
        }
        if ($null -ne $script:ExitCode) {
            Log "exit requested code=$($script:ExitCode)"
            Update-Heartbeat 'stopped' -Force
            if ($script:ExitCode -eq 98) { Start-Sleep -Milliseconds 500; & shutdown.exe /s /t 0 /f; exit 99 }
            exit $script:ExitCode
        }
    }
}
