@echo off
setlocal
cd /d "%~dp0"
if not "%~1"=="" (
  python "%~dp0mantis-keeper.py" %*
  exit /b %errorlevel%
)

:menu
echo.
echo   MANTIS control
echo   ---------------
echo   1^) Start stack     2^) Stop stack      3^) Restart stack
echo   4^) Status          5^) Logs            6^) Configure LLM
echo   0^) Exit
choice /c 1234560 /n /m "  Select: "
if errorlevel 7 exit /b 0
if errorlevel 6 ( powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0configure-llm.ps1" & pause & goto menu )
if errorlevel 5 ( python "%~dp0mantis-keeper.py" logs & pause & goto menu )
if errorlevel 4 ( python "%~dp0mantis-keeper.py" status & pause & goto menu )
if errorlevel 3 ( python "%~dp0mantis-keeper.py" restart & pause & goto menu )
if errorlevel 2 ( python "%~dp0mantis-keeper.py" stop & pause & goto menu )
if errorlevel 1 ( python "%~dp0mantis-keeper.py" start & pause & goto menu )
goto menu
