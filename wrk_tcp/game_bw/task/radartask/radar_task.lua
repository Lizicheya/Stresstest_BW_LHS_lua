-- game_bw 业务任务:雷达事件(radar)处理
-- 数据来源:登录时服务器 syncLoginData 同步的 radarEvents / radarBase
--   - radarEvents: *ComRadarEvent(id) 的 map(key=雷达唯一id,项内含 eventId/status/...),
--     由 sync/sync_data.lua 的 set_login_global_sync 落地到 sync_data.radar_events;
--     登录后增量由 syncPlayerInfo 的 radarEvents 更新同一张表
--   - radarBase:   ComRadarBase 单结构,set_login_global_sync 未单独映射,
--     仍保存在 sync_data.login_info.radarBase
-- 配置表:同目录 radarConfig.lua,return {[id] = {id=..., subType=..., ...}}
--
-- 事件驱动说明:
--   wrk 一次只能产出一个请求,不能在本函数内阻塞 sleep。
--   "无 status=1 任务时等待 5 秒再判断一次"用时间戳状态机实现:首次发现空记录 first_empty_at,
--   由上层 tick 反复调用 M.call("step", ...) 推进;满 5 秒那次再取一次数据判断,
--   仍无则结束流程。等待过程不产出任何协议。
--
-- 空窗期一键领取(status=2):
--   发现没有 status=1 任务时,先把所有 status=2(已完成待领取)任务收集成一条
--   getMultiRadarReward(3403) 请求发出:args.events = {{id=,eventId=}, ...} 数组。
--   同一空窗期只发一次(claim_sent 标记),发完立即用 first_empty_at 起算等待;
--   服务器同步新 radarEvents 后,满 wait_secs 再判断 status=1:有则照常分派,
--   无则按原逻辑 finished。领取回包只记统计,不驱动状态机。
--
-- subtype=1/2/7(完整出征) 与 subtype=3/4(极简出征) 共用出征 + 回城循环(复用 scene/scene_task.lua):
--   命中 subType=1/2/3/4/7 后进入 attack_flow 子状态机,每次 step 推进:
--     enter_scene -> set_aoi(视角移到目标 posX/posY) -> add_troop
--     -> wait_dispatch(等 addTroop 回包记 troopId) -> wait_home(等队伍回城)
--     -> done(回到"判断是否有任务",循环)
--   五种 subtype 的目标取法一致:
--     targetId = 雷达任务的 sceneObjId; targetX/Y = posX/posY(add_all_troop 内 +0.0 转 double)
--   出征组包差异(仅 addTroop):
--     subtype=1/2/7 :完整出征,复用 build_army_info/build_hero_info/add_all_troop;
--                  formationId=1, isAutoBack=true, 不带 isRadar;2 和 7 处理完全一致
--     subtype=3/4 :雷达交互极简出征(add_all_troop radar_only=true),固定 isRadar=true,
--                  只发 isRadar/targetId/targetX/targetY 四个字段,
--                  不带 army/heros/isAutoBack/formationId;3 和 4 处理完全一致
--   前置检查(主堡等级/busy 闸门)与回城判定五种 subtype 共用,逻辑一致。
--   回城判定:syncRemoveSelfTroop 的 id 与 addTroop 回包 troopId 一致
--
-- subtype=5/9 内城 PVE 结果上报(两者完全一致):
--   命中后直接发 cityPveBattleResult(5101) 一个协议,不建 attack_flow、不进等待态、不处理回包。
--   levelId=cfg.functionData[1];formation=5 个不重复英雄 {[slot]=heroId};iswin=true;
--   sceneObjId=任务 sceneObjId。发完由收包层回 IDLE,下一轮 step 回 _check_radar 重新选任务。
--   注意:一问一答状态机下,下一包必须等本包 response;且若该任务 status 仍为 1 会被再次选中
--   (重复上报风险,详见 wrk-log-doctor / 项目日志风险评估)。
--     —— 用 sync_data:is_troop_gone(troopId) 统一判定(troop_removed / troop_dead,
--        已处理 64 位 id 的 integer/double 双形态)。
--   回城后服务器可能同步一次 radarEvents(syncPlayerInfo -> radar_events),
--   本流程每次都重新 get_events 取最新数据;
--   判断入口只认 status=1 的任务:已完成的任务由服务器改状态来剔除,本地不再维护完成标记。
--   直到无 status=1 的雷达任务 -> 走 5 秒等待判断 -> finished,结束该账号流程。
--   流程进行中锁定选中的任务(后续 step 直接推进,不再重新随机选靶)。
--
-- subtype=8 直接完成雷达事件(单条协议,无等待):
--   命中后发 completeRadarEvent(3407) 一条协议,args={id=雷达唯一id,eventId=事件ID},
--   两个字段都取当前雷达任务信息;不建 attack_flow、不进等待态、不处理回包,
--   回包由收包层回 IDLE,下一轮 step 直接回 _check_radar 重新判断。
--   同 subtype=5/9:一问一答状态机下下一包仍要等本包 response;若服务端未把该任务
--   status 改为非 1,下一轮可能再次选中同一任务重复上报(风险同上)。
--
-- 调用契约:
--   M.call(method, sync_data, pkt) -> result 表
--     method: "step"(缺省) / "reset" / "status"
--   M.dispatch(task_ctx, case, pkt) / M.step(task_ctx, case, pkt)
--     -> (proto_name, args) 供 protocol_task 的 RadarTask.step 分发;
--        result.proto 非空时转成协议名+参数交给 sproto_client 编码发送。
--   RadarCtx:on_response(proto, result, err_code):由 M.dispatch 挂的包装 ctx 转发,
--     捕获 addTroop 回包里的 troopId。

