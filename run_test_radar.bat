@echo off
rem 雷达任务联调:真实登录 -> radar_task 状态机驱动完整雷达任务流程
rem   (等登录同步 -> 雷达选靶出征 -> 等回城 -> 重取雷达任务循环 -> 无 status=1 任务结束)
rem
rem ---- 前置条件 ----
rem   账号必须当前有 status=1 的雷达任务,且该任务 eventId 在 radarConfig.lua 中
rem   命中 subType=2(沙盘派兵出征);否则 radar_task 会直接走等待->结束,看不到出征。
rem
rem ---- 用法 ----
rem   0) 带参数运行(最省事):
rem        run_test_radar.bat A005
rem        第1个参数 = 账号名(账号文件里的 user 字段)
rem   1) 直接双击:用账号文件第 1 条账号
rem   2) 指定账号:先 set WRK_TEST_ACCOUNT=A003 再运行
rem   3) 排障常调:
rem        set WRK_TEST_TIMEOUT=900       整体超时秒数(雷达多轮耗时较长)
rem        set WRK_TEST_POLL_SEC=1        等待阶段 tick 间隔秒(缺省 1)
rem        set WRK_TEST_WAIT_SECS=5       无任务二次判断等待秒(缺省用模块内 5)
rem        set WRK_TEST_ACCOUNT_FILE=robot/ycf_b.txt  账号文件
rem        set WRK_TEST_VERBOSE=0         关闭明细日志
rem
rem 缺省:1 连接 / 1 线程 / 不换号,不走压测任务调度。

cd /d e:\LuaYaCe\wrk_tcp
if not exist logs mkdir logs

rem ---- 用例入口:雷达任务联调 ----
if not defined WRK_MAIN_ENTRY set WRK_MAIN_ENTRY=test.test_radar_task
if not defined WRK_TEST_PROFILE set WRK_TEST_PROFILE=multi

rem ---- 命令行参数(可选,覆盖上面的 set): %1=账号名 ----
if not "%~1"=="" set WRK_TEST_ACCOUNT=%~1

rem ---- 回显用 ----
set disp_file=%WRK_TEST_ACCOUNT_FILE%
if not defined disp_file set disp_file=(常量 robot/ycf_b.txt)

rem 取系统时间戳:优先 wmic,较新系统无 wmic 时回退 powershell(与现有 bat 一致)
set ts=
for /f %%a in ('wmic os get localdatetime 2^>nul ^| find "."') do set ts=%%a
if not defined ts for /f %%a in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMddHHmmss"') do set ts=%%a

set logfile=logs\test_radar_%ts:~0,8%_%ts:~8,6%.log
echo.
echo 雷达任务联调
echo   入口    : %WRK_MAIN_ENTRY%
echo   账号文件: %disp_file%
echo   指定账号: %WRK_TEST_ACCOUNT%  (为空则取第 1 条)
echo   前置要求: 账号需有 status=1 的雷达任务
echo   日志    : e:\LuaYaCe\wrk_tcp\%logfile%
echo.
.\wrk.exe > "%logfile%" 2>&1
echo.
echo 联调结束,结果见: e:\LuaYaCe\wrk_tcp\%logfile%
