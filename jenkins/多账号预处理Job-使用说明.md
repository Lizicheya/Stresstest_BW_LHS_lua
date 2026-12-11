# Jenkins Job「多账号预处理」使用说明

## 一、这个 Job 做什么

参数化 Pipeline Job，把 Jenkins 表单里的参数**真实注入**到 `wrk_tcp` 的 xlsx 主路径压测（本地 bat）里，跑完后统一归档日志/截图、生成 JUnit、发通知。

访问：`http://localhost:8080/job/多账号预处理/`（需登录 `admin` 或 `lizicheya`）。

## 二、参数一览表（共 12 项）

| 表单参数 | 含义 | 落地位置 | 备注 |
|---|---|---|---|
| `PROFILE` | 单账号 / 多账号（Choice：`single` / `multi`） | `single` 强制 `config.connections=1` 且 `total_accounts=1`；`multi` 完全采用下表 `CONNS` / `CONNECTIONS` | |
| `CONNS` | **压测账号总数**（账号轮换配额 `total_accounts`） | `config.total_accounts` → `main_bw.lua` 的 `next_account()` 上限 | `>0` 启用账号轮换；与并发连接数相互独立 |
| `CONNECTIONS` | **并发连接数**（2026-12-07 新增） | `config.connections`，被 `wrk.c` 的 `parse_config` 读取 | 默认 5；`single` 模式强制 1 |
| `THREADS` | 线程数（一般小于等于4） | `config.threads` | 若 > 连接数自动压回连接数 |
| `HOST` | 目标主机地址（纯 IP） | `config.host` + `config.loginAddr` | |
| `PORT` | 目标主机端口 | `config.port` + `config.loginAddr` | |
| `CHEAT_HOST` | GM Web(cheat) 服务器 `host:port` | `config.cheat_host` → `cheat_task.lua` | |
| `ACCOUNT_FILE` | 账号文件（相对 `wrk_tcp/`） | `config.user_ids_file` → `main_bw.lua` 读文件 | 如 `robot/ycf_b.txt` |
| `TEMPLATE` | 协议用例模板 xlsx（相对 `wrk_tcp/`） | `config.protocol_template_path` → `main_bw.lua` → `protocol_task` | 如 `game_bw/protocol/protocol_model-lhs.xlsx` |
| `RUN_PRECHECK` | 离线回归预检（布尔） | `when` 条件控制第一 stage | **默认不勾选**；勾选后跑两个 `test_*_offline.lua` |
| `SOCK_ERR_THRESHOLD` | Socket 错误阈值告警 | 门禁 `--socket-error-threshold` | `-1`=仅警告不判失败；`>=0`=超过即 FAIL |
| `NOTIFY_WEBHOOK` | 企微/钉钉 webhook | `notify.py`（post 块） | 留空则跳过通知 |

## 三、执行链路

```
Jenkins 表单参数
  └─ Pipeline withEnv(大写环境变量)
       └─ E:\LuaYaCe\wrk_tcp\run_jenkins_preprocess.bat  (纯 ASCII+CRLF)
            ├─ 注入 WRK_JOB_* 环境变量
            ├─ marker.txt 打时间戳
            ├─ cd wrk_tcp & .\wrk.exe > logs\test_preprocess_*.log   (xlsx 主路径,无 WRK_MAIN_ENTRY)
            │    └─ wrk.c parse_config 独立 lua_State dofile("config.lua")
            │         └─ WRK_JOB_* 覆盖层 → config.host/port/cheat_host/template/account/total/conns/threads
            │              ├─ CONNS → WRK_JOB_TOTAL_ACCOUNTS → config.total_accounts (账号轮换配额)
            │              ├─ CONNECTIONS → WRK_JOB_CONNECTIONS → config.connections (并发连接数)
            │              ├─ 打印 "[config] JOB PARAMS ..." 供门禁核对
            │              └─ main_bw.lua 消费:账号文件、total_accounts、xlsx 模板; sproto_client 消费 host/port
            └─ wrk_log_gate.py --mode xlsx --expect-param ...   (退出码 0=PASS / 1=FAIL)
  post:
    always  → collect_artifacts.py 归档 + archiveArtifacts + junit
    success/failure/unstable/aborted → notify.py
```

