local util = require "util"
-- game_bw 业务任务:竞技场挑战(ArenaTask.arena_challenge)
--
-- 两步流程(在同一个 xlsx case 内,靠 ctx.on_response 续发):
--   step1: reqArenaOpponents {arenaActId=100003} -> 回包 opponentList(对手列表)
--   step2: reqArenaChanllenge {arenaActId=100003, attackFormation, isWin=true,
--                              replayDatas, targetUid=随机对手uid}
-- 回包超时(sproto_client 传 err_code<0)时直接结束本用例,不发起挑战。
--
-- 依赖 protocol_task 的续发扩展:方法可返回第三个值 ctx,回包时框架回调
-- ctx.on_response(self, proto, result, err_code);ctx 通过设置
-- task_mgr._pending_followup = {proto, msg} 让下一帧发出第二步协议。

local M = {}

-- 竞技场活动 id(协议固定值)
local ARENA_ACT_ID = 100003
-- 对手列表回包超时秒数(sproto_client 层已有 request_timeout;这里做业务侧兜底判定)
local OPPONENTS_TIMEOUT = tonumber(os.getenv("WRK_ARENA_OPP_TIMEOUT")) or 10

----------------------------------------------------------------------
-- 从玩家英雄表随机取 n 个英雄配置 id,返回位置 map {[1]=id,...}
-- 数据来源:sync_data:get_hero_info() -> map {[heroCfgId]=ComHero}
----------------------------------------------------------------------
local function pick_hero_ids(sync_data, n)
    local ids = {}
    if sync_data and type(sync_data.get_hero_info) == "function" then
        local heros = sync_data:get_hero_info()
        if type(heros) == "table" then
            for cfg_id, h in pairs(heros) do
                local id = nil
                if type(h) == "table" then
                    id = tonumber(h.heroCfgId) or tonumber(cfg_id)
                else
                    id = tonumber(cfg_id)
                end
                if id then ids[#ids + 1] = id end
            end
        end
    end
    -- 洗牌后取前 n 个;不足则用现有全部
    for i = #ids, 2, -1 do
        local j = util.rand_int(1, i)
        ids[i], ids[j] = ids[j], ids[i]
    end
    local out = {}
    local limit = math.min(n or 5, #ids)
    for i = 1, limit do out[i] = ids[i] end
    return out, #ids
end

-- 默认英雄 id(xlsx 未给、且账号无英雄时兜底;对应协议示例 62503 等)
local DEFAULT_HERO_IDS = { 62503, 62502, 63502, 63503, 63501 }

-- 把英雄 id 列表(数组)转成 attackFormation: {[1]={[1]=id,...}}
-- 按用户示例与真实 sproto 编码验证的数组嵌套形态。
local function build_attack_formation(hero_id_list)
    local team = {}
    for i, id in ipairs(hero_id_list) do team[i] = id end
    return { [1] = team }
end

-- 构造固定的 replayDatas(单个元素;teamAtk/teamDef 嵌套过深,按最小可用空表)
local function build_replay_datas()
    return {
        [1] = {
            randomSeed = 1000,
            teamAtk = {},
            teamDef = {},
            time = 180,
            version = 1,
        },
    }
end

----------------------------------------------------------------------
-- step2 回包处理:由 protocol_task.record_response 回调
--   若对手列表回包成功 -> 随机取 uid -> 设置续发协议 reqArenaChanllenge
--   若超时/失败 -> 不续发,框架正常结算本用例
----------------------------------------------------------------------
local function on_opponents_response(ctx, proto, result, err_code, task_mgr)
    if ctx.phase ~= "wait_opponents" then
        -- 挑战协议的回包:无需续发,直接结束
        return
    end

    -- 超时/错误:err_code<0 为 sproto_client 超时,非 0 为服务端错误
    if (err_code or 0) ~= 0 then
        print(string.format("[arena] 对手列表回包失败/超时 err=%s,结束本次用例", tostring(err_code)))
        return
    end
    if type(result) ~= "table" then
        print("[arena] 对手列表回包为空,结束本次用例")
        return
    end

    -- 解析对手列表:协议 opponentList = *ComArenaOpponent(uid) -> 返回 map {[uid]=opponent}
    -- 也可能为数组形态,统一 pairs 遍历并嗅探 uid,不假设 ipairs。
    local opponent_uids = {}
    local list = result.opponentList or result.opponents
    if type(list) == "table" then
        for k, v in pairs(list) do
            local uid = nil
            if type(v) == "table" then
                uid = tonumber(v.uid) or tonumber(v.targetUid)
            end
            if uid == nil then uid = tonumber(k) end
            if uid then opponent_uids[#opponent_uids + 1] = uid end
        end
    end

    if #opponent_uids == 0 then
        print("[arena] 对手列表为空,结束本次用例")
        return
    end

    local target_uid = opponent_uids[util.rand_int(1, #opponent_uids)]
    local hero_ids = ctx.hero_ids
    if not hero_ids or #hero_ids == 0 then hero_ids = DEFAULT_HERO_IDS end

    local msg = {
        arenaActId = ctx.arena_act_id or ARENA_ACT_ID,
        attackFormation = build_attack_formation(hero_ids),
        isWin = true,
        replayDatas = build_replay_datas(),
        targetUid = target_uid,
    }

    print(string.format("[arena] 对手=%d 随机目标uid=%s 英雄=%s -> reqArenaChanllenge",
        #opponent_uids, tostring(target_uid), table.concat(hero_ids, ",")))

    ctx.phase = "wait_challenge"
    ctx.challenge_sent_at = os.time()
    if task_mgr then
        task_mgr._pending_followup = { proto = "reqArenaChanllenge", msg = msg }
    end
end

----------------------------------------------------------------------
-- cmd_module: ArenaTask.arena_challenge
-- 入口:发第一步协议 reqArenaOpponents,并返回 ctx 供回包续发
-- 返回 (proto, msg, ctx):第三个值为续发上下文(protocol_task 已支持)
----------------------------------------------------------------------
function M.arena_challenge(task_ctx, case, pkt)
    pkt = type(pkt) == "table" and pkt or {}
    local sync_data = task_ctx and task_ctx.client and task_ctx.client.sync_data
    local arena_act_id = tonumber(pkt.arenaActId) or ARENA_ACT_ID

    -- 取玩家英雄(随机 5 个配置 id)
    local hero_ids, owned = pick_hero_ids(sync_data, 5)
    print(string.format("[arena] 玩家拥有英雄=%d 出战英雄=%s actId=%s",
        owned, #hero_ids > 0 and table.concat(hero_ids, ",") or "默认英雄", tostring(arena_act_id)))

    local ctx = {
        phase = "wait_opponents",
        arena_act_id = arena_act_id,
        hero_ids = hero_ids,
        opponents_sent_at = os.time(),
        on_response = on_opponents_response,
    }

    return "reqArenaOpponents", { arenaActId = arena_act_id }, ctx
end

return M
