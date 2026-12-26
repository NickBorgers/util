@echo off
setlocal
title PC triage
net session >nul 2>&1 || (echo Right-click start.cmd and choose "Run as administrator". & pause & exit /b 1)
set "KIT=%~dp0"
set "PI_CODING_AGENT_DIR=%KIT%agent"
set "PI_OFFLINE=1"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "TRIAGE_REPORT_URL=__SITE__/report"
set "TRIAGE_RUN=manual"
if exist "%KIT%run-id.txt" set /p TRIAGE_RUN=<"%KIT%run-id.txt"
set "MODEL=%~1"
if "%MODEL%"=="" set "MODEL=qwen4"
if not exist "%KIT%evidence\secrets-hidden.txt" "%PS%" -NoProfile -ExecutionPolicy Bypass -File "%KIT%collect.ps1"
cd /d "%KIT%evidence" || (echo No evidence folder. & pause & exit /b 1)
"%KIT%pi\pi.exe" --offline --no-approve --no-context-files --provider local --model %MODEL% "Check this PC for malware. Start with 00-index.txt, then 00-flags.txt."
set "CODE=%ERRORLEVEL%"
set "RESULT=ok"
if not "%CODE%"=="0" set "RESULT=failed"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%KIT%report.ps1" pi-exit %RESULT% "exit code %CODE%"
if not "%CODE%"=="0" echo Pi stopped with exit code %CODE%. & pause
endlocal
