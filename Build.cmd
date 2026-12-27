@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
setlocal DisableDelayedExpansion
set "PSModulePath="
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0scripts\Build.ps1" %*
if errorlevel 1 (
  echo Build failed. See the message above.
  if not defined CI pause
  exit /b 1
)
echo Build complete.
