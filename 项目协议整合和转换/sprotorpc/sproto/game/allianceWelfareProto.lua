--联盟福利 9301 ~ 9310
local allianceWelfareProto = {}

allianceWelfareProto.struct = [[
    .ComAllianceWelfare {
        isActive 0: boolean #是否活跃
        activeNum 1: integer #活跃人数
        checkNum 2: integer #签到次数
        lastCheckTs 3: integer #上次签到时间
        curMonth 4: integer #当前月份
        groupId 5: integer # allianceManagementBenefits.groupId
    }
]]

allianceWelfareProto.c2s = allianceWelfareProto.struct .. [[
    allianceWelfareSignUp 9301 { # 联盟福利签到
        request {
            
        }
        response {
            ress 0: *ComRes
        }
    }
]]

allianceWelfareProto.s2c = allianceWelfareProto.struct .. [[
    
]]



return allianceWelfareProto