@echo off
setlocal
powershell.exe -NoProfile -File "%~dp0install.ps1"
if errorlevel 1 (
  echo Installation failed. You can also run KoK.exe from the extracted folder.
  pause
  exit /b 1
)
endlocal
