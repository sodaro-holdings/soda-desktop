@echo off
rem Removes Soda Desktop for Windows. This folder and Ollama are kept.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall.ps1"
echo.
pause
