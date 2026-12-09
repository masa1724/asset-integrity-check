@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Run-Comparison.ps1" -Interactive %*
set "check_rc=%ERRORLEVEL%"
pause
exit /b %check_rc%