## 四、参数如何保证"真实生效"（三重验证）

1. **C 层 + Lua 层读取**：`wrk.c` 的 `parse_config()` 用独立 `lua_State` 执行 `dofile("config.lua")`，读 `connections`/`threads`/`host`；而 `total_accounts` 由 `main_bw.lua` 的 `init()` 自己 `dofile("config.lua")` 读取（第 74 行），驱动 `next_account()` 的账号轮换上限。`config.lua` 末尾的 `WRK_JOB_*` 覆盖层（刻意放在 `WRK_MAIN_ENTRY` 分支之外，xlsx 主路径才会走到）把这些字段改写成表单值。
2. **打印自证**：`config.lua` 打印 `[config] JOB PARAMS host=.. port=.. cheat=.. template=.. account=.. total=.. conns=.. threads=..` 到 wrk 日志——这是压测进程内实际生效的值，不是 Jenkins 表单里的数字。其中 `total=` 对应 `CONNS`，`conns=` 是并发连接数（Jenkins 路径不覆盖，沿用默认值）。
3. **门禁核对**：`run_jenkins_preprocess.bat` 调 `wrk_log_gate.py --mode xlsx --expect-param host=%HOST% ...` 逐项比对日志里的实际值；任何一项不符即 FAIL。同时校验 `protocol_task: sheets=N`（xlsx 模板确实加载）、致命错误特征（PANIC / 模块缺失 / 线程>连接）。

## 五、判定规则

- **xlsx 主路径日志没有「结论 : PASS/FAIL」行**（那是联调入口独有），门禁改用启动证据判定：`protocol_task: sheets=N` + `[config] JOB PARAMS` + 参数全匹配 + 无致命错误 → PASS。
- `wrk.exe` 末尾 `ExitProcess(0)`，**退出码永远不可信**，一切以门禁脚本为准。
- `SOCK_ERR_THRESHOLD=-1` 时 socket 错误只打印警告不判失败。

## 六、关键文件

| 文件 | 作用 |
|---|---|
| `wrk_tcp/config.lua`（末尾 WRK_JOB_* 覆盖层） | 把环境变量映射成压测实际配置 |
| `wrk_tcp/run_jenkins_preprocess.bat` | Job 真正执行的本地压测 bat（参照 `run_wrk.bat`） |
| `jenkins/wrk_log_gate.py` | 日志门禁，`--mode xlsx` 分支 |
| `jenkins/collect_artifacts.py` / `notify.py` | post 块归档与通知 |
| `C:\Users\onemt\jenkins-local\jenkins-home\jobs\多账号预处理\config.xml` | Job 定义（内联 Pipeline 脚本，与仓库 Jenkinsfile 需手动同步） |

## 七、验证记录（2026-12-07）

- Jenkins 启动诊断：`TOTAL_JOBS=3`，`多账号预处理|class=WorkflowJob|params=PROFILE,CONNS,THREADS,HOST,PORT,CHEAT_HOST,ACCOUNT_FILE,TEMPLATE,RUN_PRECHECK,SOCK_ERR_THRESHOLD,NOTIFY_WEBHOOK`（11 项齐全）。
- `config.lua` 覆盖测试：注入 7 个环境变量，打印 `[config] JOB PARAMS host=9.9.9.9 port=8123 ... conns=3 threads=2`，全部正确。
- 门禁模拟：参数全匹配 → `RC=0 PASS`；把 host 改成 `1.1.1.1` → `RC=1 FAIL[param_mismatch_host]`，核对有效。

### 2026-12-07 补充：CONNS 语义改为账号总数

