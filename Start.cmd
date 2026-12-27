@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
setlocal DisableDelayedExpansion
if not exist "%~dp0src\WindowsRecovery.ps1" (
  echo WindowsRecovery.ps1 is missing. Extract the entire source ZIP before running Start.cmd.
  pause
  exit /b 1
)
if not exist "%~dp0src\SystemInfo.psm1" (
  echo SystemInfo.psm1 is missing. Extract the entire source ZIP before running Start.cmd.
  pause
  exit /b 1
)
if not exist "%~dp0VERSION" (
  echo VERSION is missing. Extract the entire source ZIP before running Start.cmd.
  pause
  exit /b 1
)
set "ps=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "ps=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%ps%" (
  echo Windows PowerShell was not found. Windows Recovery cannot start.
  pause
  exit /b 1
)
set "PSModulePath="
"%ps%" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0src\WindowsRecovery.ps1" -Launcher
if errorlevel 1 (
  echo Windows PowerShell -NoProfile could not start Windows Recovery. Check access and script policy.
  pause
  exit /b 1
)