local radar_config = require "task.radartask.radarConfig"

local M = {}

local DEFAULT_WAIT_SECS = 5
local SUBTYPE_MIN, SUBTYPE_MAX = 1, 9

-- 可处理任务的事件状态(ComRadarEvent.status,c2s.sproto:1778)
local TASK_STATUS_ACTIVE = 1

-- 已完成、待领取奖励的事件状态
local TASK_STATUS_CLAIMABLE = 2

-- addTroop 回包失败时的最大重试次数(超过则放弃该任务,清空流程继续下一个)
local MAX_ADD_RETRY = 3

-- wait_dispatch 最多等多少秒。服务端出兵成功必推 syncTroopMovePath(带 id),
-- 正常几十 ms 就到;若既没有 response 的 troopId 也没有出兵推送,则不无限等,
-- 超时放弃该任务重新选靶(由 WRK_RADAR_DISPATCH_TIMEOUT 覆盖)。
local WAIT_DISPATCH_TIMEOUT = tonumber(os.getenv("WRK_RADAR_DISPATCH_TIMEOUT")) or 30

-- wait_home 最多等多少秒。出征后服务器不保证回城:status 长期 110/130、坐标不动,
-- 或全灭只推 syncTroopDeaded;若回城/全灭推送恰好丢失,is_troop_gone 永远 false,
-- wait_home 就会无限等下去,最终把整个用例拖到整体超时。
-- 超时后放弃该任务重选靶(与 dispatch_timeout 对称),避免单轮卡死拖垮全局。
-- 由 WRK_RADAR_HOME_TIMEOUT 覆盖。
local WAIT_HOME_TIMEOUT = tonumber(os.getenv("WRK_RADAR_HOME_TIMEOUT")) or 90

local RadarCtx = {}
RadarCtx.__index = RadarCtx
M.RadarCtx = RadarCtx

-- 按 sync_data 登记实例(弱引用 key:sync_data 被回收时实例随之释放,账号轮换不串状态)
local ctx_by_sync = setmetatable({}, { __mode = "k" })

----------------------------------------------------------------------
-- 构造 / 取 / 重置 连接级上下文
----------------------------------------------------------------------
function M.new(sync_data, opts)
    opts = opts or {}
    local self = setmetatable({}, RadarCtx)
    self.sync_data = sync_data
    self.wait_secs = tonumber(opts.wait_secs) or DEFAULT_WAIT_SECS
    self.first_empty_at = 0      -- 首次发现"无 status=1 雷达任务"的时间戳,0=尚未发现
    self.claim_sent = false      -- 本空窗期是否已发过 getMultiRadarReward(避免重复领取)
    self.claim_at = 0            -- 一键领取发出时间戳
    self.claimed_ids = {}        -- 已成功领取(err=0)的任务去重账本,key=claim_key(id,eventId)
    self.claim_pending_ids = nil -- 本次领取发出、等回包确认后才落账的 id 列表
    self.finished = false        -- 流程是否已结束(第二次判断仍无任务)
    self.radar_base = nil        -- 登录同步的 radarBase
    self.selected = nil          -- 最近选中的任务 {eventId,radarId,subType,cfg}
    self.attack_flow = nil       -- subtype=1/2/3/4/7 出征子流程状态(进行中时锁定任务)
    self.stats = {
        checks = 0, waits = 0, dispatched = 0, finished_empty = 0, no_cfg = 0,
        attack_sent = 0, add_retry = 0, troop_home = 0, skip_status = 0,
        claim_sent = 0, claim_ok = 0, claim_err = 0,
    }
    return self
end

function M.get(sync_data, opts)
    if not sync_data then return nil end
    local ctx = ctx_by_sync[sync_data]
    if not ctx then
        ctx = M.new(sync_data, opts)
        ctx_by_sync[sync_data] = ctx
    end
    return ctx
end

function M.reset(sync_data)
    if sync_data then ctx_by_sync[sync_data] = nil end
end

----------------------------------------------------------------------
-- 取登录同步数据
----------------------------------------------------------------------
-- radarEvents 是 map,统一收集成数组(兼容 ipairs 形态),每项含 key 与 eventId
local function get_events(sync_data)
    if not sync_data then return {} end
    local events
    if type(sync_data.get_radar_events) == "function" then
        events = sync_data:get_radar_events()
    else
        events = sync_data.radar_events
    end
    if type(events) ~= "table" then return {} end
    local list = {}
    for k, v in pairs(events) do
        if type(v) == "table" then
            list[#list + 1] = {
                key = k,
                event = v,
                eventId = v.eventId or v.event_id or k,  -- 兜底:无 eventId 时用雷达唯一 id
            }
        end
    end
    return list
end

local function get_radar_base(sync_data)
    if not sync_data then return nil end
    if type(sync_data.radar_base) == "table" then return sync_data.radar_base end
    local login = sync_data.login_info or sync_data.login_global_sync
    if type(login) == "table" and type(login.radarBase) == "table" then
        return login.radarBase
    end
    return nil
