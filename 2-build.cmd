@echo off
rem Runs 2-build.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp02-build.ps1" %*
echo.
pause
