-- ====== Yisa Visual Console ======
-- A visual item/console wrapper for Binding of Isaac Repentance
-- F3: toggle panel

local mod = RegisterMod("YisaVisualConsole", 1)

-- ====== Colors ======
local C = {
    bg     = {R=15,  G=15,  B=20, A=200},
    border = {R=80,  G=80,  B=100,A=220},
    title  = {R=255, G=220, B=80, A=255},
    text   = {R=240, G=240, B=240,A=255},
    dim    = {R=130, G=130, B=140,A=255},
    item   = {R=25,  G=25,  B=35, A=200},
    itemAlt= {R=35,  G=35,  B=45, A=200},
    itemSel= {R=60,  G=80,  B=120,A=220},
    search = {R=20,  G=30,  B=40, A=220},
    tab    = {R=40,  G=40,  B=55, A=200},
    tabAct = {R=80,  G=60,  B=120,A=220},
    scroll = {R=100, G=100, B=120,A=180},
    q = {
        [0]={R=180,G=180,B=180,A=255}, -- gray
        [1]={R=100,G=200,B=100,A=255}, -- green
        [2]={R=80, G=150,B=255,A=255}, -- blue
        [3]={R=200,G=100,B=220,A=255}, -- purple
        [4]={R=255,G=80, B=80, A=255}, -- red
    },
}

-- ====== Window ======
-- 面板 x/w 在 onRender 中按 Isaac.GetScreenWidth() 动态计算 (自适应逻辑分辨率):
--   x = 屏幕宽 * 0.448 (图鉴右边缘贴合点, 实测 480 逻辑宽下 = 215)
--   w = 屏幕宽 - x - 10 (右边缘留 10px, 永不超屏)
-- 此表仅存静态布局参数
local WIN = {
    visible = false,
    y = 10, h = 250,
    tab = 1,
    -- 5 个一级页：1=被动道具 2=主动道具 3=消耗品(卡牌) 4=饰品 5=工作台
    tabNames = {"BeiDong", "ZhuDong", "XiaoHaoPin", "ShiPin", "GongZuoTai"},
    -- tab 栏缩写 (tab 栏空间有限, 用首字母, 当前页全名显示在标题栏)
    tabShort = {"B", "Z", "X", "S", "G"},
}

-- ====== Tab state ======
local TAB = {
    { search="", sel=1, off=0, active=false, results={}, qfilter=-2 },  -- 1=被动道具
    { search="", sel=1, off=0, active=false, results={}, qfilter=-2 },  -- 2=主动道具
    { search="", sel=1, off=0, active=false, results={}, qfilter=-4 },  -- 3=消耗品(卡牌: -4=塔罗)
    { search="", sel=1, off=0, active=false, results={}, qfilter=-2 },  -- 4=饰品
    { input="", active=false, output={}, sel=1, cursor=1 },             -- 5=工作台
}

-- ====== Cooldowns ======
local CD = { up=0, down=0, left=0, right=0, confirm=0, qL=0, qR=0, tabL=0, tabR=0 }

