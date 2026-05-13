@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0daily.ps1" %*
