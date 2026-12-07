@echo off
rem 多账号并发沙盘联调:每个连接登录一个不同账号,各自走
rem   登录 -> 进场景 -> 设置 AOI -> 视野选靶 -> 出征 -> 观察战斗
rem
rem ---- 规模/节奏常量都在 game_bw\test\test_const.lua 的 multi 分组里 ----
rem   connections    连接数(= 同时登录的账号数,缺省 5)
rem   threads        wrk 线程数(缺省 1,必须 <= 连接数)
rem   total_accounts 账号总数/配额(缺省 0 = 每连接只跑 1 个号;>0 = 跑完自动换号)
rem   duration       时长上限(秒)
rem   delay          轮询间隔(毫秒)
rem 改常量 = 永久生效;命令行参数或环境变量 = 临时覆盖(优先于常量)。
rem
rem 用法:
rem   0) 带参数运行(临时覆盖常量):
rem        run_test_multi_attack.bat 10 1       10 个连接 / 1 个线程
rem        run_test_multi_attack.bat 4 2 20     4 连接 / 2 线程 / 账号配额 20(跑完换号继续)
rem        参数: 第1个=连接数 第2个=线程数 第3个=账号配额;留空则用常量
rem   1) 直接双击:按常量跑(4 连接 / 1 线程 / 不换号)
rem   2) 也可以先 set 环境变量再运行(环境变量优先):
rem        set WRK_TEST_CONNECTIONS=10   并发连接数
rem        set WRK_TEST_THREADS=2        wrk 线程数(账号按线程跨步分配,不会撞号)
rem        set WRK_TEST_TOTAL_ACCOUNTS=50 账号配额:跑完一个号自动换下一个(0=不换)
rem        set WRK_TEST_ACCOUNT_FILE=robot/ycf_a.txt  账号文件
rem        set WRK_TEST_DURATION=600     整轮时长上限(秒)
rem   3) 打法与单账号一致(与压测共用同一套开关,也可写进 test_const.lua):
rem        set WRK_ATTACK_MODE=aoi                 aoi=视野内选靶(缺省) / find=只搜怪
rem        set WRK_TEST_TARGET_TYPE=troop,castle   只打部队和主堡
rem        set WRK_TEST_TYPE_WEIGHTS=troop:5,castle:4,monster:1
rem        set WRK_TEST_ATTACK_TIMES=4            每个号打几轮(每轮打完等部队回城再打下一轮)
rem
rem 注意:
rem   - 账号从账号文件按顺序分配(test_const.account_index 可改起点),各连接互不重复;
rem     同号多登录会被服务器互踢,所以这里不要设 WRK_TEST_ACCOUNT(点名账号只适合单连接)。
rem   - 连接数必须 >= 线程数(wrk 的限制);写反了 config.lua 会把线程数压回连接数。
rem   - 带兵数量取属性表 487(带兵上限),不是以前写死的 1500。

cd /d e:\LuaYaCe\wrk_tcp
if not exist logs mkdir logs

rem ---- 命令行参数: %1=连接数 %2=线程数 %3=账号配额(留空 = 用常量) ----
if not "%~1"=="" set WRK_TEST_CONNECTIONS=%~1
if not "%~2"=="" set WRK_TEST_THREADS=%~2
if not "%~3"=="" set WRK_TEST_TOTAL_ACCOUNTS=%~3

rem ---- 入口与分组:规模/节奏取 test_const.lua 的 multi 分组 ----
if not defined WRK_MAIN_ENTRY set WRK_MAIN_ENTRY=test.test_find_attack_monster
if not defined WRK_TEST_PROFILE set WRK_TEST_PROFILE=multi
rem 多账号并发时不要点名账号(同号互踢)
set WRK_TEST_ACCOUNT=

rem ---- 回显用(空 = 用常量,这里只为打印,不影响实际取值) ----
set disp_conns=%WRK_TEST_CONNECTIONS%
if not defined disp_conns set disp_conns=(常量)
set disp_threads=%WRK_TEST_THREADS%
if not defined disp_threads set disp_threads=(常量)
set disp_total=%WRK_TEST_TOTAL_ACCOUNTS%
if not defined disp_total set disp_total=(常量)
set disp_dur=%WRK_TEST_DURATION%
if not defined disp_dur set disp_dur=(常量)
set disp_file=%WRK_TEST_ACCOUNT_FILE%
if not defined disp_file set disp_file=(常量 account_file)

rem 取系统时间戳:优先 wmic,较新系统无 wmic 时回退 powershell
set ts=
for /f %%a in ('wmic os get localdatetime 2^>nul ^| find "."') do set ts=%%a
if not defined ts for /f %%a in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMddHHmmss"') do set ts=%%a

set logfile=logs\test_multi_attack_%ts:~0,8%_%ts:~8,6%.log
echo.
echo 多账号并发沙盘联调
echo   入口    : %WRK_MAIN_ENTRY%
echo   账号文件: %disp_file%
echo   连接/线程: %disp_conns% / %disp_threads%
echo   账号配额: %disp_total%  (0=每连接只跑 1 个账号)
echo   时长上限: %disp_dur% 秒
echo   规模常量: test_const.lua 的 multi 分组(显示「(常量)」即用它)
echo   日志    : e:\LuaYaCe\wrk_tcp\%logfile%
echo.
.\wrk.exe > "%logfile%" 2>&1
echo.
echo 联调结束,结果见: e:\LuaYaCe\wrk_tcp\%logfile%
echo 想按账号看结论: findstr /c:"账号        :" /c:"结论        :" "%logfile%"