-- ====== Actions ======
local ACT = {
    LEFT=0, RIGHT=1, UP=2, DOWN=3,
    BOMB=8, ITEM=9, PILLCARD=10, DROP=11,
    CONFIRM=14, BACK=15,
}
local CI = 1  -- controller ID (user confirmed it's 1)

-- ====== Constants (extracted magic numbers) ======
local K = {
    F3 = 292,                            -- F3 键 (Keyboard enum; v1.1.26 D2 由 F2 改名消除歧义)
    CD_NAV = 5,                         -- 导航冷却 (U/D ±1)
    CD_PAGE = 8,                        -- 翻页/±10 冷却 (L/R, Tab3 U/D)
    CD_TAB = 12,                        -- 切品质 / 切 Tab 冷却
    CD_CONFIRM = 20,                    -- 确认/生成 冷却
}

-- ====== Saved positions for freezing players (per player index) ======
local SAVED_POS = {}

-- ====== Saved resources (避免面板打开时 L1/R1 触发放炸弹/放卡牌) ======
-- 面板打开时清零炸弹/卡牌/药丸数量，关闭时恢复
local SAVED_RES = {}
-- v1.1.18: 卡牌/药丸清零能力探测 (原版可能无 SetCard/SetPill API, 探测一次避免每帧重试)
local RES_CAPABLE = {}

-- 尝试清零玩家的卡牌/药丸 (slot 0-2); API 缺失时标记 false, 之后不再尝试
local function tryClearResources(pl, i)
    if RES_CAPABLE[i] == false then return end
    local ok = pcall(function()
        if not pl.SetCard or not pl.SetPill then
            error("SetCard/SetPill API missing")
        end
        for slot = 0, 2 do
            local c = pl:GetCard(slot)
            if c and c ~= 0 then pl:SetCard(slot, 0) end
            local p = pl:GetPill(slot)
            if p and p ~= 0 then pl:SetPill(slot, 0) end
        end
    end)
    if not ok then RES_CAPABLE[i] = false end
end

-- 面板开启期间持续监控: 玩家新获得的卡牌/药丸也清零 (v1.1.18 补全原注释承诺的监控)
local function monitorResources()
    if not SAVED_RES or next(SAVED_RES) == nil then return end
    pcall(function()
        local game = Game()
        if not game then return end
        for i = 0, game:GetNumPlayers() - 1 do
            if SAVED_RES[i] then
                local pl = Isaac.GetPlayer(i)
                if pl then tryClearResources(pl, i) end
            end
        end
    end)
end

-- ====== Saved active item charges (v1.1.23/25) ======
-- 面板打开时清零主动道具充能 → L2(ACT.ITEM) 按下时引擎判定未充能, 不触发不消耗;
-- 关闭时恢复。原版 API: GetActiveCharge(slot) / SetActiveCharge(charge, slot)
-- (slot 默认 0 = SLOT_PRIMARY, szx mod 源码引用确认)。
-- 已知限制: 无充能道具 (ChargeType=SPECIAL, 如 R Key/Mega Mushroom/TMTRAINER)
-- 不适用, 误触漏网 (罕见, 记录 worklog)
-- v1.1.24: 本块必须定义在 onUpdate 之前 (v1.1.23 曾定义在文件后部 → local 词法
-- 不可见 → onUpdate 内 clearCharges() 解析为全局 nil → 每帧崩溃 → 导航失效)
-- v1.1.25: Tab5 ChongNeng 不再立即执行 debug 8 (会被 clearCharges 清掉且反复
-- SetActiveCharge 与引擎充能状态打架 → 触发不消耗), 改为置 CHARGE_FULL_REQUESTED
-- 标记, 关闭面板时统一补满主动道具充能 (用户方案: 面板内保持 0, 关闭才生效)
local SAVED_CHARGE = {}
local CHARGE_FULL_REQUESTED = false

function saveCharges()
    SAVED_CHARGE = {}
    pcall(function()
        local game = Game()
        if not game then return end
        for i = 0, game:GetNumPlayers() - 1 do
            local pl = Isaac.GetPlayer(i)
            if pl and pl.SetActiveCharge then
                SAVED_CHARGE[i] = pl:GetActiveCharge() or 0
                pl:SetActiveCharge(0)
            end
        end
    end)
end

-- v1.1.25: 把玩家主动道具充能补满 (用 ItemConfig.MaxCharges, EID/szx 同款字段)
function fillCharge(pl)
    if not pl or not pl.SetActiveCharge then return end
    local id = pl:GetActiveItem()
    local cfg = Isaac.GetItemConfig()
    local ic = cfg and cfg:GetCollectible(id)
    local max = ic and ic.MaxCharges
    if max and max > 0 then
        pl:SetActiveCharge(max)
    end
    -- 无 MaxCharges 或特殊充能道具: 保持当前状态 (兜底)
end

function restoreCharges()
    pcall(function()
        for i, chg in pairs(SAVED_CHARGE) do
            local pl = Isaac.GetPlayer(i)
            if pl and pl.SetActiveCharge then
                if CHARGE_FULL_REQUESTED then
                    fillCharge(pl)   -- v1.1.25: ChongNeng 过 → 关面板补满
                else
                    pl:SetActiveCharge(chg)
                end
            end
        end
    end)
    SAVED_CHARGE = {}
    CHARGE_FULL_REQUESTED = false
end

-- 面板开启期间每帧确保充能为 0 (防 TIMED 类道具自动回充漏网)
function clearCharges()
    if not SAVED_CHARGE or next(SAVED_CHARGE) == nil then return end
    pcall(function()
        local game = Game()
        if not game then return end
        for i = 0, game:GetNumPlayers() - 1 do
            if SAVED_CHARGE[i] ~= nil then
                local pl = Isaac.GetPlayer(i)
                if pl and pl.SetActiveCharge then pl:SetActiveCharge(0) end
            end
        end
    end)
end

-- ====== EID Integration state (方案 B1b) ======
-- 标记 EID 是否已检测到并完成初始化
local EID_READY = false
-- 缓存上次显示的 entity key (避免每帧重复调用 EID API)
local EID_LAST_SHOWN = nil

function savePositions()
    SAVED_POS = {}
    local ok = pcall(function()
        local game = Game()
        if not game then return end
        for i = 0, game:GetNumPlayers() - 1 do
            local pl = Isaac.GetPlayer(i)
            if pl and pl.Position then
                -- 用 Vector(x,y) 构造新对象，不用 Clone()（Clone 可能不存在）
                SAVED_POS[i] = Vector(pl.Position.X, pl.Position.Y)
            end
        end
    end)
    if not ok then SAVED_POS = {} end
end

-- 保存并清零资源（防止 L1 放炸弹、R1 放卡牌/药丸）
function saveAndClearResources()
    SAVED_RES = {}
    RES_CAPABLE = {}
    local ok = pcall(function()
        local game = Game()
        if not game then return end
        for i = 0, game:GetNumPlayers() - 1 do
            local pl = Isaac.GetPlayer(i)
            if pl then
                -- 卡牌/药丸按槽位记录 (slot 0-2), 关闭时按槽位恢复
                local cards = {}
                local pills = {}
                for slot = 0, 2 do
                    local c = pl:GetCard(slot)
                    if c and c ~= 0 then cards[slot] = c end
                    local p = pl:GetPill(slot)
                    if p and p ~= 0 then pills[slot] = p end
                end
                SAVED_RES[i] = {
                    bombs = pl:GetNumBombs(),
                    cards = cards,
                    pills = pills,
                }
                -- 清零炸弹
                if SAVED_RES[i].bombs > 0 then
                    pl:AddBombs(-SAVED_RES[i].bombs)
                end
                -- 清零卡牌/药丸 (API 缺失时由 RES_CAPABLE 标记后静默跳过, 保持旧行为)
                tryClearResources(pl, i)
            end
        end
    end)
    if not ok then SAVED_RES = {} end
end

-- 恢复资源 (v1.1.18: 卡牌/药丸按槽位恢复, API 缺失时静默跳过)
function restoreResources()
    local ok = pcall(function()
        for i, res in pairs(SAVED_RES) do
            local pl = Isaac.GetPlayer(i)
            if pl then
                if res.bombs > 0 then pl:AddBombs(res.bombs) end
                if pl.SetCard and pl.SetPill then
                    for slot, card in pairs(res.cards) do
                        pcall(function() pl:SetCard(slot, card) end)
                    end
                    for slot, pill in pairs(res.pills) do
                        pcall(function() pl:SetPill(slot, pill) end)
                    end
                end
            end
        end
    end)
    SAVED_RES = {}
    RES_CAPABLE = {}
end

-- ====== Database ======
local DB = { allItems = {}, allTrinkets = {}, allCards = {}, ready = false }

-- ====== Pinyin mapping (收藏页强力道具必须有拼音) ======
-- 基于英文名映射，避免不同来源道具 ID 不一致问题
-- 拼音规则: camelCase, ASCII-only (Isaac.RenderText 不支持 Unicode)
-- 数据来源: docs/pinyin_items_1_250.lua + pinyin_items_251_500.lua + pinyin_items_501_732.lua
local CN_BY_NAME = {
    -- ID 1-250 (Rebirth base + early Afterbirth+)
    ["the sad onion"] = "BeiShangYangCong",
    ["the inner eye"] = "NeiYan",
    ["spoon bender"] = "WanShaoMoShu",
    ["cricket's head"] = "XiShuaiTou",
    ["my reflection"] = "WoDeJingXiang",
    ["number one"] = "DiYiHao",
    ["blood of the martyr"] = "XunDaoZheZhiXue",
    ["brother bobby"] = "BaoBiXiongDi",
    ["skatole"] = "FenBian",
    ["halo of flies"] = "CangYingGuangHuan",
    ["1up!"] = "1up",
    ["magic mushroom"] = "MoFaMoGu",
    ["the virus"] = "BingDu",
    ["roid rage"] = "LeiGuTongKuangNu",
    ["<3"] = "Xin",
    ["raw liver"] = "ShengGan",
    ["skeleton key"] = "KuLouYaoShi",
    ["a dollar"] = "YiMeiYuan",
    ["boom!"] = "BaoZha",
    ["transcendence"] = "ChaoYue",
    ["the compass"] = "ZhiNanZhen",
    ["lunch"] = "WuCan",
    ["dinner"] = "WanCan",
    ["dessert"] = "TianDian",
    ["breakfast"] = "ZaoCan",
    ["rotten meat"] = "FuRou",
    ["wooden spoon"] = "MuShao",
    ["the belt"] = "YaoDai",
    ["mom's underwear"] = "MaMaDeNeiYi",
    ["mom's heels"] = "MaMaDeGaoGenXie",
    ["mom's lipstick"] = "MaMaDeKouHong",
    ["wire coat hanger"] = "TieSiYiJia",
    ["the bible"] = "ShengJing",
    ["the book of belial"] = "BiLieZhiShu",
    ["the necronomicon"] = "SiLingZhiShu",
    ["the poop"] = "DaBian",
    ["mr. boom"] = "ZhaDanXianSheng",
    ["tammy's head"] = "TaiMiDeTou",
    ["mom's bra"] = "MaMaDeXiongZhao",
    ["kamikaze"] = "ShenFeng",
    ["mom's pad"] = "MaMaDeWeiShengJin",
    ["bob's rotten head"] = "BaoBoDeLanTou",
    ["we need to go deeper!"] = "WoMenXuYaoShenRu",
    ["teleport"] = "ChuanSong",
    ["yum heart"] = "MeiWeiZhiXin",
    ["lucky foot"] = "XingYunJiao",
    ["doctor's remote"] = "BoShiDeYaoKongQi",
    ["cupid's arrow"] = "QiuBiTeZhiJian",
    ["steven"] = "ShiDiWen",
    ["pentagram"] = "WuMangXing",
    ["dr. fetus"] = "TaiErBoShi",
    ["magneto"] = "CiTie",
    ["treasure map"] = "BaoZangDiTu",
    ["mom's eye"] = "MaMaDeYanJing",
    ["distant admiration"] = "YuanJuLiYangMu",
    ["the ladder"] = "TiZi",
    ["charm of the vampire"] = "XiXueGuiMeiLi",
    ["the battery"] = "DianChi",
    ["steam sale"] = "XiaJiTeMai",
    ["sister maggy"] = "MaJiMeiMei",
    ["technology"] = "KeJi",
    ["chocolate milk"] = "QiaoKeLiNiuNai",
    ["growth hormones"] = "ShengZhangJiSu",
    ["mini mush"] = "MiNiMoGu",
    ["rosary"] = "NianZhu",
    ["cube of meat"] = "RouKuai",
    ["a quarter"] = "25MeiFen",
    ["phd"] = "BoShiXueWei",
    ["x-ray vision"] = "TouShiYan",
    ["the mark"] = "YinJi",
    ["the pact"] = "QiYue",
    ["dead cat"] = "SiMao",
    ["lord of the pit"] = "ShenYuanZhiZhu",
    ["loki's horns"] = "LuoJiZhiJiao",
    ["little chubby"] = "XiaoPang",
    ["spider bite"] = "ZhiZhuYao",
    ["the small rock"] = "XiaoShiTou",
    ["spelunker hat"] = "TanXianZheMaoZi",
    ["super bandage"] = "ChaoJiBengDai",
    ["sack of pennies"] = "YingBiDai",
    ["robo-baby"] = "JiQiRenBaoBao",
    ["little c.h.a.d."] = "XiaoCHAD",
    ["the relic"] = "YiWu",
    ["little gish"] = "XiaoJiShi",
    ["little steven"] = "XiaoShiDiWen",
    ["the halo"] = "GuangHuan",
    ["the common cold"] = "GanMao",
    ["the parasite"] = "JiShengChong",
    ["mr. mega"] = "ZhaoXianSheng",
    ["the wafer"] = "ShengBing",
    ["money = power"] = "JinQianLiLiang",
    ["mom's contacts"] = "MaMaDeYinXingYanJing",
    ["guardian angel"] = "ShouHuTianShi",
    ["demon baby"] = "EMoBaoBao",
    ["mom's knife"] = "MaDao",
    ["ouija board"] = "TongLingBan",
    ["9 volt"] = "9Fu",
    ["dead bird"] = "SiNiao",
    ["brimstone"] = "LiuHuangHuo",
    ["ipecac"] = "TuGen",
    ["polyphemus"] = "DuYanJuRen",
    ["sacred heart"] = "ShengXin",
    ["epic fetus"] = "ShiShiTaiEr",
    ["mutant spider"] = "BianYiZhiZhu",
    ["gnawed leaf"] = "LiMaoShuYe",
    ["dead eye"] = "SiZhiYan",
    ["cricket's body"] = "XiShuaiShenTi",
    ["anti-gravity"] = "FanZhongLi",
    ["20/20"] = "2020",
    -- 经典主动道具补全 (强力常用)
    ["my little unicorn"] = "WoDeXiaoDuJiaoShou",
    ["book of shadows"] = "AnYingZhiShu",
    ["book of revelations"] = "QiShiLu",
    ["razor blade"] = "TiXuDao",
    -- ID 251-500 (Rebirth 251-346 + Afterbirth 347-441 + Afterbirth+ 442-500)
    ["magic scab"] = "MoFaXueJia",
    ["blood clot"] = "XueKuai",
    ["screw"] = "LuoSi",
    ["hot bombs"] = "ZhiReZhaDan",
    ["fire mind"] = "HuoYanYiZhi",
    ["proptosis"] = "YanQiuTuChu",
    ["smart fly"] = "ZhiNengCangYing",
    ["dry baby"] = "KuGuBaoBao",
    ["juicy sack"] = "NianYeLuanNang",
    ["robo-baby 2.0"] = "JiQiBaoBao2Dian0",
    ["rotten baby"] = "FuLanBaoBao",
    ["headless baby"] = "WuTouBaoBao",
    ["leech"] = "ShuiZhi",
    ["mystery sack"] = "ShenMiDeDaiZi",
    ["bbf"] = "DaMeiYing",
    ["bob's brain"] = "BaoBoDeNaoJiangZi",
    ["best bud"] = "ShengSiZhiJiao",
    ["lil brimstone"] = "LiuHuangHuoBaoBao",
    ["isaac's heart"] = "YiSaDeXinZang",
    ["lil haunt"] = "ELingBaoBao",
    ["dark bum"] = "HeiAnQiGai",
    ["big fan"] = "DaFenSi",
    ["sissy longlegs"] = "ChangTuiZhuMeiMei",
    ["punching bag"] = "ShouQiBao",
    ["how to jump"] = "TiaoYueJiaoCheng",
    ["d100"] = "YiBaiMianTou",
    ["d4"] = "SiMianTou",
    ["d10"] = "ShiMianTou",
    ["blank card"] = "KongBaiKaPai",
    ["book of secrets"] = "MiMiZhiShu",
    ["box of spiders"] = "ZhiZhuHe",
    ["flush!"] = "ChongShui",
    ["satanic bible"] = "SaDanShengJing",
    ["butter bean"] = "MianDou",
    ["magic fingers"] = "MoShuShouZhi",
    ["unicorn stump"] = "DuJiaoShouDeCanJiao",
    -- 骰子系列主动道具
    ["d6"] = "LiuMianTou",
    ["d20"] = "ErShiMianTou",
    ["d12"] = "ShiErMianTou",
    ["d8"] = "BaMianTou",
    ["d7"] = "QiMianTou",
    ["taurus"] = "JinNiuZuo",
    ["aries"] = "BaiYangZuo",
    ["cancer"] = "JuXieZuo",
    ["leo"] = "ShiZiZuo",
    ["virgo"] = "ShiNvZuo",
    ["libra"] = "TianChengZuo",
    ["scorpio"] = "TianXieZuo",
    ["sagittarius"] = "RenMaZuo",
    ["capricorn"] = "MoJieZuo",
    ["aquarius"] = "BaoPingZuo",
    ["pisces"] = "ShuangYuZuo",
    ["eve's mascara"] = "XiaWaDeJieMaoGao",
    ["judas' shadow"] = "YouDaDeYingZi",
    ["maggy's bow"] = "MoDaLaDeHuDieJie",
    ["holy mantle"] = "ShenShengPingZhang",
    ["thunder thighs"] = "PiLiDaTui",
    ["strange attractor"] = "GuaiYiCiTie",
    ["cursed eye"] = "ZuZhouZhiYan",
    ["mysterious liquid"] = "ShenMiYeTi",
    ["gemini"] = "ShuangZiZuo",
    ["cain's other eye"] = "GaiYinDeLingYiZhiYan",
    ["???'s only friend"] = "SanWenHaoWeiYiDePengYou",
    ["samson's chains"] = "CanSunDeJiaoLiao",
    ["mongo baby"] = "MengGeBaoBao",
    ["isaac's tears"] = "YiSaDeLeiPen",
    ["undefined"] = "WeiDingYi",
    ["scissors"] = "JianDao",
    ["the ludovico technique"] = "LuDuoWeiKeJiShu",
    ["soy milk"] = "DouNai",
    ["lazarus' rags"] = "LaSaLuDeBengDai",
    ["the mind"] = "SiXiang",
    ["the body"] = "RouTi",
    ["the soul"] = "LingHun",
    ["dead onion"] = "LanYangCong",
    ["safety pin"] = "AnQuanBieZhen",
    ["caffeine pill"] = "KaFeiYinPian",
    ["torn photo"] = "SiSuiDeZhaoPian",
    ["blue cap"] = "LanGaiMoGu",
    ["latch key"] = "TanHuangSuoYaoShi",
    ["match book"] = "HuoChaiHe",
    ["synthoil"] = "HeChengYouZhi",
    ["a snack"] = "LingShi",
    ["diplopia"] = "FuShi",
    ["placebo"] = "AnWeiJi",
    ["wooden nickel"] = "MuZhiNieBi",
    ["toxic shock"] = "DuXingXiuKe",
    ["mega bean"] = "ChaoJiDouZi",
    ["glass cannon"] = "BoLiDaPao",
    ["bomber boy"] = "ZhaDanRen",
    ["crack jacks"] = "HuPoBaoMiHua",
    ["mom's pearls"] = "MaMaDeZhenZhuXiangLian",
    ["car battery"] = "CheZaiDianChi",
    ["box of friends"] = "PengYouHe",
    ["the wiz"] = "ChunWuMao",
    ["8 inch nails"] = "BaCunDing",
    ["incubus"] = "YinMo",
    ["fate's reward"] = "SuMingDeBaoDa",
    ["lil chest"] = "XiaoXiangZi",
    ["sworn protector"] = "XuanShiShouHuZhe",
    ["friend zone"] = "QianJiaoPengYou",
    ["lost fly"] = "MiLuCangYing",
    ["scatter bombs"] = "FenLieZhaDan",
    ["sticky bombs"] = "NianXingZhaDan",
    ["epiphora"] = "YiLeiZheng",
    ["continuum"] = "LianXuTong",
    ["mr. dolly"] = "WanOuXianSheng",
    ["curse of the tower"] = "TaZhiZuZhou",
    ["charged baby"] = "ChongDianBaoBao",
    ["holy light"] = "ShengGuang",
    ["host hat"] = "JiJuKuLouMao",
    ["restock"] = "BuHuo",
    ["bursting sack"] = "BaoLieChongLuan",
    ["no. 2"] = "DaHao",
    ["pupula duplex"] = "ShuangTong",
    ["pay to play"] = "ChongQianYouXi",
    ["eden's blessing"] = "YiDianDeZhuFu",
    ["friendly ball"] = "YouHaoQiu",
    ["tear detonator"] = "YanLeiYinBaoQi",
    ["lil gurdy"] = "RouShanBaoBao",
    ["bumbo"] = "QiGaiBao",
    ["censer"] = "XiangLu",
    ["key bum"] = "YaoShiQiGai",
    ["rune bag"] = "FuWenDai",
    ["seraphim"] = "SaLaFu",
    ["betrayal"] = "BeiPan",
    ["zodiac"] = "HuangDaoShiErGong",
    ["serpent's kiss"] = "SheXieZhiWen",
    ["marked"] = "ShiZiZhunXing",
    ["tech x"] = "KeJiX",
    ["ventricle razor"] = "XinShiShouShuDao",
    ["tractor beam"] = "QianYinGuangShu",
    ["god's flesh"] = "ShenTiMoGu",
    ["maw of the void"] = "XuKongZhiHou",
    ["spear of destiny"] = "MingYunZhiMao",
    ["explosivo"] = "BaoZhaWu",
    ["chaos"] = "HunDun",
    ["spider mod"] = "ZhiZhuMoZu",
    ["farting baby"] = "FangPiBaoBao",
    ["gb bug"] = "EXingLouDong",
    ["purity"] = "ChunJie",
    ["athame"] = "JiSiZhiRen",
    ["empty vessel"] = "KongRongQi",
    ["evil eye"] = "XieEDeYan",
    ["lusty blood"] = "XueShi",
    ["cambion conception"] = "EMoShouTai",
    ["immaculate conception"] = "ShengLingShouTai",
    ["more options"] = "GengDuoXuanZe",
    ["crown of light"] = "GuangMingZhiGuan",
    ["deep pockets"] = "ShenKouDai",
    ["succubus"] = "MeiMo",
    ["fruit cake"] = "ShuiGuoDanGao",
    ["teleport 2.0"] = "ChuanSong2Dian0",
    ["black powder"] = "HeiSeFenMo",
    ["kidney bean"] = "YaoDou",
    ["glowing hourglass"] = "FaGuangShaLou",
    ["circle of protection"] = "BaoHuZhiHuan",
    ["sack head"] = "FuDaiTou",
    ["night light"] = "XiaoYeDeng",
    ["obsessed fan"] = "KuangReFenSi",
    ["mine crafter"] = "GongKuangZhaYaoBao",
    ["pjs"] = "ShuiYi",
    ["head of the keeper"] = "DianZhuDeTou",
    ["papa fly"] = "JuJiYingLaoDie",
    ["multidimensional baby"] = "DuoWeiBaoBao",
    ["glitter bombs"] = "ShanGuangZhaDan",
    ["my shadow"] = "WoDeYingZi",
    ["jar of flies"] = "CangYingGuan",
    ["lil loki"] = "LuoJiBaoBao",
    ["milk!"] = "NiuNai",
    ["binky"] = "NaiZui",
    ["mom's box"] = "MaMaDeHeZi",
    ["kidney stone"] = "ShenJieShi",
    ["mega blast"] = "ChaoJiPenShe",
    ["dark prince's crown"] = "HeiWangZiZhiGuan",
    ["apple!"] = "PingGuo",
    ["lead pencil"] = "QianBi",
    ["dog tooth"] = "GouYa",
    ["dead tooth"] = "LanYa",
    ["linger bean"] = "LiuLianDou",
    ["shard of glass"] = "BoLiSuiPian",
    ["metal plate"] = "JinShuBan",
    ["eye of greed"] = "TanLanDeYanJing",
    ["tarot cloth"] = "TaLuoPaiZhuoBu",
    ["varicose veins"] = "JingMaiQuZhang",
    ["compound fracture"] = "FuZaXingGuZhe",
    ["polydactyly"] = "DuoZhiJiXing",
    ["dad's lost coin"] = "BaBaDiuShiDeYingBi",
    ["midnight snack"] = "YeXiao",
    ["cone head"] = "DanTou",
    ["belly button"] = "DuQi",
    ["sinus infection"] = "BiDouYan",
    ["glaucoma"] = "QingGuangYan",
    ["parasitoid"] = "NiJiShengWu",
    ["eye of belial"] = "BiLieZhiYan",
    ["sulfuric acid"] = "LiuSuan",
    ["glyph of balance"] = "PingHengFuHao",
    ["analog stick"] = "MoNiYaoGan",
    ["contagion"] = "ChuanRanBing",
    ["finger!"] = "ShouZhi",
    ["shade"] = "YinYing",
    ["depression"] = "YiYuZheng",
    ["hushy"] = "SiJiBaoBao",
    ["lil monstro"] = "MengSiChuoBaoBao",
    ["king baby"] = "GuoWangBaoBao",
    ["big chubby"] = "DaPangQu",
    ["plan c"] = "JiHuaC",
    ["d1"] = "YiMianTou",
    ["void"] = "XuKong",
    ["pause"] = "ZanTing",
    ["smelter"] = "RongLu",
    ["compost"] = "DuiFei",
    ["dataminer"] = "ShuJuPoJie",
    ["clicker"] = "YaoKongQi",
    ["mama mega!"] = "MaMiZhaDan",
    ["wait what?"] = "DengDengSha",
    ["crooked penny"] = "BeiBaiWanDeYingBi",
    ["dull razor"] = "DunTiDaoPian",
    ["potato peeler"] = "TuDouXiaoPiDao",
    ["metronome"] = "JiePaiQi",
    ["d infinity"] = "WuXianMianTou",
    ["eden's soul"] = "YiDianDeLingHun",
    ["acid baby"] = "DuYinBaoBao",
    ["yo listen!"] = "HeiTingHao",
    ["adrenaline"] = "ShenShangXianSu",
    ["jacob's ladder"] = "YaGeBuTianTi",
    ["ghost pepper"] = "DuanHunJiao",
    ["euthanasia"] = "AnLeSi",
    ["camo undies"] = "MiCaiNeiKu",
    ["duality"] = "ErYuanXing",
    ["eucharist"] = "ShengCan",
    ["sack of sacks"] = "DaiZhongDai",
    -- ID 501-732 (Afterbirth+ 501-552 + Repentance 553-732)
    ["brown nugget"] = "ZongSeJiKuai",
    ["sharp straw"] = "FengLiXiGuan",
    ["delirious"] = "ZhiHuan",
    ["black hole"] = "HeiDong",
    ["mystery gift"] = "ShenMiLiWu",
    ["sprinkler"] = "SaShuiQi",
    ["coupon"] = "YouHuiQuan",
    ["telekinesis"] = "NianLi",
    ["moving box"] = "BanJiaXiang",
    ["mr. me!"] = "WoXianSheng",
    ["sacrificial altar"] = "XianJiTan",
    ["book of the dead"] = "WangLingShu",
    ["broken shovel"] = "PoChanZi",
    ["mom's shovel"] = "MaMaDeChanZi",
    ["mucormycosis"] = "ZhenJunBing",
    ["2spooky"] = "TaiXiaRen",
    ["golden razor"] = "JinTiDao",
    ["sulfur"] = "LiuHuang",
    ["fortune cookie"] = "XingYunBing",
    ["eye sore"] = "YanTong",
    ["120 volt"] = "120Fu",
    ["it hurts"] = "HaoTong",
    ["almond milk"] = "XingRenNai",
    ["rock bottom"] = "ChuDi",
    ["nancy bombs"] = "NanXiZhaDan",
    ["a bar of soap"] = "YiKuaiFeiZao",
    ["blood puppy"] = "XueXiaoGou",
    ["dream catcher"] = "BuMengWang",
    ["paschal candle"] = "YuYueLaZhu",
    ["divine intervention"] = "ShenShengGanYu",
    ["blood oath"] = "XueShi",
    ["playdough cookie"] = "XiangPiNiBingGan",
    ["orphan socks"] = "GuErWa",
    ["eye of the occult"] = "YinMiZhiYan",
    ["immaculate heart"] = "WuXiaZhiXin",
    ["monstrance"] = "ShengTiGuang",
    ["the intruder"] = "RuQinZhe",
    ["dirty mind"] = "ZangXin",
    ["damocles"] = "DaMoKeLiSi",
    ["free lemonade"] = "MianFeiNingMengShui",
    ["spirit sword"] = "ShengJian",
    ["red key"] = "HongYaoShi",
    ["psy fly"] = "LingHunYing",
    ["wavy cap"] = "BoWenMao",
    ["rocket in a jar"] = "GuanZhongHuoJian",
    ["book of virtues"] = "MeiDeZhiShu",
    ["alabaster box"] = "BaiYuHe",
    ["mercurius"] = "ShuiXing",
    ["saturnus"] = "TuXing",
    ["eye drops"] = "YanYaoShui",
    ["act of contrition"] = "ChanHui",
    ["mom's bracelet"] = "MaMaShouZhuo",
    ["the scooper"] = "WaYanShao",
    ["eternal d6"] = "YongHengD6",
    ["bird cage"] = "NiaoLong",
    ["larynx"] = "Hou",
    ["lost soul"] = "MiShiLingHun",
    ["blood bombs"] = "XueZhaDan",
    ["lil dumpy"] = "XiaoBenDan",
    ["bird's eye"] = "NiaoYan",
    ["genesis"] = "ChuangShi",
    ["sharp key"] = "FengLiYaoShi",
    ["mega mush"] = "JuXingMoGu",
    ["death certificate"] = "SiWangZhengMing",
    ["meat cleaver"] = "QieRouDao",
    ["stitches"] = "FengHe",
    ["r key"] = "RJian",
    ["eraser"] = "XiangPiCa",
    ["yuck heart"] = "EXinXin",
    ["urn of souls"] = "LingHunWeng",
    ["magic skin"] = "MoFaPi",
    ["plum flute"] = "LiZiDi",
    ["vade retro"] = "TuiBi",
    ["cube baby"] = "BingKuaiBaoBao",
    ["spin to win"] = "XuanZhuanZhiSheng",
    ["jar of wisps"] = "GuiHuoGuan",
    ["friend finder"] = "XunYouQi",
    ["isaac's tomb"] = "YiSaDeFenMu",
    ["esau jr."] = "XiaoYiSao",
    ["berserk!"] = "KuangBao",
    ["dark arts"] = "HeiMoFa",
    ["abyss"] = "ShenYuan",
    ["suplex!"] = "YangWoJu",
    ["bag of crafting"] = "HeChengDai",
    ["flip"] = "FanZhuan",
    ["lemegeton"] = "HuFu",
    ["sumptorium"] = "XueKu",
    ["recall"] = "ZhaoHui",
    ["hold"] = "RongQi",
    ["keeper's box"] = "DianZhuHe",
    ["everything jar"] = "WanWuGuan",
    ["anima sola"] = "GuHun",
    ["spindown dice"] = "DiJianTou",
    ["gello"] = "JiaoTi",
    ["decap attack"] = "ZhanShouGongJi",
}

-- ====== 补充拼音: 加载 docs/pinyin_items_*.lua (ID-based 表) ======
-- main.lua 内联的 CN_BY_NAME 仅覆盖 ~433 条, 剩余道具从外部文件补全
-- 外部文件用 ID 作 key, 与 name-based 表互补
-- 加载失败(文件不存在/路径错误)不影响 mod 运行, 仅 fallback 到 name 查找
-- 注: 以撒 Lua 沙箱禁用了 debug 库, 不能用 debug.getinfo 获取路径
local CN_BY_ID = {}  -- ID -> pinyin, 从 docs/ 加载
local CN_TRINKET_BY_ID = {}  -- 饰品 ID -> pinyin

do
    -- 用 pcall 包裹, 任何失败都不影响 mod 主流程
    -- 加载方式: Lua require (与 szx/EID 一致, 相对 mod 根目录, 返回 chunk 值)
    -- 历史教训: 游戏 resources/scripts/main.lua 非调试模式禁用 dofile/loadfile/load (L1188-1190),
    --           main.lua 旧代码的 __MODS_DIR__ + dofile 方式必然失败; include 返回值语义不可靠
    --           require 未被禁用, 且 szx/EID 均以此加载数据文件(验证过)
    local function loadPinyinTable(modPath, incPath)
        -- 方式 A: require (与 szx/EID 一致, 未被游戏禁用, 返回 chunk 值)
        -- 方式 B: include (以撒内置, 相对 mod 根, 若 require 不生效时兜底)
        local ok, result = pcall(require, modPath)
        if ok and type(result) == "table" then return result end
        if type(include) == "function" then
            local ok2, result2 = pcall(include, incPath)
            if ok2 and type(result2) == "table" then return result2 end
        end
        return nil
    end

    local function safeLoadPinyin()
        local loaded = false
        -- 道具拼音文件 (相对 mod 根目录, require 用 ./ 前缀+点分隔; include 用完整路径)
        local files = {
            { "./docs.pinyin_items_1_250",  "docs/pinyin_items_1_250.lua" },
            { "./docs.pinyin_items_251_500", "docs/pinyin_items_251_500.lua" },
            { "./docs.pinyin_items_501_732", "docs/pinyin_items_501_732.lua" },
        }
        for _, pair in ipairs(files) do
            local result = loadPinyinTable(pair[1], pair[2])
            if result then
                loaded = true
                for k, v in pairs(result) do
                    if type(k) == "number" then
                        CN_BY_ID[k] = v
                    elseif type(k) == "string" then
                        CN_BY_NAME[k] = CN_BY_NAME[k] or v
                    end
                end
            end
        end
        Isaac.DebugString("[YisaVisualConsole] Pinyin loaded: " .. (loaded and "YES" or "NO") .. ", CN_BY_ID count: " .. (function()
            local n = 0
            for _ in pairs(CN_BY_ID) do n = n + 1 end
            return n
        end)())
        -- 饰品拼音文件 (ID 作 key)
        local trinketResult = loadPinyinTable("./docs.pinyin_trinkets", "docs/pinyin_trinkets.lua")
        local tLoaded = false
        if trinketResult then
            tLoaded = true
            for k, v in pairs(trinketResult) do
                if type(k) == "number" then CN_TRINKET_BY_ID[k] = v end
            end
        end
        Isaac.DebugString("[YisaVisualConsole] Trinket pinyin loaded: " .. (tLoaded and "YES" or "NO") .. ", CN_TRINKET_BY_ID count: " .. (function()
            local n = 0
            for _ in pairs(CN_TRINKET_BY_ID) do n = n + 1 end
            return n
        end)())
    end
    pcall(safeLoadPinyin)
end
-- 收藏页只保留强力道具，且每个都有拼音名。ID 已经 tboi.com 核实
local REC_ITEM_SET = {
    -- 被动强力
    [1]=true, [2]=true, [4]=true, [6]=true, [12]=true,
    [114]=true, [118]=true, [149]=true, [169]=true, [182]=true,
    [190]=true, [196]=true, [210]=true, [233]=true, [234]=true,
    [237]=true, [245]=true, [395]=true, [399]=true,
    [400]=true, [401]=true,
    -- 主动强力 (经典: 飞行/Boss秒杀/无敌/伤害/AOE)
    -- ID 已按官方 resources/scripts/enums.lua 校正 (v1.0.1)
    [33]=true,   -- The Bible (飞行, 撒旦秒杀)
    [34]=true,   -- The Book of Belial (伤害 buff)
    [35]=true,   -- The Necronomicon (AOE 伤害)
    [44]=true,   -- Teleport (传送)
    [77]=true,   -- My Little Unicorn (无敌冲刺)
    [58]=true,   -- Book of Shadows (短暂无敌)
    [78]=true,   -- Book of Revelations (保证恶魔房)
    [126]=true,  -- Razor Blade (自伤换伤害)
    [441]=true,  -- Mega Blast (全屏激光)
    [352]=true,  -- Glass Cannon (玻璃大炮)
    -- AB+ 主动强力 (骰子/复制/重摇系)
    [419]=true,  -- Teleport 2.0 (定向传送)
    [105]=true,  -- D6 (重摇房间道具)
    [286]=true,  -- Blank Card (复制卡牌)
    [287]=true,  -- Book of Secrets (宝图/指南针等)
    [283]=true,  -- D100 (全重摇)
    [291]=true,  -- Flush! (冲水, 秒杀便便敌人)
    [292]=true,  -- Satanic Bible (黑心)
    [298]=true,  -- Unicorn Stump (无敌)
    [166]=true,  -- D20 (重摇 pickups)
    -- Repentance 主动强力
    [584]=true,  -- Book of Virtues (主动道具配随从)
    [704]=true,  -- Berserk! (狂暴)
    [545]=true,  -- Book of the Dead (死灵书, 召唤骷髅)
    [722]=true,  -- Anima Sola (孤魂铁索, 定身敌人; 原名误记 Fiendish Chain)
    [652]=true,  -- Cube Baby (冰冻推敌)
    [653]=true,  -- Vade Retro (退避, 推开敌人)
    [579]=true,  -- Spirit Sword (圣剑, 近战)
}

-- ====== Recommended trinkets (S/A-tier, IDs verified) ======
-- 收藏页只保留强力饰品，且每个都有拼音名。ID 经 strategywiki 核实
local REC_TRINKET_SET = {
    [3]=true, [7]=true, [13]=true, [14]=true, [19]=true, [20]=true,
    [26]=true, [27]=true, [35]=true, [37]=true, [39]=true, [42]=true,
    [46]=true, [49]=true, [50]=true, [52]=true, [53]=true,
}

-- ====== Trinket pinyin mapping (基于英文名，不依赖 ID) ======
-- 拼音规则: camelCase, ASCII-only (Isaac.RenderText 不支持 Unicode)
-- 数据来源: docs/pinyin_trinkets.lua (ID 1-188, ID 47 obsolete 已跳过)
local CN_TRINKET_BY_NAME = {
    ["swallowed penny"] = "TunXiaDeYingBi",
    ["petrified poop"] = "ShiHuaDeBianBian",
    ["aaa battery"] = "AAADianChi",
    ["broken remote"] = "SunHuaiDeYaoKongQi",
    ["purple heart"] = "ZiXinXunZhang",
    ["broken magnet"] = "SunHuaiDeCiTie",
    ["rosary bead"] = "NianZhu",
    ["cartridge"] = "YouXiKaDai",
    ["pulse worm"] = "MaiChongChong",
    ["wiggle worm"] = "NiuDongChong",
    ["ring worm"] = "HuanChong",
    ["flat worm"] = "BianChong",
    ["store credit"] = "DianDai",
    ["callus"] = "LaoJian",
    ["lucky rock"] = "XingYunShi",
    ["mom's toenail"] = "MaMaDeJiaoZhiJia",
    ["black lipstick"] = "HeiSeKouHong",
    ["bible tract"] = "ShengJingChuanDan",
    ["paper clip"] = "HuiXingZhen",
    ["monkey paw"] = "HouZhao",
    ["mysterious paper"] = "ShenMiDeZhi",
    ["daemon's tail"] = "EMoDeWeiBa",
    ["missing poster"] = "XunRenQiShi",
    ["butt penny"] = "PiGuYingBi",
    ["mysterious candy"] = "ShenMiTangGuo",
    ["hook worm"] = "GouChong",
    ["whip worm"] = "BianChong",
    ["broken ankh"] = "SunHuaiDeShengMingZhiFu",
    ["fish head"] = "YuTou",
    ["pinky eye"] = "HongYanBing",
    ["push pin"] = "TuDing",
    ["liberty cap"] = "ZiYouMao",
    ["umbilical cord"] = "QiDai",
    ["child's heart"] = "HaiZiDeXin",
    ["curved horn"] = "WanJiao",
    ["rusted key"] = "ShengXiuDeYaoShi",
    ["goat hoof"] = "YangTi",
    ["mom's pearl"] = "MaMaDeZhenZhu",
    ["cancer"] = "JuXieZuo",
    ["red patch"] = "HongSeBuDing",
    ["match stick"] = "HuoChaiGun",
    ["lucky toe"] = "XingYunZhi",
    ["cursed skull"] = "BeiZuZhouDeTouGu",
    ["safety cap"] = "AnQuanMao",
    ["ace of spades"] = "HeiTaoA",
    ["isaac's fork"] = "YiSaDeChaZi",
    ["missing page"] = "QueShiDeYeMian",
    ["bloody penny"] = "XueXingYingBi",
    ["burnt penny"] = "ShaoJiaoYingBi",
    ["flat penny"] = "PingBanYingBi",
    ["counterfeit penny"] = "JiaYingBi",
    ["tick"] = "PiChong",
    ["isaac's head"] = "YiSaDeTou",
    ["maggy's faith"] = "MaJiDeXinYang",
    ["judas' tongue"] = "YouDaDeSheTou",
    ["???'s soul"] = "SanWenHaoDeLingHun",
    ["samson's lock"] = "CanSunDeSuo",
    ["cain's eye"] = "GaiYinDeYan",
    ["eve's bird foot"] = "XiaWaDeNiaoJiao",
    ["left hand"] = "ZuoShou",
    ["shiny rock"] = "ShanLiangDeShiTou",
    ["safety scissors"] = "AnQuanJianDao",
    ["rainbow worm"] = "CaiHongChong",
    ["tape worm"] = "TaoChong",
    ["lazy worm"] = "LanDuoChong",
    ["cracked dice"] = "PoLieDeTouZi",
    ["super magnet"] = "ChaoJiCiTie",
    ["faded polaroid"] = "TuiSeDeBaoLiLai",
    ["louse"] = "ShiZi",
    ["bob's bladder"] = "BaoBoDeBangGuang",
    ["watch battery"] = "ShouBiaoDianChi",
    ["blasting cap"] = "QiBaoMao",
    ["stud finder"] = "TanZhuQi",
    ["error"] = "CuoWu",
    ["poker chip"] = "PuKeChouMa",
    ["blister"] = "ShuiPao",
    ["second hand"] = "MiaoZhen",
    ["endless nameless"] = "WuMingWuJin",
    ["black feather"] = "HeiSeYuMao",
    ["blind rage"] = "MangMuFenNu",
    ["golden horse shoe"] = "JinSeMaTiTie",
    ["store key"] = "ShangDianYaoShi",
    ["rib of greed"] = "TanLanZhiLei",
    ["karma"] = "YeBao",
    ["lil larva"] = "XiaoYouChong",
    ["mom's locket"] = "MaMaDeXiaoHe",
    ["no"] = "Fou",
    ["child leash"] = "ErTongQianYinSheng",
    ["brown cap"] = "ZongSeMoGu",
    ["meconium"] = "TaiFen",
    ["cracked crown"] = "PoLieDeWangGuan",
    ["used diaper"] = "YongGuoDeNiaoBu",
    ["fish tail"] = "YuWei",
    ["black tooth"] = "HeiYa",
    ["ouroboros worm"] = "XianWeiSheChong",
    ["tonsil"] = "BianTaoTi",
    ["nose goblin"] = "BiGeBuLin",
    ["super ball"] = "TanLiQiu",
    ["vibrant bulb"] = "MingLiangDeDengPao",
    ["dim bulb"] = "AnDanDeDengPao",
    ["fragmented card"] = "PoSuiDeKaPai",
    ["equality"] = "PingDeng",
    ["wish bone"] = "XuYuanGu",
    ["bag lunch"] = "BianDang",
    ["lost cork"] = "DiuShiDeRuanMuSai",
    ["crow heart"] = "WuYaDeXin",
    ["walnut"] = "HeTao",
    ["duct tape"] = "QiangLiJiaoDai",
    ["silver dollar"] = "YinYuan",
    ["bloody crown"] = "XueXingWangGuan",
    ["pay to win"] = "HuaQianQuSheng",
    ["locust of wrath"] = "FenNuHuangChong",
    ["locust of pestilence"] = "WenYiHuangChong",
    ["locust of famine"] = "JiHuangHuangChong",
    ["locust of death"] = "SiWangHuangChong",
    ["locust of conquest"] = "ZhengFuHuangChong",
    ["bat wing"] = "BianFuChiBang",
    ["stem cell"] = "GanXiBao",
    ["hairpin"] = "FaJia",
    ["wooden cross"] = "MuShiZiJia",
    ["butter"] = "HuangYou",
    ["filigree feathers"] = "JinYinSiYuMao",
    ["door stop"] = "MenDang",
    ["extension cord"] = "YanChangXian",
    ["rotten penny"] = "FuLanYingBi",
    ["baby bender"] = "WanQuYingEr",
    ["finger bone"] = "ZhiGu",
    ["jaw breaker"] = "SuiEQi",
    ["chewed pen"] = "YaoGuoDeBi",
    ["blessed penny"] = "ZhuFuYingBi",
    ["broken syringe"] = "SunHuaiDeZhuSheQi",
    ["short fuse"] = "DuanYinXian",
    ["gigante bean"] = "JuDou",
    ["lighter"] = "DaHuoJi",
    ["broken padlock"] = "SunHuaiDeGuaSuo",
    ["myosotis"] = "WuWangCao",
    ["m"] = "M",
    ["teardrop charm"] = "LeiDiHuFu",
    ["apple of sodom"] = "SuoDuoMuDePingGuo",
    ["forgotten lullaby"] = "BeiYiWangDeYaoLanQu",
    ["beth's faith"] = "BoSiDeXinYang",
    ["old capacitor"] = "JiuDianRong",
    ["brain worm"] = "NaoChong",
    ["perfection"] = "WanMei",
    ["devil's crown"] = "EMoWangGuan",
    ["charged penny"] = "ChongDianYingBi",
    ["friendship necklace"] = "YouYiXiangLian",
    ["panic button"] = "YingJiAnNiu",
    ["blue key"] = "LanYaoShi",
    ["flat file"] = "BianCuo",
    ["telescope lens"] = "WangYuanJingJingPian",
    ["mom's lock"] = "MaMaDeSuo",
    ["dice bag"] = "TouZiDai",
    ["holy crown"] = "ShenShengWangGuan",
    ["mother's kiss"] = "MuQinZhiWen",
    ["torn card"] = "SiLieDeKaPai",
    ["torn pocket"] = "SiLieDeKouDai",
    ["gilded key"] = "DuJinYaoShi",
    ["lucky sack"] = "XingYunDai",
    ["wicked crown"] = "XieEWangGuan",
    ["azazel's stump"] = "ASaZiLeDeCanZhi",
    ["dingle berry"] = "FenMei",
    ["ring cap"] = "HuanGai",
    ["nuh uh"] = "EnHeng",
    ["modeling clay"] = "XiangPiNi",
    ["polished bone"] = "PaoGuangDeGuTou",
    ["hollow heart"] = "KongXinXinZang",
    ["kid's drawing"] = "HaiZiDeHua",
    ["crystal key"] = "ShuiJingYaoShi",
    ["keeper's bargain"] = "ShouHuZheDeJiaoYi",
    ["cursed penny"] = "ZuZhouYingBi",
    ["your soul"] = "NiDeLingHun",
    ["number magnet"] = "ShuZiCiTie",
    ["strange key"] = "QiGuaiDeYaoShi",
    ["lil clot"] = "XiaoNingKuai",
    ["temporary tattoo"] = "LinShiWenShen",
    ["swallowed m80"] = "TunXiaDeM80",
    ["rc remote"] = "YaoKongShouBing",
    ["found soul"] = "ZhaoDaoDeLingHun",
    ["expansion pack"] = "KuoZhanBao",
    ["beth's essence"] = "BoSiDeJingHua",
    ["the twins"] = "ShuangBaoTai",
    ["adoption papers"] = "ShouYangWenJian",
    ["cricket leg"] = "XiShuaiTui",
    ["apollyon's best friend"] = "YaBoLunDeZhiYou",
    ["broken glasses"] = "PoSunDeYanJing",
    ["ice cube"] = "BingKuai",
}

-- ====== Card pinyin mapping (基于 ID, 不依赖名称格式) ======
-- 注: config:GetCard(id).Name 实际返回纯名称如 "The Fool"(不带 "0 - " 前缀),
-- 因此用 ID 作 key 最可靠, 与 classifyCard() 的 ID 范围分类一致
-- ID 范围参考 EID descriptions/names/en_us.lua
local CN_CARD_BY_ID = {
    -- 塔罗牌 (1-22)
    [1]="YuZhe", [2]="MoShuShi", [3]="NvJiaoHuang", [4]="NvDi", [5]="HuangDi",
    [6]="JiaoHuang", [7]="LianRen", [8]="ZhanChe", [9]="ZhengYi", [10]="YinZhe",
    [11]="MingYunZhiLun", [12]="LiLiang", [13]="DaoDiaoRen", [14]="SiShen",
    [15]="JieZhi", [16]="EMo", [17]="GaoTa", [18]="XingXing", [19]="YueLiang",
    [20]="TaiYang", [21]="ShenPan", [22]="ShiJie",
    -- 扑克牌 (23-31, 特殊)
    [23]="MeiHua2", [24]="FangKuai2", [25]="HeiTao2", [26]="HongXin2",
    [27]="MeiHuaA", [28]="FangKuaiA", [29]="HeiTaoA", [30]="HongXinA",
    [31]="GuiPai",
    -- 符文 (32-41)
    [32]="HaJiaLaZi", [33]="JieLa", [34]="EWaZi", [35]="DaGaZi", [36]="AnSuZi",
    [37]="PeiRuo", [38]="BeiKaNuo", [39]="AErJiZi", [40]="KongBai", [41]="HeiFuWen",
    -- 特殊卡 (42-55)
    [42]="HunDunKa", [43]="XinYongKa", [44]="GuiZeKa", [45]="RenXingKa",
    [46]="ZiShaZhiWang", [47]="MianFeiChuYu", [48]="WenHaoKa", [49]="ZhiZhenSuiPian",
    [50]="JinJiLianXi", [51]="ShengKa", [52]="JuDaShengZhang", [53]="GuDaiHuiYi",
    [54]="ShiDaiManBu", [55]="FuWenSuiPian",
    -- 反转塔罗牌 (56-77, 名称带 ?)
    [56]="YuZheF", [57]="MoShuShiF", [58]="NvJiaoHuangF", [59]="NvDiF", [60]="HuangDiF",
    [61]="JiaoHuangF", [62]="LianRenF", [63]="ZhanCheF", [64]="ZhengYiF", [65]="YinZheF",
    [66]="MingYunF", [67]="LiLiangF", [68]="DaoDiaoF", [69]="SiShenF",
    [70]="JieZhiF", [71]="EMoF", [72]="GaoTaF", [73]="XingXingF", [74]="YueLiangF",
    [75]="TaiYangF", [76]="ShenPanF", [77]="ShiJieF",
    -- 特殊 (78-80)
    [78]="LieKaiDeYaoShi", [79]="HongXinWangHou", [80]="BianSePai",
    -- 灵魂石 (81-97)
    [81]="YiSaHun", [82]="MoDaLaHun", [83]="GaiYinHun", [84]="YouDaHun",
    [85]="LanYingHun", [86]="XiaWaHun", [87]="CanSunHun", [88]="YaSaHun",
    [89]="LaSaLuHun", [90]="YiDengHun", [91]="MiShiZheHun", [92]="LiLiSiHun",
    [93]="ShouHuZheHun", [94]="YaBoLunHun", [95]="BeiWangZheHun",
    [96]="BoDaNiHun", [97]="YaGeYuYiSaoHun",
}

-- ====== Helper: text-only rendering (NO Sprite, pcall cannot catch C++ crash) ======
function drawText(t, x, y, col, centered)
    local px = x
    if centered then
        px = x - math.floor(Isaac.GetTextWidth(t) / 2)
    end
    local c = col or C.text
    Isaac.RenderText(t, math.floor(px), math.floor(y), c.R, c.G, c.B, c.A)
end

-- ====== drawRect: 实心背景渲染已禁用 ======
-- 历史教训 (v1.0.2 实测闪退): 此环境 Sprite:Load + Sprite:Render 不可靠
-- 四轮排查最终结论是禁用全部 Sprite 调用 (getPixel/getItemSprite 均已移除),
-- 面板只能纯文本布局 (Isaac.RenderText 不支持 Unicode/背景色)
-- 选中行高亮改用文字前缀 ">" + 金色实现 (见 renderTab1-4), 见 drawText
-- 保留空函数签名: 调用点无需改动, 安全 no-op
function drawRect(x, y, w, h, col)
    -- 空实现: 不使用 Sprite (避免 C++ 层崩溃, pcall 包不住)
end

function drawBox(x, y, w, h, bgCol, borderCol)
    -- 强制整数：Lua 5.3 的 string.rep 不接受浮点数（如 95.25）会抛错
    -- 控制台页按钮宽度 bw=(w-6)/4=97.25 是浮点数，会导致整个 render 中断
    w = math.floor(w)
    h = math.floor(h)
    -- 顶部边框
    local top = "+"..string.rep("-", w-2).."+"
    drawText(top, x, y, borderCol)
    -- 底部边框
    drawText(top, x, y+h-1, borderCol)
    -- 左右边框
    -- v1.1.27: 回退 v1.1.26 的 A1 合并方案 —— RenderText 成本与字符串长度成正比,
    -- "|"+rep(" ",w-2)+"|" 宽字符串使每帧渲染字符数从 ~500 暴增到 ~63K,
    -- 实测打开面板后帧率暴跌(用户反馈变卡/列表迟迟不出现)。
    -- 保持每行两个短竖线 (2 字符/行), 正确优化方向是减少 drawBox 调用点而非合并字符串。
    for dy = 1, h-2 do
        drawText("|", x, y+dy, borderCol)
        drawText("|", x+w-1, y+dy, borderCol)
    end
end

-- ====== Item icon sprite cache (disabled) ======
-- getItemSprite/getTrinketSprite disabled (Sprite:Load crashes)
-- local ITEM_SPRITES = {}
-- local TRINKET_SPRITES = {}

-- ====== Card category classification (基于 ID 范围，名称仅作辅助) ======
-- 返回: "tarot"=塔罗, "reversed"=反转, "rune"=符文, "soul"=灵魂石, "special"=特殊
-- qfilter 对应: -4=塔罗, -5=反转, -6=符文, -7=灵魂石, -8=特殊
-- ID 范围参考 EID descriptions/names/en_us.lua:
--   1-22 = 塔罗牌 (0-XXI, 22 = Universe in Rep+)
--   23-31 = 扑克牌 (特殊)
--   32-41 = 符文 (Hagalaz~Algiz + Blank/Black Rune)
--   42-55 = 特殊卡 (Chaos/Credit/Rules/.../Rune Shard)
--   56-77 = 反转塔罗牌 (0?~XXI?)
--   78-80 = 特殊 (Cracked Key/Queen of Hearts/Wild Card)
--   81-97 = 灵魂石 (Soul of ...)
function classifyCard(name, id)
    if not id then return "special" end
    -- 灵魂石: 81-97
    if id >= 81 and id <= 97 then return "soul" end
    -- 反转塔罗: 56-77
    if id >= 56 and id <= 77 then return "reversed" end
    -- 符文: 32-41
    if id >= 32 and id <= 41 then return "rune" end
    -- 塔罗牌: 1-22
    if id >= 1 and id <= 22 then return "tarot" end
    -- 其他: 特殊
    return "special"
end

-- ====== Database init (safe, incremental) ======
local dbInitIdx = 1
function initDB()
    if DB.ready then return end
    local ok = pcall(function()
        local config = Isaac.GetItemConfig()
        if not config then return end
        -- Incremental init: 50 IDs per frame to avoid blocking/crash
        -- 1-800: collectibles, 801-1000: trinkets, 1001-1100: cards
        local startIdx = dbInitIdx
        local endIdx = math.min(dbInitIdx + 49, 1100)
        for id = startIdx, endIdx do
            if id <= 800 then
                local item = config:GetCollectible(id)
                if item then
                    local itemName = item.Name or ""
                    -- 拼音查找: 优先用 ID (cn_rep+ mod 可能修改 Name 为中文, 导致 name 表匹配失败)
                    local cn = CN_BY_ID[id] or CN_BY_NAME[itemName:lower()]
                    -- 调试: 输出前 3 个道具的 Name, 排查 cn_rep+ 是否修改了名称
                    if id <= 3 then
                        Isaac.DebugString("[YisaVisualConsole] Item " .. id .. " Name='" .. itemName .. "' cn=" .. tostring(cn))
                    end
                    table.insert(DB.allItems, {
                        id = id,
                        name = itemName,
                        quality = item.Quality or 0,
                        cn = cn,
                        -- ItemType 枚举: ITEM_PASSIVE=1, ITEM_FAMILIAR=2, ITEM_ACTIVE=3
                        -- 主动道具: item.Type == ItemType.ITEM_ACTIVE (3)
                        -- 被动道具: item.Type != ITEM_ACTIVE (含被动、随从)
                        isActive = (item.Type == ItemType.ITEM_ACTIVE),
                    })
                end
            elseif id <= 1000 then
                local trinketId = id - 800
                local trinket = config:GetTrinket(trinketId)
                if trinket then
                    -- 拼音查找: 优先用 ID (cn_rep+ 可能修改 Name)
                    local tname = trinket.Name or ""
                    local tcn = CN_TRINKET_BY_ID[trinketId] or CN_TRINKET_BY_NAME[tname:lower()]
                    table.insert(DB.allTrinkets, {
                        id = trinketId,
                        name = tname,
                        quality = trinket.Quality or 0,
                        cn = tcn,
                    })
                end
            else
                -- 卡牌：ID 1-100，使用 config:GetCard(id)
                local cardId = id - 1000
                local card = config:GetCard(cardId)
                if card then
                    local cname = card.Name or ""
                    table.insert(DB.allCards, {
                        id = cardId,
                        name = cname,
                        -- 卡牌拼音优先用 ID 查找 (config:GetCard().Name 格式不确定)
                        cn = CN_CARD_BY_ID[cardId],
                        category = classifyCard(cname, cardId),
                    })
                end
            end
        end
        dbInitIdx = endIdx + 1
        if dbInitIdx > 1100 then
            DB.ready = true
        end
    end)
    if not ok then DB.ready = true end -- On error, mark as done to prevent retry
end

function filterItems(s, qfilter, isActiveOnly)
    local base
    -- 先按主动/被动过滤
    if isActiveOnly then
        base = {}
        for _, v in ipairs(DB.allItems) do
            if v.isActive then table.insert(base, v) end
        end
    else
        base = {}
        for _, v in ipairs(DB.allItems) do
            if not v.isActive then table.insert(base, v) end
        end
    end
    -- 再按常用/品质过滤
    if qfilter == -2 then
        local r = {}
        for _, v in ipairs(base) do
            if REC_ITEM_SET[v.id] then table.insert(r, v) end
        end
        base = r
    elseif qfilter and qfilter >= 0 then
        local r = {}
        for _, v in ipairs(base) do
            if v.quality == qfilter then table.insert(r, v) end
        end
        base = r
    end
    if not s or s == "" then return base end
    local r = {}
    for _, v in ipairs(base) do
        if matchItem(v, s) then
            table.insert(r, v)
        end
    end
    return r
end

function filterTrinkets(s, qfilter)
    local base = DB.allTrinkets
    if qfilter == -2 then
        base = {}
        for _, v in ipairs(DB.allTrinkets) do
            if REC_TRINKET_SET[v.id] then table.insert(base, v) end
        end
    elseif qfilter and qfilter >= 0 then
        base = {}
        for _, v in ipairs(DB.allTrinkets) do
            if v.quality == qfilter then table.insert(base, v) end
        end
    end
    if not s or s == "" then return base end
    local r = {}
    for _, v in ipairs(base) do
        if matchItem(v, s) then
            table.insert(r, v)
        end
    end
    return r
end

-- 卡牌筛选：按类别 + 搜索关键字过滤
-- qfilter 对应: -3=全部, -4=塔罗, -5=反转, -6=符文, -7=灵魂石, -8=特殊
function filterCards(s, qfilter)
    local catMap = {
        [-4] = "tarot",
        [-5] = "reversed",
        [-6] = "rune",
        [-7] = "soul",
        [-8] = "special",
    }
    local cat = catMap[qfilter]
    local base = DB.allCards
    if cat then
        base = {}
        for _, v in ipairs(DB.allCards) do
            if v.category == cat then table.insert(base, v) end
        end
    end
    if not s or s == "" then return base end
    local r = {}
    for _, v in ipairs(base) do
        if matchItem(v, s) then
            table.insert(r, v)
        end
    end
    return r
end

-- ====== Get display name: CN pinyin if available, else English name ======
function getDisplayName(item)
    if item.cn then return item.cn end
    return item.name
end

-- ====== Search helpers (P0-1 / P0-2) ======
-- plain=true：把 needle 当作字面量，不解析为 Lua pattern，避免 % [ * + 崩溃
local function safeSubstr(haystack, needle)
    return haystack:find(needle, 1, true)
end

-- 统一「按名/按 ID」匹配：数字 ID 精确相等，文字名纯子串匹配
local function matchItem(item, s)
    if s == "" then return true end
    local asNum = tonumber(s)
    if asNum then
        return item.id == asNum
    end
    return safeSubstr(item.name:lower(), s:lower()) ~= nil
end

-- 重算结果后裁剪 sel，防止筛选后 sel 越界取 nil (P1-3)
local function clampSel(tab)
    local n = #tab.results
    if n <= 0 then
        tab.sel = 1
    else
        tab.sel = math.max(1, math.min(tab.sel, n))
    end
end

-- ====== List tab configs (P2 重构: 数据驱动, 消除 renderTab1-4 重复) ======
-- 品质/分类档位顺序, 供渲染与导航共用 (评审文档 §2.8)
local LIST_QUALITY_ORDER  = {-2, 4, 3, 2, 1, 0, -1}
local LIST_QUALITY_LABELS = {"CYong", "Q4", "Q3", "Q2", "Q1", "Q0", "All"}
local CARD_ORDER  = {-4, -5, -6, -7, -8}
local CARD_LABELS = {"TaLuo", "FanZhuan", "FuWen", "HunShi", "TeShu"}
local TRINKET_ORDER  = {-2, -1}
local TRINKET_LABELS = {"CYong", "All"}

-- ====== filter 结果缓存 (评审文档 §2.11): 仅 search/qfilter 变化时重算 ======
-- 每个 tab 的 t.results 缓存: t._key = search.."|"..qfilter, t._cached = results
local function getResults(t, filterFn, extra)
    local key = (t.search or "") .. "|" .. tostring(t.qfilter) .. "|" .. tostring(extra or "")
    -- DB 增量构建期间结果不完整 (initDB 每帧只建 50 个 ID), 不缓存, 每帧重算,
    -- 直到 DB.ready 后结果才稳定, 此时才写缓存 (修复 v1.1.3: 面板刚打开只显示几排)
    if DB.ready and t._key == key and t._cached then return t._cached end
    local results
    if extra ~= nil then
        results = filterFn(t.search, t.qfilter, extra)
    else
        results = filterFn(t.search, t.qfilter)
    end
    if DB.ready then
        t._key = key
        t._cached = results
    else
        t._key = nil
        t._cached = nil
    end
    return results
end

-- ====== 通用列表渲染 (P2 重构: 替代 renderTab1-4 主体, 行为不变) ======
-- cfg: { labels=档位标签表, values=档位值表, filter=筛选函数, extra=filter 额外参数,
--        showQuality=是否显示品质色条+Q标签 }
local ROW_H = 12
function renderList(t, x, y, w, h, cfg)
    t.results = getResults(t, cfg.filter, cfg.extra)
    clampSel(t)

    -- 档位条 (品质/卡牌分类/常用-全部)
    local qLabels = cfg.labels
    local qValues = cfg.values
    local qbw = w / #qLabels
    for i, ql in ipairs(qLabels) do
        local qx = x + (i-1) * qbw
        local qv = qValues[i]
        local isAct = (t.qfilter == qv)
        local bgCol = isAct and (C.q[qv] or C.tabAct) or C.tab
        drawRect(qx, y, qbw-1, 14, bgCol)
        if not isAct then drawRect(qx, y+13, qbw-1, 1, C.border) end
        drawText(ql, qx+qbw/2, y+3, isAct and C.text or C.dim, true)
    end

    -- Search bar
    local sy = y + 16
    local dt = t.search
    if t.active and math.floor(Game():GetFrameCount()/20)%2==0 then dt = dt.."|" end
    drawBox(x, sy, w, 14, C.search, C.border)
    drawText("S:"..dt, x+3, sy+3, t.active and C.text or C.dim)
    drawText(#t.results.."", x+w-30, sy+3, C.dim)

    -- 列表区 (选中项居中 + 边界保护, 与原 renderTab1-4 一致)
    local ly = sy + 16
    local lh = h - 32 - 36
    local maxOff = math.max(0, #t.results * ROW_H - lh)
    local vis = math.floor(lh / ROW_H)
    local centerOff = (t.sel - 1) * ROW_H - math.floor((lh - ROW_H) / 2)
    t.off = math.max(0, math.min(centerOff, maxOff))
    if (t.sel-1) * ROW_H - t.off < 0 then t.off = (t.sel-1) * ROW_H end
    if (t.sel-1) * ROW_H - t.off >= lh then t.off = (t.sel-1) * ROW_H - lh + ROW_H end
    t.off = math.max(0, math.min(t.off, maxOff))

    drawBox(x, ly, w, lh, C.item, C.border)
    local si = math.floor(t.off / ROW_H) + 1
    local ei = math.min(si + vis, #t.results)

    for i = si, ei do
        local item = t.results[i]
        if not item then break end
        local iy = ly + (i-1)*ROW_H - t.off
        if iy+ROW_H > ly and iy < ly+lh then
            local isSel = (i == t.sel)
            local bg = isSel and C.itemSel or (i%2==0 and C.itemAlt or C.item)
            drawRect(x, iy, w, ROW_H, bg)
            if cfg.showQuality then
                drawRect(x+1, iy+1, 2, ROW_H-2, C.q[item.quality] or C.dim)
            else
                drawRect(x+1, iy+1, 2, ROW_H-2, C.dim)
            end
            local idStr = string.format("%3d", item.id)
            -- 光标区: ">" 在 x+2 (约 8px 宽), ID 从 x+12 起, 互不重叠
            drawText(idStr, x+12, iy+2, C.dim)
            local displayName = getDisplayName(item)
            -- 名称截断长度随面板宽度动态调整: 名称 x+42 起, Q 标签 x+w-18 起,
            -- 可用 (w-60)px ≈ (w-62)/8 字符, 保证窄面板 (480 下 w=255) 不碰 Q 标签 (v1.1.10)
            local nameMax = math.max(8, math.floor((w - 62) / 8))
            if #displayName > nameMax then displayName = displayName:sub(1, nameMax) end
            if isSel then drawText(">", x+2, iy+2, C.title) end
            drawText(displayName, x+42, iy+2, isSel and C.title or C.text)
            if cfg.showQuality then
                drawText("Q"..item.quality, x+w-18, iy+2, C.q[item.quality] or C.dim)
            end
        end
    end

    if #t.results * ROW_H > lh and maxOff > 0 then
        local bh = math.max(15, lh*lh/(#t.results*ROW_H))
        local by = ly + (t.off/maxOff)*(lh-bh)
        drawRect(x+w-4, by, 4, bh, C.scroll)
    end

    -- 选中项详情 (Tab1/2 带 Q, Tab3/4 不带, 与原行为一致)
    local selItem = t.results[t.sel]
    if selItem then
        -- 详情行名称也按宽度截断: 前缀 "> id: " 约 6 字符 + 后缀 " Qn" 约 3 字符 (v1.1.10)
        local selName = getDisplayName(selItem)
        local selMax = math.max(8, math.floor((w - 3 - 6 * 8 - 3 * 8) / 8))
        if #selName > selMax then selName = selName:sub(1, selMax) end
        if cfg.showQuality then
            drawText("> "..selItem.id..":"..selName.." Q"..selItem.quality, x+3, y+h-10, C.title)
        else
            drawText("> "..selItem.id..":"..selName, x+3, y+h-10, C.title)
        end
    end
end

-- Tab 配置: 每个列表页 = 数据 + 渲染差异 (P2 重构: 新增 Tab 只需加一条)
local LIST_CFG = {
    [1] = { labels=LIST_QUALITY_LABELS, values=LIST_QUALITY_ORDER, filter=filterItems, extra=false,  showQuality=true  },
    [2] = { labels=LIST_QUALITY_LABELS, values=LIST_QUALITY_ORDER, filter=filterItems, extra=true,   showQuality=true  },
    [3] = { labels=CARD_LABELS,         values=CARD_ORDER,         filter=filterCards,  extra=nil,    showQuality=false },
    [4] = { labels=TRINKET_LABELS,      values=TRINKET_ORDER,      filter=filterTrinkets, extra=nil,  showQuality=false },
}

-- Tab5 工作台快捷指令 (v1.1.26 B1: 渲染与执行共用一份, 改命令只需改这里)
local LIST_SHORTCUTS = {
    {"WuDi", "debug 3"}, {"ChongNeng", "debug 8"},
    {"YaoChi99", "lua_keys99"}, {"ZhaDan99", "lua_bombs99"},
    {"JinBi99", "lua_coins99"}, {"ManXue", "lua_fullhp"},
    {"QingGuai", "debug 10"}, {"XiaYiCeng", "stage 1"},
    {"JiaXue", "lua_addheart"}, {"JiaXingYun", "lua_addluck"},
}

-- 标题栏档位标签 (v1.1.26 A2: 提为常量, 避免 onRender 每帧建表)
local TITLE_Q       = {[-2]="ChangYong", [4]="Q4", [3]="Q3", [2]="Q2", [1]="Q1", [0]="Q0", [-1]="All"}
local TITLE_CARD    = {[-4]="TaLuo", [-5]="FanZhuan", [-6]="FuWen", [-7]="HunShi", [-8]="TeShu"}
local TITLE_TRINKET = {[-2]="ChangYong", [-1]="All"}

-- ====== Render Tab 5: Console ======
function renderTab5(x, y, w, h)
    local t = TAB[5]
    local shortcuts = LIST_SHORTCUTS   -- v1.1.26 B1: 渲染与执行共用一份

    local bw = (w - 6) / 4
    for i, sc in ipairs(shortcuts) do
        local col = (i-1) % 4
        local row = math.floor((i-1) / 4)
        local bx = x + col * (bw + 2)
        local by = y + row * 22
        local isSel = (i == t.sel)
        drawBox(bx, by, bw, 20, isSel and C.itemSel or C.tab, C.border)
        if isSel then
            drawText(">", bx+2, by+6, C.title)
        end
        drawText(sc[1], bx+bw/2, by+5, isSel and C.text or C.dim, true)
    end

    -- Input line (3 行按钮后留 6px 间距)
    local iy = y + 22 * 3 + 6
    drawBox(x, iy, w, 14, C.search, C.border)
    local dt = t.input
    if t.active and math.floor(Game():GetFrameCount()/20)%2==0 then dt = dt.."|" end
    drawText(">"..dt, x+3, iy+3, C.text)

    -- Output
    local oy = iy + 16
    local oh = h - 48 - 16
    drawBox(x, oy, w, oh, C.item, C.border)
    local maxLines = math.floor(oh / 12)
    local startIdx = math.max(1, #t.output - maxLines + 1)
    for i = startIdx, #t.output do
        local line = t.output[i]
        if line then
            local ly2 = oy + (i - startIdx) * 12
            drawText(line.text, x+3, ly2+2, line.isCmd and C.title or C.text)
        end
    end
end

-- Tab 渲染表 (v1.1.26 B4: 数据驱动, 替代 renderTab1-4 薄封装 + onRender if 链;
-- 新增 Tab 只需在 LIST_CFG 加配置 + 此处加一条; renderTab5 为全局函数, 定义在前)
local RENDER_TABS = {
    function(x, y, w, h) renderList(TAB[1], x, y, w, h, LIST_CFG[1]) end,
    function(x, y, w, h) renderList(TAB[2], x, y, w, h, LIST_CFG[2]) end,
    function(x, y, w, h) renderList(TAB[3], x, y, w, h, LIST_CFG[3]) end,
    function(x, y, w, h) renderList(TAB[4], x, y, w, h, LIST_CFG[4]) end,
    renderTab5,
}

-- ====== Main render ======
-- 面板位置动态计算 (v1.1.9): 用 Isaac.GetScreenWidth() 自适应任何逻辑分辨率
-- x = 屏幕宽/3 + 5 (紧贴左侧 EID 图鉴约 1/3 右边缘), w = 屏幕宽 - x - 10 (右边缘留 10px, 永不超屏)
function mod.onRender()
    if not WIN.visible then return end

    local sw = Isaac.GetScreenWidth()
    -- x: 图鉴右边缘贴合点 (实测 480 逻辑宽下 = 215, 即 44.8% 宽度; 图鉴比 1/3 宽)
    -- w: 动态 = 屏幕宽 - x - 10, 右边缘留 10px 永不超屏
    local x = math.floor(sw * 0.448)
    local y = WIN.y
    local w = sw - x - 10
    local h = WIN.h

    -- Main window
    drawBox(x, y, w, h, C.bg, C.border)

    -- Title bar
    drawRect(x, y, w, 14, C.border)
    -- 当前页指示器: 标题栏中央显示 "Tab名 / 筛选档"
    local curTabName = WIN.tabNames[WIN.tab] or "?"
    local curFilter = ""
    if WIN.tab == 1 or WIN.tab == 2 then
        curFilter = TITLE_Q[TAB[WIN.tab].qfilter] or "?"
    elseif WIN.tab == 3 then
        curFilter = TITLE_CARD[TAB[3].qfilter] or "?"
    elseif WIN.tab == 4 then
        curFilter = TITLE_TRINKET[TAB[4].qfilter] or "?"
    elseif WIN.tab == 5 then
        curFilter = "Console"
    end
    drawText("Yisa ["..curTabName..":"..curFilter.."]", x+3, y+3, C.title)
    -- 右上角: EID 状态 + 关闭提示 (右对齐, 避免与左侧标题重叠)
    if EID_READY then
        drawText("EID F3:X", x+w-50, y+3, C.dim)
    else
        drawText("F3:X", x+w-28, y+3, C.dim)
    end

    -- Tabs (5 个一级页) - 用缩写避免堆叠, 当前页加 ">" 高亮
    local tabW = w / #WIN.tabShort
    for i, name in ipairs(WIN.tabShort) do
        local tx = x + (i-1) * tabW
        local isAct = (i == WIN.tab)
        drawRect(tx, y+14, tabW, 14, isAct and C.tabAct or C.tab)
        if not isAct then drawRect(tx, y+27, tabW, 1, C.border) end
        -- 当前页加 ">" 前缀和更亮的文字
        local label = isAct and (">"..name) or name
        drawText(label, tx+tabW/2, y+17, isAct and C.title or C.dim, true)
    end

    -- Tab content
    local cx = x
    local cy = y + 30
    local cw = w
    local ch = h - 44

    -- Tab content (v1.1.26 B4: 数据驱动)
    local rt = RENDER_TABS[WIN.tab]
    if rt then rt(cx, cy, cw, ch) end

    -- Help text (紧凑, ≤31 字符适配 480 下面板宽 ~255px; F3 关闭提示已在标题栏右上)
    if WIN.tab == 5 then
        drawText("U/D/L/R:Nav A:Run", x+3, y+h-10, C.dim)
    elseif WIN.tab == 3 then
        -- 消耗品页：5 档卡牌分类切换
        drawText("L1/R1:Cat U/D:1 L/R:10 A:Spawn", x+3, y+h-10, C.dim)
    elseif WIN.tab == 4 then
        -- 饰品页：常用/全部
        drawText("L1/R1:Fav U/D:1 L/R:10 A:Spawn", x+3, y+h-10, C.dim)
    else
        -- 主动/被动道具页：品质切换
        drawText("L1/R1:Q U/D:1 L/R:10 A:Spawn", x+3, y+h-10, C.dim)
    end
end

-- ====== Main update ======
local f2WasDown = false
-- 小地图控制 (v1.1.11 ~ v1.1.16 排查): 面板开启时隐藏右上角小地图
-- 结论 (v1.1.17 回退): 原版无"只隐藏小地图"API。
--   - SetMiniMapVisible/IsMiniMapVisible/GetOptions/GetRoomDescriptor 是 REPENTOGON 专属 (原版 nil)
--   - RoomDescriptor.DisplayFlags 方案无效 (flag=5 无 bit64 小地图仍显示)
--   - hud:SetVisible(false) 能隐藏小地图但会连血量/道具栏一起隐藏, 用户否决
-- 仅保留 REPENTOGON 分支: 若玩家安装 REPENTOGON, SetMiniMapVisible 可只隐藏小地图
local miniMapDiag = false      -- 诊断日志只打一次
local function syncMiniMap()
    if not miniMapDiag then
        miniMapDiag = true
        local hud2 = Game() and Game():GetHUD()
        Isaac.DebugString("[YisaVisualConsole] syncMiniMap: SetMiniMapVisible="..tostring(hud2 and hud2.SetMiniMapVisible)
            .." (REPENTOGON 专属, 原版无小地图单独 API)")
    end
    local hud = Game() and Game():GetHUD()
    if hud and hud.SetMiniMapVisible then
        pcall(hud.SetMiniMapVisible, hud, not WIN.visible)
    end
end
function mod.onUpdate()
    initEID()
    -- v1.1.21: DB 构建提前到 onUpdate 开头 —— 不受后续任何块崩溃影响 (v1.1.20 曾因
    -- 诊断输出块抛错中断 initDB → 列表空); 启动即预热 (每帧 50 ID, 约 22 帧完成)
    if not DB.ready then initDB() end
    -- 用边沿检测读 F2 键盘状态 (IsButtonPressed 持续状态 + 自维护上一帧)
    local f2Down = Input.IsButtonPressed(K.F3, 0)
    if f2Down and not f2WasDown then
        WIN.visible = not WIN.visible
        -- v1.1.22: 打开/关闭初始化整体 pcall —— 任何异常不得影响 f2WasDown 边沿状态,
        -- 否则下一帧(F3 仍按住)再次 toggle → 面板"打开立刻被关闭" (v1.1.21 实测)
        pcall(function()
            if WIN.visible then
                savePositions()
                saveAndClearResources()
                saveCharges()   -- v1.1.23: 清零主动道具充能, L2 不再触发
                applyEIDLang()  -- v1.1.26 D3: EID 临时切中文
            else
                SAVED_POS = {}
                restoreResources()
                restoreCharges()  -- v1.1.23: 恢复主动道具充能
                restoreEIDLang()  -- v1.1.26 D3: 恢复 EID 语言
                hideEIDDescription()  -- 关闭面板时清除 EID 永久描述
            end
        end)
    end
    f2WasDown = f2Down
    -- v1.1.15: pcall 保护, syncMiniMap 内部意外错误绝不能让 onUpdate 崩溃
    -- (曾因 REPENTOGON 专属 API 崩溃导致列表空/冻结失效)
    pcall(syncMiniMap)

    if not WIN.visible then return end

    -- 冻结玩家：每帧强制恢复位置 + 清零速度（双保险，onPEffect 也做同样的事）
    local ok = pcall(function()
        local game = Game()
        if game then
            for i = 0, game:GetNumPlayers() - 1 do
                local pl = Isaac.GetPlayer(i)
                if pl and SAVED_POS[i] then
                    pl.Position = SAVED_POS[i]
                    pl.Velocity = Vector(0, 0)
                end
            end
        end
    end)

    -- v1.1.18: 持续清零卡牌/药丸 (防面板开启时 R1/L1 误触发放, 内部已 pcall 保护)
    monitorResources()
    -- v1.1.23: 持续确保主动道具充能为 0 (防 TIMED 自动回充, L2 不触发)
    clearCharges()

    -- Decrement cooldowns
    for k in pairs(CD) do CD[k] = CD[k] - 1 end

    -- Read inputs (MC_INPUT_ACTION removed, so Input.IsActionPressed works normally)
    local upDown = Input.IsActionPressed(ACT.UP, CI)
    local downDown = Input.IsActionPressed(ACT.DOWN, CI)
    local leftDown = Input.IsActionPressed(ACT.LEFT, CI)
    local rightDown = Input.IsActionPressed(ACT.RIGHT, CI)
    local l1Down = Input.IsActionPressed(ACT.BOMB, CI)       -- L1 = action 8
    local r1Down = Input.IsActionPressed(ACT.PILLCARD, CI)   -- R1 = action 10
    local l2Down = Input.IsActionPressed(ACT.ITEM, CI)       -- L2 = action 9
    local r2Down = Input.IsActionPressed(ACT.DROP, CI)       -- R2 = action 11
    local aDown = Input.IsActionPressed(ACT.CONFIRM, CI)     -- A = action 14

    -- ====== 通用辅助：道具页导航（Tab1/2/3/4 共用） ======
    local function handleItemNav(t, maxN, qOrder, spawnCmd)
        -- R1/L1 = 切换筛选档
        local qIdx = 1
        for i, qv in ipairs(qOrder) do
            if t.qfilter == qv then qIdx = i; break end
        end
        if r1Down and CD.qR <= 0 then
            qIdx = qIdx + 1
            if qIdx > #qOrder then qIdx = 1 end
            t.qfilter = qOrder[qIdx]
            t.sel = 1; t.off = 0
            CD.qR = K.CD_TAB
        end
        if l1Down and CD.qL <= 0 then
            qIdx = qIdx - 1
            if qIdx < 1 then qIdx = #qOrder end
            t.qfilter = qOrder[qIdx]
            t.sel = 1; t.off = 0
            CD.qL = K.CD_TAB
        end
        -- U/D = ±1 (循环: 1 向上 -> 最后一个, 最后一个向下 -> 1)
        if upDown and CD.up <= 0 then
            if maxN > 0 then
                t.sel = t.sel - 1
                if t.sel < 1 then t.sel = maxN end
            end
            CD.up = K.CD_NAV
        end
        if downDown and CD.down <= 0 then
            if maxN > 0 then
                t.sel = t.sel + 1
                if t.sel > maxN then t.sel = 1 end
            end
            CD.down = K.CD_NAV
        end
        -- L/R = ±10 (循环翻页: 越界从另一端回绕)
        if leftDown and CD.left <= 0 then
            if maxN > 0 then
                t.sel = t.sel - 10
                while t.sel < 1 do t.sel = t.sel + maxN end
            end
            CD.left = K.CD_PAGE
        end
        if rightDown and CD.right <= 0 then
            if maxN > 0 then
                t.sel = t.sel + 10
                while t.sel > maxN do t.sel = t.sel - maxN end
            end
            CD.right = K.CD_PAGE
        end
        -- A = 生成
        if aDown and CD.confirm <= 0 then
            local item = t.results[t.sel]
            if item then
                Isaac.ExecuteCommand(spawnCmd..item.id)
            end
            CD.confirm = K.CD_CONFIRM
        end
    end

    -- L2/R2 = 5 页循环切换
    local function switchTab()
        if l2Down and CD.tabL <= 0 then
            WIN.tab = WIN.tab - 1
            if WIN.tab < 1 then WIN.tab = 5 end
            CD.tabL = K.CD_TAB
        elseif r2Down and CD.tabR <= 0 then
            WIN.tab = WIN.tab + 1
            if WIN.tab > 5 then WIN.tab = 1 end
            CD.tabR = K.CD_TAB
        end
    end

    -- ====== Tab 1-4: 列表页导航 (P2 重构: 数据驱动, 替代 4 个重复分支) ======
    -- LIST_CFG 提供 filter/extra/values, spawn 前缀按页固定
    if WIN.tab >= 1 and WIN.tab <= 4 then
        local cfg = LIST_CFG[WIN.tab]
        local t = TAB[WIN.tab]
        t.results = getResults(t, cfg.filter, cfg.extra)
        clampSel(t)
        local spawnPrefix = (WIN.tab == 3) and "spawn 5.300." or (WIN.tab == 4) and "spawn 5.350." or "spawn 5.100."
        handleItemNav(t, #t.results, cfg.values, spawnPrefix)
        switchTab()

    -- ====== Tab 5: 工作台 (console) ======
    elseif WIN.tab == 5 then
        local t = TAB[5]
        local maxN = #LIST_SHORTCUTS  -- v1.1.26 B1: 10 shortcuts (3 行: 4+4+2)

        -- U/D navigate rows (jump 4, grid layout)
        if upDown and CD.up <= 0 then
            t.sel = math.max(1, t.sel - 4)
            CD.up = K.CD_NAV
        end
        if downDown and CD.down <= 0 then
            t.sel = math.min(maxN, t.sel + 4)
            CD.down = K.CD_NAV
        end
        -- L/R navigate columns (±1, don't cross rows)
        if leftDown and CD.left <= 0 then
            local row = math.floor((t.sel-1) / 4)
            t.sel = math.max(row*4 + 1, t.sel - 1)
            CD.left = K.CD_NAV
        end
        if rightDown and CD.right <= 0 then
            local row = math.floor((t.sel-1) / 4)
            t.sel = math.min(row*4 + 4, t.sel + 1)
            CD.right = K.CD_NAV
        end

        if aDown and CD.confirm <= 0 then
            local cmd = LIST_SHORTCUTS[t.sel] and LIST_SHORTCUTS[t.sel][2]  -- v1.1.26 B1: 共用表
            if cmd then
                local label = cmd
                local ok = true
                local err = ""
                if cmd == "lua_keys99" then
                    local p = Isaac.GetPlayer()
                    if p then p:AddKeys(99); label = "Keys +99" else ok=false; err="no player" end
                elseif cmd == "lua_bombs99" then
                    local p = Isaac.GetPlayer()
                    if p then p:AddBombs(99); label = "Bombs +99" else ok=false; err="no player" end
                elseif cmd == "lua_coins99" then
                    local p = Isaac.GetPlayer()
                    if p then p:AddCoins(99); label = "Coins +99" else ok=false; err="no player" end
                elseif cmd == "lua_fullhp" then
                    local p = Isaac.GetPlayer()
                    if p then
                        p:AddHearts(p:GetMaxHearts())
                        label = "Red Hearts Full"
                    else ok=false; err="no player" end
                elseif cmd == "lua_addheart" then
                    -- 加一血量: +1 红心容器并补满该容器
                    local p = Isaac.GetPlayer()
                    if p then
                        p:AddMaxHearts(2, true)   -- +1 心容器 (每 2 = 1 个)
                        p:AddHearts(2)            -- 同时补 2 点红血
                        label = "Max Heart +1"
                    else ok=false; err="no player" end
                elseif cmd == "lua_addluck" then
                    -- 加一幸运: EntityPlayer 没有 AddLuck 方法, 用 Luck 属性直接设置
                    local p = Isaac.GetPlayer()
                    if p then
                        local luckOk, luckErr = pcall(function()
                            p.Luck = (p.Luck or 0) + 1
                        end)
                        if luckOk then
                            label = "Luck +1 (now " .. tostring(p.Luck) .. ")"
                        else
                            ok = false
                            err = tostring(luckErr)
                        end
                    else ok=false; err="no player" end
                elseif cmd == "debug 8" then
                    -- v1.1.25: ChongNeng 延迟到关闭面板时补满 (面板内充能保持 0 防 L2 误触;
                    -- 立即执行 debug 8 会被 clearCharges 清掉且与 SetActiveCharge 打架 → 不消耗)
                    CHARGE_FULL_REQUESTED = true
                    label = "Charges: full on close"
                else
                    ok, err = pcall(function() Isaac.ExecuteCommand(cmd) end)
                end
                table.insert(t.output, { text = "> "..label, isCmd = true })
                table.insert(t.output, { text = ok and "[OK]" or "[ERR] "..tostring(err), isCmd = false })
                while #t.output > 50 do table.remove(t.output, 1) end
            end
            CD.confirm = K.CD_CONFIRM
        end

        switchTab()
    end

    -- 方案 B1b: 选中项变化时, 通过 EID API 显示中文描述
    updateEIDPreview()
end

-- ====== POST_PEFFECT_UPDATE: freeze player position ======
-- v1.1.22: 整体 pcall 保护 (worklog 经验3: 回调内自写逻辑必须 pcall;
-- 回调抛错可能导致引擎禁用 mod 回调链 → 面板消失/打不开)
function mod.onPEffect(player)
    pcall(function()
        if not player or not WIN.visible then return end
        -- 始终清零速度，即使没有保存位置
        player.Velocity = Vector(0, 0)
        -- v1.1.13: 原版兼容取玩家索引 (player:GetPlayerIndex() 是 REPENTOGON 专属 API,
        -- 无 REPENTOGON 环境调用会 nil 崩溃并每帧刷屏 log.txt)
        local idx = nil
        local n = Game():GetNumPlayers()
        for i = 0, n - 1 do
            if Isaac.GetPlayer(i) == player then idx = i break end
        end
        if idx and SAVED_POS[idx] then
            player.Position = SAVED_POS[idx]
        end
    end)
end

-- ====== INPUT_ACTION: 已移除 (v1.1.23 最终弃用) ======
-- 历史: v1.1.19 修正版重新引入 (hook 语义/返回类型按官方枚举, 回调零 Isaac API,
--       无崩溃), 但用户实测 v1.1.19~v1.1.22: 主动道具触发判定不走 MC_INPUT_ACTION
--       (覆盖 hook 0-4 仍触发), 而充能校验走回调 → 半屏蔽 (效果触发但不耗能)。
-- 结论: 此环境 MC_INPUT_ACTION 无法拦截主动道具触发, 保留只会制造白嫖副作用, 弃用。
-- 替代方案 (v1.1.23): 面板打开时清零主动道具充能 (SetActiveCharge(0), 原版 API,
--       见 szx 源码引用签名), 引擎判定未充能 → L2 按下不触发; 关闭时恢复充能。
-- 面板内输入读取 (Input.IsActionPressed) 为主动查询, 不受影响。

-- ====== EID Integration (方案 B1) ======
-- 检测 EID 是否存在，若存在则启用中文显示集成
-- 用户需订阅 EID + 中文字体包，EID 会自动在道具旁显示中文描述
-- 我面板内仍显示拼音，EID 负责游戏内的中文描述显示

function initEID()
    if EID_READY then return end
    if not EID then return end  -- EID 未安装，不影响面板功能
    EID_READY = true
    Isaac.DebugString("[YisaVisualConsole] EID integration enabled, font loaded = "..tostring(EID.font ~= nil))
end

-- ====== EID 语言临时切换 (v1.1.26 D3) ======
-- 原实现把 EID.Config.Language 从 auto 永久改为 zh_cn (改用户全局设置);
-- 改为: 仅面板打开时临时切 zh_cn (EID getLanguage 每次查询动态读取),
-- 关闭时恢复原值, 尊重玩家设置
local EID_LANG_SAVED = nil

function applyEIDLang()
    if not EID_READY or not EID.Config then return end
    if EID.Config.Language == "auto" then
        EID_LANG_SAVED = "auto"
        EID.Config.Language = "zh_cn"
    end
end

function restoreEIDLang()
    if not EID_LANG_SAVED then return end
    pcall(function()
        if EID.Config then EID.Config.Language = EID_LANG_SAVED end
    end)
    EID_LANG_SAVED = nil
end

-- ====== 方案 B1b: 调用 EID API 显示选中道具的中文描述 ======
-- 工作原理:
--   1. EID:getDescriptionObj(Type, Variant, SubType) 取得描述对象 (含中文名/描述/品质/图标)
--   2. EID:displayPermanentText(descObj) 强制 EID 在屏幕上永久渲染该描述
--      这与"地上 pedestal 旁的描述"不同: 不依赖玩家靠近任何道具实体
--   3. EID:hidePermanentText() 清除永久显示
-- 渲染位置由 EID.Config.XPosition / YPosition 决定 (后续可调)
local EID_WAS_HIDDEN = nil  -- 保存面板打开前 EID.isHidden 的原值
local function getCurrentPreviewItem()
    if not WIN.visible then return nil end
    if WIN.tab == 1 or WIN.tab == 2 then
        local t = TAB[WIN.tab]
        local item = t.results[t.sel]
        if item then return 5, 100, item.id end
    elseif WIN.tab == 3 then
        local t = TAB[3]
        local card = t.results[t.sel]
        if card then return 5, 300, card.id end
    elseif WIN.tab == 4 then
        local t = TAB[4]
        local trk = t.results[t.sel]
        if trk then return 5, 350, trk.id end
    end
    return nil  -- Tab5 工作台 或 列表为空
end

function updateEIDPreview()
    if not EID_READY then return end
    local Type, Variant, SubType = getCurrentPreviewItem()
    if not Type then
        if EID_LAST_SHOWN then
            pcall(function() EID:hidePermanentText() end)
            EID_LAST_SHOWN = nil
        end
        return
    end
    local key = Type.."."..Variant.."."..SubType
    if key == EID_LAST_SHOWN then return end  -- 选中项未变化, 跳过
    -- 调用前确保 EID 未被隐藏 (面板打开期间强制显示)
    if EID_WAS_HIDDEN == nil and EID.isHidden then
        EID_WAS_HIDDEN = true
        EID.isHidden = false
    end
    local ok, err = pcall(function()
        local descObj = EID:getDescriptionObj(Type, Variant, SubType)
        if descObj then
            local name = descObj.Name  -- displayPermanentText 会无条件覆盖 Name
            EID:displayPermanentText(descObj)
            -- 修复 v1.1.6: displayPermanentText 用 getDescriptionEntryEnglish(nil,nil) 覆盖 Name 为 nil,
            -- 导致只显示效果不显示名称; 恢复 Name (permanentDisplayTextObj 与 descObj 同一引用)
            descObj.Name = name
            EID_LAST_SHOWN = key
        end
    end)
    if not ok then
        Isaac.DebugString("[YisaVisualConsole] EID preview error: "..tostring(err))
        EID_LAST_SHOWN = nil
    end
end

function hideEIDDescription()
    if not EID_READY then return end
    pcall(function() EID:hidePermanentText() end)
    EID_LAST_SHOWN = nil
    -- 恢复 EID.isHidden 原值
    if EID_WAS_HIDDEN == true then
        EID.isHidden = true
    end
    EID_WAS_HIDDEN = nil
end

-- ====== Register callbacks ======
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, mod.onUpdate)
mod:AddCallback(ModCallbacks.MC_POST_RENDER, mod.onRender)
mod:AddCallback(ModCallbacks.MC_POST_PEFFECT_UPDATE, mod.onPEffect)
