@echo off
setlocal
where node.exe >nul 2>nul
if errorlevel 1 (
  echo Node.js 22 or newer is required for the local sync test.
  pause
  exit /b 1
)
node "%~dp0cloud\sync\tools\launch-ui.mjs" %*
if errorlevel 1 pause
