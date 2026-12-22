# ==============================================================================
# Standard Tailscale Installer — Windows 10 / 11 (PowerShell)
# Usage:
#   Interactive login : .\install-tailscale-windows.ps1
#   Zero-touch key    : $env:TS_AUTHKEY="tskey-auth-..."; .\install-tailscale-windows.ps1
#   Custom hostname   : $env:TS_HOSTNAME="win-workstation"; .\install-tailscale-windows.ps1
# ==============================================================================
$ErrorActionPreference = "Stop"

Write-Host "`n[Tailscale-Windows] Checking Tailscale installation..." -ForegroundColor Cyan

$tsExe = "$env:ProgramFiles\Tailscale\tailscale.exe"
if (-not (Test-Path $tsExe)) {
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Host "[Tailscale-Windows] Installing Tailscale via winget..." -ForegroundColor Cyan
        winget install --id Tailscale.Tailscale -e --accept-source-agreements --accept-package-agreements --silent
    } else {
        Write-Host "[Tailscale-Windows] winget not found; downloading official MSI installer..." -ForegroundColor Cyan
        $msiPath = Join-Path $env:TEMP "tailscale-setup-latest.msi"
        Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest.msi" -OutFile $msiPath
        Start-Process msiexec.exe -ArgumentList "/i `"$msiPath`" /qn /norestart" -Wait
        Remove-Item $msiPath -Force -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "[Tailscale-Windows] Tailscale is already installed." -ForegroundColor Green
}

if (-not (Test-Path $tsExe)) {
    Write-Warning "Tailscale executable not found at $tsExe yet. Please finish any UAC prompt and re-run."
    exit 1
}

$upArgs = @("up", "--accept-dns=true")
if ($env:TS_AUTHKEY)  { $upArgs += "--authkey=$($env:TS_AUTHKEY)" }
if ($env:TS_HOSTNAME) { $upArgs += "--hostname=$($env:TS_HOSTNAME)" }

Write-Host "[Tailscale-Windows] Connecting to Tailscale tailnet..." -ForegroundColor Cyan
& $tsExe @upArgs

Write-Host "`n[Tailscale-Windows] Current status:" -ForegroundColor Green
& $tsExe status
Write-Host "`nAdmin Console: https://console.tailscale.com/admin/machines"
