@echo off
setlocal EnableDelayedExpansion
rem ============================================================
rem P0 stress-test entry (called by Jenkins Freestyle Job)
rem Env params: PROFILE(single/multi) CONNS THREADS ACCOUNT_FILE
rem   ATTACK_TIMES EXPECT RUN_PRECHECK SOCK_ERR_THRESHOLD
rem Exit code: 0 = gate PASS, 1 = precheck or gate FAIL
rem Note: wrk.exe always returns 0, verdict comes from log.
rem ============================================================

set "BASE=E:/LuaYaCe"
set "WRKDIR=%BASE%\wrk_tcp"
set "JENKINSDIR=%BASE%\jenkins"
set "PY=C:/Python311/python.exe"
set "LUA=%BASE%\luarocks\bin\lua.exe"
set "RESULTSDIR=%JENKINSDIR%\results"

if not exist "%RESULTSDIR%" mkdir "%RESULTSDIR%"

rem ---- defaults ----
if not defined PROFILE set "PROFILE=multi"
if not defined CONNS set "CONNS=5"
if not defined THREADS set "THREADS=1"
if not defined ACCOUNT_FILE set "ACCOUNT_FILE=robot/ycf_a.txt"
if not defined ATTACK_TIMES set "ATTACK_TIMES=1"
if not defined EXPECT set "EXPECT=0"
if not defined RUN_PRECHECK set "RUN_PRECHECK=1"
if not defined SOCK_ERR_THRESHOLD set "SOCK_ERR_THRESHOLD=-1"

echo [P0] PROFILE=%PROFILE% CONNS=%CONNS% THREADS=%THREADS% ATTACK_TIMES=%ATTACK_TIMES% EXPECT=%EXPECT%

rem ---- Lua runtime paths ----
set "LUA_PATH=%BASE%\luarocks\share\lua\5.3\?.lua;%BASE%\luarocks\share\lua\5.3\?\init.lua;;"
set "LUA_CPATH=%BASE%\luarocks\lib\lua\5.3\?.dll;;"

rem ===== Stage 1: offline precheck =====
if "%RUN_PRECHECK%"=="1" (
  echo [P0] === Stage1 offline precheck ===
  cd /d "%WRKDIR%"
  "%LUA%" game_bw\test\test_find_attack_monster_offline.lua
  if errorlevel 1 (
    echo [P0] PRECHECK FAIL: test_find_attack_monster_offline.lua
    exit /b 1
  )
  "%LUA%" game_bw\test\test_multi_account_offline.lua
  if errorlevel 1 (
    echo [P0] PRECHECK FAIL: test_multi_account_offline.lua
    exit /b 1
  )
  echo [P0] PRECHECK PASS
) else (
  echo [P0] precheck skipped
)

rem ===== Stage 2: marker + real run =====
echo [P0] === Stage2 real run ===
cd /d "%WRKDIR%"
if not exist logs mkdir logs
"%PY%" -c "import time,sys;f=open(sys.argv[1],'w');f.write(str(time.time()));f.close()" "%RESULTSDIR%\marker.txt"

set "WRK_TEST_PROFILE=%PROFILE%"
set "WRK_TEST_CONNECTIONS=%CONNS%"
set "WRK_TEST_THREADS=%THREADS%"
set "WRK_TEST_ACCOUNT_FILE=%ACCOUNT_FILE%"
set "WRK_TEST_ATTACK_TIMES=%ATTACK_TIMES%"
set "WRK_ATTACK_MODE=aoi"
set "WRK_MAIN_ENTRY=test.test_find_attack_monster"

if /i "%PROFILE%"=="multi" (
  call "%BASE%\run_test_multi_attack.bat"
) else (
  call "%BASE%\run_test_find_attack_monster.bat"
)

rem ===== Stage 3: log gate =====
echo [P0] === Stage3 log gate ===
if "%EXPECT%"=="0" (
  if /i "%PROFILE%"=="multi" (
    set "EXPECT=%CONNS%"
  ) else (
    set "EXPECT=1"
  )
)

"%PY%" "%JENKINSDIR%\wrk_log_gate.py" "%WRKDIR%\logs" --expect %EXPECT% --since-file "%RESULTSDIR%\marker.txt" --junit "%RESULTSDIR%\junit.xml" --socket-error-threshold %SOCK_ERR_THRESHOLD%
set "GATE_RC=%errorlevel%"

echo [P0] gate rc=%GATE_RC%
if "%GATE_RC%"=="0" (
  echo [P0] BUILD RESULT: PASS
  exit /b 0
) else (
  echo [P0] BUILD RESULT: FAIL
  exit /b 1
)
