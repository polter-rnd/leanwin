@echo off
rem Starts the LeanWin GUI (it asks for admin rights itself).
rem "start" closes this window at once; the GUI runs in a hidden PowerShell.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0LeanWinGui.ps1"
