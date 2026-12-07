-- scene_aoi(AOI 视野对象池)离线单测
-- 目的:不连服务器,用合成的 syncAoiUpdateData / syncAddSceneObj / ... 推送驱动对象池,验证
--   1) 推送名识别(syncAoiUpdateData1~5 / syncAddSceneObj / syncUpdateSceneObj / syncRemoveSceneObj)
--   2) 分片语义(isFirstEnter 重置 -> isEnd 就绪)、增量增删改
--   3) 分类:主堡(带 castle)/部队(带 troop)/怪/资源点;简化包靠 type 学习补齐
--   4) 敌对过滤:排除自己、排除同 aid 同盟、资源点默认不参与攻击
--   5) 选靶:指定类型随机 / 类型加权随机 / 半径过滤 / 冷却排除
--   6) 与 scene_task 的联动:setAoiPos 视角坐标编码、step_attack_aoi 产出的 addTroop
--
-- 运行(必须在 wrk_tcp 目录):
--   set PATH=E:\LuaYaCe\wrk_tcp;%PATH%
--   E:\LuaYaCe\luarocks\bin\lua.exe test_scene_aoi.lua

package.path = "lualib/?.lua;lualib/?/init.lua;game_bw/?.lua;game_bw/?/init.lua;" .. package.path
package.cpath = "lualib/?.dll;luaclib/?.dll;" .. package.cpath

-- 标准 lua.exe 没有 wrk 的 "." -> "/" searcher,这里补上
table.insert(package.searchers, 1, function(name)
    local p = string.gsub(name, "%.", "/")
    for pattern in string.gmatch(package.path, "[^;]+") do
        local file = string.gsub(pattern, "%?", p)
        local f = io.open(file, "r")
        if f then
            f:close()
            return file
        end
    end
end)

local sync_mod = require "sync.sync_data"
local scene    = require "scene.scene_task"
local aoi_mod  = require "scene.scene_aoi"
local def      = require "scene.scene_def"

math.randomseed(1234)

local pass, fail = 0, 0
local function check(cond, msg, extra)
    if cond then
        pass = pass + 1
        print(string.format("[PASS] %s", msg))
    else
        fail = fail + 1
        print(string.format("[FAIL] %s %s", msg, extra and ("-> " .. tostring(extra)) or ""))
    end
end

----------------------------------------------------------------------
-- 基础数据
----------------------------------------------------------------------
local SCENE_ID   = 35338588258304
local UID        = 4000123
local AID        = 100
local AID_ENEMY  = 200
local UID_ENEMY  = 4000999
local UID_ALLY   = 4000888
local CASTLE_ID  = 5500000000000000001
local ALLY_CASTLE= 5500000000000000002
local ENEMY_CASTLE = 5500000000000000003
local ENEMY_TROOP  = 5500000000000000004
local MONSTER_A  = 5500000000000000010
local MONSTER_B  = 5500000000000000011
local BOSS_ID    = 5500000000000000020
local RES_ID     = 5500000000000000030

local function new_sync_data()
    local sd = sync_mod.new()
    local now = os.time()
    sd:handle_sync_login_data({
        serverTime = now,
        serverOpenTime = now - 86400 * 12,
        lord = { uid = UID, nickName = "tester", castleLv = 10 },
        world = {
            castleX = 700, castleY = 300,
            castleSceneObjId = CASTLE_ID,
            scenes = { [SCENE_ID] = 10119 },
        },
        army = { [230011] = 5000, [230021] = 3000, [230031] = 2000 },
        hero = {
            [63501] = { heroCfgId = 63501, lv = 30 },
            [63502] = { heroCfgId = 63502, lv = 40 },
            [63503] = { heroCfgId = 63503, lv = 50 },
        },
        city = { [1001] = { id = 1001, buildCfgId = 100, lv = 8 } },
        lordKillNormalMonsterStat = { [1] = 10, [2] = 3 },
    })
    sd.alliance = { aid = AID }
    return sd
end

local function push(sd, name, msg)
    sd.push_handler:controller(name, msg)
end

-- 构造视野对象(字段名与 s2c ComSceneObj 一致)
local function obj_monster(id, x, y, lv, status)
    return {
        id = id, type = 131, configId = 10001 + (lv or 1) - 1,
        x = x, y = y, status = status or 1, ownerId = 0, aid = 0,
    }
