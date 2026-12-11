-- 沙盘(世界地图)场景业务处理
-- 对应 Python PressureTest_BW_LHS/pythonTest1/modules/scene/scene_task.py 的 SceneTask
--
-- ============================ 与 Python 版的关系 ============================
-- Python 版是「同步一问一答」模型:每个方法内部 SendAndRecv,拿到结果继续往下走。
-- 本项目 wrk 是「事件驱动」模型:一次只能产出一个请求,响应回来后再推进。
-- 因此本文件的移植策略是:
--   1) 每个动作函数只构造一个请求,返回 (协议名, 参数字表);
--      由上层状态机 sproto_client.writeable() 编码发送,契约与
--      pressure/task_manager.lua 的 generate_request 完全一致;
--   2) 响应由 on_response(proto, result, err) 消费,更新场景状态
--      (进场景标记、findSceneObj 命中缓存、部队登记、迁城成功坐标等);
--   3) Python 里的 while 循环流程(addMonsterTroopTimes / addResTroopTimes 等)
--      拆成 step_xxx 单步函数,由任务调度或 xlsx 用例反复驱动,
--      不在状态机里阻塞睡眠;
--   4) 状态按连接隔离:每个 sync_data 一个 SceneTask 实例(弱引用表登记),
--      多账号并发互不干扰。
--
-- ============================ 数据结构来源 ============================
-- world.scenes / castleX / castleY、armys、heros、buildings、troops、
-- lordKillNormalMonsterStat 均来自 s2c 推送(syncLoginData 全量 + syncPlayerInfo 增量),
-- 由 sync/sync_data.lua 落地;本文件取值时统一走兜底函数,字段缺失不报错,
-- 而是退回 scene_def.DEFAULT 的默认值。

local def = require "scene.scene_def"
local aoi_mod = require "scene.scene_aoi"
local util = require "util"

local ERR          = def.ERR
local OBJ_TYPE     = def.OBJ_TYPE
local TARGET_TYPE  = def.TARGET_TYPE
local STATUS       = def.SceneObjStatusType
local ADD_TROOP    = def.AddTroopType
local DEFAULT      = def.DEFAULT

local M = {}

-- 详细日志开关:压测正式跑时保持 false,排障时置 true
M.verbose = false

local function logf(fmt, ...)
    if not M.verbose then return end
    print("[scene] " .. string.format(fmt, ...))
end

----------------------------------------------------------------------
-- 内部工具
----------------------------------------------------------------------

-- 安全取整:nil / 数字字符串 / 浮点 都归一成 Lua 整数
-- ⚠ 场景对象 id 是 64 位整数(约 5e18),不能过浮点:double 只能表示 1024 的倍数,
--   相邻 id 会撞成同一个值。math.type 为 "integer" 时原样返回。
local function as_int(v, default)
    if v == nil then return default end
    if type(v) == "string" then v = tonumber(v) end
    if type(v) ~= "number" then return default end
    if math.type and math.type(v) == "integer" then return v end
    return math.floor(v + 0.5)
end

-- 安全取布尔(容忍 "true"/1 之类的 xlsx 写法)
local function as_bool(v, default)
    if v == nil then return default end
    if type(v) == "boolean" then return v end
    if type(v) == "number" then return v ~= 0 end
    if type(v) == "string" then
        local s = string.lower(v)
        if s == "true" or s == "1" then return true end
        if s == "false" or s == "0" then return false end
    end
    return default
end

-- 随机区间取整(lo > hi 时自动交换,避免 math.random 抛错)
local function rand_between(lo, hi)
    lo, hi = as_int(lo, 0), as_int(hi, 0)
    if lo > hi then lo, hi = hi, lo end
    return util.rand_int(lo, hi)
end

-- 取世界信息(优先 sync_data.world,退化到登录全量数据)
local function get_world(sync_data)
    if not sync_data then return nil end
    if type(sync_data.world) == "table" and next(sync_data.world) then
        return sync_data.world
    end
    local login = sync_data.login_info
    if type(login) == "table" and type(login.world) == "table" then
        return login.world
    end
    return sync_data.world
end

-- 取主堡真实坐标(world.castleX / castleY)
-- 与 self.castle_x 的区别:self.castle_x 跟随迁城/视角巡逻变动,这里永远读服务器真值
local function world_castle_pos(sync_data)
    local world = get_world(sync_data)
    if type(world) == "table" then
        return as_int(world.castleX, 0), as_int(world.castleY, 0)
    end
    return 0, 0
end

-- 取建筑等级:对应 Python sync_data.get_building_info(build_id, sub_index)
-- buildId 规则:buildCfgId * 10 + subIndex,例如主堡 100 -> 1001
local function building_lv(sync_data, build_id, sub_index)
    build_id = as_int(build_id, DEFAULT.castle_build_id)
    sub_index = as_int(sub_index, 1)
    if build_id == 158 then build_id = 118 end

    if sync_data and type(sync_data.get_building_lv) == "function" then
        return sync_data:get_building_lv(build_id, sub_index)
    end

    local buildings = (sync_data and sync_data.buildings) or {}
    local idx = tonumber(tostring(build_id) .. tostring(sub_index))
    local b = idx and buildings[idx] or nil
    if not b and type(buildings) == "table" then
        for _, item in pairs(buildings) do
            if type(item) == "table" and item.buildCfgId == build_id then
                b = item
                break
            end
        end
    end
    if type(b) ~= "table" then return -1 end
    return as_int(b.lv or b.level, -1)
end

-- 取当前可打怪最高等级:对应 Python sync_data.get_max_kill_monster()
-- 规则:已击杀最高等级 + 1,上限 30;无数据时为 1
local function max_kill_monster_lv(sync_data)
    if sync_data and type(sync_data.get_max_kill_monster) == "function" then
        return sync_data:get_max_kill_monster()
    end
    local stat = (sync_data and sync_data.lord_kill_monster_stat) or {}
    local max_lv = 0
    for k in pairs(stat) do
        local lv = as_int(k, 0)
        if lv > max_lv then max_lv = lv end
    end
    if max_lv <= 0 then return 1 end
    max_lv = max_lv + 1
    if max_lv > 30 then max_lv = 30 end
    return max_lv
end

-- 取服务器开服天数:对应 Python sync_data.cur_server_day
local function server_day(sync_data)
    if sync_data and type(sync_data.get_server_day) == "function" then
        return sync_data:get_server_day()
    end
    return 1
end

----------------------------------------------------------------------
-- 构造与实例登记
----------------------------------------------------------------------

local SceneTask = {}
SceneTask.__index = SceneTask
M.SceneTask = SceneTask

-- 按 sync_data 登记实例(弱引用 key:sync_data 被回收时实例随之释放)
local ctx_by_sync = setmetatable({}, { __mode = "k" })

----------------------------------------------------------------------
-- 构造一个场景上下文
-- sync_data: 连接级数据缓存(sync.sync_data 实例)
-- opts: 可选
--   castle_x / castle_y    初始主堡坐标
--   on_wait                触达服务器等级上限时的回调(可接 cheat 改时间)
--   resolve_target_by_uid  uid -> 场景对象id 的解析函数(Python lord_task.get_target_id_by_uid)
----------------------------------------------------------------------
function M.new(sync_data, opts)
    opts = opts or {}
    local self = setmetatable({}, SceneTask)

    self.sync_data = sync_data
    self.opts = opts

    -- ===== 以下字段与 Python SceneTask.__init__ 一一对应 =====
    self.monster_obj_id = def.MONSTER_CFG_BASE      -- 当前要打的怪配置 id
    self.boss_obj_id = DEFAULT.boss_obj_id          -- BOSS 配置 id
    self.res_obj_id = DEFAULT.res_obj_id            -- 资源点配置 id
    self.local_troop_can_speed_up = {}              -- 可加速队列
    self.enter_scene = false                        -- 是否已进入场景
    self.set_auto_rally = false                     -- 是否已设置自动集结
    self.monster_max_lv = 0                         -- 自身可打最高怪等级
    self.server_max_monster = 0                     -- 服务器开放的最高怪等级
    self.scenes = 0                                 -- 场景 id(每个王国不同)
    self.troop_max_queue = false                    -- 行军队列是否已满
    self.set_global_spro = false                    -- 是否已登记全局推送
    self.alliance_build_target_id = DEFAULT.alliance_build_target_id
    self.last_check_time = 0                        -- 上次部队校验时间
    self.check_interval_time = DEFAULT.check_interval_time
    self.set_aoi = false                            -- 是否已设置 aoi(真正进了场景)
    self.move_medium_pos = false                    -- 是否已迁到中级资源区
    self.move_high_pos = false                      -- 是否已迁到高级资源区

    -- ===== 事件驱动补充状态 =====
    self.castle_x = as_int(opts.castle_x, 0)
    self.castle_y = as_int(opts.castle_y, 0)
    self.found = nil                -- 最近一次 findSceneObj 命中对象
    self.flow_target = nil          -- 当前出征流程的目标
    self.speed_up_queue = {}        -- 待加速部队 id 队列
    self.move_times_left = 0        -- 迁城剩余次数
    self.pending_move = nil         -- 在途迁城坐标(用于回包成功后更新本地坐标)
    self.pending_move_purpose = nil -- 在途迁城用途:"medium"/"high"/"normal"
    self.wait_until = 0             -- 等待解锁时间戳
    self.global_sync_pro_list = {}  -- 期望的全局推送协议名(登记/排障用)
    self.global_sync_key_list = {}  -- 期望的全局推送键

    -- ===== AOI 视野选目标补充状态 =====
    self.aoi_center_x = 0           -- 当前 AOI 视角中心(与主堡坐标独立:巡逻会挪视角)
    self.aoi_center_y = 0
    self.aoi_wait_until = 0         -- 等 syncAoiUpdateData.isEnd 的截止时间
    self.aoi_timeouts = 0           -- 连续刷新超时次数
    self.aoi_disabled = false       -- AOI 一直拿不到数据时回退 findSceneObj
    self.aoi_scan_index = 0         -- 巡逻换点游标
    self.recent_targets = {}        -- 目标 id -> 冷却到期时间戳(防同一目标重复派兵)

    self.stats = {                  -- 业务统计(便于压测后对账)
        find = 0, attack = 0, collect = 0,
        speed_up = 0, move = 0, fail = 0,
        aoi_scan = 0, aoi_pick = 0,
    }

    -- 初始主堡坐标:同步数据里没有时用 world.castleX/Y 补齐
    self:refresh_castle_pos()
    return self
end

----------------------------------------------------------------------
-- 取(或创建)某个连接的场景上下文
----------------------------------------------------------------------
function M.get(sync_data, opts)
    if not sync_data then return nil end
    local ctx = ctx_by_sync[sync_data]
    if not ctx then
        ctx = M.new(sync_data, opts)
        ctx_by_sync[sync_data] = ctx
    end
    return ctx
end

-- 丢弃某连接的场景上下文(重新登录/账号轮换时调用)
function M.reset(sync_data)
    if sync_data then ctx_by_sync[sync_data] = nil end
end

----------------------------------------------------------------------
-- 等待控制
----------------------------------------------------------------------

-- 是否处于等待中(打怪等级超过服务器开放上限时置位)
function SceneTask:is_waiting()
    return self.wait_until > 0 and os.time() < self.wait_until
end

-- 等待到次日:对应 Python findSceneObjMonster 里的
-- heart_task.change_server_time(86400) + "please wait"
-- 本项目不在此处阻塞发 HTTP:通过 opts.on_wait 交给上层决定(可接 cheat),
-- 未提供回调时仅本地等待,继续贡献连接层流量。
function SceneTask:wait_next_day(reason)
    self.wait_until = os.time() + DEFAULT.wait_next_day
    self.last_wait_reason = reason
    if self.opts.on_wait then
        pcall(self.opts.on_wait, self, reason)
    end
    logf("wait next day: %s", tostring(reason))
    return nil, { err = ERR.CAN_NOT_FIND_OBJ, reason = reason or "wait next day" }
end

----------------------------------------------------------------------
-- 场景进出
----------------------------------------------------------------------

-- 取 world.scenes
-- s2c 里是 `scenes 4: *ComIntInt()`(sproto map),解码结果为 { [sceneId] = sceneCfgId };
-- Python 侧的列表形态 [{key=,value=}] 也一并兼容
function SceneTask:scene_list()
    local world = get_world(self.sync_data)
    if not world then return {} end
    return world.scenes or {}
end

-- 取第一个场景 id(sceneId 是服务端场景 id,用于 enterScene)
function SceneTask:first_scene_id()
    local scenes = self:scene_list()
    for _, item in ipairs(scenes) do
        if type(item) == "table" and item.key then return item.key end
    end
    -- map 形态:scenes[sceneId] = sceneCfgId
    for k in pairs(scenes) do
        if type(k) == "number" and k > 0 then return k end
    end
    return nil
end

