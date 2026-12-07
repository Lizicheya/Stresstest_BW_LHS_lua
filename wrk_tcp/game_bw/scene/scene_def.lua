-- 沙盘(世界地图)场景常量与配置表
-- 对应 Python PressureTest_BW_LHS/pythonTest1/modules/scene/scene_def.py
--
-- 本文件只放纯数据与无副作用的取值助手:坐标组、对象/状态枚举、场景错误码、
-- 服务器怪等级上限、默认参数。业务逻辑实现见同目录 scene_task.lua。
--
-- 说明:
--   1) 坐标组每个元素为 {x, y} 两元数组,取用请走 M.pick_pos(避免下标写错);
--   2) 所有 64 位 id(据点/王城/BOSS 建筑)必须写成 Lua 整数字面量,
--      Lua 5.3 的整数是 64 位,可精确表示;用浮点会丢精度;
--   3) 与 Python 版保持同名/同值,便于两边对账。

local M = {}

----------------------------------------------------------------------
-- 一、坐标组(对应 Python scene_def.py 同名变量)
----------------------------------------------------------------------

-- 普通迁城点(小资源区)
M.move_pos_list = {
    { 743, 65 },
    { 728, 48 },
    { 729, 81 },
}

-- 据点争夺迁城点
M.move_strong_hold_pos_list = {
    { 385, 275 },
    { 372, 256 },
    { 360, 275 },
    { 375, 283 },
}

-- 联盟落堡点
M.alliance_pos_list = {
    { 104, 56 }, { 91, 91 }, { 68, 100 }, { 28, 85 },
    { 21, 38 }, { 43, 37 }, { 73, 31 }, { 86, 39 },
}

-- 王城周边点位
M.king_pos_list = {
    { 599, 590 },
    { 607, 599 },
    { 599, 606 },
    { 592, 600 },
}

-- 王城建筑对象 id(按王国不同,登录后按需替换)
M.king_target_list = {
    5427578982602375168,
    5499706936794677248,
    5499618975864389632,
    5499619018814193664,
    5499706979744481280,
}

-- 据点建筑对象 id
M.strong_hold_list = { 5479659262132092928 }

-- 小型资源区(小资源点聚集地)
M.res_small_pos = {
    { 598, 273 }, { 923, 598 }, { 598, 948 }, { 273, 598 },
}

-- 中级资源区(打 13~19 级怪时迁城过去)
M.res_medium_pos = {
    { 585, 435 }, { 760, 585 }, { 585, 760 }, { 435, 585 },
}

-- 高级资源区(打 21 级以上怪时迁城过去)
M.res_large_pos = {
    { 596, 545 }, { 678, 598 }, { 596, 678 }, { 733, 596 },
}

-- 联盟中心点
M.alliance_center = {
    { 726, 53 }, { 713, 66 }, { 728, 77 }, { 739, 65 },
}

-- 联盟序号 -> 联盟要塞建筑 id
M.alliance_target_dic = {
    [1] = { 3628890393273696256 },
    [2] = { 3627253924834574336 },
    [3] = { 3626598633084289024 },
    [4] = { 3624619507859324928 },
    [5] = { 3622867234217000960 },
}

-- 联盟序号 -> 落堡点
M.alliance_pos_dict = {
    [1] = { { 944, 129 }, { 907, 177 }, { 878, 134 }, { 912, 168 } },
    [2] = { { 749, 58 },  { 710, 33 },  { 676, 62 },  { 710, 104 } },
    [3] = { { 674, 1089 }, { 636, 1055 }, { 602, 1088 }, { 636, 1126 } },
    [4] = { { 449, 1087 }, { 410, 1053 }, { 382, 1088 }, { 412, 1120 } },
    [5] = { { 252, 652 }, { 210, 627 }, { 180, 660 }, { 208, 691 } },
}