end

----------------------------------------------------------------------
-- 1) 推送名识别
----------------------------------------------------------------------
print("==== 1. 推送名识别 ====")
check(aoi_mod.push_kind("syncAoiUpdateData") == "aoi", "syncAoiUpdateData -> aoi")
check(aoi_mod.push_kind("syncAoiUpdateData5") == "aoi", "syncAoiUpdateData5 -> aoi")
check(aoi_mod.push_kind("syncAddSceneObj3") == "add", "syncAddSceneObj3 -> add")
check(aoi_mod.push_kind("syncUpdateSceneObj2") == "update", "syncUpdateSceneObj2 -> update")
check(aoi_mod.push_kind("syncRemoveSceneObj4") == "remove", "syncRemoveSceneObj4 -> remove")
check(aoi_mod.push_kind("syncPlayerInfo") == nil, "syncPlayerInfo 不归 AOI 管")
check(aoi_mod.is_aoi_push("syncAoiUpdateData2") == true, "is_aoi_push 命中")

----------------------------------------------------------------------
-- 2) 分片落地:isFirstEnter -> 累积 -> isEnd 就绪
----------------------------------------------------------------------
print("==== 2. 分片落地 ====")
local sd = new_sync_data()
local aoi = aoi_mod.get(sd)
check(aoi ~= nil, "aoi 实例创建")
check(aoi.own_uid == UID, "own_uid 取自 lord.uid", aoi.own_uid)
check(aoi.own_aid == AID, "own_aid 取自 sync_data.alliance", aoi.own_aid)

aoi:begin_refresh(SCENE_ID, 700, 300)
check(aoi:is_ready(SCENE_ID) == false, "begin_refresh 后未就绪")

-- 第一片:自己主堡 + 同盟主堡 + 敌国主堡 + 敌方部队 + 两只怪
push(sd, "syncAoiUpdateData", {
    sceneId = SCENE_ID, isFirstEnter = true, isEnd = false,
    newSceneObjs = {
        { id = CASTLE_ID, type = 6, castle = { lv = 10 }, aid = AID,
          ownerId = UID, x = 700, y = 300, status = 1 },
        { id = ALLY_CASTLE, type = 6, castle = { lv = 8 }, aid = AID,
          ownerId = UID_ALLY, x = 705, y = 305, status = 1 },
        { id = ENEMY_CASTLE, type = 4, castle = { lv = 9 }, aid = AID_ENEMY,
          ownerId = UID_ENEMY, x = 715, y = 310, status = 1 },
        { id = ENEMY_TROOP, type = 3, troop = { status = 110 }, aid = AID_ENEMY,
          ownerId = UID_ENEMY, x = 718, y = 312, status = 110 },
        obj_monster(MONSTER_A, 702, 302, 3, 1),
        obj_monster(MONSTER_B, 760, 360, 3, 1),
    },
})
check(aoi:is_ready(SCENE_ID) == false, "只收到 isFirstEnter 片:仍未就绪")

-- 第二片:BOSS + 资源点,isEnd 收尾
push(sd, "syncAoiUpdateData2", {
    sceneId = SCENE_ID, isEnd = true,
    newSceneObjs = {
        { id = BOSS_ID, type = 132, x = 725, y = 320, status = 1, ownerId = 0 },
        { id = RES_ID, type = 2, configId = 30001, x = 730, y = 330, status = 1 },
    },
})
check(aoi:is_ready(SCENE_ID) == true, "收到 isEnd 后视野就绪")

local cnt = aoi:count_by_class(SCENE_ID)
check(cnt.castle == 3, "主堡 3 个(自己/同盟/敌国)", cnt.castle)
check(cnt.troop == 1, "部队 1 个(靠 troop 子表识别 type=3)", cnt.troop)
check(cnt.monster == 2, "普通怪 2 个", cnt.monster)
check(cnt.boss == 1, "BOSS 1 个", cnt.boss)
check(cnt.res == 1, "资源点 1 个", cnt.res)

