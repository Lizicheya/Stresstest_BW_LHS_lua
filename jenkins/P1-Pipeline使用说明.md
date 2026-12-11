# wrk 压测 Jenkins P1（Pipeline）使用说明

## 一、本次做了什么

在 P0（Freestyle + 三阶段 bat + 日志门禁）基础上：

1. **修复了 Jenkins 插件生态**——补齐 10 个缺失的必需依赖插件，并修正了 1 个版本过低的插件，`ionicons-api` / `workflow-api` / `workflow-cps` / `junit` 等全部加载成功（启动日志零 "Failed Loading plugin"）。
2. **新建 Pipeline Job `wrk-pipeline`**——声明式 Pipeline，把 P0 的三阶段拆成两个可视化 stage，用 `post{}` 块统一做归档和通知。
3. **保留 P0 Job `wrk-p0-smoke`**，两者并存，可对比使用。

## 二、插件修复清单（已装好，无需你操作）

| 插件 | 处理 |
|---|---|
| `commons-lang3-api`, `commons-text-api`, `asm-api`, `eddsa-api`, `json-path-api`, `jsoup`, `credentials`, `bouncycastle-api`, `pipeline-model-extensions`, `theme-manager` | 原缺失 → 从腾讯镜像补装，按依赖声明选精确版本 |
| `bouncycastle-api` | 二次升级到 `2.30.1.82-277`（credentials 要求） |

> 排障要点：Jenkins 插件版本号有两套体系（`2.6.2` 与 `1487.va_...`），**不能按镜像目录顺序/字符串排序选最新版**，必须按依赖声明里的精确版本选。

## 三、Job 与参数

地址：`http://localhost:8080/job/wrk-pipeline/`

| 参数 | 默认 | 说明 |
|---|---|---|
| `PROFILE` | `multi` | `multi` 多账号 / `single` 单账号 |
| `CONNS` | `5` | 连接数 |
| `THREADS` | `1` | 线程数（须 ≤ 连接数） |
| `ACCOUNT_FILE` | `robot/ycf_a.txt` | 账号文件，相对 `wrk_tcp` |
| `ATTACK_TIMES` | `1` | 出征轮次 |
| `EXPECT` | `0` | 期望结论行数；0=自动（multi=连接数 / single=1） |
| `RUN_PRECHECK` | `true` | 是否跑离线回归预检（84/84 + 17/17） |
| `SOCK_ERR_THRESHOLD` | `-1` | Socket errors 阈值，-1=仅警告 |
| `NOTIFY_WEBHOOK` | 空 | 企业微信/钉钉机器人 URL，留空不通知 |

建议先跑 `single / CONNS=1 / ATTACK_TIMES=1` 冒烟。

## 四、Pipeline 结构（对应 `jenkins/Jenkinsfile`）

```
options: 禁止并发 / 全局 45min 超时 / 保留 20 次 / 时间戳
stages:
  离线预检        when RUN_PRECHECK → 两个离线回归用例（失败即中止）
  真机执行与日志门禁  withEnv 参数注入 → 35min 超时 → run_wrk_job.bat
                       （bat 内部：打标记 → 真机 → 日志门禁判 PASS/FAIL）
post:
  always   → collect_artifacts.py 收集 → archiveArtifacts 归档 → junit 归档报告
  success  → notify.py SUCCESS
  failure  → notify.py FAILURE
  unstable → notify.py UNSTABLE
  aborted  → notify.py ABORTED
```

`post{}` 的好处：无论构建在哪个 stage 失败（预检挂、真机超时、门禁判 FAIL、被中止），归档和通知都会执行，不会漏报。

## 五、产物与判定

每次构建在 `post{always}` 归档：

- `wrk-artifacts/junit.xml` — 门禁脚本生成的 JUnit 报告（每个账号一个 case）
- `wrk-artifacts/summary.txt` — 门禁结论摘要
- `wrk-artifacts/test_*.log` — 本次真机原始日志（按 marker 时间戳筛选，不会误收旧日志）

Jenkins 侧同时生成 `junitResult.xml`，可在 Job 页面看测试趋势。

**判定仍然靠日志**：`wrk.exe` 无论成败都返回 0，`run_wrk_job.bat` 把门禁脚本的退出码（0/1）透传给 Pipeline，驱动 success/failure 分支。

## 六、通知配置

`notify.py` 支持企业微信和钉钉群机器人（自动按 URL 域名选格式）。两种方式：

1. **简单**：在 Job 参数 `NOTIFY_WEBHOOK` 填机器人 URL（明文，适合本机自用）
2. **推荐**：在 Jenkins → Credentials → 建 Secret text，然后在 Jenkinsfile 的 `notifyBuild` 里用 `withCredentials` 读取（避免 URL 出现在构建参数里）

通知失败**不影响构建结果**（脚本里吞掉异常）。留空 URL 时打印 `[NOTIFY] no webhook configured, skip`。

## 七、验证记录（2026-12-07）

用默认参数触发了 `#1` 构建，完整跑通：

- 插件加载：启动日志零 "Failed Loading plugin"
- Job 加载：`WorkflowJob` + `CpsFlowDefinition`，脚本 2986 字符，sandbox=true
- 预检：17/17 PASS（第二个离线用例），构建继续进入真机
- 真机：5 账号执行完毕（本次业务失败——账号 120s 整体超时，属真实业务问题，非 Pipeline 故障）
- 门禁：正确解析 5 条 FAIL 结论行，生成 junit.xml，退出码 1
- `post{always}`：`[ART] junit.xml copied` → `Archiving artifacts` → 归档 3 个文件 + junitResult.xml
- `post{failure}`：`notify.py FAILURE` 执行（webhook 未配，按设计跳过）
- 构建结果：`Finished: FAILURE`（与门禁判定一致）

## 八、文件清单

| 文件 | 用途 |
|---|---|
| `jenkins/Jenkinsfile` | Pipeline 源码（与 Job 内联脚本一致，改动后需同步到 Job） |
| `jenkins/wrk_log_gate.py` | 日志门禁（P0 复用） |
| `jenkins/run_wrk_job.bat` | 三阶段执行入口（P0 复用） |
| `jenkins/collect_artifacts.py` | `post{always}` 产物收集（P1 新增） |
| `jenkins/notify.py` | `post{success/failure/...}` 通知（P1 新增） |
| `jenkins/P0-使用说明.md` | P0 Freestyle 说明 |

## 九、注意事项

- Jenkins 启动脚本 `start-jenkins.bat` 未改；本次验证启动时加了 `--logfile=C:\Users\onemt\jenkins-local\jenkins.log` 便于排障，日常可按需加。
- 源码 `Jenkinsfile` 与 Job 内联脚本是两份，改了源码要同步到 Job（或改用 SCM 拉取）。
- 真机账号超时/部队卡死是业务问题，与 Pipeline 无关；门禁会如实判 FAIL。
