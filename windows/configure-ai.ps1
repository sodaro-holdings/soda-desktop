# =============================================================================
#  Soda Desktop for Windows - configure local AI (Ollama + Hermes Agent)
#  1. finds Ollama and Hermes (wherever they were installed)
#  2. gives Ollama the 64K context window Hermes requires, then restarts it
#  3. picks a model sized for this PC and downloads it if needed
#  4. points Hermes at Ollama on this PC (backs up its config first)
#  5. tests both
#  Asks before each change. Runs as you; no admin rights needed.
#  Log: %LOCALAPPDATA%\SodaDesktop\logs\configure-ai.log
# =============================================================================
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Base = 'http://127.0.0.1:11434'
$Ctx = 65536                     # Hermes rejects less than 64,000 tokens
$State = Join-Path $env:LOCALAPPDATA 'SodaDesktop'
$LogDir = Join-Path $State 'logs'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$Log = Join-Path $LogDir 'configure-ai.log'
try { Start-Transcript -Path $Log -Append | Out-Null } catch {}

function Ask([string]$q, [bool]$def) {
    $hint = '[y/N]'
    if ($def) { $hint = '[Y/n]' }
    $a = Read-Host "$q $hint"
    if (-not $a) { return $def }
    return ($a -match '^[Yy]')
}
function Step([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Ok([string]$t)   { Write-Host "  OK    $t" -ForegroundColor Green }
function Warn([string]$t) { Write-Host "  WARN  $t" -ForegroundColor Yellow }
function Bad([string]$t)  { Write-Host "  FAIL  $t" -ForegroundColor Red }
function Done { Write-Host ''; Write-Host "Log: $Log"; try { Stop-Transcript | Out-Null } catch {}; Read-Host 'Press Enter to close this window' | Out-Null; exit 0 }

function Find-Ollama {
    $pf = $env:ProgramFiles
    if ($env:ProgramW6432) { $pf = $env:ProgramW6432 }
    foreach ($p in @((Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'), (Join-Path $pf 'Ollama\ollama.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $c = Get-Command ollama -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return $null
}
function Find-Hermes {
    $env:Path = (@([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) | Where-Object { $_ }) -join ';'
    $c = Get-Command hermes -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @((Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.exe'), (Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.cmd'),
                     (Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.ps1'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\hermes.exe'),
                     (Join-Path $env:USERPROFILE '.local\bin\hermes.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}
function Test-Up { try { Invoke-RestMethod -Uri "$Base/api/version" -TimeoutSec 2 -UseBasicParsing | Out-Null; return $true } catch { return $false } }
function Start-OllamaApp([string]$exe) {
    $env:OLLAMA_CONTEXT_LENGTH = [string]$Ctx          # the new process inherits this
    $app = Join-Path ([IO.Path]::GetDirectoryName($exe)) 'ollama app.exe'
    if (Test-Path -LiteralPath $app) { Start-Process -FilePath $app } else { Start-Process -FilePath $exe -ArgumentList 'serve' -WindowStyle Hidden }
    for ($i = 0; $i -lt 40 -and -not (Test-Up); $i++) { Start-Sleep -Seconds 1 }
    return (Test-Up)
}
function Invoke-Hermes([string[]]$hargs) {
    if ($script:Hermes -match '\.ps1$') { $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:Hermes @hargs 2>&1 | Out-String }
    else { $out = & $script:Hermes @hargs 2>&1 | Out-String }
    $script:HermesExit = $LASTEXITCODE
    return $out.Trim()
}

Write-Host '== Soda Desktop: configure local AI (Ollama + Hermes Agent) ==' -ForegroundColor Cyan
Write-Host 'Everything here runs on this PC. Only model downloads come from ollama.com.'

# ---------------------------------------------------------------- 1. find them
Step '1. Find Ollama and Hermes'
$ollama = Find-Ollama
$script:Hermes = Find-Hermes
if ($ollama) { $v = (& $ollama --version 2>&1 | Out-String).Trim() -replace '\s+', ' '; Ok "Ollama: $ollama  ($v)" }
else { Bad 'Ollama not found. Install it (Update Local AI.cmd, or Company Portal), then run this again.'; Done }
if ($script:Hermes) { $hv = Invoke-Hermes @('--version'); Ok ("Hermes: $($script:Hermes)  (" + (($hv -split "`n")[0]) + ')') }
else { Warn 'Hermes Agent not found on PATH or in %LOCALAPPDATA%\hermes. Close and reopen this window after installing it; Ollama will still be configured.' }

$gb = 0
try { $gb = [math]::Round((Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory / 1GB) } catch {}
$gpus = @()
try { $gpus = @(Get-CimInstance -ClassName Win32_VideoController | ForEach-Object { $_.Name }) } catch {}
Write-Host "  This PC: $gb GB RAM, $([Environment]::ProcessorCount) logical CPUs, GPU: $(if ($gpus) { $gpus -join '; ' } else { 'unknown' })"

# ---------------------------------------------------------------- 2. context window
Step "2. Ollama context window (Hermes needs at least 64,000 tokens)"
$userCtx = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User')
$machineCtx = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'Machine')
$haveCtx = 0
[int]::TryParse([string]$(if ($userCtx) { $userCtx } else { $machineCtx }), [ref]$haveCtx) | Out-Null
if ($haveCtx -ge 64000) {
    Ok "OLLAMA_CONTEXT_LENGTH is already $haveCtx"
} else {
    Write-Host "  Ollama's default here is 4,096 tokens, which Hermes rejects at startup."
    if ($gb -gt 0 -and $gb -lt 16) { Warn "With $gb GB RAM, a 64K window uses a lot of memory and replies will be slow on CPU." }
    if (Ask "Set OLLAMA_CONTEXT_LENGTH=$Ctx for your account and restart Ollama?" $true) {
        [Environment]::SetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', [string]$Ctx, 'User')
        $haveCtx = $Ctx
        Ok "Saved OLLAMA_CONTEXT_LENGTH=$Ctx (user environment)"
        Get-Process -Name 'ollama app', 'ollama' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        if (Start-OllamaApp $ollama) { Ok 'Ollama restarted with the new context window' }
        else { Bad "Ollama didn't come back. Open it from the Start menu, then run this again."; Done }
    } else { Warn 'Skipped. Hermes will refuse to start until the context window is at least 64,000.' }
}
if (-not (Test-Up)) {
    Write-Host '  Ollama is not running; starting it...'
    if (-not (Start-OllamaApp $ollama)) { Bad "Ollama didn't start. Open it from the Start menu, then run this again."; Done }
}
$ver = (Invoke-RestMethod -Uri "$Base/api/version" -UseBasicParsing).version
Ok "Ollama $ver is running at $Base"

# ---------------------------------------------------------------- 3. model
Step '3. Model'
$have = @()
try { $have = @((Invoke-RestMethod -Uri "$Base/api/tags" -TimeoutSec 10 -UseBasicParsing).models | Where-Object { $_ } | ForEach-Object { [string]$_.name }) } catch {}
$rec = 'qwen3.5:4b'
if ($gb -ge 28) { $rec = 'qwen3.5:9b' }
if ($gb -gt 0 -and $gb -lt 12) { Warn "$gb GB RAM is tight for an agent model with a 64K window. Expect slow replies; a Remote Ollama on a bigger machine works better." }
if ($have.Count) { Write-Host "  Installed: $($have -join ', ')" } else { Write-Host '  No models installed yet.' }
$default = $rec
foreach ($h in $have) { if ($h -match '^(qwen3|qwen2\.5|llama3\.[1-9]|hermes|gemma4|mistral)') { $default = $h; break } }
$pick = Read-Host "  Model for Hermes and Soda Desktop [$default]"
if (-not $pick) { $pick = $default }
$pick = $pick.Trim()
if ($pick -notmatch '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,150}$') { Bad "'$pick' doesn't look like a model name."; Done }
if ($have -notcontains $pick -and $have -notcontains "$pick`:latest") {
    if (Ask "Download $pick now? (a few GB)" $true) {
        & $ollama pull $pick
        if ($LASTEXITCODE -ne 0) { Bad "Download failed (exit $LASTEXITCODE). Check the name at ollama.com/library."; Done }
        Ok "$pick downloaded"
    } else { Warn "$pick isn't downloaded; Hermes will fail until it is." }
} else { Ok "$pick is installed" }

Write-Host '  Loading it once to check the context window (first load can take a minute)...'
try {
    $body = @{ model = $pick; prompt = 'Reply with OK.'; stream = $false; keep_alive = '5m' } | ConvertTo-Json -Compress
    $null = Invoke-RestMethod -Method Post -Uri "$Base/api/generate" -Body $body -ContentType 'application/json' -TimeoutSec 600 -UseBasicParsing -ErrorAction Stop
    $ps = Invoke-RestMethod -Uri "$Base/api/ps" -TimeoutSec 5 -UseBasicParsing
    $row = @($ps.models | Where-Object { $_.name -eq $pick -or $_.model -eq $pick }) | Select-Object -First 1
    if ($row -and $row.context_length) {
        if ([int]$row.context_length -ge 64000) { Ok "Loaded with a $($row.context_length)-token context window" }
        else { Bad "Loaded with only $($row.context_length) tokens. Quit Ollama from the system tray, open it again, then rerun this." }
    } else { Ok 'Model answered (this Ollama version does not report the context size)' }
} catch { Bad "The model didn't answer: $($_.Exception.Message)" }

# ---------------------------------------------------------------- 4. Hermes
Step '4. Point Hermes at Ollama on this PC'
if (-not $script:Hermes) { Warn 'Hermes not found, so this step was skipped.' }
else {
    Write-Host '  Current settings:'
    foreach ($k in @('model.provider', 'model.default', 'model.base_url', 'model.context_length')) {
        $cur = Invoke-Hermes @('config', 'get', $k)
        Write-Host ("    {0,-22} {1}" -f $k, (($cur -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 1))
    }
    Write-Host ''
    Write-Host "  New settings: provider custom, base_url http://127.0.0.1:11434/v1, model $pick, context_length $Ctx"
    if (Ask 'Apply them to Hermes?' $true) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        foreach ($cfg in @((Join-Path $env:LOCALAPPDATA 'hermes\config.yaml'), (Join-Path $env:USERPROFILE '.hermes\config.yaml'))) {
            if (Test-Path -LiteralPath $cfg) { Copy-Item -LiteralPath $cfg -Destination "$cfg.bak-$stamp"; Ok "Backed up $cfg" }
        }
        $okAll = $true
        foreach ($pair in @(@('model.provider', 'custom'), @('model.base_url', 'http://127.0.0.1:11434/v1'),
                            @('model.default', $pick), @('model.context_length', [string]$Ctx))) {
            $o = Invoke-Hermes @('config', 'set', $pair[0], $pair[1])
            if ($script:HermesExit -ne 0) { $okAll = $false; Bad "hermes config set $($pair[0]) failed: $o" }
        }
        if ($okAll) { Ok 'Hermes now uses Ollama on this PC' }
    } else { Warn 'Skipped. Hermes settings were not changed.' }
}

# ---------------------------------------------------------------- 5. test
Step '5. Test'
if ($script:Hermes -and (Ask 'Ask Hermes a test question? (can take a few minutes on CPU)' $true)) {
    $job = Start-Job -ArgumentList $script:Hermes -ScriptBlock {
        param($exe)
        if ($exe -match '\.ps1$') { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $exe chat -q 'Reply with only the word OK.' 2>&1 | Out-String }
        else { & $exe chat -q 'Reply with only the word OK.' 2>&1 | Out-String }
    }
    if (Wait-Job -Job $job -Timeout 420) {
        $out = (Receive-Job -Job $job | Out-String).Trim()
        $tail = (($out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 8) -join "`n"
        Write-Host $tail
        if ($out -match '(?i)\bOK\b' -and $out -notmatch '(?i)error|traceback|context') { Ok 'Hermes answered through Ollama' }
        else { Warn 'Hermes ran but the answer above needs a look. "hermes doctor" lists what is missing.' }
    } else {
        Stop-Job -Job $job; Warn 'No answer within 7 minutes. Run "hermes chat" yourself to watch it, or try a smaller model.'
    }
    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
}
if ($script:Hermes -and (Ask 'Run "hermes doctor" for a full check?' $false)) { Write-Host (Invoke-Hermes @('doctor')) }

# remember the choice for Soda Desktop
try {
    New-Item -ItemType Directory -Force -Path $State | Out-Null
    [ordered]@{ model = $pick; contextLength = $haveCtx; ollama = $ollama; hermes = $script:Hermes; configuredAt = (Get-Date).ToString('s') } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $State 'ai-config.json') -Encoding UTF8
} catch {}
Write-Host ''
Write-Host 'Done. Open Soda Desktop > Local AI to see Ollama and Hermes.' -ForegroundColor Green
Done
