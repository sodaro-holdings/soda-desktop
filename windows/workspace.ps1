# =============================================================================
#  Soda Desktop for Windows - Claude Notes, Files and Terminal
#  Dot-sourced by server.ps1. Every path is checked against the allowed folders
#  in %LOCALAPPDATA%\SodaDesktop\workspace.json. The window can read that file
#  but never change it: edit it yourself (Notepad) to add or remove folders, or
#  set "terminal": false to turn the Terminal off. "aiLinks" lists the web
#  pages the header chips open in your default browser (https only, max 8).
#  The Terminal runs Windows PowerShell commands as you. Its folder must be an
#  allowed folder, but a command itself can reach anything your account can.
# =============================================================================
$WsConfigFile = Join-Path $State 'workspace.json'
$WsMaxRead    = 2MB
$WsNoteExt    = '^\.(md|markdown|txt)$'
$script:WsCfg = $null
$script:WsCfgStamp = '-'
$script:TermJobs = @{}

function Get-WsDefaults {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $od = $env:OneDriveCommercial
    if (-not $od) { $od = $env:OneDrive }
    $odDocs = $null
    if ($od) { $odDocs = Join-Path $od 'Documents' }
    $claude = $null
    foreach ($c in @($(if ($odDocs) { Join-Path $odDocs 'claude' }), (Join-Path $docs 'claude'))) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Container)) { $claude = $c; break }
    }
    if (-not $claude) { if ($odDocs) { $claude = Join-Path $odDocs 'claude' } else { $claude = Join-Path $docs 'claude' } }
    $roots = @($claude)
    foreach ($r in @($odDocs, $docs, (Join-Path $env:USERPROFILE 'Downloads'), (Join-Path $env:USERPROFILE 'source\repos'))) {
        if ($r -and (Test-Path -LiteralPath $r -PathType Container)) { $roots += $r }
    }
    return @{ notesDir = $claude; roots = $roots }
}

function Get-WsDefaultLinks {
    return @([ordered]@{ name = 'Copilot'; url = 'https://m365.cloud.microsoft/chat' })
}

function ConvertTo-WsLinks($list) {
    $out = @()
    foreach ($x in @($list)) {
        if (-not $x) { continue }
        $n = ([string]$x.name).Trim()
        $u = ([string]$x.url).Trim()
        if (-not $n -or $n.Length -gt 24) { continue }
        $uri = $null
        if (-not [Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$uri)) { continue }
        if ($uri.Scheme -ne 'https' -or $uri.UserInfo) { continue }
        $out += [ordered]@{ name = $n; url = $uri.AbsoluteUri; host = $uri.Host }
        if ($out.Count -ge 8) { break }
    }
    return $out
}

