local util = require "util"
-- game_bw 业务任务:暗影行动个人任务相关协议发送

local M = {}

----------------------------------------------------------------------
-- 暗影行动执行任务默认英雄 id(仅在拿不到玩家英雄数据时兜底)
-- 注意:协议 reqExecShadowTask 的 heroIds 是 *uint32(无括号)=数组形态,
--       必须用连续数字下标 {61502, 62501, 62502};
--       写成字符串 key ["1"]=61502 会被 sproto 编码成空列表(实测 decode count=0)。
----------------------------------------------------------------------
local DEFAULT_HERO_IDS = { 61502, 62501, 62502 }

-- ComShadowTask.status 枚举(见 s2c.proto .ComShadowTask):
--   0 未开始 / 1 进行中 / 2 已完成未领取 / 3 已完成已领取
-- 只有 status=0(未开始)的任务可以执行 reqExecShadowTask;其它状态一律跳过。
local SHADOW_TASK_STATUS_NOT_STARTED = 0

-- 同目录配置表,惰性加载(避免模块 require 顺序问题)
local HERO_CFG, SHADOW_TASK_CFG
local function get_hero_cfg()
    if not HERO_CFG then HERO_CFG = require "task.dailyshadowtask.hero" end
    return HERO_CFG
end
local function get_shadow_task_cfg()
    if not SHADOW_TASK_CFG then
        SHADOW_TASK_CFG = require "task.dailyshadowtask.dailiyShadowTaskCfg"
    end
    return SHADOW_TASK_CFG
end

----------------------------------------------------------------------
-- 把 heroIds 归一化为数组形态(xlsx 用例显式覆盖时用);无有效值返回 nil
----------------------------------------------------------------------
local function normalize_hero_ids(src)
    if type(src) ~= "table" then return nil end
    if #src > 0 then
        local out = {}
        for i = 1, #src do out[i] = tonumber(src[i]) or src[i] end
        return out
    end
    local out = {}
    for k, v in pairs(src) do
        local n = tonumber(k)
        if n and n >= 1 and math.type(n) == "integer" then
            out[n] = tonumber(v) or v
        end
    end
    if #out > 0 then return out end
    return nil
end

----------------------------------------------------------------------
-- 构建"暗影可用英雄列表":玩家拥有的英雄 + 配置品质
-- 数据来源:sync_data:get_hero_info() -> map {[heroCfgId]=ComHero}
--   ComHero 字段: heroCfgId / lv / starLv(见 s2c.proto 的 .ComHero)
--   quality 来自同目录 hero.lua,按 heroCfgId 索引。
-- 返回 map: [heroCfgId] = { heroCfgId, lv, starLv, quality }
--   (hero.lua 中无对应配置的英雄被跳过——它没有品质,无法满足品质条件)
----------------------------------------------------------------------
local function build_available_heroes(sync_data)
    local pool = {}
    if not sync_data or type(sync_data.get_hero_info) ~= "function" then return pool end
    local heros = sync_data:get_hero_info()
    if type(heros) ~= "table" then return pool end

    local hero_cfg = get_hero_cfg()
    for cfg_id, h in pairs(heros) do
        if type(h) == "table" then
            local cfg_id_num = tonumber(h.heroCfgId) or tonumber(cfg_id)
            local cfg = cfg_id_num and hero_cfg[cfg_id_num] or nil
            if cfg_id_num and cfg then
                pool[cfg_id_num] = {
                    heroCfgId = cfg_id_num,
                    lv       = tonumber(h.lv) or 0,
                    starLv   = tonumber(h.starLv) or 0,
                    quality  = tonumber(cfg.quality) or 0,
                }
            end
        end
    end
    return pool
end

----------------------------------------------------------------------
-- 取(或按需重建)task_ctx 上持久的暗影可用英雄池
-- 换账号时 sync_data 引用变化 -> 自动重建,避免串号。
-- 池子跨多次 play_dailyshadow 调用持续存在:已派出的英雄被移除后,
-- 后续任务不会再选到,直到"任务完成(状态=已领奖)"后由后续拓展逻辑放回。
----------------------------------------------------------------------
local function get_available_pool(task_ctx, sync_data)
    if not task_ctx then return build_available_heroes(sync_data) end
    if task_ctx._shadow_pool_sd ~= sync_data or type(task_ctx._shadow_pool) ~= "table" then
        task_ctx._shadow_pool_sd = sync_data
        task_ctx._shadow_pool = build_available_heroes(sync_data)
    end
    return task_ctx._shadow_pool
end

local function pool_size(pool)
    local n = 0
    for _ in pairs(pool) do n = n + 1 end
    return n
end