end

-- 领取去重 key:领取成功(id,eventId)记录到 claimed_ids,后续空窗期跳过,
-- 避免服务端领取成功后仍把该任务以 status=2 留在 radarEvents -> 重复领取 err=1401。
local function make_claim_key(id, event_id)
    return tostring(id) .. "|" .. tostring(event_id)
end

----------------------------------------------------------------------
-- 响应捕获:addTroop 回包记 troopId / getMultiRadarReward 回包记统计
----------------------------------------------------------------------
-- 由 M.dispatch 挂的包装 ctx 转发。scene_ctx 的 on_response 仍会被调用(先调),
-- 这里只关心 addTroop 成功回包里的 troopId,供后续 wait_home 判定回城;
-- 一键领取回包不驱动状态机,仅计数便于日志核对。
function RadarCtx:on_response(proto, result, err_code)
    -- 一键领取回包只记统计,不驱动状态机(等待窗口由 first_empty_at 计时)
    if proto == "getMultiRadarReward" then
        err_code = tonumber(err_code) or 0
        if err_code == 0 then
            self.stats.claim_ok = (self.stats.claim_ok or 0) + 1
            -- 领取成功:把本次发出的任务落账,后续空窗期不再重复领取。
            -- 服务端领取成功后可能不立即把该事件从 radarEvents 移除(status 仍为 2),
            -- 若不落账,下一空窗期会把同一批任务再发一次 -> err=1401(重复领取)。
            for _, key in ipairs(self.claim_pending_ids or {}) do
                self.claimed_ids[key] = true
            end
        else
            self.stats.claim_err = (self.stats.claim_err or 0) + 1
            self.last_claim_err = err_code
        end
        self.claim_pending_ids = nil
        return
    end
    if proto ~= "addTroop" then return end
    local flow = self.attack_flow
    if not flow or flow.phase ~= "wait_dispatch" then return end
    err_code = tonumber(err_code) or 0
    if err_code == 0 then
        local tid = type(result) == "table" and (result.troopId or result.id) or nil
        if tid ~= nil then
            flow.troop_id = tid
            flow.last_add_err = nil
        end
    else
        flow.last_add_err = err_code
        flow.add_retry = (flow.add_retry or 0) + 1
        self.stats.add_retry = self.stats.add_retry + 1
        if flow.add_retry >= MAX_ADD_RETRY then
            -- 多次派兵失败:放弃该任务,清空流程;
            -- 注意此处不能只停在 wait_dispatch —— 不再发协议就永远收不到新回包,会卡死。
            self.attack_flow = nil
        else
            -- 回退到 add_troop 重发下一轮(清掉派兵时间,避免兜底读到旧 troopId)
            flow.phase = "add_troop"
            flow.dispatch_at = nil
        end
    end
end

----------------------------------------------------------------------
-- subtype=1/2/7:完整沙盘派兵出征(复用 scene/scene_task.lua) + 回城循环,三者流程一致
----------------------------------------------------------------------
-- 把 (proto, args) 包进 result,供 M.dispatch 转成协议发送,同时带上诊断字段
local function attack_result(proto, args, phase, flow)
    return {
        status = "attack_" .. tostring(phase),
        proto = proto,
        args = args,
        phase = phase,
        -- 诊断字段:即使不经过 _dispatch 回填(后续 step 直接调 _advance_attack)也完整
        target_id = flow.target_id,
        target_x = flow.target_x,
        target_y = flow.target_y,
        troop_id = flow.troop_id,
        eventId = flow.event and flow.event.eventId,
        radarId = flow.radar_id,
        subType = flow.cfg and flow.cfg.subType,
        cfgId = flow.cfg and flow.cfg.id,
    }
end

-- 兜底读取本次派出的 troopId。
-- 8107 服现象:addTroop 回 err=0 但 response 里没有 troopId(8005 旧服有),
-- 于是 scene_task 的 on_add_troop_result 拿不到 id -> 不登记部队、不设 formation_troop;
-- 只剩 response 一条路时 wait_dispatch 会永久卡死。
-- 出兵成功的硬证据是服务端推送 syncTroopMovePath(带移动路径),sync_data 已落地为
-- last_troop_move / last_troop_stop / troops[id]。这里按 addTroop 发出时刻过滤,
-- 保证只认本次派兵之后产生的推送,不拿上一轮残留 id 误判回城。
local function fallback_troop_id(self, flow)
    local sd = self.sync_data
    local since = flow.dispatch_at or 0
    if type(sd) == "table" then
        -- 1) syncTroopMovePath:出兵成功的硬证据(带 path),最优先
        local lm = sd.last_troop_move
        if type(lm) == "table" and lm.id ~= nil and (lm.at or 0) >= since and lm.moving ~= false then
            return lm.id
        end
        -- 2) syncTroopStop:出门即停也会带 id(curX/curY)
        local ls = sd.last_troop_stop
        if type(ls) == "table" and ls.id ~= nil and (ls.at or 0) >= since then
            return ls.id
        end
    end
    -- 3) scene_ctx 编队1绑定(联调驱动不走 M.dispatch 包装 ctx 时用)
    local ok_scene, scene_task = pcall(require, "scene.scene_task")
    if not ok_scene or type(scene_task) ~= "table" then return nil end
    local sc = scene_task.get(sd)
    if not sc or type(sc.formation_troop) ~= "function" then return nil end
    local tid, _info, rec = sc:formation_troop(1)
    if tid == nil then return nil end
    if type(rec) == "table" and since > 0 and rec.at and rec.at < since then
        return nil  -- 上一轮的记录,本次回包还没到
    end
    return tid
