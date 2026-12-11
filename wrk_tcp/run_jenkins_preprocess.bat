@echo off
setlocal EnableDelayedExpansion
rem ============================================================
rem Jenkins job "duo zhang hu yu chu li" preprocess entry.
rem Mirrors run_wrk.bat: cd wrk_tcp, LUA_PATH/LUA_CPATH, timestamp log, wrk.exe.
rem Injects WRK_JOB_* env vars so config.lua applies every Jenkins parameter.
rem Env: PROFILE CONNS CONNECTIONS THREADS HOST PORT CHEAT_HOST ACCOUNT_FILE TEMPLATE
rem       SOCK_ERR_THRESHOLD
rem Exit: 0 = log gate PASS, 1 = FAIL.
rem NOTE: wrk.exe always exits 0; verdict is decided by wrk_log_gate.py.
rem ============================================================

set "BASE=E:/LuaYaCe"
set "WRKDIR=%BASE%\wrk_tcp"
set "JENKINSDIR=%BASE%\jenkins"
set "PY=C:/Python311/python.exe"
set "RESULTSDIR=%JENKINSDIR%\results"

if not exist "%RESULTSDIR%" mkdir "%RESULTSDIR%"
if not exist "%WRKDIR%\logs" mkdir "%WRKDIR%\logs"

rem ---- defaults (Jenkins always passes these) ----
if not defined PROFILE set "PROFILE=multi"
if not defined CONNS set "CONNS=5"
if not defined CONNECTIONS set "CONNECTIONS=5"
if not defined THREADS set "THREADS=1"
if not defined HOST set "HOST=10.0.0.142"
if not defined PORT set "PORT=8005"
if not defined CHEAT_HOST set "CHEAT_HOST=10.0.0.142:9005"
if not defined ACCOUNT_FILE set "ACCOUNT_FILE=robot/ycf_b.txt"
if not defined TEMPLATE set "TEMPLATE=game_bw/protocol/protocol_model-lhs.xlsx"
if not defined SOCK_ERR_THRESHOLD set "SOCK_ERR_THRESHOLD=-1"

echo [JOB] PROFILE=%PROFILE% CONNS(total_accounts)=%CONNS% CONNECTIONS=%CONNECTIONS% THREADS=%THREADS%
echo [JOB] HOST=%HOST% PORT=%PORT% CHEAT=%CHEAT_HOST%
echo [JOB] ACCOUNT=%ACCOUNT_FILE% TEMPLATE=%TEMPLATE%

rem ---- Lua runtime paths (same as run_wrk.bat) ----
set "LUA_PATH=%BASE%\luarocks\share\lua\5.3\?.lua;%BASE%\luarocks\share\lua\5.3\?\init.lua;;"
set "LUA_CPATH=%BASE%\luarocks\lib\lua\5.3\?.dll;;"

rem ---- inject into config.lua via WRK_JOB_* ----
set "WRK_JOB_HOST=%HOST%"
set "WRK_JOB_PORT=%PORT%"
set "WRK_JOB_CHEAT_HOST=%CHEAT_HOST%"
set "WRK_JOB_TEMPLATE=%TEMPLATE%"
set "WRK_JOB_ACCOUNT_FILE=%ACCOUNT_FILE%"
rem CONNS maps to total_accounts (account rotation quota); CONNECTIONS maps to config.connections.
set "WRK_JOB_TOTAL_ACCOUNTS=%CONNS%"
set "WRK_JOB_CONNECTIONS=%CONNECTIONS%"
set "WRK_JOB_THREADS=%THREADS%"

rem ---- single forces 1 connection and 1 account ----
if /i "%PROFILE%"=="single" (
  set "WRK_JOB_CONNECTIONS=1"
  set "WRK_JOB_TOTAL_ACCOUNTS=1"
)

cd /d "%WRKDIR%"

rem ---- marker: only logs newer than this are judged ----
"%PY%" -c "import time,sys;f=open(sys.argv[1],'w');f.write(str(time.time()));f.close()" "%RESULTSDIR%\marker.txt"

rem ---- timestamp + log name (test_ prefix: gate/archive only look at test_*.log) ----
set ts=
for /f %%I in ('wmic os get localdatetime 2^>nul ^| find "."') do set ts=%%I
if not defined ts for /f %%I in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMddHHmmss"') do set ts=%%I
set logfile=logs\test_preprocess_%ts:~0,8%_%ts:~8,6%.log
echo [JOB] log: %WRKDIR%\%logfile%

rem ---- real run: xlsx main path (no WRK_MAIN_ENTRY) ----
.\wrk.exe > "%logfile%" 2>&1

rem ---- log gate: xlsx mode + parameter verification ----
"%PY%" "%JENKINSDIR%\wrk_log_gate.py" "%WRKDIR%\%logfile%" --mode xlsx ^
  --junit "%RESULTSDIR%\junit.xml" ^
  --since-file "%RESULTSDIR%\marker.txt" ^
  --socket-error-threshold %SOCK_ERR_THRESHOLD% ^
  --expect-param host=%HOST% ^
  --expect-param port=%PORT% ^
  --expect-param cheat=%CHEAT_HOST% ^
  --expect-param template=%TEMPLATE% ^
  --expect-param account=%ACCOUNT_FILE% ^
  --expect-param total=%WRK_JOB_TOTAL_ACCOUNTS% ^
  --expect-param conns=%WRK_JOB_CONNECTIONS% ^
  --expect-param threads=%THREADS%
set "GATE_RC=%errorlevel%"

echo [JOB] gate rc=%GATE_RC%
if "%GATE_RC%"=="0" (
  echo [JOB] BUILD RESULT: PASS
  exit /b 0
) else (
  echo [JOB] BUILD RESULT: FAIL
  exit /b 1
)
