@echo off
setlocal
rem VexelShadowCore - 1-Click Launcher (tiny bootstrap, no .exe download required)
rem First run: downloads the self-contained PowerShell engine from vexelbox.vercel.app, installs
rem Windows startup + Start Menu shortcuts, then starts the hidden shadow engine.
rem Later runs: instantly opens the Recovery Portal (hotkey: Ctrl+Alt+S).
rem Run "VexelShadow.bat --update" to refresh the engine from the site.
set "VX_DIR=%LOCALAPPDATA%\VexelShadowCore\launcher"
if defined VEXELSHADOW_DATA set "VX_DIR=%VEXELSHADOW_DATA%\launcher"
if not exist "%VX_DIR%" mkdir "%VX_DIR%" >nul 2>nul
set "VX_PS1=%VX_DIR%\VexelShadow.ps1"
if /i "%~1"=="--stop" goto stop_engine
if /i "%~1"=="--update" if exist "%VX_PS1%" del /f /q "%VX_PS1%" >nul 2>nul
if exist "%VX_PS1%" goto have_ps1
set "VX_URL=https://vexelbox.vercel.app/downloads/VexelShadow.ps1?v=1.0.0"
if defined VX_PS1_URL set "VX_URL=%VX_PS1_URL%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -UseBasicParsing -Uri $env:VX_URL -OutFile $env:VX_PS1 -TimeoutSec 120 } catch { exit 1 }"
if not exist "%VX_PS1%" goto fail
:have_ps1
if not exist "%VX_DIR%\engine.ps1" goto install
if not exist "%VX_DIR%\open.ps1" goto install
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%VX_DIR%\open.ps1"
exit /b 0
:install
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%VX_PS1%"
exit /b 0
:stop_engine
if exist "%VX_PS1%" (
  echo stop>"%VX_DIR%\stop.flag"
  ping -n 3 127.0.0.1 >nul
  if exist "%VX_DIR%\stop.flag" del /f /q "%VX_DIR%\stop.flag" >nul 2>nul
  echo VexelShadowCore background engine stopped.
) else (
  echo VexelShadowCore is not installed yet.
)
exit /b 0
:fail
echo.
echo   VexelShadowCore could not download its launcher engine.
echo   Check your internet connection and run VexelShadow.bat again.
echo.
pause
exit /b 1
