# Removes Soda Desktop for Windows: stops the service, deletes the shortcuts and
# %LOCALAPPDATA%\SodaDesktop. This project folder and Ollama (if installed) are kept.
$State = Join-Path $env:LOCALAPPDATA 'SodaDesktop'
$pidFile = Join-Path $State 'server.pid'
if (Test-Path -LiteralPath $pidFile) {
    $old = 0
    [int]::TryParse(((Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1) -as [string]), [ref]$old) | Out-Null
    $pr = $null
    if ($old -gt 0) { $pr = Get-Process -Id $old -ErrorAction SilentlyContinue }
    if ($pr -and $pr.ProcessName -match '^powershell') { Stop-Process -Id $old -Force; Write-Host '  stopped the service' }
}
foreach ($p in @((Join-Path ([Environment]::GetFolderPath('Desktop')) 'Soda Desktop.lnk'),
                 (Join-Path ([Environment]::GetFolderPath('Programs')) 'Soda Desktop.lnk'),
                 (Join-Path ([Environment]::GetFolderPath('Startup')) 'Soda Desktop.lnk'))) {
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force; Write-Host "  removed $p" }
}
Start-Sleep -Seconds 1
if (Test-Path -LiteralPath $State) { Remove-Item -LiteralPath $State -Recurse -Force -ErrorAction SilentlyContinue; Write-Host "  removed $State" }
Write-Host ''
Write-Host 'Soda Desktop removed. Ollama and its models were not touched.' -ForegroundColor Green
