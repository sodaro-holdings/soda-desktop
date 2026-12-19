# =============================================================================
#  Soda Desktop for Windows - local service
#  Lists the apps in the Start menu with live status (running, background,
#  stopped, CPU, memory), launches / closes / reveals them, and manages the
#  local Ollama install (status, model updates, unload, delete).
#
#  Runs on the Windows PowerShell 5.1 that ships with Windows: nothing to install.
#  Listens on localhost only. Every /api request needs this run's random key.
#  No cloud AI providers, no file browser, no shell access.
#
#  Started by launch.ps1.  Log: %LOCALAPPDATA%\SodaDesktop\logs\server.log
# =============================================================================
param([int]$Port = 8787)

$ErrorActionPreference = 'Continue'
$RT      = Split-Path -Parent $MyInvocation.MyCommand.Path
$State   = Join-Path $env:LOCALAPPDATA 'SodaDesktop'
$IconDir = Join-Path $State 'icons'
$LogDir  = Join-Path $State 'logs'
New-Item -ItemType Directory -Force -Path $IconDir, $LogDir | Out-Null
$LogFile = Join-Path $LogDir 'server.log'
function Write-Log([string]$m) {
    try { Add-Content -LiteralPath $LogFile -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) } catch {}
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
try { [Net.WebRequest]::DefaultWebProxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials } catch {}
Add-Type -AssemblyName System.Drawing

# FIPS-safe crypto (managed laptops may enforce FIPS mode)
$Rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
$tb = New-Object byte[] 24
$Rng.GetBytes($tb)
$Token = -join ($tb | ForEach-Object { $_.ToString('x2') })
$Sha = New-Object System.Security.Cryptography.SHA256CryptoServiceProvider
function Get-Hash([string]$s) { -join ($Sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) }

$Cores      = [Environment]::ProcessorCount
$Windir     = $env:windir.ToLower()
$OllamaBase = 'http://127.0.0.1:11434'
$IndexPath  = Join-Path $RT 'index.html'
$UpdateAi   = Join-Path $RT 'update-ai.ps1'
$script:Quit = $false
$script:OllamaLatest = $null
$script:TotalCpu = $null

$pf64 = $env:ProgramFiles
if ($env:ProgramW6432) { $pf64 = $env:ProgramW6432 }
$KnownFolders = @{
    '{6D809377-6AF0-444B-8957-A3773F02200E}' = $pf64
    '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' = ${env:ProgramFiles(x86)}
    '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' = $env:windir
    '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' = (Join-Path $env:windir 'System32')
    '{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}' = (Join-Path $env:windir 'SysWOW64')
    '{F1B32785-6FBA-4FCF-9D55-7B8E7F157091}' = $env:LOCALAPPDATA
    '{3EB685DB-65F9-4CF6-A03A-E3EF65729F3D}' = $env:APPDATA
    '{5E6C858F-0E22-4760-9AFE-EA3317B67173}' = $env:USERPROFILE
}
$SkipRe = '(?i)uninstall|readme|read me|release notes|documentation|^help\b|\bhelp$|licen[cs]e|website|what''s new|debuggable package'

function ConvertTo-Unix([datetime]$d) { return [int64]([DateTimeOffset]$d).ToUnixTimeSeconds() }

# ------------------------------------------------------------------ app scan
$script:Apps = @(); $script:ById = @{}; $script:ByExe = @{}; $script:ByDir = @{}; $script:ByPkg = @{}; $script:ScannedAt = 0

