@echo off
rem Runs 5-remove-build.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp05-remove-build.ps1" %*
echo.
pause
