-- 领地竞赛活动 9271 ~ 9300
local activityMapBuildProto = {}

activityMapBuildProto.struct = [[
    .ComActivityMapBuildAttackOccupyHold {
        mapBuildCfgId 0: integer
    }

    .ComActivityMapBuild {
        actId 0: integer     # 活动id
        round 1: uint32      # 轮次
        state 2: uint32

        attackOccupyHold 3 : *ComActivityMapBuildAttackOccupyHold(mapBuildCfgId) # 攻击据点
    }

    .ComSyncActivityMapBuild {
        news 0: *ComActivityMapBuild(actId)
        changes 1: *ComActivityMapBuild(actId)
        removes 2: *uint32
    }
]]

activityMapBuildProto.c2s = activityMapBuildProto.struct .. [[
    reqActMapBuildUnlockTaskReward 9271 { # 领取解锁任务奖励
        request {
            actId 0: uint32
            taskId 1: uint32
        }
        response {
            ress 0: *ComRes
        }
    }

    reqActMapBuildAllianceScore 9272 {    # 获得联盟当前积分
        request {
            actId 0: uint32
            aid 1: uint32
        }
        response {
            score 0: integer
        }
    }
]]

activityMapBuildProto.s2c = activityMapBuildProto.struct .. [[
]]

return activityMapBuildProto
