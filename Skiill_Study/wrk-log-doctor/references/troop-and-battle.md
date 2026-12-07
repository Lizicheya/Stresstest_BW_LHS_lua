# 部队与战斗判定（真机踩坑口径）

> 版本戳：建立 2026-11-14 | 最后核对 2026-12-03 | 状态：部分条目已修复（见下）
>
> 使用纪律：本文件是历史快照。引用任何一条前，先过 SKILL.md 的三道闸门——尤其确认
> 代码里的修复是否还在、当前跑的是不是同一条入口路径。同名现象多原因见
> `differential-diagnosis.md`。

用户在 2026-11-14 确认过开战判定口径，别再搞错。以下是详细阈值和账本字段。

## 部队"在外 / 卡死 / 回家"

服务器在部队完成一次出征后**不保证回城**：

- status 可能长期停在 `110 MARCHING` 或 `130 OCCUPY`，坐标钉在原地（典型：主堡旁 `(7.5,21.5)`），编队一直被占。
- 这时再发 `addTroop`：
  - 回 `575` → 明确拒绝（`ERR.TROOP_BUSY_575`）；
  - 回 `err=0` 并复用同一 troopId，但部队**不动** → "出发后停在主堡不动"。
- 结论：`err=0` 不等于出兵成功，必须靠**坐标变化**验证（`verify_dispatch`）。

判定规则：

| 判定 | 条件 |
|------|------|
| 在家 | 坐标离主堡 ≤ `troop_home_range`(1.5) 格 **且** 停留 ≥ `troop_home_secs`(10) 秒 |
| 卡死 | 视野里 status 属行军类 **且** 坐标 `troop_stuck_secs`(15) 秒没变 |

- 停留时间不能省：否则刚派出的部队被判成在家 → 重复 `addTroop`。
- AOI 对象**从不带 path**，不能套 ComTroop 那套"有状态无路径"。
- AOI 对象可能没有坐标：`Aoi:self_troops` 的 x/y 缺失必须返回 **nil**，不能给 0。早期用 `as_num(o.x, 0)` 把缺坐标当 (0,0)，凭空造出"(0,0) 罚站几百秒的卡死部队"带偏排查。

自救协议 `setTroopTarget 78`（id + targetX/Y 设为自己主堡 + `isAutoBack`）：

- 有时有效（130→110→走回家→对象清除）；
- 有时 `err=19`（回城/战斗中）；
- 只是一次试探，不能当保证。

## 开战判定

**两种都会发生战斗**，所以绝不能用目标状态变化判开战：

- 打不过 → 敌方部队原地不动、我方打完自己返回；
- 打赢 → 敌方部队才回城/消失。

硬证据（全部来自服务端同步）：

| 推送 | 含义 |
|------|------|
| `syncTroopEnterBattle`(110) | 进战斗 |
| `syncTroopBattleResult`(111) | `isWin` 0 失败 / 1 胜利 / 2 平，**输赢都推** |
| 本方 `status=120` BATTLE | 由 `syncUpdateSceneObj` 同步 |
| `syncTroopLeaveBattle`(150) | 战斗结束，`last_bout` 记本次战斗秒数 |

数据落点：`SyncData:get_troop_battle(id)` 的 per-troop 账本，字段 `enters / leaves / result_count / last_enter / last_result`。

`Driver:battle_evidence(ast)` 只认上面三类，并用 `dispatch.at` 过滤成"本次派兵之后"的事件（服务器会复用上一轮 troopId）。目标变化只作"战果参考"；`WRK_TEST_REQUIRE_PUSH=1` 时连推断也不允许。

结论摘要里的"部队推送"一行来自 `sync_data.push_stats`（每条推送的计数），能直接分清"服务端没推"还是"我们没接"。

## 部队全灭：syncTroopDeaded(154)

> **⚠ 已修复坑（版本戳 2026-11-14 修 / 2026-12-03 复核）——先核验再引用，别一见"只跑第一轮"就套这里。**
> - 前提：跑 test 联调入口、`attack_times>1`；且 grep `sync_data.lua` **确认** `on_troop_deaded` / `is_troop_gone` / `clear_troop_gone` 缺失。修复仍在 → 本条不成立，划掉。
> - 排除：日志有 `all accounts done, report early stop` 或 `run_times=1`、`第 x/N 轮` 字样 → 是提前结束机制，不是全灭漏接。完整鉴别见 `differential-diagnosis.md` 实例 1。

