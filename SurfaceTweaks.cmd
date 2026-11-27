@echo off
rem Starts the SurfaceTweaks GUI (asks for administrator rights itself).
rem "start" lets this window close at once; the GUI runs in a hidden PowerShell host.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0SurfaceTweaksGui.ps1"
