-- IM 聊天模块 9341~9400
local imProto = {}

imProto.struct = [[
    .ComImPlayerExtra {                    # imUser.extra，字段随项目适配层，见 7
        allianceAlias 0: string            # 联盟简称
        allianceRank 1: integer            # 联盟阶级（仅联盟频道显示）
        titleId 2: integer                 # 玩家称号
        officialId 3: integer              # 王国官职
    }

    .ComImBlock {                          # 别的玩家资料里的黑名单项，只有被拉黑者 uid（拉黑时间只在服务端保存）
        uid 0: integer
    }

    .ComImPlayer {                         # 发送者资料（imUser）
        uid 0: integer
        name 1: string                     # 昵称
        avatar 2: string                   # 头像
        avatarFrameId 3: string            # 头像框
        gender 4: integer                  # 性别：1 男 / 2 女，未设置时没有
        level 5: integer                   # 城堡等级
        vip 6: integer                     # VIP 等级（vipCtrl 的 vipLv，原始值，不论是否在有效期内）；是否有效由客户端用 vipExpireTime 判断
        language 7: string                 # 语种
        serverId 8: integer                # 王国 ID（客户端仅在非同王国时显示）
        extra 9: ComImPlayerExtra
        blocks 10: *ComImBlock             # 该玩家的黑名单，客户端据此判断消息可见性（我自己的黑名单走 syncImUser）
        power 11: integer                  # 战力（agent 在战力变化后合并 30 秒同步，不是实时值）
        online 12: boolean                 # 是否在线（在线租约，到期视为离线；取好友列表时的值，不实时更新）
        vipExpireTime 13: integer          # VIP 到期时间戳，秒（vipCtrl 的 expiredTS）；大于当前时间才在有效期内，0 表示从未激活
    }

    .ComImFriend {                         # 好友列表里的一项，展示资料在 players 里
        friendUid 0: integer               # 好友的 uid（与存储 imFriend 的字段同名）
        createTime 1: integer              # 成为好友的时间
    }

    .ComImFriendApply {                    # 收到的好友申请
        fromUid 0: integer                 # 申请人
        createTime 1: integer
        expireAt 2: integer                # 过期时间，过期的申请读取时被忽略并清理
    }

    .ComImFriendSettings {                 # 好友聊天设置（我自己的），保存后立即生效；不在 ComImPlayer 里，别的玩家看不到
        peerMinLevel 0: integer            # 与我私聊所需城堡等级，1~30，默认值待策划（服务端 1、客户端 8）
        applyMinLevel 1: integer           # 向我申请好友所需城堡等级，1~30，默认 1
        onlyFriendInvite 2: boolean        # 仅好友可向我发起群聊，默认否
        onlyFriendPeer 3: boolean          # 仅好友可与我私聊，默认否
    }

    .ComImBan {                            # 禁言的一项（我自己的），库里 imUser.bans[scope] 就是这个结构，时间是秒
        scope 0: integer                   # 禁言范围：0 全部频道，其余是频道类型（ImChannelTypeEnum），同一范围只有一项
        startTime 1: integer               # 开始时间；还没到开始时间时不限制发言
        endTime 2: integer                 # 到期时间；到期后自动失效，不再推送
    }

    .ComImFriendSearchResult {             # 搜索结果的一项
        uid 0: integer
        isFriend 1: boolean                # 已经是好友
    }

    .ComImRange {                          # 频道当前保留的消息范围
        min 0: integer                     # 最小 seq；空频道 min = max + 1
        max 1: integer                     # 最大 seq
    }

    .ComImPoll {                           # 投票公告的信封字段
        optionCount 0: integer
        multi 1: boolean                   # 多选
        anonymous 2: boolean               # 匿名
        endAt 3: integer                   # 投票结束时间
    }

    .ComImReply {                          # 回复：被引用消息在回复发出时的完整快照，之后原消息怎样都不影响
        seq 0: integer                     # 被引用消息 seq，原消息还在时用来定位
        senderUid 1: integer
        senderName 2: string               # 快照时的名字
        msgType 3: integer                 # 消息类型，取值同 ComImMsg.msgType
        text 4: string                     # 被引用的文字（含文字表情编码、[@名字]），已做屏蔽字替换
        createTime 5: integer
    }

    .ComImText {                           # msgType = 1（文本）
        text 0: string                     # 文字，含文字表情编码 #[01011] 与 [@玩家名字]、[@所有人] 标记
        reply 1: ComImReply                # 回复时才有
    }

    .ComImEmoji {                          # msgType = 2（特殊表情）：单独发送
        emojiId 0: integer
    }

    .ComImNoticeVote {                     # msgType = 7（投票公告）
        title 0: string
        options 1: *string
    }

    .ComImRedPacket {                      # msgType = 8（联盟红包卡片）：红包的引用，状态与领取走联盟红包协议（8431~8433、syncAllianceInfo.allianceChatBonusList）
        chatBonusId 0: integer             # 红包 id，同 allianceChatBonusList 的 id、8431~8433 的 chatBonusId
        cfgId 1: integer                   # 红包配置 id
        expireTime 2: integer              # 过期时间戳，秒；发送者是消息的 senderUid
    }

    # 以下是系统消息的分享结构：每种分享一个结构，字段强类型；ComImShare 按 shareType 只会有一个结构有值。
    # shareType 取值是 MsgShareStyleId（分享样式 id，和老 IM 一致）

    .ComShareAllianceNotice {              # shareType = 1：联盟公告修改
        uid 0: integer                     # 修改者
        text 1: string                     # 新的公告文本
    }

    .ComShareAltar {                       # shareType = 21：联盟神兽（腐沼巫后）试炼开启
        x 0: integer
        y 1: integer
        uid 2: integer                     # 开启者
        name 3: string
    }

    .ComShareBlockMine {                   # shareType = 25：联盟积木矿放置
        x 0: integer
        y 1: integer
    }

    .ComShareBlockMineComplete {           # shareType = 26：联盟积木矿建造完成
        x 0: integer
        y 1: integer
    }

    .ComShareAllianceJoin {                # shareType = 28：玩家加入联盟
        uid 0: integer
        name 1: string                     # 加入者昵称
        level 2: integer                   # 加入者的主堡等级
    }

    .ComShareAllianceQuit {                # shareType = 29：玩家离开联盟
        uid 0: integer
        name 1: string                     # 离开者昵称
        level 2: integer                   # 离开者的主堡等级
    }

    .ComShareBuildAttacked {               # shareType = 10001：联盟建筑被攻击
        x 0: integer
        y 1: integer
        buildId 2: integer                 # 联盟建筑配置 id
        abbName 3: string                  # 攻击方联盟简称
        nickName 4: string                 # 攻击方昵称
        count 5: integer                   # 合并窗口内合并的次数，只有汇总消息有
    }

    .ComShareBuildInvestigated {           # shareType = 10002：联盟建筑被侦查
        x 0: integer
        y 1: integer
        buildId 2: integer
        abbName 3: string                  # 侦查方联盟简称
        nickName 4: string                 # 侦查方昵称
    }

    .ComShareBuildBuilding {               # shareType = 10003：联盟建筑开始建造
        x 0: integer
        y 1: integer
        buildId 2: integer
    }

    .ComShareBuildMove {                   # shareType = 10004：联盟中心建筑搬迁
        x 0: integer
        y 1: integer
    }

    .ComShareAllianceRankChange {          # shareType = 11001：联盟成员阶级变化（盟主变化不发这条，见 11002）
        uid 0: integer
        name 1: string                     # 昵称
        rank 2: integer                    # 新阶级
        oldRank 3: integer                 # 原阶级
        operUid 4: integer                 # 操作者（提升、调整阶级的人）
        operName 5: string
    }

    .ComShareAllianceLeaderChange {        # shareType = 11002：联盟盟主变更
        uid 0: integer                     # 新盟主
        name 1: string
        oldUid 2: integer                  # 原盟主
        oldName 3: string
        headId 4: integer                  # 新盟主的头像
        headFrameId 5: integer             # 新盟主的头像框
        level 6: integer                   # 新盟主的主堡等级
        power 7: integer                   # 新盟主的战力
        abbName 8: string                  # 联盟简称
        flagId 9: integer                  # 联盟旗帜
        colorId 10: integer
        patternId 11: integer
    }

    .ComShareAllianceRename {              # shareType = 11003：联盟改名
        fullName 0: string
        abbName 1: string                  # 简称
    }

    .ComShareGroupCreate {                 # shareType = 11004：群聊创建
        uid 0: integer                     # 群主
        name 1: string                     # 群主昵称
        groupName 2: string
    }

    .ComShareGroupJoin {                   # shareType = 11005：群聊成员加入
        uid 0: integer                     # 加入者
        name 1: string
        operUid 2: integer                 # 邀请者
    }

    .ComShareGroupQuit {                   # shareType = 11006：群聊成员退出
        uid 0: integer
        name 1: string
    }

    .ComShareGroupKick {                   # shareType = 11007：群聊成员被移出
        uid 0: integer                     # 被移出者
        name 1: string
        operUid 2: integer                 # 操作者
    }

    .ComShareAllianceTechLvUp {            # shareType = 11010：联盟科技研究完成
        techId 0: integer
        lv 1: integer                      # 提升到的等级
    }

    .ComShareAllianceOfficial {            # shareType = 11011：成员当选联盟官员
        uid 0: integer
        name 1: string
        position 2: integer                # 联盟官职 id
    }

    .ComShareAllianceTechRecommend {       # shareType = 11012：联盟没有正在推荐的科技（联盟与 R4&R5 频道）
        ratio 0: integer                   # 推荐科技的捐献奖励加成，万分比
    }

    .ComShareAllianceTechDonateMax {       # shareType = 11013：联盟科技捐献达到上限可以研发（联盟与 R4&R5 频道）
        techId 0: integer
    }

    .ComShareAllianceFlagChange {          # shareType = 11014：联盟旗帜更换
        uid 0: integer                     # 更换者
        name 1: string
        flagId 2: integer                  # 新旗帜
        colorId 3: integer
        patternId 4: integer
    }

    .ComShareCastleAttacked {              # shareType = 11015：联盟成员的城堡被攻击进入燃烧状态
        uid 0: integer
        name 1: string
        x 2: integer                       # 城堡坐标
        y 3: integer
    }

    .ComShareTerritoryOccupy {             # shareType = 11016：联盟占领无主领地（世界频道）
        fullName 0: string                 # 占领方联盟名字
        strongholdId 1: integer            # 领地配置 id
        strongholdName 2: string           # 自定义领地名，没有改过名为空
        x 3: integer
        y 4: integer
    }

    .ComShareTerritoryChange {             # shareType = 11017：领地易主（世界频道）
        fullName 0: string                 # 抢夺方联盟名字
        oldFullName 1: string              # 被抢夺方联盟名字
        strongholdId 2: integer
        strongholdName 3: string
        x 4: integer
        y 5: integer
    }

    .ComShareAltarReserve {                # shareType = 11021：联盟神兽（腐沼巫后）预约成功
        uid 0: integer                     # 预约者
        name 1: string
        reserveTime 2: integer             # 预约的开启时间（秒）
        x 3: integer                       # 祭坛坐标
        y 4: integer
    }

    .ComShareLuckyChest {                  # shareType = 11022：特遣宝箱抽中 5000 钻石（世界频道，可点赞）
        uid 0: integer
        name 1: string
        itemCfgId 2: integer               # 抽中的奖励道具
    }

    .ComShareSiegeOpen {                   # shareType = 11023：怪物攻城（狂猎降临）开启（联盟频道），预约时间到或手动开启
        uid 0: integer                     # 开启者
        name 1: string
        difficulty 2: integer              # 难度
    }

    .ComShareSiegeReserve {                # shareType = 11024：怪物攻城（狂猎降临）预约成功（联盟频道）
        uid 0: integer                     # 预约者
        name 1: string
        siegeTime 2: integer               # 预约的开启时间（秒）
        difficulty 3: integer              # 难度
    }

    .ComShareKingWarStart {                # shareType = 11018：王战开启（世界频道）
        round 0: integer
        x 1: integer                       # 王座坐标
        y 2: integer
    }

    # 以下是玩家分享（msgType = 9）的结构，数据由客户端组装，服务端只校验形态与大小，原样存储、下发。
    # 一个结构可以对应多个 shareType；坐标、列表上限见 imDefine.share

    .ComShareAllianceInvite {              # shareType = 24：联盟邀请
        aid 0: integer
        serverId 1: integer
        abbName 2: string                  # 联盟简称
        fullName 3: string
        flagId 4: integer                  # 旗帜
        colorId 5: integer
        patternId 6: integer
        memberNum 7: integer               # 成员数
        announcement 8: string             # 宣传语（对外公告）
        isVerify 9: boolean                # 入盟条件：是否需要审批
        power 10: integer                  # 入盟条件：战力要求
        castleLv 11: integer               # 入盟条件：主堡等级要求
        maxMemberNum 12: integer           # 成员数上限
    }

    .ComShareRally {                       # shareType = 13：集结，只带拼目标名称用的字段，点击直接开集结情报
        objType 0: integer
        buildCfgId 1: integer
        npcCfgId 2: integer
        nickName 3: string
        sceneObjId 4: integer              # 集结的场景对象 id
        abbName 5: string                  # 目标是城堡时的联盟简称
    }

    .ComShareFormation {                   # shareType = 11008：编队
        heroList 0: *ComHero               # 英雄快照
        armyCount 1: integer               # 上阵兵量之和
        honorAttrs 2: *ComIntInt()         # 荣誉殿堂属性 attrId => value
        castleLv 3: integer
    }

    .ComShareMark {                        # shareType = 33：联盟标记（联盟标记界面）/ 23：收藏坐标（收藏界面，联盟标记与个人标记都用）
        posX 0: integer
        posY 1: integer
        objType 2: integer                 # 收藏图标类型（mapCollect.objType）
        textShow 3: string                 # 收藏点文案，联盟标记界面不带
        serverId 4: integer                # 王国 id
    }

    .ComShareCoordinate {                  # shareType = 2~9：沙盘坐标，按场景对象类型取（2 空地 3 中立建筑 4 怪物或暗影任务 5 资源矿 6 联盟矿 7 联盟建筑 8 城堡 9 驻扎部队）
        sceneId 0: integer                 # 场景对象 id，不能为 0
        posX 1: integer
        posY 2: integer
        serverId 3: integer
        buildId 4: integer                 # 场景对象 configId，按样式取 buildId 或 monsterId
        monsterId 5: integer
        nickName 6: string                 # 仅城堡
        abbName 7: string                  # 仅城堡：联盟简称
        objType 8: integer                 # 分享标记（图标类型，同 ComShareMark.objType）
        textShow 9: string                 # 分享文本
    }

    .ComShareShadowAction {                # shareType = 11009：暗影行动
        taskId 0: integer
        posX 1: integer
        posY 2: integer
        serverId 3: integer
        starLv 4: integer                  # 暗影行动星级
    }

    .ComShareTruckEscort {                 # shareType = 32：货车押运
        abbName 0: string
        name 1: string
        cfgId 2: integer
        serverId 3: integer
        posX 4: integer
        posY 5: integer
        sceneObjId 6: integer
        path 7: *ComPath                   # 路线点，按 time 插值算当前位置
        nickName 8: string                 # 玩家名字
        lv 9: integer                      # 货车等级
    }

    .ComShareBeastHuntHelp {               # shareType = 17：异兽追捕帮助
        posX 0: integer
        posY 1: integer
        sceneObjId 2: integer
        npcCfgId 3: integer                # 怪物配置 id，拼"帮我消灭这只XX"的名字
    }

    .ComShareMailReq {                     # 邮件来源的报告：点开时按该邮件拉报告
        labelType 0: integer
        ids 1: *integer                    # mailId
        uid 2: integer
    }

    .ComShareReport {                      # shareType = 10 战报 / 11 侦查报告 / 12 被侦查报告；战报有两种来源二选一：邮件（reqMailData）或冠军对战（actId、uid、recordId、index）
        reqMailData 0: ComShareMailReq
        actId 1: integer
        uid 2: integer                     # 冠军对战：战报记录所属玩家
        recordId 3: integer
        index 4: integer                   # 冠军对战：第几条
        attackName 5: string               # 只用于展示文案的双方名称
        defendName 6: string
        isWin 7: integer                   # 战报结果
        isAttack 8: integer                # 战报：1 进攻方（进攻图标）、0 防守方（防守图标）
        targetType 9: integer              # 对手或侦查目标的场景对象类型（城堡、行军队列、资源矿、建筑、怪物等），按它拼文案
        targetCfgId 10: integer            # 目标的配置 id（怪物 npcCfgId、资源矿、建筑），取名称与等级
        targetAbbName 11: string           # 目标是玩家（城堡、队伍）时的联盟简称
    }

    .ComImShare {                          # msgType = 4 / 5（系统消息）、9（玩家分享）的内容（content.share）：shareType 决定哪个结构有值
        shareType 0: integer               # MsgShareStyleId
        allianceNotice 1: ComShareAllianceNotice
        altar 2: ComShareAltar
        blockMine 3: ComShareBlockMine
        blockMineComplete 4: ComShareBlockMineComplete
        allianceJoin 5: ComShareAllianceJoin
        allianceQuit 6: ComShareAllianceQuit
        buildAttacked 7: ComShareBuildAttacked
        buildInvestigated 8: ComShareBuildInvestigated
        buildBuilding 9: ComShareBuildBuilding
        buildMove 10: ComShareBuildMove
        allianceRankChange 11: ComShareAllianceRankChange
        allianceLeaderChange 12: ComShareAllianceLeaderChange
        allianceRename 13: ComShareAllianceRename
        groupCreate 14: ComShareGroupCreate
        groupJoin 15: ComShareGroupJoin
        groupQuit 16: ComShareGroupQuit
        groupKick 17: ComShareGroupKick
        allianceInvite 18: ComShareAllianceInvite
        rally 19: ComShareRally
        formation 20: ComShareFormation
        mark 21: ComShareMark
        coordinate 22: ComShareCoordinate
        shadowAction 23: ComShareShadowAction
        truckEscort 24: ComShareTruckEscort
        beastHuntHelp 25: ComShareBeastHuntHelp
        report 26: ComShareReport
        allianceTechLvUp 27: ComShareAllianceTechLvUp
        allianceOfficial 28: ComShareAllianceOfficial
        allianceTechRecommend 29: ComShareAllianceTechRecommend
        allianceTechDonateMax 30: ComShareAllianceTechDonateMax
        allianceFlagChange 31: ComShareAllianceFlagChange
        castleAttacked 32: ComShareCastleAttacked
        territoryOccupy 33: ComShareTerritoryOccupy
        territoryChange 34: ComShareTerritoryChange
        kingWarStart 35: ComShareKingWarStart
        altarReserve 38: ComShareAltarReserve
        luckyChest 39: ComShareLuckyChest
        siegeOpen 40: ComShareSiegeOpen
        siegeReserve 41: ComShareSiegeReserve
    }

    .ComImContent {                        # 按 msgType 只会有一个字段
        text 0: ComImText
        emoji 1: ComImEmoji
        noticeText 4: string               # 文本公告：客户端编辑好的内容，对服务器是一段文本，不解析
        noticeVote 5: ComImNoticeVote
        redPacket 6: ComImRedPacket
        share 7: ComImShare                # 系统消息（msgType 4、5）、玩家分享（msgType 9）：结构化的分享
    }

    .ComImMyState {                        # 当前玩家对一条消息的状态，不随消息存储，每次下发时附带
        liked 0: boolean                   # 已点赞
        booed 1: boolean                   # 已倒彩
        choices 2: *integer                # 已投的选项，空表示没投
        faved 3: boolean                   # 已收藏（公告）
    }

    .ComImMsgCounter {                     # 一条消息的计数变化，只带变化的字段，不出现表示不变
        likeCount 0: integer
        booCount 1: integer
        voteCounts 2: *integer
        commentCount 3: integer
        voterCount 4: integer              # 投票公告的参与人数
    }

    .ComImMsg {                            # 频道里的一条消息
        channelId 0: integer
        seq 1: integer
        senderUid 2: integer               # 系统消息为 0
        systemSender 3: string             # 系统消息的发送者标识，如 system_alliance
        msgType 4: integer                 # 1 文本 / 2 特殊表情 / 4 系统消息 / 5 可点赞的系统消息（内容同 4）/ 6 文本公告 / 7 投票公告 / 8 联盟红包卡片 / 9 玩家分享（3 已废弃，原坐标分享由 9 取代）
        content 5: ComImContent            # 已撤回的消息没有 content
        clientMsgId 6: string              # 发送者生成的 UUID（最长 36 字符），用于去重并替换本地待发送状态；仅客户端发送的消息有，服务端生成的消息（系统消息、重新发布、紧急发布）没有
        createTime 7: integer
        recalled 8: boolean
        recallUid 9: integer               # 撤回者，recalled 时才有
        recallTime 10: integer
        likeCount 11: integer
        booCount 12: integer
        mentions 13: *integer              # 被 @ 的 uid
        atAll 14: boolean                  # @ 所有人
        refSeq 15: integer                 # 回复的消息 seq，仅用于定位
        commentCount 16: integer           # 评论数（公告）
        voteCounts 17: *integer            # 各选项得票数（投票公告）
        poll 18: ComImPoll                 # 投票公告的信封字段
        my 19: ComImMyState                # 当前玩家对这条消息的状态，仅拉取、订阅时附带
        voterCount 20: integer             # 参与投票的人数（投票公告；多选时不等于各选项票数之和）
        restricted 21: boolean             # 受限可见标记（公告「仅 R4&R5 可见」），客户端自行显隐，服务端不过滤
    }

    .ComImComment {                        # 公告评论，内嵌在公告之下，不占频道 seq
        cseq 0: integer                    # 评论序号，从 1 开始，按升序
        senderUid 1: integer
        msgType 2: integer                 # 1 文本或 2 特殊表情
        content 3: ComImContent
        refCseq 4: integer                 # 回复的评论 cseq；被引用内容在 content.text.reply
        createTime 5: integer
        mentions 6: *integer               # 被 @ 的 uid，仅文字评论
        atAll 7: boolean                   # @ 所有人，仅联盟 R4、R5 可以
    }

    .ComShowInfo {                         # 会话头像展示用的成员信息
        uid 0: integer
        name 1: string                     # 昵称
        avatar 2: string                   # 头像
        avatarFrameId 3: string            # 头像框
    }

    .ComImUserChannel {                    # 用户级：imMgr 里 userChannels[uid][channelId] 的记录，每个用户各不相同。每次推送都是整条，客户端按 channelId 整条替换。频道级的内容（名称、群主、最后消息）在 ComImChannel，按 channelId 关联；成员由客户端请求 imGetMembers。服务端不存未读数，只给 seq 区间（min、max）和已读位置（readSeq、readAtSeq），未读数由客户端算
        channelId 0: integer
        type 1: integer                    # 频道类型：1 世界 / 2 语言 / 3 联盟 / 4 联盟 R4&R5 / 5 联盟公告 / 6 群组 / 7 私聊 / 8 黑金战场
        readSeq 2: integer                 # 已读到的 seq，只增不减；未读 = max(0, max - max(readSeq, min - 1))
        lastActiveTime 3: integer          # 用户自己的最后活跃时间，不随每条消息推送（推送整条记录时才带当前值）；会话排序用 channel.lastActiveTime，没有时用这个值
        muted 4: boolean                   # 免提醒（私聊、群聊），免提醒时客户端不显示红点（max 照常推送），@ 提示仍然有
        pinned 5: boolean                  # 会话置顶（私聊、群聊）
        pinTime 6: integer                 # 置顶时间
        min 10: integer                    # 频道当前保留的最小 seq（被裁剪掉的消息不在区间内）。频道有新消息或被裁剪时随这条记录推送，和 ComImChannel 的 min 一致
        max 11: integer                    # 频道当前最大 seq，同上
        ats 12: *integer                   # 未读的 @，seq 升序（同一条消息既 @ 自己又 @ 所有人是两项）。每项 = seq * 10 + type，type：1 @ 个人、2 @ 所有人；seq = 项 // 10，类型 = 项 % 10。只含 seq > readAtSeq 的，条数有上限。客户端 @ 数量就是它的长度；被裁剪、确认时减少，撤回不影响
        readAtSeq 13: integer              # @ 已确认到的 seq，只增不减，imAckMention 推进
        peerUid 14: integer                # 对方的 uid，仅私聊（7）有，值因人而异（A 的记录里是 B，B 的记录里是 A），客户端据此取对方资料；其他类型没有。不存库，随记录推送
        showIconInfo 15: *ComShowInfo      # 会话头像展示用的成员信息，仅私聊、群聊有，不存库，随记录推送：私聊是对方 1 项；群聊是按加入顺序的前 4 个成员。成员资料变化、前 4 个成员变化时随记录重推，客户端整条替换
    }

    .ComImChannel {                        # 频道级：imMgr 里频道镜像的内容，同一频道的所有成员完全一样，同一个包写给全部成员。每次推送都是整条，客户端按 channelId 整条替换
        channelId 0: integer
        min 1: integer                     # 频道范围 min
        max 2: integer                     # 频道范围 max
        lastActiveTime 3: integer          # 最后一条消息的时间，只增不减；没有消息为 0
        name 4: string                     # 频道名称，仅 group（6）、private（7）类型有（私聊为空）
        ownerUid 5: integer                # 群主，仅 group 类型有
        lastMsgs 6: *ComImMsg              # 频道最后 3 条消息，seq 升序（会话列表取最后一条，主界面入口显示 3 条）；被撤回的带撤回标记。syncImChannels 里是当前完整的这几条，客户端整体替换；之后的新消息由 syncImChannelMsg 追加
    }

    # 以下是客户端上行的参数结构

    .ComImVoteArg {
        title 0: string                    # 长度上限读配置（常量：投票标题长度上限）
        options 1: *string                 # 2 ~ 10 项，每项长度上限读配置（常量：投票选项长度上限）
        multi 2: boolean
        anonymous 3: boolean
        durationHours 4: uint32            # 1、3、6、12、24、48、72
    }

    .ComImReadArg {                        # 已读参数
        channelId 0: uint32
        readSeq 1: uint32
    }

    .ComImMsgArg {                         # 发送消息的内容与信封，按 msgType 只填对应字段
        msgType 0: uint32                  # 1 文本 / 2 特殊表情 / 6 文本公告 / 7 投票公告 / 9 玩家分享（其他类型不允许客户端发送）
        text 1: string                     # 1 文本：文字 + 文字表情 + @ 标记
        emojiId 2: uint32                  # 2 特殊表情
        noticeText 4: string               # 6 文本公告：内容 ≤1000 字符，格式由客户端定义，服务端不解析
        noticeVote 5: ComImVoteArg         # 7 投票公告
        mentions 6: *uint32                # @ 的 uid，每条不超过上限
        atAll 7: boolean                   # @ 所有人
        refSeq 8: uint32                   # 回复的消息 seq
        restricted 9: boolean              # 公告「仅 R4&R5 可见」标记，客户端自行显隐，服务端不过滤
        shareData 10: ComImShare           # 9 玩家分享：shareType 与对应结构，数据由客户端组装，服务端只校验形态与大小
    }
]]
imProto.c2s = imProto.struct .. [[
    imSendMsg 9341 {                       # 发送频道消息（世界、语言、联盟、联盟R4&R5、群组、已存在的私聊）
        request {
            channelId 0: uint32
            clientMsgId 1: string          # 幂等键，客户端生成 UUID（文本形式 8-4-4-4-12，最长 36 字符），空或超长返回 IM_PARAM；重发同一条必须复用同一个值，重用已用过的值会被当作重复请求
            msg 2: ComImMsgArg
        }
        response {
            seq 0: integer
            createTime 1: integer
            banUntil 2: integer            # 被禁言时返回到期时间，见 7
        }
    }

    imSendPeerMsg 9342 {                   # 私聊发送。第一条消息成功后才创建私聊频道
        request {
            peerUid 0: uint32
            clientMsgId 1: string          # 幂等键，客户端生成 UUID，规则同 imSendMsg
            msg 2: ComImMsgArg
        }
        response {
            channelId 0: integer           # p_{小uid}_{大uid}
            seq 1: integer
            createTime 2: integer
            banUntil 3: integer
        }
    }

    imSubscribeMsg 9343 {                  # 拉取并订阅：取 afterSeq 之后的全部可加载消息，此后该频道消息的撤回、计数变化也推送给我（新消息不需要订阅，本节点的成员都会收到 syncImChannelMsg）
        request {
            channelId 0: uint32
            afterSeq 1: uint32             # 本地最后一条消息的 seq；没有本地缓存时由客户端用 ComImChannel 的 max 推算
        }
        response {
            msgs 0: *ComImMsg
            players 1: *ComImPlayer(uid)   # msgs 的发送者资料
            maxSeq 2: integer
            firstSeq 3: integer            # 实际起点
            truncated 4: boolean           # true 表示起点被上调，firstSeq 之前的消息已不可取
        }
    }

    imUnsubscribeMsg 9344 {                # 取消订阅：不再推送该频道消息的撤回、计数变化；新消息（syncImChannelMsg）与用户级记录（syncImUserChannels）照常推送
        request {
            channelId 0: uint32
        }
        response {
        }
    }

    imPullMsgRange 9345 {                  # 拉取历史，闭区间，不改变订阅
        request {
            channelId 0: uint32
            startSeq 1: uint32
            endSeq 2: uint32               # 区间长度不超过 pull.pageMax
        }
        response {
            msgs 0: *ComImMsg
            players 1: *ComImPlayer(uid)
            maxSeq 2: integer
            firstSeq 3: integer
            truncated 4: boolean
        }
    }

    imRecallMsg 9346 {                     # 撤回：3 分钟内本人，撤回后原消息抹除，频道内留撤回标记。公告不能撤回，删除用 imDeleteNotice
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
        }
    }
    imDeleteNotice 9395 {                  # 删除公告：仅联盟 R4/R5，不受时限和本人限制；物理删除，这条公告的评论、点赞、投票记录随之清除，结果经 syncImMsgDeleted 推给订阅了该频道的用户
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
        }
    }
    imLikeMsg 9347 {                       # 点赞：每人每条消息只能一次，没有取消
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
            likeCount 0: integer
        }
    }

    imToggleBoo 9348 {                     # 倒彩：未点过加一，点过再点减一（仅联盟公告）
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
            booCount 0: integer
            active 1: boolean              # 操作后是否处于倒彩状态
        }
    }

    imVoteMsg 9349 {                       # 投票：每人一次，不可修改，仅联盟成员
        request {
            channelId 0: uint32
            seq 1: uint32
            choices 2: *uint32             # 选项序号，从 1 开始；单选只能一项
        }
        response {
            voteCounts 0: *integer
        }
    }

    imGetVoters 9376 {                     # 查看某个选项的投票成员（仅非匿名投票公告，客户端点选项旁的叹号）
        request {
            channelId 0: uint32
            seq 1: uint32
            option 2: uint32               # 选项序号，从 1 开始
        }
        response {
            uids 0: *integer               # 投了该选项的玩家，按投票时间升序
            players 1: *ComImPlayer(uid)   # 投票者资料（头像、联盟阶级、名字、战力、城堡等级）
        }
    }

    imAckRead 9352 {                       # 已读，只增不减；批量（单个频道已读、私聊或群聊「全部已读」都用它）
        request {
            reads 0: *ComImReadArg
        }
        response {
            userChannels 0: *ComImUserChannel  # 这些频道最新的记录
        }
    }

    imAckMention 9353 {                    # 确认查看 @：@ 已确认到 readAtSeq（含），只增不减；不能超过频道当前 max。确认后 ats 里 seq <= readAtSeq 的项移除，变化经 syncImUserChannels 推送
        request {
            channelId 0: uint32
            readAtSeq 1: uint32
        }
        response {
        }
    }

    imSetChannelMuted 9354 {               # 免提醒（仅私聊、群聊；默认都是关，即消息提醒默认开）
        request {
            channelId 0: uint32
            muted 1: boolean
        }
        response {
        }
    }

    imSetChannelPinned 9355 {              # 会话置顶（仅私聊、群聊；默认关）
        request {
            channelId 0: uint32
            pinned 1: boolean
        }
        response {
        }
    }
    imDisbandPeerChannel 9356 {            # 解散（删除）单聊：移除该单聊及全部聊天内容，双方的会话都消失；批量（私聊列表批量删除）
        request {
            peerUids 0: *uint32
        }
        response {
        }
    }

    imCreateGroup 9357 {                   # 创建群聊，成员 ≥ 2（含创建者）
        request {
            name 0: string                 # 为空时取默认名：玩家名字 + 的群聊 + 最小未占用编号
            targetUids 1: *uint32          # 初始成员，至少 1 人，只能拉同联盟成员或自己的好友
        }
        response {
            channelId 0: integer           # 新群聊的频道 id，完整记录随 syncImUserChannels、syncImChannels 推送
        }
    }

    imRenameGroup 9358 {                   # 仅群主，≤12 字符，过屏蔽字
        request {
            channelId 0: uint32
            name 1: string
        }
        response {
        }
    }

    imInviteMember 9359 {                  # 仅群主，人数上限 100
        request {
            channelId 0: uint32
            targetUids 1: *uint32
        }
        response {
        }
    }

    imQuitChannel 9360 {                   # 退出；群主退出即解散
        request {
            channelId 0: uint32
        }
        response {
        }
    }

    imKickoutChannel 9361 {                # 群主移出成员
        request {
            channelId 0: uint32
            targetUid 1: uint32
        }
        response {
        }
    }
    imBlockUser 9363 {
        request {
            targetUid 0: uint32
        }
        response {
        }
    }

    imUnblockUser 9364 {
        request {
            targetUid 0: uint32
        }
        response {
        }
    }

    imGetPlayerInfos 9398 {                # 批量取玩家的头像、头像框、名称：黑名单二级界面打开时按黑名单的 uid 请求。一次最多 100 个，按请求顺序返回，重复的只返回一次，不存在的（没有登录过新聊天）不返回
        request {
            uids 0: *uint32
        }
        response {
            infos 0: *ComShowInfo
        }
    }

    imGetMembers 9377 {                    # 取一个频道的成员和资料：群聊列表头像、群设置、添加和移除成员等二级界面打开时请求，成员不主动推送；仅 group、private，且必须是成员
        request {
            channelId 0: uint32
        }
        response {
            members 0: *integer            # 成员 uid，群主在前，其余按加入顺序；私聊即双方
            players 1: *ComImPlayer(uid)   # 全部成员的资料
        }
    }
    imSendComment 9366 {                   # 发评论：支持文字+文字表情、特殊表情、回复；每条公告最多 100 条
        request {
            channelId 0: uint32            # 公告所在频道（业务键 announce_{aid}）
            parentSeq 1: uint32            # 公告的 seq
            clientMsgId 2: string          # 幂等键，客户端生成 UUID，规则同 imSendMsg
            msgType 3: uint32              # 1 文本或 2 特殊表情
            text 4: string
            emojiId 5: uint32
            refCseq 6: uint32              # 回复的评论 cseq
            mentions 7: *uint32            # @ 的 uid，仅文字评论，必须是公告频道的成员
            atAll 8: boolean               # @ 所有人，仅文字评论，联盟 R4、R5 可以
        }
        response {
            cseq 0: integer
            createTime 1: integer
            commentCount 2: integer
        }
    }

    imPullComments 9367 {                  # 拉评论（指定区间，不订阅）：从最早的评论开始按 cseq 升序，一次最多 100 条
        request {
            channelId 0: uint32
            parentSeq 1: uint32
            startCseq 2: uint32
            endCseq 3: uint32              # 为空取到最新
        }
        response {
            comments 0: *ComImComment
            players 1: *ComImPlayer(uid)
            commentCount 2: integer
            readCseq 3: integer            # 我的评论已读位置，只增不减；未读 = max(0, commentCount - readCseq)
            readAtCseq 4: integer          # 我的评论 @ 已确认位置，只增不减
            ats 5: *integer                # 评论里未确认的 @，cseq > readAtCseq，每项 cseq * 10 + type（1 个人 @、2 @所有人），按 cseq 升序；不受 startCseq、endCseq 影响
        }
    }

    imSubscribeComments 9373 {             # 拉取并订阅评论：打开某条公告的详情时调用，此后这条公告的新评论才推送给我
        request {
            channelId 0: uint32
            parentSeq 1: uint32
            afterCseq 2: uint32            # 本地最后一条评论的 cseq，没有则为 0
        }
        response {
            comments 0: *ComImComment      # cseq > afterCseq 的评论
            players 1: *ComImPlayer(uid)
            commentCount 2: integer
            readCseq 3: integer            # 我的评论已读位置，只增不减；未读 = max(0, commentCount - readCseq)
            readAtCseq 4: integer          # 我的评论 @ 已确认位置，只增不减
            ats 5: *integer                # 评论里未确认的 @，cseq > readAtCseq，每项 cseq * 10 + type（1 个人 @、2 @所有人），按 cseq 升序；不受 afterCseq 影响
        }
    }

    imAckComment 9387 {                    # 确认评论：已读位置、@ 确认位置推进到给定值（含），只增不减；不能超过该公告当前的评论数；至少带一个；不推送
        request {
            channelId 0: uint32
            parentSeq 1: uint32
            readCseq 2: uint32
            readAtCseq 3: uint32
        }
        response {
        }
    }

    imUnsubscribeComments 9374 {           # 取消订阅评论：离开公告详情时调用
        request {
            channelId 0: uint32
            parentSeq 1: uint32
        }
        response {
        }
    }

    imAddFav 9368 {                        # 收藏公告，仅自己可见，数量有上限
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
        }
    }

    imDelFav 9369 {
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
        }
    }

    imGetFavMsgs 9370 {                    # 我收藏的公告，已被删除的在读取时忽略
        request {
            channelId 0: uint32
        }
        response {
            msgs 0: *ComImMsg
            players 1: *ComImPlayer(uid)
        }
    }
    imRepublishNotice 9371 {               # 重新发布：把指定公告重新发为最新一条并删除旧公告，评论从 0 开始
        request {
            channelId 0: uint32
            seq 1: uint32
        }
        response {
            seq 0: integer                 # 新公告的 seq
        }
    }

    imGetUrgentNotice 9375 {               # 查询紧急发布的今日剩余次数和下次可发布的时间
        request {
            channelId 0: uint32            # 公告频道
        }
        response {
            remainCount 0: integer         # 今日剩余次数
            nextTime 1: integer            # 下次可发布的时间（秒时间戳），已可发布时为 0
        }
    }

    imUrgentNotice 9372 {                  # 紧急发布：对最新一条文本公告，逐个私聊给全联盟成员（不含自己）
        request {
            channelId 0: uint32
            seq 1: uint32                  # 必须是最新一条文本公告
        }
        response {
        }
    }

    imApplyFriend 9378 {                   # 申请添加好友（任意王国的玩家）。对方的「有好友申请」标记由无变有时收到 syncImFriendState；申请列表由对方 imGetApplies 取。对方在我的黑名单里返回 IM_APPLY_BLOCKED；我在对方的黑名单里返回成功但不写入（被拉黑者不知情）
        request {
            targetUid 0: uint32
        }
        response {
        }
    }

    imAcceptApply 9379 {                   # 同意好友申请；all = true 为全部同意（applicantUids 忽略）。多个申请按申请时间升序处理
        request {
            applicantUids 0: *uint32
            all 1: boolean
        }
        response {
            handled 0: *integer            # 已成为好友的申请人
            skipped 1: *integer            # 因好友数量达到上限没有处理，申请保留
            expired 2: *integer            # 申请已失效（过期、不存在，或申请后任一方拉黑了对方），已从列表移除
            friends 3: *ComImFriend        # 新增的好友，和 handled 一一对应；players 按 friendUid 取资料
            players 4: *ComImPlayer(uid)   # 新增好友的资料
        }
    }

    imRejectApply 9380 {                   # 拒绝好友申请；all = true 为全部拒绝。不通知对方，不存在的申请忽略
        request {
            applicantUids 0: *uint32
            all 1: boolean
        }
        response {
        }
    }

    imDelFriend 9389 {                     # 删除好友：单方删除即双方互相移除，已有的私聊会话与历史保留；不是好友也成功
        request {
            friendUid 0: uint32
        }
        response {
        }
    }

    imGetFriends 9390 {                    # 我的好友，按在线优先、战力从高到低排好。在线状态取请求这一刻的值，不实时更新。好友聊天设置不在这里，上线时随 syncImUser 推送
        request {
        }
        response {
            friends 0: *ComImFriend
            players 1: *ComImPlayer(uid)   # 好友资料，含 power、online
        }
    }

    imGetApplies 9391 {                    # 我收到的好友申请（时间都是秒），以申请人 uid 为键，不排序（客户端按 createTime 排序）；已过期还没清理的也在里面，客户端按 expireAt 判断，红点数是未过期的个数
        request {
        }
        response {
            applies 0: *ComImFriendApply(fromUid)
            players 1: *ComImPlayer(uid)   # 申请人资料
        }
    }

    imSearchFriend 9392 {                  # 按玩家 ID 或名字搜索（名字为包含匹配，最多 50 条）；没有登录过新聊天的玩家搜不到
        request {
            keyword 0: string              # 长度不足 searchKeywordMin 返回 IM_KEYWORD_SHORT
            serverId 1: uint32             # 王国 ID；不填或 0 为我所在的王国
        }
        response {
            results 0: *ComImFriendSearchResult
            players 1: *ComImPlayer(uid)
        }
    }

    imSetFriendSettings 9393 {             # 保存好友聊天设置，只传要改的项，没传的不变
        request {
            peerMinLevel 0: uint32         # 1~30
            applyMinLevel 1: uint32        # 1~30
            onlyFriendInvite 2: boolean
            onlyFriendPeer 3: boolean
        }
        response {
            settings 0: ComImFriendSettings # 生效后的完整设置（同时随 syncImUser 推送）
        }
    }
]]
imProto.s2c = imProto.struct .. [[
    syncImUserChannels 9381 {              # 用户级频道记录的新增、修改、删除。和 syncImChannels 是两个独立的推送，不保证先后，客户端按 channelId 关联；removes 之后才到的 syncImChannels 不会出现
        request {
            channels 0: *ComImUserChannel(channelId) # 新增或变化的频道，整条记录，客户端按 channelId 整条替换。上线时是用户的全部频道（imMgr 里 userChannels[uid] 的全部）；之后是新加入的频道、新建的私聊和群聊，以及 @、已确认的 @、免提醒、置顶变化的频道
            removes 1: *integer            # 删除的频道 id（退出、被踢、频道解散、换语言或迁服离开旧频道），客户端同时删掉该频道的 ComImChannel
        }
    }

    syncImChannels 9386 {                  # 频道级内容的新增、修改，推给本节点上该频道的全部成员（含已订阅的）。上线时是用户全部频道；新加入的频道先推；频道变化（撤回、范围、成员、改名）合并后推。新消息不走这里，走 syncImChannelMsg。每次都是整条频道内容，客户端按 channelId 整条替换
        request {
            channels 0: *ComImChannel(channelId)     # 整条频道内容
            players 1: *ComImPlayer(uid)   # lastMsgs 里消息的发送者资料；成员不推送，资料也不带
        }
    }

    syncImChannelMsg 9382 {                # 频道的新消息，推给本节点上该频道的全部成员，不论是否订阅（订阅只影响撤回、计数、评论的推送）。客户端按 seq 追加到本地 lastMsgs 末尾（已有的 seq 跳过），只保留最后 3 条，频道的最后活跃时间取最后一条的 createTime
        request {
            channelId 0: integer
            msgs 1: *ComImMsg
            players 2: *ComImPlayer(uid)   # 发送者资料
            range 3: ComImRange            # 写入后的频道范围，客户端据此更新 max
        }
    }

    syncImMsgRecalled 9383 {               # 撤回，仅推给订阅了该频道的用户。客户端把本地这条消息换成撤回标记（最后消息也会随 syncImChannels 整条更新）
        request {
            channelId 0: integer
            seq 1: integer
            recallUid 2: integer
            recallTime 3: integer
            players 5: *ComImPlayer(uid)   # 撤回者资料，显示「%{1}撤回了一条消息」
        }
    }

    syncImMsgDeleted 9396 {                # 公告被删除，仅推给订阅了该频道的用户：客户端移除这条公告和它的评论（最后消息也会随 syncImChannels 整条更新）
        request {
            channelId 0: integer
            seq 1: integer
        }
    }

    syncImMsgCounter 9384 {                # 消息计数变化，所有频道都推，只推给订阅了该频道的用户
        request {
            channelId 0: integer
            seq 1: integer
            patch 2: ComImMsgCounter       # 变化的计数
        }
    }

    syncImComment 9385 {                   # 新评论，只推给订阅了这条公告评论的用户（imSubscribeComments）
        request {
            channelId 0: integer
            parentSeq 1: integer
            comment 2: ComImComment
            commentCount 3: integer        # 最新评论数
            players 4: *ComImPlayer(uid)   # 评论者资料
        }
    }

    syncImUser 9397 {                      # 我自己的 IM 数据：好友聊天设置、禁言、黑名单。全量和增量同一条协议：上线（含重连）推全部；之后哪项变了推哪项，没带的项不变。结构与库里的 imUser 一致
        request {
            settings 0: ComImFriendSettings # 好友聊天设置，整份替换
            bans 1: *ComImBan(scope)       # 新增或变化的禁言，按范围整项替换；上线时是全部未到期的禁言
            banRemoves 2: *integer         # 被解除的禁言范围（客户端删除这些项）
            blocks 3: *ComIntInt()         # 新增的黑名单项 被拉黑者 uid => 拉黑时间（秒）；上线时是全部黑名单
            blockRemoves 4: *integer       # 被取消拉黑的 uid（客户端删除这些项）
        }
    }

    syncImFriendState 9394 {               # 好友状态标记：是否有待处理的好友申请，用于主界面红点。上线（含重连）推送一次；之后标记变化（有 ↔ 无）时推送，同一条协议。只推送标记，申请列表由客户端用 imGetApplies 拉取
        request {
            hasApply 0: boolean            # 是否有未过期的好友申请
        }
    }
]]

return imProto