- **改动**：`CONNS` 从覆盖 `config.connections`（并把 `total_accounts` 置 0）改为覆盖 `config.total_accounts`；并发连接数不再受 `CONNS` 影响，沿用 `config.lua` 默认值。链路：`CONNS → WRK_JOB_TOTAL_ACCOUNTS → config.total_accounts → main_bw.lua next_account()`。
- `single` 模式仍强制 1 连接（`WRK_JOB_CONNECTIONS=1`），并同步把 `total_accounts=1`，保持单账号语义。
- 门禁 `--expect-param` 从 `conns=` 改为 `total=`；`[config] JOB PARAMS` 增加 `total=` 字段。
- 回归验证：无 `WRK_JOB_*` 环境时配置字段与改动前逐字段一致（`DIFF NONE`），`WRK_MAIN_ENTRY` 联调路径也一致；注入 `WRK_JOB_TOTAL_ACCOUNTS=7` → `total_accounts=7`、`connections=20`（默认）；`single` → `total=1 conns=1`。
- 门禁模拟：`total=7` 全匹配 → `RC=0 PASS`；篡改为 `total=3` → `RC=1 FAIL[param_mismatch_total]`。
- Job 侧仅做参数描述文本替换（两处：`properties` 段 + `parameters {}` 块），Groovy 离线语法解析 `GROOVY_PARSE_OK`，重启后诊断确认 11 项参数齐全、零错误。

### 2026-12-07 补充：三项 Job 调整

- 新增 `CONNECTIONS` 参数（并发连接数，默认 5）→ `WRK_JOB_CONNECTIONS` → `config.connections`，与 `CONNS`（账号总数）相互独立；`single` 模式仍强制 1。
- `THREADS` 备注两处统一为「线程数（一般小于等于4）」。
- `RUN_PRECHECK` 默认改为**不勾选**（`defaultValue: false`），需要预检时手动勾选。
- 配置改动仍在 `config.xml` 的两处同步（tracker `<parameters>` 列表 + `<parameterDefinitions>` + script 的 `parameters {}` + `withEnv`），全程纯文本替换、无二次转义；备份 `config.xml.bak-tweaks-20261207`。
- 验证：`GROOVY_PARSE_OK`（93 行）；`total=7 conns=9 threads=4` 三项独立覆盖；门禁篡改 `conns=3` → `FAIL[param_mismatch_conns]`；重启后诊断 `params=` 12 项齐全、零错误。

## 八、注意事项

- **参数定义已写进 Pipeline 脚本的 `parameters {}` 块**（2026-12-07 修复）。原因：最初参数只写在 Job 的 `<properties>` 里、脚本没有 `parameters {}` 声明块，导致在 Jenkins UI 点一次「保存」后，`DeclarativeJobPropertyTrackerAction` 按脚本重新同步属性、把 11 个参数全清空——表现为「Build with Parameters」退化成无参的「Build Now」，再次进入无法携带参数。现在脚本自身持有参数定义，UI 保存不会再丢。如果需要增删参数，**脚本里的 `parameters {}` 和 config.xml 的 `<parameterDefinitions>` 两处都要改**（或统一从 SCM 拉取 Jenkinsfile）。
- **Job 脚本是内联在 config.xml 里的**（`CpsFlowDefinition`），不是从仓库 `Jenkinsfile` 读取。改动需同步进 Job，或改成从 SCM 拉取。直接编辑 `config.xml` 的 `<script>` 时，**不要对整段做 unescape→escape 往返**——脚本在 XML 里必须是单层实体（`&quot;`/`&apos;`），若变成双层 `&amp;quot;`，Jenkins 解析后 Groovy 会拿到字面量 `&quot;` 并报 `unexpected token: [` 编译失败。改完可用 Jenkins 自带 `groovy-all` jar 做离线语法解析校验（见 `jenkins/_fix_job_params.py` 注释）。
- 账号文件、xlsx 模板路径都相对 `wrk_tcp/`，且需文件真实存在，否则 `main_bw` 会回退到生成账号 / 模板加载失败（门禁会因缺 `protocol_task: sheets=` 判 FAIL）。
- 匿名 API 访问 Job 返回 404 是矩阵权限策略所致（已验证 admin/lizicheya 有全部权限），不是 Job 未加载。
- 验证脚本 `init.groovy.d/02-diag-jobs.groovy` 每次启动会把 Job 清单写入 `C:\Users\onemt\jenkins-local\job-diag.txt`，仅诊断用，可安全删除。
