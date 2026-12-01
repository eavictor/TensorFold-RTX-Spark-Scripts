@echo off
rem Runs 6-remove-all.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp06-remove-all.ps1" %*
echo.
pause