function Resolve-AppExe([string]$aid) {
    if (-not $aid) { return $null }
    $p = $aid
    foreach ($g in $KnownFolders.Keys) {
        if ($p.StartsWith($g, [StringComparison]::OrdinalIgnoreCase)) {
            if ($KnownFolders[$g]) { $p = $KnownFolders[$g] + $p.Substring($g.Length) }
            break
        }
    }
    if ($p -match '^[A-Za-z]:\\.+\.exe$') {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

function Update-AppScan {
    $shell = New-Object -ComObject WScript.Shell
    $lnk = @{}
    $menus = @((Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
               (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'))
    foreach ($dir in $menus) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            try {
                $t = $shell.CreateShortcut($f.FullName).TargetPath
                $k = $f.BaseName.ToLower()
                if ($t -and $t -match '\.exe$' -and -not $lnk.ContainsKey($k)) { $lnk[$k] = @{ name = $f.BaseName; target = $t } }
            } catch {}
        }
    }

    $entries = @()
    try { $entries = @(Get-StartApps -ErrorAction Stop) }
    catch {
        Write-Log "Get-StartApps unavailable ($($_.Exception.Message)); using Start menu shortcuts only"
        $entries = @(foreach ($k in $lnk.Keys) { [pscustomobject]@{ Name = $lnk[$k].name; AppID = $lnk[$k].target } })
    }

    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($e in $entries) {
        $name = [string]$e.Name
        $aid  = [string]$e.AppID
        if (-not $name -or $name -match $SkipRe) { continue }
        if ($aid -match '^[A-Za-z][A-Za-z0-9+.-]+:' ) { continue }          # web links and protocol handlers
        $exe = Resolve-AppExe $aid
        $ln = $name.ToLower()
        if (-not $exe -and $lnk.ContainsKey($ln)) { $exe = $lnk[$ln].target }
        if ($exe -and -not (Test-Path -LiteralPath $exe)) { $exe = $null }
        if ($exe -and ([IO.Path]::GetFileName($exe)) -match '^(update|squirrel)\.exe$') { $exe = $null }  # launcher stubs
        $pkg = $null
        if ($aid -match '^([^_!\\]+)_([0-9a-z]{13})!') { $pkg = ($Matches[1] + '_' + $Matches[2]).ToLower() }
        $key = 'aid:' + $aid.ToLower()
        if ($exe) { $key = $exe.ToLower() }
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = 1
        $ver = ''; $upd = 0
        if ($exe) {
            try {
                $fi = Get-Item -LiteralPath $exe -ErrorAction Stop
                $ver = [string]$fi.VersionInfo.ProductVersion
                $upd = ConvertTo-Unix $fi.LastWriteTime
            } catch {}
        }
        $loc = 'applications'
        if ($exe -and $exe.ToLower().StartsWith($Windir)) { $loc = 'system' }
        elseif ($pkg) { if ($pkg -match '^microsoft\.windows') { $loc = 'system' } else { $loc = 'store' } }
        elseif ($exe -and $exe.ToLower().StartsWith($env:LOCALAPPDATA.ToLower())) { $loc = 'user' }
        [void]$list.Add([pscustomobject]@{
            id = (Get-Hash $key).Substring(0, 12); name = $name; aid = $aid; exe = $exe; pkg = $pkg
            version = ($ver -replace '\s+', ' ').Trim(); updated = $upd; location = $loc
        })
    }

    $sorted = @($list | Sort-Object { $_.name.ToLower() })
    $byId = @{}; $byExe = @{}; $byDir = @{}; $byPkg = @{}
    foreach ($a in $sorted) {
        $byId[$a.id] = $a
        if ($a.pkg) { $byPkg[$a.pkg] = $a.id }
        if ($a.exe) {
            $k = $a.exe.ToLower()
            $byExe[$k] = $a.id
            if (-not $k.StartsWith($Windir) -and $k -notmatch '\\windowsapps\\') {
                $d = [IO.Path]::GetDirectoryName($k)
                if ($byDir.ContainsKey($d)) { if ($byDir[$d] -ne $a.id) { $byDir[$d] = '' } }   # shared folder: ambiguous
                else { $byDir[$d] = $a.id }
            }
        }
    }
    $script:Apps = $sorted; $script:ById = $byId; $script:ByExe = $byExe; $script:ByDir = $byDir; $script:ByPkg = $byPkg
    $script:ScannedAt = ConvertTo-Unix (Get-Date)
    Write-Log "scanned $($sorted.Count) apps"
}

function Find-AppForPath([string]$k) {
    if ($script:ByExe.ContainsKey($k)) { return $script:ByExe[$k] }
    if ($k -match '\\windowsapps\\([^_\\]+)_[^\\]*_([0-9a-z]{13})\\') {
        $pk = $Matches[1] + '_' + $Matches[2]
        if ($script:ByPkg.ContainsKey($pk)) { return $script:ByPkg[$pk] }
    }
    if ($k.StartsWith($Windir)) { return $null }
    $d = [IO.Path]::GetDirectoryName($k)
    for ($i = 0; $i -lt 4 -and $d; $i++) {
        if ($script:ByDir.ContainsKey($d)) {
            $v = $script:ByDir[$d]
            if ($v) { return $v }
            return $null
        }
        $d = [IO.Path]::GetDirectoryName($d)
    }
    return $null
}

# ------------------------------------------------------------------ status
$script:PrevTimes = @{}; $script:PrevAt = $null

function Get-ProcStats {
    $now = Get-Date
    $procs = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ExecutablePath, WorkingSetSize, KernelModeTime, UserModeTime -ErrorAction SilentlyContinue)
    $win = @{}
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $win[$p.Id] = $true }
    }
    $elapsed = 0
    if ($script:PrevAt) { $elapsed = ($now - $script:PrevAt).TotalSeconds }
    $times = @{}; $stats = @{}; $total = 0.0
    foreach ($p in $procs) {
        $procId = [int]$p.ProcessId
        if ($procId -eq 0) { continue }                                   # System Idle Process
        $t = [double]$p.KernelModeTime + [double]$p.UserModeTime
        $times[$procId] = $t
        $cpu = 0.0
        if ($elapsed -gt 0.5 -and $script:PrevTimes.ContainsKey($procId)) {
            $cpu = [math]::Max(0, ($t - $script:PrevTimes[$procId]) / 1e7 / $elapsed * 100)   # % of one core
        }
        $total += $cpu
        $path = [string]$p.ExecutablePath
        if (-not $path) { continue }
        $appId = Find-AppForPath $path.ToLower()
        if (-not $appId) { continue }
        if (-not $stats.ContainsKey($appId)) { $stats[$appId] = @{ cpu = 0.0; mem = 0.0; procs = 0; win = $false } }
        $s = $stats[$appId]
        $s.cpu = $s.cpu + $cpu
        $s.mem = $s.mem + [double]$p.WorkingSetSize
        $s.procs = $s.procs + 1
        if ($win.ContainsKey($procId)) { $s.win = $true }
    }
    $script:PrevTimes = $times
    $script:PrevAt = $now
    if ($elapsed -gt 0.5) { $script:TotalCpu = [math]::Round([math]::Min(100, $total / $Cores), 1) }
    return $stats
}