----------------------------------------------------------------------
-- 3) 分类边界:主堡带 troop 子表仍判 castle;简化包靠 type 学习
----------------------------------------------------------------------
print("==== 3. 分类边界 ====")
local aoi2 = aoi_mod.get(new_sync_data())
aoi2:begin_refresh(SCENE_ID, 700, 300)
aoi2:learn({ id = 1, type = 6, castle = {}, troop = {} })
check(aoi2:classify({ type = 6 }) == "castle",
    "带 troop 的主堡(type=6)仍判 castle,不误判部队")
aoi2:learn({ id = 2, type = 3, troop = {} })
check(aoi2:classify({ type = 3 }) == "troop",
    "同 type=3 的简化包(无 troop 字段)靠学习判 troop")
check(aoi2:classify({ type = 99 }) == nil, "未知 type 不参与选靶")

----------------------------------------------------------------------
-- 4) 敌对过滤:自己 / 同盟 / 资源点
----------------------------------------------------------------------
print("==== 4. 敌对过滤 ====")
local all = aoi:list(SCENE_ID, {})
local ids, by_id = {}, {}
for _, it in ipairs(all) do ids[#ids + 1] = it.id; by_id[it.id] = it end

check(by_id[CASTLE_ID] == nil, "自己的主堡被排除")
check(by_id[ALLY_CASTLE] == nil, "同盟主堡被排除")
check(by_id[ENEMY_CASTLE] ~= nil, "敌国主堡可选")
check(by_id[ENEMY_TROOP] ~= nil, "敌方部队可选")
check(by_id[RES_ID] == nil, "资源点默认不参与攻击")
check(by_id[MONSTER_A] ~= nil and by_id[MONSTER_B] ~= nil, "中立怪可选")

----------------------------------------------------------------------
-- 5) 选靶:指定类型 / 加权随机 / 半径 / 冷却
----------------------------------------------------------------------
print("==== 5. 选靶 ====")
local t, reason = aoi:pick(SCENE_ID, { types = { monster = true } })
check(t ~= nil and t.cls == "monster", "指定 monster:只出普通怪", reason)

t = aoi:pick(SCENE_ID, { types = { castle = true } })
check(t ~= nil and t.id == ENEMY_CASTLE, "指定 castle:只出敌国主堡(同盟/自己已排除)",
    t and t.id)

t = aoi:pick(SCENE_ID, { types = { troop = true } })
check(t ~= nil and t.id == ENEMY_TROOP, "指定 troop:只出敌方部队", t and t.id)

-- 点名资源点时,即使默认权重是 0 也要能选中(显式类型优先)
t = aoi:pick(SCENE_ID, { types = { res = true } })
check(t ~= nil and t.id == RES_ID, "点名 res:资源点也能被选中", t and t.id)

-- 加权随机:把权重全给 boss,应稳定出 BOSS
t = aoi:pick(SCENE_ID, { type_weights = { boss = 1 } })
check(t ~= nil and t.cls == "boss", "权重只给 boss:选到 BOSS", t and t.cls)

-- 默认权重配比:部队 5 / 主堡 4 / 怪 1
local dw = def.DEFAULT.aoi_type_weights
check(dw.troop == 5 and dw.castle == 4 and dw.monster == 1 and dw.res == 0,
    "默认权重 部队:主堡:怪 = 5:4:1", string.format("troop=%s castle=%s monster=%s res=%s",
        tostring(dw.troop), tostring(dw.castle), tostring(dw.monster), tostring(dw.res)))

-- 抽样验证默认权重(按类型组加权:先抽类型,再在类型内均匀随机)
local cnt_w = { troop = 0, castle = 0, monster = 0 }
local N = 500
for _ = 1, N do
    local it = aoi:pick(SCENE_ID, { types = { troop = true, castle = true, monster = true } })
    if it then cnt_w[it.cls] = (cnt_w[it.cls] or 0) + 1 end
end
check(cnt_w.troop > cnt_w.castle and cnt_w.castle > cnt_w.monster,
    "默认权重抽样:部队 > 主堡 > 怪",
    string.format("%d/%d/%d", cnt_w.troop, cnt_w.castle, cnt_w.monster))
check(math.abs(cnt_w.troop / N - 0.5) < 0.1 and math.abs(cnt_w.castle / N - 0.4) < 0.1,
    "抽样比例接近 5:4:1(±10%)",
    string.format("troop=%.2f castle=%.2f monster=%.2f",
        cnt_w.troop / N, cnt_w.castle / N, cnt_w.monster / N))

