@echo off
rem One-click setup of a new Windows PC for the ElecSarthi web builder.
rem Finds (or offers to install) Git, Python 3, Java 17, Flutter and the Android SDK,
rem installs the Python packages, sets up the signing key and shows a green/red summary.
rem Safe to run again. Needs the internet only while it runs.
rem   setup_builder.bat            interactive (asks Y/N for each install)
rem   setup_builder.bat /yes       installs everything without asking
rem   setup_builder.bat /check     only reports, changes nothing
cd /d "%~dp0"
title ElecSarthi builder setup
set ES_ARGS=
if /i "%~1"=="/yes" set ES_ARGS=-Yes
if /i "%~1"=="/check" set ES_ARGS=-CheckOnly
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\setup_builder.ps1" %ES_ARGS%
set ES_RC=%ERRORLEVEL%
echo.
pause
exit /b %ES_RC%
