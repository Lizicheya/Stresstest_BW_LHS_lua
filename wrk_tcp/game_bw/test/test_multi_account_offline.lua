-- 多账号并发联调链路的离线回归(不连服务器)
--
-- 目的:验证 game_bw/test/test_find_attack_monster.lua 的多账号改造:
--   1) 每条连接拿到不同的账号(线程跨步分配,不会撞号 → 不会被服务器互踢)
--   2) 「上报完成」只在**本线程所有连接都结束**后才发生
--      (老实现第一个连接跑完就 report_done,会把整个压测直接叫停)
--   3) 账号配额还有剩余时,连接按配额换号重登(不结束),且换号时同步数据是全新的
--
-- 运行(必须在 wrk_tcp 目录,且 lua53.dll 在 PATH):
--   set PATH=E:\LuaYaCe\wrk_tcp;%PATH%
--   E:\LuaYaCe\luarocks\bin\lua.exe game_bw\test\test_multi_account_offline.lua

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
-- 桩:wrk 全局 + sproto_client(只记录 start/relogin,不发任何报文)
----------------------------------------------------------------------
local reported = 0
wrk = { report_done = function() reported = reported + 1 end }

local sync_mod = require "sync.sync_data"
local config   = require "config"

local created = {}      -- 依次创建的 client
local started = {}      -- 依次发起的登录 { fd=, account= }

local FakeClient = {}
FakeClient.__index = FakeClient
function FakeClient.new(fd)
    local c = setmetatable({
        fd = fd,
        sync_data = sync_mod.new(),
        status = 6,                        -- STATE_IDLE(登录完成态)
        login_web_data = {},
    }, FakeClient)
    created[#created + 1] = c
    return c
end
function FakeClient:set_task_manager(mgr) self.task_mgr = mgr end
function FakeClient:start(opts)
    self.login_web_data = { account = opts and opts.account }
    started[#started + 1] = { fd = self.fd, account = opts and opts.account }
end
function FakeClient:relogin(account)
    self.login_web_data = { account = account }
    started[#started + 1] = { fd = self.fd, account = account }
end
package.loaded["client.sproto_client"] = { new = FakeClient.new }

local mod = require "test.test_find_attack_monster"

----------------------------------------------------------------------
print("==== 1. 初始化(1 线程 3 连接,账号配额 4 → 允许换号一次) ====")
config.connections    = 3
config.threads        = 1
config.total_accounts = 4
mod.init(1, config.connections)      -- wrk 线程 id 是 1 起

print("==== 2. 每条连接分配不同账号 ====")
for _, fd in ipairs({ 100, 101, 102 }) do
    mod.connected(fd)
end

check(#created == 3, "建了 3 个客户端", #created)
check(#started == 3, "3 条连接都发起了登录", #started)

local seen, dup = {}, nil
for _, item in ipairs(started) do
    print(string.format("  fd=%s account=%s", tostring(item.fd), tostring(item.account)))
    if not item.account then dup = "nil account" end
    if seen[item.account] then dup = tostring(item.account) end
    seen[item.account] = true
end
check(dup == nil, "三条连接的账号互不重复(不会互踢)", dup)

print("==== 3. 完成上报:全部连接结束才报 ====")
local d1, sd1 = created[1].task_mgr, created[1].sync_data
check(d1 ~= nil, "连接上注入了驱动器")

-- 第 1 条结束:配额还剩 1 个号 → 换号重登,不算结束
d1:finish(true, "offline")
check(reported == 0, "第 1 条结束不上报完成", reported)
check(created[1].task_mgr ~= d1, "第 1 条连接换号后注入了新驱动器")
check(started[#started].fd == created[1].fd, "换号发生在同一条连接上(fd 不变)",
    started[#started].fd)
check(created[1].sync_data ~= sd1, "换号时换了一份全新的 sync_data(不残留上个账号数据)")

-- 第 2、3 条结束:配额已用尽,只累计计数
created[2].task_mgr:finish(true, "offline")
check(reported == 0, "第 2 条结束仍不上报(还有连接在跑)", reported)
created[3].task_mgr:finish(true, "offline")
check(reported == 0, "第 3 条结束仍不上报(第 1 条换号后还在跑)", reported)

-- 第 1 条换号后的新驱动器结束:这才凑齐 3 条
created[1].task_mgr:finish(true, "offline")
check(reported == 1, "最后一条真正结束才上报完成", reported)

print("==== 4. 常量表 test_const.lua:改常量即生效 ====")
local cfg = require "config"
local TC = cfg.test_const
check(type(TC) == "table", "config 暴露了 test_const 常量表", type(TC))
check(type(TC.single) == "table" and type(TC.multi) == "table",
    "规模分组 single / multi 都在")
check(tonumber(TC.single and TC.single.connections) ~= nil
    and tonumber(TC.multi and TC.multi.connections) ~= nil,
    "两个分组都能读到 connections", TC.multi and TC.multi.connections)

-- 键名规则:WRK_TEST_OBSERVE -> observe
local old = TC.observe
TC.observe = 42
check(mod.resolve_int("WRK_TEST_OBSERVE", 90) == 42,
    "int 常量按「去前缀小写」命中(observe=42)", mod.resolve_int("WRK_TEST_OBSERVE", 90))
TC.observe = old

-- 没设过的项回落到调用处缺省
check(mod.resolve_int("WRK_TEST_OBVIOUSLY_MISSING", 7) == 7,
    "既无环境变量也无常量时用缺省值")

-- 字符串常量(verbose 默认 "1")
check(mod.resolve_str("WRK_TEST_VERBOSE", "?") == tostring(TC.verbose),
    "字符串常量生效(verbose)", mod.resolve_str("WRK_TEST_VERBOSE", "?"))

print(string.format("\n==== 结果: PASS %d / FAIL %d ====", pass, fail))
if fail > 0 then os.exit(1) end
