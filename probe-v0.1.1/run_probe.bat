@echo off
setlocal
title LLM+ AutoProfiler probe 0.1.1
cd /d "%~dp0"
echo LLM+ AutoProfiler probe 0.1.1
echo.
echo This checks your hardware only. It installs nothing and sends nothing.
echo.
if not exist "probe.ps1" (
  echo ERROR: probe.ps1 was not found next to this file.
  echo Unzip the whole archive first, then run run_probe.bat from the unzipped folder.
  echo.
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0probe.ps1"
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (
  echo Done. Results are in the output folder next to this file:
  echo   output\hardware_profile.json
  echo   output\hardware_report.md
  echo.
  echo Opening the output folder now.
  start "" "%~dp0output"
) else (
  echo The probe stopped with error code %RC%.
  echo Please copy the red error text above and send it to Oleg or Muse.
)
echo.
pause
endlocal
