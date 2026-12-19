@echo off
rem Installs Soda Desktop for Windows (no admin rights needed). Safe to run again to update.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
echo.
pause