function Get-AppStatus($a, $stats) {
    $s = $stats[$a.id]
    if (-not $s) { return [ordered]@{ state = 'stopped'; cpu = 0; memMB = 0; procs = 0 } }
    $state = 'background'
    if ($s.win) { $state = 'running' }
    return [ordered]@{ state = $state; cpu = [math]::Round($s.cpu, 1); memMB = [int]($s.mem / 1MB); procs = $s.procs }
}

function Get-SysStats {
    $r = [ordered]@{ host = $env:COMPUTERNAME; cpus = $Cores; cpuPct = $script:TotalCpu; now = (ConvertTo-Unix (Get-Date)) }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $r.memTotal = [double]$os.TotalVisibleMemorySize * 1KB
        $r.memUsed  = ([double]$os.TotalVisibleMemorySize - [double]$os.FreePhysicalMemory) * 1KB
        $r.uptime   = [int64]((Get-Date) - $os.LastBootUpTime).TotalSeconds
        $r.os       = [string]$os.Caption
    } catch {}
    try {
        $dr = New-Object System.IO.DriveInfo ($env:SystemDrive)
        $r.diskTotal = [double]$dr.TotalSize
        $r.diskFree  = [double]$dr.AvailableFreeSpace
    } catch {}
    try {
        $b = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)
        if ($b.Count -gt 0) { $r.battery = [int]$b[0].EstimatedChargeRemaining; $r.charging = ([int]$b[0].BatteryStatus -eq 2) }
    } catch {}
    return $r
}

function Get-AppsPayload {
    $stats = Get-ProcStats
    $apps = @(foreach ($a in $script:Apps) {
        $kind = 'shell'
        if ($a.exe) { $kind = 'exe' } elseif ($a.pkg) { $kind = 'store' }
        [ordered]@{ id = $a.id; name = $a.name; exe = $a.exe; kind = $kind; version = $a.version
                    updated = $a.updated; location = $a.location; status = (Get-AppStatus $a $stats) }
    })
    return [ordered]@{ apps = $apps; system = (Get-SysStats); scannedAt = $script:ScannedAt }
}

function Get-StatusPayload {
    $stats = Get-ProcStats
    $st = @{}
    foreach ($a in $script:Apps) { $st[$a.id] = Get-AppStatus $a $stats }
    return [ordered]@{ statuses = $st; system = (Get-SysStats); scannedAt = $script:ScannedAt; count = $script:Apps.Count }
}

# ------------------------------------------------------------------ app actions
function Get-AppProcesses($a) {
    $ids = @()
    foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ExecutablePath -ErrorAction SilentlyContinue)) {
        if (-not $p.ExecutablePath) { continue }
        if ((Find-AppForPath ([string]$p.ExecutablePath).ToLower()) -eq $a.id) { $ids += [int]$p.ProcessId }
    }
    if ($ids.Count -eq 0) { return @() }
    return @(Get-Process -Id $ids -ErrorAction SilentlyContinue)
}

function Invoke-AppAction([string]$action, $a) {
    if ($action -eq 'launch') {
        if ($a.aid -and $a.aid -ne $a.exe) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('shell:AppsFolder\' + $a.aid) }
        elseif ($a.exe) { Start-Process -FilePath $a.exe -WorkingDirectory ([IO.Path]::GetDirectoryName($a.exe)) }
        Write-Log "launch $($a.name)"
        return @{ ok = $true; message = "Opening $($a.name)" }
    }
    if ($action -eq 'reveal') {
        if (-not $a.exe) { return @{ ok = $false; message = "$($a.name) is a Store app, so there's no file to show" } }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $a.exe + '"')
        return @{ ok = $true; message = "Showing $($a.name) in File Explorer" }
    }
    if ($action -eq 'quit') {
        $n = 0
        foreach ($p in (Get-AppProcesses $a)) {
            if ($p.MainWindowHandle -ne [IntPtr]::Zero) { try { if ($p.CloseMainWindow()) { $n++ } } catch {} }
        }
        Write-Log "close $($a.name): $n window(s)"
        if ($n -gt 0) { return @{ ok = $true; message = "Asked $($a.name) to close" } }
        return @{ ok = $false; message = "$($a.name) has no open window to close" }
    }
    return @{ ok = $false; message = 'Unknown action' }
}