-- 半径过滤:半径 5 格内只有近处那只怪/主堡
local near = aoi:list(SCENE_ID, { x = 700, y = 300, radius = 5, types = { monster = true } })
check(#near == 1 and near[1].id == MONSTER_A, "半径 5 格内只剩近距离的怪", #near)

-- 冷却:把近处怪排除后只剩远处那只
local exclude = { [MONSTER_A] = os.time() + 60 }
t = aoi:pick(SCENE_ID, { types = { monster = true }, exclude = exclude })
check(t ~= nil and t.id == MONSTER_B, "冷却中的目标被跳过", t and t.id)

-- 全部在冷却:返回 nil
local all_cd = { [MONSTER_A] = os.time() + 60, [MONSTER_B] = os.time() + 60 }
local t2, r2 = aoi:pick(SCENE_ID, { types = { monster = true }, exclude = all_cd })
check(t2 == nil and r2 ~= nil, "候选全在冷却时返回 nil + 原因", r2)

----------------------------------------------------------------------
-- 6) 增量推送:add / update / remove
----------------------------------------------------------------------
print("==== 6. 增量推送 ====")
local NEW_BOSS = 5500000000000000099
push(sd, "syncAddSceneObj", {
    sceneId = SCENE_ID,
    sceneObj = { id = NEW_BOSS, type = 132, x = 740, y = 340, status = 1 },
})
check(aoi:count_by_class(SCENE_ID).boss == 2, "syncAddSceneObj 新增 BOSS")

push(sd, "syncUpdateSceneObj", {
    sceneId = SCENE_ID,
    sceneObj = { id = MONSTER_B, status = 120 },        -- 120 BATTLE,不可再攻
})
local list_after = aoi:list(SCENE_ID, { types = { monster = true } })
local seen_b = false
for _, it in ipairs(list_after) do if it.id == MONSTER_B then seen_b = true end end
check(seen_b == false, "syncUpdateSceneObj 把怪改成战斗中后不再可选")

push(sd, "syncRemoveSceneObj", { sceneId = SCENE_ID, id = MONSTER_A })
local ids2 = {}
for _, it in ipairs(aoi:list(SCENE_ID, { types = { monster = true } })) do ids2[it.id] = true end
check(ids2[MONSTER_A] == nil, "syncRemoveSceneObj 后对象被移除")

----------------------------------------------------------------------
-- 7) 换视角清空:begin_refresh 只留新区域
----------------------------------------------------------------------
print("==== 7. 换视角清空 ====")
local before = aoi:count_by_class(SCENE_ID).castle or 0
aoi:begin_refresh(SCENE_ID, 400, 400)
check(aoi:is_ready(SCENE_ID) == false, "换视角后重新进入等待")
check((aoi:count_by_class(SCENE_ID).castle or 0) == 0,
    "换视角后旧区域对象被清空(避免选到视野外目标)", before)

----------------------------------------------------------------------
-- 8) 与 scene_task 联动:setAoiPos 坐标编码 + step_attack_aoi
----------------------------------------------------------------------
print("==== 8. scene_task 联动 ====")
local sd8 = new_sync_data()
local ctx = scene.get(sd8)

-- 8.1 首次设视角(视角=主堡):auto 模式按 Python 老行为发 0/0
local proto, args = ctx:set_aoi_pos_first()
check(proto == "enterScene", "先 enterScene", proto)
ctx:on_response("enterScene", {}, 0)

proto, args = ctx:set_aoi_pos_first()
check(proto == "setAoiPos", "再 setAoiPos", proto)
check(args.x == 0 and args.y == 0, "视角=主堡时发 (0,0)(与改造前一致)", args.x .. "," .. args.y)
check(args.lod == 1 and args.sceneId == SCENE_ID, "携带 lod/sceneId", args.sceneId)
ctx:on_response("setAoiPos", {}, 0)
check(ctx.set_aoi == true, "set_aoi 置位")
check(ctx:get_aoi():is_ready(SCENE_ID) == false, "setAoiPos 后等推送(未就绪)")

