---
name: wrk-log-doctor
description: 当用户排查 E:\LuaYaCe 项目 wrk 压测（wrk_tcp/game_bw、main_bw）异常时使用本技能。适用于：压测日志报错与 PANIC、Lua 报错无堆栈、部队派出后停在主堡不动、err=575/1501/19、多轮出征只跑完第一轮、打怪未判定开战、带兵数异常（如一直只带 495）、AOI 选靶错误或目标 ID 碰撞、多账号互踢、cjson 键序导致日志比对失败。提供按症状分诊的排障流程、前提核验与排除条件、同现象不同原因的鉴别诊断表、带版本戳的踩坑记录、服务端推送证据判定口径，以及 sproto 数据形状、配置开关、错误码速查。
---

# Wrk Log Doctor（压测排障）

## Overview

把 E:\LuaYaCe 项目 wrk 压测中反复踩过的坑固化为可复用的分诊流程。接到排障请求时：

1. 先读「诊断纪律」——**skill 是假设生成器，不是结论生成器**，这一步是本技能的地基。
2. 按「排障决策树」定位症状分支，先过**前提核验**再进入分诊流程。
3. 需要精确规则（数据形状、错误码、阈值）时按需加载 `references/`，不要在正文里翻找细节。
4. 现象对得上但心里没底时，加载 `references/differential-diagnosis.md` 走鉴别诊断。

## 诊断纪律（先读，防误判）

**核心认知：本 skill 的每条记录都是"某年某月某次现象→某次真因"的历史快照，不是普遍规律。**
现象相同不等于原因相同。命中症状后直接照搬结论，是本技能最容易导致的误判。

### 三道闸门（每条诊断都必须过完才能下结论）

| 闸门 | 要问的问题 | 不过的后果 |
|------|-----------|-----------|
| 1 前提核验 | 这次跑的是哪条入口/路径？版本戳里记的修复在当前代码里还在吗？配置/账号/轮数对得上吗？ | 前提不成立 → 结论**直接作废**，不再往下查 |
| 2 证据核验 | 该原因**独有**的证据（日志行/推送计数/错误码）在现场真的出现了吗？ | 没有独有证据 → **排除**该假设 |
| 3 反例核验 | 还有没有别的属性能产生同一现象？ | 有 → 并列鉴别，不要只留第一个答案 |

### 三条铁律

- **证据优先级：现场日志 + 当前代码 > skill 记录。** 两者冲突时信现场，事后把冲突回写进本 skill（这是技能自我进化的方式）。
- **每条诊断都看版本戳。** 过了版本戳的核对日期、或代码被改过、或换了入口路径，先重新核对前提再引用。
- **结论只当"首选假设"，永远保留被推翻的余地。** 回答里要能说清"我凭什么排除了其它候选"。

### 条目三件套（本技能所有诊断条目的统一格式）

- **前提**：这条诊断成立必须满足的条件（入口 / 路径 / 配置 / 代码状态）。
- **排除**：看到什么就说明**不是**这个原因（同现象不同因的判别证据）。
- **版本戳**：建立日期 / 最后核对日期 / 当前状态（有效 / 已修复 / 待复核）。

## 环境前置速查

排障前先确认运行环境。多数"诡异现象"源于环境缺失而非业务代码：

- `wrk_tcp\wrk.exe` 是**定制版**：硬编码加载 `./lualib/loader.lua`，**不支持 `-s`**。业务模块由 `wrk_tcp\config.lua` 的 `game_module` / `main_entry` 选择（当前 `game_bw` / `main_bw`）。在 `wrk_tcp` 目录跑 `run_wrk.bat`，日志写入 `wrk_tcp\logs\`。
- 直接跑 `./wrk.exe` 时环境里没有 `LUA_PATH` / `LUA_CPATH`，`cheat_task` require "random" 会失败。先 export（改 `run_wrk.bat` 后必须保持 CRLF）：

  ```bash
  export LUA_PATH='E:\LuaYaCe\luarocks\share\lua\5.3\?.lua;E:\LuaYaCe\luarocks\share\lua\5.3\?\init.lua;;'
  export LUA_CPATH='E:\LuaYaCe\luarocks\lib\lua\5.3\?.dll;;'
  ```

- `lfs` 已内建在 wrk 自己的 `lua53.dll`（1.7.0，启动即在 `package.loaded`），LuaRocks 装的 lfs 无法覆盖该名字。
- 本机 NTFS 上 `rmdir` 会递归删除非空目录。任何"清空/删除目录"逻辑前，先确认它是否依赖"rmdir 对非空目录失败"的语义；LuaRocks 的 `fs\lua.lua` 已打补丁（升级会覆盖，需重打）。

## 排障决策树

按日志或现象选择分支，可多选。**先做第一步的入口判定，再选分支**——大量误判源于把 xlsx 主路径的提前结束当成联调入口的多轮卡死。

**第 0 步：确认入口路径**（决定后面哪些分支适用）

| 现场线索 | 入口 | 适用的分支 |
|----------|------|-----------|
| 日志有 `protocol_task: sheets=... run_times=...`、`game_bw thread N all accounts done` | xlsx 主路径 `main_bw` | F 为主；B 只在你确认是 test 入口时适用 |
| 日志有 `[test]` 前缀、`attack_times=N`、`第 x/N 轮出征完成` | 联调入口 `test_find_attack_monster` | B / C / D / E |
| 日志有 `PANIC ... bad argument #-1` | 任意（C 层吞错） | A |

