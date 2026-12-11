local util = require "util"
-- game_bw 业务任务:暗影行动个人任务相关协议发送

local M = {}

----------------------------------------------------------------------
-- 暗影行动执行任务默认英雄 id
-- 注意:协议 reqExecShadowTask 的 heroIds 是 *uint32(无括号)=数组形态,
--       必须用连续数字下标 {61502, 62501, 62502};
--       写成字符串 key ["1"]=61502 会被 sproto 编码成空列表(实测 decode count=0)。
----------------------------------------------------------------------
local DEFAULT_HERO_IDS = { 61502, 62501, 62502 }

----------------------------------------------------------------------
-- 把 heroIds 归一化为数组形态
-- 兼容:数字数组 {61502,...} / 字符串数字 key {["1"]=61502,...} / pkt 未配置
----------------------------------------------------------------------
local function normalize_hero_ids(src)
    if type(src) ~= "table" then
        return DEFAULT_HERO_IDS
    end
    -- 已是数组(连续数字下标)
    if #src > 0 then
        local out = {}
        for i = 1, #src do out[i] = tonumber(src[i]) or src[i] end
        return out
    end
    -- 字符串数字 key 形态:{"1"=61502,"2"=62501,...} -> 转成数字下标数组
    local out = {}
    for k, v in pairs(src) do
        local n = tonumber(k)
        if n and n >= 1 and math.type(n) == "integer" then
            out[n] = tonumber(v) or v
        end
    end
    if #out > 0 then return out end
    return DEFAULT_HERO_IDS
end

----------------------------------------------------------------------
-- 从玩家暗影任务里随机取一个 taskId
-- 数据来源:sync_data:get_shadow_tasks() -> map {[taskId]=ComShadowTask}
--   (登录全量 dailyShadowTasks.taskList + 增量 syncPlayerInfo 落地,见 sync_data.lua)
--   ComShadowTask.id 为 uint32,即任务唯一 id;map 的 key 也是它。
-- 必须用 pairs 遍历(map 形态),不能用 ipairs。
-- 返回 nil 表示当前账号没有暗影任务。
----------------------------------------------------------------------
local function pick_shadow_task_id(sync_data)
    if not sync_data or type(sync_data.get_shadow_tasks) ~= "function" then
        return nil
    end
    local tasks = sync_data:get_shadow_tasks()
    if type(tasks) ~= "table" then return nil end

    local ids = {}
    for id, task in pairs(tasks) do
        if type(task) == "table" then
            ids[#ids + 1] = id
        end
    end
    if #ids == 0 then return nil end

    local chosen = ids[util.rand_int(1, #ids)]
    local task = tasks[chosen]
    -- 优先取任务对象里的 id 字段(权威),退化用 map key
    local task_id = tonumber(type(task) == "table" and task.id) or tonumber(chosen)
    return task_id
end

----------------------------------------------------------------------
-- cmd_module: dailyshadowtask.play_dailyshadow
-- 协议: c2s.sproto 中 reqExecShadowTask 8381
--   request {taskId 0: uint32   # 任务 id
--            heroIds 1: *uint32 # 派遣的英雄 id 列表(数组)}
-- 参数传入: task_ctx 为 protocol_task 实例(可访问 task_ctx.client.sync_data 取暗影任务)
--          case/pkt 为 xlsx 用例数据(可选覆盖 taskId/heroIds)
-- 返回: (sproto_name, msg) 兼容 next_request 接口
----------------------------------------------------------------------
function M.play_dailyshadow(task_ctx, case, pkt)
    pkt = type(pkt) == "table" and pkt or {}

    -- taskId 优先级:玩家暗影任务随机选 > 用例显式指定 pkt.taskId > 旧默认值 3
    local sync_data = task_ctx and task_ctx.client and task_ctx.client.sync_data
    local task_id = pick_shadow_task_id(sync_data)
        or tonumber(pkt.taskId)
        or 3

    local msg = {
        taskId = task_id,
        heroIds = normalize_hero_ids(pkt.heroIds),
    }
    return "reqExecShadowTask", msg
end

return M