-- 场景配置id(sceneCfgId) -> 迁城点
M.move_pos_dict = {
    [10115] = { { 944, 129 }, { 909, 100 }, { 878, 134 }, { 912, 168 } },
    [10116] = { { 944, 129 }, { 909, 100 }, { 878, 134 }, { 912, 168 } },
    [10117] = { { 944, 129 }, { 909, 100 }, { 878, 134 }, { 912, 168 } },
    [10118] = { { 944, 129 }, { 909, 100 }, { 878, 134 }, { 912, 168 } },
    [10119] = { { 744, 61 },  { 710, 33 },  { 676, 62 },  { 710, 104 } },
    [10120] = { { 744, 61 },  { 710, 33 },  { 676, 62 },  { 710, 104 } },
    [10121] = { { 744, 61 },  { 710, 33 },  { 676, 62 },  { 710, 104 } },
    [10122] = { { 744, 61 },  { 710, 33 },  { 676, 62 },  { 710, 104 } },
    [10123] = { { 669, 1089 }, { 636, 1055 }, { 602, 1088 }, { 636, 1126 } },
    [10124] = { { 669, 1089 }, { 636, 1055 }, { 602, 1088 }, { 636, 1126 } },
    [10126] = { { 669, 1089 }, { 636, 1055 }, { 602, 1088 }, { 636, 1126 } },
    [10127] = { { 669, 1089 }, { 636, 1055 }, { 602, 1088 }, { 636, 1126 } },
    [10128] = { { 436, 1087 }, { 410, 1053 }, { 382, 1088 }, { 412, 1120 } },
    [10129] = { { 436, 1087 }, { 410, 1053 }, { 382, 1088 }, { 412, 1120 } },
    [10130] = { { 436, 1087 }, { 410, 1053 }, { 382, 1088 }, { 412, 1120 } },
    [10131] = { { 436, 1087 }, { 410, 1053 }, { 382, 1088 }, { 412, 1120 } },
    [10132] = { { 245, 658 },  { 210, 627 },  { 180, 660 },  { 208, 691 } },
    [10133] = { { 245, 658 },  { 210, 627 },  { 180, 660 },  { 208, 691 } },
    [10134] = { { 245, 658 },  { 210, 627 },  { 180, 660 },  { 208, 691 } },
    [10135] = { { 245, 658 },  { 210, 627 },  { 180, 660 },  { 208, 691 } },
}

-- 场景配置id -> 联盟要塞建筑 id(Python 原名 allianct_target_dic,保留拼写以便对照)
M.allianct_target_dic = {
    [10115] = { 5466376573251485696 },
    [10116] = { 5466376573251485696 },
    [10117] = { 5466376573251485696 },
    [10118] = { 5466376573251485696 },
    [10119] = { 5464617032524496896 },
    [10120] = { 5464617032524496896 },
    [10121] = { 5464617032524496896 },
    [10122] = { 5464617032524496896 },
    [10123] = { 5463961727889309696 },
    [10124] = { 5463961727889309696 },
    [10126] = { 5463961727889309696 },
    [10127] = { 5463961727889309696 },
    [10128] = { 5461982606959312896 },
    [10129] = { 5461982606959312896 },
    [10130] = { 5461982606959312896 },
    [10131] = { 5461982606959312896 },
    [10132] = { 5460221562993836032 },
    [10133] = { 5460221562993836032 },
    [10134] = { 5460221562993836032 },
    [10135] = { 5460221562993836032 },
}

----------------------------------------------------------------------
-- 二、枚举(对应 Python AddTroopType / SceneObjStatusType)
----------------------------------------------------------------------

-- addTroop.addTroopType:派兵类型
M.AddTroopType = {
    BATTLE  = 1,    -- 战斗
    COLLECT = 2,    -- 采集
    SCOUT   = 3,    -- 侦察
    RADAR   = 4,    -- 雷达
}

