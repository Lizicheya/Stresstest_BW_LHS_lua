-- 沙盘 AOI 场景对象池
-- 解决「客户端只能看到视野内对象」这件事:
--   setAoiPos 之后,服务器把当前视野内的场景对象通过
--     syncAoiUpdateData1~5  61~65  分片全量/增量下发(newSceneObjs + removeSceneObjIds,
--                                  isFirstEnter 标记一批的开始、isEnd 标记这一批结束)
--     syncAddSceneObj1~5    70~74  单个新增
--     syncUpdateSceneObj1~5 80~84  单个更新
--     syncRemoveSceneObj1~5 90~94  单个移除
--   推给客户端。本模块把这些推送聚合成「当前视野对象池」,并按
--   目标类型 / 敌对(非同盟、非自己) / 半径 / 可攻击状态 过滤,
--   最后支持「指定类型随机」或「类型加权随机」选出一个攻击目标。
--
-- 与 scene_task 的分工:
--   scene_aoi  —— 纯数据:收推送、存对象、分类、过滤、选靶(不发任何协议)
--   scene_task —— 流程:setAoiPos 刷视野 -> 等 isEnd -> 调本模块选靶 -> addTroop
--
-- 状态按连接隔离:每个 sync_data 一个实例(弱引用 key,连接回收后自动释放)。

local def = require "scene.scene_def"
local util = require "util"

local M = {}

local TARGET = def.TARGET_TYPE

----------------------------------------------------------------------
-- 内部工具
----------------------------------------------------------------------

-- 安全取整(容忍字符串 / 浮点 / nil)
-- ⚠ 场景对象 id 是 64 位整数(约 5e18),绝不能经过浮点:
--   5.5e18 在 double 里只能表示 1024 的倍数,相邻 id 会撞成同一个键,
--   对象池直接丢对象。math.type 为 "integer" 时原样返回。
local function as_int(v, default)
    if v == nil then return default end
    if type(v) == "string" then v = tonumber(v) end
    if type(v) ~= "number" then return default end
    if math.type and math.type(v) == "integer" then return v end
    return math.floor(v + 0.5)
end

-- 安全取数(保留小数,坐标是 double)
local function as_num(v, default)
    if v == nil then return default end
    if type(v) == "string" then v = tonumber(v) end
    if type(v) ~= "number" then return default end
    return v
end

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

----------------------------------------------------------------------
-- 推送名识别
-- 协议里每个推送都有 1~5 五个副本(按细节等级拆分),名字形如
-- syncAoiUpdateData / syncAoiUpdateData2 ... 统一用「前缀 + 可选数字」匹配。
----------------------------------------------------------------------

local PUSH_PATTERNS = {
    { pattern = "^syncAoiUpdateData(%d*)$",   kind = "aoi" },
    { pattern = "^syncAddSceneObj(%d*)$",     kind = "add" },
    { pattern = "^syncUpdateSceneObj(%d*)$",  kind = "update" },
    { pattern = "^syncRemoveSceneObj(%d*)$",  kind = "remove" },
}

-- 推送名 -> "aoi" / "add" / "update" / "remove";不是场景对象推送返回 nil
function M.push_kind(name)
    if type(name) ~= "string" then return nil end
    for i = 1, #PUSH_PATTERNS do
        local it = PUSH_PATTERNS[i]
        if string.match(name, it.pattern) then return it.kind end
    end
    return nil
end

-- 是否为需要交给本模块处理的对象推送
function M.is_aoi_push(name)
    return M.push_kind(name) ~= nil
end

-- 联盟信息推送:自身联盟 id 只在这些包里,登录数据里没有(ComWorld/ComLord 都不带 aid)。
-- 不接这两个包,own_aid 永远是 0,「不打同盟」等于没写。
local ALLIANCE_PUSH = {
    "^syncAllianceLoginData$",
    "^syncAllianceInfo$",
}

function M.is_alliance_push(name)
    if type(name) ~= "string" then return false end
    for i = 1, #ALLIANCE_PUSH do
        if string.match(name, ALLIANCE_PUSH[i]) then return true end
    end
    return false
end

----------------------------------------------------------------------
-- Aoi 类
----------------------------------------------------------------------

local Aoi = {}
Aoi.__index = Aoi
M.Aoi = Aoi