function Get-IconBytes($a) {
    $f = Join-Path $IconDir ($a.id + '.png')
    if (Test-Path -LiteralPath $f) { return [IO.File]::ReadAllBytes($f) }
    if (-not $a.exe) { return $null }
    try {
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($a.exe)
        if (-not $ico) { return $null }
        $bmp = $ico.ToBitmap()
        $bmp.Save($f, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose(); $ico.Dispose()
        return [IO.File]::ReadAllBytes($f)
    } catch { return $null }
}

# ------------------------------------------------------------------ local AI (Ollama on this PC)
$script:Jobs = @{}

function Get-OllamaExe {
    Update-PathFromRegistry
    foreach ($p in @((Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'), (Join-Path $pf64 'Ollama\ollama.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $cmd = Get-Command ollama -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Invoke-Ollama([string]$method, [string]$path, $body, [int]$timeout = 4) {
    $p = @{ Method = $method; Uri = ($OllamaBase + $path); TimeoutSec = $timeout; UseBasicParsing = $true; ErrorAction = 'Stop' }
    if ($null -ne $body) { $p.Body = ($body | ConvertTo-Json -Compress); $p.ContentType = 'application/json' }
    return Invoke-RestMethod @p
}

function Test-NewerVersion([string]$cur, [string]$new) {
    $a = [regex]::Match([string]$cur, '\d+(\.\d+){0,3}').Value
    $b = [regex]::Match([string]$new, '\d+(\.\d+){0,3}').Value
    if (-not $a -or -not $b) { return $false }
    if ($a -notmatch '\.') { $a += '.0' }
    if ($b -notmatch '\.') { $b += '.0' }
    try { return ([version]$b -gt [version]$a) } catch { return $false }
}

function Get-JobList {
    $out = @()
    foreach ($k in @($script:Jobs.Keys)) {
        $j = $script:Jobs[$k]
        if (-not $j.Done) {
            $st = [string]$j.Job.State
            if ($st -eq 'Completed' -or $st -eq 'Failed' -or $st -eq 'Stopped') {
                $j.Done = $true
                $j.Ended = Get-Date
                try { $null = Receive-Job -Job $j.Job -ErrorAction Stop } catch { $j.Error = $_.Exception.Message }
                if ($st -eq 'Failed' -and -not $j.Error) { $j.Error = 'The download failed' }
                Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue
                Write-Log "pull $($j.Model): $(if ($j.Error) { 'failed - ' + $j.Error } else { 'done' })"
            }
        }
        if ($j.Done -and ((Get-Date) - $j.Ended).TotalMinutes -gt 15) { $script:Jobs.Remove($k); continue }
        $state = 'running'
        if ($j.Done) { if ($j.Error) { $state = 'failed' } else { $state = 'done' } }
        $out += [ordered]@{ model = $j.Model; state = $state; error = $j.Error; started = (ConvertTo-Unix $j.Started) }
    }
    return $out
}

function Get-OllamaStatus {
    $r = [ordered]@{ installed = $false; exe = $null; reachable = $false; version = $null
                     models = @(); running = @(); jobs = @(Get-JobList); latest = $script:OllamaLatest; newer = $false }
    $exe = Get-OllamaExe
    if ($exe) { $r.installed = $true; $r.exe = $exe }
    try { $v = Invoke-Ollama 'GET' '/api/version' $null 2; $r.reachable = $true; $r.installed = $true; $r.version = [string]$v.version }
    catch { return $r }
    if ($script:OllamaLatest) { $r.newer = (Test-NewerVersion $r.version $script:OllamaLatest.version) }
    try {
        $t = Invoke-Ollama 'GET' '/api/tags' $null 5
        $r.models = @(foreach ($m in @($t.models | Where-Object { $_ })) {
            [ordered]@{ name = [string]$m.name; size = [double]$m.size; modified = [string]$m.modified_at
                        family = [string]$m.details.family; params = [string]$m.details.parameter_size; quant = [string]$m.details.quantization_level }
        })
    } catch {}
    try {
        $ps = Invoke-Ollama 'GET' '/api/ps' $null 3
        $r.running = @(foreach ($m in @($ps.models | Where-Object { $_ })) {
            [ordered]@{ name = [string]$m.name; size = [double]$m.size; vram = [double]$m.size_vram; expires = [string]$m.expires_at }
        })
    } catch {}
    return $r
}

function Start-ModelPull([string]$model) {
    if ($script:Jobs.ContainsKey($model) -and -not $script:Jobs[$model].Done) { return @{ ok = $false; message = "$model is already downloading" } }
    $job = Start-Job -ArgumentList $OllamaBase, $model -ScriptBlock {
        param($base, $m)
        $b = @{ model = $m; stream = $false } | ConvertTo-Json -Compress
        try {
            $r = Invoke-RestMethod -Method Post -Uri ($base + '/api/pull') -Body $b -ContentType 'application/json' -TimeoutSec 14400 -UseBasicParsing -ErrorAction Stop
        } catch {
            $msg = $_.Exception.Message
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $msg = $_.ErrorDetails.Message }
            throw $msg
        }
        if ($r.error) { throw [string]$r.error }
    }
    $script:Jobs[$model] = @{ Job = $job; Model = $model; Started = (Get-Date); Done = $false; Error = $null; Ended = $null }
    Write-Log "pull $model started"
    return @{ ok = $true; message = "Downloading $model in the background" }
}

function Start-Ollama {
    $exe = Get-OllamaExe
    if (-not $exe) { return @{ ok = $false; message = 'Ollama is not installed on this PC' } }
    $uc = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User')
    if ($uc) { $env:OLLAMA_CONTEXT_LENGTH = $uc }
    $app = Join-Path ([IO.Path]::GetDirectoryName($exe)) 'ollama app.exe'
    if (Test-Path -LiteralPath $app) { Start-Process -FilePath $app }
    else { Start-Process -FilePath $exe -ArgumentList 'serve' -WindowStyle Hidden }
    Write-Log 'start ollama'
    return @{ ok = $true; message = 'Starting Ollama' }
}

function Update-OllamaLatest {
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/ollama/ollama/releases/latest' -UserAgent 'SodaDesktop-Windows' -TimeoutSec 12 -UseBasicParsing -ErrorAction Stop
    $tag = ([string]$rel.tag_name) -replace '^v', ''
    $script:OllamaLatest = [ordered]@{ version = $tag; url = [string]$rel.html_url; checked = (ConvertTo-Unix (Get-Date)) }
}


# ------------------------------------------------------------------ Hermes Agent + AI Studio chat
$ConfigureAi = Join-Path $RT 'configure-ai.ps1'
$script:HermesVer = @{}
$script:Chats = @{}

function Update-PathFromRegistry {
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine'); $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($m, $u) | Where-Object { $_ }) -join ';'
}
function Get-HermesExe {
    Update-PathFromRegistry
    $c = Get-Command hermes -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @((Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.exe'), (Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.cmd'),
                     (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\hermes.exe'), (Join-Path $env:USERPROFILE '.local\bin\hermes.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}
function Get-HermesVersion([string]$exe) {
    $mt = ''
    try { $mt = [string](Get-Item -LiteralPath $exe -ErrorAction Stop).LastWriteTimeUtc.Ticks } catch {}
    $k = "$exe|$mt"
    if ($script:HermesVer.ContainsKey($k)) { return $script:HermesVer[$k] }
    $v = ''
    try {
        $j = Start-Job -ArgumentList $exe -ScriptBlock { param($e) & $e --version 2>&1 | Out-String }
        if (Wait-Job -Job $j -Timeout 20) { $v = (Receive-Job -Job $j | Out-String).Trim() } else { Stop-Job -Job $j }
        Remove-Job -Job $j -Force -ErrorAction SilentlyContinue
    } catch {}
    $line = (($v -split "`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    $script:HermesVer = @{ $k = [string]$line }
    return [string]$line
}
function Get-HermesConfigFile {
    foreach ($p in @($env:HERMES_HOME, (Join-Path $env:LOCALAPPDATA 'hermes'), (Join-Path $env:USERPROFILE '.hermes'))) {
        if ($p -and (Test-Path -LiteralPath (Join-Path $p 'config.yaml'))) { return (Join-Path $p 'config.yaml') }
    }
    return $null
}
function Read-HermesModel([string]$file) {
    $r = [ordered]@{}
    if (-not $file) { return $r }
    $in = $false
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        if ($line -match '^model:\s*(.*)$') {
            $in = $true
            $v = $Matches[1].Trim()
            if ($v -and $v -notmatch '^#') { $r.default = $v.Trim('"', "'"); $in = $false }
            continue
        }
        if ($in) {
            if ($line -match '^\S') { break }
            if ($line -match '^\s{1,4}(provider|default|model|base_url|context_length)\s*:\s*(.*?)\s*(#.*)?$') {
                $r[$Matches[1]] = $Matches[2].Trim('"', "'")
            }
        }
    }
    return $r
}
function Test-Gateway {
    try { $h = Invoke-RestMethod -Uri 'http://127.0.0.1:8642/health' -TimeoutSec 2 -UseBasicParsing -ErrorAction Stop; return ([string]$h.status -eq 'ok') }
    catch { return $false }
}
function Get-HermesStatus {
    $exe = Get-HermesExe
    $cfg = Get-HermesConfigFile
    $m = Read-HermesModel $cfg
    $local = ($m.provider -eq 'custom' -and [string]$m.base_url -match '^https?://(127\.0\.0\.1|localhost):11434')
    $ctx = 0
    [int]::TryParse([string]$m.context_length, [ref]$ctx) | Out-Null
    $octx = 0
    [int]::TryParse([string][Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User'), [ref]$octx) | Out-Null
    $r = [ordered]@{
        installed = [bool]$exe; exe = $exe; version = $null; configFile = $cfg; model = $m
        usesLocalOllama = $local; ollamaContext = $octx; gateway = (Test-Gateway)
        configured = ($local -and $m.default -and $ctx -ge 64000 -and $octx -ge 64000)
    }
    if ($exe) { $r.version = Get-HermesVersion $exe }
    return $r
}
function Open-ConsoleScript([string]$file, [string[]]$extra) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $file + '"')) + $extra
    Start-Process -FilePath 'powershell.exe' -ArgumentList $a
}
function Open-ConsoleCommand([string]$title, [string]$cmd) {
    $c = "`$Host.UI.RawUI.WindowTitle = '$title'; Write-Host '== $title' -ForegroundColor Cyan; $cmd; Write-Host ''; Read-Host 'Press Enter to close this window' | Out-Null"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($c))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc)
}
function Start-HermesGateway {
    $exe = Get-HermesExe
    if (-not $exe) { return @{ ok = $false; message = 'Hermes Agent is not installed' } }
    if (Test-Gateway) { return @{ ok = $true; message = 'The Hermes Gateway is already running' } }
    $log = Join-Path $LogDir 'hermes-gateway.log'
    $c = "`$env:API_SERVER_ENABLED='true'; & '" + $exe.Replace("'", "''") + "' gateway run *>> '" + $log.Replace("'", "''") + "'"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($c))
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-EncodedCommand', $enc)
    Write-Log 'start hermes gateway'
    return @{ ok = $true; message = "Starting the Hermes Gateway on 127.0.0.1:8642 (log: $log)" }
}
function Stop-HermesGateway {
    $n = 0
    foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, CommandLine -ErrorAction SilentlyContinue)) {
        $cl = [string]$p.CommandLine
        if ($cl -match '(?i)hermes' -and $cl -match '(?i)gateway\s+run') { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; $n++ } catch {} }
    }
    Write-Log "stop hermes gateway: $n process(es)"
    if ($n) { return @{ ok = $true; message = 'Stopped the Hermes Gateway' } }
    return @{ ok = $false; message = "The Hermes Gateway wasn't running" }
}

