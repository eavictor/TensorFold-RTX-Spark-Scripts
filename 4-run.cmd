@echo off
rem Runs 4-run.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp04-run.ps1" %*
echo.
pause
