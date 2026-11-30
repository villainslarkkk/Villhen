@echo off
setlocal
cd /d "%~dp0"
where python >nul 2>&1
if not errorlevel 1 (
    python forward.py %*
) else (
    python3 forward.py %*
)
pause
