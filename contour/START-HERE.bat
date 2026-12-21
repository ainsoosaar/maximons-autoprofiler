@echo off
rem LLM+ Hybrid Contour - double-click installer for Windows.
rem Checks Python, creates contour\.venv, installs litellm[proxy],
rem creates contour\.env, offers API keys and the local Ollama model,
rem then starts the proxy at http://127.0.0.1:4000
rem Extra options are passed through, e.g.: START-HERE.bat -Mode night
setlocal
cd /d "%~dp0"
title LLM+ Hybrid Contour
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
set EXITCODE=%ERRORLEVEL%
echo.
if not "%EXITCODE%"=="0" (
  echo Installer finished with an error. See the messages above.
  pause
)
exit /b %EXITCODE%
