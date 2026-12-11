-- 联盟任务 9241 ~ 9270
local activityAllianceTaskProto = {}

activityAllianceTaskProto.struct = [[
    .ComActAlliancePersonalTaskPool { # 联盟力量活动个人任务池
        idx 0: integer                # 任务格子索引
        refreshGroup 1: integer
        days 2: integer
        dayTaskLimit 3: boolean

        id 4: integer
        accept 5: boolean
        expireTimestamp 6: integer

        nextRefreshTimestamp 7: integer
    }

    .ComActAllianceAllianceTaskPool { # 联盟力量活动公共任务池
        idx 0: integer
        days 1: integer

        cfgId 2: integer              # alliancePowerTaskTeam 表的 id
        acceptUid 3: integer
        expireTimestamp 4: integer

        nextRefreshTimestamp 5: integer
    }

    .ComActAllianceTask {        # 联盟力量活动信息
        actId 0: integer         # 活动id
        round 1: integer         # 轮次
        state 2: integer
        isOver 3: boolean
        actCfgId 4: integer

        aid 5: integer              # 参与本轮活动的联盟id
        score 6: integer            # 获得的积分
        acceptTaskCount 7: integer  # 剩余接取的联盟公共任务数量
        dayBuyTaskTimes 8: integer  # 每日购买额外接取任务权限的次数
        refreshTaskCdEnd 9: integer # 可以手动刷新任务的cd时间戳

        stageRewardFlag 10: *ComIntInt() # 积分个人奖励领奖标志

        personalTaskPool 11: *ComActAlliancePersonalTaskPool(idx) # 个人任务池
        allianceTaskPool 12: *ComActAllianceAllianceTaskPool(idx) # 公共任务池，idx对应数据nil的表示本日联盟任务全部刷新完了
        allianceRefreshTaskCdEnd 13: integer # 联盟手动刷新任务的cd时间戳
        allianceScore 14: integer # 联盟积分

        allianceStageRewardFlag 15: *ComIntInt() # 联盟积分个人奖励领奖标志
    }

    .ComSyncActAllianceTask {
        news 0: *ComActAllianceTask(actId)
        changes 1: *ComActAllianceTask(actId)
        removes 2: *integer
    }

    .ComActAllianceTaskJoinAids { # 参与活动的联盟的id信息
        actId 0: integer
        aids 1: *ComIntInt()      # key 是联盟id
    }

    .ComSyncActAllianceTaskJoinAids { # 同步参与活动的联盟的id信息
        news 0: *ComActAllianceTaskJoinAids(actId)
        changes 1: *ComActAllianceTaskJoinAids(actId)
        removes 2: *integer
    }
]]

activityAllianceTaskProto.c2s = activityAllianceTaskProto.struct .. [[
    acceptAlliancePersonalTask 9241 {   # 接取个人任务
        request {
            actId 0: uint32             # 活动id
            idx 1 : uint32
        }
        response {
        }
    }

    acceptAlliancePublicTask 9242 {     # 接取联盟公共任务
        request {
            actId 0: uint32             # 活动id
            idx 1 : uint32
        }
        response {
        }
    }

    gainAlliancePersonalTaskReward 9243 { # 领取个人任务奖励
        request {
            actId 0: uint32               # 活动id
            idx 1 : uint32
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    gainAlliancePublicTaskReward 9244 {   # 领取联盟公共任务奖励
        request {
            actId 0: uint32               # 活动id
            idx 1 : uint32
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    giveupAlliancePersonalTask 9245 {     # 放弃接取中的个人任务
        request {
            actId 0: uint32               # 活动id
        }
        response {
        }
    }

    giveupAlliancePublicTask 9246 {       # 放弃接取中的联盟公共任务
        request {
            actId 0: uint32               # 活动id
        }
        response {
        }
    }

    refreshAlliancePersonalTask 9247 {         # 刷新个人任务
        request {
            actId 0: uint32                    # 活动id
            idx 1 : uint32
        }
        response {
        }
    }

    refreshAlliancePublicTask 9248 {      # 刷新联盟公共任务
        request {
            actId 0: uint32               # 活动id
            idxs 1 : *ComUint32Uint32()   # key 是要联盟公共任务idx，为空表示刷新所有联盟公共任务
        }
        response {
        }
    }

    buyAllianceTaskTimes 9249 {           # 购买额外接取任务权限
        request {
            actId 0: uint32               # 活动id
        }
        response {
        }
    }

    gainAllianceTaskStageReward 9250 {    # 领取积分个人奖励
        request {
            actId 0: uint32               # 活动id
            cfgId 1 : uint32
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    gainAllianceTaskAllStageReward 9251 { # 领取全部积分个人奖励
        request {
            actId 0: uint32               # 活动id
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    getAllianceTaskAllBonusReward 9252 {  # 获取全部积分个人额外奖励
        request {
            actId 0: uint32               # 活动id
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    gainAllianceTaskAllianceStageReward 9253 {    # 领取联盟积分奖励
        request {
            actId 0: uint32                       # 活动id
            cfgId 1 : uint32
        }
        response {
            ress 0: *ComRes                       # 获得的奖励
        }
    }

    gainAllianceTaskAllianceAllStageReward 9254 { # 领取全部联盟积分奖励
        request {
            actId 0: uint32               # 活动id
        }
        response {
            ress 0: *ComRes               # 获得的奖励
        }
    }

    clearAlliancePersonalTaskCd 9255 {         # 清除手动刷新个人任务cd
        request {
            actId 0: uint32                    # 活动id
            resExchanges 1: *ComUint32Uint32() # 资源兑换(资源兑换配置id->兑换数量)
        }
        response {
        }
    }
]]

activityAllianceTaskProto.s2c = activityAllianceTaskProto.struct .. [[
]]

return activityAllianceTaskProto
