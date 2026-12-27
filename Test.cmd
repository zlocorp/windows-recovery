@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
setlocal DisableDelayedExpansion
set "PSModulePath="
set "suite="
set "group="
set "nopause="
:options
if "%~1"=="" goto run
if /i "%~1"=="-Group" (
  if defined group goto usage
  if "%~2"=="" goto usage
  set "group=%~2"
  shift
  shift
  goto options
)
if /i "%~1"=="-NoPause" (
  set "nopause=1"
) else (
  if defined suite goto usage
  if /i "%~1"=="-Logic" set "suite=-Logic"
  if /i "%~1"=="-Integration" set "suite=-Integration"
  if /i "%~1"=="-Gui" set "suite=-Gui"
  if /i "%~1"=="-TestExe" set "suite=-TestExe"
  if not defined suite goto usage
)
shift
goto options

:usage
echo Usage: Test.cmd [-Logic ^| -Integration ^| -Gui] [-Group name] [-NoPause]
echo        Test.cmd -TestExe [-NoPause]
exit /b 2

:run
if "%group:~0,1%"=="-" goto usage
if defined group if /i "%suite%"=="-TestExe" goto usage
if defined group set group=-Group "%group%"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0tests\Test-Recovery.ps1" %suite% %group%
set "result=%errorlevel%"
if not "%result%"=="0" echo Tests failed. See the message above.
if not defined nopause pause
exit /b %result%
