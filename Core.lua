local ADDON, ns = ...
local L = ns.L

-- Offer kinds: S = warlock summon, P = mage portal, C = clicker for hire.
ns.PORTALS = { 10059, 11416, 11419, 11417, 11418, 11420 }
-- Test mode on a character without portals.
local FACTION_PORTALS = { Alliance = { 10059, 11416, 11419 }, Horde = { 11417, 11418, 11420 } }
ns.SUMMON_SPELL = 698
ns.NOTE_MAX = 60
ns.FEE_MAX = 999900       -- 99 gold 99 silver
ns.LOGO = "Interface\\AddOns\\Wormhole\\media\\Icon.tga"
ns.BACKDROP = "Interface\\AddOns\\Wormhole\\media\\Backdrop.tga"
ns.KIND_ICON = {
    S = "Interface\\Icons\\Spell_Shadow_Twilight",
    P = "Interface\\Icons\\Spell_Arcane_PortalStormwind",
    C = "Interface\\Icons\\INV_Misc_Coin_02",
    W = "Interface\\Icons\\INV_Misc_Map_01",
}

ns.defaults = {
    view = "S",
    autoAfk = true,
    autoInstance = true,
    pinCap = 30,
    sound = true,
    autoOpen = false,
    orbShow = true,
    orbScale = 1,
    alertChat = true,
    alertScreen = true,
    worldMap = true,
    minimapShow = true,
    minimapAngle = 200,
    readyOnly = false,
    maxFee = 0,
    dest = 0,
    sort = { S = "fee", P = "fee" },
    sortDown = { S = false, P = false },
    -- Wanted: alerts for summons to a spot near one of the account's warlocks or at a watched place.
    watchOn = true,
    watchRange = 500,
    watchZones = {},
    watchPlaces = {},
    warlocks = {},
    jobs = {},
    ledger = {},
    -- Party or raid chat lines for what the addon does.
    announceInvite = true,
    announceTrade = true,
    announceCast = true,
}
ns.charDefaults = {
    active = false,
    fee = { S = 0, P = 0, C = 0 },
    note = "",
    clickerPay = 0,
    range = 300,
    alsoClicker = false,    -- a warlock or mage takes clicker jobs beside the own offer
    autoInvite = false,
    autoClickers = true,
    portalsOff = {},
    adTargets = { TRADE = true, SERVICES = true, GENERAL = false, YELL = false },
}

ns.offers = {}
ns.me = ""

-- The square backdrop cut to a frame's shape from its middle, never stretched.
function ns.FitBackdrop(texture, width, height)
    if not width or not height or width <= 0 or height <= 0 then return end
    if width < height then
        local half = width / height / 2
        texture:SetTexCoord(0.5 - half, 0.5 + half, 0, 1)
    else
        local half = height / width / 2
        texture:SetTexCoord(0, 1, 0.5 - half, 0.5 + half)
    end
end

