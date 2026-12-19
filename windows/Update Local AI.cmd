@echo off
rem Installs or updates Ollama and updates its models. Asks before every change.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0update-ai.ps1"
