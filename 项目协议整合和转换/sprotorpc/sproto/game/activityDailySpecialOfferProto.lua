-- 每日特惠活动 9341 ~ 9350
local activityDailySpecialOfferProto = {}

activityDailySpecialOfferProto.struct = [[
    .ComDailySpecialOfferParam {
        groupId 0 : integer # 活动组 id
    }
    
    .ComActivityDailySpecialOffer {
        actId 0 : integer # 活动 id
        param 1: ComDailySpecialOfferParam # 活动参数
    }
]]

activityDailySpecialOfferProto.c2s = activityDailySpecialOfferProto.struct .. [[
]]

activityDailySpecialOfferProto.s2c = activityDailySpecialOfferProto.struct .. [[
]]

return activityDailySpecialOfferProto