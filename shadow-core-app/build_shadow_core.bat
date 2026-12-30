@echo off
setlocal
cd /d "%~dp0"

set "PY=py"
where py >nul 2>nul
if errorlevel 1 set "PY=python"

echo [1/3] Installing dependencies...
%PY% -m pip install --upgrade pip >nul 2>nul
%PY% -m pip install -r requirements.txt
if errorlevel 1 goto fail

echo [2/3] Building portable VexelShadowCore.exe (onefile, noconsole)...
%PY% -m PyInstaller --noconfirm --clean --onefile --noconsole ^
  --name VexelShadowCore ^
  --collect-all watchdog ^
  --collect-all fastcdc ^
  --hidden-import cryptography.hazmat.primitives.ciphers.aead ^
  vexel_shadow_core.py
if errorlevel 1 goto fail

echo [3/3] Done.
echo Output: %CD%\dist\VexelShadowCore.exe
echo.
echo First run: press Ctrl+Alt+Shift+R and create the Master Password in the local Recovery Portal.
exit /b 0

:fail
echo Build failed. See the error above.
exit /b 1