end

-- 判定本次派出的部队是否已回城(syncRemoveSelfTroop.id == troopId)
local function is_troop_home(sync_data, troop_id)
    if troop_id == nil or type(sync_data) ~= "table" then return false end
    if type(sync_data.is_troop_gone) == "function" then
        return sync_data:is_troop_gone(troop_id) == true
    end
    -- 兜底:直接查 troop_removed 的文本键
    local removed = sync_data.troop_removed
    if type(removed) ~= "table" then return false end
    return removed[tostring(troop_id)] == true or type(removed[tostring(troop_id)]) == "number"
end

-- 出征子流程推进一步(每次 step 最多产出一个协议;本地状态检测可连续推进)
function RadarCtx:_advance_attack(pkt)
    pkt = pkt or {}
    local flow = self.attack_flow
    if not flow then
        return { status = "attack_error", reason = "no attack flow" }
    end

    local ok_scene, scene_task = pcall(require, "scene.scene_task")
    if not ok_scene or type(scene_task) ~= "table" then
        return { status = "attack_error", reason = "scene module load failed" }
    end
    local sc = scene_task.get(self.sync_data)
    if not sc then
        return { status = "attack_error", reason = "scene ctx nil" }
    end

    -- 阶段1:进入沙盘场景(enterScene 46)
    -- 已进场景则不产协议,顺势推进到阶段2(同一 step 内继续,最终只产出一个协议)
    if flow.phase == "enter_scene" then
        if not sc.enter_scene then
            local proto, args = sc:do_enter_scene()
            if not proto then
                local reason = (type(args) == "table" and (args.reason or args.err)) or "enterScene unavailable"
                return { status = "attack_scene_blocked", phase = "enter_scene", reason = tostring(reason) }
            end
            flow.phase = "set_aoi"
            return attack_result(proto, args, "enter_scene", flow)
        end
        flow.phase = "set_aoi"
    end

    -- 阶段2:设置 AOI 视角到目标坐标(setAoiPos 43)
    if flow.phase == "set_aoi" then
        local proto, args = sc:set_aoi_pos(flow.target_x, flow.target_y, { send_pos = "always" })
        flow.phase = "add_troop"
        if proto then
            return attack_result(proto, args, "set_aoi", flow)
        end
        -- 无协议:继续下探到 add_troop(仍在同一 step)
    end

    -- 阶段3:组装并发送 addTroop(41)
    --   subtype=1/2/7 :完整出征(带兵/英雄/编队/自动返回),不带 isRadar
    --   subtype=3/4 :雷达交互极简出征,只发 isRadar=true/targetId/targetX/targetY
    -- 其余流程(进场景/AOI/等回包/等回城/回城循环)两者完全一致。
    if flow.phase == "add_troop" then
        local proto, args
        if flow.radar_only then
            -- 极简出征:add_all_troop 内固定 isRadar=true、targetX/Y 转 double;
            -- 不 build army/heros,不带编队/自动返回/集结(前置检查仍与 subtype=1/2/7 一致)
            proto, args = sc:add_all_troop({
                radar_only = true,
                target_id = flow.target_id,
                target_x = flow.target_x,
                target_y = flow.target_y,
            })
        else
            local ok_def, scene_def = pcall(require, "scene.scene_def")
            local battle_type = (ok_def and scene_def.AddTroopType and scene_def.AddTroopType.BATTLE) or 1

            local army = sc:build_army_info(battle_type, pkt)
            local heros = sc:build_hero_info(battle_type)

            proto, args = sc:add_all_troop({
                army = army,
                heros = heros,
                target_id = flow.target_id,
                target_x = flow.target_x,
                target_y = flow.target_y,
                formation_id = 1,
                is_rally = false,
                is_radar = flow.is_radar == true,
                -- check_busy 保持默认:编队1有部队在外时交由原逻辑拦截,下次 step 重试
            })
        end
        if not proto then
            local reason = (type(args) == "table" and (args.reason or args.err)) or "addTroop unavailable"
            return { status = "attack_troop_blocked", phase = "add_troop", reason = tostring(reason) }
        end

        -- 自动返回/集结只在完整出征(subtype=1/2/7)补;极简出征不加任何额外字段
        if not flow.radar_only then
            args.isAutoBack = true
            args.isRally = nil
        end

        flow.phase = "wait_dispatch"
        flow.dispatch_at = os.time()
        self.stats.attack_sent = self.stats.attack_sent + 1
        return attack_result(proto, args, "add_troop", flow)
    end

    -- 阶段4:等 addTroop 回包记 troopId(本地检测,不产协议)
    -- response 的 troopId 与服务端出兵推送两条路都拿不到时,用 WAIT_DISPATCH_TIMEOUT
    -- 兜底放弃,避免永久卡死(8107 服 addTroop err=0 但 response 无 troopId 的症状)。
    if flow.phase == "wait_dispatch" then
        local tid = flow.troop_id or fallback_troop_id(self, flow)
        if tid == nil then
            local waited = os.time() - (flow.dispatch_at or os.time())
            if waited >= WAIT_DISPATCH_TIMEOUT then
                self.stats.dispatch_timeout = (self.stats.dispatch_timeout or 0) + 1
                self.attack_flow = nil
                return { status = "dispatch_timeout", phase = "dispatch_timeout",
                         reason = "addTroop err=0 但 response/推送均无 troopId,等 " ..
                                  tostring(waited) .. "s 放弃该任务重选靶(查收包层响应串扰)",
                         radarId = flow.radar_id, eventId = flow.event and flow.event.eventId }
            end
            return { status = "wait_dispatch", phase = "wait_dispatch",
                     reason = "waiting addTroop result (response 无 troopId,等推送 " ..
                              tostring(waited) .. "/" .. tostring(WAIT_DISPATCH_TIMEOUT) .. "s)" }
        end
        -- 统一补齐部队登记:response 带 troopId 时 on_add_troop_result 已做过,
        -- 但 8107 靠服务端推送兜底拿到 id 时那两步被跳过。不清 gone 标记的话,
        -- 服务端复用旧 troopId 会被 is_troop_gone 立刻当成"已回城"误判。
        local sd = self.sync_data
        if type(sd) == "table" then
            if type(sd.clear_troop_gone) == "function" then sd:clear_troop_gone(tid) end
            if type(sd.add_check_troop) == "function" and type(sd.troops) == "table"
               and sd.troops[tid] == nil then
                sd:add_check_troop(tid, { id = tid, status = 110 })
            end
        end
        flow.troop_id = tid
        flow.phase = "wait_home"
        flow.home_at = os.time()   -- 回城等待起算点(用于 wait_home 超时放弃)
    end

    -- 阶段5:等队伍回城(本地检测,不产协议)
    if flow.phase == "wait_home" then
        if not is_troop_home(self.sync_data, flow.troop_id) then
            -- 兜底:部队迟迟不回城(推丢失/卡在外/全灭未接),等满 WAIT_HOME_TIMEOUT
            -- 就放弃该任务重选靶,防止单轮无限等待拖到整体超时。
            local waited = os.time() - (flow.home_at or os.time())
            if waited >= WAIT_HOME_TIMEOUT then
                self.stats.home_timeout = (self.stats.home_timeout or 0) + 1
                self.attack_flow = nil
                return { status = "home_timeout", phase = "home_timeout",
                         reason = "等部队 " .. tostring(flow.troop_id) .. " 回城 " ..
                                  tostring(waited) .. "s 未果,放弃该任务重选靶(查 syncRemoveSelfTroop/syncTroopDeaded 推送)",
                         radarId = flow.radar_id, eventId = flow.event and flow.event.eventId,
                         troop_id = flow.troop_id }
            end
            return { status = "wait_home", phase = "wait_home",
                     reason = "waiting troop " .. tostring(flow.troop_id) .. " to return (" ..
                              tostring(waited) .. "/" .. tostring(WAIT_HOME_TIMEOUT) .. "s)",
                     troop_id = flow.troop_id }
        end
        -- 回城:清空出征状态,回到"判断是否有任务"入口(循环下一轮);
        -- 任务是否仍有效完全由服务器 radarEvents 的 status=1 决定,本地不做完成标记。
        self.stats.troop_home = self.stats.troop_home + 1
        local home_result = {
            status = "troop_home", phase = "done",
            reason = "troop returned, recheck radar tasks",
            radarId = flow.radar_id, troop_id = flow.troop_id,
        }
        self.attack_flow = nil
        -- 立即重新判断并推进下一步(仍受"一次 step 最多一个协议"约束:
        -- 回城本身不产协议,这里可产出下一轮的第一个协议)
        local next_result = self:_check_radar(pkt)
        home_result.next = next_result
        return next_result.status == "waiting" and home_result or next_result
    end

    return { status = "attack_done", phase = "done", reason = "attack flow finished" }
