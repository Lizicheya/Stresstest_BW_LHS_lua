-- 单账号沙盘联调用例(wrk 主入口)
-- 目的:用「指定账号」走一遍真实登录,登录成功后按真实协议顺序执行
--   enterScene(进场景) -> setAoiPos(设置 AOI) -> findSceneObj(搜怪) -> addTroop(出征打怪)
-- 并逐步打印请求参数与服务器回包,用于上线前的单账号人工验证。
--
-- ============================ 运行方式 ============================
-- 规模/节奏/打法的「常量」全在 game_bw/test/test_const.lua:改那里即可控制
--   连接数 connections / 线程数 threads / 账号总数 total_accounts / 时长 duration …
-- （single 分组 = 单账号排障,multi 分组 = 多账号并发;环境变量仍可临时覆盖）
--
-- 不在正常压测链路上:本文件通过环境变量 WRK_MAIN_ENTRY 覆盖 main_entry 启动,
-- 并发规模与账号配额来自 test_const.lua(批处理会设 WRK_TEST_PROFILE 选分组)。
-- 直接双击 run_test_find_attack_monster.bat 即可,也可手动:
--   cd /d e:\LuaYaCe\wrk_tcp
--   set WRK_MAIN_ENTRY=test.test_find_attack_monster
--   set WRK_TEST_ACCOUNT=A001          (可选:指定账号,缺省取账号文件第 1 条)
--   .\wrk.exe
--
-- ============================ 可调环境变量 ============================
-- 所有可调项都有「常量」形式,统一放在 game_bw/test/test_const.lua:
-- 改那里就不用设环境变量,也不用给批处理传参。
-- 生效优先级:环境变量/批处理参数 > test_const.lua 常量 > 代码缺省。
-- 键名规则:去掉 WRK_TEST_ / WRK_ 前缀后转小写,如 WRK_TEST_OBSERVE -> observe。
-- 下面这些环境变量用于「临时」改某一项:
--   WRK_TEST_CONNECTIONS     并发连接数(缺省 1 = 单账号排障)。N>1 时每条连接登录一个不同账号,
--                            各账号独立走「登录 -> 进场景 -> 刷视野 -> 选靶 -> 出征 -> 观察」
--   WRK_TEST_THREADS         wrk 线程数(缺省 1);账号按线程跨步分配,线程间不重复
--   WRK_TEST_TOTAL_ACCOUNTS  账号配额(缺省 0 = 每连接只跑 1 个账号);>0 时连接跑完自动换号继续
--   WRK_TEST_DELAY           空闲轮询间隔毫秒(缺省 20;连接多时调大如 50)
--   WRK_TEST_ACCOUNT        指定账号名(对应账号文件里的 user 字段,如 A001)
--                           注:多连接下点名账号会导致同号互踢,仅单连接用
--   WRK_TEST_ACCOUNT_INDEX  起始序号(1 起;多连接时从这里往后顺次分配)
--   WRK_TEST_ACCOUNT_FILE   账号文件(缺省 robot/ycf_a.txt,读取逻辑与压测一致)
--   WRK_TEST_MONSTER_LV     指定要打的怪等级(缺省 0 = 打自身可打最高等级)
--   WRK_TEST_ATTACK_TIMES   出征几轮(缺省 1)。>1 时每轮打完都等这支部队回到主堡,
--                           再重新选靶打下一轮,直到打满轮数
--   WRK_TEST_HOME_WAIT      每轮之间等部队回城的上限秒数(缺省 180)
--   WRK_TEST_HOME_GRACE     派兵后至少等几秒才认「已回城」(缺省 8,防刚派出就误判)
--   WRK_TEST_TIMEOUT        单轮的用例超时秒数(缺省 120;多轮时整体自动加 (轮数-1)*HOME_WAIT)
--   WRK_TEST_SYNC_TIMEOUT   等待登录同步的超时秒数(缺省 30)
--   WRK_TEST_VERBOSE        "0" 关闭 scene_task 明细日志(缺省开启)
--
--   WRK_TEST_OBSERVE        出征后跟踪观察的秒数(缺省 90;进战斗即结束)
--   WRK_TEST_REQUIRE_PUSH   1 = 只认服务端战斗推送,目标变化一律不作数(缺省 0)
--   WRK_TEST_STUCK_SECS     部队坐标多久不变算卡死(缺省 30)
--   WRK_TEST_TROOP_WAIT     等在外部队回城的最长秒数(缺省 90)
--   WRK_TEST_RECOVER_AFTER  等多少秒后主动召回卡死部队(缺省 20)
--   WRK_TEST_NO_BUSY_CHECK  1 = 跳过本地"部队在外"拦截,直接发 addTroop
--   WRK_TEST_FORMATION      指定编队(缺省 0 = 用 scene_def 默认)
--   WRK_TEST_ARMY_CAPACITY  覆盖带兵上限(调试用)
--   WRK_TEST_MIN_DIST       选靶最小距离(格,缺省 2)
--   WRK_TEST_LOCK            1 = 到点未开战时补发 setTroopTarget 锁定(缺省 0)
--   WRK_TEST_LOCK_DELAY     派兵后多久才允许补锁定(缺省 3 秒)
--
--   ---- 攻击模式开关(与压测共用同一个值) ----
--   WRK_ATTACK_MODE         "aoi" / "find";不设则看 wrk_tcp/config.lua 的 attack_mode
--   WRK_TEST_MODE           旧变量,保留兼容;WRK_ATTACK_MODE 优先于它
--
--   ---- AOI 视野选目标模式(attack_mode = aoi 时生效) ----
--   WRK_TEST_TARGET_TYPE    指定目标类型:"monster" / "monster,boss" / "castle,troop"
--                           缺省用 scene_def 的类型权重(troop5/castle4/monster1/boss1)
--   WRK_TEST_TYPE_WEIGHTS   覆盖类型权重:"troop:5,castle:4,monster:1" (缺省用上面的配比)
--                           指定的多个类型之间也按该配比抽(类型权重优先于均匀随机)
--   WRK_TEST_AOI_RADIUS     视野内筛选半径(格),缺省 0 = 不限
--   WRK_TEST_AOI_TIMEOUT    等 syncAoiUpdateData 的超时秒数(缺省 15)
--   WRK_TEST_AOI_SCAN       视野内无目标时换视角重扫的次数(缺省 0,不换点)
--
-- ============================ 设计说明 ============================
-- 1) 登录逻辑完全复用 client/sproto_client.lua(reqlogin -> reconnect 网关 -> reqAuth),
--    本文件只负责建连接、装配协议、驱动收发,不复制登录代码。
-- 2) 登录成功后客户端进入 STATE_IDLE,会回调 task_mgr:next_request 取下一个请求。
--    这里把一个「单账号流程驱动器」伪装成 task_mgr 注入,按固定阶段推进:
--      wait_sync -> enterScene -> setAoiPos -> [aoi] aoiWait -> attackAoi -> observe
--                                        [find] findSceneObj -> addTroop -> observe
--    响应到达时客户端回调 record_response,驱动器据此推进阶段并回灌 scene_task 状态机。
-- 3) 每个阶段的请求都由 scene/scene_task.lua 生成(与压测链路同一套组包逻辑),
--    因此这里验证通过 = 压测链路里对应的请求也是对的。

local proto_util = require "proto_util"
local netpack    = require "netpack"
local config     = require "config"
local cjson      = require "cjson"
local scene      = require "scene.scene_task"
local def        = require "scene.scene_def"

local M = {}

-- 客户端状态常量(与 client/sproto_client.lua 的 M.STATE_xxx 一致;此处仅做判定)
local STATE_IDLE = 6
local STATE_NONE = 8

local identify              -- 本线程 id
local clients = {}          -- fd -> sproto_client
local queue                 -- netpack 拆包队列
local account               -- 单账号模式:选中的账号记录 { user=..., kingdomId=..., nickName=... }
local account_index         -- 选中账号在文件中的序号
local account_total = 0     -- 账号文件条目总数
local account_list = {}     -- 账号文件解析结果(多账号分配用)
local forced_account        -- 显式指定的账号(WRK_TEST_ACCOUNT/单账号模式)
local forced_index

-- ---------------- 多账号并发(WRK_TEST_CONNECTIONS / WRK_TEST_THREADS) ----------------
-- 每个连接登录一个不同账号:分配器与 main_bw.next_account 同一套线程跨步,
-- 保证多线程/多连接之间不会撞到同一个账号(同号多登录会被服务器互踢)。
local root_threads = 1      -- wrk 线程数
local client_seq = 0        -- 本线程已分配的账号数
local base_index = 1        -- 起始序号(WRK_TEST_ACCOUNT_INDEX / 点名账号的序号)
local total_accounts = 0    -- 账号总配额,0 = 每连接只跑 1 个账号(不轮换)
local multi_mode = false    -- 是否多账号模式(影响「何时上报完成」)
local active_conns = 0      -- 本线程连接数
local done_conns = 0        -- 已结束的连接数
local done_reported = false -- 是否已向 C 层上报完成(每线程仅一次)
local LOG_TAG               -- 日志里的账号前缀(多账号并发时分清是谁打的)

----------------------------------------------------------------------
-- 日志:统一前缀,带上毫秒,便于对照服务器日志时间
----------------------------------------------------------------------
local function logf(fmt, ...)
    local ms = math.floor((os.clock() % 1) * 1000)
    local ok, msg = pcall(string.format, fmt, ...)
    -- 多账号并发时带上账号,否则多路日志交织在一起完全分不清是谁的
    local tag = LOG_TAG and ("[" .. tostring(LOG_TAG) .. "]") or ""
    print(string.format("[%s.%03d][test]%s %s",
        os.date("%H:%M:%S"), ms, tag, ok and msg or tostring(fmt)))
end

-- 联调常量表(线程数/账号总数/观察时长/选靶参数 … 都在 game_bw/test/test_const.lua)
-- 取值优先级:环境变量 > 常量 > 调用处给的缺省值
local TEST_CONST = config.test_const or {}

-- 环境变量名 -> 常量键:去掉前缀转小写
--   WRK_TEST_TROOP_WAIT -> troop_wait / WRK_ATTACK_MODE -> attack_mode
local function const_key(name)
    local k = name:gsub("^WRK_TEST_", ""):gsub("^WRK_", "")
    return k:lower()
end

local function const_value(name)
    local v = TEST_CONST[const_key(name)]
    if v == nil or v == "" then return nil end
    return v
end

-- 读整数:环境变量优先,其次常量
local function int_env(name, default)
    local v = tonumber(os.getenv(name) or "")
    if not v then v = tonumber(const_value(name)) end
    if not v then return default end
    return math.floor(v)
end

-- 读字符串:环境变量优先,其次常量(空串视为未设置)
local function str_env(name, default)
    local v = os.getenv(name)
    if v and v ~= "" then return v end
    v = const_value(name)
    if v == nil then return default end
    return tostring(v)
end

-- 供离线用例校验「环境变量 > 常量 > 缺省」的取值规则
M.resolve_int = int_env
M.resolve_str = str_env

-- 数字转文本:cjson 把 JSON 整数解成浮点(1 -> 1.0),日志里还原成整数形式
local function fmt_num(v)
    local n = tonumber(v)
    if not n then return tostring(v) end
    if n == math.floor(n) then return string.format("%d", n) end
    return tostring(n)
end

-- 64 位整数安全比较:math.type 是 integer 时原样返回,
-- 否则 5.5e18 级的场景对象 id / troopId 会被 double 抹掉低位,比较必错
local function as_int64(v)
    if v == nil then return nil end
    if math.type(v) == "integer" then return v end
    if type(v) == "number" then return math.tointeger(v) or v end
    if type(v) == "string" then
        local n = tonumber(v)
        if not n then return nil end
        return math.tointeger(n) or n
    end
    return nil
end

-- 取表的条目数(兼容数组与 sproto map)
local function count_table(t)
    if type(t) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- 取第一个元素(兼容数组与 map)
local function first_value(t)
    if type(t) ~= "table" then return nil end
    return t[1] or next(t)
end

