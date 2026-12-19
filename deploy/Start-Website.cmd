@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "%~dp0Start-Local.ps1"
if errorlevel 1 (
    echo Run Publish-Web.ps1 first. Check the release directory and port 9005.
    pause
    exit /b 1
)
echo Website started at http://127.0.0.1:9005/
