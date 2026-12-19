@echo off
rem Configures Ollama and Hermes Agent to work together on this PC. Asks before each change.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0configure-ai.ps1"
