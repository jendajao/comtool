@echo off
rem comtool hub launcher for SSH mode (double-click on the local Windows PC).
rem No personal settings here: comhub.py reads comhub.ini in this directory
rem ([ssh] user/host/repo, [hub] tftp_root).
rem The hub runs in its own window ("comtool hub") under cmd /k: Ctrl+C stops only python
rem (no "Terminate batch job (Y/N)?" prompt) and the window stays open to show the last messages.
rem Keep that window open while using comtool.
cd /d "%~dp0"
set "PY=python"
python --version >nul 2>nul
if errorlevel 1 set "PY=py -3"
start "comtool hub" /d "%~dp0" cmd /k %PY% comhub.py %*
