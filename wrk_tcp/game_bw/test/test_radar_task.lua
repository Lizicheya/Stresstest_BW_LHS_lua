-- 雷达任务联调入口(wrk 主入口):真实登录 -> 由 radar_task 状态机驱动完整雷达任务流程
--   wait_sync(等登录同步) -> radar(循环 step,由 radar_task 决定发 enterScene/setAoiPos/addTroop)
--   -> radar_task 内部等回包/等回城/回城后重取雷达任务,循环到无 status=1 任务
--      (先一键领取 status=2 奖励,再等服务器同步并二次判断)-> done
--
-- 目的:在真实服务器上验证 task/radartask/radar_task.lua 的逻辑(它本身无接入点,
--   本文件就是它的驱动壳)。所有出征组包都复用 radar_task -> scene_task,
--   与本项目的打怪/打堡联调是同一套登录/收发/回喂机制。
--
-- ============================ 运行方式 ============================
--   双击 E:\LuaYaCe\run_test_radar.bat (会设好 WRK_MAIN_ENTRY 并切到 wrk_tcp 目录)
--   或手动:
--     cd /d e:\LuaYaCe\wrk_tcp
--     set WRK_MAIN_ENTRY=test.test_radar_task
--     set WRK_TEST_ACCOUNT=A005        (可选:指定有雷达任务的账号,缺省取账号文件第 1 条)
--     .\wrk.exe
--
-- ============================ 可调环境变量 ============================
--   WRK_TEST_ACCOUNT        指定账号名(账号文件里的 user 字段),单账号排障用
--   WRK_TEST_ACCOUNT_INDEX  起始序号(1 起)
--   WRK_TEST_ACCOUNT_FILE   账号文件(缺省取 config.user_ids_file = robot/ycf_b.txt)
--   WRK_TEST_CONNECTIONS    并发连接数(缺省 1)
--   WRK_TEST_THREADS        wrk 线程数(缺省 1,必须 <= connections)
--   WRK_TEST_TOTAL_ACCOUNTS 账号配额(缺省 0 = 每连接 1 个号;>0 跑完自动换号)
--   WRK_TEST_DURATION       wrk 时长上限(秒)
--   WRK_TEST_DELAY          空闲轮询间隔毫秒(缺省 20)
--   WRK_TEST_TIMEOUT        整体超时秒数(缺省 600;雷达多轮出征+回城耗时较长)
--   WRK_TEST_SYNC_TIMEOUT   等待登录同步的超时秒数(缺省 30)
--   WRK_TEST_POLL_SEC       等待阶段(waiting/等回包/等回城)的 tick 间隔秒(缺省 1)
--   WRK_TEST_VERBOSE        "0" 关闭明细日志(缺省开启)
--   WRK_TEST_WAIT_SECS      覆盖 radar_task 的"无任务二次判断"等待秒数(缺省用模块内 5)
--
-- 优先级:环境变量 > test_const.lua 常量 > 本文件缺省。
--
-- ============================ 设计说明 ============================
-- 1) 登录完全复用 client/sproto_client.lua(reqlogin -> reconnect 网关 -> reqAuth),
--    本文件只负责建连接、注入驱动器、驱动收发。
-- 2) 伪装成 task_mgr 注入 sproto_client:next_request 每轮调 radar_task.call("step"),
--    有协议就发、无协议(等待态)就延时再 tick;record_response 回喂 scene_ctx 与
--    radar_ctx(后者记 addTroop 回包 troopId,供回城判定)。
-- 3) 服务器推送(syncRemoveSelfTroop / syncPlayerInfo 的 radarEvents 更新)由
--    sproto_client 的 push_handler 自动落到 sync_data,radar_task 每次 step 重取即可。

local proto_util = require "proto_util"
local netpack    = require "netpack"
local config     = require "config"
local cjson      = require "cjson"
local radar      = require "task.radartask.radar_task"
local scene      = require "scene.scene_task"

local M = {}

local STATE_IDLE = 6
local STATE_NONE = 8

local identify
local clients = {}
local queue
local account
local account_index
local account_total = 0
local account_list = {}
local forced_account
local forced_index