| 症状 | 分支 | 前提（先核验，不成立则作废） |
|------|------|------------------------------|
| `PANIC ... bad argument #-1 (number expected, got string)`，无堆栈 | A | 错误发生在 readable 回调内、无 Lua 堆栈 |
| 部队派出后停主堡不动、`err=575`、或 `err=0` 但坐标不变；多轮只跑完第 1 轮 | B | 多轮分支须确认是 test 入口 `attack_times>1`；xlsx 主路径的"只跑一轮"走 F |
| 打怪没有战斗证据 / 以为没开战 | C | 我方有派兵动作但缺战斗推送 |
| 出征只带 495 兵、带兵数不对 | D | 用的是 `build_army_info` 链路 |
| 选靶总是同一个目标、打错目标、AOI 池只剩 1 个对象 | E | AOI 视野选靶链路 |
| 多账号互踢、连接提前结束、改了配置想确认影响面 | F | 多账号或 xlsx 主路径 |

## 核心铁律（先看这个，能省一半时间）

- `err=0` **不等于**出兵成功，必须靠**坐标变化**验证（`verify_dispatch`）。
- 判"在家"不能只看 status：坐标离主堡 ≤ `troop_home_range`(1.5) 格**且**停留 ≥ `troop_home_secs`(10) 秒。停留时间不能省，否则刚派出的被判在家 → 重复 `addTroop`。
- 开战判定**只认服务端推送**，绝不认目标状态变化（打输打赢目标表现相反）。
- 64 位 id **绝不能过浮点**；`as_int` 遇到 `math.type(v) == "integer"` 必须原样返回。
- sproto 的 map 字段在 Lua 侧**必须**写 `{[键]=值}`，写成数组会报 `.num[0] is not an integer (Is a table)`。
- sync 合并函数一律形态无关，不能用 `ipairs` 假设数组。

## 分诊流程

> 每个流程开头三件套：前提 / 排除 / 版本戳。版本戳里的"已修复"状态意味着该坑在当前代码里已处理，**除非 grep 确认代码又缺了，否则不要优先归咎于此**。

### 症状 A：Lua 报错无堆栈 / PANIC

- **前提**：报错发生在 readable 回调内、控制台只有 PANIC 无 Lua 堆栈。
- **排除**：若日志本身有完整 Lua traceback，不是本症状，直接按报错行查。
- **版本戳**：建立 2026-10（C 层 `script.c` 行为未变）；最后核对 2026-12-03，仍有效。

C 层会吞掉 readable 的 Lua 报错：`wrk_src/script.c` 的 `script_readable()` 在 `lua_pcall` 失败后不判返回值，直接 `luaL_checkinteger(L,-1)`，真实错误变成无堆栈的 PANIC。

1. 临时给 `main_bw.M.readable` 里的 `client:readable(payload)` 包一层 `pcall` + `debug.traceback()`。
2. 用同一份临时调小的 config 跑一次，拿到行号。
3. 查完执行 `git checkout --` 还原，不要留下调试代码。

### 症状 B：部队停主堡 / err=575 / err=0 但不动 / 多轮卡住