-- 由场景配置 id(sceneCfgId)反查场景 id,对应 Python get_scene_id
function SceneTask:get_scene_id(target_map)
    local scenes = self:scene_list()
    for _, item in ipairs(scenes) do
        if type(item) == "table" and item.value == target_map then return item.key end
    end
    for k, v in pairs(scenes) do
        if v == target_map then return k end
    end
    logf("scene cfg %s not found in world.scenes", tostring(target_map))
    return 0
end

-- 进入场景:enterScene 46
-- 注意:方法名不能叫 enter_scene —— 与本类字段 self.enter_scene(是否已进场景)冲突,
-- 会被字段值(boolean)遮蔽导致调用报错,故命名为 do_enter_scene
-- 注意:进入结果由 on_response 判定,失败时下一轮会重新取场景 id
function SceneTask:do_enter_scene()
    if self.enter_scene then return nil end
    if self.scenes == 0 then
        local scene_id = self:first_scene_id()
        if not scene_id then
            return nil, { err = ERR.NOT_FOUND, reason = "world.scenes 为空,登录同步未就绪" }
        end
        self.scenes = scene_id
    end
    logf("enterScene sceneId=%s", tostring(self.scenes))
    return "enterScene", { sceneId = self.scenes }
end

-- 退出场景:quitScene 47
function SceneTask:quit_scene()
    return "quitScene", {}
end

-- 取本连接的 AOI 对象池
function SceneTask:get_aoi()
    if not self.sync_data then return nil end
    return aoi_mod.get(self.sync_data)
end

-- 设置 aoi 位置:setAoiPos 43
--
-- 语义:x,y 是「视角中心」,不是主堡坐标。首次进场景时视角=主堡;
-- 之后要把视角挪到资源区/战场去扫目标时,传目标区域坐标即可 ——
-- 服务器收到 setAoiPos 后会重新下发 syncAoiUpdateData(该区域视野内的对象),
-- 这就是「客户端只能看到视野内对象」的那层机制。
--
-- 线上 x/y 的编码(服务器按图块还是像素)没有协议注释,用 opts.send_pos 控制:
--   "auto"(默认):视角=主堡时按 Python 老行为发 0/0;视角挪到别处才发真实坐标
--   "always":始终发真实坐标(若服务器按像素计,配 aoi_pos_scale=100)
--   "never" :始终发 0/0(完全保持改造前的行为)
function SceneTask:set_aoi_pos(x, y, opts)
    opts = opts or {}

    local cx, cy = world_castle_pos(self.sync_data)
    x = as_int(x, (cx > 0 or cy > 0) and cx or self.castle_x)
    y = as_int(y, (cx > 0 or cy > 0) and cy or self.castle_y)

    -- 视角中心单独存,不覆盖主堡坐标(迁城/出征坐标仍以 castle_x/y 为准)
    self.aoi_center_x, self.aoi_center_y = x, y

    local mode = opts.send_pos
        or (self.opts and self.opts.aoi_send_pos)
        or DEFAULT.aoi_send_pos
    local wire_x, wire_y = 0, 0
    if mode == "always" or (mode == "auto" and not (x == cx and y == cy)) then
        local scale = as_int(opts.pos_scale
            or (self.opts and self.opts.aoi_pos_scale)
            or DEFAULT.aoi_pos_scale, 1)
        if scale <= 0 then scale = 1 end
        wire_x, wire_y = x * scale, y * scale
    end
    if wire_x < 0 then wire_x = 0 end
    if wire_y < 0 then wire_y = 0 end

    -- 视角要变了:清空旧视野缓存,进入等待分片状态
    local aoi = self:get_aoi()
    if aoi then aoi:begin_refresh(self.scenes or 0, x, y) end

    local wait = as_int(opts.refresh_timeout
        or (self.opts and self.opts.aoi_refresh_timeout)
        or DEFAULT.aoi_refresh_timeout, 8)
    self.aoi_wait_until = os.time() + wait

    logf("setAoiPos view=(%d,%d) wire=(%d,%d) scene=%s",
        x, y, wire_x, wire_y, tostring(self.scenes))

    return "setAoiPos", {
        x = wire_x,
        y = wire_y,
        lod = as_int(opts.lod or (self.opts and self.opts.aoi_lod) or DEFAULT.aoi_lod, 1),
        sceneId = self.scenes or 0,
    }
end

-- 首次设置 aoi(Python setAoiPosFirst):
-- 未进场景 -> 先 enterScene;已进场景 -> 发 setAoiPos
-- 主堡等级不足时跳过(等级取不到 -1 时不拦,对应 Python 注释掉的主堡等级判断)
function SceneTask:set_aoi_pos_first()
    if self.set_aoi then return nil end
    if self:is_waiting() then return nil end

    local castle_lv = building_lv(self.sync_data, DEFAULT.castle_build_id)
    if castle_lv >= 0 and castle_lv < DEFAULT.castle_lv_min then
        logf("castle_lv %d < %d, skip scene", castle_lv, DEFAULT.castle_lv_min)
        return nil, { err = ERR.LOWER_CASTLE_LV, reason = "castle level too low" }
    end

    if not self.enter_scene then
        local proto, args = self:do_enter_scene()
        if proto then return proto, args end
        if args and args.err then return nil, args end
    end

    self:refresh_castle_pos()
    return self:set_aoi_pos(self.castle_x, self.castle_y)
end

-- 场景动作统一前置:未进场景(或 aoi 未就绪)时先补 enterScene / setAoiPos
-- 返回 (nil) 表示已在场景内,可继续发业务请求;
-- 返回 (proto, args) 表示本步应发这个前置请求;
-- 返回 (nil, {err=..}) 表示前置条件不满足(如主堡等级不足),本步跳过。
function SceneTask:ensure_scene()
    if self.set_aoi then return nil end
    return self:set_aoi_pos_first()
end

-- 刷新主堡坐标(world.castleX / castleY)
function SceneTask:refresh_castle_pos()
    local world = get_world(self.sync_data)
    if type(world) == "table" then
        self.castle_x = as_int(world.castleX, self.castle_x or 0)
        self.castle_y = as_int(world.castleY, self.castle_y or 0)
    end
    return self.castle_x, self.castle_y
end

----------------------------------------------------------------------
-- 服务器开放怪等级(对应 Python get_max_monster_lv)
----------------------------------------------------------------------
function SceneTask:get_max_monster_lv()
    local day = server_day(self.sync_data)
    local map = def.SERVER_MAX_MONSTER
    for _, need_day in ipairs(def.server_max_monster_keys) do
        if day >= need_day then return map[need_day] end
    end
    return nil
end

----------------------------------------------------------------------
-- 场景对象搜索
----------------------------------------------------------------------

-- 搜索普通怪:findSceneObj 48,objType 131
-- monster_lv 传 0/nil 表示「打当前可打的最高等级」
function SceneTask:find_scene_obj_monster(monster_lv, obj_ids)
    if self:is_waiting() then return nil end

    monster_lv = as_int(monster_lv, 0)
    self.server_max_monster = self:get_max_monster_lv() or 0
    self.monster_max_lv = max_kill_monster_lv(self.sync_data)

    local lv
    if monster_lv > 0 then
        -- 目标等级不超过自身可打等级
        lv = (monster_lv <= self.monster_max_lv) and monster_lv or self.monster_max_lv
    else
        lv = self.monster_max_lv
    end
    if lv < 1 then lv = 1 end
    self.monster_obj_id = def.MONSTER_CFG_BASE + lv - 1

    -- 目标等级超过服务器开放上限:不是错误,等服务器开放
    if monster_lv > 0 and monster_lv > self.server_max_monster then
        return self:wait_next_day(string.format(
            "monster_lv %d > server_max %d", monster_lv, self.server_max_monster))
    end

    logf("findSceneObj monster cfg=%d (lv=%d, self_max=%d, server_max=%d)",
        self.monster_obj_id, lv, self.monster_max_lv, self.server_max_monster)

    return "findSceneObj", {
        objType = OBJ_TYPE.MONSTER,
        objCfgId = self.monster_obj_id,
        isFullRes = false,
        isIncludeOccupyRes = false,
        isRadar = false,
        objIds = obj_ids or {},
    }
end

-- 搜索 pvp 目标(个人 pvp 副本),对应 Python findSceneObjMonsterPvp
-- pvp_type: 1 积分怪 2 侦察 3 城堡(按积分等级) 4 其他城堡
function SceneTask:find_scene_obj_monster_pvp(pvp_type)
    pvp_type = as_int(pvp_type, 0)
    if pvp_type <= 0 then pvp_type = util.rand_int(1, 4) end

    local score_lv = util.rand_int(1, 3)
    local obj_id, obj_type
    if pvp_type == 1 then
        obj_id, obj_type = 13001 + score_lv - 1, OBJ_TYPE.MONSTER
    elseif pvp_type == 2 then
        obj_id, obj_type = 13, OBJ_TYPE.BUILDING
    elseif pvp_type == 3 then
        if score_lv == 1 then
            obj_id, obj_type = 11, OBJ_TYPE.PVP_BUILD
        elseif score_lv == 2 then
            obj_id, obj_type = 7, OBJ_TYPE.PVP_BUILD
        else
            obj_id, obj_type = 2, OBJ_TYPE.PVP_BUILD
        end
    else
        obj_id, obj_type, score_lv = 12, OBJ_TYPE.PVP_BUILD, 4
    end

    return "findSceneObj", {
        objType = obj_type,
        objCfgId = obj_id,
        isFullRes = false,
        isIncludeOccupyRes = false,
        isRadar = false,
        objIds = {},
        scoreResourceLv = score_lv,
    }
end

-- 搜索 BOSS:findSceneObj 48,objType 132
function SceneTask:find_scene_obj_boss(boss_obj_id, obj_ids)
    if boss_obj_id then
        self.boss_obj_id = as_int(boss_obj_id, self.boss_obj_id)
    end
    return "findSceneObj", {
        objType = OBJ_TYPE.BOSS,
        objCfgId = self.boss_obj_id,
        isFullRes = false,
        isIncludeOccupyRes = false,
        isRadar = false,
        objIds = obj_ids or {},
    }
end

-- 搜索资源点:findSceneObj 48,objType 2
-- 30001农场 30011伐木场 30021岩石矿 30031金币矿
function SceneTask:find_scene_obj_res(res_obj_id)
    if res_obj_id then
        self.res_obj_id = as_int(res_obj_id, self.res_obj_id)
    end
    return "findSceneObj", {
        objType = OBJ_TYPE.RES,
        objCfgId = self.res_obj_id,
        isIncludeOccupyRes = false,
        isRadar = false,
        objIds = {},
    }
end

-- 对象详情:getObjDetailInfo 55(主要用于查询建筑类对象)
function SceneTask:get_obj_detail_info(obj_id)
    return "getObjDetailInfo", { objId = obj_id }
end

-- 据点列表:getBuffHoldList 60
function SceneTask:get_buff_hold_list()
    return "getBuffHoldList", {}
end

-- 设置自动加入集结:setAutoRallyInfo 59
function SceneTask:set_auto_rally_info(is_open)
    is_open = as_bool(is_open, true)
    self.set_auto_rally = true
    return "setAutoRallyInfo", {
        isOpen = is_open,
        addTroopType = 0,
        selectedBoss = DEFAULT.auto_rally_boss,
    }
end

----------------------------------------------------------------------
-- 出征部队组建
-- 对应 Python army_task.set_troop_army_random_info / hero_task.set_troop_hero_info
----------------------------------------------------------------------

-- 取兵种表:cfgId -> 数量
local function army_table(sync_data)
    local out = {}
    local armys = (sync_data and sync_data.armys) or {}
    if type(armys) ~= "table" then return out end
    for k, v in pairs(armys) do
        local cfg_id = as_int(k, 0)
        local num = 0
        if type(v) == "table" then
            num = as_int(v.num or v.value, 0)
        else
            num = as_int(v, 0)
        end
        if cfg_id > 0 and num > 0 then out[cfg_id] = num end
    end
    return out
end

-- 带兵上限:优先属性表(attribute key -> value),取不到用默认值
function SceneTask:get_troop_capacity(troop_type)
    -- 联调/压测都能临时指定:默认的 1500 打玩家主堡几乎必然被瞬间打回,
    -- 表现成「部队到了主堡旁边不动」,很容易误判成派兵没生效
    local override = tonumber(os.getenv("WRK_ARMY_CAPACITY") or "")
    if override and override > 0 then return math.floor(override) end

    local is_collect = (troop_type == ADD_TROOP.COLLECT)
    local attr_id = is_collect and DEFAULT.attr_capacity_res or DEFAULT.attr_capacity_battle

    if attr_id and attr_id > 0 then
        local attr = self.sync_data and self.sync_data.attributes
        local v = as_int(type(attr) == "table" and attr[attr_id] or nil, 0)
        if v > 0 then
            logf("带兵上限: 属性[%s]=%d", tostring(attr_id), v)
            return v
        end
        logf("⚠ 带兵上限: 属性表里没有 [%s],退回默认值 %d(检查 scene_def.DEFAULT.attr_capacity_*)",
            tostring(attr_id), is_collect and DEFAULT.capacity_res or DEFAULT.capacity_battle)
    end

    if is_collect then return DEFAULT.capacity_res end
    return DEFAULT.capacity_battle