这是多轮出征卡死的真凶（历史）：

- 部队**全军覆没**时服务器只推 `syncTroopDeaded`(154)，**不会推"回城"**。
- 这条以前没在 `PushHandler` 注册，于是本地永远认为"编队还有部队在外"：`block_if_troop_busy` 不放行 → 多轮出征的"等回城"永远等不到 → 只跑得完第 1 轮（真机 5 个号里 4 个弱号就这样，带兵上限 18、只带 13 兵撞 22 级堡）。
- 现在的处理：`SyncData:on_troop_deaded` 记 `troop_dead[key]` + `troops[id].isDead` + `troop_battle[id].deads`；`is_troop_gone(id)` 统一判"回城被移除 / 全灭"，`block_if_troop_busy` / `is_troop_out` / `aoi_stuck_troops` / `Driver:check_round_home` 全部走它；`battle_evidence` 也把全灭当开战证据（全灭只可能是打输）。
- ⚠ 服务器会**复用同一个 troopId**：派兵成功时必须 `clear_troop_gone(id)`（`on_add_troop_result` 里已调用），否则新一轮会被当成"部队早就没了"，闸门一路放行 → 又是"err=0 复用旧部队、停在主堡"那个老 bug。

## 出征带兵数量

- **带兵上限**来自属性表 `sync_data.attributes` 的 **487**（客户端面板"带兵上限"，22 级堡实测 4000+），由 `scene_def.DEFAULT.attr_capacity_battle` 指定；取不到才退回 `capacity_battle=1500`。`WRK_ARMY_CAPACITY` / `WRK_TEST_ARMY_CAPACITY` 可临时覆盖。
- `build_army_info` **必须按实际拥有的兵种数均分**，不能按配置的 `army_kind`：账号只有 1 个兵种时按 3 份分，就只带 1/3 上限。旧的 `1500/3 - 5 = 495` 就是这么来的。
- 现算法："总预算减 5，按兵种顺序均分剩余额度，某兵种不够就把余额让给后面的"，总量 = `min(上限-5, 拥有总数)`。减 5 是为了躲服务端 506（超最大带兵数）。
- 排查入口：真机日志 `[test] 出征带兵: 带兵上限=X (属性 487) 拥有兵力=Y`，以及 `[req ] addTroop army={...}`。

## AOI 视野对象池（scene_aoi）

- `wrk_tcp/game_bw/scene/scene_aoi.lua` 收口服务器视野推送：`syncAoiUpdateData1~5`(61~65)、`syncAddSceneObj1~5`(70~74)、`syncUpdateSceneObj1~5`(80~84)、`syncRemoveSceneObj1~5`(90~94)。入口是 `sync/sync_data.lua` 的 `PushHandler:controller`（惰性 require）。
- 协议里**没有 SceneObjType 枚举**，分类按子结构嗅探：`castle` 子表 → 主堡，`troop` 子表 → 部队，其余按 `type`（131 怪 / 132 BOSS / 2 资源点）。嗅探到的 type 会记住，简化包（ComSceneObj5 无 castle/troop 字段）靠这条规则补齐。
- 自己身份：`lord.uid` + `sync_data.alliance.aid`；取不到 aid 时由 `world.castleSceneObjId` 对应对象的 `aid` 反推。
- `setAoiPos` 的 x/y 就是**视角中心**：`SceneTask:set_aoi_pos` 前会 `aoi:begin_refresh()` 清空旧区域（否则会选到已不可见的远处目标）。报文 x/y 由 `DEFAULT.aoi_send_pos`（auto/always/never）+ `aoi_pos_scale` 控制，auto 时"视角=主堡"发 (0,0)，巡逻到别处才发真实坐标。
- 选靶权重在 `scene_def.DEFAULT.aoi_type_weights`，当前**部队:主堡:怪 = 5:4:1**（boss 也按 1 归在"怪物"一类，`res=0` 不攻击）。权重按**类型组**加权：先抽类型组，再在该组内均匀随机，所以一种目标的数量多少不影响被选概率。
- 回归：`wrk_tcp/test_scene_aoi.lua`（离线单测，72 项，含 500 次抽样验权重配比）。