function Get-WsConfig {
    $stamp = ''
    if (Test-Path -LiteralPath $WsConfigFile) { $stamp = [string](Get-Item -LiteralPath $WsConfigFile).LastWriteTimeUtc.Ticks }
    if ($script:WsCfg -and $stamp -eq $script:WsCfgStamp) { return $script:WsCfg }
    $d = Get-WsDefaults
    $cfg = [ordered]@{ notesDir = $d.notesDir; roots = @($d.roots); terminal = $true; terminalTimeoutSec = 600
                       aiLinks = @(ConvertTo-WsLinks (Get-WsDefaultLinks)); error = $null }
    if ($stamp) {
        try {
            $j = [IO.File]::ReadAllText($WsConfigFile) | ConvertFrom-Json
            if ($j.notesDir) { $cfg.notesDir = [Environment]::ExpandEnvironmentVariables([string]$j.notesDir) }
            if ($j.roots) { $cfg.roots = @($j.roots | ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_) } | Where-Object { $_ }) }
            if ($null -ne $j.terminal) { $cfg.terminal = [bool]$j.terminal }
            if ($j.terminalTimeoutSec) { $cfg.terminalTimeoutSec = [math]::Min(3600, [math]::Max(10, [int]$j.terminalTimeoutSec)) }
            if ($null -ne $j.aiLinks) { $cfg.aiLinks = @(ConvertTo-WsLinks $j.aiLinks) }
        } catch {
            $cfg.error = "workspace.json couldn't be read ($($_.Exception.Message)); using the default folders"
            Write-Log $cfg.error
        }
    } else {
        try {
            [ordered]@{
                _help = 'Folders Soda Desktop may open (Notes, Files, Terminal). Edit this file, save it, and Soda Desktop picks it up. Set terminal to false to turn the Terminal off. aiLinks are the header chips (name + https url); they only open the page in your browser.'
                notesDir = $cfg.notesDir; roots = @($cfg.roots); terminal = $true; terminalTimeoutSec = 600
                aiLinks = @(Get-WsDefaultLinks)
            } | ConvertTo-Json | Set-Content -LiteralPath $WsConfigFile -Encoding UTF8
            $stamp = [string](Get-Item -LiteralPath $WsConfigFile).LastWriteTimeUtc.Ticks
        } catch {}
    }
    if ($cfg.notesDir -and ($cfg.roots -notcontains $cfg.notesDir)) { $cfg.roots = @($cfg.notesDir) + @($cfg.roots) }   # the notes folder is always allowed
    $cfg.roots = @($cfg.roots | ForEach-Object { try { [IO.Path]::GetFullPath($_).TrimEnd('\') } catch {} } | Where-Object { $_ } | Select-Object -Unique)
    if ($cfg.notesDir) { try { $cfg.notesDir = [IO.Path]::GetFullPath($cfg.notesDir).TrimEnd('\') } catch {} }
    $script:WsCfg = $cfg
    $script:WsCfgStamp = $stamp
    return $cfg
}

# A path is usable only if it is one of the allowed folders or inside one.
function Resolve-WsPath([string]$path, $cfg) {
    if (-not $path) { return $null }
    $path = [Environment]::ExpandEnvironmentVariables($path.Trim())
    if ($path -match '^\\\\[?.]\\') { return $null }            # device paths
    if ($path.IndexOf(':', 2) -ge 0) { return $null }            # alternate data streams
    try { $full = [IO.Path]::GetFullPath($path).TrimEnd('\') } catch { return $null }
    foreach ($r in $cfg.roots) {
        if ($full -ieq $r -or $full.StartsWith($r + '\', [StringComparison]::OrdinalIgnoreCase)) {
            if ($full -match '^[A-Za-z]:$') { return $full + '\' }
            return $full
        }
    }
    return $null
}
function Get-WsRootOf([string]$full, $cfg) {
    foreach ($r in $cfg.roots) { if ($full -ieq $r -or $full.StartsWith($r + '\', [StringComparison]::OrdinalIgnoreCase)) { return $r } }
    return $null
}
function Test-CloudOnly($fi) { return ((([int64]$fi.Attributes) -band 0x441000) -ne 0) }   # OneDrive "online-only" files
function Test-WsName([string]$n) {
    return ($n -and $n.Trim() -eq $n -and $n.Length -le 200 -and $n -notmatch '[\\/:*?"<>|]' -and
            $n -notmatch '^(con|prn|aux|nul|com\d|lpt\d)(\.|$)' -and $n -notmatch '\.$')
}

# ------------------------------------------------------------------ read / write text
function Read-WsText([string]$full) {
    $fi = Get-Item -LiteralPath $full -ErrorAction Stop
    if ($fi.PSIsContainer) { throw 'That is a folder.' }
    if ($fi.Length -gt $WsMaxRead) { throw ("{0} is {1:N1} MB. Files over 2 MB aren't opened here; use Show in Explorer." -f $fi.Name, ($fi.Length / 1MB)) }
    $bytes = [IO.File]::ReadAllBytes($full)
    $enc = 'utf8'
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $enc = 'utf16'; $text = [Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
    } elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $enc = 'utf8bom'; $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes, 3, $bytes.Length - 3)
    } else {
        if ([Array]::IndexOf($bytes, [byte]0, 0, [math]::Min($bytes.Length, 8000)) -ge 0) { throw "$($fi.Name) looks like a binary file, so it isn't opened here." }
        try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
        catch { $enc = 'ansi'; $text = [Text.Encoding]::Default.GetString($bytes) }
    }
    $eol = 'lf'
    if ($text.Contains("`r`n")) { $eol = 'crlf' }
    return [ordered]@{ text = $text; encoding = $enc; eol = $eol; mtime = [string]$fi.LastWriteTimeUtc.Ticks
                       size = [double]$fi.Length; modified = (ConvertTo-Unix $fi.LastWriteTime) }
}

function Write-WsText([string]$full, [string]$content, [string]$mtime, [string]$encoding, [string]$eol, [bool]$force) {
    $exists = Test-Path -LiteralPath $full -PathType Leaf
    if ($exists -and $mtime -and -not $force) {
        $now = [string](Get-Item -LiteralPath $full).LastWriteTimeUtc.Ticks
        if ($now -ne $mtime) { return @{ ok = $false; conflict = $true; message = 'This file changed on disk since you opened it.' } }
    }
    if ($eol -eq 'crlf') { $content = $content -replace "`r?`n", "`r`n" }
    $enc = switch ($encoding) {
        'utf8bom' { New-Object System.Text.UTF8Encoding($true) }
        'utf16'   { [Text.Encoding]::Unicode }
        'ansi'    { [Text.Encoding]::Default }
        default   { New-Object System.Text.UTF8Encoding($false) }
    }
    $tmp = "$full.sd-tmp"
    [IO.File]::WriteAllText($tmp, $content, $enc)
    if ($exists) {
        try { [IO.File]::Replace($tmp, $full, [NullString]::Value) }
        catch { [IO.File]::Copy($tmp, $full, $true); Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    } else { [IO.File]::Move($tmp, $full) }
    $fi = Get-Item -LiteralPath $full
    Write-Log "saved $full"
    return @{ ok = $true; path = $full; name = $fi.Name; mtime = [string]$fi.LastWriteTimeUtc.Ticks; size = [double]$fi.Length; message = "Saved $($fi.Name)" }
}

# ------------------------------------------------------------------ Claude Notes
function Get-NotesList($cfg) {
    $root = $cfg.notesDir
    if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) {
        return [ordered]@{ ok = $true; root = $root; missing = $true; notes = @() }
    }
    $skip = '\\(node_modules|\.git|\.venv|venv|__pycache__|site-backups|backup[^\\]*)(\\|$)'
    $list = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -notmatch $WsNoteExt) { continue }
        $rel = $f.FullName.Substring($root.Length).TrimStart('\')
        if (('\' + $rel) -match $skip) { continue }
        $seg = $rel.Split('\')
        $cat = 'General'
        if ($seg.Length -gt 1) { $cat = $seg[0] }
        if ($cat -eq 'AI-Dev-OS-Notes') { $cat = 'My notes' }
        [void]$list.Add([ordered]@{ path = $f.FullName; rel = $rel; name = $f.BaseName; category = $cat; size = [double]$f.Length
                                    modified = (ConvertTo-Unix $f.LastWriteTime); cloud = (Test-CloudOnly $f) })
        if ($list.Count -ge 3000) { break }
    }
    return [ordered]@{ ok = $true; root = $root; truncated = ($list.Count -ge 3000); notes = @($list | Sort-Object { - $_.modified }) }
}

function Save-Note($b, $cfg) {
    $content = Get-Field $b 'content'
    $force = [bool]($b -and $b.PSObject.Properties['force'] -and $b.force)
    $path = Get-Field $b 'path'
    if ($path) {
        $full = Resolve-WsPath $path $cfg
        if (-not $full -or -not (Test-Path -LiteralPath $full -PathType Leaf)) { return @{ ok = $false; message = 'That note is outside your allowed folders, or was moved.' } }
    } else {
        $title = (Get-Field $b 'title').Trim()
        if (-not $title) { return @{ ok = $false; message = 'Give the note a title.' } }
        $slug = ($title -replace '[\\/:*?"<>|]+', '-').Trim([char[]]' .-')
        if (-not $slug) { $slug = 'note' }
        if ($slug.Length -gt 80) { $slug = $slug.Substring(0, 80) }
        $dir = Join-Path $cfg.notesDir 'AI-Dev-OS-Notes'
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        $full = Join-Path $dir ($slug + '.md')
        $n = 2
        while (Test-Path -LiteralPath $full) { $full = Join-Path $dir ("$slug-$n.md"); $n++ }
        if (-not $content) { $content = "# $title`n`n" }
    }
    return (Write-WsText $full $content (Get-Field $b 'mtime') (Get-Field $b 'encoding') (Get-Field $b 'eol') $force)
}

# ------------------------------------------------------------------ Files
function Get-WsDir([string]$full, $cfg) {
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { throw "Folder not found: $full" }
    $entries = New-Object System.Collections.ArrayList
    foreach ($i in @(Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue)) {
        if ($i.Name -match '^(desktop\.ini|thumbs\.db|~\$.*|.*\.sd-tmp)$') { continue }
        $size = 0
        if (-not $i.PSIsContainer) { $size = [double]$i.Length }
        [void]$entries.Add([ordered]@{ name = $i.Name; dir = [bool]$i.PSIsContainer; size = $size; modified = (ConvertTo-Unix $i.LastWriteTime)
                                       hidden = ((([int64]$i.Attributes) -band 2) -ne 0); cloud = (Test-CloudOnly $i) })
        if ($entries.Count -ge 3000) { break }
    }
    $sorted = @($entries | Sort-Object @{ Expression = { -not $_.dir } }, @{ Expression = { $_.name.ToLower() } })
    $root = Get-WsRootOf $full.TrimEnd('\') $cfg
    $isRoot = ($full.TrimEnd('\') -ieq $root)
    $parent = $null
    if (-not $isRoot) { $parent = [IO.Path]::GetDirectoryName($full) }
    $git = $null
    $d = $full
    for ($k = 0; $k -lt 40 -and $d; $k++) {
        if (-not (Resolve-WsPath $d $cfg)) { break }
        $head = Join-Path $d '.git\HEAD'
        if (Test-Path -LiteralPath $head -PathType Leaf) {
            $h = [string](Get-Content -LiteralPath $head -TotalCount 1)
            $br = $h -replace '^ref:\s*refs/heads/', ''
            if ($h -notmatch '^ref:') { $br = 'detached ' + $h.Substring(0, [math]::Min(7, $h.Length)) }
            $git = @{ root = $d; branch = $br }
            break
        }
        $d = [IO.Path]::GetDirectoryName($d)
    }
    return [ordered]@{ ok = $true; path = $full; root = $root; isRoot = $isRoot; parent = $parent; git = $git
                       truncated = ($entries.Count -ge 3000); entries = $sorted }
}

function New-WsItem($b, $cfg) {
    $dir = Resolve-WsPath (Get-Field $b 'dir') $cfg
    if (-not $dir -or -not (Test-Path -LiteralPath $dir -PathType Container)) { return @{ ok = $false; message = 'That folder is outside your allowed folders.' } }
    $name = Get-Field $b 'name'
    if (-not (Test-WsName $name)) { return @{ ok = $false; message = "'$name' isn't a valid file or folder name." } }
    $full = Join-Path $dir $name
    if (Test-Path -LiteralPath $full) { return @{ ok = $false; message = "$name already exists." } }
    if ((Get-Field $b 'kind') -eq 'folder') { [IO.Directory]::CreateDirectory($full) | Out-Null }
    else { [IO.File]::WriteAllText($full, '', (New-Object System.Text.UTF8Encoding($false))) }
    Write-Log "created $full"
    return @{ ok = $true; path = $full; message = "Created $name" }
}

# ------------------------------------------------------------------ Terminal
function Add-TermLine($t, [string]$s) {
    [void]$t.Lines.Add($s)
    if ($t.Lines.Count -gt 5000) { $t.Lines.RemoveRange(0, 1000); $t.Base = $t.Base + 1000 }
}

function Stop-TermJob($t, [string]$why) {
    if ($t.Done) { return }
    $t.Killed = $why
    if ($t.Pid) { & taskkill.exe /T /F /PID $t.Pid 2>&1 | Out-Null }   # the job's own process and everything it started
    try { Stop-Job -Job $t.Job -ErrorAction SilentlyContinue } catch {}
}

function Update-TermJob($t) {
    if ($t.Done) { return }
    $rev = $null
    $items = @(Receive-Job -Job $t.Job -ErrorAction SilentlyContinue -ErrorVariable rev)
    foreach ($o in $items) {
        $s = [string]$o
        if ($s.StartsWith('__PID__')) { $t.Pid = [int]$s.Substring(7); continue }
        if ($s.StartsWith('__EXIT__')) { $t.Exit = [int64]$s.Substring(8); continue }
        Add-TermLine $t $s
    }
    foreach ($e in @($rev)) { if ($e) { Add-TermLine $t ('ERROR: ' + [string]$e) } }
    $st = [string]$t.Job.State
    if ($st -eq 'Completed' -or $st -eq 'Failed' -or $st -eq 'Stopped') {
        $t.Done = $true
        $t.Ended = Get-Date
        if ($null -eq $t.Exit) { if ($t.Killed) { $t.Exit = -1 } else { $t.Exit = 1 } }
        Remove-Job -Job $t.Job -Force -ErrorAction SilentlyContinue
    } elseif (((Get-Date) - $t.Started).TotalSeconds -gt $t.Timeout) {
        Stop-TermJob $t "timed out after $($t.Timeout) s"
    }
}

function Start-TermJob($b, $cfg) {
    if (-not $cfg.terminal) { return @{ ok = $false; message = 'The Terminal is turned off ("terminal": false in workspace.json).' } }
    $cmd = Get-Field $b 'command'
    if (-not $cmd.Trim()) { return @{ ok = $false; message = 'Type a command first.' } }
    if ($cmd.Length -gt 8000) { return @{ ok = $false; message = 'That command is too long.' } }
    $cwd = Resolve-WsPath (Get-Field $b 'cwd') $cfg
    if (-not $cwd -or -not (Test-Path -LiteralPath $cwd -PathType Container)) { return @{ ok = $false; message = 'Pick a folder inside your allowed folders.' } }
    foreach ($k in @($script:TermJobs.Keys)) {
        $x = $script:TermJobs[$k]
        if ($x.Done -and ((Get-Date) - $x.Ended).TotalMinutes -gt 10) { $script:TermJobs.Remove($k) }
    }
    $running = @($script:TermJobs.Values | Where-Object { -not $_.Done }).Count
    if ($running -ge 3) { return @{ ok = $false; message = 'Three commands are already running. Stop one first.' } }
    $job = Start-Job -ArgumentList $cmd, $cwd -ScriptBlock {
        param($c, $d)
        "__PID__$PID"
        $failed = $false
        try {
            Set-Location -LiteralPath $d -ErrorAction Stop
            $global:LASTEXITCODE = 0
            Invoke-Expression $c 2>&1 | Out-String -Stream -Width 220
        } catch { 'ERROR: ' + $_.Exception.Message; $failed = $true }
        $code = 0
        if ($global:LASTEXITCODE) { $code = $global:LASTEXITCODE } elseif ($failed) { $code = 1 }
        "__EXIT__$code"
    }
    $tb3 = New-Object byte[] 6
    $Rng.GetBytes($tb3)
    $id = -join ($tb3 | ForEach-Object { $_.ToString('x2') })
    $script:TermJobs[$id] = @{ Job = $job; Id = $id; Cwd = $cwd; Started = (Get-Date); Ended = $null; Lines = (New-Object System.Collections.ArrayList)
                               Base = 0; Pid = 0; Exit = $null; Done = $false; Killed = $null; Timeout = $cfg.terminalTimeoutSec }
    Write-Log "terminal command started in $cwd"
    return @{ ok = $true; id = $id }
}

function Get-TermJob([string]$id, [int64]$from) {
    $t = $script:TermJobs[$id]
    if (-not $t) { return @{ ok = $false; message = 'That command is no longer available.' } }
    Update-TermJob $t
    $start = [int][math]::Max(0, $from - $t.Base)
    $lines = @()
    if ($start -lt $t.Lines.Count) { $lines = @($t.Lines.GetRange($start, $t.Lines.Count - $start)) }
    $end = Get-Date
    if ($t.Done) { $end = $t.Ended }
    return [ordered]@{ ok = $true; id = $id; done = $t.Done; exit = $t.Exit; killed = $t.Killed; skipped = ($from -lt $t.Base)
                       next = ($t.Base + $t.Lines.Count); seconds = [math]::Round(($end - $t.Started).TotalSeconds, 1); lines = $lines }
}

function Stop-AllTermJobs { foreach ($k in @($script:TermJobs.Keys)) { Stop-TermJob $script:TermJobs[$k] 'Soda Desktop stopped' } }

# ------------------------------------------------------------------ routes
function Invoke-WorkspaceRoute($ctx, [string]$m, [string]$p, $q, $b) {
    if ($p -notmatch '^/api/(ws|notes|files|term)/') { return $false }
    $cfg = Get-WsConfig
    $key = "$m $p"
    try {
        if ($key -eq 'GET /api/ws/config') {
            Send-Json $ctx 200 ([ordered]@{ ok = $true; notesDir = $cfg.notesDir; roots = @($cfg.roots); terminal = $cfg.terminal
                                            terminalTimeoutSec = $cfg.terminalTimeoutSec; configFile = $WsConfigFile; error = $cfg.error
                                            aiLinks = @($cfg.aiLinks | ForEach-Object { [ordered]@{ name = $_.name; host = $_.host } }) })
            return $true
        }
        if ($key -eq 'POST /api/ws/open-link') {
            $i = -1
            [void][int]::TryParse((Get-Field $b 'index'), [ref]$i)
            $links = @($cfg.aiLinks)
            if ($i -lt 0 -or $i -ge $links.Count) { Send-Json $ctx 200 @{ ok = $false; message = 'That link is no longer in workspace.json.' }; return $true }
            Start-Process -FilePath $links[$i].url
            Send-Json $ctx 200 @{ ok = $true; message = ('Opening ' + $links[$i].name + ' in your browser') }
            return $true
        }
        if ($key -eq 'POST /api/ws/open-config') {
            Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $WsConfigFile + '"')
            Send-Json $ctx 200 @{ ok = $true; message = 'Opened workspace.json in Notepad. Save it and Soda Desktop picks up the change.' }
            return $true
        }
        if ($key -eq 'GET /api/notes/list') { Send-Json $ctx 200 (Get-NotesList $cfg); return $true }
        if ($key -eq 'GET /api/notes/read' -or $key -eq 'GET /api/files/read') {
            $full = Resolve-WsPath ([string]$q['path']) $cfg
            if (-not $full) { Send-Json $ctx 200 @{ ok = $false; message = 'That path is outside your allowed folders.' }; return $true }
            $r = Read-WsText $full
            $r.ok = $true; $r.path = $full; $r.name = [IO.Path]::GetFileName($full)
            Send-Json $ctx 200 $r
            return $true
        }
        if ($key -eq 'POST /api/notes/save') { Send-Json $ctx 200 (Save-Note $b $cfg); return $true }
        if ($key -eq 'GET /api/files/list') {
            $want = [string]$q['path']
            if (-not $want) { $want = $cfg.roots[0] }
            $full = Resolve-WsPath $want $cfg
            if (-not $full) { Send-Json $ctx 200 @{ ok = $false; message = 'That folder is outside your allowed folders.' }; return $true }
            Send-Json $ctx 200 (Get-WsDir $full $cfg)
            return $true
        }
        if ($key -eq 'POST /api/files/write') {
            $full = Resolve-WsPath (Get-Field $b 'path') $cfg
            if (-not $full -or -not (Test-Path -LiteralPath $full -PathType Leaf)) { Send-Json $ctx 200 @{ ok = $false; message = 'That file is outside your allowed folders, or was moved.' }; return $true }
            $force = [bool]($b -and $b.PSObject.Properties['force'] -and $b.force)
            Send-Json $ctx 200 (Write-WsText $full (Get-Field $b 'content') (Get-Field $b 'mtime') (Get-Field $b 'encoding') (Get-Field $b 'eol') $force)
            return $true
        }
        if ($key -eq 'POST /api/files/new') { Send-Json $ctx 200 (New-WsItem $b $cfg); return $true }
        if ($key -eq 'POST /api/files/reveal') {
            $full = Resolve-WsPath (Get-Field $b 'path') $cfg
            if (-not $full -or -not (Test-Path -LiteralPath $full)) { Send-Json $ctx 200 @{ ok = $false; message = 'That path is outside your allowed folders.' }; return $true }
            if (Test-Path -LiteralPath $full -PathType Container) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $full + '"') }
            else { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $full + '"') }
            Send-Json $ctx 200 @{ ok = $true; message = 'Showing it in File Explorer' }
            return $true
        }
        if ($key -eq 'POST /api/term/run') { Send-Json $ctx 200 (Start-TermJob $b $cfg); return $true }
        if ($key -eq 'GET /api/term/job') {
            $from = [int64]0
            [void][int64]::TryParse([string]$q['from'], [ref]$from)
            Send-Json $ctx 200 (Get-TermJob ([string]$q['id']) $from)
            return $true
        }
        if ($key -eq 'POST /api/term/stop') {
            $t = $script:TermJobs[(Get-Field $b 'id')]
            if ($t -and -not $t.Done) { Stop-TermJob $t 'stopped'; Send-Json $ctx 200 @{ ok = $true; message = 'Stopping the command' } }
            else { Send-Json $ctx 200 @{ ok = $false; message = "That command isn't running." } }
            return $true
        }
    } catch {
        Send-Json $ctx 200 @{ ok = $false; message = $_.Exception.Message }
        return $true
    }
    return $false
}
