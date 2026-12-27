@echo off
rem Copyright (C) 2026 LWGAME TEAM
rem SPDX-License-Identifier: GPL-3.0-only
call "%~dp0Build.cmd" -Release %*
exit /b %errorlevel%