-- 场景对象/部队状态
M.SceneObjStatusType = {
    OBJ_BEGIN       = 0,    -- 对象开始
    IDLE            = 1,    -- 空闲
    BE_OCCUPY       = 2,    -- 被驻扎
    OBJ_END         = 98,   -- 对象结束
    TROOP_BEGIN     = 99,   -- 部队开始
    RALLYING        = 100,  -- 集结部队 集结中
    RALLY_JOINING   = 101,  -- 子部队 加入集结中
    RALLY_MARCHING  = 102,  -- 子部队 集结行军中
    MARCHING        = 110,  -- 行军中
    BATTLE          = 120,  -- 战斗中
    OCCUPY          = 130,  -- 驻扎中
    COLLECT         = 131,  -- 采集中
    REINFORCE       = 132,  -- 增援中 城堡
    CONSTRUCT       = 133,  -- 修建中 联盟建筑
    DEFEND          = 134,  -- 驻防中 建筑
    DESTROY         = 135,  -- 拆除中 联盟建筑
    MONTAGE         = 136,  -- 拼接游戏中
    BACK_CASTLE     = 140,  -- 回城中
    TROOP_END       = 200,  -- 部队结束
    DISAPPEAR       = 300,  -- 消失
}

-- 场景对象类型(findSceneObj.objType / ComSceneObj.type)
M.OBJ_TYPE = {
    RES         = 2,    -- 资源点(农场/伐木场/矿)
    BUILDING    = 6,    -- 建筑类(pvp 建筑目标)
    PVP_BUILD   = 4,    -- pvp 城堡类目标
    MONSTER     = 131,  -- 普通怪(含 pvp 积分怪)
    BOSS        = 132,  -- BOSS
}

----------------------------------------------------------------------
-- 二.五、AOI 视野选目标的分类与参数
--
-- 客户端在沙盘里拿不到视野外的对象:setAoiPos 之后由服务器用
-- syncAoiUpdateData1~5 分片推送当前视野内的 ComSceneObj(可能还有
-- syncAddSceneObj / syncUpdateSceneObj / syncRemoveSceneObj 增量)。
-- 因此「在附近范围内找目标」= 在 scene_aoi 对象池里筛,而不是调 findSceneObj。
--
-- 分类依据(不硬编码 type,而是按子结构嗅探,协议里没给 SceneObjType 枚举):
--   带 castle 子表 -> 主堡; 带 troop 子表 -> 部队; 其余按 type 判怪/资源点。
-- 嗅探到的 type 会被 scene_aoi 记住,下次同 type 的对象(简化包 ComSceneObj5
-- 没有 castle/troop 字段)也能正确归类。
----------------------------------------------------------------------

-- 目标分类名(scene_aoi.classify 的返回值,也是权重表的键)
M.TARGET_TYPE = {
    MONSTER = "monster",
    BOSS    = "boss",
    CASTLE  = "castle",
    TROOP   = "troop",
    RES     = "res",
}

-- 类型遍历顺序(固定顺序保证随机结果可复现)
M.TARGET_TYPE_ORDER = { "monster", "boss", "castle", "troop", "res" }

-- 可作为「出征攻击」目标的分类:资源点是采集用的,默认不参与攻击选靶
M.AOI_ATTACK_TYPES = {
    monster = true,
    boss    = true,
    castle  = true,
    troop   = true,
}

-- 各类目标可攻击的 status 白名单(0 = 字段缺省,如 ComSceneObj5 无 status)
-- 1 IDLE / 0 未填 => 空闲可打;120 BATTLE 等状态默认跳过
-- 只对「已验证过取值」的类型用白名单:怪物/BOSS。
-- 主堡与部队的状态枚举取值没真机验证过,用白名单会把状态值猜错的敌对目标
-- 全部静默剔掉(表现为「视野里明明有敌对主堡/部队却只打怪」),
-- 这两类改为只挡 AOI_BLOCKED_STATUS 里明确不可打的状态。
M.AOI_ATTACKABLE_STATUS = {
    monster = { [0] = true, [1] = true },
    boss    = { [0] = true, [1] = true },
}