end

-- subType 1~9 的后续流程。1/2/7=完整沙盘派兵出征,3/4=极简雷达出征,
-- 5/9=PVE结果上报,8=直接完成雷达事件(单条协议);仅 6 仍为占位。
local SUBTYPE_HANDLERS = {}
for st = SUBTYPE_MIN, SUBTYPE_MAX do
    SUBTYPE_HANDLERS[st] = function(_ctx, _event, cfg, _pkt)
        return {
            status = "subtype_pending",
            reason = "subType " .. tostring(cfg.subType) .. " flow TBD",
        }
    end
end

-- 出征子流程初始化(subType 2/3/4/7 共用)。差异只在 addTroop 组包:
--   subtype=1/2/7 radar_only=false:完整出征,不带 isRadar(真实客户端与实测确认)
--   subtype=3/4 radar_only=true :极简出征,isRadar 固定 true,只发 4 个字段
-- 目标坐标取法两者一致:targetId=sceneObjId,targetX/Y=posX/posY(由 add_all_troop 转 double)。
local function start_attack_flow(ctx, event, cfg, pkt, radar_only)
    ctx.attack_flow = {
        phase = "enter_scene",
        event = event,
        cfg = cfg,
        radar_id = ctx.selected and ctx.selected.radarId,
        target_id = tonumber(event.sceneObjId or event.scene_obj_id),
        target_x = tonumber(event.posX or event.pos_x),
        target_y = tonumber(event.posY or event.pos_y),
        troop_id = nil,
        dispatch_at = nil,
        add_retry = 0,
        last_add_err = nil,
        is_radar = radar_only == true,
        radar_only = radar_only == true,
    }
    return ctx:_advance_attack(pkt)