function Start-Chat($b) {
    $model = Get-Field $b 'model'
    if ($model -notmatch $ModelRe) { return @{ ok = $false; message = 'Pick a model first' } }
    $msgs = @()
    if ($b -and $b.PSObject.Properties['messages']) {
        foreach ($m in @($b.messages)) {
            $role = [string]$m.role
            if ($role -notin @('system', 'user', 'assistant')) { continue }
            $msgs += [ordered]@{ role = $role; content = ([string]$m.content) }
        }
    }
    if (-not $msgs.Count) { return @{ ok = $false; message = 'Nothing to send' } }
    foreach ($k in @($script:Chats.Keys)) { $c = $script:Chats[$k]; if (((Get-Date) - $c.Started).TotalMinutes -gt 30) { Remove-Job -Job $c.Job -Force -ErrorAction SilentlyContinue; $script:Chats.Remove($k) } }
    $body = [ordered]@{ model = $model; messages = $msgs; stream = $false } | ConvertTo-Json -Depth 5 -Compress
    $job = Start-Job -ArgumentList $OllamaBase, $body -ScriptBlock {
        param($base, $json)
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        try {
            $r = Invoke-RestMethod -Method Post -Uri ($base + '/api/chat') -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 1800 -UseBasicParsing -ErrorAction Stop
        } catch {
            $msg = $_.Exception.Message
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $msg = $_.ErrorDetails.Message }
            throw $msg
        }
        [ordered]@{ content = [string]$r.message.content; evalCount = [int]$r.eval_count; evalNs = [double]$r.eval_duration; totalNs = [double]$r.total_duration }
    }
    $tb2 = New-Object byte[] 6; $Rng.GetBytes($tb2)
    $id = -join ($tb2 | ForEach-Object { $_.ToString('x2') })
    $script:Chats[$id] = @{ Job = $job; Started = (Get-Date); Model = $model }
    return @{ ok = $true; id = $id }
}
function Get-Chat([string]$id) {
    $c = $script:Chats[$id]
    if (-not $c) { return @{ ok = $false; state = 'gone'; message = 'That reply is no longer available' } }
    $st = [string]$c.Job.State
    if ($st -eq 'Running' -or $st -eq 'NotStarted') { return @{ ok = $true; state = 'running'; seconds = [int]((Get-Date) - $c.Started).TotalSeconds } }
    $out = $null; $err = $null
    try { $out = Receive-Job -Job $c.Job -ErrorAction Stop | Select-Object -Last 1 } catch { $err = $_.Exception.Message }
    Remove-Job -Job $c.Job -Force -ErrorAction SilentlyContinue
    $script:Chats.Remove($id)
    if ($err -or -not $out) { return @{ ok = $false; state = 'failed'; message = $(if ($err) { $err } else { 'No reply' }) } }
    return @{ ok = $true; state = 'done'; content = $out.content; tokens = $out.evalCount; seconds = [math]::Round($out.totalNs / 1e9, 1)
              tokPerSec = $(if ($out.evalNs -gt 0) { [math]::Round($out.evalCount / ($out.evalNs / 1e9), 1) } else { 0 }) }
}

