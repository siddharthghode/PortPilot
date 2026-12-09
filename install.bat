@echo off
REM PortPilot Windows Installer wrapper for Command Prompt (cmd.exe)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
exit /b %ERRORLEVEL%
