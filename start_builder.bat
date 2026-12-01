@echo off
rem Starts the local ElecSarthi web builder and opens it in your browser.
rem Only this computer can reach it (127.0.0.1). Close this window to stop it.
rem New PC? Run setup_builder.bat first (it installs and checks everything).
cd /d "%~dp0"
title ElecSarthi web builder

rem Python: the "py" launcher first, then "python". No PATH setup needed beyond that.
set ES_PY=
py -3 -c "import sys" >nul 2>nul && set ES_PY=py -3
if not defined ES_PY (
  python -c "import sys; assert sys.version_info[0]==3" >nul 2>nul && set ES_PY=python
)
if not defined ES_PY (
  echo.
  echo Python 3 was not found on this PC.
  echo Run  setup_builder.bat  once - it installs everything the builder needs.
  echo.
  pause
  exit /b 1
)

%ES_PY% -c "import flask, PIL, sqlcipher3" 2>nul
if errorlevel 1 (
  echo.
  echo Some Python packages are missing.
  echo Run  setup_builder.bat  once - it installs them - then start the builder again.
  echo.
  pause
  exit /b 1
)

rem Quick look at the other tools. The page shows a "System check" with the result;
rem this only prints a hint here.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\find_tools.ps1" -Quick >nul 2>nul
if errorlevel 1 (
  echo.
  echo NOTE: something is missing on this PC ^(Flutter, Android SDK, Java or the signing key^).
  echo The builder page will show a "System check" with the details.
  echo To fix it, close this window and run  setup_builder.bat .
  echo.
)

%ES_PY% tools\web_builder\server.py
echo.
echo The builder has stopped.
pause