-- 明确不可攻击的状态(黑名单,对所有类型生效)
M.AOI_BLOCKED_STATUS = {
    [200] = true,   -- TROOP_END 部队结束
    [300] = true,   -- DISAPPEAR 消失中
}

-- 按类型的额外黑名单。
-- 部队:132 REINFORCE(增援中) / 133 CONSTRUCT / 134 DEFEND / 135 DESTROY / 136 MONTAGE
-- 这几种都是「挂在建筑上」的部队,不是野外的可拦截目标。
-- 真机复现过:拿 status=132 的部队当目标,服务器回 addTroop err=0,
-- 但自己那支部队会卡成「MARCHING 却没有 path」——位置钉在主堡旁边不动,
-- 之后该账号所有 addTroop 全被拒(575),只能等它自己恢复。
M.AOI_BLOCKED_STATUS_BY_CLASS = {
    troop = {
        [132] = true,   -- REINFORCE 增援中
        [133] = true,   -- CONSTRUCT 修建中
        [134] = true,   -- DEFEND 驻防中
        [135] = true,   -- DESTROY 拆除中
        [136] = true,   -- MONTAGE 拼接中
    },
}

-- 自己的部队「在外面」的状态(其余视为在家/已结束)
M.TROOP_OUT_STATUS = {
    [100] = true,   -- RALLYING 集结中
    [101] = true,   -- RALLY_JOINING
    [102] = true,   -- RALLY_MARCHING
    [110] = true,   -- MARCHING 行军中
    [120] = true,   -- BATTLE 战斗中
    [130] = true,   -- OCCUPY 驻扎中
    [131] = true,   -- COLLECT 采集中
    [132] = true,   -- REINFORCE 增援中
    [134] = true,   -- DEFEND 驻防中
    [140] = true,   -- BACK_CASTLE 回城中
}

-- 「该在走却没路径」= 卡住的部队(Python troop_check 里 check path failed 那一条)
M.TROOP_MOVING_STATUS = {
    [110] = true,   -- MARCHING
    [140] = true,   -- BACK_CASTLE
    [101] = true,   -- RALLY_JOINING
}

-- 「已经打完了」的状态:驻扎在目标点 / 原地采集。
-- 部队打完不会自动回城,会一直占着编队,这时才允许用「原地不动」推断它结束了。
M.TROOP_ENDED_STATUS = {
    [130] = true,   -- OCCUPY 驻扎
    [131] = true,   -- COLLECT 采集
    [200] = true,   -- TROOP_END
}

----------------------------------------------------------------------
-- 三、场景相关错误码(取自 localData/errDef.py GameErrIds)
----------------------------------------------------------------------
M.ERR = {
    SUCCESS             = 0,
    NOT_FOUND           = 19,   -- 未找到
    STATUS_ERROR        = 24,   -- 状态错误
    USING               = 30,   -- 使用中
    CONDITION_NOT_MET   = 31,   -- 条件不满足
    TROOP_MAX_QUEUE     = 502,  -- 超过最大行军数量
    TROOP_MAX_CAPACITY  = 506,  -- 超过最大带兵数
    STATION_MAX_TROOP   = 508,  -- 驻防人数已满
    PLACE_OBJ_FAIL      = 510,  -- 无法放置对象
    NO_OBJ              = 511,  -- 目标不存在
    LOWER_CASTLE_LV     = 513,  -- 城堡等级太低
    HAS_START_RALLY     = 517,  -- 同一目标仅允许发起一个集结
    IN_RALLY            = 519,  -- 集结中
    NOT_RALLYING        = 524,  -- 不在集结等待
    HAS_JOIN_RALLY      = 526,  -- 已有部队加入集结
    CAN_NOT_FIND_OBJ    = 532,  -- 搜索不到合适目标
    PLACE_CASTLE_FAIL   = 541,  -- 无法放置城堡
    NOT_ENTER_SCENE     = 552,  -- 未进入场景
    TROOP_ARRIVED       = 553,  -- 部队已到达目的地
    -- 真机观测(未在本项目错误码表里):自己的部队还没回城时,任何 addTroop 都被拒。
    -- 同账号连跑第二次最容易撞上:上一次出征的部队还在外,服务器拒绝这次派兵。
    TROOP_BUSY_575      = 575,
}