end

-- 命中 subType=1/2/7:完整沙盘出征(radar_only=false),三者处理完全一致
for _, st in ipairs({ 1, 2, 7 }) do
    SUBTYPE_HANDLERS[st] = function(ctx, event, cfg, pkt)
        return start_attack_flow(ctx, event, cfg, pkt, false)
    end
end

--以上1,2,7等同于：
-- SUBTYPE_HANDLERS[1] = function(ctx, event, cfg, pkt)
--     return start_attack_flow(ctx, event, cfg, pkt, true)
-- end
-- SUBTYPE_HANDLERS[2] = function(ctx, event, cfg, pkt)
--     return start_attack_flow(ctx, event, cfg, pkt, true)
-- end
-- SUBTYPE_HANDLERS[7] = function(ctx, event, cfg, pkt)
--     return start_attack_flow(ctx, event, cfg, pkt, true)
-- end

-- 命中 subType=3/4:雷达极简出征(radar_only=true),两者处理完全一致
SUBTYPE_HANDLERS[3] = function(ctx, event, cfg, pkt)
    return start_attack_flow(ctx, event, cfg, pkt, true)
end
SUBTYPE_HANDLERS[4] = function(ctx, event, cfg, pkt)
    return start_attack_flow(ctx, event, cfg, pkt, true)
end

-- subType=5/9:内城 PVE 战斗结果上报(cityPveBattleResult 5101),两者处理完全一致。
--   cfg.functionData 在 _dispatch 里随 cfg 一起拿到(配置里恒为 {levelId} 单元素数组)。
--   组包:
--     formation   = {[slot]=英雄cfgId},从玩家拥有英雄里取 5 个不重复(复用 build_hero_info 洗牌)
--     iswin       = true(固定)
--     levelId     = cfg.functionData[1]
--     sceneObjId  = 任务的 sceneObjId(64 位 id,原样保留不做浮点转换)
--   只发协议:不建 attack_flow、不进等待态、不处理回包;下一轮 step 走 _check_radar
--   重新判断 status=1 任务(回包由收包层回 IDLE 后自然触发下一轮)。
local function city_pve_result_flow(ctx, event, cfg, pkt)
    local fd = (type(cfg) == "table" and type(cfg.functionData) == "table")
               and cfg.functionData or nil
    local level_id = fd and fd[1] or nil
    if type(level_id) == "string" then level_id = tonumber(level_id) end

    -- 64 位 sceneObjId:integer 原样保留(过浮点会丢精度),仅字符串才 tonumber
    local scene_obj_id = event.sceneObjId or event.scene_obj_id
    if type(scene_obj_id) == "string" then scene_obj_id = tonumber(scene_obj_id) end

    if level_id == nil then
        return { status = "city_pve_no_level",
                 reason = "cfg.functionData[1] missing" }
    end
    if scene_obj_id == nil then
        return { status = "city_pve_no_target", reason = "sceneObjId missing" }
    end

    local ok_scene, scene_task = pcall(require, "scene.scene_task")
    if not ok_scene or type(scene_task) ~= "table" then
        return { status = "city_pve_scene_err", reason = "scene module load failed" }
    end
    local sc = scene_task.get(ctx.sync_data)
    if not sc or type(sc.build_hero_info) ~= "function" then
        return { status = "city_pve_scene_err", reason = "scene ctx nil" }
    end

    -- 5 个不重复英雄:{[slot]=heroCfgId},与 ComCityPveFormation 的 key/value map 形态一致。
    -- 玩家英雄不足 5 个时 build_hero_info 按实际数量返回(保底降级,不会重复填同一英雄)。
    local formation = sc:build_hero_info(1, 5)
    if type(formation) ~= "table" or next(formation) == nil then
        return { status = "city_pve_no_hero", reason = "no owned hero to fill formation" }
    end
    local hero_count = 0
    for _ in pairs(formation) do hero_count = hero_count + 1 end

    return {
        proto = "cityPveBattleResult",
        args = {
            formation = formation,
            iswin = true,
            levelId = level_id,
            sceneObjId = scene_obj_id,
        },
        status = "city_pve_sent",
        -- 诊断字段(供 test 入口 [req] 日志显示)
        target_id = scene_obj_id,
        level_id = level_id,
        hero_count = hero_count,
    }
end
SUBTYPE_HANDLERS[5] = city_pve_result_flow
SUBTYPE_HANDLERS[9] = city_pve_result_flow

