# Soda Desktop for Windows - launcher.
# Starts the local service if it isn't running, then opens the Soda Desktop window
# (Edge or Chrome in app mode, with its own profile). -AtLogin opens it full screen.
param([switch]$AtLogin)

$Port  = 8787
$RT    = Split-Path -Parent $MyInvocation.MyCommand.Path
$State = Join-Path $env:LOCALAPPDATA 'SodaDesktop'
$Url   = "http://localhost:$Port/"
$UseOwnProfile = $true     # set to $false if your browser policy blocks extra profiles

function Test-Alive {
    try { return ((Invoke-WebRequest -Uri ($Url + 'ping') -UseBasicParsing -TimeoutSec 2).Content -eq 'soda-desktop-win') }
    catch { return $false }
}
function Show-Error([string]$msg) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show($msg, 'Soda Desktop', 'OK', 'Error')
}

if (-not (Test-Alive)) {
    $server = Join-Path $RT 'server.ps1'
    if (-not (Test-Path -LiteralPath $server)) { Show-Error "Soda Desktop isn't installed correctly ($server is missing). Run Install Soda Desktop.cmd again."; exit 1 }
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $server + '"'), '-Port', $Port)
    $ok = $false
    for ($i = 0; $i -lt 60; $i++) { Start-Sleep -Milliseconds 500; if (Test-Alive) { $ok = $true; break } }
    if (-not $ok) {
        $log = Join-Path $State 'logs\server.log'
        $tail = ''
        if (Test-Path -LiteralPath $log) { $tail = (Get-Content -LiteralPath $log -Tail 3) -join "`n" }
        Show-Error ("The Soda Desktop service didn't start on port $Port.`n`n$tail`n`nLog: $log")
        exit 1
    }
}

$candidates = @()
if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') }
$candidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe')
$candidates += (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe')
$candidates += (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')
$browser = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

if ($browser) {
    $argList = @("--app=$Url", '--no-first-run', '--no-default-browser-check', '--disable-features=Translate')
    if ($UseOwnProfile) { $argList += ('--user-data-dir="' + (Join-Path $State 'window-profile') + '"') }
    if ($AtLogin) { $argList += '--start-fullscreen' } else { $argList += '--start-maximized' }
    Start-Process -FilePath $browser -ArgumentList $argList
} else {
    Start-Process $Url
}
