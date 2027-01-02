@echo off
setlocal
rem VexelShadowCore - 1-Click Launcher (tiny bootstrap, no .exe download required)
rem First run: downloads the self-contained PowerShell engine from vexelbox.vercel.app, installs
rem Windows startup + Start Menu shortcuts + vexelshadow:// protocol, then starts the hidden engine
rem and opens the Recovery Portal automatically.
rem Later runs: instantly opens the Recovery Portal (hotkey: Ctrl+Alt+S).
rem "VexelShadow.bat --update" refreshes the engine from the site; "--stop" stops the background engine.
set "VX_VER=2027-01-01.12"
set "VX_DIR=%LOCALAPPDATA%\VexelShadowCore\launcher"
if defined VEXELSHADOW_DATA set "VX_DIR=%VEXELSHADOW_DATA%\launcher"
if not exist "%VX_DIR%" mkdir "%VX_DIR%" >nul 2>nul
set "VX_PS1=%VX_DIR%\VexelShadow.ps1"
set "VX_VERFILE=%VX_DIR%\ps1.version"
set "VX_PSNEW=%VX_DIR%\VexelShadow.ps1.new"
if /i "%~1"=="--stop" goto stop_engine
if /i "%~1"=="--update" if exist "%VX_VERFILE%" del /f /q "%VX_VERFILE%" >nul 2>nul
if /i "%~1"=="--update" if exist "%VX_PS1%" del /f /q "%VX_PS1%" >nul 2>nul
set "VX_FRESH="
set "VX_CUR="
if exist "%VX_VERFILE%" set /p VX_CUR=<"%VX_VERFILE%"
if exist "%VX_PS1%" if "%VX_CUR%"=="%VX_VER%" goto have_ps1
rem New install or outdated engine: try to download the latest payload (falls back to the local copy when offline).
rem Refuses stale cached payloads that do not carry our exact VxPayloadVer stamp (no false ps1.version stamp).
set "VX_PSMARK=VxPayloadVer = '2027-01-01.12'"
set "VX_URL=https://vexelbox.vercel.app/downloads/VexelShadow.ps1?v=2027-01-01.12"
if defined VX_PS1_URL set "VX_URL=%VX_PS1_URL%"
if exist "%VX_PSNEW%" del /f /q "%VX_PSNEW%" >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -UseBasicParsing -Headers @{'Cache-Control'='no-cache'} -Uri $env:VX_URL -OutFile $env:VX_PSNEW -TimeoutSec 120 } catch { exit 1 }"
call :check_psnew
if not errorlevel 1 goto ps_ok
if not defined VX_PS1_URL (
  if exist "%VX_PSNEW%" del /f /q "%VX_PSNEW%" >nul 2>nul
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; $u = 'https://vexelbox.vercel.app/downloads/VexelShadow.ps1?v=%VX_VER%&r=' + [DateTime]::UtcNow.Ticks; Invoke-WebRequest -UseBasicParsing -Headers @{'Cache-Control'='no-cache';'Pragma'='no-cache'} -Uri $u -OutFile $env:VX_PSNEW -TimeoutSec 120 } catch { exit 1 }"
  call :check_psnew
  if not errorlevel 1 goto ps_ok
)
goto use_old
:ps_ok
copy /y "%VX_PSNEW%" "%VX_PS1%" >nul 2>nul
del /f /q "%VX_PSNEW%" >nul 2>nul
echo %VX_VER%>"%VX_VERFILE%"
set "VX_FRESH=1"
goto have_ps1
:use_old
if exist "%VX_PSNEW%" del /f /q "%VX_PSNEW%" >nul 2>nul
if not exist "%VX_PS1%" goto fail
:have_ps1
if "%VX_FRESH%"=="1" goto install
if not exist "%VX_DIR%\engine.ps1" goto install
if not exist "%VX_DIR%\open.ps1" goto install
if not exist "%VX_DIR%\watchdog.ps1" goto install
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%VX_DIR%\open.ps1"
exit /b 0
:install
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%VX_PS1%"
exit /b 0
:stop_engine
if exist "%VX_PS1%" (
  echo stop>"%VX_DIR%\stopped.flag"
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

:check_psnew
if not exist "%VX_PSNEW%" exit /b 1
for %%A in ("%VX_PSNEW%") do if %%~zA LSS 50000 exit /b 1
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { if ([IO.File]::ReadAllText($env:VX_PSNEW).Contains($env:VX_PSMARK)) { exit 0 } else { exit 2 } } catch { exit 1 }"
if errorlevel 1 exit /b 1
exit /b 0