-- subType=8:直接完成雷达事件(completeRadarEvent 3407),只发一条协议。
--   c2s.proto:13679 request { id 0:uint32(雷达唯一id), eventId 1:uint32(事件ID) }。
--   id 优先取 event.id,缺失时退回 radarId(_dispatch 里的 pick.key,radar_events 以 id 为键);
--   eventId 取 event.eventId / event.event_id,缺失时退回 selected.eventId。
--   与 subtype=5/9 一样:不建 attack_flow、不进等待态,回包由收包层清 pending 回 IDLE,
--   下一轮 step 直接回 _check_radar 重新判断(任务 status 由服务器更新)。
local function complete_radar_event_flow(ctx, event, _cfg, _pkt)
    local ev = type(event) == "table" and event or {}
    local sel = ctx.selected
    local id = ev.id
    if id == nil and sel then id = sel.radarId end
    local event_id = ev.eventId or ev.event_id
    if event_id == nil and sel then event_id = sel.eventId end
    -- 协议字段为 uint32:字符串转数值;已是整型则原样保留
    if type(id) == "string" then id = tonumber(id) end
    if type(event_id) == "string" then event_id = tonumber(event_id) end

    if id == nil then
        return { status = "complete_radar_no_id", reason = "radar event id missing" }
    end
    if event_id == nil then
        return { status = "complete_radar_no_event", reason = "radar event eventId missing" }
    end

    return {
        proto = "completeRadarEvent",
        args = { id = id, eventId = event_id },
        status = "complete_radar_sent",
        -- 诊断字段(供 test 入口 [req] 日志显示)
        radarId = id,
        eventId = event_id,
        target_id = id,
    }
end
SUBTYPE_HANDLERS[8] = complete_radar_event_flow

-- status=2(已完成待领取)任务一键领取:getMultiRadarReward(3403)。
--   c2s.proto:13645  request.events 0: *ComGetRadarRewardArg(无 key = 数组),
--   ComGetRadarRewardArg = { id=雷达唯一id, eventId=事件ID }。
--   一次 step 最多产一个协议;发出后由下面的 first_empty_at 计时等服务器同步,
--   claim_sent 保证同一空窗期只领一次(否则等待期间每轮都会重复发同一批任务)。
local function claim_radar_rewards(ctx, completion_events)
    if ctx.claim_sent or #completion_events == 0 then return nil end

    local events, pending = {}, {}
    for _, e in ipairs(completion_events) do
        local ev = type(e.event) == "table" and e.event or {}
        local id = ev.id
        if id == nil then id = e.key end  -- radar_events 的 key 即 ComRadarEvent.id
        local event_id = ev.eventId or ev.event_id or e.eventId
        -- 协议字段声明为 integer:字符串转数值;已是整型则原样保留(64 位 id 不过浮点)
        if type(id) == "string" then id = tonumber(id) end
        if type(event_id) == "string" then event_id = tonumber(event_id) end
        if id ~= nil and event_id ~= nil then
            local key = make_claim_key(id, event_id)
            -- 已成功领取过的任务不再重复发送(否则服务器 err=1401 重复领取)
            if not ctx.claimed_ids[key] then
                events[#events + 1] = { id = id, eventId = event_id }
                pending[#pending + 1] = key
            end
        end
    end
    if #events == 0 then return nil end

    ctx.claim_sent = true
    ctx.claim_at = os.time()
    ctx.claim_pending_ids = pending  -- 回包成功才落账到 claimed_ids
    ctx.stats.claim_sent = (ctx.stats.claim_sent or 0) + 1

    return {
        status = "claim_sent",
        proto = "getMultiRadarReward",
        args = { events = events },
        claim_count = #events,
        reason = "claim " .. #events .. " completed radar task(s)",
    }
end


function RadarCtx:_dispatch(pick, cfg, pkt)
    self.stats.dispatched = self.stats.dispatched + 1
    self.selected = {
        eventId = pick.eventId, radarId = pick.key, subType = cfg.subType, cfg = cfg,
        functionData = cfg.functionData,  -- subtype 5/9 的 levelId 来源,随 cfg 一并留存
    }
    local handler = SUBTYPE_HANDLERS[cfg.subType]
    local result
    if handler then
        result = handler(self, pick.event, cfg, pkt) or {}
    else
        result = {
            status = "subtype_unsupported",
            reason = "subType out of " .. SUBTYPE_MIN .. ".." .. SUBTYPE_MAX,
        }
    end
    result.status = result.status or "dispatched"
    result.eventId = result.eventId or pick.eventId
    result.radarId = result.radarId or pick.key
    result.subType = result.subType or cfg.subType
    result.cfgId = result.cfgId or cfg.id
    return result
end

----------------------------------------------------------------------
-- 核心:一次推进
--   1) 出征流程进行中 -> 锁定任务,推进该流程(含等回包/等回城/回城后循环)
--   2) 判断雷达任务:取 radarEvents / radarBase,只保留 status=1 的任务
--   3) 有任务 -> 随机取一个 -> eventId 匹配 radarConfig -> subType -> 分派
--   4) 无 status=1 任务 -> 先一键领取 status=2 任务(一条协议),再首次记时间,
--      满 wait_secs 用服务器同步后的最新列表再判断一次,仍无则结束
----------------------------------------------------------------------