function Aoi.new(sync_data)
    local self = setmetatable({}, Aoi)
    self.sync_data = sync_data

    -- sceneId -> { objs = {[objId]=ComSceneObj}, count, loading, last_update, last_end,
    --              center_x, center_y, first_at }
    self.scenes = {}
    self.active_scene = 0     -- 最近一次 setAoiPos 的场景 id(推送里 sceneId 缺失时兜底)

    -- 自己身份(用于排除自己 / 同盟)
    self.own_uid = 0
    self.own_aid = 0
    self.own_castle_obj_id = 0

    -- 嗅探到的 type 编号:简化包 ComSceneObj5 没有 castle/troop 子表,靠这里补齐
    self.troop_types = {}
    self.castle_types = {}

    -- 统计:各推送包数 / 收到 isEnd 的批次数(end 是关键字,这里用 fin)
    self.stats = { aoi = 0, add = 0, update = 0, remove = 0, fin = 0, alliance = 0 }

    self:refresh_identity()
    return self
end

----------------------------------------------------------------------
-- 身份刷新:自己 uid / 联盟 id / 自己主堡对象 id
-- 数据来源:syncLoginData 的 lord(uid) / world.castleSceneObjId;
--          联盟 id 优先取 sync_data.alliance,取不到时由自己主堡对象的 aid 反推。
----------------------------------------------------------------------

function Aoi:refresh_identity()
    local sd = self.sync_data
    if type(sd) ~= "table" then return end

    local lord = sd.lord
    if type(lord) == "table" then
        local uid = as_int(lord.uid, 0)
        if uid > 0 then self.own_uid = uid end
        -- 有的版本把联盟 id 挂在 lord 上
        local aid = as_int(lord.aid or lord.allianceId or lord.allianceID, 0)
        if aid > 0 then self.own_aid = aid end
    end

    local al = sd.alliance
    if type(al) == "table" then
        local aid = as_int(al.aid or al.id or al.allianceId, 0)
        if aid > 0 then self.own_aid = aid end
    end

    local world = sd.world
    if type(world) == "table" then
        local id = as_int(world.castleSceneObjId, 0)
        if id > 0 then self.own_castle_obj_id = id end
        local aid = as_int(world.aid or world.allianceId, 0)
        if aid > 0 then self.own_aid = aid end
    end
end

-- 从联盟推送里学自己的联盟 id(syncAllianceLoginData / syncAllianceInfo)
-- 结构:msg.allianceBasis.base.aid,增量包有时直接把 base 挂在 msg 上。
function Aoi:learn_alliance(msg)
    if type(msg) ~= "table" then return end
    self.stats.alliance = (self.stats.alliance or 0) + 1

    local basis = msg.allianceBasis
    local base = type(basis) == "table" and (basis.base or basis) or msg.base
    if type(base) ~= "table" then return end

    local aid = as_int(base.aid or base.allianceId, 0)
    if aid > 0 then self.own_aid = aid end
end

----------------------------------------------------------------------
-- 场景桶
----------------------------------------------------------------------
function Aoi:bucket(scene_id, create)
    local sid = as_int(scene_id, 0)
    if sid <= 0 then sid = self.active_scene end

    local b = self.scenes[sid]
    if not b and create then
        b = {
            objs = {},
            count = 0,
            loading = false,
            last_update = 0,
            last_end = 0,
            center_x = 0,
            center_y = 0,
            first_at = 0,
        }
        self.scenes[sid] = b
    end
    return b, sid
end

-- setAoiPos 前调用:视角要变了,清空旧区域缓存,并置 loading 等 isEnd
-- (不清空的话会选到已不可见的远处目标,addTroop 必失败)
function Aoi:begin_refresh(scene_id, x, y)
    local b, sid = self:bucket(scene_id, true)
    self.active_scene = sid

    b.objs = {}
    b.count = 0
    b.loading = true
    b.first_at = os.time()
    b.refresh_at = os.time()
    b.pushes_since_refresh = 0
    b.center_x = as_int(x, b.center_x or 0)
    b.center_y = as_int(y, b.center_y or 0)
    return b
end

-- 视角中心登记(setAoiPos 回包成功后调用)
function Aoi:mark_center(scene_id, x, y)
    local b, sid = self:bucket(scene_id, true)
    self.active_scene = sid
    b.center_x = as_int(x, b.center_x or 0)
    b.center_y = as_int(y, b.center_y or 0)
    return b
end

