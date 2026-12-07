-- test_find_attack_monster 流程驱动器的离线回归测试(不连服务器)
--
-- 目的:
--   1) 用合成回包驱动 game_bw/test/test_find_attack_monster.lua 里的 Driver,
--      断言「进场景 -> 设置AOI -> 搜怪 -> 出征」的协议顺序与状态推进正确;
--   2) 把 Driver 真实产出的每个请求用 c2s.sproto 编码一遍,
--      确认单账号联调实际要发出去的报文形状合法(避免真机跑起来才发现编码失败);
--   3) 覆盖两条异常分支:findSceneObj 搜不到(重试)、addTroop 行军队列满 502(重试)。
--
-- 运行(必须在 wrk_tcp 目录,且 Lua53.dll 在 PATH):
--   set PATH=E:\LuaYaCe\wrk_tcp;%PATH%
--   E:\LuaYaCe\luarocks\bin\lua.exe game_bw\test\test_find_attack_monster_offline.lua

package.path = "lualib/?.lua;lualib/?/init.lua;game_bw/?.lua;game_bw/?/init.lua;" .. package.path
package.cpath = "lualib/?.dll;luaclib/?.dll;" .. package.cpath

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

-- wrk 全局:Driver:finish 会调用 report_done,离线用桩记录调用次数
local reported = 0
wrk = { report_done = function() reported = reported + 1 end }

local mod      = require "test.test_find_attack_monster"
local sync_mod = require "sync.sync_data"
local scene    = require "scene.scene_task"
local def      = require "scene.scene_def"

-- 统一构造入口:把轮数先钉成 1。
-- attack_times 已挪到 test_const.lua(默认 4),不钉住的话下面这些单轮用例
-- 都会停在「等第 1/4 轮回城」的 waitHome 阶段跑不完。
-- 多轮用例(14/15)在构造后自己覆盖 max_attack。
local function new_driver(client)
    local drv = mod.Driver.new(client)
    drv.max_attack = 1
    return drv
end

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
-- c2s.sproto 编码器:验证 Driver 产出的报文能真正编码
----------------------------------------------------------------------
local loader = require "protocol.proto"
loader.register(1, "c2s")
local pb = loader.load(1)
local req = pb:host("package"):attach(pb)

----------------------------------------------------------------------
-- 构造一份与服务端解码形状一致的登录同步数据
----------------------------------------------------------------------
local function new_sync_data()
    local sd = sync_mod.new()
    local now = os.time()
    sd:handle_sync_login_data({
        serverTime = now,
        serverOpenTime = now - 86400 * 12,                 -- 开服第 13 天
        world = {
            castleX = 700,
            castleY = 300,
            -- *ComIntInt() 是 sproto map: { [sceneId] = sceneCfgId }
            scenes = { [35338588258304] = 10119 },
        },
        -- *ComArmyIdAndNum() map: { [兵种id] = 数量 }
        army = { [230011] = 8000, [230021] = 5000, [230031] = 3000 },
        -- *ComHero(heroCfgId) 带主键数组
        hero = {
            [63503] = { heroCfgId = 63503, lv = 50 },
            [63502] = { heroCfgId = 63502, lv = 40 },
            [63501] = { heroCfgId = 63501, lv = 30 },
        },
        -- *ComBuild(id)
        city = { [1001] = { id = 1001, buildCfgId = 100, lv = 8 } },
        -- *ComIntInt() map: { [怪等级] = 击杀数 }
        lordKillNormalMonsterStat = { [1] = 10, [2] = 3 },
    })
    return sd
end

local function new_fake_client(sd)
    return {
        sync_data = sd,
        uid = 4000123,
        status = 6,                          -- STATE_IDLE
        login_web_data = { account = "A001" },
    }
end