# Claude Notes, Files and Terminal
. (Join-Path $RT 'workspace.ps1')

# ------------------------------------------------------------------ HTTP
$Csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
$ModelRe = '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,150}$'

function Send-Resp($ctx, [int]$code, [string]$type, $body, $extra) {
    $r = $ctx.Response
    $r.StatusCode = $code
    $r.ContentType = $type
    $r.Headers['Cache-Control'] = 'no-store'
    $r.Headers['X-Content-Type-Options'] = 'nosniff'
    $r.Headers['Referrer-Policy'] = 'no-referrer'
    if ($extra) { foreach ($k in $extra.Keys) { $r.Headers[$k] = [string]$extra[$k] } }
    if ($body -is [byte[]]) { $buf = $body } else { $buf = [Text.Encoding]::UTF8.GetBytes([string]$body) }
    $r.ContentLength64 = $buf.Length
    if ($buf.Length -gt 0) { $r.OutputStream.Write($buf, 0, $buf.Length) }
    $r.OutputStream.Close()
}

function Send-Json($ctx, [int]$code, $obj) {
    Send-Resp $ctx $code 'application/json; charset=utf-8' (ConvertTo-Json -InputObject $obj -Depth 6 -Compress) $null
}

function Read-Body($req) {
    if (-not $req.HasEntityBody) { return $null }
    $sr = New-Object System.IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
    $t = $sr.ReadToEnd(); $sr.Close()
    if (-not $t) { return $null }
    try { return ($t | ConvertFrom-Json) } catch { return $null }
}