-- 对齐「请求里的 sceneId」和「推送里的 sceneId」
-- 两者不一定是同一个值:比如 world.scenes 存的是 {[城堡场景对象id]=地图场景id},
-- 请求用 key、推送带 value,各落一个桶会把视野数据全丢在没人读的桶里,
-- 表现为 is_ready 永远 false / objs=0。这里统一解析成「真正有数据的那个桶」。
function Aoi:resolve_scene(scene_id)
    local sid = as_int(scene_id, 0)
    local b = sid > 0 and self.scenes[sid] or nil
    if b and (b.last_update or 0) > 0 then return sid, b end

    -- 退路:找本轮刷新之后收到过推送的桶(最近更新的优先)
    local floor_ts = (b and b.refresh_at) or 0
    local best_sid, best = nil, nil
    for k, v in pairs(self.scenes) do
        local ts = v.last_update or 0
        if k ~= sid and ts > 0 and ts >= floor_ts then
            if not best or ts >= (best.last_update or 0) then
                best_sid, best = k, v
            end
        end
    end
    if best then return best_sid, best end
    return sid, b
end

-- 视野数据是否就绪
-- 正常路径:收到这一批的 isEnd(说明当前视野的对象推全了)。
-- 兼容路径:个别服务器不按 isFirstEnter/isEnd 分片,只连续发增量包 ——
--   此时收到 2 个包后也放开,否则会一直空等到超时。
function Aoi:is_ready(scene_id)
    local _, b = self:resolve_scene(scene_id)
    if not b then return false end
    if not b.loading then
        return (b.last_end or 0) > 0 or (b.last_update or 0) > 0
    end
    return (b.pushes_since_refresh or 0) >= 2
end

function Aoi:center(scene_id)
    local b = self:bucket(scene_id, false)
    if not b then return 0, 0 end
    return b.center_x or 0, b.center_y or 0
end

----------------------------------------------------------------------
-- 对象写入 / 删除
----------------------------------------------------------------------

-- 合并一个场景对象:已存在则浅合并(推送可能是部分字段),否则新增
local function merge_obj(b, obj)
    local id = as_int(obj.id, 0)
    if id == 0 then return false end

    local old = b.objs[id]
    if type(old) == "table" then
        for k, v in pairs(obj) do old[k] = v end
        return false
    end

    b.objs[id] = obj
    b.count = (b.count or 0) + 1
    return true
end

local function remove_obj(b, obj_id)
    local id = as_int(obj_id, 0)
    if id == 0 or not b.objs[id] then return false end
    b.objs[id] = nil
    b.count = math.max((b.count or 1) - 1, 0)
    return true
end

-- 从对象本身学习:type 归属 + 自己主堡的 aid/owner
function Aoi:learn(obj)
    if type(obj) ~= "table" then return end

    local t = as_int(obj.type, 0)
    if t > 0 then
        if obj.troop ~= nil then self.troop_types[t] = true end
        if obj.castle ~= nil then self.castle_types[t] = true end
    end

    local id = as_int(obj.id, 0)
    if id > 0 and id == self.own_castle_obj_id then
        local aid = as_int(obj.aid, 0)
        if aid > 0 then self.own_aid = aid end
        local owner = as_int(obj.ownerId, 0)
        if owner > 0 and self.own_uid <= 0 then self.own_uid = owner end
    end

    -- 退路:自己的主堡对象(ownerId = 自己)身上的 aid 就是我的联盟 id。
    -- 不要求 id 与 world.castleSceneObjId 相等 —— 有的服务端两者并不一致,
    -- 之前只认 id 相等,结果 own_aid 一直是 0,「不打同盟」整条过滤形同不存在。
    if self.own_uid > 0 and self.own_aid <= 0 and obj.castle ~= nil then
        local owner = as_int(obj.ownerId, 0)
        local aid = as_int(obj.aid, 0)
        if owner == self.own_uid and aid > 0 then self.own_aid = aid end
    end
end

----------------------------------------------------------------------
-- 推送入口
-- 返回 true 表示已消费(调用方不必再做其它处理)
----------------------------------------------------------------------