----------------------------------------------------------------------
-- 用一个回包脚本驱动 Driver,返回实际发出的协议序列
-- responder(proto, args, n) -> result, err
----------------------------------------------------------------------
-- mode: 显式指定链路("find"/"aoi");缺省 find —— Driver 的缺省模式已改为 aoi,
--       这里的旧用例是 find 链路的回归,必须显式钉住,否则会被缺省值带跑。
local function run_driver(responder, max_steps, mode, observe_secs, battle_push)
    local sd = new_sync_data()
    local fake = new_fake_client(sd)
    local drv = new_driver(fake)
    drv.mode = mode or "find"
    -- 观察窗口默认 0 = 派兵后立刻进收尾校验。
    -- 真机默认是 90s(要跟到部队抵达目标),离线跑没意义也会耗步数,
    -- 需要验证「到达判定」的用例显式传一个正数。
    drv.observe_secs = observe_secs or 0
    -- 单轮用例固定打 1 轮:attack_times 现在由 test_const.lua 提供(默认 4),
    -- 不钉住的话这些老用例会停在「等第 1/4 轮回城」而跑不完。
    -- 多轮场景(用例 14/15)自己赋值。
    drv.max_attack = 1
    drv.min_dist = 0                         -- 离线用的是合成坐标,不受「太近不选」限制
    drv:set_account("A001")

    local protos = {}
    local guard = 0
    while not drv.finished and guard < (max_steps or 20) do
        guard = guard + 1
        drv.not_before = 0               -- 离线不等退避/观察窗口
        local proto, args = drv:next_request(sd)
        if proto then
            protos[#protos + 1] = proto

            local n = #protos
            local ok_enc, packed = pcall(req, proto, args, n, 0)
            check(ok_enc and type(packed) == "string" and #packed > 0,
                string.format("req#%d %s 可编码(%s bytes)", n, proto,
                    ok_enc and tostring(#packed) or "nil"), packed)

            local result, err = responder(proto, args, n)
            drv:record_response(proto, result, err)
        elseif not drv.finished then
            break                        -- 既没产出也没结束 = 卡住
        end
    end
    return drv, protos, sd
end

----------------------------------------------------------------------
-- 1) 正常路径:进场景 -> 设AOI -> 搜怪 -> 出征
----------------------------------------------------------------------
print("==== 1. 正常路径 ====")
local reported_before = reported
local drv1, protos1, sd1 = run_driver(function(proto)
    if proto == "findSceneObj" then
        return { objs = {
            { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
        } }, 0
    elseif proto == "addTroop" then
        return { troopId = 90001 }, 0
    end
    return {}, 0
end, nil, "find", 0, true)

local expect1 = { "enterScene", "setAoiPos", "findSceneObj", "addTroop" }
local same = (#protos1 == #expect1)
for i = 1, #expect1 do
    if protos1[i] ~= expect1[i] then same = false end
end
check(same, "协议顺序 enterScene -> setAoiPos -> findSceneObj -> addTroop",
    table.concat(protos1, ","))
check(drv1.ok == true, "流程判定 PASS", drv1.ok)
check(drv1.attack_done == 1, "出征计数 1", drv1.attack_done)
check(reported == reported_before + 1, "结束时调用 wrk.report_done(提前结束)")

local ctx1 = scene.get(sd1)
check(ctx1 and ctx1.enter_scene == true, "scene 状态:enter_scene=true")
check(ctx1 and ctx1.set_aoi == true, "scene 状态:set_aoi=true")
check(ctx1 and ctx1.scenes == 35338588258304, "scene 状态:场景 id 取自 world.scenes",
    ctx1 and ctx1.scenes)
check(ctx1 and (ctx1.stats.attack or 0) == 1, "scene 统计:attack=1",
    ctx1 and ctx1.stats.attack)

----------------------------------------------------------------------
-- 2) 异常分支:搜不到怪(532)后重试
----------------------------------------------------------------------
print("==== 2. 搜怪重试(532) ====")
local find_calls = 0
local drv2, protos2 = run_driver(function(proto)
    if proto == "findSceneObj" then
        find_calls = find_calls + 1
        if find_calls == 1 then
            return nil, def.ERR.CAN_NOT_FIND_OBJ      -- 第一次搜不到
        end
        return { objs = { { id = 70001, x = 610.5, y = 320.5, type = 131, configId = 10001, status = 1 } } }, 0
    elseif proto == "addTroop" then
        return { troopId = 90002 }, 0
    end
    return {}, 0
end, nil, "find", 0, true)
check(find_calls == 2, "搜怪失败后重新搜索(共 2 次)", find_calls)
check(drv2.ok == true, "重试后流程仍 PASS", drv2.ok)
check(#protos2 == 5 and protos2[3] == "findSceneObj" and protos2[4] == "findSceneObj",
    "序列含两次 findSceneObj", table.concat(protos2, ","))

----------------------------------------------------------------------
-- 3) 异常分支:行军队列已满(502)后重试
----------------------------------------------------------------------
print("==== 3. 队列满重试(502) ====")
local add_calls = 0
local drv3, protos3 = run_driver(function(proto)
    if proto == "findSceneObj" then
        return { objs = { { id = 70002, x = 620.5, y = 330.5, type = 131, configId = 10001, status = 1 } } }, 0
    elseif proto == "addTroop" then
        add_calls = add_calls + 1
        if add_calls == 1 then
            return nil, def.ERR.TROOP_MAX_QUEUE       -- 第一次队列满
        end
        return { troopId = 90003 }, 0
    end
    return {}, 0
end)
check(add_calls == 2, "队列满后重新出征(共 2 次)", add_calls)
check(drv3.ok == true, "队列释放后流程 PASS", drv3.ok)

----------------------------------------------------------------------
-- 4) 超时看护:未收到同步数据时不产出请求
----------------------------------------------------------------------
print("==== 4. 同步未就绪 ====")
local sd4 = sync_mod.new()                       -- 空数据:world.scenes 为空
local fake4 = new_fake_client(sd4)
local drv4 = new_driver(fake4)
local proto4 = drv4:next_request(sd4)
check(proto4 == nil, "world.scenes 为空时不发请求", proto4)
check(drv4.finished == false, "未到超时前不判失败")
drv4.sync_deadline = os.time() - 1
drv4:next_request(sd4)
check(drv4.finished == true and drv4.ok == false, "超过同步等待上限判 FAIL")

----------------------------------------------------------------------
-- 5) AOI 模式:setAoiPos -> 服务器推 syncAoiUpdateData -> 视野内选靶 -> addTroop
--    这一步验证 Driver 的 aoi 阶段机(不等推送不产包、推送到达后才选靶)
----------------------------------------------------------------------
print("==== 5. AOI 模式:视野内选靶 ====")
local sd5 = new_sync_data()
sd5.lord.uid = 4000123                    -- 与 fake client 的 uid 一致(排除自己)
sd5.alliance.aid = 100                    -- 自己联盟 id(排除同盟)
sd5.world.castleSceneObjId = 1            -- 自己主堡的对象 id

local drv5 = new_driver(new_fake_client(sd5))
drv5:set_account("A001")
drv5.mode = "aoi"
drv5.observe_secs = 0                     -- 观察窗口立即到期(离线只验协议序列)
drv5.min_dist = 0                         -- 合成坐标很近,不适用「太近不选」
drv5.target_type = "monster"              -- 固定只打怪,断言更确定

local protos5 = {}
local guard5 = 0
while not drv5.finished and guard5 < 12 do
    guard5 = guard5 + 1
    drv5.not_before = 0
    local proto, args = drv5:next_request(sd5)
    if proto then
        protos5[#protos5 + 1] = proto
        local result, err = {}, 0

        if proto == "setAoiPos" then
            -- 模拟服务器把视野对象推下来:自己主堡 / 同盟主堡 / 敌国部队 / 中立怪
            sd5.push_handler:controller("syncAoiUpdateData", {
                sceneId = 35338588258304, isFirstEnter = true, isEnd = true,
                newSceneObjs = {
                    { id = 1, type = 6, castle = {}, aid = 100, ownerId = 4000123, x = 700, y = 300 },
                    { id = 2, type = 6, castle = {}, aid = 100, ownerId = 4000888, x = 705, y = 305 },
                    { id = 3, type = 3, troop = {}, aid = 200, ownerId = 4000999, x = 715, y = 310 },
                    { id = 4, type = 131, configId = 10003, x = 702, y = 302, status = 1, ownerId = 0 },
                },
            })
            result = {}
        elseif proto == "addTroop" then
            result = { troopId = 95001 }
            sd5:on_troop_enter_battle({ id = 95001 })   -- 真机:打起来必然有这条推送
        end

        local n = #protos5
        local ok_enc, packed = pcall(req, proto, args, n, 0)
        check(ok_enc and type(packed) == "string" and #packed > 0,
            string.format("aoi req#%d %s 可编码(%s bytes)", n, proto,
                ok_enc and tostring(#packed) or "nil"), packed)

        drv5:record_response(proto, result, err)
    end
end

check(drv5.ok == true, "AOI 模式流程 PASS", drv5.ok)
local expect5 = { "enterScene", "setAoiPos", "addTroop" }
local same5 = (#protos5 == #expect5)
for i = 1, #expect5 do
    if protos5[i] ~= expect5[i] then same5 = false end
end
check(same5, "协议顺序 enterScene -> setAoiPos -> addTroop(中间等推送不产包)",
    table.concat(protos5, ","))

local ctx5 = scene.get(sd5)
check(ctx5 and ctx5.recent_targets[4] ~= nil, "目标是视野内的中立怪(id=4),自己/同盟已被排除",
    ctx5 and ctx5.recent_targets and next(ctx5.recent_targets))

----------------------------------------------------------------------
-- 6) 575 分支:上一次出征的部队没回城 -> 服务器拒派 -> 等回城后重试成功
--    这就是「第二次执行时部队从主堡出发后停在主堡不动」那个 bug 的回归
----------------------------------------------------------------------
print("==== 6. 575 等回城后重试 ====")
local sd6 = new_sync_data()
sd6.lord.uid = 4000123
sd6.alliance.aid = 100
sd6.world.castleSceneObjId = 1

local drv6 = new_driver(new_fake_client(sd6))
drv6:set_account("A001")
drv6.mode = "aoi"
drv6.observe_secs = 0                     -- 观察窗口立即到期
drv6.min_dist = 0                         -- 合成坐标很近,不适用「太近不选」
drv6.target_type = "monster"

local protos6, add6, targets6 = {}, 0, {}
local guard6 = 0
while not drv6.finished and guard6 < 14 do
    guard6 = guard6 + 1
    drv6.not_before = 0
    drv6.troop_wait_until = 0          -- 离线不等「等回城」的盲等窗口
    local proto, args = drv6:next_request(sd6)
    if proto then
        protos6[#protos6 + 1] = proto
        local result, err = {}, 0

        if proto == "setAoiPos" then
            sd6.push_handler:controller("syncAoiUpdateData", {
                sceneId = 35338588258304, isFirstEnter = true, isEnd = true,
                newSceneObjs = {
                    { id = 1, type = 6, castle = {}, aid = 100, ownerId = 4000123, x = 700, y = 300 },
                    { id = 4, type = 131, configId = 10003, x = 702, y = 302, status = 1, ownerId = 0 },
                },
            })
        elseif proto == "addTroop" then
            add6 = add6 + 1
            targets6[add6] = args and args.targetId
            if add6 == 1 then
                result, err = nil, def.ERR.TROOP_BUSY_575     -- 第一次:部队还在外
            else
                result = { troopId = 95002 }
                sd6:on_troop_enter_battle({ id = 95002 })
            end
        end

        local n = #protos6
        local ok_enc, packed = pcall(req, proto, args, n, 0)
        check(ok_enc and type(packed) == "string" and #packed > 0,
            string.format("575 req#%d %s 可编码(%s bytes)", n, proto,
                ok_enc and tostring(#packed) or "nil"), packed)

        drv6:record_response(proto, result, err)
    end
end

check(add6 == 2, "575 后重试派兵(共 2 次)", add6)
check(drv6.ok == true, "等回城后流程仍 PASS", drv6.ok)
check(drv6.attack_done == 1, "只记一次成功出征", drv6.attack_done)
check(targets6[2] == targets6[1], "重试用的是同一个目标(575 不消耗目标)",
    tostring(targets6[1]) .. " vs " .. tostring(targets6[2]))
local expect6 = { "enterScene", "setAoiPos", "addTroop", "addTroop" }
local same6 = (#protos6 == #expect6)
for i = 1, #expect6 do
    if protos6[i] ~= expect6[i] then same6 = false end
end
check(same6, "等回城期间不产请求,回来后重发 addTroop", table.concat(protos6, ","))

print("==== 7. 部队进入战斗 = 正常结束(不召回) ====")
-- 回归锁定:部队走到目标旁进入战斗(status=120)时,流程应当直接 PASS,
-- 不能再发 setTroopTarget 把它拉回主堡 —— 那正是「到达后停住不打」的成因。
local sd7 = new_sync_data()
local drv7 = new_driver(new_fake_client(sd7))
drv7:set_account("A001")
drv7.mode = "find"
drv7.observe_secs = 30                   -- 有观察窗口,靠「进战斗」提前结束
-- 派兵瞬间部队还在远处(记进 dispatch.pos),之后才「走到」目标旁
drv7.aoi_troop_pos = function() return 560, 260, 110 end
local protos7 = {}
local guard7 = 0
while not drv7.finished and guard7 < 14 do
    guard7 = guard7 + 1
    drv7.not_before = 0
    local proto, args = drv7:next_request(sd7)
    if proto then
        protos7[#protos7 + 1] = proto
        if proto == "findSceneObj" then
            drv7:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv7:record_response(proto, { troopId = 96001 }, 0)
            -- 派兵后:部队走到目标点并进入战斗
            drv7.aoi_troop_pos = function() return 600.5, 300.25, 120 end
        else
            drv7:record_response(proto, {}, 0)
        end
    end
end

local called_recover7 = false
for _, p in ipairs(protos7) do
    if p == "setTroopTarget" then called_recover7 = true end
end
check(drv7.ok == true, "进入战斗后流程 PASS", drv7.ok)
check(not called_recover7, "进入战斗后不再发 setTroopTarget(不打断攻击)")

print("==== 7b. 到目标旁但没开战 = 补发 setTroopTarget 锁定 ====")
-- 真机现象:addTroop 带 targetId 只让部队行军到 3~5 格外驻扎(status=130),
-- 从不进战斗。这时要靠 setTroopTarget(targetId) 补一次「设置部队目标」。
local sd7b = new_sync_data()
local drv7b = new_driver(new_fake_client(sd7b))
drv7b:set_account("A001")
drv7b.mode = "find"
drv7b.observe_secs = 0                   -- 观察窗口立即到期,只看「有没有补发锁定」
drv7b.lock_delay = 0                     -- 离线不等「派兵后 3 秒」
drv7b.lock_enabled = true                -- 锁定默认关闭,这条用例专门验证它
drv7b.observe_extended = true            -- 离线不等「延长观察 30s」
drv7b.aoi_troop_pos = function() return 560, 260, 110 end
local protos7b = {}
local guard7b = 0
while not drv7b.finished and guard7b < 14 do
    guard7b = guard7b + 1
    drv7b.not_before = 0
    local proto, args = drv7b:next_request(sd7b)
    if proto then
        protos7b[#protos7b + 1] = proto
        if proto == "findSceneObj" then
            drv7b:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv7b:record_response(proto, { troopId = 96003 }, 0)
            -- 到了目标旁却停在驻扎态,没有进战斗
            drv7b.aoi_troop_pos = function() return 598.0, 297.5, 130 end
        else
            drv7b:record_response(proto, {}, 0)
        end
    end
end

local lock_args = nil
for _, p in ipairs(protos7b) do
    if p == "setTroopTarget" then lock_args = true end
end
check(lock_args == true, "到达目标旁未开战时补发 setTroopTarget 锁定目标")
check(drv7b.ok == true, "锁定后流程仍能正常收尾", drv7b.ok)

print("==== 8. 远处静止(出视野)不判卡死 ====")
-- 回归锁定:部队在远离主堡的地方坐标不动时,不能判卡死。
-- 现实原因:走出 AOI 视野后服务器不再推坐标,坐标会一直「冻结」在原处。
local sd8 = new_sync_data()
local drv8 = new_driver(new_fake_client(sd8))
drv8:set_account("A001")
drv8.mode = "find"
drv8.observe_secs = 0                    -- 观察窗口立即到期,直接进收尾校验
drv8.observe_extended = true             -- 离线不等「延长观察 30s」
-- 保证派兵瞬间记下的坐标就是「远处静止」的那个点
drv8.aoi_troop_pos = function() return 760, 430, 110 end
local protos8 = {}
local guard8 = 0
while not drv8.finished and guard8 < 14 do
    guard8 = guard8 + 1
    drv8.not_before = 0
    local proto = drv8:next_request(sd8)
    if proto then
        protos8[#protos8 + 1] = proto
        if proto == "findSceneObj" then
            drv8:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv8:record_response(proto, { troopId = 96002 }, 0)
        else
            drv8:record_response(proto, {}, 0)
        end
    end
end

local called_recover8 = false
for _, p in ipairs(protos8) do
    if p == "setTroopTarget" then called_recover8 = true end
end
check(drv8.ok == true, "远处静止时不判卡死,流程仍 PASS", drv8.ok)
check(not called_recover8, "远处静止不会触发 setTroopTarget 召回")

print("==== 9. 靠近后后退调整站位 → 开打(正常交战准备) ====")
-- 真机行为(用户确认):目标离自家主堡很近时,部队会「到达目标 → 向后退若干格 → 进战斗」。
-- 后退既不是卡死也不是折返,绝不能召回,必须等进战斗推送才算 PASS。
local sd9 = new_sync_data()
local drv9 = new_driver(new_fake_client(sd9))
drv9:set_account("A001")
drv9.mode = "find"
drv9.min_dist = 0                          -- 允许近目标(本用例就是要近)
drv9.observe_secs = 60
drv9.lock_enabled = false                  -- 默认行为:不补发锁定
local pos9 = { x = 560, y = 260 }          -- 派兵瞬间在远处
drv9.aoi_troop_pos = function() return pos9.x, pos9.y, 110 end

local protos9 = {}
local dispatched9 = false
local after9 = 0
local guard9 = 0
while not drv9.finished and guard9 < 40 do
    guard9 = guard9 + 1
    drv9.not_before = 0
    local proto = drv9:next_request(sd9)
    if proto then
        protos9[#protos9 + 1] = proto
        if proto == "findSceneObj" then
            drv9:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv9:record_response(proto, { troopId = 96005 }, 0)
            dispatched9 = true
            pos9 = { x = 600.5, y = 300.25 }         -- ① 到达目标旁
        else
            drv9:record_response(proto, {}, 0)
        end
    elseif dispatched9 then
        after9 = after9 + 1
        if after9 == 1 then
            pos9 = { x = 597.0, y = 297.0 }          -- ② 向后退 4 格调整站位
        elseif after9 == 2 then
            pos9 = { x = 595.0, y = 295.0 }          -- ③ 继续后退
        elseif after9 == 3 then
            sd9:on_troop_enter_battle({ id = 96005 }) -- ④ 进战斗
        end
    end
end

local called_target9 = false
for _, p in ipairs(protos9) do
    if p == "setTroopTarget" then called_target9 = true end
end
check(drv9.ok == true, "靠近后后退再开打:流程 PASS", drv9.ok)
check(not called_target9, "后退不会被当成卡死/折返而召回部队")
check((sd9.battle_count or 0) >= 1, "确实收到了进战斗推送", sd9.battle_count)

print("==== 10. 没进战斗推送,但目标被打回城 → 判定攻击生效 ====")
-- 真机证据:部队贴到目标 1.6 格后,目标 troop 的 status 从 130 跳到 140(回城)、
-- 坐标也跑了,但全程没有 syncTroopEnterBattle 推送。若只认推送,会把「打赢了」
-- 判成「没打」并去召回部队。
local sd10 = new_sync_data()
local drv10 = new_driver(new_fake_client(sd10))
drv10:set_account("A001")
drv10.mode = "find"
drv10.observe_secs = 60
drv10.lock_enabled = false
-- 部队就贴在目标旁(贴身接战,不会再有位移)
drv10.aoi_troop_pos = function() return 600.5, 300.25, 130 end
local tgt10 = { cls = "troop", type = 102, x = 600.5, y = 300.25, status = 130 }
drv10.aoi_obj = function() return tgt10 end

local protos10 = {}
local after10 = 0
local guard10 = 0
while not drv10.finished and guard10 < 30 do
    guard10 = guard10 + 1
    drv10.not_before = 0
    local proto = drv10:next_request(sd10)
    if proto then
        protos10[#protos10 + 1] = proto
        if proto == "findSceneObj" then
            drv10:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv10:record_response(proto, { troopId = 96006 }, 0)
        else
            drv10:record_response(proto, {}, 0)
        end
    else
        after10 = after10 + 1
        if after10 == 2 then
            tgt10.status = 140                 -- 目标开始回城
            tgt10.x, tgt10.y = 560.0, 260.0    -- 并被赶走
        end
    end
end

local called_recall10 = false
for _, p in ipairs(protos10) do
    if p == "setTroopTarget" then called_recall10 = true end
end
check(drv10.ok == true, "目标被打回城时判定攻击生效(PASS)", drv10.ok)
check(not called_recall10, "不会因为「没收到进战斗推送」就召回部队")

print("==== 11. 打不过敌方部队(敌方全程不动)+ EnterBattle 推送 → 判定开战 ====")
-- 用户实测的两种真实情况:
--   ① 打不过:敌方部队一步不动,我方打完自己返回
--   ② 打赢:  敌方部队才回城,我方再返回
-- 两种都真的打了 —— 只看「目标有没有变化」会把①误判成「没开战」,
-- 所以开战必须认服务端推送(syncTroopEnterBattle / syncTroopLeaveBattle)。
local BIG_TROOP_ID = 1837468654524956673   -- 64 位 id:顺带验证战斗事件表的键不丢精度
local sd11 = new_sync_data()
local drv11 = new_driver(new_fake_client(sd11))
drv11:set_account("A001")
drv11.mode = "find"
drv11.observe_secs = 0
drv11.observe_extended = true
drv11.aoi_troop_pos = function() return 600.5, 300.25, 130 end
-- 敌方部队:全程 status=130、坐标不动(我们没打过它,它也没追我们)
local enemy11 = { cls = "troop", type = 102, x = 600.5, y = 300.25, status = 130 }
drv11.aoi_obj = function() return enemy11 end

local protos11 = {}
local guard11 = 0
while not drv11.finished and guard11 < 20 do
    guard11 = guard11 + 1
    drv11.not_before = 0
    local proto = drv11:next_request(sd11)
    if proto then
        protos11[#protos11 + 1] = proto
        if proto == "findSceneObj" then
            drv11:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv11:record_response(proto, { troopId = BIG_TROOP_ID }, 0)
            sd11:on_troop_enter_battle({ id = BIG_TROOP_ID })   -- 进战斗(打不过也会进)
            sd11:on_troop_leave_battle({ id = BIG_TROOP_ID })   -- 战斗结束,我方返回
        else
            drv11:record_response(proto, {}, 0)
        end
    end
end

local called_recall11 = false
for _, p in ipairs(protos11) do
    if p == "setTroopTarget" then called_recall11 = true end
end
check(drv11.ok == true, "敌方部队不动时仍按 EnterBattle 判定开战(PASS)", drv11.ok)
check(drv11.battle_ok == true, "开战结论来自服务端推送")
check(not called_recall11, "有战斗推送时绝不召回部队")
local rec11 = sd11:get_troop_battle(BIG_TROOP_ID)
check(rec11 ~= nil, "64 位部队 id 能正确取到战斗事件")
check(rec11 and (rec11.enters or 0) == 1, "记录到 syncTroopEnterBattle", rec11 and rec11.enters)
check(rec11 and (rec11.leaves or 0) == 1, "记录到 syncTroopLeaveBattle", rec11 and rec11.leaves)

print("==== 12. 只有 syncTroopBattleResult(isWin=0 打输)也能判定开战 ====")
local sd12 = new_sync_data()
local drv12 = new_driver(new_fake_client(sd12))
drv12:set_account("A001")
drv12.mode = "find"
drv12.observe_secs = 0
drv12.observe_extended = true
drv12.aoi_troop_pos = function() return 600.5, 300.25, 130 end
local enemy12 = { cls = "troop", type = 102, x = 600.5, y = 300.25, status = 130 }
drv12.aoi_obj = function() return enemy12 end

local guard12 = 0
while not drv12.finished and guard12 < 20 do
    guard12 = guard12 + 1
    drv12.not_before = 0
    local proto = drv12:next_request(sd12)
    if proto then
        if proto == "findSceneObj" then
            drv12:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv12:record_response(proto, { troopId = 96008 }, 0)
            -- 只有战斗结果推送:isWin=0 表示我们打输了,敌方不动
            sd12:on_troop_battle_result({ id = 96008, isWin = 0, isAttacker = true })
        else
            drv12:record_response(proto, {}, 0)
        end
    end
end
check(drv12.ok == true, "打输时按 syncTroopBattleResult 判定开战(PASS)", drv12.ok)
check(drv12.battle_ok == true, "打输也算开战(结果来自推送)")

print("==== 13. 目标可见、部队贴住、无任何战斗推送 → 判定没有开战 ====")
-- 反方向的回归:不能因为「目标没变化」就放宽成 PASS,也不能把「没开战」当成卡死去召回。
local sd13 = new_sync_data()
local drv13 = new_driver(new_fake_client(sd13))
drv13:set_account("A001")
drv13.mode = "find"
drv13.observe_secs = 0
drv13.observe_extended = true
drv13.aoi_troop_pos = function() return 600.5, 300.25, 130 end
local enemy13 = { cls = "troop", type = 102, x = 600.5, y = 300.25, status = 130 }
drv13.aoi_obj = function() return enemy13 end

local protos13 = {}
local guard13 = 0
while not drv13.finished and guard13 < 20 do
    guard13 = guard13 + 1
    drv13.not_before = 0
    local proto = drv13:next_request(sd13)
    if proto then
        protos13[#protos13 + 1] = proto
        if proto == "findSceneObj" then
            drv13:record_response(proto, { objs = {
                { id = 51234567890, x = 600.5, y = 300.25, type = 131, configId = 10001, status = 1 },
            } }, 0)
        elseif proto == "addTroop" then
            drv13:record_response(proto, { troopId = 96009 }, 0)
        else
            drv13:record_response(proto, {}, 0)
        end
    end
end
local called_recall13 = false
for _, p in ipairs(protos13) do
    if p == "setTroopTarget" then called_recall13 = true end
end
check(drv13.ok == false, "目标可见却毫无战斗证据 → 判未开战(FAIL)", drv13.ok)
check(tostring(drv13.reason):find("没有开战", 1, true) ~= nil,
    "失败原因明确指出没有开战", drv13.reason)
check(not called_recall13, "「没开战」不当作卡死,不召回部队")

print("==== 14. 多轮出征:每轮打完等部队回城,再打下一轮 ====")
-- 需求:出征轮数=3 时,每轮打完都要等这支部队回到主堡,再重新选靶打下一轮,
--       打满 3 轮才结束;部队没回来之前绝不能接着派(否则服务器回 575 / 复用旧部队)。
local sd14 = new_sync_data()
sd14.lord.uid = 4000123
sd14.alliance.aid = 100
sd14.world.castleSceneObjId = 1

local drv14 = new_driver(new_fake_client(sd14))
drv14:set_account("A001")
drv14.mode = "aoi"
drv14.observe_secs = 0
drv14.min_dist = 0
drv14.target_type = "monster"
drv14.max_attack = 3                  -- 打 3 轮
drv14.home_grace = 0                  -- 离线不真等 8s
drv14.home_wait_secs = 60

local protos14, adds14 = {}, 0
local troop14
local wait_ticks, bad_early = 0, nil
local guard14 = 0
while not drv14.finished and guard14 < 40 do
    guard14 = guard14 + 1
    drv14.not_before = 0
    local proto, args = drv14:next_request(sd14)
    if proto then
        protos14[#protos14 + 1] = proto
        local result, err = {}, 0
        if proto == "setAoiPos" then
            -- 5 只怪:每轮消耗一只(同目标有 60s 冷却,不能靠同一只怪连打 3 轮)
            sd14.push_handler:controller("syncAoiUpdateData", {
                sceneId = 35338588258304, isFirstEnter = true, isEnd = true,
                newSceneObjs = {
                    { id = 1, type = 6, castle = {}, aid = 100, ownerId = 4000123, x = 700, y = 300 },
                    { id = 4, type = 131, configId = 10003, x = 702, y = 302, status = 1, ownerId = 0 },
                    { id = 5, type = 131, configId = 10004, x = 706, y = 306, status = 1, ownerId = 0 },
                    { id = 6, type = 131, configId = 10005, x = 710, y = 310, status = 1, ownerId = 0 },
                    { id = 7, type = 131, configId = 10006, x = 714, y = 314, status = 1, ownerId = 0 },
                    { id = 8, type = 131, configId = 10007, x = 718, y = 318, status = 1, ownerId = 0 },
                },
            })
        elseif proto == "addTroop" then
            adds14 = adds14 + 1
            troop14 = 97000 + adds14
            result = { troopId = troop14 }
            -- 出征:按「行军中」登记 ComTroop,并补一条进战斗推送(最后一轮靠它判开战)
            sd14.troops[troop14] = { curX = 715, curY = 310, moving = true }
            sd14:on_troop_enter_battle({ id = troop14 })
        end
        drv14:record_response(proto, result, err)
    else
        if drv14.stage == "waitHome" then
            wait_ticks = wait_ticks + 1
            -- 等回城期间再派兵 = 回到了「第二次卡主堡」那个老 bug
            if adds14 ~= (drv14.round or 0) then
                bad_early = string.format("等回城期间又派了兵:adds=%d round=%d",
                    adds14, drv14.round)
            end
            -- 模拟这支部队回到主堡:
            --   ComTroop 收尾(moving=false),同时视野里出现一支部队贴着自己主堡
            --   (等价于服务器推 syncAddSceneObj / syncAoiUpdateData,是派兵闸门认可的回城证据)
            if troop14 then
                sd14.troops[troop14] = { curX = 700.4, curY = 300.3, moving = false }
                local c14 = scene.get(sd14)
                local aoi14 = c14:get_aoi()
                local _, b14 = aoi14:resolve_scene(35338588258304)
                b14.objs[troop14] = {
                    id = troop14, type = 102, troop = {}, ownerId = 4000123, aid = 100,
                    x = 700.4, y = 300.3, status = 0,
                }
            end
        else
            break
        end
    end
end

check(adds14 == 3, "打满 3 轮(每轮 1 次 addTroop)", adds14)
check(wait_ticks == 2, "中间两轮各等了一次部队回城", wait_ticks)
check(bad_early == nil, "部队没回到主堡之前不会再派兵", bad_early)
check(drv14.ok == true, "多轮流程整体 PASS", drv14.ok)
local expect14 = { "enterScene", "setAoiPos", "addTroop", "addTroop", "addTroop" }
local same14 = (#protos14 == #expect14)
for i = 1, #expect14 do
    if protos14[i] ~= expect14[i] then same14 = false end
end
check(same14, "协议序列:进场景 + 设 AOI + 3 次 addTroop(中间不产请求)",
    table.concat(protos14, ","))

print("==== 15. 弱号打输被全灭(不开回城)→ 4 轮照样打得满 ====")
-- 真机现场:5 个账号并发,只有第一个(B447,带兵上限 4508)打满 4 轮;
-- 另外 4 个号带兵上限只有 18,每轮 13 兵去撞 22 级主堡,当场全灭。
-- 服务器对全灭只推 syncTroopDeaded(154),不会再推「回城」;
-- 以前这条推送没人接,派兵闸门就一直判「编队还有部队在外」,
-- 于是一次打完就卡到 home_wait 超时 —— 这就是「其它账号只打 1 次」的根因。
local sd15 = new_sync_data()
sd15.lord.uid = 4000123
sd15.alliance.aid = 100
sd15.world.castleSceneObjId = 1

local drv15 = new_driver(new_fake_client(sd15))
drv15:set_account("A001")
drv15.mode = "aoi"
drv15.observe_secs = 0
drv15.min_dist = 0
drv15.target_type = "monster"
drv15.max_attack = 4                  -- 与真机一致:4 轮
drv15.home_grace = 0
drv15.home_wait_secs = 60

local protos15, adds15 = {}, 0
local troop15
local wait_ticks15, bad_early15 = 0, nil
local guard15 = 0
while not drv15.finished and guard15 < 60 do
    guard15 = guard15 + 1
    drv15.not_before = 0
    local proto, args = drv15:next_request(sd15)
    if proto then
        protos15[#protos15 + 1] = proto
        local result, err = {}, 0
        if proto == "setAoiPos" then
            sd15.push_handler:controller("syncAoiUpdateData", {
                sceneId = 35338588258304, isFirstEnter = true, isEnd = true,
                newSceneObjs = {
                    { id = 1, type = 6, castle = {}, aid = 100, ownerId = 4000123, x = 700, y = 300 },
                    { id = 9,  type = 131, configId = 10009, x = 702, y = 302, status = 1, ownerId = 0 },
                    { id = 10, type = 131, configId = 10010, x = 706, y = 306, status = 1, ownerId = 0 },
                    { id = 11, type = 131, configId = 10011, x = 710, y = 310, status = 1, ownerId = 0 },
                    { id = 12, type = 131, configId = 10012, x = 714, y = 314, status = 1, ownerId = 0 },
                    { id = 13, type = 131, configId = 10013, x = 718, y = 318, status = 1, ownerId = 0 },
                    { id = 14, type = 131, configId = 10014, x = 722, y = 322, status = 1, ownerId = 0 },
                    { id = 15, type = 131, configId = 10015, x = 726, y = 326, status = 1, ownerId = 0 },
                },
            })
        elseif proto == "addTroop" then
            adds15 = adds15 + 1
            troop15 = 98000 + adds15
            result = { troopId = troop15 }
        end
        drv15:record_response(proto, result, err)
        -- 回包之后再推「打输 + 全灭」—— 顺序与真机一致(addTroop 回包先到,
        -- 战斗/死亡推送后到)。反过来会把新一轮的「已释放」标记提前清掉。
        if proto == "addTroop" then
            -- 故意不推 EnterBattle,也不推回城 —— 只留 syncTroopDeaded 这一条证据。
            sd15:on_troop_battle_result({ id = troop15, isWin = 0, isAttacker = true })
            sd15:on_troop_deaded({ id = troop15 })
            -- 现场还有一个坑:全灭后视野里的残影对象还在(坐标钉住不动)。
            -- 它曾经让「卡死判定」和「派兵闸门」都以为部队还在外面。
            local c15 = scene.get(sd15)
            local aoi15 = c15:get_aoi()
            local _, b15 = aoi15:resolve_scene(35338588258304)
            b15.objs[troop15] = {
                id = troop15, type = 102, troop = {}, ownerId = 4000123, aid = 100,
                x = 715, y = 310, status = 130,
            }
        end
    else
        if drv15.stage == "waitHome" then
            wait_ticks15 = wait_ticks15 + 1
            if adds15 ~= (drv15.round or 0) then
                bad_early15 = string.format("等回城期间又派了兵:adds=%d round=%d",
                    adds15, drv15.round)
            end
        else
            break
        end
    end
end

check(adds15 == 4, "全灭也不挡下一轮:4 轮全部派兵(addTroop × 4)", adds15)
check(drv15.round == 3 and drv15.attack_done == 4,
    "轮次推进正常:3 次等回城 + 第 4 轮直接进观察", tostring(drv15.round))
check(bad_early15 == nil, "全灭判定下也不会提前抢派兵", bad_early15)
check(drv15.ok == true, "4 轮全灭仍然整体 PASS(仗确实打了)", drv15.ok)
check(sd15:is_troop_gone(troop15) == true, "syncTroopDeaded 后该部队记为「已释放」")
local ctx15 = scene.get(sd15)
check(ctx15:is_troop_out({ status = 130, x = 715, y = 310 }, troop15) == false,
    "已全灭的部队即使视野残影还在,也不再算「在外」")
check(#ctx15:busy_troops() == 0, "已全灭的部队不进「在外部队」列表", #ctx15:busy_troops())
check(#ctx15:aoi_stuck_troops(1) == 0, "残影对象不会被误判成卡死部队")
check(ctx15:block_if_troop_busy({ formation_id = 1, check_busy = true }) == nil,
    "全灭后派兵闸门放行(编队已释放)")

local expect15 = { "enterScene", "setAoiPos", "addTroop", "addTroop", "addTroop", "addTroop" }
local same15 = (#protos15 == #expect15)
for i = 1, #expect15 do
    if protos15[i] ~= expect15[i] then same15 = false end
end
check(same15, "协议序列:进场景 + 设 AOI + 4 次 addTroop",
    table.concat(protos15, ","))

-- 放在最后(会改状态):服务器复用同一个 troopId 再派兵时,
-- 「已全灭」标记必须被清掉,否则新一轮闸门会误放行(→ err=0 复用旧部队)。
sd15:clear_troop_gone(troop15)
check(sd15:is_troop_gone(troop15) == false, "复用同一 troopId 时清掉「已释放」标记")

print(string.format("\n==== 结果: PASS %d / FAIL %d ====", pass, fail))
if fail > 0 then os.exit(1) end