# 配置、联调入口与错误码

> 版本戳：建立 2026-10 | 最后核对 2026-12-03 | 状态：有效
>
> 使用纪律：先确认当前日志属于哪条入口（xlsx 主路径 `main_bw` vs 联调入口
> `test_find_attack_monster`），两者的"提前结束 / 只跑一轮"成因完全不同。
> 鉴别表见 `differential-diagnosis.md`。

## 压测链路事实

- `main_bw` **不使用** `pressure/task_manager.lua`，直接用 `protocol.protocol_task`（xlsx 驱动）。task_manager 只在旧/备用路径里，往它注册任务对现有压测无影响。
- xlsx 控制页 `运行!B3` 的 `runTaskList` 决定跑哪些 sheet；`运行!C3` 的 `RunTimes` 决定每个 sheet 跑几轮。没列进去的 sheet（如「打怪（未完成）」）不会执行。
  - ⚠ **B3 的内容会变，别照抄历史值**：曾记录为 `luatest`，2026-12-03 核对实际已是 `生化怪人建筑`（`RunTimes=1`）。排查时**直接打开 `game_bw/protocol/protocol_model-lhs.xlsx` 读 `运行!B3/C3`**，不要相信 skill 里的快照值。
- C 层会吞掉 readable 的 Lua 报错：`wrk_src/script.c` 的 `script_readable()` 在 `lua_pcall` 失败后不判返回值，直接 `luaL_checkinteger(L,-1)`，真实错误变成无堆栈的 `PANIC: unprotected error in call to Lua API (bad argument #-1 (number expected, got string))`。排查手法见 SKILL.md 症状 A。

## 单账号 / 多账号联调入口

- `wrk_tcp/game_bw/test/test_find_attack_monster.lua` 是 **wrk 主入口**（不是 lua.exe 脚本）：单账号真实登录 → 进场景 → 设 AOI → 搜怪 → 出征 → 观察部队推送。登录复用 `client/sproto_client.lua`，业务由注入的 `Driver`（伪装 task_mgr）驱动，请求全由 `scene.scene_task` 生成。
- 启动：`config.lua` 的 `WRK_MAIN_ENTRY` 环境变量覆盖，配 `run_test_find_attack_monster.bat`（单）/ `run_test_multi_attack.bat`（多）。**不设置该环境变量时配置与原来完全一致**，正常压测不受影响。
- 可调常量集中在 `wrk_tcp/game_bw/test/test_const.lua`：连接数/线程数/账号总数/时长/轮询/打法/选靶/观察时长/排障开关。分 `single`(1/1/0/180s/20ms)、`multi`(5/1/0/600s/50ms)，由 `WRK_TEST_PROFILE` 选组。
  - 优先级：**环境变量（含 bat 参数） > 常量 > 代码缺省**；
  - 键名 = 环境变量去 `WRK_TEST_` / `WRK_` 前缀后小写（`WRK_TEST_OBSERVE` → `observe`）；
  - `config.lua` 此时 package.path 未配好，用 `dofile` 读再摊平回顶层并挂到 `config.test_const`；线程数 > 连接数会被压回。
- 多轮出征：`attack_times`（或 `WRK_TEST_ATTACK_TIMES`）>1 时，每轮打完进 `waitHome`。每轮等回城上限 `home_wait`(180s)；总 deadline = `timeout + (轮数-1)*home_wait`；`config.lua` 按轮数抬高 wrk `duration`（不足会中途掐掉进程）。战斗校验只在最后一轮 observe 做，中间轮只写证据日志。

## 账号选择优先级

1. `run_test_find_attack_monster.bat A005 aoi` —— 第 1 个参数=账号名，第 2 个=攻击模式
2. `set WRK_TEST_ACCOUNT=A005` —— 账号名，大小写不敏感
3. `set WRK_TEST_ACCOUNT_INDEX=5` —— 序号，从 1 起
4. 都不设 → 账号文件第 1 条

账号文件 `WRK_TEST_ACCOUNT_FILE`，缺省 `robot/ycf_a.txt`（`config.lua` 里 `WRK_MAIN_ENTRY` 生效时会把 `user_ids_file` 覆盖成它）。格式：第 1 行 `Record time:...` 跳过，之后每行一个 JSON，必须有 `user` 字段（`kingdomId`/`nickName` 仅用于日志，不含密码）。

