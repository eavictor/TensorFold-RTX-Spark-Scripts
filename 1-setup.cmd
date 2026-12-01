@echo off
rem Runs 1-setup.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp01-setup.ps1" %*
echo.
pause