function Aoi:on_push(name, msg)
    local kind = M.push_kind(name)
    if not kind then
        -- 联盟包只用来学自己的 aid,不消费(交回给 sync_data 的默认处理)
        if M.is_alliance_push(name) then self:learn_alliance(msg) end
        return false
    end
    if type(msg) ~= "table" then return false end

    -- 身份可能在登录后才补齐(lord / alliance 是后续推送来的)
    self:refresh_identity()

    if kind == "aoi" then
        local b = self:bucket(msg.sceneId, true)
        self.stats.aoi = self.stats.aoi + 1
        b.pushes_since_refresh = (b.pushes_since_refresh or 0) + 1

        -- isFirstEnter:这一批分片的第一个包,旧内容作废
        if msg.isFirstEnter then
            b.objs = {}
            b.count = 0
            b.loading = true
            b.first_at = os.time()
        end

        local objs = msg.newSceneObjs
        if type(objs) == "table" then
            -- *ComSceneObj 是数组(tag 1 无主键),也兼容 map 形态,统一 pairs
            for _, o in pairs(objs) do
                if type(o) == "table" then
                    merge_obj(b, o)
                    self:learn(o)
                end
            end
        end

        local rms = msg.removeSceneObjIds
        if type(rms) == "table" then
            for _, id in pairs(rms) do remove_obj(b, id) end
        end

        b.last_update = os.time()
        if msg.isEnd then
            b.loading = false
            b.last_end = os.time()
            self.stats.fin = self.stats.fin + 1
        end
        return true
    end

    if kind == "add" or kind == "update" then
        local o = msg.sceneObj
        if type(o) ~= "table" then return true end
        local b = self:bucket(msg.sceneId, true)
        merge_obj(b, o)
        self:learn(o)
        b.last_update = os.time()
        self.stats[kind] = (self.stats[kind] or 0) + 1
        return true
    end

    -- kind == "remove"
    local b = self:bucket(msg.sceneId, false)
    if b then
        remove_obj(b, msg.id)
        b.last_update = os.time()
    end
    self.stats.remove = self.stats.remove + 1
    return true
end

----------------------------------------------------------------------
-- 分类:返回 TARGET_TYPE 里的名字,不参与选靶的返回 nil
-- 顺序讲究:先看子结构(castle / troop)再看 type ——
--   主堡即使带驻防 troop 子表也要判成 castle,不能判成部队。
----------------------------------------------------------------------

function Aoi:classify(obj)
    if type(obj) ~= "table" then return nil end
    local t = as_int(obj.type, 0)

    if obj.castle ~= nil or self.castle_types[t] then return TARGET.CASTLE end
    if obj.troop ~= nil or self.troop_types[t] then return TARGET.TROOP end

    if t == def.OBJ_TYPE.MONSTER then return TARGET.MONSTER end
    if t == def.OBJ_TYPE.BOSS then return TARGET.BOSS end
    if t == def.OBJ_TYPE.RES then return TARGET.RES end
    return nil
end

----------------------------------------------------------------------
-- 过滤条件
----------------------------------------------------------------------

-- 是不是自己的对象(自己的主堡 / 自己的部队)
function Aoi:is_self(obj)
    local id = as_int(obj.id, 0)
    if id > 0 and id == self.own_castle_obj_id then return true end

    if self.own_uid > 0 then
        local owner = as_int(obj.ownerId, 0)
        if owner > 0 and owner == self.own_uid then return true end
        local creator = as_int(obj.createUid, 0)
        if creator > 0 and creator == self.own_uid then return true end
    end
    return false
end

-- 是不是同盟玩家(同 aid);自己没联盟(aid 未知)时不做联盟过滤
function Aoi:is_same_alliance(obj)
    if self.own_aid <= 0 then return false end
    local aid = as_int(obj.aid, 0)
    return aid > 0 and aid == self.own_aid
end

-- 建「主堡坐标」索引:用来判断某支 troop 是不是城内驻军。
-- 真机证据(2026-11-14):对着 type=121 的 troop(玩家城内驻军)发 addTroop,
-- 部队行军到它旁边 2.8 格就 status=130 驻扎不动了,目标一直 IDLE —— 服务器把
-- 这次出征当成「前往该点驻扎」,根本不会开战。手动客户端打的是主堡,所以能打。
function Aoi:refresh_castle_index(scene_id)
    local _, b = self:resolve_scene(scene_id)
    local idx = {}
    if b then
        for _, o in pairs(b.objs) do
            if o.castle ~= nil or self.castle_types[as_int(o.type, 0)] then
                idx[#idx + 1] = {
                    x = as_num(o.x, 0), y = as_num(o.y, 0), id = as_int(o.id, 0),
                }
            end
        end
    end
    self._castle_idx = idx
    return idx
end