-- 常见的「可忽略」错误码:与 Python 各协议 ignoreErrs 参数对齐,
-- 上层记录用时据此区分「业务预期内失败」与「真实异常」
M.IGNORE_ERRS = {
    NOT_FOUND         = true,
    STATUS_ERROR      = true,
    TROOP_ARRIVED     = true,
    NO_OBJ            = true,
    USING             = true,
    CONDITION_NOT_MET = true,
    CAN_NOT_FIND_OBJ  = true,
    TROOP_MAX_QUEUE   = true,
    TROOP_MAX_CAPACITY = true,
    STATION_MAX_TROOP = true,
    HAS_START_RALLY   = true,
    HAS_JOIN_RALLY    = true,
    NOT_RALLYING      = true,
    PLACE_OBJ_FAIL    = true,
    PLACE_CASTLE_FAIL = true,
    IN_RALLY          = true,
    LOWER_CASTLE_LV   = true,
}

----------------------------------------------------------------------
-- 四、资源点与怪等级配置
----------------------------------------------------------------------

-- 资源类型 -> {小资源点配置id, 大资源点配置id}
M.RES_OBJ_ID_DEF = {
    [1001] = { 30001, 30003 },
    -- [1002] = { 30015, 30018 },
    -- [1003] = { 30025, 30028 },
    -- [1004] = { 30035, 30038 },
}

-- 资源点配置id速查:30001农场 30011伐木场 30021岩石矿 30031金币矿
M.RES_CFG = {
    FARM  = 30001,
    WOOD  = 30011,
    STONE = 30021,
    GOLD  = 30031,
    DEFAULT = 30003,
}

-- 服务器开服天数 -> 当前开放的普通怪最高等级(对应 Python SERVER_MAX_MONSTER)
M.SERVER_MAX_MONSTER = {
    [1]   = 11,
    [2]   = 12,
    [3]   = 13,
    [4]   = 14,
    [6]   = 15,
    [8]   = 16,
    [9]   = 16,
    [10]  = 17,
    [12]  = 18,
    [14]  = 19,
    [16]  = 20,
    [19]  = 20,
    [20]  = 21,
    [30]  = 22,
    [32]  = 22,
    [35]  = 23,
    [45]  = 24,
    [60]  = 25,
    [80]  = 26,
    [105] = 27,
    [135] = 28,
    [170] = 29,
    [210] = 30,
}

-- 普通怪/BOSS 配置id 基数:1 级怪 = 10001,1 级BOSS = 20001
M.MONSTER_CFG_BASE = 10001
M.BOSS_CFG_BASE    = 20001

