@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
setlocal DisableDelayedExpansion
set "LWSystemInfoFolder=%~dp0"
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
"%ps%" -NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -Command "$ErrorActionPreference = 'Stop'; $module = Import-Module -Name $env:LWSystemInfoModule -PassThru; $info = Get-LWSystemInfo -Detailed; $text = $info | Format-LWSystemInfo; $text; if (![Console]::IsInputRedirected -and ![Console]::IsOutputRedirected) { & $module { Show-InventoryMenu $args[0] $args[1] $args[2] } $info $text $env:LWSystemInfoFolder }"
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
