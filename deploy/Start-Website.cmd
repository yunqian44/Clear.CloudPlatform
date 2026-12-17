@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "%~dp0Start-Local.ps1"
if errorlevel 1 (
    echo Check the site profile, certificate and port 9005.
    pause
    exit /b 1
)
echo Website started at http://127.0.0.1:9005/