----------------------------------------------------------------------
-- 五、默认参数(原 Python 散落在 SceneTask.__init__ / 方法默认值中)
----------------------------------------------------------------------
M.DEFAULT = {
    monster_lv          = 1,                    -- 默认打怪等级
    boss_obj_id         = 20001,                -- 一级 BOSS 配置 id
    res_obj_id          = 30003,                -- 默认资源点配置 id
    castle_build_id     = 100,                  -- 主堡 buildCfgId
    castle_lv_min       = 5,                    -- 允许出征的主堡最低等级
    aoi_x               = 600,                  -- setAoiPos 兜底坐标
    aoi_y               = 600,

    speed_up_item       = 230004,               -- 部队加速道具
    move_item           = 240005,               -- 定点迁城道具
    speed_up_loop       = 5,                    -- 单次加速连续包数(仅供参考,由任务重复驱动)

    rally_index         = 1,                    -- 集结准备时间索引
    auto_rally_boss     = { 5 },                -- 自动集结勾选的怪物 id
    alliance_build_target_id = 5463518165141815296,  -- 联盟战争目标建筑

    move_center_x       = 675,                  -- 迁城中心默认 X
    move_center_y       = 221,                  -- 迁城中心默认 Y
    move_range          = 30,                   -- 迁城随机半径
    move_times          = 20,                   -- 迁城重试次数

    max_res_troop       = 2,                    -- 采集队列上限(日常)
    max_res_troop_day   = 4,                    -- 采集队列上限(日常任务)
    res_count_small     = 500000,               -- 小于该值优先小资源点

    hero_count          = 5,                    -- 出征携带英雄数
    army_kind           = 3,                    -- 出征兵种数(各兵种三等分带兵)

    -- 带兵上限:优先取属性表 sync_data.attributes[attr],取不到才用下面的默认值。
    -- 487 = 客户端面板上的「带兵上限」(22 级主堡实测 4000+,8 万兵力远大于它),
    -- 早期这里填 0 = 不启用属性表,导致每次出征都按 capacity_battle=1500 算,
    -- 三兵种均分后再减 5 → 真机稳定带 495 个兵,与玩家实际带兵数完全不符。
    -- 想临时覆盖:set WRK_ARMY_CAPACITY=<数量>;填 0 可退回默认值。
    capacity_battle     = 1500,
    capacity_res        = 1000,
    attr_capacity_battle = 487,
    attr_capacity_res    = 487,

    -- 兜底出征兵种:与 Python addTroop_monster 一致(230011 x 500)
    -- 注意形状:c2s 的 army 是 `*ComArmyIdAndNum()`(sproto map 形态),
    -- Lua 侧必须写成 [兵种id] = 数量,不能写成 {{id=..,num=..}}
    fallback_army       = { [230011] = 500 },

    check_interval_time = 300,                  -- 部队校验间隔(秒)
    wait_next_day       = 86400,                -- 触达服务器等级上限时的等待时长(秒)

    -- 攻击模式缺省值(最终兜底;正常走 config.attack_mode / WRK_ATTACK_MODE)
    attack_mode         = "find",               -- "find" = findSceneObj 服务器搜索
                                                -- "aoi"  = 视野内按类型权重选靶

    ------------------------------------------------------------------
    -- AOI 视野选目标(setAoiPos -> syncAoiUpdateData -> 选靶 -> addTroop)
    ------------------------------------------------------------------
    aoi_lod              = 1,      -- setAoiPos.lod
    aoi_send_pos         = "auto", -- setAoiPos 是否带真实视角坐标:
                                   --   "auto"  视角=主堡时按 Python 原样发 0/0,巡逻到别处才发真实坐标
                                   --   "always" 始终发真实坐标 / "never" 始终发 0/0
    aoi_pos_scale        = 1,      -- 真实坐标发送前乘的系数(服务器若按像素计,设 100)
    aoi_radius           = 0,      -- 目标筛选半径(格),0 = 不限(只用服务器视野)
    aoi_refresh_timeout  = 8,      -- setAoiPos 后等 syncAoiUpdateData.isEnd 的超时(秒)
    aoi_max_timeout      = 3,      -- 连续超时次数达到后判定 AOI 不可用,回退 findSceneObj
    aoi_attack_cooldown  = 60,     -- 同一目标重复派兵的冷却(秒)
    aoi_scan_radius      = 6,      -- 巡逻换点时在基准点附近的随机抖动半径
    aoi_skip_rallied     = true,   -- 跳过已有集结在打的怪(beRalliedCount > 0)
    aoi_skip_garrison    = true,   -- 跳过「城内驻军」:贴着自己/别人主堡的 troop 不能直接打,
                                   -- 打过去服务器只会让部队在旁边驻扎(status=130)不开战,
                                   -- 要打玩家就打主堡本身(主堡不动,到达即开战)
    aoi_garrison_range   = 3,      -- 部队离最近主堡多近算「城内驻军」(格)
    aoi_min_dist         = 0,      -- 太近的目标不选(格);0 = 不限制。
                                   -- 联调时打开(Driver 默认 5):贴脸目标无法用「行军」验证,
                                   -- 服务器对贴脸目标还常直接回 err(507 之类)
    troop_busy_check     = true,   -- 派兵前检查自己的部队是否还在外(ComTroop.moving/inBattle):
                                   -- 还在外时再发 addTroop,服务器会拒(575)或沿用原部队回 err=0,
                                   -- 目标不会改,表现为「部队停在主堡不动」
    troop_busy_wait      = 20,     -- 只拿到 575(看不到部队对象)时先盲等多少秒再重试派兵
    troop_busy_max       = 300,    -- 「编队有部队在外」的记录最长信多久(秒):超时且视野里
                                   -- 也看不到这支部队,就认为回城推送丢了,清记录放行
    troop_stuck_secs     = 15,     -- 视野里的部队「坐标这么久没变」的观察阈值(还需满足下面两条之一
                                   -- 才判定为卡死,单凭「不动」不足以定罪 —— 见下)
    troop_stuck_near_range = 3,    -- 卡死判定①「离家僵尸」:坐标离自己主堡这么近且不动,
                                   -- 就是「该出发却没出发」的那支部队
    troop_stuck_far_secs = 90,     -- 卡死判定②「打完不回城」:远处且状态已是驻扎/采集,
                                   -- 停这么久仍不回家才算结束(必须远大于「到达+开打」的耗时)
    troop_home_range     = 3,      -- 部队坐标离自己主堡多近算「已经回到家」(格)。
                                   -- 真机里主堡旁的驻军/回城部队落在 2.1~2.9 格,
                                   -- 用 1.5 会把它们一直当成「在外」,闸门永远不放行
    troop_home_secs      = 10,     -- 且在同一位置停留多久才算真的到家(秒):
                                   -- 刚派出去的部队坐标也贴着主堡,必须靠时间区分
    troop_arrive_range   = 2.5,    -- 部队坐标离目标多近算「已经抵达目标」(格):
                                   -- 联调用它区分「到达后不开打」和「压根没出发」
    troop_lock_range     = 6,      -- 部队进入目标这么多格内仍没开战,就补一发
                                   -- setTroopTarget(targetId) 把攻击目标锁死
    aoi_type_weights     = {       -- 未指定固定类型时的类型权重(0 = 不选该类型)
                                   -- 按「类型组」加权:先按权重抽类型,再在该类型内均匀随机
                                   -- 当前配比 部队:主堡:怪 = 5:4:1
        troop   = 5,               -- 玩家部队
        castle  = 4,               -- 玩家主堡
        monster = 1,               -- 普通怪
        boss    = 1,               -- BOSS(归在「怪物」一类;想让它更重/不选就单独调这里)
        res     = 0,               -- 资源点(默认不攻击)
    },
}

