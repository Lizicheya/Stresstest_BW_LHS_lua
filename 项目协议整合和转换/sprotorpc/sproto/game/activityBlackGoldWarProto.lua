-- 黑金战场 9001 ～ 9050
local activityBlackGoldWarProto = {}

activityBlackGoldWarProto.struct = [[
    .ComActivityBlackGoldWarRankPlayer {
        uid 0: integer                                  #玩家id
        nickName 1: string                              #玩家昵称
        headId 2: integer                               #头像
        headFrameId 3: integer                          #头像框
        customHead 4: string                            #自定义头像
        rank 5: integer                                 #排名
        score 6: integer                                #排行值
        abbName 7: string                               #联盟简称
        serverId 8: integer                             #服务器id
        gloryLv 9: integer                              #赛季荣耀等级
        sex 10: integer                                 #性别
        aid 11: integer                                 #联盟id
    }
    
    .BlackGoldWarDungeonInfo {
        aid 0: integer # aid
        fullName 1: string #联盟全称
        abbName 2: string #联盟简称
        flagId 3: uint32 #标志样式
        colorId 4: uint32 #标志颜色
        patternId 5: uint32 #标识图案
        serverId 6: integer #王国id
        teamId 7: integer #小队id
        totalNum 8: integer #进入过战场人数
        totalScore 10: uint64 #当前小队总积分
        firstOccupy 11: uint32 #首次控制建筑
        continuousOccupy 12: uint32 #连续控制建筑
        transport 13: uint32 # 运送稀土合金
        collectResource 14: uint32 # 采集油管
    }
    
    .ComActivityBlackGoldWarParam {
        configId 1: integer # 配置id
    }
    
    .BlackGoldWarVoteInfo {
        uid 1: integer # uid
        headId 2: integer # 头像id
        headFrameId 3: integer # 头像框id
        customHead 4: string # 自定义头像
        nickName 5: string # 昵称
        power 6: integer # 战力
        rank 7: integer # 联盟R1～R5
    }

    .BlackGoldWarCombatantInfo {
        uid 1: integer # uid
        headId 2: integer # 头像id
        headFrameId 3: integer # 头像框id
        customHead 4: string # 自定义头像
        nickName 5: string # 昵称
        score 6: uint64 # 实力分
        rank 7: integer # 联盟R1～R5
        teamId 8: integer # 入选小队id
        voteData 9: *ComIntBool() #投票信息
    }

    .BlackGoldWarTeamInfo {
        teamId 0: uint32 #小队id
        starterUsers 1: *uint32 #首发名单
        subUsers 2: *uint32 #替补名单
        timeId 3: integer # 战场时间id
    }

    .BlackGoldWarBattleInfo {
        aid 0: integer # aid
        fullName 1: string #联盟全称
        abbName 2: string #联盟简称
        flagId 3: uint32 #标志样式
        colorId 4: uint32 #标志颜色
        patternId 5: uint32 #标识图案
        serverId 6: integer #王国id
        teamId 7: integer #小队id
        enterNum 8: integer #当前进入战场人数
        totalNum 9: integer #实际参与战场总人数（战场结束阶段）
        score 10: uint64 #当前小队积分
        maxNum 11: uint32 # 最大可进入人数
    }

    .BlackGoldWarSectionInfo {
        sectionId 1: integer # 场次id
        isOver 2: boolean # 是否结束
        status 3: integer # 0:无 1:等待中 2:战场开启 3:战场结束
        startTs 4: integer # 当前场次开始时间戳
    }

    .BlackGoldWarBattleRecord {
        battles 1: *BlackGoldWarBattleInfo(aid) #对战双方
        winner 2: integer #胜利方aid
        time 3: integer #时间戳
    }
    
    .BlackGoldWardMapInfo {
        aid 1: uint32 # aid 
        teamScore 2: uint64 # 当前队伍积分 
        occupyBuilds 3: *uint32 # 已占领建筑id列表
        totalNum 4: uint32 # 进入过战场的总人数
    }
    
    .BlackGoldWarMainInfo {
        teamId 1: uint32 # 小队id
        mapInfo 2: *BlackGoldWardMapInfo(aid) # 地图信息
    }
    
    .ComActivityBlackGoldWar {
        actId 1: uint32 #活动id
        voteData 2: *ComIntBool() #投票时间段列表 timeId => ture or false
        sections 3: *BlackGoldWarSectionInfo(sectionId) # 场次信息
        teamId2join 4: *ComIntBool() #小队id => 是否参战 true or false
        isJoin 5: boolean # 是否参战
        sceneId 6: integer # 场景id
        enterNum 7: integer # 当前进入战场人数
        lastLogoutTs 8: integer # 上次退出战场时间戳
        isStarter 9: boolean # 是否首发
        isInWar 10: boolean # 是否在战场中
        mapInfo 11: *BlackGoldWardMapInfo(aid) # 地图信息
        selfScore 12: uint64 # 当前个人积分
        teamId2mainInfo 13: *BlackGoldWarMainInfo(teamId) # 小队信息
        param 14: ComActivityBlackGoldWarParam # 活动参数
    }
]]