-- 判断雷达任务并推进(回城后循环复用此入口)
function RadarCtx:_check_radar(pkt)
    self.radar_base = get_radar_base(self.sync_data)
    local events = get_events(self.sync_data)
    self.stats.checks = self.stats.checks + 1

    if self.finished then
        return { status = "finished", reason = "flow already finished", stats = self.stats }
    end

    -- 只把 status=1 的任务视为可处理:回城后服务器更新 radarEvents 的任务状态,
    -- 已完成任务 status 不再是 1,自然被剔除;本地不再维护完成标记。
    -- status 形态兼容 integer 与字符串(tonumber 容错)。
    local pending = {}
    for _, e in ipairs(events) do
        if tonumber(e.event and e.event.status) == TASK_STATUS_ACTIVE then
            pending[#pending + 1] = e
        else
            self.stats.skip_status = self.stats.skip_status + 1
        end
    end

    if #pending > 0 then
        self.first_empty_at = 0
        self.claim_sent = false   -- 重新有可处理任务:允许下一个空窗期再领一次
        self.retried = false
        local pick = pending[math.random(1, #pending)]
        local cfg = radar_config[pick.eventId]
        if type(cfg) ~= "table" then
            self.stats.no_cfg = self.stats.no_cfg + 1
            return {
                status = "no_cfg", eventId = pick.eventId, radarId = pick.key,
                reason = "radarConfig id not found",
            }
        end
        return self:_dispatch(pick, cfg, pkt)
    end

    -- 无 status=1:收集 status=2(已完成待领取)任务,发一条 getMultiRadarReward 一键领取。
    -- 发完不结束流程:重置等待窗口,回包到达后由服务器同步新 radarEvents,
    -- 满 wait_secs 再用最新列表判断 status=1(有则照常分派,无则 finished)。
    local completion_events = {}
    for _, e in ipairs(events) do
        if tonumber(e.event and e.event.status) == TASK_STATUS_CLAIMABLE then
            completion_events[#completion_events + 1] = e
        end
    end
    local claim = claim_radar_rewards(self, completion_events)
    if claim then
        self.first_empty_at = os.time()
        return claim
    end

    -- 无 status=1 的雷达任务:首次记录时间,等待 wait_secs 秒后再判断
    local now = os.time()
    if self.first_empty_at == 0 then
        self.first_empty_at = now
        self.stats.waits = self.stats.waits + 1
        return {
            status = "waiting",
            reason = "no status=1 radar task, wait " .. self.wait_secs .. "s",
            wait_secs = self.wait_secs, checks = self.stats.checks,
        }
    end
    if now - self.first_empty_at < self.wait_secs then
        self.stats.waits = self.stats.waits + 1
        return {
            status = "waiting", reason = "still waiting",
            elapsed = now - self.first_empty_at, wait_secs = self.wait_secs,
        }
    end

    self.finished = true
    self.stats.finished_empty = self.stats.finished_empty + 1
    return {
        status = "finished",
        reason = "no status=1 radar task after " .. self.wait_secs .. "s recheck",
        checks = self.stats.checks,
    }
end

function RadarCtx:step(pkt)
    pkt = pkt or {}
    self.wait_secs = tonumber(pkt.wait_secs) or self.wait_secs

    -- 出征流程进行中:固定使用已选任务,继续推进 enterScene/setAoiPos/addTroop/等回包/等回城
    if self.attack_flow and self.attack_flow.phase ~= "done" then
        return self:_advance_attack(pkt)
    end

    return self:_check_radar(pkt)
end

----------------------------------------------------------------------
-- 对外入口
----------------------------------------------------------------------
function M.call(method, sync_data, pkt)
    local ctx = M.get(sync_data)
    if not ctx then return { status = "error", reason = "sync_data nil" } end
    method = method or "step"
    if method == "reset" then
        M.reset(sync_data)
        return { status = "reset" }
    end
    if method == "status" then
        return {
            status = ctx.finished and "finished" or "active",
            stats = ctx.stats, selected = ctx.selected, radar_base = ctx.radar_base,
            attack_flow = ctx.attack_flow,
        }
    end
    if method ~= "step" then
        return { status = "error", reason = "unknown method: " .. tostring(method) }
    end
    return ctx:step(pkt)
end

-- 供 protocol_task._handle_task_dispatch 调用(cmd_module = RadarTask.step / RadarTask.dispatch)。
-- result.proto 非空时转成 (proto_name, args) 交给 sproto_client 编码发送;
-- 本地状态(waiting/finished/blocked 等)返回 (nil, result),由上层记录后继续下一个用例。
function M.dispatch(task_ctx, case, pkt)
    local sync_data = task_ctx and task_ctx.client and task_ctx.client.sync_data
    -- 关键1:把 scene_ctx 挂到 protocol_task,让 enterScene/setAoiPos/addTroop 的响应
    -- 由 record_response 回灌 scene_task(推进进场景/AOI 标记、登记部队、避免 busy 误判)。
    -- 关键2:用包装 ctx 让 addTroop 回包同时到达 radar_ctx,捕获其中的 troopId 供回城判定。
    local ok_scene, scene_task = pcall(require, "scene.scene_task")
    if ok_scene and sync_data and task_ctx then
        local sc = scene_task.get(sync_data)
        local radar_ctx = M.get(sync_data)
        task_ctx._current_scene_ctx = {
            on_response = function(_, proto, result, err_code)
                if sc then pcall(sc.on_response, sc, proto, result, err_code) end
                if radar_ctx then pcall(radar_ctx.on_response, radar_ctx, proto, result, err_code) end
            end,
        }
    end
    local result = M.call("step", sync_data, pkt)
    if result and result.proto then
        return result.proto, result.args or {}
    end
    return nil, result
end

-- _handle_task_dispatch 用 cmd_module 的方法名(mod[method]),RadarTask.step 需要 M.step 入口
M.step = M.dispatch

return M
