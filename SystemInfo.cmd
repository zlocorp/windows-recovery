@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
setlocal DisableDelayedExpansion
set "LWSystemInfoModule=%~dp0src\SystemInfo.psm1"
if not exist "%LWSystemInfoModule%" set "LWSystemInfoModule=%~dp0SystemInfo.psm1"
if not exist "%LWSystemInfoModule%" (
  echo SystemInfo.psm1 is missing. Extract SystemInfo.cmd and SystemInfo.psm1 into the same folder.
  pause
  exit /b 1
)
set "ps=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "ps=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
set "PSModulePath="
"%ps%" -NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -Command "$ErrorActionPreference = 'Stop'; Import-Module -Name $env:LWSystemInfoModule; Get-LWSystemInfo -Detailed | Format-LWSystemInfo"
set "result=%errorlevel%"
pause
exit /b %result%
