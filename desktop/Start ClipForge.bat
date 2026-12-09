@echo off
rem Double-click to start ClipForge. The first start installs what it needs (a few minutes).
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
if errorlevel 1 (
  echo.
  echo ClipForge stopped with an error. Read the message above.
  pause
)