----------------------------------------------------------------------
-- 从玩家暗影任务随机取一个,返回 (taskId, cfgId, all_count, not_started_count)
-- 数据来源:sync_data:get_shadow_tasks() -> map {[taskId]=ComShadowTask}
--   (登录全量 dailyShadowTasks.taskList + 增量 syncPlayerInfo 落地,见 sync_data.lua)
--   ComShadowTask.id 为任务唯一 id;cfgId 用于查 dailiyShadowTaskCfg.lua 条件。
-- ⚠ 只有 status=0(未开始)的任务可执行 reqExecShadowTask:
--   1 进行中 / 2 已完成未领取 / 3 已完成已领取 都不能再执行,必须从候选池剔除。
--   (sproto 实测 status=0 解码后仍是数字 0,不是 nil,可直接 == 0 判断)
----------------------------------------------------------------------
local function pick_shadow_task(sync_data)
    if not sync_data or type(sync_data.get_shadow_tasks) ~= "function" then
        return nil, nil, 0, 0
    end
    local tasks = sync_data:get_shadow_tasks()
    if type(tasks) ~= "table" then return nil, nil, 0, 0 end

    local ids = {}
    local total = 0
    for id, t in pairs(tasks) do
        if type(t) == "table" then
            total = total + 1
            local st = tonumber(t.status)
            if st == SHADOW_TASK_STATUS_NOT_STARTED then
                ids[#ids + 1] = id
            end
        end
    end
    local not_started = #ids
    if not_started == 0 then return nil, nil, total, 0 end

    local chosen = ids[util.rand_int(1, not_started)]
    local task = tasks[chosen]
    local task_id = tonumber(type(task) == "table" and task.id) or tonumber(chosen)
    local cfg_id = type(task) == "table" and (tonumber(task.cfgId) or tonumber(task.cfg_id)) or nil
    return task_id, cfg_id, total, not_started
end

----------------------------------------------------------------------
-- 条件解析:{需求数量, 阈值} -> need, threshold
--   need=0 表示该条件不要求(阈值无意义),恒满足。
----------------------------------------------------------------------
local function parse_cond(cond)
    if type(cond) ~= "table" then return 0, 0 end
    return tonumber(cond[1]) or 0, tonumber(cond[2]) or 0
end

-- 判断一组英雄是否同时满足三个"至少 N 个"条件
-- 同一个英雄可同时贡献多个条件(如一个英雄 lv>=40 且 quality>=4)
local function combo_satisfies(combo, lv_need, lv_req, star_need, star_req, q_need, q_req)
    local lv_cnt, star_cnt, q_cnt = 0, 0, 0
    for _, h in ipairs(combo) do
        if h.lv >= lv_req then lv_cnt = lv_cnt + 1 end
        if h.starLv >= star_req then star_cnt = star_cnt + 1 end
        if h.quality >= q_req then q_cnt = q_cnt + 1 end
    end
    return lv_cnt >= lv_need and star_cnt >= star_need and q_cnt >= q_need
end

----------------------------------------------------------------------
-- 从可用池筛出一组满足条件的英雄组合(最多 3 个)
-- 步骤:随机洗牌 -> 优先枚举 3 个组合,再 2 个、1 个 -> 首个满足即返回。
-- 返回 combo(元素为英雄数据表的引用) 或 nil。
----------------------------------------------------------------------
local function pick_hero_combo(pool, lv_cond, star_cond, quality_cond)
    local lv_need, lv_req = parse_cond(lv_cond)
    local star_need, star_req = parse_cond(star_cond)
    local q_need, q_req = parse_cond(quality_cond)

    local cand = {}
    for _, h in pairs(pool) do cand[#cand + 1] = h end
    -- Fisher-Yates 洗牌(用项目统一的 util.rand_int)
    for i = #cand, 2, -1 do
        local j = util.rand_int(1, i)
        cand[i], cand[j] = cand[j], cand[i]
    end

    local n = #cand
    if n == 0 then return nil end

    for size = math.min(3, n), 1, -1 do
        local found = nil
        local picked = {}
        local function dfs(start, depth)
            if found then return end
            if depth > size then
                local combo = {}
                for i = 1, size do combo[i] = picked[i] end
                if combo_satisfies(combo, lv_need, lv_req, star_need, star_req, q_need, q_req) then
                    found = combo
                end
                return
            end
            for i = start, n do
                picked[depth] = cand[i]
                dfs(i + 1, depth + 1)
                picked[depth] = nil
                if found then return end
            end
        end
        dfs(1, 1)
        if found then return found end
    end
    return nil
end

-- 兜底:从池里随机取最多 3 个(条件筛不出时,保证压测仍能发出协议)
local function pick_any_combo(pool, limit)
    local cand = {}
    for _, h in pairs(pool) do cand[#cand + 1] = h end
    local combo = {}
    limit = math.min(limit or 3, #cand)
    for i = 1, limit do
        local j = util.rand_int(i, #cand)
        cand[i], cand[j] = cand[j], cand[i]
        combo[i] = cand[i]
    end
    return combo
end

-- 把一组英雄数据转成协议的 heroIds 纯数字数组(独立新表,不受池移除影响)
local function combo_to_hero_ids(combo)
    local ids = {}
    for i, h in ipairs(combo) do ids[i] = h.heroCfgId end
    return ids
end

-- 从可用池移除已派出的英雄(只删 key;combo 与已构建的 heroIds 引用不受影响)
local function remove_used_heroes(pool, combo)
    for _, h in ipairs(combo) do
        pool[h.heroCfgId] = nil
    end
end

----------------------------------------------------------------------
-- cmd_module: dailyshadowtask.play_dailyshadow
-- 协议: c2s.sproto reqExecShadowTask 8381
--   request {taskId 0:uint32  heroIds 1:*uint32(数组)}
-- 参数: task_ctx 为 protocol_task 实例(经 client.sync_data 取英雄/暗影任务)
--       case/pkt 为 xlsx 用例数据(可显式覆盖 taskId/cfgId/heroIds)
-- 返回: (sproto_name, msg) 兼容 next_request 接口
----------------------------------------------------------------------
function M.play_dailyshadow(task_ctx, case, pkt)
    pkt = type(pkt) == "table" and pkt or {}
    local sync_data = task_ctx and task_ctx.client and task_ctx.client.sync_data

    -- 1~3) 构建暗影可用英雄池(玩家英雄 + 配置品质),跨调用持久
    local pool = get_available_pool(task_ctx, sync_data)
    local pool_n_before = pool_size(pool)

    -- 4) 选任务(仅 status=0 未开始) -> cfgId -> 条件
    --    进行中/已完成未领/已完成已领取的任务一律不参与随机(pick_shadow_task 已剔除)。
    local task_id, cfg_id, total_tasks, not_started = pick_shadow_task(sync_data)
    local fallback = nil
    if not task_id then
        -- 当前无 status=0 可执行任务。保留 xlsx 显式 taskId / 默认 3 的兜底以兼容压测,
        -- 但打上标记:该 taskId 未经状态校验,服务端可能以状态错误码拒绝(需按 err_code 判断)。
        fallback = "NO_NOT_STARTED_TASK"
        task_id = tonumber(pkt.taskId) or 3
        cfg_id = cfg_id or tonumber(pkt.cfgId)
    end

    local lv_cond, star_cond, q_cond
    if cfg_id then
        local task_cfg = get_shadow_task_cfg()[cfg_id]
        if task_cfg then
            lv_cond    = task_cfg.lvCond
            star_cond  = task_cfg.starCond
            q_cond     = task_cfg.qualityCond
        end
    end

    -- 5) 从可用池筛出满足条件的三英雄组合
    local combo = pick_hero_combo(pool, lv_cond, star_cond, q_cond)
    local degraded = false
    if not combo and pool_n_before > 0 then
        -- 条件筛不出(池子英雄不足/不达标):降级随机取最多 3 个,保证压测继续
        combo = pick_any_combo(pool, 3)
        degraded = true
    end

    local hero_ids
    if combo and #combo > 0 then
        hero_ids = combo_to_hero_ids(combo)
    else
        -- 池子为空:用默认英雄或用例显式指定
        hero_ids = normalize_hero_ids(pkt.heroIds) or DEFAULT_HERO_IDS
    end

    -- 6) 移除已派出英雄(hero_ids 是独立数组,不受影响)
    if combo and #combo > 0 then
        remove_used_heroes(pool, combo)
    end

    -- 诊断日志:条件/筛选结果/池子变化,便于核对数据落地与筛选逻辑
    local lv_need, lv_req = parse_cond(lv_cond)
    local star_need, star_req = parse_cond(star_cond)
    local q_need, q_req = parse_cond(q_cond)
    print(string.format(
        "[shadow] taskId=%s cfgId=%s tasks=%d/未开始%d cond lv=%d/%d star=%d/%d quality=%d/%d pool=%d->%d heroIds=%s%s%s",
        tostring(task_id), tostring(cfg_id), total_tasks or 0, not_started or 0,
        lv_need, lv_req, star_need, star_req, q_need, q_req,
        pool_n_before, pool_size(pool), table.concat(hero_ids, ","),
        degraded and " (DEGRADED)" or "", fallback and (" (" .. fallback .. ")") or ""))

    return "reqExecShadowTask", { taskId = task_id, heroIds = hero_ids }
end

return M