function Get-Field($b, [string]$k) {
    if ($b -and $b.PSObject.Properties[$k]) { return [string]$b.$k }
    return ''
}

function Handle-Request($ctx) {
    $req = $ctx.Request
    if (-not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address)) { Send-Resp $ctx 403 'text/plain' 'forbidden' $null; return }
    $hh = [string]$req.Headers['Host']
    if ($hh -ne "localhost:$Port" -and $hh -ne "127.0.0.1:$Port") { Send-Resp $ctx 403 'text/plain' 'forbidden' $null; return }
    $m = $req.HttpMethod
    $p = $req.Url.AbsolutePath
    $q = $req.QueryString

    if ($p -eq '/ping') { Send-Resp $ctx 200 'text/plain' 'soda-desktop-win' $null; return }
    if ($m -eq 'GET' -and ($p -eq '/' -or $p -eq '/index.html')) {
        $html = [IO.File]::ReadAllText($IndexPath, [Text.Encoding]::UTF8).Replace('__SD_TOKEN__', $Token)
        Send-Resp $ctx 200 'text/html; charset=utf-8' $html @{ 'Content-Security-Policy' = $Csp; 'X-Frame-Options' = 'DENY' }
        return
    }
    if ($p -eq '/favicon.ico') { Send-Resp $ctx 204 'text/plain' '' $null; return }
    if (-not $p.StartsWith('/api/')) { Send-Resp $ctx 404 'text/plain' 'not found' $null; return }

    # every API call needs the key; POSTs must send it as a header and come from this page
    $hdrTok = [string]$req.Headers['X-SD-Token']
    $tok = $hdrTok
    if (-not $tok) { $tok = [string]$q['t'] }
    if ($tok -ne $Token) { Send-Json $ctx 403 @{ ok = $false; message = 'bad key' }; return }
    if ($m -eq 'POST') {
        $origin = [string]$req.Headers['Origin']
        if (-not $hdrTok -or ($origin -and $origin -ne "http://localhost:$Port" -and $origin -ne "http://127.0.0.1:$Port")) {
            Send-Json $ctx 403 @{ ok = $false; message = 'forbidden' }; return
        }
    }
    $b = $null
    if ($m -eq 'POST') { $b = Read-Body $req }

    if ($m -eq 'GET' -and $p -eq '/api/apps') {
        if ($q['refresh'] -or ((ConvertTo-Unix (Get-Date)) - $script:ScannedAt) -gt 300) { Update-AppScan }
        Send-Json $ctx 200 (Get-AppsPayload); return
    }
    if ($m -eq 'GET' -and $p -eq '/api/status') { Send-Json $ctx 200 (Get-StatusPayload); return }
    if ($m -eq 'GET' -and $p -eq '/api/icon') {
        $a = $script:ById[[string]$q['id']]
        $png = $null
        if ($a) { $png = Get-IconBytes $a }
        if ($png) { Send-Resp $ctx 200 'image/png' $png @{ 'Cache-Control' = 'max-age=86400' } }
        else { Send-Resp $ctx 404 'text/plain' 'no icon' @{ 'Cache-Control' = 'max-age=3600' } }
        return
    }
    if ($m -eq 'POST' -and $p -match '^/api/(launch|quit|reveal)$') {
        $action = $Matches[1]
        $a = $script:ById[(Get-Field $b 'id')]
        if (-not $a) { Send-Json $ctx 404 @{ ok = $false; message = 'Unknown app' }; return }
        Send-Json $ctx 200 (Invoke-AppAction $action $a); return
    }

    if ($m -eq 'GET' -and $p -eq '/api/ollama/status') { Send-Json $ctx 200 (Get-OllamaStatus); return }
    if ($m -eq 'POST' -and $p -eq '/api/ollama/start') { Send-Json $ctx 200 (Start-Ollama); return }
    if ($m -eq 'POST' -and $p -eq '/api/ollama/check-update') {
        try { Update-OllamaLatest } catch { Send-Json $ctx 200 @{ ok = $false; message = "Couldn't reach GitHub: $($_.Exception.Message)" }; return }
        $cur = $null
        try { $cur = [string](Invoke-Ollama 'GET' '/api/version' $null 2).version } catch {}
        $newer = $false
        if ($cur) { $newer = Test-NewerVersion $cur $script:OllamaLatest.version }
        Send-Json $ctx 200 @{ ok = $true; current = $cur; latest = $script:OllamaLatest.version; newer = $newer; url = $script:OllamaLatest.url }
        return
    }
    if ($m -eq 'POST' -and $p -match '^/api/ollama/(pull|unload|delete)$') {
        $action = $Matches[1]
        $model = Get-Field $b 'model'
        if ($model -notmatch $ModelRe) { Send-Json $ctx 400 @{ ok = $false; message = 'That model name looks wrong' }; return }
        if ($action -eq 'pull') { Send-Json $ctx 200 (Start-ModelPull $model); return }
        try {
            if ($action -eq 'unload') {
                Invoke-Ollama 'POST' '/api/generate' @{ model = $model; keep_alive = 0 } 30 | Out-Null
                Send-Json $ctx 200 @{ ok = $true; message = "Unloaded $model from memory" }
            } else {
                Invoke-Ollama 'DELETE' '/api/delete' @{ model = $model } 30 | Out-Null
                Write-Log "deleted model $model"
                Send-Json $ctx 200 @{ ok = $true; message = "Deleted $model" }
            }
        } catch { Send-Json $ctx 200 @{ ok = $false; message = "Ollama said: $($_.Exception.Message)" } }
        return
    }
    if ($m -eq 'POST' -and $p -eq '/api/ai/update-window') {
        if (-not (Test-Path -LiteralPath $UpdateAi)) { Send-Json $ctx 200 @{ ok = $false; message = 'update-ai.ps1 is missing; run the installer again' }; return }
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $UpdateAi + '"'))
        Write-Log 'opened the local AI update window'
        Send-Json $ctx 200 @{ ok = $true; message = 'Opened the local AI update window' }
        return
    }
    if ($m -eq 'GET' -and $p -eq '/api/hermes/status') { Send-Json $ctx 200 (Get-HermesStatus); return }
    if ($m -eq 'POST' -and $p -eq '/api/ai/configure-window') {
        if (-not (Test-Path -LiteralPath $ConfigureAi)) { Send-Json $ctx 200 @{ ok = $false; message = 'configure-ai.ps1 is missing; run the installer again' }; return }
        Open-ConsoleScript $ConfigureAi @(); Write-Log 'opened configure-ai'
        Send-Json $ctx 200 @{ ok = $true; message = 'Opened the Configure Local AI window' }; return
    }
    if ($m -eq 'POST' -and $p -eq '/api/hermes/update-window') {
        $exe = Get-HermesExe
        if (-not $exe) { Send-Json $ctx 200 @{ ok = $false; message = 'Hermes Agent is not installed' }; return }
        $q2 = "'" + $exe.Replace("'", "''") + "'"
        Open-ConsoleCommand 'Hermes Agent update' ("& $q2 update --check; Write-Host ''; `$a = Read-Host 'Install the update now? [y/N]'; if (`$a -match '^[Yy]') { & $q2 update }")
        Send-Json $ctx 200 @{ ok = $true; message = 'Opened the Hermes update window' }; return
    }
    if ($m -eq 'POST' -and $p -eq '/api/hermes/doctor-window') {
        $exe = Get-HermesExe
        if (-not $exe) { Send-Json $ctx 200 @{ ok = $false; message = 'Hermes Agent is not installed' }; return }
        Open-ConsoleCommand 'Hermes doctor' ("& '" + $exe.Replace("'", "''") + "' doctor")
        Send-Json $ctx 200 @{ ok = $true; message = 'Opened hermes doctor' }; return
    }
    if ($m -eq 'POST' -and $p -eq '/api/hermes/chat-window') {
        $exe = Get-HermesExe
        if (-not $exe) { Send-Json $ctx 200 @{ ok = $false; message = 'Hermes Agent is not installed' }; return }
        Start-Process -FilePath $exe -ArgumentList 'chat' -WorkingDirectory $env:USERPROFILE
        Send-Json $ctx 200 @{ ok = $true; message = 'Opened Hermes chat' }; return
    }
    if ($m -eq 'POST' -and $p -eq '/api/hermes/gateway/start') { Send-Json $ctx 200 (Start-HermesGateway); return }
    if ($m -eq 'POST' -and $p -eq '/api/hermes/gateway/stop') { Send-Json $ctx 200 (Stop-HermesGateway); return }
    if ($m -eq 'POST' -and $p -eq '/api/ai/chat') { Send-Json $ctx 200 (Start-Chat $b); return }
    if ($m -eq 'GET' -and $p -eq '/api/ai/chat') { Send-Json $ctx 200 (Get-Chat ([string]$q['id'])); return }
    if (Invoke-WorkspaceRoute $ctx $m $p $q $b) { return }
    if ($m -eq 'POST' -and $p -eq '/api/shutdown') {
        $script:Quit = $true
        Send-Json $ctx 200 @{ ok = $true }
        return
    }
    Send-Json $ctx 404 @{ ok = $false; message = 'not found' }
}