----------------------------------------------------------------------
-- 攻击模式开关(全局唯一入口,压测与单账号联调共用)
--
--   "find" = findSceneObj 服务器搜索:只能搜怪(引擎只认 objType),看不到
--            敌对主堡/部队,也不会发 setAoiPos 刷视野。
--   "aoi"  = 先 setAoiPos 刷视野,等 syncAoiUpdateData,再在视野内按类型/
--            权重选目标(怪/主堡/敌对部队)出征。
--
-- 想换模式只改一处:wrk_tcp/config.lua 的 attack_mode,或临时给一个环境变量
-- WRK_ATTACK_MODE=find|aoi(优先级更高,单次运行生效,不用改文件)。
----------------------------------------------------------------------
M.ATTACK_MODE = { FIND = "find", AOI = "aoi" }

local function norm_attack_mode(v)
    if type(v) ~= "string" then return nil end
    local s = string.lower(v)
    if s == M.ATTACK_MODE.FIND or s == M.ATTACK_MODE.AOI then return s end
    return nil
end

local cfg_mode, cfg_read = nil, false

-- 读 wrk_tcp/config.lua 的 attack_mode。
-- 用 pcall + 只读一次:离线单测/独立加载 scene_def 时读不到 config 也不能报错。
local function mode_from_config()
    if cfg_read then return cfg_mode end
    cfg_read = true
    local ok, cfg = pcall(require, "config")
    if ok and type(cfg) == "table" then
        cfg_mode = norm_attack_mode(cfg.attack_mode)
    end
    return cfg_mode
