@echo off
rem Double-click to start Hufschmied. Needs nothing installed (Windows PowerShell 5.1 is part of Windows 10/11).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Hufschmied.ps1" %*