# ------------------------------------------------------------------ main loop
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try { $listener.Start() }
catch { Write-Log "cannot listen on localhost:$Port - $($_.Exception.Message)"; exit 1 }
Set-Content -LiteralPath (Join-Path $State 'server.pid') -Value $PID
Write-Log "Soda Desktop for Windows listening on http://localhost:$Port/ (PowerShell $($PSVersionTable.PSVersion))"
try { Update-AppScan } catch { Write-Log "app scan failed: $($_.Exception.Message)" }

while ($listener.IsListening -and -not $script:Quit) {
    try { $ctx = $listener.GetContext() } catch { break }
    try { Handle-Request $ctx }
    catch {
        Write-Log ('error on {0}: {1}' -f $ctx.Request.Url.AbsolutePath, $_.Exception.Message)
        try { Send-Resp $ctx 500 'text/plain' 'error' $null } catch {}
    }
}
foreach ($k in @($script:Jobs.Keys)) { try { Stop-Job -Job $script:Jobs[$k].Job -ErrorAction SilentlyContinue } catch {} }
try { Stop-AllTermJobs } catch {}
try { $listener.Stop(); $listener.Close() } catch {}
Remove-Item -LiteralPath (Join-Path $State 'server.pid') -ErrorAction SilentlyContinue
Write-Log 'stopped'