-- A tooltip for a control: its name and one line on what it does. Either may be a function of the control;
-- without a title the control's own text is used.
function ns.Tip(widget, title, text)
    widget:SetScript("OnEnter", function(self)
        local head = type(title) == "function" and title(self) or title or (self.GetText and self:GetText())
        local body = type(text) == "function" and text(self) or text
        if not head or head == "" then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(head, 1, 1, 1)
        if body then GameTooltip:AddLine(body, 1, 0.82, 0, true) end
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- The same for a text label, which has no mouse of its own: a frame lies over it.
function ns.TipLabel(parent, label, title, text)
    local hit = CreateFrame("Frame", nil, parent)
    hit:SetAllPoints(label)
    hit:EnableMouse(true)
    ns.Tip(hit, title, text)
    label.hit = hit
    return hit
end

function ns.Print(msg)
    print("|cffffd100Wormhole|r: " .. msg)
end

function ns.Money(copper)
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return L["Free"] end
    return GetMoneyString(copper)
end

function ns.ApplyDefaults(target, defaults)
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            if type(target[key]) ~= "table" then target[key] = {} end
            ns.ApplyDefaults(target[key], value)
        elseif target[key] == nil then
            target[key] = value
        end
    end
    return target
end

-- Spells -------------------------------------------------------------------

function ns.SpellName(id)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
    if GetSpellInfo then return (GetSpellInfo(id)) end
end

function ns.SpellIcon(id)
    local icon
    if C_Spell and C_Spell.GetSpellTexture then icon = C_Spell.GetSpellTexture(id)
    elseif GetSpellTexture then icon = GetSpellTexture(id) end
    return icon or 134400
end

function ns.PortalName(id)
    local name = ns.SpellName(id)
    if not name then return "?" end
    return name:match(":%s*(.+)$") or name
end

local function Known(id)
    if IsPlayerSpell and IsPlayerSpell(id) then return true end
    return IsSpellKnown and IsSpellKnown(id) or false
end
ns.Known = Known

local function ScanSpellbook(visit)
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
        local bank = Enum.SpellBookSpellBank.Player
        for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
            if info then
                for slot = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local item = C_SpellBook.GetSpellBookItemInfo(slot, bank)
                    if item and item.spellID and not item.isPassive then visit(item.spellID, item.name) end
                end
            end
        end
    elseif GetNumSpellTabs then
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, count = GetSpellTabInfo(tab)
            for slot = offset + 1, offset + count do
                local kind, id = GetSpellBookItemInfo(slot, "spell")
                if kind == "SPELL" and id then visit(id, GetSpellBookItemName(slot, "spell")) end
            end
        end
    end
end

-- Known portals: the classic six, plus any spellbook spell sharing their localized "Portal:" prefix,
-- so portals this game adds are picked up without a list.
local portalCache
function ns.KnownPortals()
    if portalCache then return portalCache end
    local list, seen = {}, {}
    local function Add(id)
        if not seen[id] then
            seen[id] = true
            list[#list + 1] = id
        end
    end
    for _, id in ipairs(ns.PORTALS) do
        if Known(id) then Add(id) end
    end
    local sample = ns.SpellName(ns.PORTALS[1])
    local prefix = sample and sample:match("^(.-)%s*:")
    if prefix and prefix ~= "" then
        pcall(ScanSpellbook, function(id, name)
            if type(name) == "string" and name:sub(1, #prefix) == prefix and name:sub(#prefix + 1):match("^%s*:") then Add(id) end
        end)
    end
    -- Test mode on a character without portals: the faction's classic three.
    if ns.testMode and #list == 0 then
        for _, id in ipairs(FACTION_PORTALS[UnitFactionGroup("player")] or FACTION_PORTALS.Alliance) do
            if ns.SpellName(id) then Add(id) end
        end
    end
    table.sort(list)
    portalCache = list
    return list
end

function ns.OfferedPortals()
    local list = {}
    for _, id in ipairs(ns.KnownPortals()) do
        if not ns.char.portalsOff[id] then list[#list + 1] = id end
    end
    return list
end

function ns.Roles()
    if ns.testMode then return { "S", "P", "C" } end
    local _, class = UnitClass("player")
    if class == "WARLOCK" and Known(ns.SUMMON_SPELL) then return { "S", "C" } end
    if class == "MAGE" and #ns.KnownPortals() > 0 then return { "P", "C" } end
    return { "C" }
end

function ns.KindName(kind)
    return kind == "S" and L["Summoning"] or kind == "P" and L["Portals"] or kind == "W" and L["Requests"] or L["Clicker"]
end

-- Maps ---------------------------------------------------------------------

local parents = {}
local function Parent(map)
    local parent = parents[map]
    if parent == nil then
        local info = C_Map.GetMapInfo(map)
        parent = info and info.parentMapID or 0
        parents[map] = parent
    end
    return parent
end
ns.ParentMap = Parent

local names = {}
function ns.MapName(map)
    if not map then return "?" end
    local name = names[map]
    if not name then
        local info = C_Map.GetMapInfo(map)
        name = info and info.name or "?"
        names[map] = name
    end
    return name
end

function ns.InMap(map, root)
    for _ = 1, 12 do
        if not map or map == 0 then return false end
        if map == root then return true end
        map = Parent(map)
    end
    return false
end

-- Direct child of root on the way down to map.
function ns.ChildToward(map, root)
    for _ = 1, 12 do
        if not map or map == 0 then return end
        local parent = Parent(map)
        if parent == root then return map end
        map = parent
    end
end

local function Ancestor(map, wanted)
    for _ = 1, 12 do
        if not map or map == 0 then return end
        local info = C_Map.GetMapInfo(map)
        if not info then return end
        if info.mapType == wanted then return map end
        map = info.parentMapID
    end
end

function ns.RootMap()
    local map = C_Map.GetBestMapForUnit("player")
    return Ancestor(map, 1) or (C_Map.GetFallbackWorldMapID and C_Map.GetFallbackWorldMapID()) or 947
end

function ns.Continent(map)
    return Ancestor(map, 2)
end

-- Continents, then the world map.
function ns.Continents()
    local root = ns.RootMap()
    local list = {}
    for _, info in ipairs(C_Map.GetMapChildrenInfo(root, 2, false) or {}) do list[#list + 1] = info.mapID end
    if #list == 0 then
        for _, info in ipairs(C_Map.GetMapChildrenInfo(root, 2, true) or {}) do list[#list + 1] = info.mapID end
    end
    table.sort(list, function(a, b) return ns.MapName(a) < ns.MapName(b) end)
    list[#list + 1] = root
    return list
end

function ns.HomeMap()
    return Ancestor(C_Map.GetBestMapForUnit("player"), 2) or ns.RootMap()
end

local lastPos
function ns.PlayerPos()
    local map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return end
    local x, y = pos:GetXY()
    if not x or (x == 0 and y == 0) then return end
    lastPos = { map, x, y }
    return map, x, y
end

local function World(map, x, y)
    local ok, continent, pos = pcall(C_Map.GetWorldPosFromMapPos, map, CreateVector2D(x, y))
    if ok and continent and pos then return continent, pos.x, pos.y end
end
ns.World = World

-- Yards between the player and an offer; nil across continents.
function ns.Distance(offer, here)
    if not here then return end
    local c1, x1, y1 = World(here[1], here[2], here[3])
    local c2, x2, y2 = World(offer.map, offer.x, offer.y)
    if not c1 or c1 ~= c2 then return end
    return math.sqrt((x1 - x2) ^ 2 + (y1 - y2) ^ 2)
end

function ns.Here()
    local map, x, y = ns.PlayerPos()
    return map and { map, x, y } or nil
end

-- Own offer ----------------------------------------------------------------

function ns.ClickersNearby()
    local count = 0
    local raid = IsInRaid()
    for index = 1, raid and 40 or 4 do
        local unit = (raid and "raid" or "party") .. index
        if UnitExists(unit) and not UnitIsUnit(unit, "player") and UnitIsVisible(unit) and not UnitIsDeadOrGhost(unit) then
            count = count + 1
        end
    end
    return math.min(count, 2)
end

-- Why the offer is paused, or nil when it may go out.
function ns.Suspended()
    if ns.db.autoAfk and UnitIsAFK("player") then return "AFK" end
    if ns.db.autoInstance and IsInInstance() then return "INSTANCE" end
    if not ns.PlayerPos() and not lastPos then return "NOPOS" end
    if ns.char.kind == "P" and #ns.OfferedPortals() == 0 then return "NODEST" end
    if ns.char.kind == "S" and not ns.testMode and not ns.Known(ns.SUMMON_SPELL) then return "NOSPELL" end
    -- Hired as a clicker: in that group nobody can be invited.
    if ns.clickJob and ns.char.kind ~= "C" and IsInGroup() then return "JOB" end
end

-- Whether calls for clickers are heard: the clicker service, or a warlock or mage who takes jobs too.
function ns.ClickerDuty()
    return (ns.char.kind == "C" or ns.char.alsoClicker) and ns.IsLive()
end

function ns.IsLive()
    return ns.char.active and not ns.Suspended()
end

function ns.OwnOffer()
    local char = ns.char
    local map, x, y = ns.PlayerPos()
    if not map then
        if not lastPos then return end
        map, x, y = lastPos[1], lastPos[2], lastPos[3]
    end
    local offer = { name = ns.me, kind = char.kind, map = map, x = x, y = y, fee = math.min(char.fee[char.kind] or 0, ns.FEE_MAX), note = char.note or "", own = true,
        test = ns.testMode or nil }
    if char.kind == "S" then
        offer.ready = ns.ClickersNearby()
        offer.pay = char.clickerPay or 0
    elseif char.kind == "P" then
        offer.dests = ns.OfferedPortals()
    end
    return offer
end

function ns.SetActive(active)
    ns.char.active = active and true or false
    ns.Refresh()
    if ns.testMode then ns.AddTestRequests() end
    ns.Tick()
end

-- The service this class may offer outside test mode.
local function ClassKind(kind)
    local _, class = UnitClass("player")
    local own = class == "WARLOCK" and "S" or class == "MAGE" and "P" or "C"
    if kind == "C" or kind == own then return kind end
    -- A warlock without the ritual or a mage without a portal starts as a clicker.
    if own == "S" and not ns.Known(ns.SUMMON_SPELL) or own == "P" and #ns.KnownPortals() == 0 then own = "C" end
    return own, true
end

-- Test mode: any class may act as warlock or mage. Its offers go out marked as tests and only players
-- who are in test mode too see them.
function ns.SetTestMode(on)
    ns.testMode = on and true or false
    portalCache = nil
    if ns.testMode then
        ns.AddTestOffers()
        ns.AddTestWanted()
    else
        ns.ClearTestWanted()
        for name, offer in pairs(ns.offers) do
            if offer.fake or offer.test then ns.offers[name] = nil end
        end
        for _, list in ipairs({ ns.incoming, ns.calls }) do
            for name, entry in pairs(list) do
                if entry.fake then list[name] = nil end
            end
        end
        local kind, changed = ClassKind(ns.char.kind)
        ns.char.kind = kind
        if changed then ns.char.active = false end
    end
    ns.Tick()
    ns.Refresh()
end

-- Made-up requests that fit the own offer, to try Accept and Decline alone.
function ns.AddTestRequests()
    for _, list in ipairs({ ns.incoming, ns.calls }) do
        for name, entry in pairs(list) do
            if entry.fake then list[name] = nil end
        end
    end
    local char = ns.char
    if not char.active then return end
    local now = GetTime()
    local function Add(name, kind, arg)
        ns.incoming[name] = { name = name, kind = kind, arg = arg or 0, time = now + 100000, fake = true }
    end
    if char.kind == "S" then
        Add("Test1", "S")
        Add("Test3", "S")
    elseif char.kind == "P" then
        local dests = ns.OfferedPortals()
        if dests[1] then Add("Test1", "P", dests[1]) end
        if dests[2] then Add("Test3", "P", dests[2]) end
    else
        local map, x, y = ns.PlayerPos()
        if map then ns.calls.Test1 = { name = "Test1", pay = 5000, map = map, x = x, y = y, dist = 40, time = now + 100000, fake = true } end
    end
    ns.Alert()
end

-- Advert -------------------------------------------------------------------
-- A chat line for the own offer, built from a template the player may change.

ns.AD_DEFAULT = "Wormhole: {service} ({dest}) - {zone} - {fee} - {note}"
ns.AD_TEMPLATE_MAX = 160
ns.AD_WAIT = 10
ns.AD_TARGETS = { "TRADE", "SERVICES", "GENERAL", "YELL" }
-- Server channels are told apart by an ID that is the same in every language. The slot is where an
-- untouched client keeps them, for a client that does not tell the ID.
local AD_ZONE = { GENERAL = { 1, 1 }, TRADE = { 2, 2 }, SERVICES = { 42, 4 } }

-- Money without the coin icons, which chat does not take.
function ns.MoneyText(copper)
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return L["Free"] end
    local parts = {}
    local gold, silver, rest = math.floor(copper / 10000), math.floor(copper % 10000 / 100), copper % 100
    if gold > 0 then parts[#parts + 1] = gold .. (GOLD_AMOUNT_SYMBOL or "g") end
    if silver > 0 then parts[#parts + 1] = silver .. (SILVER_AMOUNT_SYMBOL or "s") end
    if rest > 0 then parts[#parts + 1] = rest .. (COPPER_AMOUNT_SYMBOL or "c") end
    return table.concat(parts, " ")
end

function ns.AdTemplate()
    local text = ns.char.adText
    return text and text ~= "" and text or ns.AD_DEFAULT
end

function ns.AdText(template)
    local char = ns.char
    local kind = char.kind
    local dests = {}
    if kind == "P" then
        for _, id in ipairs(ns.OfferedPortals()) do dests[#dests + 1] = ns.PortalName(id) end
    end
    local map = ns.PlayerPos()
    local values = {
        service = ns.KindName(kind),
        dest = table.concat(dests, ", "),
        zone = map and ns.MapName(map) or (GetZoneText and GetZoneText()) or "",
        fee = ns.MoneyText(math.min(char.fee[kind] or 0, ns.FEE_MAX)),
        note = char.note or "",
    }
    local text = (template or ns.AdTemplate()):gsub("{(%a+)}", function(key) return values[key:lower()] end)
    -- Chat takes no escape codes or line breaks, and an empty placeholder leaves its separators behind.
    text = text:gsub("[|\r\n]", " "):gsub("%(%s*%)", " "):gsub("%s+", " ")
    for _ = 1, 4 do text = text:gsub("%- %-", "-") end
    text = text:gsub(" ([,%.;])", "%1"):gsub("^[%s,;%-]+", ""):gsub("[%s,;:%-]+$", "")
    if not text:lower():find("wormhole", 1, true) then text = "Wormhole: " .. text end
    -- At most 255 bytes, cut between characters.
    if #text > 255 then
        local cut = 255
        while cut > 0 and text:byte(cut + 1) and text:byte(cut + 1) >= 128 and text:byte(cut + 1) < 192 do cut = cut - 1 end
        text = text:sub(1, cut)
    end
    return text
end

function ns.AdTargetName(target)
    if target == "TRADE" then return TRADE or "Trade" end
    if target == "GENERAL" then return GENERAL or "General" end
    if target == "YELL" then return YELL or "Yell" end
    return L["Services"]
end

-- The chat slot of a server channel, or nil when the player is not in it right now.
function ns.AdChannel(target)
    local zone = AD_ZONE[target]
    if not zone then return end
    local info = C_ChatInfo and C_ChatInfo.GetChannelInfoFromIdentifier
    if info and GetChannelList then
        local list = { GetChannelList() }
        local told = false
        for index = 1, #list, 3 do
            local ok, channel = pcall(info, tostring(list[index]))
            local id = ok and type(channel) == "table" and channel.zoneChannelID
            if type(id) == "number" and id > 0 then told = true end
            if id == zone[1] then
                if list[index + 2] then return end
                return list[index]
            end
        end
        -- IDs were told and this one is not among them: not in the channel.
        if told then return end
    end
    if not GetChannelName then return end
    local id, name = GetChannelName(zone[2])
    if id and id > 0 and name ~= ns.NET_CHANNEL then return id end
end

function ns.AdWaiting()
    return ns.adTime ~= nil and GetTime() - ns.adTime < ns.AD_WAIT
end

-- Posts the advert where it is ticked. Returns the names it went to and the channels that were missing.
-- Channel chat needs a key press or click, so this only works from a button.
function ns.PostAd()
    local sent, missing = {}, {}
    if ns.AdWaiting() then return sent, missing end
    local send = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
    local text = ns.AdText()
    for _, target in ipairs(ns.AD_TARGETS) do
        if ns.char.adTargets[target] then
            local name = ns.AdTargetName(target)
            if target == "YELL" then
                send(text, "YELL")
                sent[#sent + 1] = name
            else
                local id = ns.AdChannel(target)
                if id then
                    send(text, "CHANNEL", nil, id)
                    sent[#sent + 1] = name
                else
                    missing[#missing + 1] = name
                end
            end
        end
    end
    if #sent > 0 then ns.adTime = GetTime() end
    return sent, missing
end

-- Lists --------------------------------------------------------------------

local function Matches(offer, filter)
    if filter.maxFee and filter.maxFee > 0 and offer.fee > filter.maxFee then return false end
    if offer.kind == "S" and filter.readyOnly and (offer.ready or 0) < 2 then return false end
    if offer.kind == "P" and filter.dest and filter.dest ~= 0 then
        local found = false
        for _, id in ipairs(offer.dests or {}) do found = found or id == filter.dest end
        if not found then return false end
    end
    local text = filter.text
    if text and text ~= "" then
        text = text:lower()
        local hay = (offer.name .. " " .. (offer.zone or "") .. " " .. (offer.note or "")):lower()
        if not hay:find(text, 1, true) then return false end
    end
    return true
end

local function SortValue(offer, key)
    if key == "status" then
        if offer.kind == "P" then return -#(offer.dests or {}) end
        return -(offer.ready or 0)
    end
    return offer[key]
end

-- Offers of one kind, filtered and sorted. map limits to that map and its children.
function ns.List(kind, map, filter, key, down)
    filter = filter or {}
    key = key or "fee"
    local here = ns.Here()
    local hc, hx, hy
    if here then hc, hx, hy = World(here[1], here[2], here[3]) end
    local out = {}
    for _, offer in pairs(ns.offers) do
        if offer.kind == kind and (not map or ns.InMap(offer.map, map)) then
            offer.zone = ns.MapName(offer.map)
            -- An offer's table is replaced when it moves, so its world position is worked out once.
            if offer.wc == nil then
                local c, x, y = World(offer.map, offer.x, offer.y)
                offer.wc, offer.wx, offer.wy = c or false, x, y
            end
            offer.dist = hc and offer.wc == hc and math.sqrt((hx - offer.wx) ^ 2 + (hy - offer.wy) ^ 2) or nil
            if Matches(offer, filter) then out[#out + 1] = offer end
        end
    end
    table.sort(out, function(a, b)
        local x, y = SortValue(a, key), SortValue(b, key)
        if x == nil or y == nil then
            if x ~= y then return y == nil end
        elseif x ~= y then
            if down then return x > y end
            return x < y
        end
        return a.name < b.name
    end)
    return out
end

-- The world map tab is open: offers are wanted.
function ns.Browsing()
    return ns.WorldMapActive ~= nil and ns.WorldMapActive()
end

local refreshing = false
function ns.Refresh()
    ns.version = (ns.version or 0) + 1
    if refreshing or not ns.UpdateWindow then return end
    refreshing = true
    C_Timer.After(0.1, function()
        refreshing = false
        ns.UpdateWindow()
        if ns.UpdateRequests then ns.UpdateRequests() end
        if ns.UpdateOrb then ns.UpdateOrb() end
    end)
end

-- Test data ----------------------------------------------------------------

function ns.AddTestOffers()
    local zones = C_Map.GetMapChildrenInfo(ns.HomeMap(), 3, false) or {}
    if #zones == 0 then return ns.Print("No zones.") end
    local now = GetTime()
    for index = 1, 60 do
        local zone = zones[math.random(math.min(#zones, 6))]
        local kind = index % 2 == 0 and "P" or "S"
        local offer = { name = "Test" .. index, kind = kind, map = zone.mapID, x = 0.2 + math.random() * 0.6, y = 0.2 + math.random() * 0.6,
            fee = math.random(0, 40) * 2500, note = index % 3 == 0 and "Test offer" or "", seen = now, ttl = 1e9, fake = true }
        if kind == "S" then
            offer.ready, offer.pay = math.random(0, 2), 5000
        elseif kind == "P" then
            offer.dests = {}
            -- Only the own faction's cities.
            local cities = FACTION_PORTALS[UnitFactionGroup("player")] or FACTION_PORTALS.Alliance
            for _, id in ipairs(cities) do
                if math.random() < 0.5 then offer.dests[#offer.dests + 1] = id end
            end
            if #offer.dests == 0 then offer.dests[1] = cities[1] end
        end
        ns.offers[offer.name] = offer
    end
    ns.Refresh()
end

-- Events -------------------------------------------------------------------

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(self, event, arg1, ...)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        WormholeDB = ns.ApplyDefaults(WormholeDB or {}, ns.defaults)
        WormholeCharDB = ns.ApplyDefaults(WormholeCharDB or {}, ns.charDefaults)
        ns.db, ns.char = WormholeDB, WormholeCharDB
    elseif event == "PLAYER_LOGIN" then
        ns.me = UnitName("player")
        -- Fees saved before the cap came in.
        for kind, fee in pairs(ns.char.fee) do ns.char.fee[kind] = math.min(fee, ns.FEE_MAX) end
        ns.char.clickerPay = math.min(ns.char.clickerPay or 0, ns.FEE_MAX)
        -- A service picked in test mode does not survive a login.
        local kind, changed = ClassKind(ns.char.kind or "")
        ns.char.kind = kind
        if changed then ns.char.active = false end
        if ns.db.view ~= "S" and ns.db.view ~= "P" and ns.db.view ~= "W" then ns.db.view = "S" end
        ns.StartNet()
        ns.StartLedger()
        if ns.InitOptions then pcall(ns.InitOptions) end
        if ns.InitWorldMap then
            local ok, err = pcall(ns.InitWorldMap)
            if not ok then ns.Print(tostring(err)) end
        end
        ns.UpdateMinimapButton()
        ns.UpdateOrb()
        for _, name in ipairs({ "PLAYER_FLAGS_CHANGED", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "GROUP_ROSTER_UPDATE", "SPELLS_CHANGED", "PLAYER_LOGOUT" }) do
            self:RegisterEvent(name)
        end
        ns.grouped = IsInGroup()
        if ns.char.active then ns.Print(L["Offer Active"]) end
    elseif event == "PLAYER_FLAGS_CHANGED" then
        if arg1 == "player" then ns.Tick() end
    elseif event == "GROUP_ROSTER_UPDATE" then
        -- Joined someone's group: the open requests to everyone else are withdrawn.
        local grouped = IsInGroup()
        if grouped and not ns.grouped and not UnitIsGroupLeader("player") then ns.RetractAll() end
        ns.grouped = grouped
        ns.Tick()
    elseif event == "SPELLS_CHANGED" then
        portalCache = nil
    elseif event == "PLAYER_LOGOUT" then
        ns.Goodbye()
    else
        ns.Tick()
    end
end)

SLASH_WORMHOLE1 = "/wormhole"
SLASH_WORMHOLE2 = "/wh"
SlashCmdList.WORMHOLE = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "test" then
        ns.SetTestMode(not ns.testMode)
        ns.Print(("%s: %s"):format(L["Test Mode"], ns.testMode and L["Active"] or L["Inactive"]))
        if ns.testMode then
            ns.Print(L["Act as any service. Only other testers see your offer."])
            ns.ToggleWindow(true)
        end
    elseif msg == "on" or msg == "off" then
        ns.SetActive(msg == "on")
        ns.Print(ns.char.active and L["Offer Active"] or L["Offer Inactive"])
    elseif msg == "requests" or msg == "jobs" then
        ns.ShowRequests()
    elseif msg == "wanted" then
        ns.db.view = "W"
        ns.Refresh()
        ns.OpenWorldMap()
    elseif msg == "guide" or msg == "help" then
        ns.ToggleWindow(true, true)
    elseif msg == "history" or msg == "ledger" then
        ns.ToggleWindow(true, "ledger")
    elseif msg == "options" then
        if ns.OpenOptions then ns.OpenOptions() end
    else
        ns.ToggleWindow()
    end
end
