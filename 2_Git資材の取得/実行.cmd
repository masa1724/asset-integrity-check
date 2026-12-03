@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Sync-GitSources.ps1" %*
set "check_rc=%ERRORLEVEL%"
pause
exit /b %check_rc%