-- 最近的主堡:返回 距离, 主堡对象 id (没有主堡时返回 nil)
function Aoi:nearest_castle(x, y)
    local idx = self._castle_idx
    if not idx then return nil end
    local best, best_id
    for _, c in ipairs(idx) do
        local dx, dy = c.x - x, c.y - y
        local d2 = dx * dx + dy * dy
        if not best or d2 < best then best, best_id = d2, c.id end
    end
    if not best then return nil end
    return math.sqrt(best), best_id
end

-- 逐条判定能不能打:可选返回 nil,不可选返回剔除原因
-- 原因取值:self(自己) / ally(同盟) / garrison(城内驻军) / filter(类型策略排除) /
--           status(状态或已被选为目标) / radius(超出半径)
-- list / explain 共用这一处判定,避免「统计口径」和「选靶口径」漂移。
function Aoi:reject_reason(obj, cls, opts, d2, r2)
    opts = opts or {}

    if self:is_self(obj) then return "self" end

    if cls == TARGET.CASTLE or cls == TARGET.TROOP then
        if self:is_same_alliance(obj) then return "ally" end
        -- 城内驻军:贴在某个玩家主堡上的 troop 不能直接打(打了只会「前往驻扎」),
        -- 要打就改打那座主堡本身 —— 主堡不动,到达即开战。
        if cls == TARGET.TROOP
            and as_bool(opts.skip_garrison, def.DEFAULT.aoi_skip_garrison) then
            local d = self:nearest_castle(as_num(obj.x, 0), as_num(obj.y, 0))
            local gr = tonumber(def.DEFAULT.aoi_garrison_range) or 3
            if d and d <= gr then return "garrison" end
        end
    elseif cls == TARGET.MONSTER or cls == TARGET.BOSS then
        -- 默认怪物都打;monster_neutral_only = true 时只打无主的
        if as_bool(opts.monster_neutral_only, false)
            and as_int(obj.ownerId, 0) ~= 0 then
            return "filter"
        end
    elseif cls == TARGET.RES then
        if not as_bool(opts.include_res, false) then return "filter" end
    else
        return "filter"
    end

    -- 已被某支部队选为目标(含自己):换个目标,别重复派兵
    if obj.beSelected == true then return "status" end

    local status = as_int(obj.status, 0)
    if def.AOI_BLOCKED_STATUS[status] then return "status" end

    -- 按类型的黑名单:部队里「挂在建筑上」的那几种状态不是野外可拦截目标
    local blocked = def.AOI_BLOCKED_STATUS_BY_CLASS and def.AOI_BLOCKED_STATUS_BY_CLASS[cls]
    if blocked and blocked[status] then return "status" end

    -- 白名单只对已验证过的类型生效(怪物/BOSS);
    -- 主堡与部队的状态枚举取值不确定,不做白名单,只挡明确不可打的
    local allow = def.AOI_ATTACKABLE_STATUS[cls]
    if allow and not allow[status] then return "status" end

    if (cls == TARGET.MONSTER or cls == TARGET.BOSS)
        and as_bool(opts.skip_rallied, def.DEFAULT.aoi_skip_rallied)
        and as_int(obj.beRalliedCount, 0) > 0 then
        return "status"
    end

    if r2 and r2 >= 0 and (d2 or 0) > r2 then return "radius" end

    -- 太近的目标:派兵后 1 秒就「到了」,既验证不了行军,服务器也常直接回错码
    local min_d = tonumber(opts.min_dist) or tonumber(def.DEFAULT.aoi_min_dist) or 0
    if min_d > 0 and d2 and d2 < min_d * min_d then return "too_close" end

    return nil
end

-- 距离平方(避免每次开方)
local function dist2(obj, x, y)
    local dx = as_num(obj.x, 0) - x
    local dy = as_num(obj.y, 0) - y
    return dx * dx + dy * dy
end

----------------------------------------------------------------------
-- 列出可选目标
-- opts:
--   x / y           中心点(缺省用当前视野中心)
--   radius          半径(格),0/缺省 = 不限
--   types           { monster=true, castle=true } 允许的分类集合;nil = 全部
--   include_res     是否把资源点也算进来(默认否)
-- 返回 { { obj=, cls=, dist=, id= }, ... }(按 id 排序,便于复现)
----------------------------------------------------------------------