end

-- 解析当前生效的攻击模式。优先级(先命中先用):
--   1) 显式入参 mode        —— 函数 opts.attack_mode / xlsx 用例 attackMode
--   2) 环境变量 WRK_ATTACK_MODE
--   3) 环境变量 WRK_TEST_MODE(旧变量,单账号联调用,保留兼容)
--   4) wrk_tcp/config.lua 的 attack_mode
--   5) fallback 参数,最后退 M.DEFAULT.attack_mode
-- 返回值:mode, source(source 用于日志说明「这个模式是谁定的」,便于排障)
function M.resolve_attack_mode(mode, fallback)
    local m = norm_attack_mode(mode)
    if m then return m, "入参" end

    m = norm_attack_mode(os.getenv("WRK_ATTACK_MODE"))
    if m then return m, "WRK_ATTACK_MODE" end

    m = norm_attack_mode(os.getenv("WRK_TEST_MODE"))
    if m then return m, "WRK_TEST_MODE" end

    m = mode_from_config()
    if m then return m, "config.attack_mode" end

    return norm_attack_mode(fallback) or M.DEFAULT.attack_mode or M.ATTACK_MODE.FIND, "缺省"
end

-- AOI 巡逻换点偏移列表:以主堡为基准,依次挪动视角寻找有目标的区域
-- 第 1 个是主堡本身(0,0),后续按环状外扩;用完一轮后回到起点循环
M.aoi_scan_offset_list = {
    {   0,   0 },
    {  35,   0 },
    { -35,   0 },
    {   0,  35 },
    {   0, -35 },
    {  35,  35 },
    { -35,  35 },
    {  35, -35 },
    { -35, -35 },
    {   70,  0 },
    { -70,   0 },
    {   0,  70 },
    {   0, -70 },
}

-- 资源类型列表(供随机挑选,避免每次现算)
M.res_type_keys = {}
for k in pairs(M.RES_OBJ_ID_DEF) do
    M.res_type_keys[#M.res_type_keys + 1] = k
end
table.sort(M.res_type_keys)

-- 服务器等级上限表的天数键,按降序预排(供从高到低命中)
M.server_max_monster_keys = {}
for k in pairs(M.SERVER_MAX_MONSTER) do
    M.server_max_monster_keys[#M.server_max_monster_keys + 1] = k
end
table.sort(M.server_max_monster_keys, function(a, b) return a > b end)

----------------------------------------------------------------------
-- 六、无副作用取值助手
----------------------------------------------------------------------

-- 从坐标组随机取一个点,返回 x, y
function M.pick_pos(list)
    if type(list) ~= "table" or #list == 0 then return nil, nil end
    local p = list[math.random(1, #list)]
    return p[1], p[2]
end

-- 随机取一个资源类型(1001 等)
function M.pick_res_type()
    local keys = M.res_type_keys
    if #keys == 0 then return nil end
    return keys[math.random(1, #keys)]
end

-- 按场景配置 id 取迁城点组
function M.get_move_pos_by_scene(scene_cfg_id)
    return M.move_pos_dict[scene_cfg_id]
end

-- 按场景配置 id 取联盟要塞 id
function M.get_alliance_target_by_scene(scene_cfg_id)
    local list = M.allianct_target_dic[scene_cfg_id]
    return list and list[1] or nil
end

-- 判断错误码是否属于「可忽略」集合
function M.is_ignore_err(err_code)
    return M.IGNORE_ERRS[err_code] == true
end

return M