-- 8.2 推送视野
push(sd8, "syncAoiUpdateData", {
    sceneId = SCENE_ID, isFirstEnter = true, isEnd = true,
    newSceneObjs = {
        { id = CASTLE_ID, type = 6, castle = { lv = 10 }, aid = AID,
          ownerId = UID, x = 700, y = 300, status = 1 },
        obj_monster(MONSTER_A, 702, 302, 3, 1),
        { id = ENEMY_CASTLE, type = 4, castle = { lv = 9 }, aid = AID_ENEMY,
          ownerId = UID_ENEMY, x = 715, y = 310, status = 1 },
    },
})
check(ctx:get_aoi():is_ready(SCENE_ID) == true, "推送 isEnd 后 scene 侧就绪")

-- 8.3 视野内选靶出征
proto, args = ctx:step_attack_aoi({ target_type = "monster" })
check(proto == "addTroop", "视野内选到怪后发 addTroop", proto)
check(args.targetId == MONSTER_A, "addTroop.targetId 为视野内目标", args.targetId)
check(type(args.targetX) == "number" and args.targetX == 702, "targetX 为 double 坐标", args.targetX)
check(args.isAutoBack == true, "携带 isAutoBack")
check(ctx.recent_targets[MONSTER_A] ~= nil, "目标进入冷却(防重复派兵)")

ctx:on_response("addTroop", { troopId = 91001 }, 0)

-- 8.3.1 部队还在外:本步不产包,返回 TROOP_BUSY。
-- 否则会白选一次靶(还占掉目标冷却),发出去的 addTroop 也不会生效
-- —— 这就是「第二次执行时部队停在大本营不动」的根因
local proto_busy, busy_args = ctx:step_attack_aoi({ target_type = "monster" })
check(proto_busy == nil and type(busy_args) == "table" and busy_args.err == "TROOP_BUSY",
    "部队在外时挡住派兵(不产包)", tostring(proto_busy) .. "/" .. tostring(busy_args and busy_args.err))
check(type(busy_args) == "table" and busy_args.troop_id == 91001,
    "TROOP_BUSY 指向本编队那支部队", busy_args and busy_args.troop_id)
local function count_keys(t)
    local n = 0
    for _ in pairs(t or {}) do n = n + 1 end
    return n
end
check(count_keys(ctx.recent_targets) == 1, "被挡时不会新增目标冷却", count_keys(ctx.recent_targets))

-- 模拟部队回城(syncRemoveSelfTroop)后继续验证换视角链路
-- 注意要用 on_troop_remove 而不是直接删表:闸门靠这条推送区分
-- 「回城了」和「只是走出视野(本地看不到)」,后者绝不能放行派兵
sd8:on_troop_remove({ id = 91001 })
check(ctx:block_if_troop_busy({ formation_id = 1 }) == nil, "部队回城后不再挡派兵")

-- 8.4 只剩冷却中的怪 + 敌国主堡:按权重会退到主堡
local prev_x, prev_y = ctx.aoi_center_x, ctx.aoi_center_y
proto, args = ctx:step_attack_aoi({ target_type = "monster", scan_radius = 0 })
check(proto == "setAoiPos", "视野内该类型已被打完:换视角重扫", proto)
check(args.x ~= 0 or args.y ~= 0, "换视角时发真实坐标(不再发 0/0)", args.x .. "," .. args.y)
check(args.x ~= prev_x or args.y ~= prev_y,
    "换视角落在新位置,不会原地重扫", string.format("%s,%s -> %s,%s", prev_x, prev_y, args.x, args.y))
check(ctx.stats.aoi_scan == 1, "换视角计数 +1", ctx.stats.aoi_scan)

-- 8.5 排队等推送时不产包
local proto5 = ctx:step_attack_aoi({ target_type = "monster" })
check(proto5 == nil, "换视角后未收到推送:本步不产请求(等 isEnd)", proto5)

----------------------------------------------------------------------
-- 9) 过滤对账(explain)+ 主堡/部队不放宽白名单 + sceneId 对齐
--    针对「视野里明明有敌对主堡和敌对部队,却只打怪」这类现象。
----------------------------------------------------------------------
print("==== 9. 过滤对账 / 状态黑名单 / sceneId 对齐 ====")

local REQ_SCENE   = SCENE_ID            -- 请求里用的 sceneId
local PUSH_SCENE  = 10119               -- 推送里带的 sceneId(故意与请求不同)
local E_CASTLE_ID = 5500000000000000101
local E_TROOP_ID  = 5500000000000000102