- **前提**：部队已发出、有派兵动作。多轮分支须确认是 test 入口、`attack_times>1`；xlsx 主路径的"只跑一轮"走 F。
- **排除**：看到 `all accounts done, report early stop` 或 `run_times=1` 且无"第 x/N 轮"字样 → 不是多轮卡死，是提前结束，走 F。同名现象的其它原因见 `references/differential-diagnosis.md`。
- **版本戳**：建立 2026-11-14；最后核对 2026-12-03。**全灭漏接（第 4 条）在当前代码里已修复**，grep `sync_data.lua` 确认 `on_troop_deaded` / `is_troop_gone` / `clear_troop_gone` 仍在；只有在这些函数缺失时才按该坑处理。

服务器出征后**不保证回城**：status 可能长期停 `110 MARCHING` / `130 OCCUPY`，坐标钉在主堡旁 `(7.5,21.5)`，编队一直被占。

1. 再发 `addTroop`：回 `575` 是明确拒绝（`ERR.TROOP_BUSY_575`）；回 `err=0` 却复用同一 troopId 且部队不动，是"出发后停在主堡"。两种都按"派兵失败"处理。
2. 判"卡死"：视野里"status 属行军类 + 坐标 `troop_stuck_secs`(15) 秒没变"。AOI 对象**从不带 path**，不能套 ComTroop 那套。
3. 自救可试 `setTroopTarget 78`（id + 目标设为自己主堡 + `isAutoBack`）：有时有效，有时 `err=19`（回城/战斗中），只能当试探。
4. 多轮只跑完第 1 轮：**先 grep 代码确认修复是否还在**。全军覆没时服务器只推 `syncTroopDeaded`(154)、不推回城；历史坑是 `PushHandler` 没注册这条 → `block_if_troop_busy` 永远不放行。现由 `SyncData:on_troop_deaded` + `is_troop_gone(id)` + `clear_troop_gone(id)` 处理（服务器会复用 troopId）。11-14 多轮日志已验证 4/4 轮跑完。
5. 回城判定只认派兵闸门 `ctx:block_if_troop_busy()`，加 `home_grace`(8s) 防"刚派出就判回城"；每轮上限 `home_wait`(180s)。
6. 详细阈值、账本字段、triumph 证据 → 读取 `references/troop-and-battle.md`。

### 症状 C：开战未判定

- **前提**：我方有派兵动作，但战斗证据缺失/可疑。
- **排除**：若只是目标状态变了（敌人回城/消失），不能据此判开战——打赢打输目标表现相反。
- **版本戳**：判定口径由用户在 2026-11-14 确认；最后核对 2026-12-03，仍有效。

**两种结果都会战斗**：打不过→敌方不动、我方自行返回；打赢→敌方才回城/消失。绝不能用目标状态变化判开战。

1. 只认四类服务端证据：`syncTroopEnterBattle`(110)、`syncTroopBattleResult`(111，`isWin` 0败/1胜/2平，**输赢都推**)、本方 `status=120` BATTLE、`syncTroopLeaveBattle`(150)。
2. 在 `SyncData:get_troop_battle(id)` 的 per-troop 账本核对 `enters/leaves/result_count/last_enter/last_result`。
3. `Driver:battle_evidence(ast)` 用 `dispatch.at` 过滤成"本次派兵之后"（服务器复用上一轮 troopId）；`WRK_TEST_REQUIRE_PUSH=1` 时不允许任何推断。
4. 用结论摘要的"部队推送"一行（来自 `sync_data.push_stats`）分清"服务端没推"还是"我们没接"。

### 症状 D：带兵数量异常

- **前提**：用的是 `build_army_info` 链路，日志有 `[test] 出征带兵:` 与 `[req ] addTroop army={...}`。
- **排除**：若属性 487 取不到是账号本身问题（校场/科技），不是算法 bug。
- **版本戳**：建立 2026-11-14（旧算法只带 495 的坑）；最后核对 2026-12-03，现算法仍有效。

1. 带兵上限取自属性表 `sync_data.attributes` 的 **487**（`scene_def.DEFAULT.attr_capacity_battle`），取不到才退回 `capacity_battle=1500`。
2. `build_army_info` 必须按**实际拥有的兵种数**均分，不能按配置 `army_kind`：账号只有 1 兵种时按 3 份分就只带 1/3（旧 `1500/3-5=495` 的来源）。
3. 现算法："总预算-5，按兵种顺序均分剩余额度，某兵种不够就把余额让给后面的"，总量 = `min(上限-5, 拥有总数)`。减 5 是为躲服务端 506（超最大带兵数）。
4. 核对日志 `[test] 出征带兵: 带兵上限=X (属性 487) 拥有兵力=Y` 与 `[req ] addTroop army={...}`。

