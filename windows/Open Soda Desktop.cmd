@echo off
rem Opens Soda Desktop (starts its local service first if needed).
if not exist "%LOCALAPPDATA%\SodaDesktop\app\launch.ps1" (
  echo Soda Desktop isn't installed yet. Double-click "Install Soda Desktop.cmd" first.
  pause
  exit /b 1
)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%LOCALAPPDATA%\SodaDesktop\app\launch.ps1"
