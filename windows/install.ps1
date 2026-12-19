# =============================================================================
#  Install Soda Desktop for Windows. Run "Install Soda Desktop.cmd". Safe to run
#  again to update. No admin rights and nothing to download.
#   - runtime   -> %LOCALAPPDATA%\SodaDesktop\app  (outside OneDrive, so sync can't interfere)
#   - shortcuts -> Desktop and Start menu ("Soda Desktop")
#   - asks whether to open it full screen every time you sign in
# =============================================================================
$ErrorActionPreference = 'Stop'
$Src   = Split-Path -Parent $MyInvocation.MyCommand.Path
$State = Join-Path $env:LOCALAPPDATA 'SodaDesktop'
$Dest  = Join-Path $State 'app'
$Files = @('server.ps1', 'index.html', 'launch.ps1', 'update-ai.ps1', 'configure-ai.ps1', 'workspace.ps1', 'soda-desktop.ico')

function Fail([string]$m) { Write-Host ''; Write-Host "X $m" -ForegroundColor Red; exit 1 }

Write-Host '== Install Soda Desktop for Windows ==' -ForegroundColor Cyan
Write-Host "From: $Src"
if ($PSVersionTable.PSVersion.Major -lt 5) { Fail "Windows PowerShell 5.1 is required (this is $($PSVersionTable.PSVersion))." }
foreach ($f in $Files) { if (-not (Test-Path -LiteralPath (Join-Path $Src $f))) { Fail "Missing $f in $Src" } }

# OneDrive Files On-Demand: make sure the files are really on this PC
foreach ($f in $Files) {
    $len = (Get-Item -LiteralPath (Join-Path $Src $f)).Length
    if ($len -eq 0) { Fail "$f is empty. Wait for OneDrive to finish syncing, then run this again." }
}

# Execution policy set by Group Policy overrides -ExecutionPolicy Bypass
$pol = Get-ExecutionPolicy -List
$gp = @($pol | Where-Object { ($_.Scope -eq 'MachinePolicy' -or $_.Scope -eq 'UserPolicy') -and ($_.ExecutionPolicy -eq 'AllSigned' -or $_.ExecutionPolicy -eq 'Restricted') })
if ($gp.Count -gt 0) {
    Write-Host "Note: Group Policy sets PowerShell to $($gp[0].ExecutionPolicy). Unsigned scripts may be blocked; if Soda Desktop doesn't open, ask IT for an exception." -ForegroundColor Yellow
}

# 1. stop a running copy
$pidFile = Join-Path $State 'server.pid'
if (Test-Path -LiteralPath $pidFile) {
    $old = 0
    [int]::TryParse(((Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1) -as [string]), [ref]$old) | Out-Null
    $pr = $null
    if ($old -gt 0) { $pr = Get-Process -Id $old -ErrorAction SilentlyContinue }
    if ($pr -and $pr.ProcessName -match '^powershell') {
        Write-Host '  stopping the running Soda Desktop service'
        Stop-Process -Id $old -Force
        Start-Sleep -Seconds 1
    }
    Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
}

# 2. copy the runtime and check it
New-Item -ItemType Directory -Force -Path $Dest | Out-Null
foreach ($f in $Files) { Copy-Item -LiteralPath (Join-Path $Src $f) -Destination (Join-Path $Dest $f) -Force }
Get-ChildItem -LiteralPath $Dest -File | Unblock-File -ErrorAction SilentlyContinue
foreach ($f in @('server.ps1', 'launch.ps1', 'update-ai.ps1', 'configure-ai.ps1', 'workspace.ps1')) {
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Dest $f), [ref]$tokens, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) { Fail ("{0} has a syntax error on line {1}: {2}" -f $f, $errs[0].Extent.StartLineNumber, $errs[0].Message) }
}
Write-Host "  installed to $Dest (syntax check passed)"

# 3. shortcuts
$ws = New-Object -ComObject WScript.Shell
$ps = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
function New-SodaShortcut([string]$path, [string]$extra) {
    $s = $ws.CreateShortcut($path)
    $s.TargetPath = $ps
    $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $Dest 'launch.ps1') + '"' + $extra
    $s.WorkingDirectory = $Dest
    $s.IconLocation = (Join-Path $Dest 'soda-desktop.ico') + ',0'
    $s.Description = 'Soda Desktop: app status and local AI'
    $s.WindowStyle = 7
    $s.Save()
}
$desk = [Environment]::GetFolderPath('Desktop')
New-SodaShortcut (Join-Path $desk 'Soda Desktop.lnk') ''
New-SodaShortcut (Join-Path ([Environment]::GetFolderPath('Programs')) 'Soda Desktop.lnk') ''
Write-Host "  shortcuts: Desktop ($desk) and Start menu"

$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Soda Desktop.lnk'
Write-Host ''
$a = Read-Host 'Open Soda Desktop full screen every time you sign in? [Y/n]'
if (-not $a -or $a -match '^[Yy]') {
    New-SodaShortcut $startup ' -AtLogin'
    Write-Host '  opens full screen at sign-in (press F11 to leave full screen)'
} elseif (Test-Path -LiteralPath $startup) {
    Remove-Item -LiteralPath $startup -Force
    Write-Host '  won''t open at sign-in'
}

# 4. open it now
Start-Process -FilePath $ps -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Dest 'launch.ps1') + '"'))
Write-Host ''
Write-Host 'Done. Soda Desktop is opening. Use the Soda Desktop icon on your Desktop to open it again.' -ForegroundColor Green
Write-Host "Logs: $(Join-Path $State 'logs')"