end

-- 随机组兵:按兵种数量从多到少取若干种,各按上限三等分带兵
-- 对应 Python set_troop_army_random_info
--
-- ⚠ 编码形态:c2s.sproto 里 army 是 `*ComArmyIdAndNum()`,空括号 = sproto 的
-- 「map」声明(sprotoparser 把 key=="" 的数组字段标成 map,key 取最小 tag 的字段),
-- 因此 Lua 侧必须是 { [armyCfgId] = num } 这种纯映射表;写成 {{id=..,num=..}}
-- 会被 C 编码器当成 map 的 entry 表,报 ".num[0] is not an integer (Is a table)"。
function SceneTask:build_army_info(troop_type, opts)
    opts = opts or {}
    troop_type = troop_type or ADD_TROOP.BATTLE

    local armys = army_table(self.sync_data)
    local list = {}
    for cfg_id, num in pairs(armys) do
        list[#list + 1] = { id = cfg_id, num = num }
    end
    table.sort(list, function(a, b) return a.num > b.num end)

    local kind = as_int(opts.army_kind, DEFAULT.army_kind)
    if kind < 1 then kind = 1 end
    local capacity = as_int(opts.total_capacity, self:get_troop_capacity(troop_type))

    local out = {}
    -- 参与出征的兵种数:配置值(默认 3)与实际拥有的兵种数取小。
    -- ⚠ 早期按「配置的 kind」均分:账号只有 1 个兵种时只带 capacity/kind,
    -- 真机表现就是「8 万兵却只带 495 出征」(1500/3 - 5)。必须按实际兵种数均分。
    local n = math.min(kind, #list)
    if n > 0 then
        -- 留 5 个余量:服务端对「超过最大带兵数」直接回 506,整队被拒比少带 5 个严重
        local budget = capacity
        if budget > 10 then budget = budget - 5 end

        local remaining = budget
        for i = 1, n do
            local item = list[i]
            local left = n - i + 1
            -- 均分剩余额度;某个兵种不够就少带,余额自然让给后面的兵种,
            -- 最终总量 = min(带兵上限, 实际拥有总数)
            local quota = math.floor(remaining / left)
            local num = math.min(quota, item.num)
            if num > 0 then
                out[item.id] = num
                remaining = remaining - num
            end
        end

        logf("出征带兵: 上限=%d 兵种数=%d 剩余额度=%d 明细=%s",
            capacity, n, remaining, (function()
                local parts = {}
                for id, num in pairs(out) do parts[#parts + 1] = tostring(id) .. "=" .. tostring(num) end
                table.sort(parts)
                return table.concat(parts, " ")
            end)())
    end

    if next(out) == nil then
        -- 无兵种数据(登录同步未就绪):退回 Python addTroop_monster 的固定兵种
        out = util.deepcopy(DEFAULT.fallback_army)
        logf("build_army_info fallback to default army")
    end
    return out
end

-- 随机取英雄出征:c2s.sproto 中 heros 同样是 map 形态 `*ComUint32Uint32()`
-- 语义:[出征槽位(1 起)] = 英雄配置 id → Lua 侧写 { [slot] = heroCfgId }
function SceneTask:build_hero_info(troop_type, count)
    local heros = (self.sync_data and self.sync_data.heros) or {}
    local ids = {}
    -- 构造英雄列表
    for cfg_id in pairs(heros) do
        local v = as_int(cfg_id, 0)
        -- 只保留正整数 ID，追加到 ids 末尾。#ids + 1 是 Lua 标准的数组追加写法
        if v > 0 then ids[#ids + 1] = v end
    end
    if #ids == 0 then return nil end

    -- 洗牌后取前 N 个(等价 Python random.sample 不重复)
    for i = #ids, 2, -1 do
        local j = util.rand_int(1, i)
        ids[i], ids[j] = ids[j], ids[i]
    end
    -- 设置出征英雄数
    count = as_int(count, DEFAULT.hero_count)

    -- 保底，防止玩家拥有英雄数量小于默认出征英雄数量
    if count > #ids then count = #ids end
    if count < 1 then count = 1 end

    local out = {}
    --设置每个英雄的出征槽位
    --把 ids 第 i 个元素赋给 out 第 i 个元素
    for i = 1, count do
        out[i] = ids[i]
    end
    return out
end

----------------------------------------------------------------------
-- 出征:addTroop 41
----------------------------------------------------------------------

-- 部队是否「已经回到家」:坐标落在自己主堡附近 **且** 这个位置已经保持了一会儿。
--
-- 为什么需要它(真机证据,2026-11-14):
--   部队走回主堡旁之后,status 往往还留在 110(MARCHING) 或 130(OCCUPY) —— 服务器
--   不再推 status=IDLE 的更新,但服务端其实已经允许重新派兵(addTroop 回 err=0,
--   返回的还是同一支 troopId)。只按 status 判「在外」就会把它当成永远没回来,
--   于是本地闸门一直挡着,压测/联调永远派不出兵。
--
-- 为什么还要「保持一会儿」:刚派出去的部队坐标也紧贴主堡,这时若判成在家,
-- 就会立刻重复 addTroop —— 正是「部队停在主堡不动」那个 bug 的成因。
function SceneTask:is_troop_home(info, troop_id)
    if type(info) ~= "table" then return false end

    local x = tonumber(info.curX or info.x)
    local y = tonumber(info.curY or info.y)
    if not x or not y then return false end          -- 没坐标(如 addTroop 本地登记)判不了

    if self.castle_x == nil or self.castle_y == nil then self:refresh_castle_pos() end
    local cx, cy = self.castle_x, self.castle_y
    if not cx or not cy then return false end

    local range = tonumber(DEFAULT.troop_home_range) or 1.5
    local dx, dy = x - cx, y - cy
    if dx * dx + dy * dy > range * range then return false end

    -- 同一个坐标要停留够久才算「真的到家」
    local key = tostring(troop_id or info.id or (x .. "," .. y))
    local now = os.time()
    self.home_pos_at = self.home_pos_at or {}
    local rec = self.home_pos_at[key]
    if not rec or rec.x ~= x or rec.y ~= y then
        self.home_pos_at[key] = { x = x, y = y, since = now }
        return false
    end
    return (now - rec.since) >= as_int(DEFAULT.troop_home_secs, 10)
end

-- 这支部队是否已经彻底没了(回城被移除 / 全灭)。
-- 编队是否空闲以它为准:弱号带兵上限低,打高等级目标必被全灭,
-- 服务器随后不再推「回城」—— 只认回城就会永远等下去。
function SceneTask:is_troop_gone(troop_id)
    local sd = self.sync_data
    if type(sd) ~= "table" or troop_id == nil then return false end
    if type(sd.is_troop_gone) == "function" then
        local ok, gone = pcall(sd.is_troop_gone, sd, troop_id)
        if ok then return gone == true end
    end
    local k = as_int(troop_id, 0)
    if k == 0 then return false end
    local key = (math.type and math.type(k) == "integer")
        and string.format("%d", k) or string.format("%.0f", k)
    if type(sd.troop_removed) == "table" and sd.troop_removed[key] then return true end
    if type(sd.troop_dead) == "table" and sd.troop_dead[key] then return true end
    return false
end

-- 自己的这支部队是否还在外面(行军/战斗/驻扎/采集/回城...)
-- 判据:先看是不是已经在家(位置),再看 ComTroop 的显式 moving/inBattle,最后看 status。
-- 状态枚举取自 Python scene_def.SceneObjStatusType,已核对过取值。
function SceneTask:is_troop_out(info, troop_id)
    if type(info) ~= "table" then return false end
    if info.isDead == true then return false end
    -- 已经全灭/被移除的部队不再占编队 —— AOI 里残留的场景对象也一起作废
    if self:is_troop_gone(troop_id or info.id) then return false end
    if self:is_troop_home(info, troop_id) then return false end
    -- 显式 moving 最有说服力:false = 已经停下(回城/到达),true = 在走
    if info.moving == true or info.inBattle == true then return true end
    if info.moving == false then return false end

    local st = as_int(info.status, 0)
    local tbl = def.TROOP_OUT_STATUS or {}
    return tbl[st] == true
end

-- 列出所有还在外面的己方部队(排障:为什么这次不能派兵)
-- 两个来源合并:
--   1) ComTroop 同步包(sync_data.troops) —— 字段不全,常常只有 status
--   2) AOI 视野里自己的 type=102 对象 —— 与 Python get_self_troop_info 同一判据,
--      是「我到底有没有部队在外面」最可靠的证据
function SceneTask:busy_troops()
    local out, seen = {}, {}

    local sd = self.sync_data
    if type(sd) == "table" and type(sd.troops) == "table" then
        for id, info in pairs(sd.troops) do
            if self:is_troop_out(info, id) then
                out[#out + 1] = { id = id, info = info }
                seen[tostring(id)] = true
            end
        end
    end

    local aoi = self:get_aoi()
    if aoi and type(aoi.self_troops) == "function" then
        for _, t in ipairs(aoi:self_troops(self.scenes or 0, 10)) do
            -- 视野里在家待命的部队不算「在外」(status=1),否则会永久挡住派兵
            if not seen[tostring(t.id)] and self:is_troop_out(t) then
                out[#out + 1] = { id = t.id, info = t, from_aoi = true }
                seen[tostring(t.id)] = true
            end
        end
    end

    table.sort(out, function(a, b)
        return tostring(a.id) < tostring(b.id)
    end)
    return out
end

-- 「该在走却没路径」的部队 = 卡住了(Python troop_check 的 check path failed)
-- 现象:位置钉在主堡旁边不动、status 还是 MARCHING,之后所有 addTroop 都被拒(575)
function SceneTask:stuck_troops()
    local out = {}
    local sd = self.sync_data
    if type(sd) ~= "table" or type(sd.troops) ~= "table" then return out end
    local moving = def.TROOP_MOVING_STATUS or {}
    for id, info in pairs(sd.troops) do
        if type(info) == "table" then
            local st = as_int(info.status, 0)
            local n_path = type(info.path) == "table" and #info.path or 0
            if moving[st] and n_path == 0 and info.inBattle ~= true then
                out[#out + 1] = { id = id, info = info }
            end
        end
    end
    return out
end

-- 卡死判定(视野版):坐标长时间不动。
--
-- 为什么要单独一套:真机上卡住的部队往往只出现在 AOI 视野里(sync_data.troops 里没有),
-- 而 AOI 对象从来不带 path —— 所以 stuck_troops() 那套「有状态无路径」判不出来。
--
-- ⚠ 「坐标不动」本身不足以定罪(2026-11-14 回归事故):
--   部队走到目标点后进入战斗/驻扎,坐标就不再变;走出 AOI 视野后服务器也停止推送,
--   坐标同样被冻结。以前只要「行军类状态 + 15s 不动」就判卡死并 setTroopTarget 拉回主堡,
--   结果正常出征的部队刚到敌方主堡旁边就被拉回来 —— 表现为「到达后停住不攻击」。
--
-- 现在只有两类才算卡死,其余一律只观察不干预:
--   ① 离家僵尸:坐标贴着自己主堡(<= troop_stuck_near_range)且不动 ——
--      这就是「派完兵却停在主堡前」的那支部队(真机样本 (7.5,21.5),主堡 (6,20))
--   ② 打完不回城:远处但状态已是驻扎/采集,停住超过 troop_stuck_far_secs ——
--      战斗早该结束,它只是占着编队;这个阈值必须远大于「行军到达 + 开打」的耗时
function SceneTask:aoi_stuck_troops(hold_secs)
    hold_secs = as_int(hold_secs, DEFAULT.troop_stuck_secs)
    local near_range = tonumber(DEFAULT.troop_stuck_near_range) or 3
    local far_secs = as_int(DEFAULT.troop_stuck_far_secs, 90)
    local ended = def.TROOP_ENDED_STATUS or {}
    local out_status = def.TROOP_OUT_STATUS or {}

    local now = os.time()
    self.troop_pos_at = self.troop_pos_at or {}

    local out = {}
    local aoi = self:get_aoi()
    if not aoi or type(aoi.self_troops) ~= "function" then return out end

    if self.castle_x == nil or self.castle_y == nil then self:refresh_castle_pos() end
    local cx, cy = self.castle_x, self.castle_y

    for _, t in ipairs(aoi:self_troops(self.scenes or 0, 10)) do
        -- 这里**不能**用 is_troop_out:它把「贴家停留够久」判成在家,
        -- 而「贴家僵尸」恰恰是我们最想抓的那支部队。
        local st = as_int(t.status, 0)
        -- 没有坐标的对象判不了「动没动」:以前会按 (0,0) 处理,
        -- 于是伪造出一支「停在 (0,0) 几百秒的卡死部队」,真机上误导过排查。
        local tx, ty = tonumber(t.x), tonumber(t.y)
        if out_status[st] == true and t.isDead ~= true and not self:is_troop_gone(t.id)
            and tx ~= nil and ty ~= nil then
            local key = tostring(t.id)
            local x, y = tx, ty
            local prev = self.troop_pos_at[key]
            if not prev or prev.x ~= x or prev.y ~= y then
                self.troop_pos_at[key] = { x = x, y = y, since = now }
            else
                local held = now - prev.since
                local dh = nil
                if cx and cy then
                    local dx, dy = x - cx, y - cy
                    dh = math.sqrt(dx * dx + dy * dy)
                end
                local near = (dh ~= nil and dh <= near_range)
                if (near and held >= hold_secs)
                    or ((not near) and ended[st] and held >= far_secs) then
                    out[#out + 1] = {
                        id = t.id, x = x, y = y, held = held,
                        dist_home = dh, status = st, info = t, from_aoi = true,
                    }
                end
            end
        end
    end
    return out
end

-- 一行摘要(日志用)
function SceneTask.fmt_troop(info)
    if type(info) ~= "table" then return tostring(info) end
    local path_n = 0
    if type(info.path) == "table" then path_n = #info.path end
    return string.format(
        "status=%s moving=%s battle=%s dead=%s pos=(%s,%s) target=%s aid=%s path=%d",
        tostring(info.status), tostring(info.moving), tostring(info.inBattle),
        tostring(info.isDead), tostring(info.curX), tostring(info.curY),
        tostring(info.targetId), tostring(info.targetAid), path_n)
end

-- 组装 addTroop 请求
-- opts:
--   army        出征兵种列表 *ComArmyIdAndNum
--   heros       英雄列表 *ComUint32Uint32(可为 nil)
--   target_id   目标场景对象 id
--   target_x/y  目标坐标(可选,double)
--   is_rally    是否发起集结
--   rally_index 集结准备时间索引
--   is_radar    是否雷达部队
--   formation_id 编队 id(默认 1)
--   radar_only  true=雷达交互极简出征(subType 3/4):只带 isRadar/targetId/targetX/targetY
--               四个字段,不带 army/heros/isAutoBack/formationId;前置检查(主堡等级/busy)仍生效
function SceneTask:add_all_troop(opts)
    opts = opts or {}

    -- 主堡等级门槛:等级取不到(-1)时不拦,避免登录同步不全导致场景任务全废
    local castle_lv = building_lv(self.sync_data, DEFAULT.castle_build_id)
    if castle_lv >= 0 and castle_lv < DEFAULT.castle_lv_min then
        return nil, { err = ERR.LOWER_CASTLE_LV,
                      reason = "castle_lv " .. tostring(castle_lv) }
    end

    self:set_scene_global_sync()

    -- 记住这次用的是哪个编队:成功回包时把 troopId 绑到该编队上,
    -- 之后就能判断「这个编队还有没有部队在外面」
    self.last_formation_id = as_int(opts.formation_id, 1)

    -- 已有部队在外时不要再发 addTroop:
    -- 服务器对「部队已出征」的重复 addTroop 会回 575,或回 err=0 但沿用原来那支部队,
    -- 目标不会改成新目标 —— 现象就是「部队从主堡出发后停在主堡不动」。
    local busy = self:block_if_troop_busy(opts)
    if busy then return nil, busy end

    local is_rally = as_bool(opts.is_rally, false)
    local is_radar = as_bool(opts.is_radar, false)
    local target_id = opts.target_id
    local target_x = opts.target_x
    local target_y = opts.target_y

    -- 雷达交互极简出征(subType 3/4):服务端只认这 4 个字段,其余一律不带。
    -- isRadar 固定 true(不读 opts.is_radar);targetId 取 sceneObjId;targetX/Y 转 double。
    -- 上面的前置检查(主堡等级/busy)照常执行,与 subtype=2 的基础逻辑一致。
    if opts.radar_only then
        local rmsg = { isRadar = true }
        if target_id then rmsg.targetId = target_id end
        if target_x and target_y then
            rmsg.targetX = target_x + 0.0
            rmsg.targetY = target_y + 0.0
        end
        return "addTroop", rmsg
    end

    -- 是否「战斗后自动返回」。默认开(与客户端一致)。
    -- 联调排查用:若服务器把这个标志理解成「到了就回」,部队会在目标旁边驻扎一下
    -- 就掉头,看着像「完全没打」—— 设 WRK_NO_AUTO_BACK=1 可关掉做对照实验。
    local auto_back = os.getenv("WRK_NO_AUTO_BACK") ~= "1"

    local msg = {
        army = opts.army,
        heros = opts.heros,
        isAutoBack = auto_back,
        formationId = as_int(opts.formation_id, 1),
    }

    if target_id then msg.targetId = target_id end
    if is_rally then
        msg.isRally = true
        msg.rallyReadyMinutesIndex = as_int(opts.rally_index, DEFAULT.rally_index)
    end
    if is_radar then msg.isRadar = true end
    if target_x and target_y then
        -- targetX/targetY 在 sproto 中是 double,显式转浮点避免整数编码歧义
        msg.targetX = target_x + 0.0
        msg.targetY = target_y + 0.0
    end

    -- 空表不下发:sproto 对空 *Type 编码无意义且增大报文
    if type(msg.army) ~= "table" or next(msg.army) == nil then msg.army = nil end
    if type(msg.heros) ~= "table" or next(msg.heros) == nil then msg.heros = nil end

    return "addTroop", msg
end

-- 派兵打怪:对应 Python addMonsterTroop
-- 无目标时自动先搜索(与 Python 内部先 findSceneObjMonster 一致)
function SceneTask:add_monster_troop(opts)
    opts = opts or {}

    local target_id = opts.target_id
    local target_x, target_y = opts.target_x, opts.target_y

    if not target_id then
        local f = self.found
        if f and f.obj_type == OBJ_TYPE.MONSTER then
            target_id, target_x, target_y = f.id, f.x, f.y
        end
    end
    if not target_id then
        return self:find_scene_obj_monster(opts.monster_lv, opts.obj_ids)
    end

    local troop_type = as_int(opts.troop_type, ADD_TROOP.BATTLE)
    --设置出征编队的士兵，如果有传入数则使用传入数据；
    --若没有传入数据，则使用随机组合士兵逻辑
    local army = opts.army or self:build_army_info(troop_type, opts)
    local heros = opts.heros
    if heros == nil then
        -- 雷达部队不带英雄(对应 Python is_radar -> hero_info = {})
        if not as_bool(opts.is_radar, false) then
            --设置出征编队的英雄组合，如果有传入数则使用传入数据；
            --若没有传入数据，则使用随机组合英雄逻辑
            heros = self:build_hero_info(troop_type)
        end
    end

    self.flow_target = { id = target_id, x = target_x, y = target_y, kind = "monster" }
    logf("addMonsterTroop target=%s", tostring(target_id))

    return self:add_all_troop({
        army = army,
        heros = heros,
        target_id = target_id,
        target_x = target_x,
        target_y = target_y,
        is_rally = opts.is_rally,
        rally_index = opts.rally_index,
        is_radar = opts.is_radar,
        formation_id = opts.formation_id,
    })
end

-- 采集资源:对应 Python addResTroop(troop_type = 2)
-- 无目标时自动先搜索资源点
function SceneTask:add_res_troop(res_obj_id, opts)
    opts = opts or {}

    local target_id = opts.target_id
    local target_x, target_y = opts.target_x, opts.target_y

    if not target_id then
        local f = self.found
        if f and f.obj_type == OBJ_TYPE.RES then
            target_id, target_x, target_y = f.id, f.x, f.y
        end
    end
    if not target_id then
        return self:find_scene_obj_res(res_obj_id)
    end

    local army = opts.army or self:build_army_info(ADD_TROOP.COLLECT, opts)
    local heros = opts.heros
    if heros == nil then heros = self:build_hero_info(ADD_TROOP.COLLECT) end

    self.flow_target = { id = target_id, x = target_x, y = target_y, kind = "res" }
    self.stats.collect = self.stats.collect + 1
    logf("addResTroop target=%s", tostring(target_id))

    -- 采集不集结、不走雷达
    return self:add_all_troop({
        army = army,
        heros = heros,
        target_id = target_id,
        target_x = target_x,
        target_y = target_y,
    })
end

-- 攻打玩家城堡:对应 Python addCastleTroop
-- target_uid 需要 opts.resolve_target_by_uid 才能解析成场景对象 id
function SceneTask:add_castle_troop(opts)
    opts = opts or {}
    local target_id = opts.target_id

    if not target_id and opts.target_uid and self.opts.resolve_target_by_uid then
        target_id = self.opts.resolve_target_by_uid(self, opts.target_uid)
    end
    if not target_id then
        return nil, { err = ERR.NO_OBJ, reason = "target_id 缺失且无法由 uid 解析" }
    end

    local army = opts.army or self:build_army_info(ADD_TROOP.BATTLE, opts)
    local heros = opts.heros
    if heros == nil then heros = self:build_hero_info(ADD_TROOP.BATTLE) end

    self.flow_target = { id = target_id, kind = "castle" }
    return self:add_all_troop({
        army = army,
        heros = heros,
        target_id = target_id,
        is_rally = opts.is_rally,
        rally_index = opts.rally_index,
    })
end

-- 联盟目标派兵(据点/联盟矿):对应 Python addAllianceTroop
function SceneTask:add_alliance_troop(target_id, opts)
    opts = opts or {}
    target_id = target_id or opts.target_id
    if not target_id then
        return nil, { err = ERR.NO_OBJ, reason = "alliance target_id nil" }
    end

    local army = opts.army or self:build_army_info(ADD_TROOP.BATTLE, opts)
    local heros = opts.heros
    if heros == nil then heros = self:build_hero_info(ADD_TROOP.BATTLE) end

    self.flow_target = { id = target_id, kind = "alliance" }
    return self:add_all_troop({
        army = army,
        heros = heros,
        target_id = target_id,
        is_rally = opts.is_rally,
        rally_index = opts.rally_index,
    })
end

-- 侦察:addTroop 41,isScout = true
function SceneTask:add_scout_troop(target_id)
    if not target_id then
        return nil, { err = ERR.NO_OBJ, reason = "scout target nil" }
    end
    return "addTroop", { isScout = true, targetId = target_id }
end

----------------------------------------------------------------------
-- 部队加速:troopSpeedUp 50
----------------------------------------------------------------------

-- 刷新可加速部队列表(行军/回城/加入集结中的自家部队)
-- 对应 Python sync_data.troop_can_speed_up,本项目按 sync_data.troops 的状态现算
function SceneTask:refresh_speed_up_list()
    local list = {}
    local troops = (self.sync_data and self.sync_data.troops) or {}
    if type(troops) ~= "table" then
        self.local_troop_can_speed_up = list
        return list
    end

    for troop_id, info in pairs(troops) do
        if type(info) == "table" then
            local status = as_int(info.status or (info.troop and info.troop.status), 0)
            if status == STATUS.MARCHING
                or status == STATUS.BACK_CASTLE
                or status == STATUS.RALLY_JOINING then
                list[#list + 1] = as_int(info.id, as_int(troop_id, 0))
            end
        end
    end

    self.local_troop_can_speed_up = list
    return list
end

-- 入队一个待加速部队 id
function SceneTask:enqueue_speed_up(troop_id)
    troop_id = as_int(troop_id, 0)
    if troop_id > 0 then
        self.speed_up_queue[#self.speed_up_queue + 1] = troop_id
    end
end

-- 发一次加速请求;队列空时按可加速列表自动补充
-- 注意:Python troopSpeedUp(loop_times) 是同步循环 N 次,
-- 本项目每次只发一包,重复由任务调度驱动(避免在状态机里 sleep)
function SceneTask:next_speed_up()
    local troop_id = table.remove(self.speed_up_queue, 1)
    if not troop_id then
        local list = self:refresh_speed_up_list()
        troop_id = list[1]
    end
    if not troop_id then return nil end

    self.stats.speed_up = self.stats.speed_up + 1
    -- items2use 是 `*ComUint32Uint32()`(map 形态):[道具id] = 使用数量
    return "troopSpeedUp", {
        id = troop_id,
        items2use = { [DEFAULT.speed_up_item] = 1 },
    }
end

-- 加速指定部队(单包);troop_id 为空时用可加速列表第一个
function SceneTask:troop_speed_up(troop_id, loop_times)
    if troop_id then self:enqueue_speed_up(troop_id) end
    return self:next_speed_up()
end

-- 加速全部部队(队列满时的应急手段)
function SceneTask:speed_up_all_troop(loop_times)
    self:refresh_speed_up_list()
    for _, troop_id in ipairs(self.local_troop_can_speed_up) do
        self:enqueue_speed_up(troop_id)
    end
    return self:next_speed_up()
end

-- 随机加速一个部队
function SceneTask:speed_up_random_troop(loop_times)
    local list = self:refresh_speed_up_list()
    if #list == 0 then return nil end
    return self:troop_speed_up(list[util.rand_int(1, #list)])
end

-- 出征后顺手加速(对应 Python afterTroopSpeedUp)
function SceneTask:after_troop_speed_up()
    return self:speed_up_random_troop()
end

----------------------------------------------------------------------
-- 迁城:moveCastle 42
----------------------------------------------------------------------

-- 定点迁城,一次调用发一包
-- center_x/center_y 中心点,range_num 半径,move_times 剩余重试次数
function SceneTask:move_castle(center_x, center_y, range_num, move_times, purpose)
    center_x = as_int(center_x, DEFAULT.move_center_x)
    center_y = as_int(center_y, DEFAULT.move_center_y)
    range_num = as_int(range_num, DEFAULT.move_range)

    if self.move_times_left <= 0 then
        self.move_times_left = as_int(move_times, DEFAULT.move_times)
    end
    if self.move_times_left <= 0 then return nil end
    self.move_times_left = self.move_times_left - 1

    local pos_x = rand_between(center_x - range_num, center_x + range_num)
    local pos_y = rand_between(center_y - range_num, center_y + range_num)

    self.pending_move = { x = pos_x, y = pos_y }
    self.pending_move_purpose = purpose or "normal"
    self.stats.move = self.stats.move + 1

    return "moveCastle", {
        moveType = 1,
        x = pos_x,
        y = pos_y,
        -- resExchanges 同为 `*ComUint32Uint32()`(map):[道具id] = 数量
        resExchanges = { [DEFAULT.move_item] = 1 },
    }
end

----------------------------------------------------------------------
-- 部队校验(对应 Python troop_check)
-- 纯本地检查,不发协议:行军中的部队必须有 path,且未超时
----------------------------------------------------------------------
function SceneTask:troop_check()
    local now = os.time()
    if now - self.last_check_time < self.check_interval_time then return nil end
    self.last_check_time = now

    local problems = {}
    local troops = (self.sync_data and self.sync_data.troops) or {}
    local server_time = 0
    if self.sync_data and type(self.sync_data.get_server_time) == "function" then
        server_time = as_int(self.sync_data:get_server_time(), 0)
    end

    for troop_id, info in pairs(troops) do
        if type(info) == "table" then
            local status = as_int(info.status, 0)
            local troop = type(info.troop) == "table" and info.troop or {}
            if status == STATUS.MARCHING
                or status == STATUS.BACK_CASTLE
                or status == STATUS.RALLY_JOINING then
                local path = troop.path
                if type(path) ~= "table" or #path == 0 then
                    problems[#problems + 1] = string.format("troop_id:%s check path failed", tostring(troop_id))
                end
                local start_ts = as_int(troop.startWalkRateTS, 0)
                local total_ts = as_int(troop.initTotalTime, 0)
                if server_time > 0 and start_ts > 0 and (start_ts + total_ts) < server_time then
                    problems[#problems + 1] = string.format("troop_id:%s check time failed", tostring(troop_id))
                end
            end
        end
    end

    for _, p in ipairs(problems) do
        io.stderr:write("[scene] " .. p .. "\n")
    end
    if #problems > 0 then io.stderr:flush() end
    return problems
end

----------------------------------------------------------------------
-- 全局推送登记(对应 Python set_scene_global_sync)
-- 本项目 s2c 推送由服务端主动下发(sproto_client._handle_push 统一分发),
-- 无需向服务端声明订阅;此处仅保留登记,便于排障时核对期望的推送面
----------------------------------------------------------------------
function SceneTask:set_scene_global_sync()
    if self.set_global_spro then return end

    local pro_list, key_list = self.global_sync_pro_list, self.global_sync_key_list
    local function add_unique(list, value)
        for _, item in ipairs(list) do
            if item == value then return end
        end
        list[#list + 1] = value
    end

    add_unique(pro_list, "syncRemoveSelfTroop")
    add_unique(pro_list, "syncAddBattlePanelInfo")
    add_unique(pro_list, "syncAddSceneObj")
    add_unique(pro_list, "syncPlayerInfo")
    add_unique(key_list, "lordKillNormalMonsterStat")
    add_unique(key_list, "world")

    self.set_global_spro = true
end

----------------------------------------------------------------------
-- 响应处理:推进场景状态
-- proto_name 为本次请求的协议名,result 为解码后的响应体,err_code 为错误码
----------------------------------------------------------------------

-- 消费 findSceneObj 结果,缓存命中对象(供下一次 addTroop 使用)
function SceneTask:on_find_result(result, err_code)
    if err_code ~= ERR.SUCCESS then
        self.found = nil
        return
    end

    local objs = type(result) == "table" and result.objs or nil
    if type(objs) ~= "table" or #objs == 0 then
        self.found = nil
        logf("findSceneObj 命中 0 个对象")
        return
    end

    local obj = objs[1]
    self.found = {
        id = obj.id,
        x = obj.x,
        y = obj.y,
        cfg_id = obj.configId,
        obj_type = obj.type,
        status = obj.status,
        owner_id = obj.ownerId,
    }
    self.stats.find = self.stats.find + 1
    logf("findSceneObj 命中 id=%s type=%s cfg=%s (%s,%s)",
        tostring(obj.id), tostring(obj.type), tostring(obj.configId),
        tostring(obj.x), tostring(obj.y))
end

-- 消费 addTroop 结果
function SceneTask:on_add_troop_result(result, err_code)
    if err_code == ERR.SUCCESS then
        local troop_id = type(result) == "table" and (result.troopId or result.id) or nil
        if troop_id and self.sync_data and type(self.sync_data.clear_troop_gone) == "function" then
            -- 同一个 troopId 可能被重复使用(B447 真机每轮都回同一个 id)。
            -- 上一轮它被全灭时记过「已释放」,不清掉的话新一轮会被当成「部队已经没了」,
            -- 闸门直接放行 —— 又回到「err=0 复用旧部队、部队停在主堡」那个老 bug。
            self.sync_data:clear_troop_gone(troop_id)
        end
        if troop_id and self.sync_data and type(self.sync_data.add_check_troop) == "function" then
            -- 先登记一份最小部队信息,后续推送(syncAddSceneObj 等)会覆盖
            self.sync_data:add_check_troop(troop_id, {
                id = troop_id,
                status = STATUS.MARCHING,
            })
        end
        -- 绑定「编队 -> troopId」,下一轮靠它判断这支部队是否还在外
        self:set_formation_troop(self.last_formation_id, troop_id)
        self.found, self.flow_target = nil, nil
        self.stats.attack = self.stats.attack + 1
        logf("addTroop ok troopId=%s formation=%s",
             tostring(troop_id), tostring(self.last_formation_id))

    elseif err_code == ERR.TROOP_BUSY_575 then
        -- 575 = 编队还有部队在外,服务器直接拒。不能算「目标无效」,目标要保留,
        -- 等部队回城后同一目标还能再用 —— 所以这一步不消耗冷却。
        local ft = self.flow_target
        if ft and ft.id then self.recent_targets[ft.id] = nil end
        logf("addTroop 被拒(575 部队在外),编队 %s 等回城(目标 %s 保留)",
             tostring(self.last_formation_id), tostring(ft and ft.id))
        self.stats.busy = (self.stats.busy or 0) + 1

    elseif err_code == ERR.TROOP_MAX_QUEUE then
        -- 队列满:标记后由 step_attack_monster 优先加速腾队列
        self.troop_max_queue = true
        self.found, self.flow_target = nil, nil

    elseif err_code == ERR.NO_OBJ or err_code == ERR.CAN_NOT_FIND_OBJ
        or err_code == ERR.NOT_FOUND or err_code == ERR.CONDITION_NOT_MET then
        -- 目标无效/已被占:丢弃目标,下一轮重新搜索
        -- AOI 选靶的目标解掉冷却,否则这个 id 冷却期内都不会再被选中
        local ft = self.flow_target
        if ft and ft.id then self.recent_targets[ft.id] = nil end
        self.found, self.flow_target = nil, nil
    end
end

-- 统一响应入口
function SceneTask:on_response(proto_name, result, err_code)
    err_code = as_int(err_code, 0)
    local ok = (err_code == ERR.SUCCESS)

    if proto_name == "enterScene" then
        -- NOT_FOUND 也按「已进场景」处理:与 Python 版一致(场景已存在/该场景id不在列表里),
        -- 否则 enter_scene 永远为 false,ensure_scene 会一轮一轮重发 enterScene 卡死整条链路。
        if ok then
            self.enter_scene, self.enter_fail = true, 0
        elseif err_code == ERR.NOT_FOUND then
            self.enter_scene, self.enter_fail = true, 0
            logf("enterScene 回 NOT_FOUND(%s),按已进场景继续", tostring(err_code))
        else
            self.enter_fail = (self.enter_fail or 0) + 1
        end

    elseif proto_name == "quitScene" then
        if ok then
            self.enter_scene, self.set_aoi, self.scenes = false, false, 0
        end

    elseif proto_name == "setAoiPos" then
        if ok then
            self.set_aoi, self.enter_scene = true, true
            self:refresh_castle_pos()
            -- 视角中心登记到 AOI 池(推送里 sceneId 缺失时按这个兜底)
            local aoi = self:get_aoi()
            if aoi then
                aoi:mark_center(self.scenes or 0, self.aoi_center_x, self.aoi_center_y)
            end
        else
            self.set_aoi = false
        end

    elseif proto_name == "findSceneObj" then
        self:on_find_result(result, err_code)

    elseif proto_name == "addTroop" then
        self:on_add_troop_result(result, err_code)

    elseif proto_name == "troopSpeedUp" then
        if err_code == ERR.STATUS_ERROR or err_code == ERR.TROOP_ARRIVED then
            -- 部队已到达/状态已变:清空加速队列,下次按 sync_data 重新计算
            self.speed_up_queue = {}
        end

    elseif proto_name == "moveCastle" then
        if ok and self.pending_move then
            self.castle_x, self.castle_y = self.pending_move.x, self.pending_move.y
            -- 主堡位置变了 = 视野也变了:清空 AOI 缓存,等服务器按新位置重推
            local aoi = self:get_aoi()
            if aoi then
                aoi:begin_refresh(self.scenes or 0, self.castle_x, self.castle_y)
                self.aoi_wait_until = os.time() + DEFAULT.aoi_refresh_timeout
            end
            if self.pending_move_purpose == "medium" then
                self.move_medium_pos = true
            elseif self.pending_move_purpose == "high" then
                self.move_high_pos = true
            end
        end
        self.pending_move, self.pending_move_purpose = nil, nil

    elseif proto_name == "setAutoRallyInfo" then
        if ok then self.set_auto_rally = true end

    elseif proto_name == "getBuffHoldList" then
        self.buff_hold_list = ok and result or nil
    end

    -- 兜底:任何场景协议返回「未进入场景」,都重置 aoi 状态,下一轮重新进场景
    -- (Python 各方法里分别处理 552,这里统一收口,避免遗漏导致长期空转)
    if err_code == ERR.NOT_ENTER_SCENE then
        self.set_aoi, self.enter_scene = false, false
        logf("NOT_ENTER_SCENE(552), 重置 aoi 状态待重进场景")
    end

    if not ok then
        self.stats.fail = self.stats.fail + 1
    end

    return err_code
end

----------------------------------------------------------------------
-- 单步业务流:供任务调度 / xlsx 用例反复驱动
----------------------------------------------------------------------

-- 让一支部队改走指定坐标(默认 = 自己主堡),用于把卡住的部队拉回来。
--
-- 背景:真机上出现过「部队从主堡出发后停住不动」status 一直是 MARCHING,
-- 之后同一编队的 addTroop 全被拒(575),账号等于废掉。此时唯一可能自救的办法
-- 是给它重新设一个目标,让它重算路径回家 —— 对应协议 setTroopTarget 78
-- (「设置部队目标」,带 targetX/targetY 时是自由行军)。
--
-- 注意:这是试探性自救,服务器是否接受取决于服务端实现;
-- 调用方要自己观察部队是否真的移动/消失,不要把返回值当成功。
function SceneTask:recover_troop(troop_id, opts)
    opts = opts or {}
    if troop_id == nil then
        return nil, { err = "NO_TROOP", reason = "没有指定要召回的部队" }
    end

    local x, y = opts.x, opts.y
    if x == nil or y == nil then
        self:refresh_castle_pos()
        x, y = self.castle_x, self.castle_y
    end
    if x == nil or y == nil then
        return nil, { err = "NO_CASTLE_POS", reason = "取不到自己主堡坐标" }
    end

    return "setTroopTarget", {
        id = troop_id,
        targetX = tonumber(x) + 0.0,   -- sproto 里是 double,显式转浮点
        targetY = tonumber(y) + 0.0,
        isAutoBack = true,
    }
end

-- 给已经在外的部队「锁定」攻击目标(setTroopTarget 78)。
--
-- 为什么需要两步(真机 2026-11-14):
--   find 链路 addTroop 直接带 targetId 打怪是有效的;
--   但对玩家主堡,部队会走到目标 3~5 格外 status=130 停一下、再 140 折返回城,
--   全程没有 syncTroopEnterBattle —— 服务器只执行了「行军到该点」。
--   客户端则是先出兵、再 setTroopTarget(targetId) 把攻击目标锁死。
--   这个协议带 targetId,而我们之前的 recover_troop 只发了坐标(自由行军)。
function SceneTask:set_troop_target(troop_id, target)
    if troop_id == nil then
        return nil, { err = "NO_TROOP", reason = "没有部队 id" }
    end
    if type(target) ~= "table" or target.id == nil then
        return nil, { err = "NO_TARGET", reason = "没有目标" }
    end
    return "setTroopTarget", {
        id = troop_id,
        targetId = target.id,
        targetX = tonumber(target.x or 0) + 0.0,
        targetY = tonumber(target.y or 0) + 0.0,
        isAutoBack = true,
    }
end

-- 统计采集中的部队数(对应 Python len(sync_data.all_res_troop))
function SceneTask:count_res_troops()
    local n = 0
    local troops = (self.sync_data and self.sync_data.troops) or {}
    for _, info in pairs(troops) do
        if type(info) == "table" then
            local status = as_int(info.status, 0)
            local collect = info.collect or (type(info.troop) == "table" and info.troop.collect)
            if status == STATUS.COLLECT or collect then n = n + 1 end
        end
    end
    return n
end

-- 记录「编队 -> 部队 id」:同一编队每次派兵返回的 troopId 是恒定的(真机验证过),
-- 所以记住它就能判断「这个编队是不是还有部队在外面」。
-- 记录带时间戳:sync_data 里的状态可能一直是 login/addTroop 时登记的 MARCHING,
-- 万一回城推送丢了,没有时间戳就会永久挡住派兵 —— 必须有阀门。
function SceneTask:set_formation_troop(formation_id, troop_id)
    if troop_id == nil then return end
    self.formation_troops = self.formation_troops or {}
    self.formation_troops[as_int(formation_id, 1)] = { id = troop_id, at = os.time() }
end

function SceneTask:formation_troop(formation_id)
    local map = self.formation_troops or {}
    local rec = map[as_int(formation_id, 1)]
    if type(rec) ~= "table" then return nil end
    local sd = self.sync_data
    local info = nil
    if type(sd) == "table" and type(sd.troops) == "table" then info = sd.troops[rec.id] end
    return rec.id, info, rec
end

-- 视野里「自己的、且确实在外」的部队(在家待命的 type=102 不算)
function SceneTask:aoi_out_troop(scene_id)
    local aoi = self:get_aoi()
    if not aoi or type(aoi.self_troops) ~= "function" then return nil end
    for _, t in ipairs(aoi:self_troops(scene_id or self.scenes or 0, 10)) do
        if self:is_troop_out(t) then return t end
    end
    return nil
end

-- 自己的部队还在外时挡住派兵(返回 TROOP_BUSY 的 args,否则 nil)
--
-- 为什么必须挡:服务器对「编队还有部队在外」的 addTroop 要么回 575 直接拒,
-- 要么回 err=0 但沿用原来那支部队(目标不变)。后者最坑 —— 调用方以为出征成功,
-- 实际部队根本不会去新目标,界面上看就是「部队从主堡出发后停在主堡不动」。
--
-- 判定两个来源(任一命中即视为在外):
--   1) 本编队已知的 troopId 在 sync_data.troops 里且状态是「在外」
--   2) 视野里有自己的出征部队对象(type=102 且确实在外,与 Python get_self_troop_info 一致)
--
-- 阀门:来源 1 的记录超过 troop_busy_max 秒、且视野里也看不到这支部队时,
-- 认为回城推送丢了 —— 清掉记录放行,让服务器自己去判(575 有上层兜底),避免永久卡死。
function SceneTask:block_if_troop_busy(opts)
    opts = opts or {}
    if not as_bool(opts.check_busy, DEFAULT.troop_busy_check) then return nil end

    local fid = as_int(opts.formation_id, 1)
    local tid, info, rec = self:formation_troop(fid)
    local in_view = self:aoi_out_troop(self.scenes)
    local busy_id, busy_info

    if tid and info and self:is_troop_out(info, tid) then
        local age = rec and rec.at and (os.time() - rec.at) or 0
        if age > as_int(DEFAULT.troop_busy_max, 300) and not in_view then
            logf("编队 %s 的部队 %s 记录已陈旧(%ds)且视野内看不到,清记录放行",
                 tostring(fid), tostring(tid), age)
            self.formation_troops[fid] = nil
            tid = nil
        else
            busy_id, busy_info = tid, info
        end
    elseif tid then
        -- sync_data 里没有这支部队,有两种可能,不能一律当「已回城」:
        --   a) 回城推送到了 → 记录该作废
        --   b) 它走出了 AOI 视野,本地彻底看不到它 → **绝不能放行**
        -- 真机就是这么漏过一次:部队卡在家门外 3.7 格,sync_data 里没有它、
        -- 视野里也没有它,于是被当成回城,addTroop 回 err=0 并沿用旧部队(目标不变)。
        local found = nil
        local aoi = self:get_aoi()
        if aoi and type(aoi.self_troops) == "function" then
            for _, t in ipairs(aoi:self_troops(self.scenes or 0, 20)) do
                if as_int(t.id, 0) == as_int(tid, 0) then found = t break end
            end
        end
        local age = rec and rec.at and (os.time() - rec.at) or 0
        local max_age = as_int(DEFAULT.troop_busy_max, 300)

        local sd = self.sync_data
        local removed = type(sd) == "table" and sd.troop_removed or nil
        if removed and removed[tostring(tid)] then
            -- 收到 syncRemoveSelfTroop:这支部队真的没了(回城/被清),记录作废
            self.formation_troops[fid] = nil
        elseif self:is_troop_gone(tid) then
            -- 收到 syncTroopDeaded(全灭):编队同样已经释放。
            -- 这一条以前没接,弱号打输一次就再也派不出兵(等满 300s 才靠陈旧阀放行)。
            self.formation_troops[fid] = nil
        elseif found and not self:is_troop_out(found, tid) then
            -- 视野里能看到它,而且判定已经在家 → 记录作废
            self.formation_troops[fid] = nil
        elseif age > max_age then
            logf("编队 %s 的部队 %s 记录已陈旧(%ds)且无回城证据,清记录放行",
                 tostring(fid), tostring(tid), age)
            self.formation_troops[fid] = nil
        else
            busy_id, busy_info = tid, found      -- 保守:没有证据证明它回来了
        end
    end

    if not busy_id and in_view then
        busy_id, busy_info = in_view.id, in_view
    end

    if not busy_id then
        self.busy_log_at = nil
        return nil
    end

    local now = os.time()
    if not self.busy_log_at or now >= self.busy_log_at then
        self.busy_log_at = now + 5
        logf("部队还在外(id=%s %s),暂不派兵", tostring(busy_id), SceneTask.fmt_troop(busy_info))
    end
    return {
        err = "TROOP_BUSY", troop_id = busy_id,
        busy = { { id = busy_id, info = busy_info } },
        reason = string.format("编队 %s 的部队 %s 仍未回城", tostring(fid), tostring(busy_id)),
    }
end

-- 单步打怪:确保 aoi -> 队列满则加速 -> 有目标则出征,否则搜索
function SceneTask:step_attack_monster(opts)
    opts = opts or {}
    if self:is_waiting() then return nil end

    if not self.set_aoi then
        local proto, args = self:set_aoi_pos_first()
        if proto then return proto, args end
    end

    if self.troop_max_queue then
        self.troop_max_queue = false
        local proto, args = self:speed_up_all_troop()
        if proto then return proto, args end
    end

    -- 部队还在外:本步不产包(否则服务器会沿用旧部队回 err=0,目标不变)
    local busy = self:block_if_troop_busy(opts)
    if busy then return nil, busy end

    return self:add_monster_troop(opts)
end

-- 当前攻击模式(find / aoi)与它的来源(日志用)
-- 模式是全局开关,解析优先级见 scene_def.resolve_attack_mode;
-- 显式传 opts.attack_mode 时以入参为准(允许单条用例临时覆盖全局)。
function SceneTask:get_attack_mode(opts)
    local explicit = type(opts) == "table" and opts.attack_mode or nil
    local mode, source = def.resolve_attack_mode(explicit)
    self.attack_mode, self.attack_mode_source = mode, source
    return mode, source
end

-- 统一攻击入口:按开关走 find 或 aoi,调用方不用再关心是哪条链路
--   find -> step_attack_monster(findSceneObj 搜怪)
--   aoi  -> step_attack_aoi(视野内按类型/权重选靶,内部在拿不到推送时自动回退 find)
function SceneTask:step_attack(opts)
    opts = opts or {}
    local mode, source = self:get_attack_mode(opts)
    if mode == def.ATTACK_MODE.AOI then
        if self.attack_mode_logged ~= mode then
            self.attack_mode_logged = mode
            logf("攻击模式: aoi(视野内选靶) 来源=%s", tostring(source))
        end
        return self:step_attack_aoi(opts)
    end
    if self.attack_mode_logged ~= mode then
        self.attack_mode_logged = mode
        logf("攻击模式: find(findSceneObj 搜怪) 来源=%s", tostring(source))
    end
    return self:step_attack_monster(opts)
end

-- 单步采集:确保 aoi -> 采集队列未满 -> 有目标则出征,否则搜索
function SceneTask:step_collect_res(opts)
    opts = opts or {}
    if self:is_waiting() then return nil end

    if not self.set_aoi then
        local proto, args = self:set_aoi_pos_first()
        if proto then return proto, args end
    end

    local max_res = as_bool(opts.day_task, false) and DEFAULT.max_res_troop_day
                                                   or DEFAULT.max_res_troop
    if self:count_res_troops() >= max_res then
        logf("采集队列已满(%d),跳过", max_res)
        return nil
    end

    local res_obj_id = as_int(opts.res_obj_id, 0)
    if res_obj_id <= 0 then
        -- 按资源类型 + 剩余量选小/大资源点(对应 Python addResTroopTimes)
        local res_type = as_int(opts.res_type, 0)
        if res_type <= 0 then res_type = def.pick_res_type() end
        local ids = def.RES_OBJ_ID_DEF[res_type]
        if ids then
            local res_count = as_int(opts.res_count, 0)
            res_obj_id = (res_count < DEFAULT.res_count_small) and ids[1] or (ids[2] or ids[1])
        else
            res_obj_id = DEFAULT.res_obj_id
        end
    end

    return self:add_res_troop(res_obj_id, opts)
end

-- 单步迁城:按打怪等级选择中级/高级资源区(对应 Python addMonsterTroopTimes 迁城段)
function SceneTask:step_move_castle(opts)
    opts = opts or {}
    if self:is_waiting() then return nil end

    if not self.set_aoi then
        local proto, args = self:set_aoi_pos_first()
        if proto then return proto, args end
    end

    local monster_lv = as_int(opts.monster_lv, 0)
    local center_x, center_y, purpose
    if monster_lv >= 13 and monster_lv < 20 then
        if self.move_medium_pos then return nil end
        center_x, center_y = def.pick_pos(def.res_medium_pos)
        purpose = "medium"
    elseif monster_lv > 21 then
        if self.move_high_pos then return nil end
        center_x, center_y = def.pick_pos(def.res_large_pos)
        purpose = "high"
    else
        center_x, center_y = def.pick_pos(def.move_pos_list)
        purpose = "normal"
    end

    if not center_x then return nil end
    return self:move_castle(center_x, center_y, opts.range_num, opts.move_times, purpose)
end

----------------------------------------------------------------------
-- AOI 视野选目标并出征
--
-- 需求落点:沙盘里客户端拿不到视野外的对象,必须靠 setAoiPos 把视角挪过去,
-- 服务器随后用 syncAoiUpdateData 推该区域视野内的对象(scene_aoi 收口)。
-- 本段在「视野对象池」里按 目标类型 / 敌对(非自己、非同盟) / 半径 / 状态 筛选,
-- 再按「指定类型随机」或「类型加权随机」选一个目标派兵攻击。
----------------------------------------------------------------------

-- 目标类型参数归一,三种写法都支持:
--   "monster,boss"                 字符串
--   { "monster", "boss" }          数组
--   { monster = true, boss = true } 映射
-- 返回 { monster=true, ... };无法识别返回 nil(表示不限制类型)
local function parse_target_types(v)
    if v == nil then return nil end

    local out = {}
    local function add(name)
        name = string.lower(tostring(name))
        for _, cls in ipairs(def.TARGET_TYPE_ORDER) do
            if cls == name then out[cls] = true; return end
        end
    end

    if type(v) == "string" then
        for name in string.gmatch(v, "[%a]+") do add(name) end
    elseif type(v) == "table" then
        for k, val in pairs(v) do
            if type(k) == "number" then
                if type(val) == "string" then add(val) end
            elseif val then
                add(k)
            end
        end
    end

    if next(out) == nil then return nil end
    return out
end

-- 从当前 AOI 视野里挑一个攻击目标
-- opts:
--   target_type            固定类型("monster" / "monster,boss" / {...}),nil = 用权重
--   type_weights           类型权重表,缺省 def.DEFAULT.aoi_type_weights
--   radius                 筛选半径(格),0/缺省 = 不限(只用服务器视野)
--   include_res            是否把资源点也当攻击目标(默认否)
--   skip_rallied           跳过已有集结在打的怪(默认 true)
--   monster_neutral_only   只打无主怪
-- 返回 target({obj,cls,dist,id}), nil|reason
-- 组装 aoi 选靶参数(pick 与 explain 共用,保证「诊断口径」= 「选靶口径」)
local function build_aoi_opts(self, opts)
    opts = opts or {}
    return {
        types = parse_target_types(opts.target_type),
        type_weights = (type(opts.type_weights) == "table") and opts.type_weights or nil,
        x = self.aoi_center_x,
        y = self.aoi_center_y,
        radius = as_int(opts.radius, DEFAULT.aoi_radius),
        include_res = opts.include_res,
        skip_rallied = opts.skip_rallied,
        monster_neutral_only = opts.monster_neutral_only,
        exclude = self.recent_targets,
    }
end

function SceneTask:pick_aoi_target(opts)
    opts = opts or {}

    local aoi = self:get_aoi()
    if not aoi then return nil, "aoi pool nil" end

    local scene_id = self.scenes or 0
    if not aoi:is_ready(scene_id) then
        return nil, "AOI 视野数据未就绪"
    end

    return aoi:pick(scene_id, build_aoi_opts(self, opts))
end

-- 过滤链路对账(排障:视野里有什么 / 被什么条件剔掉 / 最后能选什么)
function SceneTask:explain_aoi(opts)
    local aoi = self:get_aoi()
    if not aoi then return nil end
    return aoi:explain(self.scenes or 0, build_aoi_opts(self, opts))
end

-- 同上,直接给一行字符串(日志用)
function SceneTask:explain_aoi_line(opts)
    local aoi = self:get_aoi()
    if not aoi then return "no-aoi" end
    return aoi:explain_line(self.scenes or 0, build_aoi_opts(self, opts))
end

-- 对 AOI 选中的目标派兵(addTroop)
function SceneTask:add_aoi_target_troop(target, opts)
    opts = opts or {}
    if type(target) ~= "table" or type(target.obj) ~= "table" then
        return nil, { err = ERR.NO_OBJ, reason = "aoi target nil" }
    end
    local o = target.obj

    local troop_type = ADD_TROOP.BATTLE
    local army = opts.army or self:build_army_info(troop_type, opts)
    local heros = opts.heros
    if heros == nil and not as_bool(opts.is_radar, false) then
        heros = self:build_hero_info(troop_type)
    end

    self.flow_target = { id = o.id, x = o.x, y = o.y, kind = "aoi_" .. tostring(target.cls) }

    -- 冷却:同一目标一段时间内不重复派兵,避免随机反复选中同一个
    local cd = as_int(opts.attack_cooldown, DEFAULT.aoi_attack_cooldown)
    if cd > 0 and o.id then
        self.recent_targets[o.id] = os.time() + cd

        -- 长跑防膨胀:冷却表超过 512 条时清掉已过期的
        local n = 0
        for _ in pairs(self.recent_targets) do n = n + 1 end
        if n > 512 then
            local now = os.time()
            for id, ts in pairs(self.recent_targets) do
                if ts <= now then self.recent_targets[id] = nil end
            end
        end
    end

    self.stats.aoi_pick = (self.stats.aoi_pick or 0) + 1
    logf("AOI 选中目标 id=%s cls=%s dist=%s pos=(%s,%s)",
        tostring(o.id), tostring(target.cls), tostring(target.dist),
        tostring(o.x), tostring(o.y))

    return self:add_all_troop({
        army = army,
        heros = heros,
        target_id = o.id,
        target_x = o.x,
        target_y = o.y,
        is_rally = opts.is_rally,
        rally_index = opts.rally_index,
        is_radar = opts.is_radar,
        formation_id = opts.formation_id,
        -- 必须透传:调用方用 check_busy=false 表示「本地别再拦,让服务器判」
        check_busy = opts.check_busy,
    })
end

-- 换视角找目标(巡逻):以主堡为基准,按 def.aoi_scan_offset_list 依次挪动视角
-- 每个点带一点随机抖动,避免同一批账号挤在完全相同的坐标
function SceneTask:scan_aoi_pos(opts, reason)
    opts = opts or {}
    local list = def.aoi_scan_offset_list
    if type(list) ~= "table" or #list == 0 then
        return nil, { err = ERR.NO_OBJ, reason = tostring(reason) }
    end

    local cx, cy = world_castle_pos(self.sync_data)
    if cx <= 0 and cy <= 0 then cx, cy = self.aoi_center_x or 0, self.aoi_center_y or 0 end

    self.aoi_scan_index = ((self.aoi_scan_index or 0) % #list) + 1
    local off = list[self.aoi_scan_index] or { 0, 0 }

    -- 跳过「和当前视角同一个点」的偏移:视野本来就在主堡(0,0)且没目标时,
    -- 首个偏移也是 (0,0),发出去等于原地重扫,白排一轮请求。
    local cur_x = self.aoi_center_x or cx
    local cur_y = self.aoi_center_y or cy
    for _ = 1, #list do
        if (cx + off[1]) ~= cur_x or (cy + off[2]) ~= cur_y then break end
        self.aoi_scan_index = (self.aoi_scan_index % #list) + 1
        off = list[self.aoi_scan_index] or { 0, 0 }
    end
    local jitter = as_int(opts.scan_radius, DEFAULT.aoi_scan_radius)

    local nx = cx + off[1] + (jitter > 0 and util.rand_int(-jitter, jitter) or 0)
    local ny = cy + off[2] + (jitter > 0 and util.rand_int(-jitter, jitter) or 0)
    if nx < 0 then nx = 0 end
    if ny < 0 then ny = 0 end

    self.stats.aoi_scan = (self.stats.aoi_scan or 0) + 1
    logf("AOI 无可用目标(%s),挪视角到 (%d,%d) 重扫(第 %d 次)",
        tostring(reason), nx, ny, self.stats.aoi_scan)

    return self:set_aoi_pos(nx, ny, { send_pos = "always" })
end

-- 单步:AOI 视野内选目标并出征
-- 一次只产出一个请求:
--   进场景/设视角 -> (等 syncAoiUpdateData, 本步返回 nil)
--   -> 视野就绪:选靶出征;视野无目标:挪视角重扫;
--   连续等不到推送:回退老的 findSceneObj 链路(不阻塞压测)
function SceneTask:step_attack_aoi(opts)
    opts = opts or {}
    if self:is_waiting() then return nil end

    -- 1) 进场景 + 首次设视角
    if not self.set_aoi then
        local proto, args = self:set_aoi_pos_first()
        if proto then return proto, args end
        if args and args.err then return nil, args end
    end

    -- 2) 行军队列满:先加速腾队列(与打怪链路一致)
    if self.troop_max_queue then
        self.troop_max_queue = false
        local proto, args = self:speed_up_all_troop()
        if proto then return proto, args end
    end

    -- 3) AOI 拿不到数据:回退服务器搜索接口
    if self.aoi_disabled then
        return self:add_monster_troop(opts)
    end

    local aoi = self:get_aoi()
    local scene_id = self.scenes or 0

    -- 4) 等服务器把当前视野推完(isEnd 之后才算完整)
    if not (aoi and aoi:is_ready(scene_id)) then
        if os.time() < (self.aoi_wait_until or 0) then
            return nil                    -- 等推送:本步不产包,上层下一轮再来
        end

        self.aoi_timeouts = (self.aoi_timeouts or 0) + 1
        if self.aoi_timeouts >= as_int(opts.max_timeout, DEFAULT.aoi_max_timeout) then
            self.aoi_disabled = true
            io.stderr:write("[scene] syncAoiUpdateData 连续超时,回退 findSceneObj 链路\n")
            io.stderr:flush()
            return self:add_monster_troop(opts)
        end
        return self:scan_aoi_pos(opts, "视野推送超时")
    end
    self.aoi_timeouts = 0

    -- 4.5) 自己的部队还在外:本步不产包。
    -- 必须先判:否则会白选一次靶(还占掉目标冷却),发出去的 addTroop 也不会生效。
    local busy = self:block_if_troop_busy(opts)
    if busy then return nil, busy end

    -- 5) 视野内选靶
    local target, reason = self:pick_aoi_target(opts)
    if target then
        return self:add_aoi_target_troop(target, opts)
    end

    -- 6) 视野内没有合适目标:挪视角重扫
    return self:scan_aoi_pos(opts, reason)
end

----------------------------------------------------------------------
-- xlsx 用例入口:SceneTask.<method>
-- pkt 为用例的 JSON 参数(xlsx 里习惯写 camelCase),统一转成内部 snake_case
----------------------------------------------------------------------

-- camelCase -> snake_case 字段别名
local PKT_ALIAS = {
    targetId = "target_id", targetX = "target_x", targetY = "target_y",
    targetUid = "target_uid", monsterLv = "monster_lv", resObjId = "res_obj_id",
    resType = "res_type", resCount = "res_count", troopId = "troop_id",
    troopType = "troop_type", isRally = "is_rally", rallyIndex = "rally_index",
    isRadar = "is_radar", formationId = "formation_id", objId = "obj_id",
    objIds = "obj_ids", bossObjId = "boss_obj_id", pvpType = "pvp_type",
    centerX = "center_x", centerY = "center_y", rangeNum = "range_num",
    moveTimes = "move_times", isOpen = "is_open", dayTask = "day_task",
    speedTimes = "speed_times", armyKind = "army_kind", totalCapacity = "total_capacity",
    castleX = "castle_x", castleY = "castle_y",
    -- AOI 视野选目标
    targetType = "target_type", typeWeights = "type_weights", scanRadius = "scan_radius",
    attackCooldown = "attack_cooldown", includeRes = "include_res", maxTimeout = "max_timeout",
    skipRallied = "skip_rallied", monsterNeutralOnly = "monster_neutral_only",
    attackMode = "attack_mode",
}

-- 需要按整数解析的字段:64 位 id 在 xlsx 里建议写成字符串,
-- 否则 JSON 解析成 double 会丢精度(与 Python 侧遇到的坐标/id 精度问题同源)
local INT_KEYS = {
    target_id = true, target_x = true, target_y = true, target_uid = true,
    monster_lv = true, res_obj_id = true, res_type = true, res_count = true,
    troop_id = true, troop_type = true, rally_index = true, formation_id = true,
    obj_id = true, boss_obj_id = true, pvp_type = true,
    center_x = true, center_y = true, range_num = true, move_times = true,
    speed_times = true, army_kind = true, total_capacity = true,
    castle_x = true, castle_y = true,
    radius = true, scan_radius = true, attack_cooldown = true, max_timeout = true,
}

-- sproto map 字段(army / heros)的参数归一
-- xlsx 里允许三种写法,统一转成 { [整数键] = 整数值 }:
--   "230011:500,230012:300"            -- 字符串
--   { ["230011"] = 500, ["230012"] = 300 }  -- JSON 对象的键一定是字符串
--   { { id = 230011, num = 500 }, ... }     -- 老写法(元素带 id/num 或 key/value)
-- 之所以要转:JSON 的键是字符串,sproto 的 uint32 键必须是整数;
-- 而元素表写法会被 C 编码器当作 map 的 entry 表而报错。
local function normalize_pairs(v)
    if v == nil then return nil end
    local out = {}

    if type(v) == "string" then
        for pair in string.gmatch(v, "[^,;%s]+") do
            local id, num = string.match(pair, "^(%-?%d+)%s*[:=]%s*(%-?%d*)$")
            if not id then id = string.match(pair, "^(%-?%d+)$") end
            id = tonumber(id)
            num = tonumber(num) or 1
            if id and id > 0 then out[id] = (num > 0) and num or 1 end
        end
        if next(out) == nil then return nil end
        return out
    end

    if type(v) ~= "table" then return nil end

    for k, val in pairs(v) do
        local key = type(k) == "string" and tonumber(k) or k
        local num
        if type(val) == "table" then
            key = tonumber(val.id or val.key) or key
            num = tonumber(val.num or val.value)
        else
            num = tonumber(val)
        end
        if type(key) == "number" and key > 0 and num and num > 0 then
            out[key] = num
        end
    end
    if next(out) == nil then return nil end
    return out
end

-- 把用例参数归一成内部 opts 表
function M.from_pkt(pkt)
    local out = {}
    if type(pkt) ~= "table" then return out end
    for k, v in pairs(pkt) do
        local key = PKT_ALIAS[k] or k
        if type(v) == "string" and INT_KEYS[key] then
            local n = tonumber(v)
            if n then v = n end
        end
        out[key] = v
    end

    -- 出征编队参数统一成 sproto map 形态(nil 表示交给默认组队逻辑)
    if out.army ~= nil then
        out.army = normalize_pairs(out.army)
    end
    if out.heros ~= nil then
        out.heros = normalize_pairs(out.heros)
    end

    return out
end

-- 所有方法统一收成 (ctx, opts) 签名,供 xlsx 分发使用
function SceneTask:action_enter_scene(opts)
    self.scenes = 0
    self.enter_scene = false
    return self:do_enter_scene()
end

function SceneTask:action_quit_scene(opts)
    return self:quit_scene()
end

function SceneTask:action_set_aoi_pos(opts)
    opts = opts or {}
    self.set_aoi = false
    if not self.enter_scene then
        local proto, args = self:do_enter_scene()
        if proto then return proto, args end
    end
    return self:set_aoi_pos(opts.castle_x, opts.castle_y)
end

function SceneTask:action_find_monster(opts)
    opts = opts or {}
    return self:find_scene_obj_monster(opts.monster_lv, opts.obj_ids)
end

function SceneTask:action_find_boss(opts)
    opts = opts or {}
    return self:find_scene_obj_boss(opts.boss_obj_id, opts.obj_ids)
end

function SceneTask:action_find_res(opts)
    opts = opts or {}
    return self:find_scene_obj_res(opts.res_obj_id)
end

function SceneTask:action_find_pvp(opts)
    opts = opts or {}
    return self:find_scene_obj_monster_pvp(opts.pvp_type)
end

function SceneTask:action_attack_monster(opts)
    return self:add_monster_troop(opts)
end

function SceneTask:action_collect_res(opts)
    opts = opts or {}
    return self:add_res_troop(opts.res_obj_id, opts)
end

function SceneTask:action_attack_castle(opts)
    return self:add_castle_troop(opts)
end

function SceneTask:action_attack_alliance(opts)
    opts = opts or {}
    return self:add_alliance_troop(opts.target_id, opts)
end

function SceneTask:action_scout(opts)
    opts = opts or {}
    return self:add_scout_troop(opts.target_id)
end

function SceneTask:action_speed_up(opts)
    opts = opts or {}
    if opts.troop_id then
        return self:troop_speed_up(opts.troop_id, opts.speed_times)
    end
    return self:speed_up_random_troop(opts.speed_times)
end

function SceneTask:action_move_castle(opts)
    opts = opts or {}
    local purpose = "normal"
    local monster_lv = as_int(opts.monster_lv, 0)
    if monster_lv >= 13 and monster_lv < 20 then purpose = "medium"
    elseif monster_lv > 21 then purpose = "high" end
    return self:move_castle(opts.center_x, opts.center_y, opts.range_num, opts.move_times, purpose)
end

-- AOI 视野内选目标并出征(单步:可能返回 setAoiPos / addTroop / nil)
function SceneTask:action_attack_aoi(opts)
    return self:step_attack_aoi(opts)
end

-- 按「攻击模式开关」出征(推荐在 xlsx 里用这个):
--   模式 = config.attack_mode / WRK_ATTACK_MODE,或用例里加 attackMode 单条覆盖
--   同一份用例不用改,切开关即可在 find 与 aoi 两条链路之间切换。
function SceneTask:action_attack(opts)
    return self:step_attack(opts)
end

-- 只选目标不派兵,把结果写进 found 并回一行摘要(排障用)
function SceneTask:action_find_aoi_target(opts)
    local target, reason = self:pick_aoi_target(opts)
    if not target then
        return nil, { err = ERR.CAN_NOT_FIND_OBJ, reason = "aoi: " .. tostring(reason) }
    end
    self.found = {
        id = target.id, x = target.obj.x, y = target.obj.y,
        obj_type = target.obj.type, cls = target.cls,
    }
    return nil, { err = ERR.SUCCESS, reason = string.format(
        "aoi target id=%s cls=%s dist=%.1f pos=(%s,%s)",
        tostring(target.id), tostring(target.cls), target.dist or -1,
        tostring(target.obj.x), tostring(target.obj.y)) }
end

-- AOI 视野统计(不发协议,排障用)
function SceneTask:action_aoi_status(opts)
    local aoi = self:get_aoi()
    local scene_id = self.scenes or 0
    return nil, { err = ERR.SUCCESS, reason = string.format(
        "scene=%s view=(%s,%s) ready=%s scan=%d disabled=%s %s",
        tostring(scene_id), tostring(self.aoi_center_x), tostring(self.aoi_center_y),
        tostring(aoi and aoi:is_ready(scene_id)), self.stats.aoi_scan or 0,
        tostring(self.aoi_disabled), aoi and aoi:summary(scene_id) or "no-aoi") }
end

function SceneTask:action_set_auto_rally(opts)
    opts = opts or {}
    return self:set_auto_rally_info(opts.is_open)
end

function SceneTask:action_get_buff_hold(opts)
    return self:get_buff_hold_list()
end

function SceneTask:action_get_obj_detail(opts)
    opts = opts or {}
    if not opts.obj_id then
        local f = self.found
        opts.obj_id = f and f.id or nil
    end
    if not opts.obj_id then
        return nil, { err = ERR.NO_OBJ, reason = "obj_id nil" }
    end
    return self:get_obj_detail_info(opts.obj_id)
end

-- 纯本地检查,不发协议:由用例做巡检时使用
function SceneTask:action_troop_check(opts)
    self:troop_check()
    return nil, { err = ERR.SUCCESS, reason = "troop_check done" }
end

-- xlsx 用例入口:让指定部队(默认视野里第一支在外的)走回主堡
function SceneTask:action_recover_troop(opts)
    opts = opts or {}
    local id = opts.troop_id
    if id == nil then
        local t = self:aoi_out_troop(self.scenes)
        id = t and t.id
    end
    return self:recover_troop(id, opts)
end

-- 返回当前场景状态快照(排障用,不发协议)
function SceneTask:action_status(opts)
    local mode, mode_src = self:get_attack_mode()
    local reason = string.format(
        "mode=%s(%s) scene=%s enter=%s aoi=%s found=%s target=%s queue=%d speedup=%d stats{find=%d,attack=%d,collect=%d,speed=%d,move=%d,fail=%d}",
        tostring(mode), tostring(mode_src),
        tostring(self.scenes), tostring(self.enter_scene), tostring(self.set_aoi),
        tostring(self.found and self.found.id), tostring(self.flow_target and self.flow_target.id),
        #self.speed_up_queue, #self.local_troop_can_speed_up,
        self.stats.find, self.stats.attack, self.stats.collect,
        self.stats.speed_up, self.stats.move, self.stats.fail)
    return nil, { err = ERR.SUCCESS, reason = reason }
end

-- xlsx 方法名 -> 统一入口
local DISPATCH = {
    enterScene          = "action_enter_scene",
    quitScene           = "action_quit_scene",
    setAoiPos           = "action_set_aoi_pos",
    findMonster         = "action_find_monster",
    findBoss            = "action_find_boss",
    findRes             = "action_find_res",
    findPvp             = "action_find_pvp",
    attackMonster       = "action_attack_monster",
    attack              = "action_attack",      -- 按攻击模式开关走 find / aoi
    attackAoi           = "action_attack_aoi",
    findAoiTarget       = "action_find_aoi_target",
    aoiStatus           = "action_aoi_status",
    collectRes          = "action_collect_res",
    attackCastle        = "action_attack_castle",
    attackAlliance      = "action_attack_alliance",
    scout               = "action_scout",
    speedUp             = "action_speed_up",
    moveCastle          = "action_move_castle",
    setAutoRally        = "action_set_auto_rally",
    getBuffHoldList     = "action_get_buff_hold",
    getObjDetail        = "action_get_obj_detail",
    troopCheck          = "action_troop_check",
    recoverTroop        = "action_recover_troop",
    status              = "action_status",
}

-- 供 protocol_task 分发调用:返回 (协议名, 参数字表)
-- 返回 nil + {err/ reason} 表示本次不产出请求
function M.call(method, sync_data, pkt)
    local ctx = M.get(sync_data)
    if not ctx then
        return nil, { err = -1, reason = "sync_data nil" }
    end

    local fn_name = DISPATCH[method]
    if not fn_name and string.sub(tostring(method), 1, 7) == "action_" then
        fn_name = tostring(method)
    end
    local fn = fn_name and SceneTask[fn_name]
    if type(fn) ~= "function" then
        return nil, { err = -1, reason = "scene method not found: " .. tostring(method) }
    end

    -- 沙盘业务请求的前置:先进场景、再设 aoi,否则服务端一律回 552(未进场景)。
    -- 进/退场景与纯本地动作本身不做该检查,避免自我递归。
    if fn_name ~= "action_enter_scene" and fn_name ~= "action_quit_scene"
        and fn_name ~= "action_status" and fn_name ~= "action_troop_check"
        and fn_name ~= "action_aoi_status" and fn_name ~= "action_find_aoi_target" then
        local pre_proto, pre_args = ctx:ensure_scene()
        if pre_proto or pre_args then return pre_proto, pre_args end
    end

    local opts = M.from_pkt(pkt)
    local ok, proto, args = pcall(fn, ctx, opts)
    if not ok then
        return nil, { err = -1, reason = "scene dispatch error: " .. tostring(proto) }
    end
    return proto, args
end

-- 供上层在响应到达时调用(便捷封装)
function M.on_response(sync_data, proto_name, result, err_code)
    local ctx = M.get(sync_data)
    if not ctx then return nil end
    return ctx:on_response(proto_name, result, err_code)
end

----------------------------------------------------------------------
-- 任务描述:供 pressure/task_manager.lua 按权重调度
-- 每个 task 每次只产出一个请求,由状态机反复驱动
----------------------------------------------------------------------
M.all_tasks = {
    -- 攻击:确保进场景 -> 按「攻击模式开关」出征(最高权重,场景主要流量)
    -- 走 find 还是 aoi 由 config.attack_mode / WRK_ATTACK_MODE 决定,
    -- 任务名沿用 sceneAttackMonster 以保持调度配置稳定。
    {
        name = "sceneAttackMonster",
        weight = 4,
        generate_request = function(sync_data)
            local ctx = M.get(sync_data)
            if not ctx then return nil end
            local proto, args = ctx:step_attack()
            if proto then return proto, args end
            return nil
        end,
    },
    -- 采集资源
    {
        name = "sceneCollectRes",
        weight = 2,
        generate_request = function(sync_data)
            local ctx = M.get(sync_data)
            if not ctx then return nil end
            local proto, args = ctx:step_collect_res()
            if proto then return proto, args end
            return nil
        end,
    },
    -- 部队加速
    {
        name = "sceneSpeedUp",
        weight = 2,
        generate_request = function(sync_data)
            local ctx = M.get(sync_data)
            if not ctx then return nil end
            local proto, args = ctx:speed_up_random_troop()
            if proto then return proto, args end
            return nil
        end,
    },
    -- 迁城(低频:迁一次就置位,不会反复迁)
    {
        name = "sceneMoveCastle",
        weight = 1,
        generate_request = function(sync_data)
            local ctx = M.get(sync_data)
            if not ctx then return nil end
            local proto, args = ctx:step_move_castle()
            if proto then return proto, args end
            return nil
        end,
    },
    -- AOI 视野选目标并出征(默认 weight=0 不参与压测)
    -- 打开方式:把 weight 改成 >0,或在 xlsx 用例里直接写 SceneTask.attackAoi。
    -- 说明:这条任务依赖服务器下发 syncAoiUpdateData,若服务器不推会连续超时后
    -- 自动回退 findSceneObj(见 DEFAULT.aoi_max_timeout),不会卡住链路。
    {
        name = "sceneAttackAoi",
        weight = 0,
        generate_request = function(sync_data)
            local ctx = M.get(sync_data)
            if not ctx then return nil end
            local proto, args = ctx:step_attack_aoi()
            if proto then return proto, args end
            return nil
        end,
    },
}

-- 对外暴露几个纯格式/判定工具(按模块名调用:scene.fmt_troop(info))
-- 注意 SceneTask 是实例类,模块导出的是 M;不在这里挂一份,
-- 外部 scene.fmt_troop 就是 nil,调用报错又会被 C 层吞掉,表现为线程静默卡死。
M.fmt_troop    = SceneTask.fmt_troop
M.is_troop_out = SceneTask.is_troop_out
M.stuck_troops = SceneTask.stuck_troops
M.aoi_stuck_troops = SceneTask.aoi_stuck_troops

return M