### 症状 E：选靶错误 / ID 碰撞

- **前提**：AOI 视野选靶链路。
- **排除**：若目标本来就少或无坐标，可能是视野问题不是 ID 碰撞——先核对 AOI 池对象数。
- **版本戳**：建立 2026-11-14；最后核对 2026-12-03，`as_int` 修复仍在。

1. 先排除 64 位 id 过浮点：`as_int()` 旧写法 `math.floor(v+0.5)` 会把 5.5e18 量级整型变 double，相邻对象 id 撞成同一个键 → AOI 池只剩 1 个对象。确认 `scene_aoi.lua` / `scene_task.lua` 的 `as_int` 已按 `math.type(v) == "integer"` 原样返回。
2. 排除缺坐标被当 (0,0)：AOI 对象可能没有坐标，`Aoi:self_troops` 的 x/y 缺失必须返回 **nil**，不能给 0，否则会凭空造出"(0,0) 罚站的卡死部队"。
3. 选靶权重在 `scene_def.DEFAULT.aoi_type_weights`，当前部队:主堡:怪 = 5:4:1，按**类型组**加权（先抽组再组内均匀随机，数量不影响概率）。
4. `setAoiPos` 的 x/y 是视角中心，`SceneTask:set_aoi_pos` 前会 `aoi:begin_refresh()` 清旧区域，否则选到已不可见的远处目标。
5. 数据形状与字段清单 → 读取 `references/sproto-shapes.md`。

### 症状 F：多账号 / 配置 / 影响面

- **前提**：多账号并发、xlsx 主路径，或改了配置要确认影响面。
- **排除**：若是"只跑完第一轮"且日志有 `all accounts done, report early stop` → 是账号配额跑完/提前结束，属**设计行为**，不是 bug；`references/differential-diagnosis.md` 有完整对照。
- **版本戳**：建立 2026-10；最后核对 2026-12-03。`report_done()` 等所有连接结束的修复仍在。

1. 账号分配沿用 `main_bw.next_account` 的线程跨步：`gidx = base + seq*threads + (identify-1)`；wrk 线程 id **从 1 开始**，不减 1 会白丢第 1 个账号。
2. `wrk.report_done()` 必须等本线程所有连接结束（`done_conns == active_conns`）才调，否则第一条连接跑完就叫停整个压测。
3. 换号重登必须换新 `sync_data`（无 reset），否则兵种/属性/视野污染；`scene.get()` 按 sync_data 弱引用分实例。
4. 同账号只能 1 连接（多连接互踢）；新号主堡 lv1 会被 `castle_lv_min=5` 拦住，联调选已有主堡的真实账号。
5. 攻击模式 find/aoi 的唯一配置点是 `config.lua` 的 `attack_mode`，临时用 `WRK_ATTACK_MODE` 覆盖；优先级见 `references/config-and-env.md`。
6. xlsx `运行!C3` 的 `RunTimes` 决定每个 sheet 跑几轮；`main_bw` 的 `early_stop` + `total_accounts` 会让账号配额耗尽时**提前结束**（日志 `all accounts done, report early stop`）。想跑满时长：关 `early_stop`、加大 `total_accounts`、或把 `RunTimes` 调大。

## 改动影响面自查

改任何代码后，用对照法确认没有引入回归：

1. 备份改动文件 → `git checkout --` 还原 → 用**同一份**临时调小的 config 各跑一次。
2. 归一化两份日志（去 fd/uid/cJSON 键序/随机值）后再比对：

   ```bash
   python scripts/normalize_logs.py before.log after.log --out diff-ready/
   ```

3. 脚本只做文本归一化、无副作用；键序差异用 JSON 递归排序键消除，fd/uid/时间戳/十六进制串用正则替换。

## 资源

- `references/differential-diagnosis.md` — **同现象不同原因**的鉴别诊断表与三道闸门实例；现象对上但存疑时先读它。
- `references/sproto-shapes.md` — sproto 三种数据形状、已确认 map 字段、局部函数先定义后使用（带版本戳）。
- `references/troop-and-battle.md` — 部队在外/卡死阈值、开战证据、全灭推送、带兵算法、账本字段（带版本戳）。
- `references/config-and-env.md` — 环境变量、联调入口、多账号配置、攻击模式开关、错误码对照（带版本戳）。
- `scripts/normalize_logs.py` — 日志归一化，用于改动影响面 A/B 比对。