function Aoi:list(scene_id, opts)
    opts = opts or {}
    local _, b = self:resolve_scene(scene_id)
    local out = {}
    if not b then return out end
    self:refresh_castle_index(scene_id)   -- 供「城内驻军」判定用

    local cx = as_num(opts.x, b.center_x or 0)
    local cy = as_num(opts.y, b.center_y or 0)
    local radius = as_num(opts.radius, 0)
    local r2 = radius > 0 and (radius * radius) or -1
    local only = opts.types

    for _, o in pairs(b.objs) do
        local cls = self:classify(o)
        if cls and (not only or only[cls]) then
            local d2 = dist2(o, cx, cy)
            if not self:reject_reason(o, cls, opts, d2, r2) then
                out[#out + 1] = {
                    obj = o,
                    cls = cls,
                    dist = math.sqrt(d2),
                    id = as_int(o.id, 0),
                }
            end
        end
    end

    table.sort(out, function(a, bb) return a.id < bb.id end)
    return out
end

----------------------------------------------------------------------
-- 选目标
-- opts:
--   types          { monster=true } —— 指定只在这些类型里选(「先指定目标类型」)
--   type_weights   { troop=5, castle=4, monster=1 } —— 类型加权随机(缺省同此配比)
--   exclude        { [objId] = 到期时间戳 } —— 冷却中的目标跳过
--   radius / x / y / include_res / skip_rallied / monster_neutral_only 同 list
-- 返回 target, nil|reason
----------------------------------------------------------------------

