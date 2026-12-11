-------------------------------------------------------------------------------------------
-- 联调常量:线程数 / 连接数 / 账号总数 / 轮询节奏 / 打法 … 全部集中在
--   game_bw/test/test_const.lua
-- 这里只负责读进来,再按「环境变量 > 常量 > 本文件缺省」的优先级落到 config 字段。
-------------------------------------------------------------------------------------------
local TEST_CONST = {}
do
    -- 此时 package.path 还没配好(C 层用独立 lua_State 先读本文件),只能用 dofile 相对路径
    local ok, t = pcall(dofile, "game_bw/test/test_const.lua")
    if ok and type(t) == "table" then
        TEST_CONST = t
    else
        print("[config] 读取 game_bw/test/test_const.lua 失败,改用内置缺省: " .. tostring(t))
    end
end

-- 压测全局配置表:定义连接数、时长、线程、超时与目标地址等参数
local config = {
    connections = 20,      -- 并发连接数
    duration = 6000,          -- 压测持续时长(秒,作为上限;全部用例提前跑完时可提前结束)
    early_stop = true,       -- 全部连接业务用例完成后是否提前结束压测(false 恢复死等完整时长)
    total_accounts = 400,    -- 压测账号总数(>0 时连接跑完一个账号自动换下一个,直至配额用尽;0=每连接仅 1 个账号)
    threads = 4,          -- 工作线程数
    timeout = 8000,        -- 单次请求超时时间(毫秒)

    --服务器相关配置
    ------------------------------------------------------------------------------------------
    host = "10.0.0.142",    -- 目标主机地址(真实游戏网关)
    -- port = 8007,            -- 目标主机端口；登录服端口(reqlogin 在此发,响应后 reconnect 切到网关发 reqAuth)   ---虎生服
    -- port = 8007,            -- -李虎生
    -- port = 8005,               ---先习服
    port = 8011,               ---SDK服

    -- GM Web(cheat) 服务器:对应 WebHost("10.0.0.142", 9007)
    -- cheat_task.curl_cheat 向该地址 POST JSON 作弊请求
    -- cheat_host = "10.0.0.142:9007",        --虎生服
    -- cheat_host = "10.0.0.142:9005",           --先习服
    cheat_host = "10.0.0.142:9011",           --SDK服

    -- 账号文件配置(对应原项目 aow_test_config.py LoginLSTaskSet)
    -- 文件格式: 第0行 Record time, 第1行起每行 JSON {"user":"B202",...}
    -------------------------------------------------------------------------------------------
    test_spec_user = true,      -- 是否使用指定账号文件登录
    user_ids_file = "robot/ycf_b.txt",  -- 账号文件路径(相对 wrk 工作目录 wrk_tcp/)

    -- 网关地址:若 reqlogin 响应返回 gatewayHost/gatewayPort 则用返回值,否则用此默认值
    gateway_host = "127.0.0.1",
    gateway_port = 17793,

    ----------------------------------------------------------------------------------------------------------------------
    -- 王国(服务器)选择 =====
    --注意 ！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！！
    -- 想要修改新号进入的王国；需要先修改E:\LuaYaCe\wrk_tcp\game_bw\config.lua中的create_new_role和server_id = 2,
    -- 实际只有上述文件的修改有效，其他的均无效
    -------------------------------------------------------------------------------------------------------------------

    -- "王国"在游戏里即服务器,协议字段是 reqlogin.serverId(账号文件 robot/*.txt 里的 kingdomId)。
    -- 登录默认不指定王国:沿用账号绑定的王国(服务端按 account 决定),此时不发 serverId。
    --下述两个王国配置无效；只走E:\LuaYaCe\wrk_tcp\game_bw\config.lua的配置
    kingdom_id = 2,              -- 指定进入的王国 id,0=不指定
    use_account_kingdom = true, -- 是否逐账号使用账号文件中的 kingdomId

    -- 协议用例模板文件(xlsx):protocol_task 从该路径加载用例
    protocol_template_path = "game_bw/protocol/protocol_model-lhs.xlsx",

    -- 业务模块切换:
    --   "game"     -> 使用原 game/ 目录(login_client 简单登录流程)
    --   "game_bw"  -> 使用 game_bw/ 目录(sproto 全业务压测框架)
    game_module = "game_bw",

    -- 攻击模式开关(全局:压测任务与单账号联调都看这一个值)
    --   "aoi"  -> 先 setAoiPos 刷视野,再在视野内按类型权重选目标出征
    --             (能打敌对主堡/部队;权重见 game_bw/scene/scene_def.lua 的 aoi_type_weights)
    --   "find" -> 老链路 findSceneObj 服务器搜索,只搜怪,不打主堡/部队
    -- 临时覆盖不用改文件:在命令行里 set WRK_ATTACK_MODE=find(或 aoi)
    attack_mode = "aoi",   -- ← 想长期切模式,只改这一行的值("aoi" / "find")

    -- 主入口文件名(对应目录下的 lua 文件,不含扩展名)
    --   game     -> main
    --   game_bw  -> main_bw
    -- main_entry = "main_bw",
    main_entry = "main_bw",
    loginAddr = "10.0.0.142:9007",
    url = "http://127.0.0.1:17788",  -- 压测目标 URL
}

-------------------------------------------------------------------------------------------
-- 联调入口覆盖(默认关闭,不影响正常压测)
-- 设置环境变量 WRK_MAIN_ENTRY 时改用该入口,规模/节奏全部来自 game_bw/test/test_const.lua:
--   WRK_TEST_PROFILE=single(缺省,单账号排障) / multi(多账号并发)
-- 想临时改某一项,再用环境变量覆盖即可,例如 set WRK_TEST_CONNECTIONS=10
-- 供 game_bw/test/test_find_attack_monster.lua 这类「真实登录 + 指定业务步骤」的
-- 调试用例使用(由 run_test_find_attack_monster.bat / run_test_multi_attack.bat 设置)。
-------------------------------------------------------------------------------------------
local test_entry = os.getenv("WRK_MAIN_ENTRY")
if test_entry and test_entry ~= "" then
    config.main_entry = test_entry

    -- 选规模分组:single / multi(批处理已代设 WRK_TEST_PROFILE)
    local profile = os.getenv("WRK_TEST_PROFILE")
    if not profile or profile == "" then profile = TEST_CONST.profile or "single" end
    local prof = TEST_CONST[profile] or TEST_CONST.single or {}

    -- 单个数值取值:环境变量 > 顶层常量 > 分组常量 > 内置缺省
    local function pick(env_name, key, def)
        local v = tonumber(os.getenv(env_name) or "")
        if not v then v = tonumber(TEST_CONST[key]) end
        if not v then v = tonumber(prof[key]) end
        if not v then return def end
        return math.floor(v)
    end

    config.connections    = math.max(1, pick("WRK_TEST_CONNECTIONS", "connections", 1))
    config.threads        = math.max(1, pick("WRK_TEST_THREADS", "threads", 1))
    config.duration       = pick("WRK_TEST_DURATION", "duration", 180)
    -- 账号轮换:0 = 每连接只跑 1 个账号;>0 = 跑完一个账号自动换下一个,最多这么多个
    config.total_accounts = math.max(0, pick("WRK_TEST_TOTAL_ACCOUNTS", "total_accounts", 0))
    config.early_stop     = true
    config.test_spec_user = true
    config.user_ids_file  = os.getenv("WRK_TEST_ACCOUNT_FILE")
        or TEST_CONST.account_file or "robot/ycf_a.txt"

    -- wrk 的硬限制:线程数不能大于连接数,否则直接报错退出
    if config.threads > config.connections then
        print(string.format("[config] 线程数 %d > 连接数 %d,已压回 %d",
            config.threads, config.connections, config.connections))
        config.threads = config.connections
    end

    -- 多轮出征:duration 是 wrk 的硬上限,必须盖住「每轮等回城 + 最后观察 × 轮数」,
    -- 否则第 2、3 轮会被 wrk 直接掐掉(日志里表现为进程突然结束)。
    local atk = tonumber(os.getenv("WRK_TEST_ATTACK_TIMES") or "")
        or tonumber(TEST_CONST.attack_times) or 1
    atk = math.max(1, math.floor(atk))
    if atk > 1 then
        local home_wait = tonumber(os.getenv("WRK_TEST_HOME_WAIT") or "")
            or tonumber(TEST_CONST.home_wait) or 180
        local observe = tonumber(TEST_CONST.observe) or 90
        local per_round = math.floor(home_wait) + 60
        local need = per_round * (atk - 1) + observe + (tonumber(TEST_CONST.timeout) or 120)
        if config.duration < need then
            print(string.format(
                "[config] attack_times=%d:duration %ds 不够跑完 %d 轮,自动抬到 %ds",
                atk, config.duration, atk, need))
            config.duration = need
        end
    end

    -- 把解析结果摊平到顶层常量:驱动器一律按「环境变量名去前缀小写」查常量,
    -- 这样规模/轮询间隔这类按分组配置的值也能被它看到(环境变量仍然优先)
    TEST_CONST.connections    = config.connections
    TEST_CONST.threads        = config.threads
    TEST_CONST.duration       = config.duration
    TEST_CONST.total_accounts = config.total_accounts
    if tonumber(TEST_CONST.delay) == nil then
        TEST_CONST.delay = tonumber(prof.delay) or 20
    end

    -- 打法:常量里写了就当缺省(命令行 set WRK_ATTACK_MODE 仍会覆盖它)
    if type(TEST_CONST.attack_mode) == "string" and TEST_CONST.attack_mode ~= "" then
        config.attack_mode = TEST_CONST.attack_mode
    end
end

-- 下面这段是「用环境变量临时覆盖 attack_mode」的实现,平时不用动。
-- 覆盖方式是在命令行(set / export)设变量,而不是取消下面的注释:
--   set WRK_ATTACK_MODE=find   -> 只搜怪
--   set WRK_ATTACK_MODE=aoi    -> 视野内选靶(打主堡/部队)
local env_mode = os.getenv("WRK_ATTACK_MODE")
if env_mode and env_mode ~= "" then
    config.attack_mode = string.lower(env_mode)
end

-- 常量表一并暴露出去:game_bw/config.lua 合并后,驱动器可 require "config".test_const 取用
config.test_const = TEST_CONST

-------------------------------------------------------------------------------------------
-- Jenkins 压测 Job 通用参数覆盖(WRK_JOB_*)
-- 刻意放在 WRK_MAIN_ENTRY 分支之外:xlsx 主路径(main_bw)不设 WRK_MAIN_ENTRY,
-- 只有写在这里 host/port/cheat_host/模板/账号/账号总数/连接数/线程数才会真正生效。
-- 环境变量由 wrk_tcp/run_jenkins_preprocess.bat 注入;未设置时行为与原来完全一致。
-------------------------------------------------------------------------------------------
local function job_env(name)
    local v = os.getenv(name)
    if v and v ~= "" then return v end
    return nil
end

local job_active = false
local jhost = job_env("WRK_JOB_HOST")
if jhost then config.host = jhost; job_active = true end
local jport = tonumber(job_env("WRK_JOB_PORT") or "")
if jport then config.port = jport; job_active = true end
local jcheat = job_env("WRK_JOB_CHEAT_HOST")
if jcheat then config.cheat_host = jcheat; job_active = true end
local jtpl = job_env("WRK_JOB_TEMPLATE")
if jtpl then config.protocol_template_path = jtpl; job_active = true end
local jacct = job_env("WRK_JOB_ACCOUNT_FILE")
if jacct then config.user_ids_file = jacct; job_active = true end
-- CONNS 参数映射到账号轮换总数(total_accounts),不是并发连接数。
-- 并发连接数只在 WRK_JOB_CONNECTIONS 显式给出时才覆盖(单账号模式强制 1),否则沿用配置默认值。
local jtotal = tonumber(job_env("WRK_JOB_TOTAL_ACCOUNTS") or "")
if jtotal then
    config.total_accounts = math.max(0, math.floor(jtotal))
    job_active = true
end
local jconns = tonumber(job_env("WRK_JOB_CONNECTIONS") or "")
if jconns then
    config.connections = math.max(1, math.floor(jconns))
    job_active = true
end
local jthreads = tonumber(job_env("WRK_JOB_THREADS") or "")
if jthreads then config.threads = math.max(1, math.floor(jthreads)); job_active = true end
if job_active then
    -- 压回也只在 Jenkins 传参时执行:原 run_wrk.bat 路径连这行判断都不走,行为完全不变
    if config.threads > config.connections then
        print(string.format("[config] 线程数 %d > 连接数 %d,已压回 %d",
            config.threads, config.connections, config.connections))
        config.threads = config.connections
    end
    config.loginAddr = config.host .. ":" .. tostring(config.port)
    -- 打印生效值供门禁核对:证明参数真的进入了压测进程,而不只是 Jenkins 表单里的数字
    print(string.format("[config] JOB PARAMS host=%s port=%s cheat=%s template=%s account=%s total=%s conns=%s threads=%s",
        tostring(config.host), tostring(config.port), tostring(config.cheat_host),
        tostring(config.protocol_template_path), tostring(config.user_ids_file),
        tostring(config.total_accounts), tostring(config.connections), tostring(config.threads)))
end

return config
