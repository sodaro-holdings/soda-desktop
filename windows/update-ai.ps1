# =============================================================================
#  Soda Desktop for Windows - install or update local AI (Ollama + its models).
#  Asks before every change and runs as you (no admin rights needed).
#  Managed work laptop: make sure installing Ollama is allowed before you answer yes.
# =============================================================================
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'     # the progress bar makes downloads very slow in PowerShell 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
try { [Net.WebRequest]::DefaultWebProxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials } catch {}
$Base = 'http://127.0.0.1:11434'

function Ask([string]$q, [bool]$def) {
    $hint = '[y/N]'
    if ($def) { $hint = '[Y/n]' }
    $a = Read-Host "$q $hint"
    if (-not $a) { return $def }
    return ($a -match '^[Yy]')
}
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
function Test-Newer([string]$cur, [string]$new) {
    $a = [regex]::Match($cur, '\d+(\.\d+){1,3}').Value
    $b = [regex]::Match($new, '\d+(\.\d+){1,3}').Value
    if (-not $a -or -not $b) { return $false }
    try { return ([version]$b -gt [version]$a) } catch { return $false }
}
function Test-Up { try { Invoke-RestMethod -Uri "$Base/api/version" -TimeoutSec 2 -UseBasicParsing | Out-Null; return $true } catch { return $false } }
function Done { Write-Host ''; Read-Host 'Press Enter to close this window' | Out-Null; exit 0 }

Write-Host '== Soda Desktop: local AI update ==' -ForegroundColor Cyan
Write-Host 'Ollama runs AI models on this PC. Prompts stay on the PC; downloads come from ollama.com.'
Write-Host ''

# ---------------------------------------------------------------- 1. Ollama itself
$exe = Find-Ollama
$current = $null
if ($exe) {
    $out = (& $exe --version 2>&1 | Out-String)
    $m = [regex]::Match($out, '\d+\.\d+\.\d+')
    if ($m.Success) { $current = $m.Value }
}
$latest = $null
try {
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/ollama/ollama/releases/latest' -UserAgent 'SodaDesktop-Windows' -TimeoutSec 15 -UseBasicParsing -ErrorAction Stop
    $latest = ([string]$rel.tag_name) -replace '^v', ''
} catch { Write-Host "Couldn't check the latest Ollama version: $($_.Exception.Message)" -ForegroundColor Yellow }

if ($exe) { Write-Host "Ollama installed: $exe  (version $(if ($current) { $current } else { 'unknown' }))" }
else      { Write-Host 'Ollama installed: no' }
Write-Host "Latest release:   $(if ($latest) { $latest } else { 'unknown' })"
Write-Host ''

$doInstall = $false
if (-not $exe) {
    Write-Host 'Managed work laptop: installing software yourself may be against IT policy.' -ForegroundColor Yellow
    Write-Host 'If Company Portal or Software Center offers Ollama, install it from there instead.' -ForegroundColor Yellow
    $doInstall = Ask 'Install Ollama now (for your account only)?' $false
} elseif ($latest -and $current -and (Test-Newer $current $latest)) {
    $doInstall = Ask "Update Ollama $current -> $latest?" $true
} elseif ($latest -and $current) {
    Write-Host 'Ollama is up to date.' -ForegroundColor Green
}

if ($doInstall) {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        Write-Host 'Using winget...'
        if ($exe) { & winget upgrade --id Ollama.Ollama -e --accept-source-agreements --accept-package-agreements }
        else      { & winget install --id Ollama.Ollama -e --scope user --accept-source-agreements --accept-package-agreements }
    } else {
        $setup = Join-Path $env:TEMP 'OllamaSetup.exe'
        Write-Host 'Downloading OllamaSetup.exe from ollama.com (about 1 GB; this can take a while)...'
        try {
            Invoke-WebRequest -Uri 'https://ollama.com/download/OllamaSetup.exe' -OutFile $setup -UseBasicParsing -ErrorAction Stop
            $sig = Get-AuthenticodeSignature -FilePath $setup
            if ($sig.Status -ne 'Valid') { throw "the installer's digital signature is $($sig.Status), so it was not run" }
            Write-Host "Signed by: $($sig.SignerCertificate.Subject)"
            Write-Host 'Running the installer (follow its window)...'
            Start-Process -FilePath $setup -Wait
        } catch { Write-Host "Install failed: $($_.Exception.Message)" -ForegroundColor Red }
        Remove-Item -LiteralPath $setup -ErrorAction SilentlyContinue
    }
    $exe = Find-Ollama
    if ($exe) { Write-Host "Ollama is installed: $exe" -ForegroundColor Green }
}

if (-not $exe) { Write-Host ''; Write-Host 'Ollama is not installed, so there are no models to update.'; Done }

# ---------------------------------------------------------------- 2. make sure it's running
if (-not (Test-Up)) {
    $app = Join-Path ([IO.Path]::GetDirectoryName($exe)) 'ollama app.exe'
    Write-Host 'Starting Ollama...'
    if (Test-Path -LiteralPath $app) { Start-Process -FilePath $app } else { Start-Process -FilePath $exe -ArgumentList 'serve' -WindowStyle Hidden }
    for ($i = 0; $i -lt 30 -and -not (Test-Up); $i++) { Start-Sleep -Seconds 1 }
    if (-not (Test-Up)) { Write-Host "Ollama didn't start. Open it from the Start menu, then run this again." -ForegroundColor Red; Done }
}

# ---------------------------------------------------------------- 3. models
$models = @()
try {
    $tags = Invoke-RestMethod -Uri "$Base/api/tags" -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
    $models = @($tags.models | Where-Object { $_ } | ForEach-Object { [string]$_.name })
} catch {}

if ($models.Count -gt 0) {
    Write-Host ''
    Write-Host "Installed models: $($models -join ', ')"
    if (Ask "Update all $($models.Count) model(s)? Only changed parts are downloaded." $true) {
        foreach ($mm in $models) { Write-Host ''; Write-Host "== ollama pull $mm" -ForegroundColor Cyan; & $exe pull $mm }
        Write-Host ''; Write-Host 'Models are up to date.' -ForegroundColor Green
    }
} else {
    # Same sizing as Soda Desktop's Mac device profiles (x86_64-8gb / x86_64-16gb)
    $gb = 0
    try { $gb = [math]::Round((Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory / 1GB) } catch {}
    $rec = 'qwen2.5-coder:1.5b'
    if ($gb -ge 12) { $rec = 'qwen3.5:4b' }
    Write-Host ''
    Write-Host "No models yet. Recommended for this PC ($gb GB RAM, CPU only): $rec"
    if (Ask "Download $rec now?" $false) { & $exe pull $rec }
}
Done
