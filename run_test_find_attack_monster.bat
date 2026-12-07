@echo off
rem 单账号沙盘联调:真实登录 -> 进场景 -> 设置 AOI -> 搜怪/选靶 -> 出征
rem
rem ---- 规模/节奏常量都在 game_bw\test\test_const.lua 的 single 分组里 ----
rem   connections    连接数(缺省 1)
rem   threads        线程数(缺省 1)
rem   total_accounts 账号总数/配额(缺省 0 = 每连接 1 个号,不换号)
rem   duration       时长上限(秒)
rem   delay          轮询间隔(毫秒)
rem   以及 observe / troop_wait / min_dist / type_weights 等
rem 改常量 = 永久生效;本批处理的参数或环境变量 = 临时覆盖(优先于常量)。
rem
rem 用法:
rem   0) 带参数运行(最省事):
rem        run_test_find_attack_monster.bat A005 aoi
rem        第1个参数=账号名, 第2个参数=模式(aoi/find),缺省 aoi
rem   1) 直接双击:使用 test_const.lua 里 account_file 的第 1 个账号,aoi 视野选靶模式
rem   2) 指定账号:先在命令行 set WRK_TEST_ACCOUNT=A003 再运行本批处理
rem   3) 视野选靶模式(缺省):
rem        set WRK_ATTACK_MODE=aoi                   (与压测共用同一个开关;也可写进 test_const.lua)
rem        set WRK_TEST_TARGET_TYPE=monster         (可选:monster/boss/castle/troop)
rem        set WRK_TEST_TYPE_WEIGHTS=troop:5,castle:4,monster:1  (可选,缺省即 5:4:1)
rem        set WRK_TEST_AOI_SCAN=2                  (可选:视野空时换视角重扫次数)
rem      再运行本批处理
rem   4) 只想搜怪(老链路 findSceneObj,只搜 objType=131,不会打主堡/部队):
rem        run_test_find_attack_monster.bat A005 find
rem        等价于 set WRK_ATTACK_MODE=find
rem
rem   5) 部队卡死/等待(排障用,平时用 test_const.lua 的常量):
rem        set WRK_TEST_TROOP_WAIT=90   等部队回城的整体上限(秒)
rem        set WRK_TEST_TROOP_POLL=5    看到「部队在外」时的轮询间隔(秒)
rem        set WRK_TEST_STUCK_SECS=15   位置多久没动就算卡死(秒)
rem        set WRK_TEST_OBSERVE=8       派兵后观察多久判断「部队真的动了」(秒)
rem        set WRK_TEST_NO_BUSY_CHECK=1 跳过本地「部队还在外」拦截,只让服务器判
rem        set WRK_TEST_FORMATION=2     指定编队(账号没有该编队时服务器回 1501)
rem
rem   6) 开战判定(排障用):
rem        set WRK_TEST_REQUIRE_PUSH=1  只认服务端战斗推送,目标变化一律不作开战依据
rem      开战证据只认服务端同步:
rem        syncTroopEnterBattle     进战斗
rem        syncTroopBattleResult    战斗结果(打输也会推 isWin=0)
rem        部队 status=120          syncUpdateSceneObj 同步的战斗状态
rem        syncTroopLeaveBattle     脱离战斗(战斗结束)
rem        syncTroopDeaded         部队全灭(打输了被清光) —— 也算开了战,
rem                                 同时意味着编队已释放,可以立刻打下一轮
rem      注意:敌方部队原地不动不代表没打 —— 打不过时它就不会动,我方打完自己返回。
rem
rem   7) 多轮出征(打几轮):
rem        set WRK_TEST_ATTACK_TIMES=4  每轮打完等这支部队回到主堡,再重新选靶打下一轮,
rem                                     打满 4 轮才结束(缺省 1 = 只打一次)
rem        set WRK_TEST_HOME_WAIT=180   每轮之间等部队回城的上限(秒,缺省 180)
rem        set WRK_TEST_HOME_GRACE=8    派兵后至少等几秒才认「已回城」(缺省 8)
rem      等价常量:test_const.lua 的 attack_times / home_wait / home_grace
rem      注:多轮时 wrk 的 duration 会按「(轮数-1)*home_wait + 观察 + 超时」自动抬高
rem
rem 注意:缺省 1 连接 / 1 线程、不轮换账号,不走压测任务调度。
rem       想多账号同时跑,用 run_test_multi_attack.bat(或把 test_const.lua 的
rem       single.connections 调大 / 设 WRK_TEST_CONNECTIONS)。
rem       带兵数量取属性表 487(带兵上限),不再写死 1500。

cd /d e:\LuaYaCe\wrk_tcp
if not exist logs mkdir logs

rem ---- 用例入口:规模/节奏取 test_const.lua 的 single 分组 ----
if not defined WRK_MAIN_ENTRY set WRK_MAIN_ENTRY=test.test_find_attack_monster
if not defined WRK_TEST_PROFILE set WRK_TEST_PROFILE=single
rem 攻击模式:不设则由 test_const.lua 的 attack_mode 决定(当前 aoi)
if not defined WRK_ATTACK_MODE set WRK_ATTACK_MODE=

rem ---- 命令行参数(可选,覆盖上面的 set): %1=账号名 %2=模式(find/aoi) ----
if not "%~1"=="" set WRK_TEST_ACCOUNT=%~1
if not "%~2"=="" set WRK_ATTACK_MODE=%~2

rem ---- 回显用(空 = 用常量,这里只为打印,不影响实际取值) ----
set disp_file=%WRK_TEST_ACCOUNT_FILE%
if not defined disp_file set disp_file=(常量 account_file)
set disp_mode=%WRK_ATTACK_MODE%
if not defined disp_mode set disp_mode=(常量 attack_mode)
set disp_type=%WRK_TEST_TARGET_TYPE%
if not defined disp_type set disp_type=(常量,空=按类型权重)
set disp_scan=%WRK_TEST_AOI_SCAN%
if not defined disp_scan set disp_scan=(常量)

rem 取系统时间戳:优先 wmic,较新系统无 wmic 时回退 powershell(与 run_wrk.bat 一致)
set ts=
for /f %%a in ('wmic os get localdatetime 2^>nul ^| find "."') do set ts=%%a
if not defined ts for /f %%a in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMddHHmmss"') do set ts=%%a

set logfile=logs\test_find_attack_%ts:~0,8%_%ts:~8,6%.log
echo.
echo 单账号沙盘联调
echo   入口    : %WRK_MAIN_ENTRY%
echo   规模常量: test_const.lua 的 single 分组(连接/线程/账号数/时长)
echo   账号文件: %disp_file%
echo   指定账号: %WRK_TEST_ACCOUNT%  (为空则取第 1 条)
echo   模式    : %disp_mode%  (aoi=视野内选靶 / find=只搜怪)
echo   目标类型: %disp_type%
echo   换视角次: %disp_scan%
echo   日志    : e:\LuaYaCe\wrk_tcp\%logfile%
echo.
.\wrk.exe > "%logfile%" 2>&1
echo.
echo 联调结束,结果见: e:\LuaYaCe\wrk_tcp\%logfile%
