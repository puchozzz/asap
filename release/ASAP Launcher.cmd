@echo off
rem ASAP Launcher. It hides this window once it is running; if it stays open, it shows why the launcher could not start.
start "ASAP launcher" powershell -NoProfile -NoExit -ExecutionPolicy Bypass -File "%~dp0asap.ps1"