local root_threads = 1
local client_seq = 0
local base_index = 1
local total_accounts = 0
local multi_mode = false
local active_conns = 0
local done_conns = 0
local done_reported = false
local LOG_TAG

local TEST_CONST = config.test_const or {}

local function logf(fmt, ...)
    local ms = math.floor((os.clock() % 1) * 1000)
    local ok, msg = pcall(string.format, fmt, ...)
    local tag = LOG_TAG and ("[" .. tostring(LOG_TAG) .. "]") or ""
    print(string.format("[%s.%03d][radar]%s %s",
        os.date("%H:%M:%S"), ms, tag, ok and msg or tostring(fmt)))
end

-- 请求参数安全打印:不能用 cjson.encode。
-- sproto 的 map 字段(如 addTroop.army={[230011]=13})是「大整数 key 的稀疏表」,
-- cjson 会把它当数组序列化并抛 "Cannot serialise table: excessively sparse array",
-- 这条异常发生在 next_request 里会直接中断整个流程(协议还没发出去就 FAIL)。
-- 这里按 key 展开两层、key 排序,对任意稀疏/map 表都安全。
local function fmt_val(v, depth)
    if type(v) ~= "table" then return tostring(v) end
    if (depth or 0) >= 1 then return "{...}" end
    local parts, n = {}, 0
    for k, vv in pairs(v) do
        n = n + 1
        if n > 8 then parts[#parts + 1] = "..."; break end
        parts[#parts + 1] = tostring(k) .. "=" .. fmt_val(vv, (depth or 0) + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end
local function dump_args(args)
    if type(args) ~= "table" then return tostring(args) end
    local keys = {}
    for k in pairs(args) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = tostring(k) .. "=" .. fmt_val(args[k], 0)
    end
    return table.concat(parts, " ")
end

-- getMultiRadarReward 的 events 明细:逐项打印 id:eventId,
-- 避免套用出征协议模板产生一堆无意义的 radarId=nil/subType=nil,
-- 也避免 fmt_val 深度折叠把每项变成 {...} 看不到真实领取数据。
local function dump_claim_events(args)
    local evs = type(args) == "table" and args.events or nil
    if type(evs) ~= "table" then return "{}" end
    local parts, n = {}, 0
    for _, e in ipairs(evs) do
        n = n + 1
        if n > 24 then parts[#parts + 1] = "..."; break end
        parts[#parts + 1] = string.format("%s:%s", tostring(e.id), tostring(e.eventId))
    end
    return "[" .. table.concat(parts, ",") .. "]"
end

local function const_key(name)
    return name:gsub("^WRK_TEST_", ""):gsub("^WRK_", ""):lower()
end
local function const_value(name)
    local v = TEST_CONST[const_key(name)]
    if v == nil or v == "" then return nil end
    return v
end
local function int_env(name, default)
    local v = tonumber(os.getenv(name) or "")
    if not v then v = tonumber(const_value(name)) end
    if not v then return default end
    return math.floor(v)
end
local function str_env(name, default)
    local v = os.getenv(name)
    if v and v ~= "" then return v end
    v = const_value(name)
    if v == nil then return default end
    return tostring(v)
end
M.resolve_int = int_env
M.resolve_str = str_env

local function fmt_num(v)
    local n = tonumber(v)
    if not n then return tostring(v) end
    if n == math.floor(n) then return string.format("%d", n) end
    return tostring(n)
end

-- 账号文件读取:第 1 行跳过,其余每行 JSON {"user":...}
local function load_accounts(path)
    local f = io.open(path, "r")
    if not f then return nil, "账号文件打开失败: " .. tostring(path) end
    local lines = {}
    for line in f:lines() do
        if line and line ~= "" then lines[#lines + 1] = line end
    end
    f:close()
    local list = {}
    for i = 2, #lines do
        local ok, data = pcall(cjson.decode, lines[i])
        if ok and type(data) == "table" and data.user then list[#list + 1] = data end
    end
    return list
end

local function pick_account(list)
    local want = os.getenv("WRK_TEST_ACCOUNT")
    if want and want ~= "" then
        for i, a in ipairs(list) do if a.user == want then return a, i end end
        for i, a in ipairs(list) do
            if string.upper(tostring(a.user)) == string.upper(want) then return a, i end
        end
        return nil, nil, want
    end
    local idx = int_env("WRK_TEST_ACCOUNT_INDEX", 1)
    if idx < 1 then idx = 1 end
    return list[idx], idx
end

local function next_account()
    local n = #account_list
    if n == 0 then return nil end
    local gidx = base_index + client_seq * root_threads + ((identify or 1) - 1)
    client_seq = client_seq + 1
    if total_accounts > 0 and gidx > total_accounts then return nil end
    if gidx > n then return nil end
    return account_list[gidx], gidx
end

local function pick_for_connection()
    if forced_account then return forced_account, forced_index end
    return next_account()
end

----------------------------------------------------------------------
-- 雷达流程驱动器:伪装成 task_mgr 注入 sproto_client
--   next_request(sync_data)             -> 调 radar_task.call("step") 产出一个协议
--   record_response(proto, result, err) -> 回喂 scene_ctx/radar_ctx,清在途标记
--   watch(client)                       -> 登录失败/整体超时看护
----------------------------------------------------------------------
local Driver = {}
Driver.__index = Driver
M.Driver = Driver

-- 前向声明:Driver:finish 在定义时引用它,必须是 upvalue 而非后置 local(否则运行时为 nil)
local on_driver_done

local STAGE_TEXT = { wait_sync = "等待登录同步", radar = "雷达任务流程", done = "结束" }

function Driver.new(client, opts)
    local self = setmetatable({}, Driver)
    self.client = client
    self.sync_data = client.sync_data
    self.opts = opts or {}
    self.radar_ctx = radar.get(self.sync_data)
    self.scene_ctx = scene.get(self.sync_data)

    self.stage = "wait_sync"
    self.pending = nil            -- 在途请求 { proto=, at= }
    self.not_before = 0           -- 早于该时间不 tick(等待态退避)
    self.finished = false
    self.ok = false
    self.login_logged = false
    self.steps = 0
    self.last_status = nil

    local now = os.time()
    self.started_at = now
    self.sync_deadline = now + int_env("WRK_TEST_SYNC_TIMEOUT", 30)
    -- 雷达是多任务连续流程(一个账号遍历所有 status=1 任务,每个都要出征+等回城)。
    -- config.lua 已按 attack_times/home_wait 把 wrk 的 duration 抬到足够长(如 930s),
    -- 用例整体 deadline 必须跟随这个已抬升的值,不能沿用 test_const.timeout=120
    -- (那是"单轮打怪"的预算)。否则会出现日志里那种
    -- "wrk 愿等 930s,用例 120s 就 FAIL / early stop after 120s(configured 930s)" 的脱节。
    -- 优先级:显式 WRK_TEST_TIMEOUT > config.duration(已抬升) > 内置 600。
    local explicit_timeout = tonumber(os.getenv("WRK_TEST_TIMEOUT") or "")
    local duration = tonumber(config.duration) or 0
    self.timeout_secs = math.floor(explicit_timeout or math.max(duration, int_env("WRK_TEST_TIMEOUT", 600)))
    self.deadline = now + self.timeout_secs
    self.poll_secs = math.max(1, int_env("WRK_TEST_POLL_SEC", 1))
    self.verbose = str_env("WRK_TEST_VERBOSE", "1") ~= "0"

    -- 覆盖 radar_task 的"无任务二次判断"等待秒数(通过 pkt 传入 step)
    self.pkt = {}
    local ws = int_env("WRK_TEST_WAIT_SECS", 0)
    if ws > 0 then self.pkt.wait_secs = ws end

    return self
end

function Driver:set_uid(uid) self.uid = uid end
function Driver:set_account(name) self.account_name = name end

function Driver:watch(client)
    if self.finished then return end
    if not self.login_logged and client.uid then
        self.login_logged = true
        logf("登录成功 account=%s uid=%s gateway=%s:%s", tostring(self.account_name),
            tostring(client.uid), tostring(client.gateway_host), tostring(client.gateway_port))
    end
    if client.status == STATE_NONE then
        self:finish(false, "登录失败:客户端状态 STATE_NONE(reqlogin/reqAuth 失败或连接中止)")
        return
    end
    if os.time() > self.deadline then
        self:finish(false, string.format("整体超时(%ds),当前阶段 %s,radar step %d 次,最后状态 %s",
            self.timeout_secs, tostring(STAGE_TEXT[self.stage] or self.stage),
            self.steps, tostring(self.last_status)))
    end
end

function Driver:sync_ready()
    local world = self.sync_data and self.sync_data.world
    local scenes = type(world) == "table" and world.scenes or nil
    if type(scenes) ~= "table" then return false end
    for k in pairs(scenes) do
        if type(k) == "number" and k > 0 then return true end
    end
    return false
end

-- 登录同步摘要:重点打印雷达任务数与 radarConfig 命中情况
function Driver:log_sync()
    local sd = self.sync_data
    local events = sd.get_radar_events and sd:get_radar_events() or sd.radar_events
    local total, active = 0, 0
    local active_ids = {}
    for k, v in pairs(events or {}) do
        if type(v) == "table" then
            total = total + 1
            if tonumber(v.status) == 1 then
                active = active + 1
                active_ids[#active_ids + 1] = tostring(v.eventId or k)
            end
        end
    end
    logf("登录同步就绪: radarEvents 共 %d 条, status=1 有 %d 条 [eventId: %s]",
        total, active, #active_ids > 0 and table.concat(active_ids, ",") or "无")

    -- 暗影任务落地摘要:验证 dailyShadowTasks / dailyShadowBase 是否进入缓存
    -- (status: 0未开始/1进行中/2完成未领/3完成已领)
    local shadow_tasks = sd.get_shadow_tasks and sd:get_shadow_tasks() or sd.shadow_tasks or {}
    local shadow_total = 0
    local shadow_by_status = { [0] = 0, [1] = 0, [2] = 0, [3] = 0 }
    local shadow_desc = {}
    for id, t in pairs(shadow_tasks) do
        if type(t) == "table" then
            shadow_total = shadow_total + 1
            local st = tonumber(t.status) or -1
            shadow_by_status[st] = (shadow_by_status[st] or 0) + 1
            if #shadow_desc < 10 then
                shadow_desc[#shadow_desc + 1] = string.format("%s:cfg%s:st%s:obj%s",
                    tostring(id), tostring(t.cfgId), tostring(st), tostring(t.sceneObjId))
            end
        end
    end
    table.sort(shadow_desc)
    logf("登录同步就绪: shadowTasks 共 %d 条 [状态 0/1/2/3=%d/%d/%d/%d] [%s]",
        shadow_total, shadow_by_status[0] or 0, shadow_by_status[1] or 0,
        shadow_by_status[2] or 0, shadow_by_status[3] or 0,
        #shadow_desc > 0 and table.concat(shadow_desc, ",") or "无")
    local shadow_base = sd.get_shadow_base and sd:get_shadow_base() or sd.shadow_base or {}
    logf("登录同步就绪: shadowBase openStar=%s dayRobTimes=%s dayHelpTimes=%s lastDayResetTime=%s",
        tostring(shadow_base.openStar), tostring(shadow_base.dayRobTimes),
        tostring(shadow_base.dayHelpTimes), tostring(shadow_base.lastDayResetTime))

    if active == 0 then
        logf("⚠ 当前账号没有 status=1 的雷达任务,radar_task 会先领取 status=2 奖励,再等待->结束")
    end
end

----------------------------------------------------------------------
-- 核心:每轮调 radar_task.call("step") 推进一步
--   有 proto -> 返回 (proto, args) 交给 sproto_client 编码发送
--   无 proto -> 返回 nil,由 not_before 退避后下一轮继续 tick
----------------------------------------------------------------------
function Driver:next_request(sync_data)
    local ok, a, b = pcall(self._next_request, self, sync_data)
    if not ok then
        self:finish(false, "next_request 异常: " .. tostring(a))
        return nil
    end
    return a, b
end

function Driver:_next_request(sync_data)
    if self.finished then return nil end
    if os.time() < self.not_before then return nil end

    -- 0) 等登录同步数据落地
    if self.stage == "wait_sync" then
        if not self:sync_ready() then
            if os.time() > self.sync_deadline then
                self:finish(false, "登录同步超时:world.scenes 为空(未收到 syncLoginData 推送)")
            end
            return nil
        end
        self:log_sync()
        self.stage = "radar"
    end

    if self.stage ~= "radar" then return nil end

    -- 1) 推进一步 radar_task 状态机
    local result = radar.call("step", sync_data, self.pkt) or {}
    self.steps = self.steps + 1
    self.last_status = result.status

    -- 有协议:发出去,记住在途请求
    if result.proto then
        self.pending = { proto = result.proto, at = os.time() }
        self.not_before = 0
        if self.verbose then
            if result.proto == "getMultiRadarReward" then
                -- 领取协议单独打印:events 逐项展开成 id:eventId,不再混用出征协议的 nil 字段
                logf("[req ] %-12s claim=%s events=%s", tostring(result.proto),
                    tostring(result.claim_count),
                    result.args and dump_claim_events(result.args) or "{}")
            else
                logf("[req ] %-12s radarId=%s subType=%s targetId=%s pos=(%s,%s)%s size=%s",
                    tostring(result.proto), tostring(result.radarId), tostring(result.subType),
                    tostring(result.target_id), tostring(result.target_x), tostring(result.target_y),
                    result.claim_count and string.format(" claim=%s", tostring(result.claim_count)) or "",
                    result.args and dump_args(result.args) or "{}")
            end
        end
        return result.proto, result.args or {}
    end

    -- 结束:无 status=1 任务,二次判断后 finished
    if result.status == "finished" then
        self:finish(true, "雷达流程正常结束(无 status=1 任务)")
        return nil
    end
    -- 配置缺失:eventId 在 radarConfig 找不到,无法继续该任务
    if result.status == "no_cfg" then
        self:finish(false, "radarConfig 未找到 eventId=" .. tostring(result.eventId))
        return nil
    end
    -- 出征被本地闸门挡住(编队在外/未进场景):短退避后重试,radar_task 内部会重发
    if result.status == "attack_scene_blocked" or result.status == "attack_troop_blocked" then
        if self.verbose then
            logf("[wait] %s: %s", tostring(result.status), tostring(result.reason))
        end
        self.not_before = os.time() + self.poll_secs
        return nil
    end

    -- 其余等待态(waiting / wait_dispatch / wait_home / attack_wait_*):延时再 tick
    if self.verbose and result.status ~= self._last_wait_logged then
        logf("[wait] %-16s %s", tostring(result.status), tostring(result.reason))
        self._last_wait_logged = result.status
    end
    self.not_before = os.time() + self.poll_secs
    return nil
end

----------------------------------------------------------------------
-- 回包处理:回喂 scene_ctx(进场景/部队登记)+ radar_ctx(记 addTroop 的 troopId)
----------------------------------------------------------------------
function Driver:record_response(proto_name, result, err_code)
    if self.finished then return end
    local pending = self.pending
    if not pending then
        -- 心跳/保活的回包不属于本流程,忽略
        return
    end
    self.pending = nil
    err_code = tonumber(err_code) or 0
    local cost = os.time() - (pending.at or os.time())

    if self.verbose then
        local brief = ""
        if proto_name == "addTroop" and type(result) == "table" then
            -- 8107 服 addTroop err=0 但 response 无 troopId:把整包安全打印出来,
            -- 便于确认字段(可能是 troopID/troop_id 等变体),用 dump_args 而非 cjson.encode。
            brief = string.format(" troopId=%s result={%s}",
                tostring(result.troopId or result.id), dump_args(result))
        end
        logf("[resp] %-12s err=%-4d cost=%ds%s", tostring(proto_name), err_code, cost, brief)
    end

    -- 关键:scene_ctx 先回喂(推进 enterScene/setAoiPos/登记部队),再回喂 radar_ctx(记 troopId)
    local ok_scene, err_scene = pcall(self.scene_ctx.on_response, self.scene_ctx, proto_name, result, err_code)
    if not ok_scene then
        logf("⚠ scene_ctx.on_response 异常: %s", tostring(err_scene))
    end
    local ok_radar, err_radar = pcall(self.radar_ctx.on_response, self.radar_ctx, proto_name, result, err_code)
    if not ok_radar then
        logf("⚠ radar_ctx.on_response 异常: %s", tostring(err_radar))
    end

    -- 回包已到,下一轮立即可 tick
    self.not_before = 0
end

----------------------------------------------------------------------
-- 收尾:打印雷达统计,处理多账号轮换/上报完成
----------------------------------------------------------------------
function Driver:finish(ok, reason)
    if self.finished then return end
    self.finished = true
    self.ok = ok
    self.reason = reason
    self.stage = "done"

    local rc = self.radar_ctx
    local st = (rc and rc.stats) or {}
    local account_name = self.account_name
        or (self.client.login_web_data and self.client.login_web_data.account)

    print("")
    logf("================ 用例结果 ================")
    logf("账号        : %s", tostring(account_name))
    logf("uid         : %s", tostring(self.client.uid))
    logf("结论        : %s (%s)", ok and "PASS" or "FAIL", tostring(reason))
    logf("radar step  : %d 次,最后状态 %s", self.steps, tostring(self.last_status))
    logf("检查/分派   : checks=%s dispatched=%s", tostring(st.checks), tostring(st.dispatched))
    logf("出征/回城   : addTroop 成功=%s, 回城=%s, 重试=%s, 等回城超时=%s",
        tostring(st.attack_sent), tostring(st.troop_home), tostring(st.add_retry),
        tostring(st.home_timeout or 0))
    logf("过滤/结束   : status≠1 跳过=%s 次, 结束态=%s",
        tostring(st.skip_status), tostring(rc and rc.finished))
    logf("一键领取   : 发送=%s 成功=%s 失败=%s",
        tostring(st.claim_sent or 0), tostring(st.claim_ok or 0), tostring(st.claim_err or 0))
    logf("============== 结果结束 ================")

    on_driver_done(self)
end

local function check_all_done()
    if done_reported then return end
    if active_conns > 0 and done_conns < active_conns then return end
    done_reported = true
    print(string.format("[radar] 线程 %s 连接全部结束(%d/%d),上报完成",
        tostring(identify), done_conns, active_conns))
    if wrk and wrk.report_done then wrk.report_done() end
end

on_driver_done = function(drv)
    if drv._reported then return end
    drv._reported = true
    if total_accounts > 0 and not drv.no_rotate then
        local acc, gidx = next_account()
        if acc then
            -- 换号必须换一份全新 sync_data
            local sync_mod = require "sync.sync_data"
            drv.client.sync_data = sync_mod.new()
            local new_drv = Driver.new(drv.client)
            new_drv.gidx = gidx
            new_drv:set_account(acc.user)
            drv.client:set_task_manager(new_drv)
            drv.client:relogin({ account = acc.user, kingdomId = acc.kingdomId })
            logf("轮换账号 %s kingdomId=%s (第 %s 个,配额 %s)",
                tostring(acc.user), tostring(acc.kingdomId), tostring(gidx), tostring(total_accounts))
            return
        end
    end
    done_conns = done_conns + 1
    if not multi_mode then
        if wrk and wrk.report_done then wrk.report_done() end
    else
        check_all_done()
    end
end

----------------------------------------------------------------------
-- wrk 入口钩子
----------------------------------------------------------------------
function M.init(id, connections)
    identify = id
    proto_util.init()

    local file = str_env("WRK_TEST_ACCOUNT_FILE", config.user_ids_file)
    local list, err = load_accounts(file)
    if not list then
        print("[radar] " .. tostring(err))
        return
    end
    account_list = list
    account_total = #list
    if account_total == 0 then
        print("[radar] 账号文件无有效条目: " .. tostring(file))
        return
    end

    root_threads   = tonumber(config.threads) or 1
    active_conns   = tonumber(connections) or tonumber(config.connections) or 1
    total_accounts = tonumber(config.total_accounts) or 0
    multi_mode     = (active_conns > 1) or (root_threads > 1) or (total_accounts > 0)

    local want = str_env("WRK_TEST_ACCOUNT", nil)
    if want and want ~= "" then
        local picked, idx, missing = pick_account(list)
        if not picked then
            print(string.format("[radar] 账号文件 %s 中找不到指定账号 %s", tostring(file), tostring(missing)))
            return
        end
        forced_account, forced_index = picked, idx
    elseif not multi_mode then
        forced_account, forced_index = pick_account(list)
    end

    base_index = forced_index or int_env("WRK_TEST_ACCOUNT_INDEX", 1)
    if base_index < 1 then base_index = 1 end
    account, account_index = forced_account, forced_index

    print(string.format("[radar] 账号文件 %s, 共 %d 条", tostring(file), account_total))
    print(string.format("[radar] threads=%s connections=%s 配额=%s 指定账号=%s",
        tostring(config.threads), tostring(config.connections),
        total_accounts > 0 and tostring(total_accounts) or "不轮换",
        forced_account and tostring(forced_account.user) or "无(取第1条)"))

    math.randomseed(os.time() + (identify or 0) * 1000)
end

function M.connected(fd)
    if clients[fd] then return end

    local acc, gidx = pick_for_connection()
    if not acc then
        print("[radar] 无可用账号(配额用尽),放弃连接 fd=" .. tostring(fd))
        done_conns = done_conns + 1
        if multi_mode then check_all_done()
        elseif wrk and wrk.report_done then wrk.report_done() end
        return
    end

    local client_mod = require "client.sproto_client"
    local client = client_mod.new(fd)
    clients[fd] = client

    client.login_host = config.host
    client.login_port = config.port
    client._on_reconnect = function(oldfd, newfd)
        local c = clients[oldfd]
        if not c then return end
        clients[oldfd] = nil
        clients[newfd] = c
    end

    local driver = Driver.new(client)
    driver.gidx = gidx
    driver:set_account(acc.user)
    client:set_task_manager(driver)

    client:start({ account = acc.user, kingdomId = acc.kingdomId })
    print(string.format("[radar] 开始登录 fd=%s account=%s kingdomId=%s (文件第 %s 条)",
        tostring(fd), tostring(acc.user), tostring(acc.kingdomId), tostring(gidx)))
end

function M.writeable(fd)
    local client = clients[fd]
    if not client then return "", 0 end
    LOG_TAG = (client.login_web_data and client.login_web_data.account) or nil

    local driver = client.task_mgr
    if driver and driver.watch then driver:watch(client) end

    local data, proto_id, over = client:writeable()
    if over then clients[fd] = nil; return "", 0 end
    if proto_id == -1 or not data or #data == 0 then return "", 0 end
    return data, #data
end

function M.readable(fd, buffer, sz)
    local MSG = {}
    local function dispatch_msg(msg_fd, msg, msg_sz)
        local client = clients[msg_fd]
        if not client then return -1, 1 end
        LOG_TAG = (client.login_web_data and client.login_web_data.account) or nil
        local payload = netpack.unpackraw(msg, msg_sz)
        if not payload or #payload == 0 then return -2, 0 end
        local result = client:readable(payload)
        if result == 0 then return 0, 1 end
        return -1, 1
    end
    MSG.data = dispatch_msg
    local function dispatch_queue()
        local readhandle, result = -1, 0
        for msg_fd, msg, msg_sz in netpack.pop, queue do
            local r1, r2 = dispatch_msg(msg_fd, msg, msg_sz)
            if r1 == 0 then readhandle = 0 end
            result = result + r2
        end
        return readhandle, result
    end
    MSG.more = dispatch_queue

    local q, msg_type, fd2, msg, sz2 = netpack.filter(queue, buffer, sz, fd)
    queue = q
    if msg_type == "data" then return MSG[msg_type](fd2, msg, sz2)
    elseif msg_type == "more" then return MSG[msg_type]() end
    return -2, 0
end

function M.delay(fd)
    return int_env("WRK_TEST_DELAY", 20)
end

function M.heartbeat(fd)
end

return M
