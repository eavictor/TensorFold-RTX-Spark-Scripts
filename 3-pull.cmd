@echo off
rem Runs 3-pull.ps1 from the same folder as this file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp03-pull.ps1" %*
echo.
pause