local sd9 = new_sync_data()
local aoi9 = aoi_mod.get(sd9)
aoi9:begin_refresh(REQ_SCENE, 700, 300)

-- 推送里带的是另一个 sceneId:数据会落到 PUSH_SCENE 这个桶
push(sd9, "syncAoiUpdateData", {
    sceneId = PUSH_SCENE, isFirstEnter = true, isEnd = true,
    newSceneObjs = {
        { id = CASTLE_ID, type = 6, castle = { lv = 10 }, aid = AID,
          ownerId = UID, x = 700, y = 300, status = 1 },
        { id = ALLY_CASTLE, type = 6, castle = { lv = 8 }, aid = AID,
          ownerId = UID_ALLY, x = 705, y = 305, status = 1 },
        -- 敌国主堡:status=134 DEFEND(旧白名单会把它静默剔掉)
        { id = E_CASTLE_ID, type = 4, castle = { lv = 9 }, aid = AID_ENEMY,
          ownerId = UID_ENEMY, x = 715, y = 310, status = 134 },
        -- 敌方部队:status=140 BACK_CASTLE 回城中(旧白名单同样会剔)
        { id = E_TROOP_ID, type = 3, troop = { status = 140 }, aid = AID_ENEMY,
          ownerId = UID_ENEMY, x = 718, y = 312, status = 140 },
        obj_monster(MONSTER_A, 702, 302, 3, 1),
    },
})

-- 9.1 sceneId 对齐:请求用 REQ_SCENE 也要能看到落在 PUSH_SCENE 里的数据
check(aoi9:is_ready(REQ_SCENE) == true, "推送 sceneId 与请求不同:仍判就绪(自动对齐)")
local cnt9 = aoi9:count_by_class(REQ_SCENE)
check(cnt9.castle == 3 and cnt9.troop == 1 and cnt9.monster == 1,
    "按请求 sceneId 也能读到分类计数",
    table.concat({ "castle=" .. tostring(cnt9.castle), "troop=" .. tostring(cnt9.troop),
        "monster=" .. tostring(cnt9.monster) }, " "))

-- 9.2 视为主堡/部队放宽后:敌对主堡(134)、敌对部队(140)都能选
local t9, r9 = aoi9:pick(REQ_SCENE, { types = { castle = true } })
check(t9 ~= nil and t9.id == E_CASTLE_ID, "敌对主堡 status=134 可选(不再被白名单剔掉)",
    t9 and t9.id or r9)
t9, r9 = aoi9:pick(REQ_SCENE, { types = { troop = true } })
check(t9 ~= nil and t9.id == E_TROOP_ID, "敌对部队 status=140 可选", t9 and t9.id or r9)

-- 9.3 明确不可打的状态仍然挡住
push(sd9, "syncUpdateSceneObj", {
    sceneId = PUSH_SCENE,
    sceneObj = { id = E_TROOP_ID, status = 300 },   -- 300 DISAPPEAR
})
t9, r9 = aoi9:pick(REQ_SCENE, { types = { troop = true } })
check(t9 == nil, "status=300 消失中:不再作为候选", t9 and t9.id or r9)

-- 9.4 explain 对账:自己/同盟被剔除的条数要能对上
local ex = aoi9:explain(REQ_SCENE, { types = { monster = true, castle = true, troop = true } })
check(ex.total == 5, "explain 收到 5 个对象", ex.total)
check(ex.scene == PUSH_SCENE, "explain 报告对齐后的真实 sceneId", ex.scene)
check((ex.drop.self or 0) == 1, "explain:自己 1 个被剔除", ex.drop.self)
check((ex.drop.ally or 0) == 1, "explain:同盟主堡 1 个被剔除", ex.drop.ally)
check((ex.drop.status or 0) == 1, "explain:status=300 的部队被剔除", ex.drop.status)
check((ex.ok.castle or 0) == 1 and (ex.ok.monster or 0) == 1,
    "explain:可选里有敌国主堡 + 怪",
    string.format("castle=%s monster=%s", tostring(ex.ok.castle), tostring(ex.ok.monster)))
check(type(aoi9:explain_line(REQ_SCENE, {})) == "string", "explain_line 出字符串")

print(string.format("\n==== 结果: PASS %d / FAIL %d ====", pass, fail))
if fail > 0 then os.exit(1) end