## 多账号并发

- `WRK_TEST_CONNECTIONS=N`（连接数）/ `WRK_TEST_THREADS=M`（线程数，需 connections≥threads）/ `WRK_TEST_TOTAL_ACCOUNTS=K`（>0 时跑完一个号在同一 fd 上换号重登）/ `WRK_TEST_DELAY=50`（轮询间隔）。现成入口：`E:\LuaYaCe\run_test_multi_attack.bat 5 1 0`。
- 账号分配沿用 `main_bw.next_account` 的线程跨步：`gidx = base + seq*threads + (identify-1)`。⚠ wrk 线程 id **从 1 开始**（wrk.c: `t->identify = i + 1`），不减 1 会白丢第 1 个账号。
- `wrk.report_done()` 必须等本线程所有连接结束（`done_conns == active_conns`）才调，否则第一条连接跑完就叫停整个压测。
- 换号重登要**换一份新的 sync_data**（sync_data 没有 reset），否则上个账号的兵种/属性/视野对象污染新账号；`scene.get()` 按 sync_data 弱引用分实例。
- 同账号只能 1 连接（多连接互踢）；新号/空白号主堡 lv1 会被 `setAoiPosFirst` 的 `castle_lv_min=5` 拦住，联调要选已有主堡的真实账号。

## 攻击模式开关（find / aoi）

- 唯一配置点：`wrk_tcp/config.lua` 的 `attack_mode = "aoi"`；临时切换 `set WRK_ATTACK_MODE=find|aoi`（不改文件，优先级更高）。
- 解析 `scene_def.resolve_attack_mode(mode, fallback)` → `(mode, source)`，优先级：入参 > `WRK_ATTACK_MODE` > `WRK_TEST_MODE`（旧变量兼容）> `config.attack_mode` > `DEFAULT.attack_mode`（scene_def 里为 `"find"`，只作读不到 config 时的兜底）。
- 统一入口 `SceneTask:step_attack(opts)`（find→`step_attack_monster`，aoi→`step_attack_aoi`，后者拿不到视野推送仍自动回退 find）；xlsx 用 `SceneTask.attack`（`attackMode` 可单条覆盖）；`all_tasks.sceneAttackMonster`（weight 4）也调它，名字保留以稳定调度配置。
- 单账号联调与压测共用这一个开关，日志打印来源。

## 错误码对照

| 码 | 含义 |
|----|------|
| `575` / `ERR.TROOP_BUSY_575` | 编队被占，明确拒绝派兵 |
| `506` | 超最大带兵数（带兵预算减 5 就是为躲它） |
| `19` | 回城/战斗中（`setTroopTarget 78` 可能返回） |
| `1501` | 该账号没有指定编队（`WRK_TEST_FORMATION=2` 时实测），非通用错误 |
| `err=0` 但部队不动 | 复用同一 troopId 的假成功，必须靠坐标变化验证 |

## 环境 / 工具链

- MinGW-w64：`E:\LuaYaCe\mingw64\mingw64\bin`（gcc / mingw32-make / windres / objdump / ar）。
- LuaRocks：项目内自包含 `E:\LuaYaCe\luarocks`（v3.12.0，Lua 5.3）；已装 argparse、lua-cjson、luafilesystem、lrandom（模块名 `random`）。
- 本机 Git Bash 无 coreutils（ls/grep/rm 不可用），文件操作用 Read/Write/Glob/Grep 或 Python。
- 本机 git：`E:\Git\cmd\git`（不认 `/e/...`，用 `E:/LuaYaCe/...`）。

## 回归测试

- `wrk_tcp/test_scene_task.lua`、`wrk_tcp/test_scene_dispatch.lua`、`wrk_tcp/test_scene_aoi.lua` —— 须在 `wrk_tcp` 目录跑，`lua.exe` 用 `E:\LuaYaCe\luarocks\bin\lua.exe`。
- 离线回归：`wrk_tcp/game_bw/test/test_find_attack_monster_offline.lua`（合成回包，校验协议顺序+报文可编码）、`test_multi_account_offline.lua`（stub 掉 sproto_client）。