function Aoi:pick(scene_id, opts)
    opts = opts or {}

    -- 显式指定类型时:该类型就算权重没配也按 1 处理(用户点名要它)
    local explicit = (opts.types ~= nil)

    -- 只允许攻击类:资源点需要显式 include_res 或点名 res
    local types = opts.types
    if not types then
        types = {}
        for cls in pairs(def.AOI_ATTACK_TYPES) do types[cls] = true end
    end

    local include_res = as_bool(opts.include_res, false) or (types[TARGET.RES] == true)

    local list = self:list(scene_id, {
        x = opts.x,
        y = opts.y,
        radius = opts.radius,
        types = types,
        include_res = include_res,
        skip_rallied = opts.skip_rallied,
        monster_neutral_only = opts.monster_neutral_only,
    })
    if #list == 0 then
        return nil, "视野内没有符合条件的目标"
    end

    -- 按类型分组,顺便剔除冷却中的目标
    local now = os.time()
    local exclude = opts.exclude
    local by_cls = {}
    for _, item in ipairs(list) do
        local until_ts = exclude and exclude[item.id] or nil
        if not (until_ts and until_ts > now) then
            local g = by_cls[item.cls]
            if not g then g = {}; by_cls[item.cls] = g end
            g[#g + 1] = item
        end
    end

    -- 组类型权重
    local weights = opts.type_weights or def.DEFAULT.aoi_type_weights or {}
    local candidates = {}
    for _, cls in ipairs(def.TARGET_TYPE_ORDER) do
        local g = by_cls[cls]
        if g and #g > 0 then
            local w = as_int(weights[cls], 0)
            if w <= 0 and explicit then w = 1 end
            if w > 0 then
                candidates[#candidates + 1] = { item = { cls = cls, list = g }, weight = w }
            end
        end
    end
    if #candidates == 0 then
        return nil, "候选目标都在冷却中或类型权重为 0"
    end

    local chosen = util.weighted_random(candidates)
    if not chosen then
        return nil, "加权随机失败(权重合计为 0)"
    end

    local group = chosen.list
    local target = group[util.rand_int(1, #group)]
    target.cls = chosen.cls
    return target
end

----------------------------------------------------------------------
-- 过滤链路对账:每个类型「进来多少 / 被什么条件剔掉 / 最后剩多少」
-- 用途:排查「视野里明明有敌对主堡却只打怪」这类问题 —— 一眼看出
--       是没收到、没分类出来、被当同盟、被状态挡、还是被半径/冷却挡。
-- 返回 { scene=, total=, other=, unclassified=, cls={}, ok={}, drop={} }
----------------------------------------------------------------------

local DROP_KEYS = { "self", "ally", "garrison", "type", "filter", "status", "radius", "too_close", "cooldown" }

function Aoi:explain(scene_id, opts)
    opts = opts or {}
    local sid, b = self:resolve_scene(scene_id)

    local r = {
        scene = sid, total = 0, other = 0,
        cls = {}, ok = {}, drop = {},
    }
    for _, k in ipairs(DROP_KEYS) do r.drop[k] = 0 end
    if not b then return r end
    self:refresh_castle_index(scene_id)

    local cx = as_num(opts.x, b.center_x or 0)
    local cy = as_num(opts.y, b.center_y or 0)
    local radius = as_num(opts.radius, 0)
    local r2 = radius > 0 and (radius * radius) or -1
    local only = opts.types
    local exclude = opts.exclude
    local now = os.time()

    for _, o in pairs(b.objs) do
        r.total = r.total + 1
        local cls = self:classify(o)

        if not cls then
            r.unclassified = (r.unclassified or 0) + 1
            r.other = (r.other or 0) + 1
        else
            r.cls[cls] = (r.cls[cls] or 0) + 1

            local reason
            if only and not only[cls] then
                reason = "type"
            else
                reason = self:reject_reason(o, cls, opts, dist2(o, cx, cy), r2)
            end

            if not reason and exclude then
                local until_ts = exclude[as_int(o.id, 0)]
                if until_ts and until_ts > now then reason = "cooldown" end
            end

            if reason then
                r.drop[reason] = (r.drop[reason] or 0) + 1
            else
                r.ok[cls] = (r.ok[cls] or 0) + 1
            end
        end
    end
    return r
end

-- 把 explain 结果压成一行日志
function Aoi.fmt_explain(r)
    if type(r) ~= "table" then return "n/a" end
    local function pair_str(t)
        local parts = {}
        for _, cls in ipairs(def.TARGET_TYPE_ORDER) do
            if t[cls] then parts[#parts + 1] = cls .. "=" .. tostring(t[cls]) end
        end
        return #parts > 0 and table.concat(parts, " ") or "-"
    end
    local drops = {}
    for _, k in ipairs(DROP_KEYS) do
        if (r.drop[k] or 0) > 0 then drops[#drops + 1] = k .. "=" .. tostring(r.drop[k]) end
    end
    return string.format("scene=%s 收到=%d 分类[%s] 剔除[%s] 可选[%s]",
        tostring(r.scene), r.total or 0, pair_str(r.cls),
        #drops > 0 and table.concat(drops, " ") or "-", pair_str(r.ok))
end

-- explain 的日志便捷入口(模块级,供不持有实例的调用方使用)
M.fmt_explain = Aoi.fmt_explain

function Aoi:explain_line(scene_id, opts)
    return M.fmt_explain(self:explain(scene_id, opts))
end

----------------------------------------------------------------------
-- 统计 / 排障辅助
----------------------------------------------------------------------

-- 各类目标数量(分类计数,不做敌对/状态过滤,便于对账服务器推了什么)
function Aoi:count_by_class(scene_id)
    local _, b = self:resolve_scene(scene_id)
    local cnt = {}
    if not b then return cnt end
    for _, o in pairs(b.objs) do
        local cls = self:classify(o) or "other"
        cnt[cls] = (cnt[cls] or 0) + 1
    end
    return cnt
end

-- 原样列出视野对象(不做敌对/状态过滤),排障与人工核对用
function Aoi:sample(scene_id, limit)
    local _, b = self:resolve_scene(scene_id)
    local out = {}
    if not b then return out end

    limit = as_int(limit, 20)
    local ids = {}
    for id in pairs(b.objs) do ids[#ids + 1] = id end
    table.sort(ids)

    for i = 1, math.min(#ids, limit) do
        local o = b.objs[ids[i]]
        out[#out + 1] = {
            id       = ids[i],
            cls      = self:classify(o),
            type     = as_int(o.type, 0),
            x        = as_num(o.x, 0),
            y        = as_num(o.y, 0),
            aid      = as_int(o.aid, 0),
            ownerId  = as_int(o.ownerId, 0),
            status   = as_int(o.status, 0),
            cfgId    = as_int(o.configId, 0),
        }
    end
    return out
end

-- 列出自己的场景对象(主堡 / 自己在外的部队),排障用。
-- 若「自己的部队」出现在视野里、位置又贴着主堡、状态还是行军,
-- 基本就是上一次出征的部队没走完/没回城 —— 这时再 addTroop 服务器会拒。
function Aoi:self_objects(scene_id, limit)
    local _, b = self:resolve_scene(scene_id)
    local out = {}
    if not b then return out end

    limit = as_int(limit, 10)
    local ids = {}
    for id, o in pairs(b.objs) do
        if self:is_self(o) then ids[#ids + 1] = id end
    end
    table.sort(ids)

    for i = 1, math.min(#ids, limit) do
        local o = b.objs[ids[i]]
        out[#out + 1] = {
            id      = ids[i],
            cls     = self:classify(o),
            type    = as_int(o.type, 0),
            x       = as_num(o.x, 0),
            y       = as_num(o.y, 0),
            status  = as_int(o.status, 0),
            ownerId = as_int(o.ownerId, 0),
        }
    end
    return out
end

-- 自己在外面跑着的部队。
--
-- 早期版本只认 type==102(Python get_self_troop_info 的写法),真机验证发现
-- 出征部队在 AOI 里并不总是 102(见过 121/122),结果闸门完全失效:
-- 部队明明挂在家门口不动,addTroop 却一路放行,服务器只好「err=0 复用旧部队」。
-- 改成「带 troop 子表 且 ownerId==自己」,由调用方按 status/位置再过滤。
function Aoi:self_troops(scene_id, limit)
    local _, b = self:resolve_scene(scene_id)
    local out = {}
    if not b then return out end

    limit = as_int(limit, 10)
    local ids = {}
    for id, o in pairs(b.objs) do
        local is_troop = (o.troop ~= nil) or self.troop_types[as_int(o.type, 0)]
        if is_troop and self:is_self(o) then
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)

    for i = 1, math.min(#ids, limit) do
        local o = b.objs[ids[i]]
        out[#out + 1] = {
            id      = ids[i],
            type    = as_int(o.type, 0),
            -- 坐标缺失时给 nil(而不是 0):给 0 会让「没坐标的对象」看起来停在 (0,0),
            -- 卡死判定/日志都会被这盘假坐标带偏。
            x       = as_num(o.x, nil),
            y       = as_num(o.y, nil),
            status  = as_int(o.status, 0),
            ownerId = as_int(o.ownerId, 0),
            from_aoi = true,
        }
    end
    return out
end

-- aid 分布(排障用):看「同盟 id」到底是哪个量级 ——
-- 若所有对象的 aid 都相同,说明视野里全是同一联盟(或该字段其实是王国 id),
-- 此时「不打同盟」会把整片视野剔空,和「只打怪」现象很像。
function Aoi:aid_histogram(scene_id, limit)
    local _, b = self:resolve_scene(scene_id)
    if not b then return "-" end

    local cnt, order = {}, {}
    for _, o in pairs(b.objs) do
        local aid = as_int(o.aid, 0)
        if cnt[aid] == nil then order[#order + 1] = aid end
        cnt[aid] = (cnt[aid] or 0) + 1
    end
    table.sort(order, function(a, bb)
        if cnt[a] ~= cnt[bb] then return cnt[a] > cnt[bb] end
        return a < bb
    end)

    local parts = {}
    for i = 1, math.min(#order, limit or 5) do
        local aid = order[i]
        parts[#parts + 1] = string.format("%s=%d", tostring(aid), cnt[aid])
    end
    return #parts > 0 and table.concat(parts, " ") or "-"
end

-- 一行摘要:对象总数 + 各类计数 + 分片状态
function Aoi:summary(scene_id)
    local sid, b = self:resolve_scene(scene_id)
    if not b then return "no-data" end

    local cnt = self:count_by_class(scene_id)
    local parts = {}
    for _, cls in ipairs(def.TARGET_TYPE_ORDER) do
        if cnt[cls] then parts[#parts + 1] = string.format("%s=%d", cls, cnt[cls]) end
    end
    if cnt.other then parts[#parts + 1] = "other=" .. tostring(cnt.other) end

    return string.format("scene=%s objs=%d loading=%s aid=%s uid=%s %s",
        tostring(sid), b.count or 0, tostring(b.loading),
        tostring(self.own_aid), tostring(self.own_uid),
        #parts > 0 and table.concat(parts, " ") or "(空)")
end

----------------------------------------------------------------------
-- 实例登记(按 sync_data 隔离)
----------------------------------------------------------------------

local by_sync = setmetatable({}, { __mode = "k" })

function M.get(sync_data)
    if not sync_data then return nil end
    local self = by_sync[sync_data]
    if not self then
        self = Aoi.new(sync_data)
        by_sync[sync_data] = self
    end
    return self
end

function M.reset(sync_data)
    if sync_data then by_sync[sync_data] = nil end
end

-- 推送分发入口(由 sync_data.PushHandler 调用)
function M.on_push(sync_data, name, msg)
    local self = M.get(sync_data)
    if not self then return false end
    return self:on_push(name, msg)
end

return M
