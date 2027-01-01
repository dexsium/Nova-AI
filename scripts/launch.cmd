@echo off
cd /d "%~dp0"
where python >nul 2>nul
if errorlevel 1 (
  echo Python 3.12 x64 is required. Install from python.org and enable PATH.
  pause
  exit /b 1
)
python -m host.gui %*