-- 单值转短字符串(嵌套表只展开一层,避免刷屏)
local function fmt_val(v, max_items)
    if type(v) ~= "table" then return tostring(v) end
    local parts, n = {}, 0
    for k, vv in pairs(v) do
        n = n + 1
        if n > (max_items or 8) then
            parts[#parts + 1] = "..."
            break
        end
        parts[#parts + 1] = tostring(k) .. "=" ..
            (type(vv) == "table" and "{...}" or tostring(vv))
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

-- 请求参数转一行日志文本(键排序,便于对比)
local function dump_args(args)
    if type(args) ~= "table" then return tostring(args) end
    local keys = {}
    for k in pairs(args) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = tostring(k) .. "=" .. fmt_val(args[k])
    end
    return table.concat(parts, " ")
end

----------------------------------------------------------------------
-- 账号文件读取:与 main_bw.M.init 的逻辑完全一致
-- 格式:第 1 行 Record time(跳过),第 2 行起每行一个 JSON {"user":"A001",...}
----------------------------------------------------------------------
local function load_accounts(path)
    local f = io.open(path, "r")
    if not f then
        return nil, "账号文件打开失败: " .. tostring(path)
    end
    local lines = {}
    for line in f:lines() do
        if line and line ~= "" then lines[#lines + 1] = line end
    end
    f:close()

    local list = {}
    for i = 2, #lines do
        local ok, data = pcall(cjson.decode, lines[i])
        if ok and type(data) == "table" and data.user then
            list[#list + 1] = data
        end
    end
    return list
end

-- 选取要登录的账号:显式账号名 > 序号 > 第 1 条
local function pick_account(list)
    local want = os.getenv("WRK_TEST_ACCOUNT")
    if want and want ~= "" then
        for i, a in ipairs(list) do
            if a.user == want then return a, i end
        end
        for i, a in ipairs(list) do
            if string.upper(tostring(a.user)) == string.upper(want) then return a, i end
        end
        return nil, nil, want
    end

    local idx = int_env("WRK_TEST_ACCOUNT_INDEX", 1)
    if idx < 1 then idx = 1 end
    return list[idx], idx
end

----------------------------------------------------------------------
-- 账号分配器(多账号并发用):线程跨步取号,与 main_bw.next_account 同一套规则
--   gidx = base_index + client_seq * threads + (identify - 1)
-- ⚠ wrk 的线程 id 是 1 起(thread_main: t->identify = i + 1),所以这里要减 1;
--   否则单线程第一个连接会从第 2 条账号开始,白丢一个号。
-- 这样 thread1 拿 1,3,5…、thread2 拿 2,4,6…,各线程序号互不重叠 →
-- 每个连接登录的都是不同账号(同号多登录会被服务器互踢)。
-- 返回:账号记录, 序号;配额用尽/文件为空时返回 nil
----------------------------------------------------------------------
local function next_account()
    local n = #account_list
    if n == 0 then return nil end

    local gidx = base_index + client_seq * root_threads + ((identify or 1) - 1)
    client_seq = client_seq + 1
    -- 账号总配额:编号超过配额就不再分配(所有线程合计)
    if total_accounts > 0 and gidx > total_accounts then return nil end
    if gidx > n then return nil end
    return account_list[gidx], gidx
end

-- 为一条新连接挑账号:点名账号优先(单账号排障),否则走分配器
local function pick_for_connection()
    if forced_account then return forced_account, forced_index end
    return next_account()
end

-- 解析类型权重覆盖:"troop:5,castle:4,monster:1" -> { troop=5, castle=4, monster=1 }
-- 不设则返回 nil,由 scene_def.DEFAULT.aoi_type_weights 决定(当前 5:4:1)
local function parse_type_weights(s)
    if not s or s == "" then return nil end
    local out = {}
    for cls, w in string.gmatch(s, "(%a[%a_]*)[^%d%-]*(-?%d+)") do
        out[cls] = tonumber(w)
    end
    return next(out) and out or nil
end

----------------------------------------------------------------------
-- 单账号流程驱动器:伪装成 task_mgr 注入 sproto_client
--   next_request(sync_data)              -> 产出当前阶段的请求
--   record_response(proto, result, err)  -> 消费回包,推进阶段
--   watch(client)                        -> 登录失败/整体超时看护
----------------------------------------------------------------------
local Driver = {}
Driver.__index = Driver
M.Driver = Driver

-- 阶段说明(仅用于日志)
local STAGE_TEXT = {
    wait_sync    = "等待登录同步",
    enterScene   = "进入场景",
    setAoiPos    = "设置 AOI",
    findSceneObj = "搜索怪物",
    addTroop     = "出征打怪",
    aoiWait      = "等 AOI 视野推送",
    attackAoi    = "视野内选靶出征",
    troopWait    = "等部队回城",
    waitHome     = "等本轮回城(准备下一轮)",
    observe      = "观察部队推送",
    done         = "结束",
}

function Driver.new(client, opts)
    local self = setmetatable({}, Driver)

    self.client = client
    self.sync_data = client.sync_data
    self.opts = opts or {}
    self.ctx = scene.get(self.sync_data)

    self.stage = "wait_sync"
    self.pending = nil            -- 在途请求 { stage=, proto=, at= }
    self.not_before = 0           -- 早于该时间不发下一个请求(重试退避)
    self.retry = {}               -- 各阶段重试计数
    self.max_retry = 3

    self.attack_done = 0
    self.max_attack = math.max(1, int_env("WRK_TEST_ATTACK_TIMES", 1))
    self.monster_lv = int_env("WRK_TEST_MONSTER_LV", 0)

    -- 多轮出征(attack_times > 1):
    --   每轮打完不立刻再派(服务器会回 575 复用旧部队),而是等这支部队真正回城,
    --   回到主堡后再选下一个目标打下一轮,直到打满 attack_times 轮。
    self.round = 0                              -- 已完成的轮次(派兵成功即 +1)
    self.home_wait = nil                        -- 等回城的现场 { troop_id, at, deadline, ... }
    self.home_wait_secs = int_env("WRK_TEST_HOME_WAIT", 180)   -- 每轮等回城的上限
    self.home_grace = int_env("WRK_TEST_HOME_GRACE", 8)        -- 派兵后至少等几秒才认「回城了」

    -- 模式:find = 老链路(findSceneObj 服务器全局搜索,只能搜怪)
    --       aoi  = 新链路(setAoiPos 刷视野 -> 视野内按类型选靶 -> addTroop)
    -- 与压测共用同一个开关:config.attack_mode / WRK_ATTACK_MODE,
    -- 本用例仍兼容旧变量 WRK_TEST_MODE(优先级高于配置,便于临时切换)。
    self.mode, self.mode_source = def.resolve_attack_mode(nil, def.ATTACK_MODE.AOI)
    self.target_type = str_env("WRK_TEST_TARGET_TYPE", nil)
    -- 类型权重(仅 aoi 模式):留空用 scene_def 默认 5:4:1
    self.type_weights = parse_type_weights(str_env("WRK_TEST_TYPE_WEIGHTS", nil))
    self.aoi_radius = int_env("WRK_TEST_AOI_RADIUS", 0)
    -- 太近的目标不选:贴在同一格上部队根本不用走,连"有没有出兵"都验证不出来。
    -- 注意「近」≠「不能打」:目标离主堡 3~5 格时部队会「到达 → 后退几格 → 进战斗」
    -- (正常交战准备),所以门槛只用来剔掉真正零距离的退化情形。
    self.min_dist = int_env("WRK_TEST_MIN_DIST", 2)
    -- 派兵后多久才允许补发 setTroopTarget(锁定目标);离线测试设 0 免等
    self.lock_delay = int_env("WRK_TEST_LOCK_DELAY", 3)
    -- 是否在「到了但没开战」时补发 setTroopTarget 锁定目标。
    -- 默认关:真机上部队到点后会自己后退几格再进战斗,这个补刀反而会打断它。
    self.lock_enabled = int_env("WRK_TEST_LOCK", 0) == 1
    self.aoi_timeout = int_env("WRK_TEST_AOI_TIMEOUT", 15)
    self.scan_left = int_env("WRK_TEST_AOI_SCAN", 0)
    self.aoi_deadline = 0

    -- 部队在外时的等待(第二次连跑最容易撞上:上一次出征的部队还没回城)
    self.troop_back_stage = nil    -- 等完之后回到哪个阶段
    self.troop_wait_deadline = 0   -- 整体超时(超过就判失败)
    self.troop_wait_until = 0      -- 本次等到什么时候可以再试
    self.troop_wait_log_at = 0
    self.troop_wait_saw_busy = false
    self.dispatch = nil            -- 本次派兵记录 { troop_id=, target_id=, at= }

    -- 调试开关:跳过「自己的部队还在外」的本地拦截,直接把 addTroop 发给服务器。
    -- 用来区分「本地闸门太严(部队其实已到家)」和「服务器确实认为部队在外(回 575)」。
    self.no_busy_check = int_env("WRK_TEST_NO_BUSY_CHECK", 0) == 1

    -- 出征后的观察(跟踪)窗口:要看得到「部队走到目标并开打」,不能只看出门那几秒。
    -- 目标可能在 20 格外,行军要几十秒,所以默认放宽到 90s;到达就提前结束。
    self.observe_secs = int_env("WRK_TEST_OBSERVE", 90)

    -- 用哪个编队(0 = 不指定,沿用 scene_def 默认的 1)。
    -- 编队 1 的部队卡死时,可以换编队 2 继续跑,不至于整个账号废掉。
    self.formation_id = int_env("WRK_TEST_FORMATION", 0)

    -- 带兵上限覆盖:0 = 不覆盖,按属性表 487(真实带兵上限)取值
    self.army_capacity = int_env("WRK_TEST_ARMY_CAPACITY", 0)

    -- 开战只认服务端推送(常量 require_push=1 或 set WRK_TEST_REQUIRE_PUSH=1)。
    -- 打开后「目标被打动」只写日志,不再当作开战成功。
    self.require_push = int_env("WRK_TEST_REQUIRE_PUSH", 0) == 1

    -- 防呆:只设了「选靶相关」变量却仍要求 find 模式,几乎肯定是漏了模式开关
    -- (find 链路根本不看这些变量,不提示的话就会被误读成「权重/类型没生效」)
    if self.mode ~= "aoi" and (self.target_type or self.type_weights) then
        self.mode = "aoi"
        self.mode_forced = true
    end

    local now = os.time()
    self.started_at = now
    self.sync_deadline = now + int_env("WRK_TEST_SYNC_TIMEOUT", 30)
    -- 单轮超时;多轮时把「回合间等回城」的时间也算进整体上限(否则第 2 轮就被判超时)
    self.timeout_secs = int_env("WRK_TEST_TIMEOUT", 120)
    self.deadline = now + self.timeout_secs + (self.max_attack - 1) * self.home_wait_secs
    self.round_started_at = now

    self.finished = false
    self.ok = false
    self.login_logged = false

    -- 单账号联调默认打开 scene_task 的明细日志(常量 verbose="0" 或环境变量可关)
    if str_env("WRK_TEST_VERBOSE", "1") ~= "0" then
        scene.verbose = true
    end
    return self
end

-- 客户端登录成功回调 set_uid / set_account(保持与 protocol_task 相同的接口)
function Driver:set_uid(uid) self.uid = uid end
function Driver:set_account(name) self.account_name = name end

----------------------------------------------------------------------
-- 登录失败 / 超时看护:登录阶段不会走到 next_request,必须独立检查
----------------------------------------------------------------------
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
        self:finish(false, string.format("整体超时(%ds,第 %d/%d 轮),当前阶段 %s",
            (self.deadline or 0) - (self.started_at or 0),
            self.round or 0, self.max_attack or 1,
            tostring(STAGE_TEXT[self.stage] or self.stage)))
    end
end

----------------------------------------------------------------------
-- 同步数据就绪判定:world.scenes 是进场景的唯一数据来源
----------------------------------------------------------------------
function Driver:sync_ready()
    local world = self.sync_data and self.sync_data.world
    local scenes = type(world) == "table" and world.scenes or nil
    if type(scenes) ~= "table" then return false end
    for k in pairs(scenes) do
        if type(k) == "number" and k > 0 then return true end
    end
    return false
end

-- 登录同步摘要:确认进场景/出征所需的数据都拿到了
function Driver:log_sync()
    local sd = self.sync_data
    local world = sd.world or {}
    local scene_parts = {}
    for k, v in pairs(world.scenes or {}) do
        scene_parts[#scene_parts + 1] = tostring(k) .. "->" .. tostring(v)
    end

    local day = 1
    if type(sd.get_server_day) == "function" then day = sd:get_server_day() end
    logf("登录同步就绪: 开服第 %s 天, 场景 %s, 主堡(%s,%s)",
        tostring(day), table.concat(scene_parts, ","),
        tostring(world.castleX), tostring(world.castleY))

    local army_parts = {}
    for id, num in pairs(sd.armys or {}) do
        army_parts[#army_parts + 1] = tostring(id) .. "=" .. tostring(num)
    end
    table.sort(army_parts)
    logf("兵种: %s", #army_parts > 0 and table.concat(army_parts, " ") or "(空)")

    local hero_parts = {}
    for id in pairs(sd.heros or {}) do hero_parts[#hero_parts + 1] = tostring(id) end
    table.sort(hero_parts)
    logf("英雄: %s", #hero_parts > 0 and table.concat(hero_parts, ",") or "(空)")

    if type(sd.get_building_lv) == "function" then
        logf("主堡等级: %s", tostring(sd:get_building_lv(def.DEFAULT.castle_build_id)))
    end

    -- 出征带兵:上限来自属性表(487=带兵上限),兵力来自兵种表
    local battle_type = (def.ADD_TROOP and def.ADD_TROOP.BATTLE) or "battle"
    local ctx0 = self.ctx
    if ctx0 and type(ctx0.get_troop_capacity) == "function" then
        local total_soldiers = 0
        for _, num in pairs(sd.armys or {}) do
            total_soldiers = total_soldiers + (tonumber(num) or 0)
        end
        local cap0 = ctx0:get_troop_capacity(battle_type)
        logf("出征带兵: 带兵上限=%s (属性 %s) 拥有兵力=%s",
            tostring(cap0),
            tostring(def.DEFAULT.attr_capacity_battle), tostring(total_soldiers))
        -- 带兵上限太低时出征就是送死:部队会被全灭(syncTroopDeaded),不但打不动,
        -- 还会让「每轮等回城」迟迟等不到人 —— 真机上 4 个号就是这么只打了 1 轮。
        if (tonumber(cap0) or 0) < 200 then
            logf("  ⚠ 带兵上限只有 %s,打主堡/玩家部队基本必败(会被全灭)。"
                .. "若属性 %s 明显比同服其它号小很多,先检查该账号校场/科技;"
                .. "临时可只打怪(set WRK_TEST_TARGET_TYPE=monster)或换号。",
                tostring(cap0), tostring(def.DEFAULT.attr_capacity_battle))
        end
    end

    -- 属性表:带兵上限这类数值就藏在这里(排障时很有用;
    -- 原来只打前 20 项,常见属性 id(如 487)排在后面会被截掉,看不出有没有)
    local attr_parts = {}
    local n_attr = 0
    for k, v in pairs(sd.attributes or {}) do
        n_attr = n_attr + 1
        if n_attr <= 80 then
            attr_parts[#attr_parts + 1] = tostring(k) .. "=" .. tostring(v)
        end
    end
    if n_attr > 0 then
        logf("属性(%d 项): %s", n_attr, table.concat(attr_parts, " "))
    end

    if self.mode == "aoi" then
        local wparts = {}
        local w = self.type_weights or def.DEFAULT.aoi_type_weights or {}
        for _, cls in ipairs(def.TARGET_TYPE_ORDER) do
            if w[cls] then wparts[#wparts + 1] = cls .. "=" .. tostring(w[cls]) end
        end
        logf("模式: aoi(视野内选靶) 来源=%s 目标类型=%s 半径=%s 权重=%s%s%s",
            tostring(self.mode_source),
            tostring(self.target_type or "(按权重)"), tostring(self.aoi_radius),
            #wparts > 0 and table.concat(wparts, " ") or "(空)",
            self.type_weights and " (env 覆盖)" or "",
            self.mode_forced and " [已按选靶变量自动切换]" or "")
    else
        logf("模式: find(findSceneObj 服务器搜索) 来源=%s", tostring(self.mode_source))
        logf("  注意: find 链路只按 objType=131 搜怪,不会打主堡/部队;")
        logf("        要做「视野内按类型选靶」请把 attack_mode 改 aoi 或 set WRK_ATTACK_MODE=aoi")
    end
end

----------------------------------------------------------------------
-- AOI 视野:进入等待窗口 / 打印视野摘要
----------------------------------------------------------------------
function Driver:enter_aoi_wait()
    self.stage = "aoiWait"
    self.aoi_deadline = os.time() + self.aoi_timeout
end

-- aoi 选靶参数(与 pick/explain 共用,保证日志口径和实际选靶口径一致)
function Driver:aoi_opts()
    return {
        target_type = self.target_type,
        type_weights = self.type_weights,   -- nil = 用 scene_def 的默认配比 5:4:1
        radius = self.aoi_radius,
        min_dist = self.min_dist,           -- 太近的目标选不了:验证不出行军
        check_busy = not self.no_busy_check,
        formation_id = (self.formation_id and self.formation_id > 0) and self.formation_id or nil,
        -- 带兵上限:0/nil = 用属性表(487)的真实带兵数,调试时可强制指定
        total_capacity = (self.army_capacity and self.army_capacity > 0) and self.army_capacity or nil,
    }
end

-- 打印当前视野里有什么(分类计数 + 前 10 个对象明细)
function Driver:log_aoi(aoi)
    local ctx = self.ctx
    local sid = ctx.scenes or 0
    if not aoi then
        logf("AOI: 无对象池")
        return
    end

    logf("AOI 视野: %s", aoi:summary(sid))
    -- 自己这一侧的对象:主堡 + 自己在外的部队(判断上一次出征是否还挂在外面)
    local mine = {}
    if type(aoi.self_objects) == "function" then mine = aoi:self_objects(sid, 12) end
    for _, o in ipairs(mine) do
        logf("  self obj id=%s cls=%s type=%s pos=(%s,%s) status=%s owner=%s",
            tostring(o.id), tostring(o.cls), tostring(o.type),
            fmt_num(o.x), fmt_num(o.y), tostring(o.status), tostring(o.ownerId))
    end
    -- 关键排障行:收到多少、分类成什么、每类被什么条件剔掉、最后剩多少可选
    logf("AOI 过滤: %s", ctx:explain_aoi_line(self:aoi_opts()))
    logf("AOI aid 分布: %s (自己 aid=%s, uid=%s, 联盟包=%s)",
        aoi:aid_histogram(sid, 5), tostring(aoi.own_aid), tostring(aoi.own_uid),
        tostring(aoi.stats and aoi.stats.alliance or 0))
    if (aoi.own_aid or 0) <= 0 then
        logf("  ⚠ 没解析到自己的联盟 id: 「不打同盟」过滤实际不生效,可能打到盟友")
    end

    local samples = aoi:sample(sid, 10)
    for _, o in ipairs(samples) do
        logf("  obj id=%s cls=%s type=%s cfg=%s pos=(%s,%s) aid=%s owner=%s status=%s",
            tostring(o.id), tostring(o.cls), tostring(o.type), tostring(o.cfgId),
            fmt_num(o.x), fmt_num(o.y), tostring(o.aid), tostring(o.ownerId), tostring(o.status))
    end
end

----------------------------------------------------------------------
-- 产出当前阶段的请求
----------------------------------------------------------------------
function Driver:build_request()
    local ctx = self.ctx
    local stage = self.stage

    if stage == "troopWait" then
        -- 等自己的部队回城再派兵。
        -- 两种触发:①本地能看到部队还在外(ComTroop 推送);②服务器直接回 575。
        local busy = ctx:busy_troops()
        local now = os.time()
        -- 每轮采样一次,攒「位置长时间不动」的证据(卡死判定要靠时间累计)
        local stuck = ctx:aoi_stuck_troops(int_env("WRK_TEST_STUCK_SECS", def.DEFAULT.troop_stuck_secs or 30))
        if #stuck > 0 and not self.stuck_logged then
            self.stuck_logged = true
            logf("  ⚠ 部队 %s 停在 (%.1f,%.1f) 已经 %ds 没动:疑似卡死(不是行军慢)",
                tostring(stuck[1].id), stuck[1].x, stuck[1].y, stuck[1].held)
        end

        -- 卡死自救:给它重设目标(回自己主堡),看能不能重算路径走回去。
        -- 每支部队只试一次 —— 服务器不接受的话重复发也没意义,还会刷协议。
        self.recovered_troops = self.recovered_troops or {}
        if #stuck > 0 and not self.recovered_troops[tostring(stuck[1].id)] then
            self.recovered_troops[tostring(stuck[1].id)] = true
            local proto, args = ctx:recover_troop(stuck[1].id)
            if proto then
                logf("  尝试自救:让卡住的部队 %s 走回主堡 (setTroopTarget)", tostring(stuck[1].id))
                return proto, args
            end
            logf("  自救发不出去: %s", tostring(args and args.reason))
        end

        -- 视野外看不到、但闸门说它还在外的部队:等一会儿直接发召回。
        -- 这类僵尸(sync_data 里没有、AOI 里也看不到)靠 stuck 检测永远抓不到,
        -- 只能靠「闸门 + 时间」:它挡了我们这么久,就说明服务器还认为它在外面。
        local bf = busy[1]
        if bf and not bf.info
            and (now - (self.troop_wait_start or now)) >= int_env("WRK_TEST_RECOVER_AFTER", 20)
            and not self.recovered_troops[tostring(bf.id)] then
            self.recovered_troops[tostring(bf.id)] = true
            local proto, args = ctx:recover_troop(bf.id)
            if proto then
                logf("  部队 %s 在视野外一直没回来:直接发召回(setTroopTarget 回主堡)", tostring(bf.id))
                return proto, args
            end
            logf("  召回组不出来: %s", tostring(args and args.reason))
        end

        local ready = now >= (self.troop_wait_until or 0)
        if self.troop_wait_saw_busy and #busy == 0 then ready = true end

        if ready then
            local back = self.troop_back_stage or "attackAoi"
            self.troop_back_stage, self.troop_wait_deadline = nil, 0
            self.troop_wait_log_at, self.troop_wait_saw_busy = 0, false
            self.troop_wait_start = nil
            logf("  等待结束,继续 %s", tostring(STAGE_TEXT[back] or back))
            self.stage = back
            -- 已经等过一轮、本地仍然认为部队在外:放行一次,让服务器自己判。
            -- 真机验证过这种情形——本地看部队「还在外」,服务器却回 err=0 并把兵派了出去;
            -- 只听本地的会永远不派兵,只听服务器的又会在真忙碌时刷 575,所以先等再试探。
            if back == "attackAoi" and not self.probed_busy_once then
                self.probed_busy_once = true
                self.probe_busy = true
            end
            return nil
        end

        if now > (self.troop_wait_deadline or 0) then
            local t = busy[1]
            local tail = t and ("(部队 " .. tostring(t.id) .. " " .. scene.fmt_troop(t.info) .. ")") or ""
            if #stuck > 0 then
                -- 卡死 = 状态在行军中,但坐标长时间不动:服务器侧异常,等多久都不会回来。
                -- 这种情况要报清楚「不是派兵逻辑的问题」,方便换账号/等服务器清理。
                self:finish(false, string.format(
                    "账号有卡死部队(%d 支,状态行军中但 %ds 没动过),等 %ss 仍不回来:部队 %s 一直占着编队,"
                    .. "服务器对新的 addTroop 一律回 575。请改用其它账号,或在客户端手动召回该部队",
                    #stuck, stuck[1].held, tostring(int_env("WRK_TEST_TROOP_WAIT", 90)),
                    tostring(stuck[1].id)))
            else
                self:finish(false, string.format(
                    "等部队回城超时(%ss)%s:上一次出征的部队还没回来,服务器会拒绝新的 addTroop",
                    tostring(int_env("WRK_TEST_TROOP_WAIT", 90)), tail))
            end
            return nil
        end

        if now >= (self.troop_wait_log_at or 0) then
            self.troop_wait_log_at = now + 5
            local t = busy[1]
            logf("  等部队回城: 已知在外 %d 支%s (剩 %ds)", #busy,
                t and (" id=" .. tostring(t.id) .. " " .. scene.fmt_troop(t.info)) or "",
                (self.troop_wait_deadline or now) - now)
        end
        return nil

    elseif stage == "waitHome" then
        -- 第 N 轮打完了,等这支部队回到主堡再开始第 N+1 轮。
        -- 本阶段只在「确实回来了」或「超时」时才推进,期间不产任何请求。
        local hw = self.home_wait
        if not hw then
            self.stage = (self.mode == "aoi") and "attackAoi" or "findSceneObj"
            return nil
        end
        local now = os.time()
        local _, _, ast = self:aoi_troop_pos(hw.troop_id)

        -- 本轮战果只记日志、不拦流程:每轮都做完整校验会把整体时长拖到不可控。
        -- 真正的开战判定放在最后一轮的 observe(那里失败才算失败)。
        if not hw.battle_logged then
            local okb, why = self:battle_evidence(ast)
            if okb then
                hw.battle_logged = true
                logf("  ⚔ 第 %d/%d 轮已确认开战:%s", self.round, self.max_attack, tostring(why))
            end
        end

        -- 本轮战果:胜负、全灭都记一行 —— 直接解释「这支部队为什么没回来」
        local rrec = self:troop_battle_rec()
        if rrec then
            local lr = rrec.last_result
            if not hw.result_logged and lr and (lr.at or 0) >= (hw.at or 0) then
                hw.result_logged = true
                local win = ({ [0] = "失败", [1] = "胜利", [2] = "平局" })[tonumber(lr.isWin) or -1]
                logf("  ⚔ 第 %d/%d 轮战斗结果:%s", self.round, self.max_attack, tostring(win or "?"))
            end
            if not hw.dead_logged and (rrec.deads or 0) > 0
                and (rrec.last_dead or 0) >= (hw.at or 0) then
                hw.dead_logged = true
                logf("  ⚔ 第 %d/%d 轮部队全灭(syncTroopDeaded):编队已释放,直接开始下一轮",
                    self.round, self.max_attack)
            end
        end

        local home, why = self:check_round_home(hw)
        if home then
            logf("  ✓ 第 %d/%d 轮结束:%s", self.round, self.max_attack, why)
            self.home_wait = nil
            self.stage = hw.next_stage or "attackAoi"
            self.not_before = now + 1
            if self.round < self.max_attack then
                logf("  ── 开始第 %d/%d 轮:重新选靶出征", self.round + 1, self.max_attack)
            end
            return nil
        end

        -- 迟迟不回、坐标也不动:多半是服务器侧卡死,先试着召回一次(同 troopWait 的处理)
        local stuck = ctx:aoi_stuck_troops(
            int_env("WRK_TEST_STUCK_SECS", def.DEFAULT.troop_stuck_secs or 30))
        if #stuck > 0 and not hw.recovered
            and (now - (hw.at or now)) >= int_env("WRK_TEST_RECOVER_AFTER", 20) then
            hw.recovered = true
            local tid = hw.troop_id or stuck[1].id
            local proto, args = ctx:recover_troop(tid)
            if proto then
                logf("  第 %d/%d 轮:部队 %s 迟迟不动,尝试召回让它走回主堡",
                    self.round, self.max_attack, tostring(tid))
                return proto, args
            end
            logf("  召回组不出来: %s", tostring(args and args.reason))
        end

        if now > (hw.deadline or 0) then
            if #stuck > 0 then
                self:finish(false, string.format(
                    "第 %d/%d 轮:部队 %s 打完之后没回城,且坐标 %ds 没动过(疑似服务器侧卡死)。"
                    .. "等了 %ds 仍不回来 —— 请换账号,或在客户端手动召回这支部队",
                    self.round, self.max_attack, tostring(hw.troop_id),
                    stuck[1].held, self.home_wait_secs))
            else
                self:finish(false, string.format(
                    "第 %d/%d 轮:等部队回城超时(%ds),%s。\n"
                    .. "       部队没回来时服务器会拒绝新的 addTroop(575),所以不能接着打下一轮;"
                    .. "要等更久就把 test_const.lua 的 home_wait 调大(或 set WRK_TEST_HOME_WAIT)",
                    self.round, self.max_attack, self.home_wait_secs, why))
            end
            return nil
        end

        if now >= (hw.log_at or 0) then
            hw.log_at = now + 5
            logf("  等第 %d/%d 轮的部队回城: %s (剩 %ds)",
                self.round, self.max_attack, why, (hw.deadline or now) - now)
        end
        self.not_before = now + 1
        return nil

    elseif stage == "enterScene" then
        if ctx.enter_scene then self.stage = "setAoiPos"; return nil end
        local proto, args = ctx:do_enter_scene()
        if not proto then
            self:finish(false, "进场景前置失败: " .. tostring(args and args.reason))
            return nil
        end
        return proto, args

    elseif stage == "setAoiPos" then
        if ctx.set_aoi then self.stage = "findSceneObj"; return nil end
        local proto, args = ctx:set_aoi_pos_first()
        if not proto then
            local reason = (args and args.reason) or "unknown"
            if args and args.err == def.ERR.LOWER_CASTLE_LV then
                self:finish(false, "主堡等级不足,无法进沙盘: " .. tostring(reason))
            else
                self:finish(false, "设置 AOI 失败: " .. tostring(reason))
            end
            return nil
        end
        return proto, args

    elseif stage == "findSceneObj" then
        local proto, args = ctx:find_scene_obj_monster(self.monster_lv)
        if not proto then
            self:finish(false, "搜索条件不满足: " .. tostring(args and args.reason))
            return nil
        end
        return proto, args

    elseif stage == "addTroop" then
        -- ctx（self.ctx）其实是一张实例表（self.ctx = scene.get(self.sync_data)）；ctx.found是实例表的数据，所以可以直接读到对应实例表的数据
        -- found是数据可以直接从实例表取，诸如其他函数才需要ctx:add_monster_troop({})去找
        if not ctx.found then self.stage = "findSceneObj"; return nil end
        -- 先记下目标坐标:on_add_troop_result 成功后会清空 flow_target/found,
        -- 到收尾校验时就读不到了(观察阶段要靠它算「离目标还有多远」)
        local f = ctx.found
        self.pending_target = {
            id = f.id, x = tonumber(f.x), y = tonumber(f.y), kind = "monster",
        }
        local proto, args = ctx:add_monster_troop({})
        if not proto then
            if args and args.err == def.ERR.LOWER_CASTLE_LV then
                self:finish(false, "主堡等级不足,无法出征: " .. tostring(args.reason))
            elseif args and args.err == "TROOP_BUSY" then
                self:enter_troop_wait("addTroop", args.busy)
            else
                -- 目标失效:退回搜索
                self.stage = "findSceneObj"
            end
            return nil
        end
        return proto, args

    elseif stage == "aoiWait" then
        -- 等服务器把当前视野对象推完(isEnd)。本阶段不产请求,靠推送驱动。
        local aoi = ctx:get_aoi()
        if aoi and aoi:is_ready(ctx.scenes or 0) then
            self:log_aoi(aoi)
            self.stage = "attackAoi"
            return nil
        end
        if os.time() > (self.aoi_deadline or 0) then
            self:log_aoi(aoi)
            self:finish(false, string.format(
                "等 syncAoiUpdateData 超时(%ds):AOI 未就绪(服务器没推视野对象,或 setAoiPos 的 x/y 含义不符)",
                self.aoi_timeout))
        end
        return nil

    elseif stage == "attackAoi" then
        local opts = self:aoi_opts()
        if self.probe_busy then opts.check_busy = false end
        local target, reason = ctx:pick_aoi_target(opts)
        if not target then
            -- 视野内没目标:按 WRK_TEST_AOI_SCAN 的次数换视角重扫
            if self.scan_left > 0 then
                self.scan_left = self.scan_left - 1
                logf("  视野内无可用目标(%s),换视角重扫,剩余 %d 次",
                    tostring(reason), self.scan_left)
                logf("  AOI 过滤: %s", ctx:explain_aoi_line(opts))
                local proto, args = ctx:scan_aoi_pos(nil, reason)
                if proto then
                    self:enter_aoi_wait()
                    return proto, args
                end
            end
            self:log_aoi(ctx:get_aoi())
            self:finish(false, "AOI 视野内没有可用目标: " .. tostring(reason))
            return nil
        end

        local o = target.obj or {}
        logf("  选中目标 id=%s 类型=%s objType=%s 距离=%.1f 位置=(%s,%s) status=%s aid=%s owner=%s sel=%s%s",
            tostring(target.id), tostring(target.cls), tostring(o.type), target.dist or -1,
            tostring(o.x), tostring(o.y), tostring(o.status), tostring(o.aid),
            tostring(o.ownerId), tostring(o.beSelected),
            o.troop ~= nil and " [带 troop 子表]" or (o.castle ~= nil and " [带 castle 子表]" or ""))
        self.last_target = target
        -- 目标是不是「城内驻军」:贴在某座主堡上的部队打了只会驻扎,不如直接打主堡
        local aoi = ctx:get_aoi()
        if aoi and type(aoi.nearest_castle) == "function" then
            local gd, gid = aoi:nearest_castle(tonumber(o.x) or 0, tonumber(o.y) or 0)
            if gd then
                logf("    离最近主堡 %.1f 格(id=%s)%s", gd, tostring(gid),
                    (target.cls == "troop" and gd <= (tonumber(def.DEFAULT.aoi_garrison_range) or 3))
                        and " → 判定为城内驻军,已从候选里剔除" or "")
            end
        end
        logf("  AOI 过滤: %s", ctx:explain_aoi_line(opts))

        local proto, args = ctx:add_aoi_target_troop(target, opts)
        if not proto then
            if args and args.err == "TROOP_BUSY" then
                -- 自己的部队还没回城:等它回来再派,别当成选靶失败
                self:enter_troop_wait("attackAoi", args.busy)
            else
                self:finish(false, "组包失败: " .. tostring(args and args.reason))
            end
        elseif self.probe_busy then
            self.probe_busy = false
            logf("  本地仍认为部队在外,已放行一次让服务器判(回 575 就继续等)")
        end
        return proto, args
    end

    return nil
end

----------------------------------------------------------------------
-- 客户端 IDLE 时回调:返回下一个请求(或 nil 表示本轮到心跳/保活)
----------------------------------------------------------------------
-- ---------------------------------------------------------------------
-- C 层(wrk_src/script.c)会吞掉 next_request 里的 Lua 报错:
-- script_readable() 在 lua_pcall 失败后不判返回值,直接取栈顶,
-- 于是任何异常都会变成「连接静默卡住直到超时」,查不出原因。
-- 这里包一层 pcall,把异常转成明确的 FAIL 原因。
-- ---------------------------------------------------------------------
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
                self:finish(false, "登录同步超时:world.scenes 为空(可能未收到 syncLoginData 推送)")
            end
            return nil
        end
        self:log_sync()
        -- 上一次运行如果出征过,服务器里的部队可能还没回城;
        -- 这时再派兵会被服务器忽略(回 err=0 但目标不变),提前打出来
        local busy = self.ctx:busy_troops()
        if #busy > 0 then
            logf("⚠ 登录时已有部队在外(%d 支): id=%s %s",
                #busy, tostring(busy[1].id), scene.fmt_troop(busy[1].info))
            logf("  会先等它回城再派兵(否则服务器会拒绝新增派兵,或沿用旧部队)")
            local stuck = self.ctx:stuck_troops()
            for _, s in ipairs(stuck) do
                logf("  ⚠ 部队 %s 卡住了:状态是行军中但没有路径 —— 位置会钉在原地不动,后续 addTroop 会被拒(575)",
                    tostring(s.id))
            end
        end
        self.stage = "enterScene"
    end

    -- 1) 观察:一路跟踪这支部队走到哪、有没有真的开打
    --    以前是「固定等 8s 就收尾」,只能看到「刚出门还没动」,既看不到到达,
    --    也分不清「到达后不开打」和「压根没出发」—— 所以改成跟踪到到达或超时。
    if self.stage == "observe" then
        local now = os.time()
        local d = self.dispatch or {}
        local ax, ay, ast = nil, nil, nil
        if d.troop_id then ax, ay, ast = self:aoi_troop_pos(d.troop_id) end
        local tp = d.target_pos

        -- 有没有开打:只认服务端推送(syncTroopEnterBattle / syncTroopBattleResult)
        -- 和部队自身 status=120(syncUpdateSceneObj 同步的战斗状态)。
        -- 目标状态变化**不能**单独当判据:打输时敌方部队原地不动,打赢时它才回城,
        -- 两种情况都真的打了,只看目标会把「打输」误判成「没打」。
        local in_battle, battle_why = self:battle_evidence(ast)
        self:log_battle_events()

        -- 每轮记一次目标的状态/坐标:作为「战果」辅助信息,不单独用来定开战
        self:track_target()

        -- 每轮更新一次轨迹:有没有走近过目标、是不是正在后退调整站位
        local tstate, tdt, tbest = nil, nil, nil
        if ax then tstate, tdt, tbest = self:update_track(ax, ay) end

        -- 到目标附近却没开战:补一发 setTroopTarget(targetId) 把攻击目标锁死。
        -- 默认不发(WRK_TEST_LOCK=1 才开):真机上部队到点后会自己后退几格再进战斗,
        -- 这个补刀反而会打断它。

        if now >= (self.observe_log_at or 0) then
            self.observe_log_at = now + 5
            local tail = ""
            if tp and ax then
                local dx, dy = ax - tp.x, ay - tp.y
                tail = string.format(" 距目标 %.1f 格", math.sqrt(dx * dx + dy * dy))
                if tbest and tdt and tbest < tdt - 0.3 then
                    tail = tail .. string.format("(最近到过 %.1f 格)", tbest)
                end
            end
            logf("  观察(%ds): 部队 %s 在 (%s,%s) status=%s%s",
                now - (d.at or now), tostring(d.troop_id),
                tostring(ax), tostring(ay), tostring(ast), tail)
            if tstate == "backoff" and not self.backoff_logged then
                self.backoff_logged = true
                logf("    部队靠近过目标(最近 %.1f 格)后又退到 %.1f 格:开打前的站位调整,属正常",
                    tbest or -1, tdt or -1)
            end
            if in_battle then
                logf("    ⚔ 开战证据:%s", tostring(battle_why))
            end

            -- 早期判定:没收到开战推送、也**从没靠近过目标**,连续 3 次采样钉在自家门口
            -- = addTroop 的 err=0 是假的,不用等满观察窗口。
            -- 只要走近过(tstate 为 approach/backoff),说明派兵真的生效了:
            -- 之后无论是停在目标旁、后退调整还是原地接战,都不能判卡死。
            if ax and d.pos and not in_battle and (tstate == nil or tstate == "still") then
                local dt = nil
                if tp then dt = math.sqrt((ax - tp.x) ^ 2 + (ay - tp.y) ^ 2) end
                local rr = tonumber(def.DEFAULT.troop_arrive_range) or 2.5
                local cx, cy = self.ctx.castle_x, self.ctx.castle_y
                local dh = nil
                if cx and cy then dh = math.sqrt((ax - cx) ^ 2 + (ay - cy) ^ 2) end
                local near_home = dh ~= nil and dh <= (tonumber(def.DEFAULT.troop_stuck_near_range) or 3)
                if near_home and (not dt or dt > rr) then
                    local s = self.observe_still
                    if s and s.x == ax and s.y == ay then
                        s.n = s.n + 1
                    else
                        s = { x = ax, y = ay, n = 1 }
                    end
                    self.observe_still = s
                    if s.n >= 3 then
                        logf("  部队连续 %d 次采样钉在主堡旁不动、也没有开战推送:提前结束观察", s.n)
                        self.observe_deadline = now
                    end
                end
            end
            local o = self:aoi_obj(d.target_id)
            if o then
                logf("    目标仍在视野: cls=%s type=%s pos=(%s,%s) status=%s owner=%s",
                    tostring(o.cls), tostring(o.type), tostring(o.x), tostring(o.y),
                    tostring(o.status), tostring(o.ownerId))
            else
                logf("    目标已不在视野(消失或移出视野): id=%s", tostring(d.target_id))
            end
        end

        -- 真的开战了才算成功。判定只认服务端同步过来的战斗状态:
        --   syncTroopEnterBattle(进战斗) / syncTroopBattleResult(打了,输赢都有)
        --   / 部队自身 status=120 BATTLE(syncUpdateSceneObj 同步)
        -- 「走到目标旁」不等于「打了」;「目标没动」也不等于「没打」(打输就是这样)。
        if in_battle then
            local rec = self:troop_battle_rec()
            self.battle_ok = true
            self:log_troops()
            logf("  ✓ 开战确认:%s", tostring(battle_why))
            if rec and (rec.leaves or 0) > 0 then
                logf("    已收到 syncTroopLeaveBattle:本次战斗结束(时长 %ss),部队开始返回",
                    tostring(rec.last_bout or "?"))
            end
            self:finish(true, "已进入战斗(" .. tostring(battle_why) .. ")")
            return nil
        end

        -- 目标被打跑/打消失:作为「战果」证据保留,但它不是开战判据 ——
        -- 打输时敌方根本不动,只看这条会漏判。默认允许用它兜底(日志注明「推断」),
        -- 设置 WRK_TEST_REQUIRE_PUSH=1 后只认推送。
        local disturbed, why = self:target_disturbed()
        if disturbed and ax and tp then
            local dx, dy = ax - tp.x, ay - tp.y
            local dnow = math.sqrt(dx * dx + dy * dy)
            local lr = tonumber(def.DEFAULT.troop_lock_range) or 6
            if dnow <= lr then
                if self.require_push then
                    logf("  · 目标有变化(%s),但没收到任何战斗推送:按 WRK_TEST_REQUIRE_PUSH=1 继续等推送",
                        tostring(why))
                else
                    self.battle_ok = "infer"
                    self:log_troops()
                    logf("  ✓ 目标被打动:%s(我方部队就在 %.1f 格内) —— 未收到战斗推送,属于推断",
                        tostring(why), dnow)
                    self:finish(true, "目标被打动(" .. tostring(why) .. "),未收到战斗推送")
                    return nil
                end
            end
        end

        -- 到目标附近却没开战:补一发 setTroopTarget(targetId) 把目标锁死。
        -- 默认关闭:真机上部队到点后会自己后退几格再进战斗,这个补刀会打断正常节奏。
        -- 只有排查「确实到点了、等很久也不打」时才用 WRK_TEST_LOCK=1 打开做对照。
        if self.lock_enabled and ax and tp and d.target_id and not self.lock_sent
            and (now - (d.at or now)) >= (self.lock_delay or 3) then
            local dt = math.sqrt((ax - tp.x) ^ 2 + (ay - tp.y) ^ 2)
            local lr = tonumber(def.DEFAULT.troop_lock_range) or 6
            if dt <= lr then
                self.lock_sent = true
                logf("  部队已到目标 %.1f 格内但没进战斗:发 setTroopTarget 锁定 targetId=%s",
                    dt, tostring(d.target_id))
                local p2, a2 = self.ctx:set_troop_target(d.troop_id, {
                    id = d.target_id, x = tp.x, y = tp.y,
                })
                if p2 then return p2, a2 end
                logf("  锁定请求组不出来: %s", tostring(a2 and a2.reason))
            end
        end

        if now >= (self.observe_deadline or 0) then
            -- 还在行军、或仍在朝目标靠近:多半只是路远还没到,先延长一次观察
            -- (受整体超时约束),否则会把「还没走到」直接判成「没开战」。
            local astatus = tonumber(ast) or 0
            local marching = (def.TROOP_MOVING_STATUS and def.TROOP_MOVING_STATUS[astatus]) == true
            if not self.observe_extended and (marching or tstate == "approach")
                and now < (self.deadline or 0) - 20 then
                self.observe_extended = true
                self.observe_deadline = now + 30
                logf("  仍在行军(status=%s,轨迹=%s):观察延长 30s,继续等战斗推送",
                    tostring(ast), tostring(tstate))
                self.not_before = now + 1
                return nil
            end

            self:log_troops()
            local verdict = self:verify_dispatch()
            if self.finished then return nil end

            if verdict == "stuck" then
                -- err=0 但部队一步没挪:服务器沿用了旧部队(目标没改)。
                -- 直接对**这支部队**发 setTroopTarget 召回主堡 —— 不要等
                -- aoi_stuck_troops 攒够 90s 判定,那只是因为「它可能正在攻打」才保守。
                -- 我们已经用「位置与派兵瞬间完全一致」证明了它没在攻打。
                local dd = self.dispatch
                self.recovered_troops = self.recovered_troops or {}
                local tid = dd and tostring(dd.troop_id)
                if tid and not self.recovered_troops[tid] then
                    self.recovered_troops[tid] = true
                    self.attack_done = math.max(0, (self.attack_done or 1) - 1)
                    logf("  部队 %s 没动过:召回它(setTroopTarget 回主堡 %s,%s),等回城后重派",
                        tostring(dd.troop_id), tostring(self.ctx.castle_x), tostring(self.ctx.castle_y))
                    self:enter_troop_wait("attackAoi", nil)
                    local proto, args = self.ctx:recover_troop(dd.troop_id)
                    if proto then return proto, args end
                    logf("  召回协议组不出来(%s),改为等它自己回城", tostring(args and args.reason))
                    return nil
                end
                self:finish(false, string.format(
                    "编队 %s 的部队 %s 已卡死:服务器对新的 addTroop 一律回 err=0 却沿用它、不执行新目标,"
                    .. "连 setTroopTarget 召回也没让它回城。\n"
                    .. "       这不是派兵逻辑的问题 —— 请用真实客户端登录该账号处理"
                    .. "(手动召回这支部队 / 等服务器清理),或换一个编队干净的账号再跑。",
                    tostring(self.formation_id or 1), tostring(dd and dd.troop_id)))
                return nil
            end

            local rec_end = self:troop_battle_rec()
            local st = (self.dispatch or {}).track_state or "unknown"
            local tgt = self.dispatch and self.dispatch.last_tgt_change
            local detail = string.format(
                "战斗事件 进%s/出%s/结果%s,目标变化=%s", 
                tostring(rec_end and rec_end.enters or 0),
                tostring(rec_end and rec_end.leaves or 0),
                tostring(rec_end and rec_end.result_count or 0),
                tgt and string.format("status %s→%s", tostring(tgt.from.status), tostring(tgt.to.status)) or "无")

            -- 只有「部队看得见、目标也还在它旁边」时才敢断言「到了却没打」。
            -- 部队或目标已出视野时,位置和推送都拿不到 —— 只能标注未确认,
            -- 不能凭「没收到推送」就判死(那正是之前误把出视野当成没开战的原因)。
            local o_end = self:aoi_obj((self.dispatch or {}).target_id)
            local dnow = nil
            if ax and tp then dnow = math.sqrt((ax - tp.x) ^ 2 + (ay - tp.y) ^ 2) end
            local lr = tonumber(def.DEFAULT.troop_lock_range) or 6
            local visible = o_end ~= nil and dnow ~= nil and dnow <= lr

            if visible then
                self:finish(false, string.format(
                    "部队已到目标 %.1f 格内且目标仍在视野,但观察 %ds 内没有任何战斗推送"
                    .. "(syncTroopEnterBattle/syncTroopBattleResult)、也没有 status=120 —— 判定没有开战。\n"
                    .. "       派兵轨迹=%s,%s。\n"
                    .. "       若客户端确认确实打起来了,说明推送没收全 —— 检查 PushHandler 是否路由了"
                    .. " syncTroopEnterBattle/syncTroopBattleResult,以及 sproto 是否能解出 id。",
                    dnow, self.observe_secs, tostring(st), detail))
            else
                self:finish(true, string.format(
                    "派兵已生效(部队轨迹=%s),但部队/目标已出视野,战斗无法确认;%s",
                    tostring(st), detail))
            end
            return nil
        end

        self.not_before = now + 1
        return nil
    end

    -- 2) 依次尝试当前及后续阶段(某些阶段可能因状态已就绪而直接跳过)
    for _ = 1, 4 do
        if self.finished or self.stage == "done" then return nil end
        local proto, args = self:build_request()
        if proto then
            self.pending = { stage = self.stage, proto = proto, at = os.time() }
            logf("[req ] %-12s %s", proto, dump_args(args))
            return proto, args
        end
    end
    return nil
end

----------------------------------------------------------------------
-- 回包摘要
----------------------------------------------------------------------
function Driver:brief_result(proto_name, result)
    if type(result) ~= "table" then return "" end

    if proto_name == "findSceneObj" then
        local objs = result.objs
        local n = count_table(objs)
        if n == 0 then return "未命中对象" end
        local o = first_value(objs) or {}
        return string.format("命中 %d 个, 首个 id=%s type=%s cfg=%s pos=(%s,%s) status=%s",
            n, tostring(o.id), tostring(o.type), tostring(o.configId),
            tostring(o.x), tostring(o.y), tostring(o.status))
    elseif proto_name == "addTroop" then
        return string.format("troopId=%s", tostring(result.troopId or result.id))
    elseif proto_name == "enterScene" then
        return "已进入场景"
    elseif proto_name == "setAoiPos" then
        return "AOI 就绪"
    end
    return ""
end

-- 重试退避:同一阶段连续失败超过上限则判失败
function Driver:retry_later(stage, delay)
    self.retry[stage] = (self.retry[stage] or 0) + 1
    if self.retry[stage] > self.max_retry then
        self:finish(false, string.format("%s 连续失败 %d 次,放弃", stage, self.retry[stage]))
        return
    end
    self.not_before = os.time() + (delay or 2)
    logf("  %s 未完成,第 %d/%d 次重试,%ds 后继续",
        tostring(STAGE_TEXT[stage] or stage), self.retry[stage], self.max_retry, delay or 2)
end

-- 进入「等部队回城」阶段(不算失败:部队在外是正常业务态)
-- busy        : ctx:busy_troops() 的结果(可能为空 —— 那种情况是服务器回了 575)
-- secs        : 盲等秒数;不给就按「看得到部队=轮询」「看不到=575 盲等」取默认
-- from_server : true = 服务器回 575 拒派;false = 本地闸门就挡住了
--
-- 只有「服务器拒派」和「本地完全看不到部队」才消耗重试次数:
-- 本地能看见的在外部队属于正常业务态(行军可能几分钟),空耗重试会让用例
-- 几秒钟就误判失败 —— 之前的实现就是 2s 一轮,4 轮后报「服务器每次都拒派」,
-- 其实一次 addTroop 都没发。
function Driver:enter_troop_wait(back_stage, busy, secs, from_server)
    local limit = int_env("WRK_TEST_TROOP_WAIT", 90)
    local has = (type(busy) == "table" and #busy > 0)

    if from_server or not has then
        self.retry.troopWait = (self.retry.troopWait or 0) + 1
        if self.retry.troopWait > self.max_retry + 1 then
            self:finish(false, string.format(
                "部队一直没回城(等了 %d 轮):服务器每次都拒派(addTroop err=575)", self.retry.troopWait - 1))
            return
        end
    end

    self.stage = "troopWait"
    self.troop_back_stage = back_stage or "attackAoi"
    self.troop_wait_log_at = 0
    self.troop_wait_saw_busy = has
    self.troop_wait_start = self.troop_wait_start or os.time()
    self.stuck_logged = false
    if (self.troop_wait_deadline or 0) == 0 then
        self.troop_wait_deadline = os.time() + limit
    end
    self.troop_wait_until = os.time() + (secs
        or (has and int_env("WRK_TEST_TROOP_POLL", 5) or def.DEFAULT.troop_busy_wait or 20))

    local t = has and busy[1] or nil
    logf("  部队尚未回城,先等一会儿再派兵(最多 %ds): %s",
        limit, t and ("id=" .. tostring(t.id) .. " " .. scene.fmt_troop(t.info))
                or "本地看不到部队对象,按 575 判定")
end

----------------------------------------------------------------------
-- 多轮出征:一轮打完 → 等这支部队回城 → 再打下一轮
----------------------------------------------------------------------
-- 为什么必须等回城:同一编队一次只能有一支部队在外面,部队没回来时服务器
-- 对新的 addTroop 会回 err=0 却复用旧部队(表现出来就是「部队从主堡出发后
-- 停在主堡不动」),所以下一轮必须等它到家再派。
function Driver:enter_home_wait(next_stage)
    local d = self.dispatch or {}
    local now = os.time()
    self.round = (self.round or 0) + 1
    self.home_wait = {
        troop_id   = d.troop_id,
        target_id  = d.target_id,
        at         = now,
        deadline   = now + (self.home_wait_secs or 180),
        next_stage = next_stage or "attackAoi",
    }
    self.stage = "waitHome"
    self.not_before = now + 1
    self.round_started_at = now
    logf("  ── 第 %d/%d 轮出征完成(部队 %s,目标 %s):等它回城后再打下一轮(最多 %ds)",
        self.round, self.max_attack, tostring(d.troop_id), tostring(d.target_id),
        self.home_wait_secs)
end

-- 这一轮打完之后,部队是否已经回到主堡。返回 home(bool), why(string)
--
-- 判据只认「派兵闸门」(ctx:block_if_troop_busy)—— 也就是下一次 addTroop 之前
-- 会用的同一个函数。它放行 = 现在派兵不会被本地挡住。
--
-- 为什么不再自己判一遍(sync_data 状态 / 视野坐标):那样会出现「等回城说回来了,
-- 选完靶又被闸门拦住」的两套口径打架 —— 白等一轮 troop_busy_wait,日志也互相矛盾。
-- 闸门本身已经综合了 ComTroop 状态、视野对象、syncRemoveSelfTroop 和记录陈旧阀值。
function Driver:check_round_home(hw)
    local ctx = self.ctx
    local now = os.time()

    -- ① 部队全灭 / 被服务器移除:编队已经释放,这一轮就算结束。
    --    弱号(带兵上限很低)打高等级主堡必被全灭,服务器之后只推 syncTroopDeaded,
    --    永远不会「回城」。以前这里只等回城,于是第一个账号能连打 4 轮、
    --    其它账号第 1 轮就卡到超时。
    if type(ctx.is_troop_gone) == "function" and ctx:is_troop_gone(hw.troop_id) then
        return true, string.format(
            "部队 %s 已全灭/被清(编队已释放),用时 %ds",
            tostring(hw.troop_id), now - (hw.at or now))
    end

    local fid = (self.formation_id and self.formation_id > 0) and self.formation_id or nil
    local gate = ctx:block_if_troop_busy({
        formation_id = fid,
        check_busy   = not self.no_busy_check,
    })
    if gate then
        return false, string.format("派兵闸门仍判为在外(部队 %s)",
            tostring(gate.troop_id))
    end

    -- 派兵后至少等 home_grace 秒:刚派出去那一刻闸门可能还没有这支部队的记录
    if (now - (hw.at or now)) < (self.home_grace or 8) then
        return false, string.format("刚派兵 %ds,等满 %ds 再确认(防刚派出就判回城)",
            now - (hw.at or now), self.home_grace)
    end

    return true, string.format("部队已回城(派兵闸门放行),用时 %ds", now - (hw.at or now))
end


----------------------------------------------------------------------
-- 回包处理:推进阶段 + 回灌 scene_task 状态机
----------------------------------------------------------------------
function Driver:record_response(proto_name, result, err_code)
    if self.finished then return end

    local pending = self.pending
    if not pending then
        -- 心跳/保活的回包不属于本驱动器,直接忽略
        logf("[skip] %s (非流程请求的响应,忽略)", tostring(proto_name))
        return
    end
    self.pending = nil

    err_code = tonumber(err_code) or 0
    local stage = pending.stage
    local cost = os.time() - (pending.at or os.time())

    logf("[resp] %-12s err=%-4d cost=%ds %s", tostring(proto_name), err_code, cost,
        self:brief_result(proto_name, result))

    -- 回灌:enterScene/setAoiPos/findSceneObj/addTroop 的本地状态由 scene_task 推进
    local ok_ctx, ctx_err = pcall(self.ctx.on_response, self.ctx, proto_name, result, err_code)
    if not ok_ctx then
        self:finish(false, "scene on_response 异常: " .. tostring(ctx_err))
        return
    end

    local ERR = def.ERR

    if stage == "enterScene" then
        -- Python 对 enterScene 忽略 NOT_FOUND(场景已存在/无该场景),这里保持一致
        if err_code == ERR.SUCCESS or err_code == ERR.NOT_FOUND then
            self.retry.enterScene = 0
            self.stage = "setAoiPos"
        else
            self:retry_later("enterScene", 2)
        end

    elseif stage == "setAoiPos" then
        if err_code == ERR.SUCCESS or err_code == ERR.NOT_FOUND then
            self.retry.setAoiPos = 0
            if self.mode == "aoi" then
                -- 新链路:setAoiPos 之后等 syncAoiUpdateData 把视野对象推下来
                self:enter_aoi_wait()
            else
                self.stage = "findSceneObj"
            end
        elseif err_code == ERR.NOT_ENTER_SCENE then
            -- on_response 已重置 enter_scene/set_aoi,重新进场景
            self.stage = "enterScene"
            self:retry_later("setAoiPos", 1)
        else
            self:retry_later("setAoiPos", 2)
        end

    elseif stage == "findSceneObj" then
        if err_code == ERR.SUCCESS and self.ctx.found then
            self.retry.findSceneObj = 0
            self.stage = "addTroop"
        else
            if err_code == ERR.NOT_ENTER_SCENE then
                self.stage = "enterScene"
            end
            -- 19/511/532:目标不在/搜不到,稍等后重新搜索
            self:retry_later("findSceneObj", 2)
        end

    elseif stage == "addTroop" then
        if err_code == ERR.SUCCESS then
            self.retry.addTroop = 0
            self.attack_done = self.attack_done + 1
            self.dispatch = {
                troop_id  = as_int64(result and (result.troopId or result.id)),
                target_id = as_int64(self.pending_target and self.pending_target.id),
                target_cls = self.pending_target and self.pending_target.kind,
                target_pos = self.pending_target and self.pending_target.x
                    and { x = self.pending_target.x, y = self.pending_target.y } or nil,
                at        = os.time(),
            }
            -- 记下派兵瞬间这支部队的坐标,收尾时用来判断「到底有没有真的走出去」
            local ax0, ay0 = self:aoi_troop_pos(self.dispatch.troop_id)
            if ax0 then self.dispatch.pos = { x = ax0, y = ay0 } end
            logf("  出征成功 (%d/%d)", self.attack_done, self.max_attack)
            if self.attack_done >= self.max_attack then
                -- 留 3s 观察窗口:确认服务端把部队推送下来(syncPlayerInfo.troop)
                self.stage = "observe"
                self.observe_deadline = os.time() + self.observe_secs
                self.observe_log_at = 0
                self.observe_still = nil
                self.lock_sent = nil
                self.backoff_logged = nil
                self.not_before = os.time() + 1
                logf("  跟踪部队是否真的到达目标(最长 %ds)...", self.observe_secs)
            else
                -- 还有下一轮:先等这支部队回城,别抢着再派(会 575 / 复用旧部队)
                self:enter_home_wait("findSceneObj")
            end
        elseif err_code == ERR.TROOP_MAX_QUEUE then
            -- 行军队列已满:等待在途部队,稍后重新搜索出征
            self.retry.addTroop = (self.retry.addTroop or 0) + 1
            if self.retry.addTroop > self.max_retry then
                self:finish(false, "行军队列持续已满(502),放弃")
            else
                logf("  行军队列已满(502),5s 后重试 (%d/%d)",
                    self.retry.addTroop, self.max_retry)
                self.stage = "findSceneObj"
                self.not_before = os.time() + 5
            end
        elseif err_code == ERR.NOT_ENTER_SCENE then
            self.stage = "enterScene"
            self:retry_later("addTroop", 1)
        elseif err_code == def.ERR.TROOP_BUSY_575 then
            -- 上一次出征的部队还没回城:服务器拒绝这次派兵,等回城再试(不判失败)
            self:enter_troop_wait("addTroop", nil)
        else
            self:retry_later("addTroop", 2)
        end

    elseif stage == "attackAoi" then
        if err_code == ERR.SUCCESS then
            self.retry.attackAoi = 0
            self.attack_done = self.attack_done + 1
            self.dispatch = {
                troop_id  = as_int64(result and (result.troopId or result.id)),
                target_id = as_int64(self.last_target and self.last_target.id),
                target_cls = self.last_target and self.last_target.cls,
                target_pos = self.last_target and self.last_target.obj
                    and { x = tonumber(self.last_target.obj.x), y = tonumber(self.last_target.obj.y) } or nil,
                at        = os.time(),
            }
            local ax0, ay0 = self:aoi_troop_pos(self.dispatch.troop_id)
            if ax0 then self.dispatch.pos = { x = ax0, y = ay0 } end
            logf("  出征成功 (%d/%d)", self.attack_done, self.max_attack)
            if self.attack_done >= self.max_attack then
                self.stage = "observe"
                self.observe_deadline = os.time() + self.observe_secs
                self.observe_log_at = 0
                self.observe_still = nil
                self.lock_sent = nil
                self.backoff_logged = nil
                self.not_before = os.time() + 1
                logf("  跟踪部队是否真的到达目标(最长 %ds)...", self.observe_secs)
            else
                -- 还有下一轮:等这支部队回城再回视野重新选靶
                -- (同编队一次只能有一支部队在外,没回来就派只会 575 或复用旧部队)
                self:enter_home_wait("attackAoi")
            end
        elseif err_code == ERR.TROOP_MAX_QUEUE then
            self.retry.attackAoi = (self.retry.attackAoi or 0) + 1
            if self.retry.attackAoi > self.max_retry then
                self:finish(false, "行军队列持续已满(502),放弃")
            else
                logf("  行军队列已满(502),5s 后重试 (%d/%d)",
                    self.retry.attackAoi, self.max_retry)
                self.stage = "attackAoi"
                self.not_before = os.time() + 5
            end
        elseif err_code == ERR.NOT_ENTER_SCENE then
            self.stage = "enterScene"
            self:retry_later("attackAoi", 1)
        elseif err_code == def.ERR.TROOP_BUSY_575 then
            -- 575:上一次出征的部队还没回城,服务器拒绝这次派兵。
            -- 这不是「目标选错」,换目标也没用,必须等部队回来。
            local t = self.last_target
            logf("  派兵被拒(575):部队仍在外面(目标 id=%s 未受影响),等回城再派",
                tostring(t and t.id))
            self:enter_troop_wait("attackAoi", nil)
        else
            -- 目标已消失/被占/状态不符:回视野重新选靶,不直接判失败
            local t = self.last_target
            if t and t.obj then
                logf("  失败目标详情: id=%s cls=%s status=%s type=%s aid=%s owner=%s pos=(%s,%s)",
                    tostring(t.id), tostring(t.cls), tostring(t.obj.status),
                    tostring(t.obj.type), tostring(t.obj.aid), tostring(t.obj.ownerId),
                    tostring(t.obj.x), tostring(t.obj.y))
            end
            self.retry.attackAoi = (self.retry.attackAoi or 0) + 1
            if self.retry.attackAoi > self.max_retry then
                self:finish(false, string.format("视野内出击连续失败 %d 次,最后 err=%d",
                    self.retry.attackAoi - 1, err_code))
            else
                logf("  出击失败 err=%d,重新选靶 (%d/%d)",
                    err_code, self.retry.attackAoi, self.max_retry)
                self.stage = "attackAoi"
                self.not_before = os.time() + 1
            end
        end

    elseif stage == "troopWait" then
        -- 自救(setTroopTarget)的回包:只记录结论,等待逻辑仍在 troopWait 分支里继续
        if err_code == ERR.SUCCESS then
            logf("  自救请求已被接受,继续观察部队是否开始移动")
        else
            logf("  自救请求被拒(err=%d),只能继续等", err_code)
        end

    elseif stage == "observe" then
        -- 观察阶段补发的 setTroopTarget(锁定攻击目标)回包
        if err_code == ERR.SUCCESS then
            logf("  锁定目标已被接受:接下来看部队是否进入战斗(status=%s)",
                tostring(def.SceneObjStatusType and def.SceneObjStatusType.BATTLE))
        else
            logf("  锁定目标被拒 err=%d", err_code)
        end
    end
end

----------------------------------------------------------------------
-- 收尾:打印结果摘要并上报完成(让 wrk 提前结束,不必等满 duration)
----------------------------------------------------------------------
function Driver:log_troops()
    local troops = (self.sync_data and self.sync_data.troops) or {}
    local parts = {}
    for id, info in pairs(troops) do
        if type(info) == "table" then
            parts[#parts + 1] = string.format("%s(%s)", tostring(id), scene.fmt_troop(info))
        else
            parts[#parts + 1] = tostring(id)
        end
    end
    table.sort(parts)
    logf("部队表(%d): %s", #parts, #parts > 0 and table.concat(parts, " ") or "(空)")

    -- 走位/停止推送:判断「到底有没有真的出兵」的关键证据
    local sd = self.sync_data or {}
    if sd.last_troop_move then
        logf("  最近走位: id=%s moving=%s path=%s",
            tostring(sd.last_troop_move.id), tostring(sd.last_troop_move.moving),
            tostring(sd.last_troop_move.n_path))
    end
    if sd.last_troop_stop then
        logf("  最近停止: id=%s moving=%s pos=(%s,%s)",
            tostring(sd.last_troop_stop.id), tostring(sd.last_troop_stop.moving),
            fmt_num(sd.last_troop_stop.x), fmt_num(sd.last_troop_stop.y))
    end
end

-- 校验「这次出征」真的派到了选中的目标。
-- 只看服务器推下来的 ComTroop.targetId:部队还在执行上一个任务时,
-- 服务器会回 err=0 但 targetId 仍是旧目标 —— 这正是「部队停在主堡不动」的根因。
-- 视野里指定部队当前坐标(找不到返回 nil)
function Driver:aoi_troop_pos(troop_id)
    local ctx = self.ctx
    local aoi = ctx and ctx:get_aoi()
    if not aoi or type(aoi.self_troops) ~= "function" then return nil end
    for _, t in ipairs(aoi:self_troops(ctx.scenes or 0, 10)) do
        if as_int64(t.id) == troop_id then return t.x, t.y, t.status end
    end
    return nil
end

-- 视野里按 id 找对象(排障用:看目标还在不在、状态有没有变)
function Driver:aoi_obj(obj_id)
    if obj_id == nil then return nil end
    local ctx = self.ctx
    local aoi = ctx and ctx:get_aoi()
    if not aoi or type(aoi.resolve_scene) ~= "function" then return nil end
    local _, b = aoi:resolve_scene(ctx.scenes or 0)
    if type(b) ~= "table" or type(b.objs) ~= "table" then return nil end

    local raw = b.objs[obj_id]
    if not raw then
        for k, v in pairs(b.objs) do
            if as_int64(k) == obj_id then raw = v break end
        end
    end
    if type(raw) ~= "table" then return nil end
    return {
        cls = aoi:classify(raw), type = raw.type,
        x = raw.x, y = raw.y, status = raw.status,
        ownerId = raw.ownerId, aid = raw.aid, raw = raw,
    }
end

-- 跟踪本次派兵部队相对目标的轨迹,返回状态:
--   "approach" 明显朝目标走近过
--   "backoff"  走近之后又退开了(正常交战准备,见下)
--   "still"    一步没挪
--
-- 真机 + 客户端对照确认的行为:目标离自己主堡很近时,部队会「到达目标 → 向后退
-- 若干格 → 进战斗」。所以「后退」不是卡死、也不是折返,而是开打前的站位调整。
-- 判定「派兵到底有没有生效」要看它有没有**走近过**,而不是看它此刻是否静止。
function Driver:update_track(ax, ay)
    local d = self.dispatch
    if type(d) ~= "table" or type(d.target_pos) ~= "table" or ax == nil then return nil end

    local tp = d.target_pos
    local dt = math.sqrt((ax - tp.x) ^ 2 + (ay - tp.y) ^ 2)

    -- 派兵瞬间的坐标经常拿不到(部队那一刻还没进视野),退一步用「第一次看到它」的位置作起点
    if d.start_dt == nil then
        if type(d.pos) == "table" then
            d.start_dt = math.sqrt((d.pos.x - tp.x) ^ 2 + (d.pos.y - tp.y) ^ 2)
        elseif type(d.first_seen) == "table" then
            d.start_dt = math.sqrt((d.first_seen.x - tp.x) ^ 2 + (d.first_seen.y - tp.y) ^ 2)
        end
    end
    if type(d.first_seen) ~= "table" then d.first_seen = { x = ax, y = ay } end

    if d.best_dt == nil or dt < d.best_dt then d.best_dt = dt end
    if d.max_dt == nil or dt > d.max_dt then d.max_dt = dt end

    local arrive = tonumber(def.DEFAULT.troop_arrive_range) or 2.5
    local progressed = false
    if d.start_dt then
        -- ① 比派兵瞬间明显更近 ② 从到达半径外走进了半径内
        progressed = (d.best_dt <= d.start_dt - 0.6)
            or (d.start_dt > arrive and d.best_dt <= arrive)
    end

    -- ③ 一开始就贴得很近,随后退开 ≥0.6 格 = 「到达后后退调整站位」
    --    这一条是用户确认的正常交战动作,不能当成卡死/折返。
    local near_band = arrive + 1.5    -- 4 格内算「贴着目标」
    local backing = d.best_dt ~= nil and d.best_dt <= near_band and dt >= d.best_dt + 0.6

    local state = "still"
    if progressed or backing then
        -- 后退:离目标的距离比最近点又拉开了 0.8 格以上
        state = (d.best_dt and dt >= d.best_dt + 0.8) and "backoff" or "approach"
    end

    d.track_state = state
    return state, dt, d.best_dt, d.start_dt
end

-- 取本次派兵那支部队的战斗事件账本(离线/老版 sync_data 没有该方法时为 nil)
function Driver:troop_battle_rec()
    local d = self.dispatch
    local sd = self.sync_data or {}
    if type(d) ~= "table" or d.troop_id == nil then return nil end
    if type(sd.get_troop_battle) == "function" then
        local ok, rec = pcall(sd.get_troop_battle, sd, d.troop_id)
        if ok then return rec end
    end
    if type(sd.troop_battle) == "table" then
        return sd.troop_battle[tostring(d.troop_id)]
    end
    return nil
end

-- 本次派兵是不是真的进过战斗 —— 开战判定只认这里。
-- 依据全部来自服务端同步:
--   ① syncTroopEnterBattle   进战斗推送(enters>0)
--   ② syncTroopBattleResult  战斗结果推送(打输也推,isWin=0)
--   ③ 部队自身 status=120    BATTLE,syncUpdateSceneObj 同步过来的战斗状态
-- 明确**不用**目标状态变化反推:打输时敌方部队一步不动、打赢时它才回城,
-- 两种都真的打了,只看目标会把「打输」误判成「没打」。
function Driver:battle_evidence(ast)
    local d = self.dispatch
    if type(d) ~= "table" or d.troop_id == nil then return false end

    local rec = self:troop_battle_rec()
    -- 只认「本次派兵之后」发生的事件:服务器可能复用上一轮的部队 id,
    -- 那支部队上一场的进战斗/结果记录不能被当成本次开战证据。
    local since = d.at or 0
    if rec then
        local lt = rec.last_enter or 0
        if (rec.enters or 0) > 0 and lt >= since then
            return true, string.format("syncTroopEnterBattle × %d", rec.enters)
        end
        local lr = rec.last_result
        if (rec.result_count or 0) > 0 and lr and (lr.at or 0) >= since then
            local win = ({ [0] = "失败", [1] = "胜利", [2] = "平局" })[tonumber(lr.isWin) or -1] or "?"
            return true, string.format("syncTroopBattleResult × %d(最近 %s)",
                rec.result_count, win)
        end
        -- 部队全灭:只可能是打输了被清光,反过来证明这一仗真的打了
        if (rec.deads or 0) > 0 and (rec.last_dead or 0) >= since then
            return true, string.format("syncTroopDeaded × %d(部队全灭)", rec.deads)
        end
    else
        -- 兜底:老结构只有一条全局事件,靠 id 匹配
        local eb = (self.sync_data or {}).last_enter_battle
        if eb and as_int64(eb.id) == d.troop_id then
            return true, "syncTroopEnterBattle(全局事件)"
        end
    end

    local battle = (def.SceneObjStatusType and def.SceneObjStatusType.BATTLE) or 120
    if tonumber(ast) == battle then
        if not d.battle_status_at then
            d.battle_status_at = os.time()
            logf("  部队 status=%s:BATTLE(syncUpdateSceneObj 已同步进战斗)", tostring(ast))
        end
        return true, string.format("部队 status=120 BATTLE(%ds 前)",
            os.time() - d.battle_status_at)
    end
    return false
end

-- 推送一到就记一笔:每秒轮询时发现计数变化即打印,真机排障能直接看出
-- 「服务端到底推没推」。首轮只建基线,避免把上一次出征的历史事件当成本次。
function Driver:log_battle_events()
    local rec = self:troop_battle_rec()
    if not rec then return end
    local seen = self._battle_seen
    if not seen then
        self._battle_seen = {
            enters = rec.enters or 0,
            leaves = rec.leaves or 0,
            results = rec.result_count or 0,
        }
        -- 派兵后到进观察阶段之间就收到的推送,这里补一条汇总(否则日志里看不见)
        if (rec.enters or 0) > 0 or (rec.result_count or 0) > 0 then
            logf("  ⚔ 已记录战斗事件:进战斗 %s 次 / 脱离 %s 次 / 结果 %s 条",
                tostring(rec.enters or 0), tostring(rec.leaves or 0),
                tostring(rec.result_count or 0))
        end
        return
    end
    if (rec.enters or 0) > seen.enters then
        logf("  ⚔ 收到 syncTroopEnterBattle:部队 %s 进入战斗(累计 %d 次)",
            tostring(rec.id), rec.enters)
    end
    if (rec.result_count or 0) > seen.results then
        local lr = rec.last_result or {}
        logf("  ⚔ 收到 syncTroopBattleResult:isWin=%s(累计 %d 条战斗结果)",
            tostring(lr.isWin), rec.result_count)
    end
    if (rec.leaves or 0) > seen.leaves then
        logf("  ⚔ 收到 syncTroopLeaveBattle:部队 %s 脱离战斗(本次战斗 %ss)",
            tostring(rec.id), tostring(rec.last_bout or "?"))
    end
    seen.enters = rec.enters or 0
    seen.leaves = rec.leaves or 0
    seen.results = rec.result_count or 0
end

-- 盯目标本身的变化:它状态跳变 / 换位 / 消失,都是「我们确实打到了」的直接证据。
-- 真机证据:目标 troop 在我方部队贴到 1.6 格后 25 秒,status 130 → 140(回城),
-- 随后坐标跑到 (6.5,6.5),但全程没收到 syncTroopEnterBattle —— 只看推送会把
-- 「把对方打跑了」误判成「压根没打」。
function Driver:track_target()
    local d = self.dispatch
    if type(d) ~= "table" or d.target_id == nil then return end
    local o = self:aoi_obj(d.target_id)
    local prev = d.tgt

    if not o then
        if prev and not d.tgt_gone then
            d.tgt_gone = { at = os.time(), from = prev }
        end
        return
    end

    local cur = {
        status = tonumber(o.status) or 0,
        x = tonumber(o.x) or 0, y = tonumber(o.y) or 0,
        at = os.time(),
    }
    if prev then
        local moved = math.abs(cur.x - prev.x) > 1.0 or math.abs(cur.y - prev.y) > 1.0
        if moved or cur.status ~= prev.status then
            d.tgt_changes = (d.tgt_changes or 0) + 1
            d.last_tgt_change = { from = prev, to = cur, at = cur.at }
        end
    end
    d.tgt = cur
end

-- 目标相关的「回城/结束」状态
local TGT_ESCAPE_STATUS = { [140] = "回城", [200] = "结束", [300] = "消失" }

-- 目标是否被打动了。返回 true + 可读原因。
function Driver:target_disturbed()
    local d = self.dispatch
    if type(d) ~= "table" then return false end
    if d.tgt_gone then
        return true, string.format("目标从视野消失(之前 status=%s)",
            tostring(d.tgt_gone.from.status))
    end
    local ch = d.last_tgt_change
    if not ch then return false end
    local esc = TGT_ESCAPE_STATUS[tonumber(ch.to.status) or 0]
    if esc then
        return true, string.format("目标 status %s→%s(%s)",
            tostring(ch.from.status), tostring(ch.to.status), esc)
    end
    if math.abs(ch.to.x - ch.from.x) > 1.0 or math.abs(ch.to.y - ch.from.y) > 1.0 then
        return true, string.format("目标从 (%s,%s) 被赶到 (%s,%s)",
            tostring(ch.from.x), tostring(ch.from.y), tostring(ch.to.x), tostring(ch.to.y))
    end
    return false
end

function Driver:verify_dispatch()
    local d = self.dispatch
    if type(d) ~= "table" or d.troop_id == nil then return end
    local sd = self.sync_data or {}

    local troops = sd.troops or {}
    local info = troops[d.troop_id]
    if not info then
        -- troopId 可能以字符串/浮点键存放,按数值比较兜底
        for k, v in pairs(troops) do
            if type(v) == "table" and as_int64(k) == d.troop_id then info = v end
        end
    end

    -- 1) 部队同步包里带 targetId 时,以它为准(最直接)
    local tid = type(info) == "table" and as_int64(info.targetId) or nil
    if tid ~= nil and tid ~= 0 and d.target_id ~= nil then
        if tid ~= d.target_id then
            self:finish(false, string.format(
                "派遣未生效:部队 %s 的 targetId=%s,期望=%s(仍在执行上一个任务)",
                tostring(d.troop_id), tostring(tid), tostring(d.target_id)))
        else
            logf("  校验通过:部队 %s 的目标 = %s(与选中目标一致)", tostring(d.troop_id), tostring(tid))
        end
        return
    end

    -- 2) 没带 targetId:看走位/停止推送(服务器只通过这两条说明部队有没有真的走)
    local mv = sd.last_troop_move
    if mv and as_int64(mv.id) == d.troop_id and mv.moving then
        logf("  校验通过:部队 %s 收到走位推送(moving=true, 路径 %s 段),确实出兵了",
            tostring(d.troop_id), tostring(mv.n_path))
        return
    end

    local sp = sd.last_troop_stop
    if sp and as_int64(sp.id) == d.troop_id and sp.moving == false then
        -- 停在目标旁 = 正常抵达(行军结束),不是「派兵失败」
        local tp = d.target_pos
        if tp and tonumber(sp.x) and tonumber(sp.y) then
            local px, py = tonumber(sp.x), tonumber(sp.y)
            local dt = math.sqrt((px - tp.x) ^ 2 + (py - tp.y) ^ 2)
            if dt <= (tonumber(def.DEFAULT.troop_arrive_range) or 2.5) then
                logf("  部队 %s 停在 (%s,%s),距目标 %.1f 格:视为已抵达目标",
                    tostring(d.troop_id), tostring(sp.x), tostring(sp.y), dt)
                return "arrived"
            end
            -- 停的位置不在目标旁,但相对起点明显更靠近目标:
            -- 说明确实走过去了(可能是后退调站位),不是「出门就没动」。
            -- 只有「原地没挪」才判失败。
            local state, now_dt, best_dt, start_dt = self:update_track(px, py)
            if state == "approach" or state == "backoff" then
                logf("  部队 %s 行军结束停在 (%s,%s),但距目标已由 %.1f 格缩短到 %.1f 格:确实出动了",
                    tostring(d.troop_id), tostring(px), tostring(py),
                    start_dt or -1, best_dt or now_dt)
                return "moved"
            end
        end
        self:finish(false, string.format(
            "派遣未生效:部队 %s 出门后立即停下 pos=(%s,%s) moving=false —— 服务器接受了 addTroop 但部队没走(目标多半已失效/正在返回)",
            tostring(d.troop_id), tostring(sp.x), tostring(sp.y)))
        return
    end

    -- 3) 既没 targetId 也没走位推送:靠视野里这支部队相对目标的轨迹判断。
    --    判据是「有没有走近过」,不是「此刻在不在动」——
    --    目标离主堡近时部队会「到达 → 向后退几格 → 进战斗」,后退是正常交战准备。
    local ax, ay, ast = self:aoi_troop_pos(d.troop_id)
    if ax then
        -- 目标被打跑/打消失 = 攻击生效,优先于任何位置判定
        local disturbed, why = self:target_disturbed()
        if disturbed then
            logf("  校验通过:%s —— 目标确实被打动了", tostring(why))
            return "moved"
        end

        local state, dt, best_dt, start_dt = self:update_track(ax, ay)
        local near_range = tonumber(def.DEFAULT.troop_stuck_near_range) or 3
        local arrive = tonumber(def.DEFAULT.troop_arrive_range) or 2.5

        local cx, cy = self.ctx:refresh_castle_pos()
        local dh = nil
        if cx and cy then dh = math.sqrt((ax - cx) ^ 2 + (ay - cy) ^ 2) end
        local near_home = dh ~= nil and dh <= near_range

        if state == "approach" or state == "backoff" then
            logf("  校验通过:部队 %s 最近到过距目标 %.1f 格(现在 %.1f 格,起点 %s 格)%s",
                tostring(d.troop_id), best_dt or dt, dt,
                start_dt and string.format("%.1f", start_dt) or "?",
                state == "backoff" and ",正在后退调整站位(正常交战准备)" or "")
            return "moved"
        end

        -- 一步没挪。但「起点就已经在到达半径内」(目标贴着自家主堡)时,
        -- 位置本身证明不了任何事:这种目标打起来就是「原地 → 后退 → 接战」,
        -- 只能靠战斗推送判定,这里不能判卡死(否则会把刚开打的部队召回)。
        if start_dt and start_dt <= arrive then
            logf("  部队 %s 距目标 %.1f 格(派兵时也在此范围内):位置判不出是否出兵,等战斗推送",
                tostring(d.troop_id), dt)
            return nil
        end

        -- 已经贴在目标旁(≤ 到达半径)却看不出位移:贴身攻打本来就不需要再走,
        -- 服务器也可能不推进战斗状态/推送 —— 位置证据不足,不能据此召回部队。
        if dt and dt <= arrive then
            logf("  部队 %s 已贴在目标旁 %.1f 格(起点 %s 格):贴身接战不需位移,不判卡死",
                tostring(d.troop_id), dt, start_dt and string.format("%.1f", start_dt) or "?")
            return nil
        end

        -- 家门口:该出发却没出发 → 立刻判死(不依赖「派兵瞬间坐标」是否拿到)
        if near_home then
            logf("  ⚠ 部队 %s 停在自家门口 (%s,%s) status=%s(离主堡 %.1f 格):判定派遣未生效",
                tostring(d.troop_id), tostring(ax), tostring(ay), tostring(ast), dh)
            return "stuck"
        end

        -- 远处:可能已出视野/正在接战,只有停够 troop_stuck_far_secs 才敢动它
        local held = os.time() - (d.at or os.time())
        local far_secs = tonumber(def.DEFAULT.troop_stuck_far_secs) or 90
        if held >= far_secs then
            logf("  ⚠ 部队 %s 在远处 (%s,%s) status=%s 停了 %ds 没动:判定卡死",
                tostring(d.troop_id), tostring(ax), tostring(ay), tostring(ast), held)
            return "stuck"
        end

        logf("  部队 %s 原地未动 (%s,%s) status=%s(离主堡 %s 格、离目标 %s 格):多半已出视野或正在接战,本次不判定",
            tostring(d.troop_id), tostring(ax), tostring(ay), tostring(ast),
            dh and string.format("%.1f", dh) or "?", dt and string.format("%.1f", dt) or "?")
        return nil
    end

    logf("  未收到该部队的走位/停止推送,targetId 也为空:无法确认这次是否真的出兵")
    if type(info) == "table" then logf("    部队状态: %s", scene.fmt_troop(info)) end
    return nil
end

----------------------------------------------------------------------
-- 连接结束后的收尾(多账号并发/轮换共用)
--   1) 还有账号配额:换号重登,复用这条连接继续跑(不增加已完成计数)
--   2) 没配额了:计入已完成;等本线程所有连接都结束才向 C 层上报,
--      否则第一个连接跑完就把整个压测叫停了。
----------------------------------------------------------------------
local function check_all_done()
    if done_reported then return end
    if active_conns > 0 and done_conns < active_conns then return end
    done_reported = true
    print(string.format("[test] 线程 %s 连接全部结束(%d/%d),上报完成",
        tostring(identify), done_conns, active_conns))
    if wrk and wrk.report_done then
        wrk.report_done()
    end
end

-- 换号重登:必须换一份全新的 sync_data,它没有 reset 方法,
-- 上一个账号的兵种/属性/视野对象会原样污染下一个账号。
local function start_rotation(client, acc, gidx)
    local sync_mod = require "sync.sync_data"
    client.sync_data = sync_mod.new()

    local driver = Driver.new(client)
    driver.gidx = gidx
    driver:set_account(acc.user)
    client:set_task_manager(driver)
    client:relogin({ account = acc.user, kingdomId = acc.kingdomId })
    print(string.format("[test] 线程 %s fd=%s 轮换账号 %s kingdomId=%s (第 %s 个,配额 %s)",
        tostring(identify), tostring(client.fd), tostring(acc.user), tostring(acc.kingdomId),
        tostring(gidx), tostring(total_accounts)))
end

local function on_driver_done(drv)
    if drv._reported then return end
    drv._reported = true

    -- 轮换:还有账号就换下一个重走登录(连接保持,不算结束)
    if total_accounts > 0 and not drv.no_rotate then
        local acc, gidx = next_account()
        if acc then
            start_rotation(drv.client, acc, gidx)
            return
        end
    end

    done_conns = done_conns + 1

    if not multi_mode then
        -- 单账号老行为:结束即上报(离线回归也是这条路径)
        if wrk and wrk.report_done then wrk.report_done() end
        return
    end
    check_all_done()
end

function Driver:finish(ok, reason)
    if self.finished then return end
    self.finished = true
    self.ok = ok
    self.reason = reason
    self.stage = "done"

    local ctx = self.ctx
    local st = (ctx and ctx.stats) or {}
    local account_name = self.account_name
        or (self.client.login_web_data and self.client.login_web_data.account)

    print("")
    logf("================ 用例结果 ================")
    logf("账号        : %s", tostring(account_name))
    logf("uid         : %s", tostring(self.client.uid))
    logf("结论        : %s (%s)", ok and "PASS" or "FAIL", tostring(reason))
    logf("场景 id     : %s", tostring(ctx and ctx.scenes))
    logf("主堡坐标    : (%s, %s)", tostring(ctx and ctx.castle_x), tostring(ctx and ctx.castle_y))
    logf("搜怪/出征   : 命中 %s 次, 出征成功 %s 次",
        tostring(st.find or 0), tostring(st.attack or 0))
    if self.mode == "aoi" then
        local aoi = ctx and ctx:get_aoi()
        logf("AOI 视野    : %s", aoi and aoi:summary(ctx.scenes or 0) or "no-aoi")
        logf("视野选靶    : 选中 %s 次, 换视角 %s 次",
            tostring(st.aoi_pick or 0), tostring(st.aoi_scan or 0))
    end
    if self.dispatch then
        local rec = self:troop_battle_rec() or {}
        -- 目标有没有变化只作参考:打输时敌方部队不动,不能据此判断打没打
        local tgt = self.dispatch.last_tgt_change
        logf("开战确认    : %s", self.battle_ok == true and "是(服务端战斗推送 / status=120)"
        or (self.battle_ok == "infer" and "未收到战斗推送,按目标变化推断" or "否"))
        logf("战斗事件    : 进战斗 %s 次 / 脱离 %s 次 / 战斗结果 %s 条 / 全灭 %s 次",
            tostring(rec.enters or 0), tostring(rec.leaves or 0),
            tostring(rec.result_count or 0), tostring(rec.deads or 0))
        -- 服务端实际推了哪些「部队/战斗」类推送:用来区分「没推」和「我们没接」
        local ps = (self.sync_data or {}).push_stats
        if type(ps) == "table" then
            local names = {}
            for name, n in pairs(ps) do
                local s = tostring(name)
                if s:find("Troop") or s:find("Battle") then
                    names[#names + 1] = string.format("%s×%d", s, tonumber(n) or 0)
                end
            end
            table.sort(names)
            if #names > 0 then
                logf("部队推送    : %s", table.concat(names, " "))
            end
        end
        logf("目标变化    : %s(仅参考,不作为开战判据)",
            tgt and string.format("status %s→%s", tostring(tgt.from.status), tostring(tgt.to.status))
            or "无")
    end
    logf("失败回包数  : %s", tostring(st.fail or 0))
    if (self.max_attack or 1) > 1 then
        logf("出征轮次    : %d/%d 轮成功(每轮之间等部队回城)",
            self.attack_done or 0, self.max_attack)
    end
    logf("耗时        : %ds", os.time() - (self.started_at or os.time()))
    logf("==========================================")
    print("")

    -- 上报完成:单账号=立刻上报;多账号=等本线程全部连接结束(还有账号则换号继续)
    on_driver_done(self)
end

----------------------------------------------------------------------
-- wrk 主入口:init / connected / writeable / readable / delay
----------------------------------------------------------------------
function M.init(id, connections)
    identify = id

    -- 协议初始化:注册 c2s(槽位 1) 与 s2c(槽位 2)
    proto_util.init()

    -- 账号文件:与压测同一套读取逻辑(第 1 行 Record time 跳过,其余每行一个 JSON)
    -- 优先级:环境变量 > test_const.account_file > config.user_ids_file
    local file = str_env("WRK_TEST_ACCOUNT_FILE", config.user_ids_file)

    local list, err = load_accounts(file)
    if not list then
        print("[test] " .. tostring(err))
        return
    end
    account_list = list
    account_total = #list
    if account_total == 0 then
        print("[test] 账号文件无有效条目: " .. tostring(file))
        return
    end

    -- 并发/账号配置(默认仍是 1 连接 1 线程的单账号联调)
    root_threads   = tonumber(config.threads) or 1
    active_conns   = tonumber(connections) or tonumber(config.connections) or 1
    total_accounts = tonumber(config.total_accounts) or 0
    multi_mode     = (active_conns > 1) or (root_threads > 1) or (total_accounts > 0)

    -- 点名账号(WRK_TEST_ACCOUNT / test_const.account):单账号排障用,多连接下会导致同号互踢
    local want = str_env("WRK_TEST_ACCOUNT", nil)
    if want and want ~= "" then
        local picked, idx, missing = pick_account(list)
        if not picked then
            print(string.format("[test] 账号文件 %s 中找不到指定账号 %s", tostring(file), tostring(missing)))
            return
        end
        forced_account, forced_index = picked, idx
    elseif not multi_mode then
        -- 单账号模式:沿用原来的「序号/第 1 条」选号
        forced_account, forced_index = pick_account(list)
    end

    base_index = forced_index or int_env("WRK_TEST_ACCOUNT_INDEX", 1)
    if base_index < 1 then base_index = 1 end
    account, account_index = forced_account, forced_index

    print(string.format("[test] 账号文件 %s, 共 %d 条", tostring(file), account_total))
    -- 规模来自哪里:改 test_const.lua 后看这行就知道有没有生效
    local prof_name = os.getenv("WRK_TEST_PROFILE")
        or (config.test_const or {}).profile or "single"
    local src = "常量[" .. tostring(prof_name) .. "]"
    if os.getenv("WRK_TEST_CONNECTIONS") or os.getenv("WRK_TEST_THREADS")
        or os.getenv("WRK_TEST_TOTAL_ACCOUNTS") then
        src = "环境变量/批处理参数(覆盖常量)"
    end
    if multi_mode then
        print(string.format("[test] 多账号并发: threads=%d connections=%d 起点序号=%d 账号配额=%s [规模来源 %s]",
            root_threads, active_conns, base_index,
            total_accounts > 0 and tostring(total_accounts) or "不轮换(每连接 1 个账号)", src))
        if forced_account then
            print(string.format("[test] ⚠ 点名账号 %s + 多连接:所有连接都会登录同一个号,会被服务器互踢",
                tostring(forced_account.user)))
        end
    else
        print(string.format("[test] 使用账号 %s (%d/%d) kingdomId=%s nickName=%s",
            tostring(account.user), account_index, account_total,
            fmt_num(account.kingdomId), tostring(account.nickName)))
        print(string.format("[test] 单连接联调: threads=%s connections=%s (规模来源 %s)",
            tostring(config.threads), tostring(config.connections), src))
    end

    math.randomseed(os.time() + (identify or 0) * 1000)
end

function M.connected(fd)
    -- fd 复用场景:reqlogin 后的 wrk.reconnect 会迁移 clients 映射并对新 fd 触发本回调,
    -- 此时驱动器和登录流程都已在跑,直接返回(wrk.reconnect 可能复用同一 fd)
    if clients[fd] then
        return
    end

    -- 每条连接登录一个账号(多账号并发时各连接账号互不相同)
    local acc, gidx = pick_for_connection()
    if not acc then
        print("[test] 无可用账号(配额用尽),放弃连接 fd=" .. tostring(fd))
        -- 没有账号就没有后续流程:计入已结束,避免空转到 duration
        done_conns = done_conns + 1
        if multi_mode then check_all_done()
        elseif wrk and wrk.report_done then wrk.report_done() end
        return
    end

    local client_mod = require "client.sproto_client"
    local client = client_mod.new(fd)
    clients[fd] = client

    -- 登录服地址:relogin(含账号轮换)需要从网关切回登录服
    client.login_host = config.host
    client.login_port = config.port
    -- 网关切换后迁移 clients 映射(必须点调用,详见 main_bw.connected 的说明)
    client._on_reconnect = function(oldfd, newfd)
        local c = clients[oldfd]
        if not c then return end
        clients[oldfd] = nil
        clients[newfd] = c
    end

    -- 注入单账号流程驱动器:登录完成后由它接管请求产出
    local driver = Driver.new(client)
    driver.gidx = gidx
    driver:set_account(acc.user)
    client:set_task_manager(driver)

    -- 复用原有登录逻辑:reqlogin -> 切网关 -> reqAuth
    -- kingdomId 透传给王国选择(use_account_kingdom=true 时按账号指定进入王国)
    client:start({ account = acc.user, kingdomId = acc.kingdomId })
    print(string.format("[test] 开始登录 fd=%s account=%s (文件第 %s 条)",
        tostring(fd), tostring(acc.user), tostring(gidx)))
end

function M.writeable(fd)
    local client = clients[fd]
    if not client then
        return "", 0
    end

    -- 日志前缀带账号:多账号并发时各路日志交织,不带前缀根本分不清是谁的
    LOG_TAG = (client.login_web_data and client.login_web_data.account) or nil

    -- 登录失败/整体超时看护(此时还没走到 task_mgr)
    local driver = client.task_mgr
    if driver and driver.watch then
        driver:watch(client)
    end

    local data, proto_id, over = client:writeable()
    if over then
        clients[fd] = nil
        return "", 0
    end
    if proto_id == -1 or not data or #data == 0 then
        return "", 0
    end
    return data, #data
end

function M.readable(fd, buffer, sz)
    local MSG = {}

    -- 单条消息:拆原始 payload 后交给 client:readable(sproto host:dispatch)
    local function dispatch_msg(msg_fd, msg, msg_sz)
        local client = clients[msg_fd]
        if not client then
            print("[test] readable 无对应 client, fd=" .. tostring(msg_fd))
            return -1, 1
        end
        LOG_TAG = (client.login_web_data and client.login_web_data.account) or nil
        local payload = netpack.unpackraw(msg, msg_sz)
        if not payload or #payload == 0 then
            return -2, 0
        end
        local result = client:readable(payload)
        if result == 0 then
            return 0, 1
        end
        return -1, 1
    end
    MSG.data = dispatch_msg

    -- 队列中累积的多条消息
    local function dispatch_queue()
        local readhandle = -1
        local result = 0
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

    if msg_type == "data" then
        return MSG[msg_type](fd2, msg, sz2)
    elseif msg_type == "more" then
        return MSG[msg_type]()
    end
    return -2, 0
end

-- 空闲轮询间隔(毫秒):单账号联调要求响应尽量快,给 20ms
-- 多账号并发时连接数多,可用 WRK_TEST_DELAY 调大(如 50)降低空转开销
function M.delay(fd)
    return int_env("WRK_TEST_DELAY", 20)
end

function M.heartbeat(fd)
    -- 心跳由 sproto_client 状态机内部驱动,这里无需处理
end

return M