activityBlackGoldWarProto.c2s = activityBlackGoldWarProto.struct .. [[
    blackGoldWarVote 9001 { #投票
        request {
            actId 1: uint32 #活动id
            voteData 2: *ComIntBool() #投票时间段列表 timeId => ture or false
        }
        response {

        }
    }

    blackGoldWarGetVoteNumList 9002 { #查看各个时间段投票成员数量
        request {
            actId 1: uint32 #活动id
        }
        response {
            voteNumList 1: *uint32
        }
    }

    blackGoldWarGetVoteDetailInfo 9003 { #查看某个时间段投票详情
        request {
            actId 1: uint32 #活动id
            timeId 2: uint32 #时间段id
        }
        response {
            userList 1: *BlackGoldWarVoteInfo(uid)
        }
    }

    blackGoldWarJoinWar 9004 { #申请参战
        request {
            actId 1: uint32 #活动id
            teamId 2: uint32 #小队id
            isJoin 3: boolean #是否参战
        }
        response {
            
        }
    }

    blackGoldWarChangeBattleTime 9005 { # 修改小队战场时间
        request {
            actId 1: uint32 #活动id
            teamId 2: uint32 #小队id
            timeId 3: uint32 #时间段id
        }
        response {
            
        }
    }

    blackGoldWarSubmitBattleUsers 9006 { # 提交小队名单
        request {
            actId 1: uint32 #活动id
            teamId 2: uint32 #小队id
            starterUsers 3: *uint32 #首发名单
            subUsers 4: *uint32 #替补名单
        }
        response {
            
        }
    }

    blackGoldWarGetTeamInfo 9007 { # 查看小队信息
        request {
            actId 1: uint32 #活动id
        }
        response {
            teams 1: *BlackGoldWarTeamInfo(teamId)
            combatants 2: *BlackGoldWarCombatantInfo(uid) #参战人员信息
        }
    }

    blackGoldWarGetBattleInfo 9008 { #查看对战信息
        request {
            actId 1: uint32 #活动id
            teamId 2: uint32 #小队id
        }
        response {
            battles 1: *BlackGoldWarBattleInfo(aid)
            isBye 2: boolean # 是否轮空
            beginTime 3: integer # 战斗开始时间
            isOver 4: boolean # 是否结束
            isWin 5: boolean # 是否胜利
            
        }
    }

    blackGoldWarGetBattleRecord 9009 { #获取历史战绩
        request {
            actId 1: uint32 #活动id
        }
        response {
            winCount 1: integer # 胜利场次
            failCount 2: integer # 失败场次
            records 3: *BlackGoldWarBattleRecord #战斗记录列表
        }
    }

    blackGoldWarGetRanking 9010 { #获取场内排名
        request {
            actId 1: uint32 #活动id
        }
        response {
            list 1: *ComActivityBlackGoldWarRankPlayer
        }
    }

    blackGoldWarGetDungeonInfo 9011 { #获取战场情况
        request {
            actId 1: uint32 #活动id
        }
        response {
            dungeonInfo 1: *BlackGoldWarDungeonInfo(aid)
        }
    }

]]

activityBlackGoldWarProto.s2c = activityBlackGoldWarProto.struct .. [[

]]

return activityBlackGoldWarProto