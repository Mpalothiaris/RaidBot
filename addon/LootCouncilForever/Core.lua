-- Loot Council Forever - core: item list, LC marks, drops, rolls, addon messages
local ADDON, ns = ...
local LCF = {}
ns.LCF = LCF
_G.LootCouncilForever = LCF

local PREFIX = "LCForever"
LCF.RAIDS = { "Barrow Deeps", "Hyjal Summit", "Onyxia's Lair" }
LCF.RESPONSES = {
    need = { text = "Need",      color = "ff40ff40", order = 1 },
    off  = { text = "Off-spec",  color = "ffffd100", order = 2 },
    xmog = { text = "Transmog",  color = "ff80c0ff", order = 3 },
    pass = { text = "Pass",      color = "ff999999", order = 4 },
    Upgrade = { text = "Upgrade", color = "ff00ff96", order = 2 },
}

-- Gargul roll ranges that get their own answer text (e.g. /roll 98 = "Upgrade")
LCF.ROLL_RANGE_ANSWER = { [98] = "Upgrade" }

-- ------------------------------------------------------------- helpers ---

local GetItemInfo        = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
LCF.GetItemInfo, LCF.GetItemInfoInstant = GetItemInfo, GetItemInfoInstant

local function isSecret(v)
    return issecretvalue and issecretvalue(v) or false
end
LCF.IsSecret = isSecret

function LCF:Print(...)
    print("|cffff8000[Loot Council]|r", ...)
end

function LCF.ItemID(link)
    if type(link) == "number" then return link end
    if type(link) ~= "string" or isSecret(link) then return nil end
    return tonumber(link:match("item:(%d+)"))
end

function LCF.ItemString(link)
    if type(link) ~= "string" then return nil end
    return link:match("item:[%-%d:]+")
end

function LCF.CanonicalRaid(name)
    if type(name) ~= "string" or isSecret(name) then return nil end
    local n = name:lower()
    if n:find("barrow") then return "Barrow Deeps" end
    if n:find("hyjal") then return "Hyjal Summit" end
    if n:find("onyxia") then return "Onyxia's Lair" end
    return nil
end

function LCF:CurrentRaid()
    local name, instanceType = GetInstanceInfo()
    if instanceType ~= "raid" then return nil end
    return self.CanonicalRaid(name) or name
end

function LCF.ShortName(name)
    if not name then return "?" end
    return Ambiguate and Ambiguate(name, "none") or (name:match("^[^-]+") or name)
end

-- Raid leader / assistants (or anyone when not in a group, for testing)
function LCF:IsCouncil(who)
    if not IsInGroup() then return true end
    who = who or "player"
    return UnitIsGroupLeader(who) or UnitIsGroupAssistant(who) or false
end


-- ------------------------------------------------------ loot master ---
-- Only the raid's master looter (or, with no master looter set, the raid leader)
-- can change LC marks and BiS picks. Their addon sends them to everyone else's.
local MASTER_LOOT = { master = true, masterlooter = true }

function LCF:MasterLooter()
    if not IsInGroup() then return nil end
    local getLM = (C_PartyInfo and C_PartyInfo.GetLootMethod) or GetLootMethod
    if getLM then
        local ok, method, partyID, raidID = pcall(getLM)
        local isML = ok and (MASTER_LOOT[tostring(method):lower()]
            or (Enum and Enum.LootMethod and method == Enum.LootMethod.Masterlooter))
        if isML then
            local unit
            if IsInRaid() and raidID then unit = "raid" .. raidID
            elseif partyID then unit = (partyID == 0) and "player" or ("party" .. partyID) end
            local name = unit and UnitName(unit)
            if name and not isSecret(name) then return self.ShortName(name), true end
        end
    end
    -- no master looter set: the raid / party leader
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, n do
        local u = (prefix == "party" and i == n) and "player" or (prefix .. i)
        if UnitIsGroupLeader(u) then
            local name = UnitName(u)
            if name and not isSecret(name) then return self.ShortName(name), false end
        end
    end
end

-- solo you can change your own copy; in a group only the master looter can
function LCF:CanEdit(quiet)
    if not IsInGroup() then return true end
    local ml = self:MasterLooter()
    if ml and ml == self.ShortName(UnitName("player")) then return true end
    if not quiet then
        self:Print(("Only the master looter%s can change Loot Council marks and BiS lists.")
            :format(ml and (" (" .. ml .. ")") or ""))
    end
    return false
end

-- master looter -> everyone: the LC marks and BiS picks (a few small messages)
function LCF:QueueSync(delay)
    if not IsInGroup() or not self:CanEdit(true) then return end
    if self.syncPending then return end
    self.syncPending = true
    C_Timer.After(delay or 2, function()
        self.syncPending = false
        self:SendSync()
    end)
end

function LCF:SendSync()
    if not IsInGroup() or not self:CanEdit(true) then return end
    local msgs = { "SYNC1" }
    local ids = {}
    for id, it in pairs(self.db.items) do if it.lc then ids[#ids + 1] = tostring(id) end end
    table.sort(ids)
    local chunk = {}
    for _, id in ipairs(ids) do
        chunk[#chunk + 1] = id
        if #chunk >= 28 then msgs[#msgs + 1] = "SYNCLC^" .. table.concat(chunk, ","); chunk = {} end
    end
    if #chunk > 0 then msgs[#msgs + 1] = "SYNCLC^" .. table.concat(chunk, ",") end
    for label, edits in pairs(self.db.bisEdits) do
        for slot, id in pairs(edits) do
            msgs[#msgs + 1] = ("SYNCBIS^%s^%d^%d"):format(label, slot, id)
        end
    end
    for who, items in pairs(self.db.got) do
        local list = {}
        for id in pairs(items) do list[#list + 1] = tostring(id) end
        table.sort(list)
        for i = 1, #list, 24 do
            msgs[#msgs + 1] = ("SYNCGOT^%s^%s"):format(who, table.concat(list, ",", i, math.min(i + 23, #list)))
        end
    end
    msgs[#msgs + 1] = "SYNC2^" .. #ids
    for i, m in ipairs(msgs) do
        C_Timer.After((i - 1) * 0.25, function() self:Send(m) end)   -- spaced out, WoW limits bursts
    end
    self.lastSync = time()
end

function LCF:OnSyncMessage(kind, who, a, b, c)
    if who == self.ShortName(UnitName("player")) then return end          -- our own echo
    if kind == "SYNCREQ" then
        if self:CanEdit(true) and time() - (self.lastSync or 0) > 10 then self:QueueSync(1) end
        return
    end
    local ml = self:MasterLooter()
    if not ml or who ~= ml then return end                                -- only the master looter's lists
    if kind == "SYNC1" then
        self.incoming = { lc = {}, bis = {}, got = {} }
    elseif kind == "SYNCGOT" and self.incoming then
        if a then
            self.incoming.got[a] = self.incoming.got[a] or {}
            for id in (b or ""):gmatch("%d+") do self.incoming.got[a][tonumber(id)] = time() end
        end
    elseif kind == "SYNCLC" and self.incoming then
        for id in (a or ""):gmatch("%d+") do self.incoming.lc[tonumber(id)] = true end
    elseif kind == "SYNCBIS" and self.incoming then
        local slot, id = tonumber(b), tonumber(c)
        if a and slot and id then
            self.incoming.bis[a] = self.incoming.bis[a] or {}
            self.incoming.bis[a][slot] = id
        end
    elseif kind == "SYNC2" and self.incoming then
        for id, it in pairs(self.db.items) do it.lc = self.incoming.lc[id] or false end
        self.db.bisEdits = self.incoming.bis
        self.db.got = self.incoming.got
        self.incoming = nil
        self:ApplyBisEdits()
        self:Print(("Got the Loot Council marks and BiS lists from the master looter %s."):format(ml))
        self:RefreshUI()
    end
end

function LCF:RequestSync()
    if IsInGroup() and not self:CanEdit(true) then self:Send("SYNCREQ") end
end

-- ---------------------------------------------------------- saved data ---

function LCF:InitDB()
    LootCouncilForeverDB = LootCouncilForeverDB or {}
    local db = LootCouncilForeverDB
    db.items   = db.items or {}     -- [itemID] = { name, link, raid, boss, lc, added }
    db.drops   = db.drops or {}     -- recent drops, newest first
    db.history = db.history or {}   -- awards
    db.got = db.got or {}           -- items players got: [player, lower case] = { [itemID] = time }
    db.playerSpec = db.playerSpec or {} -- spec you picked for a player in their gear window
    db.open    = db.open or {}      -- which raid/boss headings are open in the list
    db.bisEdits = db.bisEdits or {} -- your own BiS picks: [spec] = { [slot] = itemID (0 = empty) }
    db.version = 1
    self.db = db
end

function LCF:AddItem(itemID, link, raid, boss)
    itemID = tonumber(itemID)
    if not itemID then return nil, false end
    local it, isNew = self.db.items[itemID], false
    if not it then
        it = { lc = false, added = time() }
        self.db.items[itemID] = it
        isNew = true
    end
    if type(link) == "string" and link:find("|H") then
        it.link = link
        it.name = link:match("%[(.-)%]") or it.name
    end
    if raid and not it.raid then it.raid = raid end
    if boss and not it.boss then it.boss = boss end
    if not it.name or not it.link then
        local name, ilink = GetItemInfo(itemID)
        if name then it.name, it.link = name, it.link or ilink end
    end
    if isNew and not self.bulk then self:RefreshUI() end
    return it, isNew
end

function LCF:IsLC(itemID)
    local it = itemID and self.db and self.db.items[itemID]
    return it and it.lc or false
end

function LCF:SetLC(itemID, on)
    local it = self.db.items[itemID]
    if not self:CanEdit() then self:RefreshUI() return end
    if it then
        it.lc = on and true or false
        self:RefreshUI()
        self:QueueSync()
    end
end

function LCF:GET_ITEM_INFO_RECEIVED(itemID, success)
    local it = itemID and self.db.items[itemID]
    if it and success and (not it.name or not it.link) then
        local name, link = GetItemInfo(itemID)
        if name then
            it.name, it.link = name, it.link or link
            self:RefreshUI()
        end
    end
    -- many items can arrive at once: refresh the roll window once, a moment later
    if self.RefreshCouncil and not self.councilRefreshPending then
        self.councilRefreshPending = true
        C_Timer.After(0.2, function()
            self.councilRefreshPending = false
            self:RefreshCouncil()
        end)
    end
end

-- ------------------------------------------- Encounter Journal import ---

-- Fills the list with the loot of the three raids, if the journal has them.
function LCF:ScanJournal(quiet)
    if not (EJ_GetNumTiers and EJ_SelectTier and EJ_GetInstanceByIndex and EJ_SelectInstance
            and EJ_GetEncounterInfoByIndex and EJ_SelectEncounter and EJ_GetNumLoot) then
        if not quiet then self:Print("The Encounter Journal is not available. Items are added as they drop.") end
        return 0
    end
    local getLoot = (C_EncounterJournal and C_EncounterJournal.GetLootInfoByIndex) or EJ_GetLootInfoByIndex
    if not getLoot then return 0 end

    local added, raidsFound = 0, 0
    local ok, err = pcall(function()
        if EJ_ResetLootFilter then EJ_ResetLootFilter() end
        if C_EncounterJournal and C_EncounterJournal.ResetSlotFilter then C_EncounterJournal.ResetSlotFilter() end
        for t = 1, EJ_GetNumTiers() do
            EJ_SelectTier(t)
            local i = 1
            while true do
                local instanceID, instName = EJ_GetInstanceByIndex(i, true)
                if not instanceID then break end
                local raid = self.CanonicalRaid(instName)
                if raid then
                    raidsFound = raidsFound + 1
                    EJ_SelectInstance(instanceID)
                    local e = 1
                    while true do
                        local encName, _, encID = EJ_GetEncounterInfoByIndex(e, instanceID)
                        if not encName then break end
                        EJ_SelectEncounter(encID)
                        for l = 1, (EJ_GetNumLoot() or 0) do
                            local info = getLoot(l)
                            local itemID, link
                            if type(info) == "table" then
                                itemID, link = info.itemID, info.link
                            else
                                local a, _, _, _, _, _, g = getLoot(l)
                                itemID, link = a, g
                            end
                            if itemID then
                                local _, new = self:AddItem(itemID, link, raid, encName)
                                if new then added = added + 1 end
                            end
                        end
                        e = e + 1
                    end
                end
                i = i + 1
            end
        end
    end)
    if not ok then
        if not quiet then self:Print("Journal scan failed: " .. tostring(err)) end
    elseif not quiet then
        if raidsFound == 0 then
            self:Print("These raids are not in the Encounter Journal. Items are added as they drop, or with /lc add [item].")
        else
            self:Print(("Journal scan: %d new items added."):format(added))
        end
    end
    self:RefreshUI()
    return added
end

-- remove an item you added (and its entries in the drops list)
function LCF:RemoveItem(itemID)
    local it = itemID and self.db.items[itemID]
    if not it then return end
    if not self:CanEdit() then return end
    self.db.items[itemID] = nil
    for i = #self.db.drops, 1, -1 do
        if self.db.drops[i].itemID == itemID then table.remove(self.db.drops, i) end
    end
    self:Print("Removed " .. (it.link or it.name or ("item " .. itemID)))
    self:RefreshUI()
end

-- ------------------------------------------------- AtlasLoot loot list ---

-- Loads the raid loot copied from AtlasLoot (Data.lua). Also removes items an
-- earlier journal scan may have added for these raids, unless you marked them
-- or they dropped for you.
function LCF:ImportAtlas(quiet)
    local list = ns.ATLAS_LOOT
    if not list then return 0 end
    local known, added = {}, 0
    self.bulk = true
    for index, e in ipairs(list) do
        local raid, boss, itemID, name = e[1], e[2], e[3], e[4]
        known[itemID] = true
        local it, new = self:AddItem(itemID, nil, raid, boss)
        if it then
            it.raid, it.boss, it.order = raid, boss, index
            if not it.name and name ~= "" then it.name = name end
            if new then added = added + 1 end
        end
    end
    self.bulk = nil
    local dropped = {}
    for _, d in ipairs(self.db.drops) do dropped[d.itemID] = true end
    local removed = 0
    for id, it in pairs(self.db.items) do
        local ours = it.raid == "Barrow Deeps" or it.raid == "Hyjal Summit" or it.raid == "Onyxia's Lair"
        if ours and not known[id] and not it.lc and not dropped[id] then
            self.db.items[id] = nil
            removed = removed + 1
        end
    end
    if not quiet then
        self:Print(("Loot list loaded from AtlasLoot: %d items (%d new%s)."):format(
            #list, added, removed > 0 and (", " .. removed .. " old journal items removed") or ""))
    end
    self:RefreshUI()
    return added
end

-- ----------------------------------------------------------------- drops ---

LCF.recentDrop = {}   -- itemID -> time, to avoid double alerts

function LCF:RecordDrop(itemID, link, raid, boss)
    local now = time()
    if self.recentDrop[itemID] and now - self.recentDrop[itemID] < 120 then return end
    self.recentDrop[itemID] = now
    table.insert(self.db.drops, 1, { itemID = itemID, link = link, raid = raid, boss = boss, time = now })
    while #self.db.drops > 40 do table.remove(self.db.drops) end

    if self:IsLC(itemID) then
        local msg = "|cffff8000LOOT COUNCIL|r item dropped: " .. (link or ("item " .. itemID))
        self:Print(msg)
        if RaidNotice_AddMessage and RaidWarningFrame then
            RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] or { r = 1, g = 0.5, b = 0 })
        end
        if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then PlaySound(SOUNDKIT.RAID_WARNING) end
        if self:IsCouncil("player") and self.ShowMain then self:ShowMain("drops") end
    end
    self:RefreshUI()
end

local function qualityOf(itemID, slotQuality)
    if slotQuality then return slotQuality end
    local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(itemID)
    return q
end

function LCF:LOOT_READY()
    local raid = self:CurrentRaid()
    if not raid then return end
    local boss
    local ok, tname = pcall(UnitName, "target")
    if ok and tname and not isSecret(tname) and UnitIsDead("target") then boss = tname end
    for slot = 1, (GetNumLootItems() or 0) do
        local link = GetLootSlotLink(slot)
        local id = self.ItemID(link)
        if id then
            local q = qualityOf(id, select(5, GetLootSlotInfo(slot)))
            if not q or q >= 3 then
                self:AddItem(id, link, raid, boss)
                self:RecordDrop(id, link, raid, boss)
            end
        end
    end
end

-- who got the item in a loot message ("You receive loot: ..." / "Name receives loot: ...")
local function looterOf(msg, looter)
    if type(looter) == "string" and looter ~= "" and not isSecret(looter) then return LCF.ShortName(looter) end
    if msg:find("^You ") then return LCF.ShortName(UnitName("player")) end
    local name = msg:match("^([^%s]+[^:]-) receives? ")
    return name and LCF.ShortName(name)
end

function LCF:CHAT_MSG_LOOT(msg, _, _, _, looter)
    if isSecret(msg) or type(msg) ~= "string" then return end
    local raid = self:CurrentRaid()
    if not raid then return end
    local who = looterOf(msg, looter)
    for link in msg:gmatch("|c%x+|Hitem:[^|]+|h%[.-%]|h|r") do
        local id = self.ItemID(link)
        local q = id and qualityOf(id)
        if id and (not q or q >= 3) then
            self:AddItem(id, link, raid, nil)
            self:RecordDrop(id, link, raid, nil)
            -- looted to them in the raid: tick it as got (everyone's addon sees the same message)
            if who and self.db.items[id] then
                self:SetGot(who, { id }, true, true)
            end
        end
    end
end

-- Gargul awards (also items given by trade, which make no loot message)
function LCF.OnGargulAward(...)
    local award                               -- the award is the first table Gargul passes
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "table" and (v.awardedTo or v.itemLink or v.itemID) then award = v break end
    end
    if not award then return end
    local who = award.awardedTo or award.winner or award.player
    local id = award.itemID or (award.itemLink and LCF.ItemID(award.itemLink))
    if type(who) == "string" and id and LCF.db.items[id] then
        LCF:SetGot(who, { id }, true, true)
    end
end

-- ------------------------------------------------------- best in slot ---
-- ns.BIS (BiS.lua): itemID -> { { "CLASS", "Spec label" }, ... } from WoWSims Phase 1 sets


-- ------------------------------------------------- your own BiS edits ---
-- You can change any slot of a spec's BiS list to an item from the loot list.
-- The WoWSims list is kept, so a slot can always be reset.
local BIS_ORIGINAL
local TOKEN_SLOT = { Helm = 1, Pauldrons = 3, Chestguard = 5, Gloves = 10, Leggings = 7, Boots = 8 }
local PICK_SLOTS = {   -- which item types fit each character slot in the picker
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 },
    INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 },
    INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
    INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16, 17 },
    INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 },
    INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 },
    INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}

function LCF.ItemFitsSlot(itemID, slot, name)
    local tok = name and name:match("^Corrupted (%a+) of the")
    if tok and TOKEN_SLOT[tok] then return TOKEN_SLOT[tok] == slot end
    local equipLoc = select(4, GetItemInfoInstant(itemID))
    for _, s in ipairs(equipLoc and PICK_SLOTS[equipLoc] or {}) do
        if s == slot then return true end
    end
    return false
end


-- what each class can wear and wield (armor lets you wear lighter types too)
local ARMOR_OK = {   -- item class 4 subclasses: 1 cloth, 2 leather, 3 mail, 4 plate, 6 shield, 7 libram, 8 idol, 9 totem
    WARRIOR = { [1] = true, [2] = true, [3] = true, [4] = true, [6] = true },
    PALADIN = { [1] = true, [2] = true, [3] = true, [4] = true, [6] = true, [7] = true },
    HUNTER  = { [1] = true, [2] = true, [3] = true },
    SHAMAN  = { [1] = true, [2] = true, [3] = true, [6] = true, [9] = true },
    ROGUE   = { [1] = true, [2] = true },
    DRUID   = { [1] = true, [2] = true, [8] = true },
    PRIEST  = { [1] = true }, MAGE = { [1] = true }, WARLOCK = { [1] = true },
}
local WEAPON_OK = {  -- item class 2 subclasses
    -- 0 1h axe, 1 2h axe, 2 bow, 3 gun, 4 1h mace, 5 2h mace, 6 polearm, 7 1h sword, 8 2h sword,
    -- 10 staff, 13 fist, 15 dagger, 16 thrown, 18 crossbow, 19 wand
    WARRIOR = { [0]=1, [1]=1, [2]=1, [3]=1, [4]=1, [5]=1, [6]=1, [7]=1, [8]=1, [10]=1, [13]=1, [15]=1, [16]=1, [18]=1 },
    PALADIN = { [0]=1, [1]=1, [4]=1, [5]=1, [6]=1, [7]=1, [8]=1 },
    HUNTER  = { [0]=1, [1]=1, [2]=1, [3]=1, [6]=1, [7]=1, [8]=1, [10]=1, [13]=1, [15]=1, [16]=1, [18]=1 },
    ROGUE   = { [2]=1, [3]=1, [4]=1, [7]=1, [13]=1, [15]=1, [16]=1, [18]=1 },
    PRIEST  = { [4]=1, [10]=1, [15]=1, [19]=1 },
    SHAMAN  = { [0]=1, [1]=1, [4]=1, [5]=1, [10]=1, [13]=1, [15]=1 },
    MAGE    = { [7]=1, [10]=1, [15]=1, [19]=1 },
    WARLOCK = { [7]=1, [10]=1, [15]=1, [19]=1 },
    DRUID   = { [4]=1, [5]=1, [6]=1, [10]=1, [13]=1, [15]=1 },
}
local TOKEN_GROUP = {
    Harbinger = { WARRIOR = true, SHAMAN = true, WARLOCK = true },
    Sentinel  = { PALADIN = true, ROGUE = true, PRIEST = true },
    Warden    = { HUNTER = true, MAGE = true, DRUID = true },
}

function LCF.ItemFitsClass(itemID, class, name)
    if not class then return true end
    local group = name and name:match("^Corrupted %a+ of the (%a+)")
    if group and TOKEN_GROUP[group] then return TOKEN_GROUP[group][class] == true end
    local _, _, _, equipLoc, _, classID, subID = GetItemInfoInstant(itemID)
    if equipLoc == "INVTYPE_CLOAK" then return true end          -- every class wears cloaks
    if classID == 4 then
        if subID == 0 or subID == 5 then return true end           -- jewelry, trinkets, off-hand items
        return ARMOR_OK[class] and ARMOR_OK[class][subID] or false
    elseif classID == 2 then
        if subID == 14 or subID == 20 then return true end         -- misc
        return WEAPON_OK[class] and WEAPON_OK[class][subID] == 1 or false
    end
    return true
end

local function copyEntry(e) return e and { e[1], e[2], e[3], e[4] } or false end

-- a picked tier token -> the piece it gives this spec (shown in the slot, linked to the token)
local function labelKind(label)
    if label:find("Prot") or label:find("Bear") then return "tank" end
    if label == "Holy Paladin" or label == "Holy Priest" or label:find("Resto") then return "heal" end
    if label:find("Mage") or label:find("Warlock") or label:find("Balance") or label:find("Elemental")
       or label:find("Shadow Priest") then return "caster" end
    return "physical"
end

local function pieceForSpec(label, class, token, slot, original)
    local pieces = ns.TIER_PIECES and ns.TIER_PIECES[token] and ns.TIER_PIECES[token][class]
    if not pieces or #pieces == 0 then return nil end
    -- 1) the spec's own list already had that token's piece in this slot
    local o = original and original[label] and original[label][slot]
    if o and o[3] == token and o[1] ~= token then return o[1] end
    -- 2) a spec of the same class and kind uses that token's piece
    local kind = labelKind(label)
    for other, slots in pairs(original or {}) do
        local set = ns.BIS_SETS[other]
        if set and set.class == class and labelKind(other) == kind then
            for _, e in pairs(slots) do
                if e and e[3] == token and e[1] ~= token then return e[1] end
            end
        end
    end
    -- 3) only one piece for this class
    if #pieces == 1 then return pieces[1] end
    -- 4) the piece whose set is for that kind of spec (tank / healer / caster / physical)
    for _, id in ipairs(pieces) do
        if ns.TIER_KIND and ns.TIER_KIND[id] == kind then return id end
    end
    for _, id in ipairs(pieces) do
        if LCF.PieceKind and LCF.PieceKind(id) == kind then return id end
    end
    return pieces[1]
end

function LCF:ApplyBisEdits()
    local sets = ns.BIS_SETS
    if not sets then return end
    if not BIS_ORIGINAL then
        BIS_ORIGINAL = {}
        for label, set in pairs(sets) do
            local o = {}
            for slot = 1, 19 do o[slot] = copyEntry(set.slots[slot]) end
            BIS_ORIGINAL[label] = o
        end
    end
    -- start from the WoWSims lists, then put your picks on top
    for label, set in pairs(sets) do
        for slot = 1, 19 do set.slots[slot] = copyEntry(BIS_ORIGINAL[label][slot]) or nil end
    end
    for label, edits in pairs(self.db and self.db.bisEdits or {}) do
        local set = sets[label]
        if set then
            for slot, id in pairs(edits) do
                if id == 0 then
                    set.slots[slot] = nil
                else
                    local piece = pieceForSpec(label, set.class, id, slot, BIS_ORIGINAL)
                    if piece then
                        -- a tier token: show the piece it gives this spec, linked to the token
                        local pname = self.GetItemInfo(piece)
                        for _, slots in pairs(BIS_ORIGINAL) do
                            for _, e in pairs(slots) do if e and e[1] == piece then pname = pname or e[2] end end
                        end
                        set.slots[slot] = { piece, pname or ("item " .. piece), id, "", edited = true }
                    else
                        local it = self.db.items[id]
                        set.slots[slot] = { id, it and it.name or ("item " .. id), id, "", edited = true }
                    end
                end
            end
        end
    end
    -- rebuild item -> specs (tooltips, loot list, roll window) from the lists
    local bis = {}
    for label, set in pairs(sets) do
        for _, e in pairs(set.slots) do
            local key = e[3]
            if key then
                bis[key] = bis[key] or {}
                local dup
                for _, x in ipairs(bis[key]) do if x[2] == label then dup = true end end
                if not dup then table.insert(bis[key], { set.class, label }) end
            end
        end
    end
    for _, list in pairs(bis) do table.sort(list, function(a, b) return a[2] < b[2] end) end
    ns.BIS = bis
end

function LCF:IsBisEdited(label, slot)
    local e = self.db.bisEdits[label]
    return e and e[slot] ~= nil
end

-- itemID = nil puts the WoWSims item back, 0 leaves the slot empty
function LCF:SetBisSlot(label, slot, itemID)
    if not self:CanEdit() then return end
    local edits = self.db.bisEdits[label] or {}
    edits[slot] = itemID
    self.db.bisEdits[label] = next(edits) and edits or nil
    self:ApplyBisEdits()
    self:RefreshUI()
    self:QueueSync()
end

function LCF:BisFor(itemID)
    return itemID and ns.BIS and ns.BIS[itemID] or nil
end

function LCF.ClassText(class, text)
    local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c and c.colorStr then return ("|c%s%s|r"):format(c.colorStr, text) end
    return text
end

-- "Fury Warrior, Rogue (Mutilate) +3" in class colours, at most `max` names
function LCF:BisShort(itemID, max)
    local list = self:BisFor(itemID)
    if not list then return "" end
    max = max or 3
    local parts = {}
    for i, e in ipairs(list) do
        if i > max then
            parts[#parts + 1] = ("|cffaaaaaa+%d|r"):format(#list - max)
            break
        end
        parts[#parts + 1] = self.ClassText(e[1], e[2])
    end
    return table.concat(parts, ", ")
end

-- ------------------------------------------------- likely spec for a roller ---

local function isTankSpec(label) return label:find("Prot") or label:find("Bear") end
local function isHealSpec(label)
    return label == "Holy Paladin" or label == "Holy Priest" or label:find("Resto") ~= nil
end

-- small role icons (Blizzard's group-finder icons) for names in lists
local ROLE_ICON = {
    healer = "|TInterface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES:13:13:0:0:64:64:20:39:1:20|t",
    tank   = "|TInterface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES:13:13:0:0:64:64:0:19:22:41|t",
}
function LCF:RoleIcon(name)
    local role = name and self:ParseRole(name)
    return role and ROLE_ICON[role] and (ROLE_ICON[role] .. " ") or ""
end
local CASTER_WORDS = { "Balance", "Resto", "Mage", "Holy", "Shadow", "Elemental", "Warlock" }
local function isCasterSpec(label)
    for _, w in ipairs(CASTER_WORDS) do if label:find(w) then return true end end
    return false
end

-- "physical" (Agility/Strength, no caster stats), "caster" (Intellect/spell power, no Agi/Str) or nil
function LCF:ItemStatType(itemID, link)
    local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
    if not getStats then return nil end
    local ok, stats = pcall(getStats, link or ("item:" .. itemID))
    if not ok or type(stats) ~= "table" then return nil end
    local phys = (stats.ITEM_MOD_AGILITY_SHORT or 0) + (stats.ITEM_MOD_STRENGTH_SHORT or 0)
    local cast = (stats.ITEM_MOD_INTELLECT_SHORT or 0) + (stats.ITEM_MOD_SPELL_POWER_SHORT or 0)
        + (stats.ITEM_MOD_SPELL_DAMAGE_DONE_SHORT or 0) + (stats.ITEM_MOD_SPELL_HEALING_DONE_SHORT or 0)
    if phys > 0 and cast == 0 then return "physical" end
    if cast > 0 and phys == 0 then return "caster" end
    return nil
end

-- tank / healer / dps from the parse file (healers are the ones set with /lc_healer in Discord)
function LCF:ParseRole(name)
    local p = self.ParseRecord and self:ParseRecord(name)
    return p and p.role or nil
end

-- the specs of this player's class the item is BiS for, narrowed by item stats and tank/dps role
function LCF:LikelyBisSpecs(itemID, link, class, name)
    local specs = {}
    class = class and tostring(class):upper()
    for _, b in ipairs(self:BisFor(itemID) or {}) do
        if b[1] == class then specs[#specs + 1] = b[2] end
    end
    local narrowed = false
    local function keep(test)
        if #specs < 2 then return end
        local out = {}
        for _, l in ipairs(specs) do if test(l) then out[#out + 1] = l end end
        if #out > 0 and #out < #specs then specs, narrowed = out, true end
    end
    local stat = self:ItemStatType(itemID, link)
    if stat == "physical" then keep(function(l) return not isCasterSpec(l) end) end
    if stat == "caster" then keep(function(l) return isCasterSpec(l) end) end
    local role = name and self:ParseRole(name)
    local mismatch
    if role == "healer" then
        keep(function(l) return isHealSpec(l) end)
        local anyHeal = false
        for _, l in ipairs(specs) do if isHealSpec(l) then anyHeal = true end end
        if #specs > 0 and not anyHeal then mismatch = "not for healer" end
    elseif role == "tank" then
        keep(function(l) return isTankSpec(l) end)
        local anyTank = false
        for _, l in ipairs(specs) do if isTankSpec(l) then anyTank = true end end
        if #specs > 0 and not anyTank then mismatch = "not for tank" end
    elseif role == "dps" then
        keep(function(l) return not isTankSpec(l) and not isHealSpec(l) end)
        local anyDps = false
        for _, l in ipairs(specs) do if not isTankSpec(l) and not isHealSpec(l) then anyDps = true end end
        if #specs > 0 and not anyDps then mismatch = "tank spec only" end
    end
    return specs, narrowed, mismatch
end

-- ------------------------------------------------------- tooltip tag ---

local function tooltipTag(tooltip, data)
    if not tooltip or not tooltip.AddLine then return end
    local id = data and data.id
    if not id and tooltip.GetItem then
        local _, link = tooltip:GetItem()
        id = LCF.ItemID(link)
    end
    if id and not isSecret(id) then
        local added = false
        if LCF:IsLC(id) then
            tooltip:AddLine("|cffff8000Loot Council|r")
            added = true
        end
        if LCF:BisFor(id) then
            tooltip:AddLine("|cff00ff96BiS:|r " .. LCF:BisShort(id, 4), 1, 1, 1, true)
            added = true
        end
        if added and tooltip.Show and not data then tooltip:Show() end
    end
end

function LCF:HookTooltips()
    if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, tooltipTag)
    else
        for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
            if tt and tt.HookScript then tt:HookScript("OnTooltipSetItem", function(t) tooltipTag(t) end) end
        end
    end
end

-- ------------------------------------------------- equipped item lookup ---

local SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_BODY = { 4 },
    INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 },
    INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 },
    INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 },
    INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18, 16 },
    INVTYPE_RANGEDRIGHT = { 18, 16 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}

-- item name from the built-in loot list (works before the game has loaded the item)
local atlasNames
function LCF.AtlasName(itemID)
    if not atlasNames then
        atlasNames = {}
        for _, a in ipairs(ns.ATLAS_LOOT or {}) do atlasNames[a[3]] = a[4] end
    end
    return atlasNames[itemID]
end

-- the gear slots an item goes in; a tier token goes in the slot of the piece it gives
function LCF.SlotsFor(itemID)
    local equipLoc = select(4, GetItemInfoInstant(itemID))
    if equipLoc and SLOTS[equipLoc] then return SLOTS[equipLoc] end
    local it = LCF.db and LCF.db.items and LCF.db.items[itemID]
    local name = (it and it.name) or LCF.AtlasName(itemID) or LCF.GetItemInfo(itemID)
    local word = name and name:match("^Corrupted (%a+) of the")
    if word and TOKEN_SLOT[word] then return { TOKEN_SLOT[word] } end
end

function LCF.EquippedFor(itemID)
    local slots = LCF.SlotsFor(itemID)
    local out = {}
    if slots then
        for _, s in ipairs(slots) do
            local s1 = LCF.ItemString(GetInventoryItemLink("player", s))
            if s1 then out[#out + 1] = s1 end
            if #out == 2 then break end
        end
    end
    return out
end

-- --------------------------------------------------------- roll sessions ---
-- sessions[id] = { id, itemID, link, by, time, responses = { [name] = {resp, roll, eq = {..}} } }

LCF.sessions, LCF.sessionOrder, LCF.outbox = {}, {}, {}

local function sendNow(msg, channel, target)
    local ok, res = pcall(C_ChatInfo.SendAddonMessage, PREFIX, msg, channel, target)
    return ok and (res == nil or res == true or res == 0)
end

function LCF:Send(msg)
    if not IsInGroup() then              -- solo: talk to ourselves so you can test
        self:OnMessage(msg, UnitName("player"))
        return
    end
    local channel = IsInRaid() and "RAID" or "PARTY"
    if InCombatLockdown() or not sendNow(msg, channel) then
        table.insert(self.outbox, { msg, channel })
    end
end

function LCF:PLAYER_REGEN_ENABLED()
    local queue = self.outbox
    self.outbox = {}
    for _, m in ipairs(queue) do
        if not sendNow(m[1], m[2]) then table.insert(self.outbox, m) end
    end
end

function LCF:StartRoll(itemID, link)
    if not self:IsCouncil("player") then
        self:Print("Only the raid leader or an assistant can start a roll.")
        return
    end
    local id = ("%d-%d"):format(time() % 100000, itemID)
    local istr = self.ItemString(link) or ("item:" .. itemID)
    self:Send(("ROLL^%s^%d^%s"):format(id, itemID, istr))
end

function LCF:Respond(sessionID, resp)
    local s = self.sessions[sessionID]
    if not s then return end
    local eq = self.EquippedFor(s.itemID)
    if resp == "need" or resp == "off" then
        pcall(RandomRoll, 1, 100)
    end
    self:Send(("RESP^%s^%s^%s^%s"):format(sessionID, resp, eq[1] or "-", eq[2] or "-"))
end

function LCF:Award(sessionID, player)
    local s = self.sessions[sessionID]
    if not s then return end
    local text = ("%s awarded to %s"):format(s.link or ("item " .. s.itemID), self.ShortName(player))
    if IsInGroup() then
        pcall(SendChatMessage, text, IsInRaid() and "RAID" or "PARTY")
    else
        self:Print(text)
    end
    table.insert(self.db.history, 1, { itemID = s.itemID, link = s.link, player = self.ShortName(player), time = time() })
    self:SetGot(player, { s.itemID }, true, true)
    while #self.db.history > 200 do table.remove(self.db.history) end
    s.awardedTo = self.ShortName(player)
    self:Send(("END^%s^%s"):format(sessionID, s.awardedTo))
end

function LCF:OnMessage(msg, sender)
    if type(msg) ~= "string" or isSecret(msg) then return end
    local kind, a, b, c, d = strsplit("^", msg)
    local who = self.ShortName(sender)

    if kind == "ROLL" then
        if IsInGroup() and not self:IsCouncil(who) then return end
        local itemID = tonumber(b)
        if not itemID or self.sessions[a] then return end
        local name, link = GetItemInfo(c)
        local s = { id = a, itemID = itemID, link = link or (self.db.items[itemID] and self.db.items[itemID].link),
                    by = who, time = time(), responses = {} }
        self.sessions[a] = s
        table.insert(self.sessionOrder, 1, a)
        if self.ShowRollPopup then self:ShowRollPopup(s) end
        if self:IsCouncil("player") and self.ShowCouncil then self:ShowCouncil(a) end

    elseif kind == "RESP" then
        local s = self.sessions[a]
        if not s then return end
        local r = s.responses[who] or {}
        r.resp = b
        r.eq = {}
        if c and c ~= "-" then r.eq[#r.eq + 1] = c end
        if d and d ~= "-" then r.eq[#r.eq + 1] = d end
        s.responses[who] = r
        if self.RefreshCouncil then self:RefreshCouncil() end

    elseif kind == "SYNC1" or kind == "SYNCLC" or kind == "SYNCBIS" or kind == "SYNCGOT" or kind == "SYNC2" or kind == "SYNCREQ" then
        self:OnSyncMessage(kind, who, a, b, c)

    elseif kind == "VOTE" then
        -- a = itemID, b = player voted for ("-" = take the vote back)
        self:ApplyVote(who, tonumber(a), b)

    elseif kind == "END" then
        local s = self.sessions[a]
        if s then
            s.awardedTo = b
            if self.HideRollPopup then self:HideRollPopup(a) end
            if self.RefreshCouncil then self:RefreshCouncil() end
        end
    end
end

function LCF:CHAT_MSG_ADDON(prefix, msg, channel, sender)
    if prefix == PREFIX then self:OnMessage(msg, sender) end
end

-- "/roll" results, e.g. "Name rolls 57 (1-100)"
local rollPattern
local function buildRollPattern()
    local fmt = RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)"
    fmt = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
    fmt = fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
    rollPattern = "^" .. fmt .. "$"
end

function LCF:CHAT_MSG_SYSTEM(msg)
    if type(msg) ~= "string" or isSecret(msg) then return end
    if not rollPattern then buildRollPattern() end
    local name, roll, low, high = msg:match(rollPattern)
    roll, low, high = tonumber(roll), tonumber(low), tonumber(high)
    if not name or low ~= 1 or high ~= 100 then return end
    name = self.ShortName(name)
    -- give the roll to the newest open session this player answered
    for _, id in ipairs(self.sessionOrder) do
        local s = self.sessions[id]
        local r = s and s.responses[name]
        if r and not s.awardedTo and not r.roll and time() - s.time < 600 then
            r.roll = roll
            if self.RefreshCouncil then self:RefreshCouncil() end
            return
        end
    end
end

-- ------------------------------------------------- Warcraft Logs parses ---
-- LootCouncilForever_Parses is written by the Discord bot (ParseData.lua).

local parseIndex
local function parsePlayers()
    local data = LootCouncilForever_Parses
    if type(data) ~= "table" or type(data.players) ~= "table" then return nil end
    if not parseIndex then
        -- Warcraft Logs keeps Forever names with the surname ("Yarona Moondrifter");
        -- the game may show only "Yarona". Index full name, name without spaces and first name.
        parseIndex = {}
        local first = {}
        for name, p in pairs(data.players) do
            p.name = name
            local full = name:lower()
            parseIndex[full] = p
            parseIndex[(full:gsub("%s+", ""))] = p
            local f = full:match("^(%S+)")
            if f then
                if first[f] == nil then first[f] = p elseif first[f] ~= p then first[f] = false end
            end
        end
        for f, p in pairs(first) do
            if p and parseIndex[f] == nil then parseIndex[f] = p end
        end
    end
    return parseIndex
end

local function findParse(idx, name)
    local n = LCF.ShortName(name):lower()
    return idx[n] or idx[(n:gsub("%s+", ""))] or idx[n:match("^(%S+)") or n]
end

-- the Warcraft Logs entry for a player (nil if they're not in the latest log)
function LCF:ParseRecord(name)
    local idx = parsePlayers()
    return idx and name and findParse(idx, name) or nil
end

-- everyone in the latest log, for when you're not in a group
function LCF:ParsePlayerList()
    local d = LootCouncilForever_Parses
    local out = {}
    if type(d) == "table" and type(d.players) == "table" then
        for name, p in pairs(d.players) do
            local class = type(p.class) == "string" and p.class:upper():gsub("%s+", "") or nil
            out[#out + 1] = { name = name, class = class }
        end
    end
    return out
end

function LCF:HasParses()
    return parsePlayers() ~= nil
end

function LCF:ParseInfo()
    local d = LootCouncilForever_Parses
    if type(d) ~= "table" then return nil end
    return d.label, d.updated
end

-- today's average parse and the historical Best Perf. Avg for a raid
LCF.PARSE_RAID = "Hyjal Summit"   -- only Hyjal Summit parses are shown

function LCF:ParseFor(name, raid)
    raid = self.PARSE_RAID
    local idx = parsePlayers()
    if not idx or not name then return nil, nil end
    local p = findParse(idx, name)
    if not p then return nil, nil end
    -- per-raid numbers (Best Perf. Avg, Today / Historical) when we know the raid
    if raid and type(p.zones) == "table" then
        local z = p.zones[raid]
        if type(z) == "table" then return z.today, z.hist end
        return nil, nil                -- no parses for this raid
    end
    if type(p.zones) == "table" and p.today == nil and p.hist == nil then
        return nil, nil
    end
    local hist
    if type(p.hist) == "number" then
        hist = p.hist                      -- Historical Avg from the latest log
    elseif type(p.hist) == "table" then
        hist = raid and p.hist[raid]
        if not hist then
            for _, v in pairs(p.hist) do hist = math.max(hist or 0, v) end
        end
    end
    return p.today, hist
end

function LCF.ParseColor(v)
    if not v then return "ff666666" end
    if v >= 100 then return "ffe5cc80" end
    if v >= 99 then return "ffe268a8" end
    if v >= 95 then return "ffff8000" end
    if v >= 75 then return "ffa335ee" end
    if v >= 50 then return "ff0070ff" end
    if v >= 25 then return "ff1eff00" end
    return "ff9d9d9d"
end

function LCF.FormatParse(v)
    if not v then return "|cff666666-|r" end
    return ("|c%s%.1f|r"):format(LCF.ParseColor(v), v)
end


-- ------------------------------------------------- stat change on equip ---
-- What a roller gains or loses if they equip the dropped item instead of what they wear:
-- rings / trinkets / one-handers replace the weaker of the two they wear, a two-hander
-- replaces main hand + off hand.
local STAT_ORDER = {
    "ITEM_MOD_STRENGTH_SHORT", "ITEM_MOD_AGILITY_SHORT", "ITEM_MOD_STAMINA_SHORT", "ITEM_MOD_INTELLECT_SHORT",
    "ITEM_MOD_SPIRIT_SHORT", "ITEM_MOD_ATTACK_POWER_SHORT", "ITEM_MOD_RANGED_ATTACK_POWER_SHORT",
    "ITEM_MOD_SPELL_POWER_SHORT", "ITEM_MOD_SPELL_HEALING_DONE_SHORT", "ITEM_MOD_SPELL_DAMAGE_DONE_SHORT",
    "ITEM_MOD_HIT_RATING_SHORT", "ITEM_MOD_CRIT_RATING_SHORT", "ITEM_MOD_HASTE_RATING_SHORT",
    "ITEM_MOD_EXPERTISE_RATING_SHORT", "LCF_DODGE_PARRY", "ITEM_MOD_MASTERY_RATING_SHORT", "ITEM_MOD_MANA_REGENERATION_SHORT",
    "ITEM_MOD_DEFENSE_SKILL_RATING_SHORT", "ITEM_MOD_DODGE_RATING_SHORT", "ITEM_MOD_PARRY_RATING_SHORT",
    "ITEM_MOD_BLOCK_RATING_SHORT", "ITEM_MOD_BLOCK_VALUE_SHORT", "RESISTANCE0_NAME", "ITEM_MOD_DAMAGE_PER_SECOND_SHORT",
}
local STAT_SHORT = {
    ITEM_MOD_STRENGTH_SHORT = "Str", ITEM_MOD_AGILITY_SHORT = "Agi", ITEM_MOD_STAMINA_SHORT = "Sta",
    ITEM_MOD_INTELLECT_SHORT = "Int", ITEM_MOD_SPIRIT_SHORT = "Spi", ITEM_MOD_ATTACK_POWER_SHORT = "AP",
    ITEM_MOD_RANGED_ATTACK_POWER_SHORT = "RAP", ITEM_MOD_SPELL_POWER_SHORT = "SP",
    ITEM_MOD_SPELL_HEALING_DONE_SHORT = "Heal", ITEM_MOD_SPELL_DAMAGE_DONE_SHORT = "SpDmg",
    ITEM_MOD_HIT_RATING_SHORT = "Hit", ITEM_MOD_CRIT_RATING_SHORT = "Crit", ITEM_MOD_HASTE_RATING_SHORT = "Haste",
    ITEM_MOD_EXPERTISE_RATING_SHORT = "Exp", LCF_DODGE_PARRY = "% Exp", ITEM_MOD_MASTERY_RATING_SHORT = "Mast",
    ITEM_MOD_MANA_REGENERATION_SHORT = "MP5", ITEM_MOD_DEFENSE_SKILL_RATING_SHORT = "Def",
    ITEM_MOD_DODGE_RATING_SHORT = "Dodge", ITEM_MOD_PARRY_RATING_SHORT = "Parry",
    ITEM_MOD_BLOCK_RATING_SHORT = "Block", ITEM_MOD_BLOCK_VALUE_SHORT = "BlkVal", RESISTANCE0_NAME = "Armor",
    ITEM_MOD_DAMAGE_PER_SECOND_SHORT = "DPS",
}
local STAT_RANK = {}
for i, k in ipairs(STAT_ORDER) do STAT_RANK[k] = i end

-- "Equip: ... chance for your attacks to be dodged or parried ... by 1.5%" is an equip line,
-- not a normal stat, so it's read from the item's tooltip text
local DODGE_PARRY_KEY = "LCF_DODGE_PARRY"
local tooltipCache = {}
local function dodgeParryReduction(linkOrString)
    if tooltipCache[linkOrString] ~= nil then return tooltipCache[linkOrString] or nil end
    if not (C_TooltipInfo and C_TooltipInfo.GetHyperlink) then return nil end
    local link = linkOrString
    if type(link) == "string" and not link:find("|H") and link:find("^item:") then
        link = select(2, LCF.GetItemInfo(link)) or link
    end
    local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
    if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
    local total = 0
    for _, line in ipairs(data.lines) do
        local text = line.leftText
        if type(text) == "string" and not (issecretvalue and issecretvalue(text)) then
            local low = text:lower()
            if low:find("dodge") and (low:find("parr") or low:find("be dodged")) and
               (low:find("reduc") or low:find("chance")) then
                local n = tonumber(low:match("(%d+%.?%d*)%s*%%"))
                if n then total = total + n end
            end
        end
    end
    tooltipCache[linkOrString] = (total > 0) and total or false
    return total > 0 and total or nil
end

-- ask the game to load an item now (once), instead of waiting for it to turn up
local requested = {}
local function requestItem(linkOrString)
    local id = LCF.ItemID and LCF.ItemID(linkOrString) or tonumber(tostring(linkOrString):match("item:(%d+)"))
    if not id or requested[id] then return end
    requested[id] = true
    if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, id)
    else
        LCF.GetItemInfo(id)
    end
end

local statsCache = {}
local function itemStats(linkOrString)
    if not linkOrString then return nil end
    if statsCache[linkOrString] then return statsCache[linkOrString] end
    local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
    if not getStats then return nil end
    -- the stats lookup wants a full item link; short "item:..." strings are turned into one
    local link = linkOrString
    if type(link) == "string" and not link:find("|H") then
        link = select(2, LCF.GetItemInfo(linkOrString))
        if not link then requestItem(linkOrString) return nil end
    end
    local ok, t = pcall(getStats, link)
    if not ok or type(t) ~= "table" then requestItem(linkOrString) return nil end
    local copy = {}
    for k, v in pairs(t) do copy[k] = v end
    local dp = dodgeParryReduction(link)
    if dp and not copy.ITEM_MOD_EXPERTISE_RATING_SHORT then copy[DODGE_PARRY_KEY] = dp end
    statsCache[linkOrString] = copy
    return copy
end

local function itemLevel(linkOrString)
    local ok, lvl = pcall(function()
        if C_Item and C_Item.GetDetailedItemLevelInfo then return C_Item.GetDetailedItemLevelInfo(linkOrString) end
        return select(4, LCF.GetItemInfo(linkOrString))
    end)
    return ok and tonumber(lvl) or 0
end

-- -> list of { key, name, short, delta } (biggest change first within the usual stat order),
--    or nil + "loading" while the game is still loading an item
function LCF:StatChange(newLink, equipped)
    local new = itemStats(newLink)
    for _, istr in ipairs(equipped or {}) do itemStats(istr) end     -- start loading all of them now
    if not new then return nil, "loading" end
    local old = {}
    equipped = equipped or {}
    local equipLoc = newLink and select(4, GetItemInfoInstant(newLink))
    local replaced = {}
    if equipLoc == "INVTYPE_2HWEAPON" then
        replaced = equipped                                  -- main hand + off hand
    elseif #equipped >= 2 then
        local a, b = equipped[1], equipped[2]                -- the weaker one gets replaced
        replaced = { itemLevel(a) <= itemLevel(b) and a or b }
    elseif equipped[1] then
        replaced = { equipped[1] }
    end
    for _, istr in ipairs(replaced) do
        local st = itemStats(istr)
        if not st then return nil, "loading" end
        for k, v in pairs(st) do old[k] = (old[k] or 0) + v end
    end
    local keys = {}
    for k in pairs(new) do keys[k] = true end
    for k in pairs(old) do keys[k] = true end
    local out = {}
    for k in pairs(keys) do
        if k:find("^ITEM_MOD_") or k == "RESISTANCE0_NAME" or k == DODGE_PARRY_KEY then
            local d = (new[k] or 0) - (old[k] or 0)
            if math.abs(d) >= 0.05 then
                local name = (k == DODGE_PARRY_KEY and "Chance to be dodged / parried reduced (%)")
                    or (type(_G[k]) == "string" and _G[k]) or k:gsub("^ITEM_MOD_", ""):gsub("_SHORT$", "")
                out[#out + 1] = { key = k, name = name, short = STAT_SHORT[k] or name, delta = d }
            end
        end
    end
    table.sort(out, function(x, y)
        local rx, ry = STAT_RANK[x.key] or 99, STAT_RANK[y.key] or 99
        if rx ~= ry then return rx < ry end
        return x.name < y.name
    end)
    return out, (#replaced == 0) and "empty" or nil
end


-- rough "how big is this upgrade" score from the stat change: only offensive stats count
-- (no Stamina, Armor, resistances or other defensive stats), weighted for the roller's role
-- (from the parse data) and class. An estimate to compare rollers, not a sim.
-- physical damage, in attack power per point (your numbers):
--   Strength: 2 AP for Warrior, Paladin, Shaman, Druid; 1 for Rogue; Hunter 2 but melee only
--   Agility:  1 AP for Druid (cat) and Rogue, 2 for Hunter, 0 for the others;
--             every class also gets 1% crit per 20 Agility
--   1% Hit = HIT_AP, 1% crit = CRIT_AP, 1% expertise / less dodged or parried = EXP_AP
-- value of 1% crit (= 14 crit rating) in attack power, from your table; the addon doesn't know
-- the spec, so DPS uses the spec average and tanks (from the parse data) the tank value
local CRIT_AP = { DRUID = 30.6, HUNTER = 37.6, PALADIN = 48.8, ROGUE = 20.1, SHAMAN = 39.3, WARRIOR = 32.4 }
local CRIT_AP_TANK = { DRUID = 25.5, PALADIN = 36.0, WARRIOR = 25.7 }
local CRIT_AP_HUNTER_MELEE = 54.0        -- Survival
local CRIT_RATING_PER_PCT = 14
-- 1% hit / 1% expertise (10 rating each) in attack power, per class, from your table.
-- The spec isn't known, so: Rogue = average of the 3 specs, Warrior = Arms + Fury,
-- Hunter = BM + MM, or Survival when the item is BiS for a melee / weave hunter.
local HIT_AP = { DRUID = 19.7, HUNTER = 28.05, PALADIN = 28.6, ROGUE = 14.5, SHAMAN = 48.2, WARRIOR = 27.25 }
local EXP_AP = { DRUID = 18.9, HUNTER = 11.75, PALADIN = 56.7, ROGUE = 22.9, SHAMAN = 48.2, WARRIOR = 26.65 }
local HIT_AP_HUNTER_MELEE, EXP_AP_HUNTER_MELEE = 52.5, 31.0
-- 1% haste (10 rating) per class, from your tables. Melee / hunters in attack power,
-- casters in spell damage, healers in healing (spec averages where the spec isn't known).
local HASTE_AP = { DRUID = 7.5, HUNTER = 15.15, PALADIN = 36.4, ROGUE = 14.7, SHAMAN = 24.9, WARRIOR = 19.0 }
local HASTE_AP_TANK = { DRUID = 15.5, PALADIN = 16.0, WARRIOR = 12.5 }
local HASTE_AP_HUNTER_MELEE = 20.5
local HASTE_SPELL = { DRUID = 10.7, MAGE = 9.07, PRIEST = 6.8, SHAMAN = 15.1, WARLOCK = 6.87 }
local HASTE_HEAL = { DRUID = 12.8, PALADIN = 19.0, PRIEST = 25.15, SHAMAN = 17.0 }
local AP_STR = { WARRIOR = 2, PALADIN = 2, SHAMAN = 2, DRUID = 2, ROGUE = 1, HUNTER = 2 }
local AP_AGI = { WARRIOR = 0, PALADIN = 0, SHAMAN = 0, DRUID = 1, ROGUE = 1, HUNTER = 2 }
local function critAP(class, hunterMelee, tank)
    if tank and CRIT_AP_TANK[class] then return CRIT_AP_TANK[class] end
    if class == "HUNTER" and hunterMelee then return CRIT_AP_HUNTER_MELEE end
    return CRIT_AP[class] or 30
end
local function physWeights(class, hunterMelee)
    local str = AP_STR[class] or 2
    if class == "HUNTER" and not hunterMelee then str = 0 end      -- ranged damage: Agility only
    local crit = critAP(class, hunterMelee)
    local hitAP = (class == "HUNTER" and hunterMelee) and HIT_AP_HUNTER_MELEE or (HIT_AP[class] or 25)
    local expAP = (class == "HUNTER" and hunterMelee) and EXP_AP_HUNTER_MELEE or (EXP_AP[class] or 25)
    return {
        ITEM_MOD_STRENGTH_SHORT = str,
        ITEM_MOD_AGILITY_SHORT = (AP_AGI[class] or 0) + crit / 20,
        ITEM_MOD_ATTACK_POWER_SHORT = 1,
        ITEM_MOD_RANGED_ATTACK_POWER_SHORT = (class == "HUNTER") and 1 or 0,
        ITEM_MOD_HIT_RATING_SHORT = "rate" .. hitAP .. ":10",
        ITEM_MOD_CRIT_RATING_SHORT = "crit" .. crit,
        ITEM_MOD_HASTE_RATING_SHORT = "rate" .. ((class == "HUNTER" and hunterMelee) and HASTE_AP_HUNTER_MELEE
                                               or (HASTE_AP[class] or 15)) .. ":10",
        ITEM_MOD_EXPERTISE_RATING_SHORT = "rate" .. expAP .. ":10",
        LCF_DODGE_PARRY = expAP,             -- 1% less dodged/parried = 1% expertise
        ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 14,
    }
end
local W_CASTER = { ITEM_MOD_SPELL_POWER_SHORT = 1, ITEM_MOD_SPELL_DAMAGE_DONE_SHORT = 1, ITEM_MOD_INTELLECT_SHORT = 0.4,
                   ITEM_MOD_HIT_RATING_SHORT = "pct12", ITEM_MOD_CRIT_RATING_SHORT = "pct10",
                   ITEM_MOD_HASTE_RATING_SHORT = "pct10", ITEM_MOD_SPIRIT_SHORT = 0.1,
                   ITEM_MOD_MANA_REGENERATION_SHORT = 0.5 }
local W_HEAL = { ITEM_MOD_SPELL_HEALING_DONE_SHORT = 1, ITEM_MOD_SPELL_POWER_SHORT = 1, ITEM_MOD_INTELLECT_SHORT = 0.6,
                 ITEM_MOD_MANA_REGENERATION_SHORT = 2, ITEM_MOD_SPIRIT_SHORT = 0.3, ITEM_MOD_CRIT_RATING_SHORT = "pct10",
                 ITEM_MOD_HASTE_RATING_SHORT = "pct10" }
local CASTER_CLASS = { MAGE = true, WARLOCK = true, PRIEST = true }
local HYBRID_CLASS = { DRUID = true, SHAMAN = true, PALADIN = true }

local W_PHYS_ANY = physWeights("WARRIOR")
local function withHaste(base, perPct)
    local w = {}
    for k, v in pairs(base) do w[k] = v end
    w.ITEM_MOD_HASTE_RATING_SHORT = "rate" .. perPct .. ":10"
    return w
end
local function weightsFor(role, class, list, hunterMelee)
    if role == "tank" then       -- only offensive stats count, for tanks too (threat)
        local w = physWeights(class, false)
        local crit = critAP(class, false, true)
        w.ITEM_MOD_CRIT_RATING_SHORT = "crit" .. crit
        w.ITEM_MOD_AGILITY_SHORT = (AP_AGI[class] or 0) + crit / 20
        w.ITEM_MOD_HASTE_RATING_SHORT = "rate" .. (HASTE_AP_TANK[class] or 12.5) .. ":10"
        return w, "tank"
    end
    if role == "healer" then return withHaste(W_HEAL, HASTE_HEAL[class] or 17), "healer" end
    if CASTER_CLASS[class] then return withHaste(W_CASTER, HASTE_SPELL[class] or 9), "caster" end
    if HYBRID_CLASS[class] then      -- the item's own stats decide: caster or physical
        local cast, phys = 0, 0
        for _, st in ipairs(list) do
            if W_CASTER[st.key] and not W_PHYS_ANY[st.key] then cast = cast + math.abs(st.delta) end
            if W_PHYS_ANY[st.key] and not W_CASTER[st.key] then phys = phys + math.abs(st.delta) end
        end
        if cast > phys then return withHaste(W_CASTER, HASTE_SPELL[class] or 9), "caster" end
    end
    return physWeights(class, hunterMelee), "physical"
end

-- "pctN": shown as a percent on the item (small numbers) = N per 1%, else a rating = 1 per point
local function weightOf(w, delta)
    if type(w) == "string" and w:find("^rate") then       -- "rate<AP per 1%>:<rating per 1%>"
        local perPct, ratingPerPct = w:match("rate([%d%.]+):([%d%.]+)")
        perPct, ratingPerPct = tonumber(perPct), tonumber(ratingPerPct)
        return (math.abs(delta) <= 6) and perPct or perPct / ratingPerPct
    end
    if type(w) == "string" and w:find("^crit") then
        local perPct = tonumber(w:match("crit([%d%.]+)"))
        return (math.abs(delta) <= 6) and perPct or perPct / CRIT_RATING_PER_PCT
    end
    if type(w) == "string" then
        local n = tonumber(w:match("pct(%d+)"))
        return (math.abs(delta) <= 6) and n or 1
    end
    return w or 0
end

-- hunters use Strength only for melee: count it when the item is BiS for a melee / weave hunter
local function hunterMeleeItem(itemID)
    local melee, ranged = false, false
    for _, x in ipairs(itemID and LCF:BisFor(itemID) or {}) do
        if x[1] == "HUNTER" then
            if x[2]:find("Melee") or x[2]:find("Weave") then melee = true else ranged = true end
        end
    end
    return melee and not ranged
end

function LCF:UpgradeScore(list, class, name, itemID)
    if not list then return nil end
    local W, kind = weightsFor(name and self:ParseRole(name), class, list,
        class == "HUNTER" and hunterMeleeItem(itemID))
    local score, parts = 0, {}
    for _, st in ipairs(list) do
        local p = st.delta * weightOf(W[st.key], st.delta)
        parts[st.key] = p
        score = score + p
    end
    return score, kind, parts
end


-- a tier token -> the piece it gives this roller (from the BiS lists: each spec's tier piece
-- for that slot is listed there with its token). Role from the parse data decides first;
-- for hybrids the gear they wear decides between caster and physical.
local PHYS_KEYS = { ITEM_MOD_STRENGTH_SHORT = true, ITEM_MOD_AGILITY_SHORT = true, ITEM_MOD_ATTACK_POWER_SHORT = true }
local CAST_KEYS = { ITEM_MOD_INTELLECT_SHORT = true, ITEM_MOD_SPELL_POWER_SHORT = true,
                    ITEM_MOD_SPELL_HEALING_DONE_SHORT = true, ITEM_MOD_SPELL_DAMAGE_DONE_SHORT = true }

-- what kind of set a piece is from its stats: "tank", "heal", "caster" or "physical"
local function pieceKind(id)
    if ns.TIER_KIND and ns.TIER_KIND[id] then return ns.TIER_KIND[id] end
    local st = itemStats("item:" .. id)
    if not st then return nil end
    if st.ITEM_MOD_DEFENSE_SKILL_RATING_SHORT or st.ITEM_MOD_DODGE_RATING_SHORT or st.ITEM_MOD_PARRY_RATING_SHORT
       or st.ITEM_MOD_BLOCK_RATING_SHORT then return "tank" end
    if st.ITEM_MOD_SPELL_HEALING_DONE_SHORT then return "heal" end
    local phys = (st.ITEM_MOD_STRENGTH_SHORT or 0) + (st.ITEM_MOD_AGILITY_SHORT or 0) + (st.ITEM_MOD_ATTACK_POWER_SHORT or 0)
    local cast = (st.ITEM_MOD_INTELLECT_SHORT or 0) + (st.ITEM_MOD_SPELL_POWER_SHORT or 0) + (st.ITEM_MOD_SPELL_DAMAGE_DONE_SHORT or 0)
    if cast > phys then
        if (st.ITEM_MOD_SPIRIT_SHORT or 0) > 0 or (st.ITEM_MOD_MANA_REGENERATION_SHORT or 0) > 0 then
            if not st.ITEM_MOD_HIT_RATING_SHORT then return "heal" end
        end
        return "caster"
    end
    return "physical"
end
LCF.PieceKind = pieceKind
local KIND_TEXT = { tank = "tank", heal = "healer", caster = "caster", physical = "physical" }
local CASTER_DPS = { MAGE = true, WARLOCK = true, PRIEST = true }
local PHYS_DPS = { ROGUE = true, HUNTER = true, WARRIOR = true }

-- -> piece id, text ("Bear" / "tank set" ...), or nil, "loading"
function LCF:TierPieceFor(tokenID, class, name, equipped)
    if not class then return nil end
    local cands = ns.TIER_PIECES and ns.TIER_PIECES[tokenID] and ns.TIER_PIECES[tokenID][class]
    if not cands or #cands == 0 then return nil end
    if #cands == 1 then return cands[1], "tier" end
    local role = name and self:ParseRole(name)
    local want
    if role == "tank" then want = "tank"
    elseif role == "healer" then want = "heal"
    elseif CASTER_DPS[class] then want = "caster"
    elseif PHYS_DPS[class] then want = "physical"
    else                                   -- hybrid DPS: by the gear they wear
        local phys, cast = 0, 0
        for _, istr in ipairs(equipped or {}) do
            for k, v in pairs(itemStats(istr) or {}) do
                if PHYS_KEYS[k] then phys = phys + v end
                if CAST_KEYS[k] then cast = cast + v end
            end
        end
        want = (cast > phys) and "caster" or "physical"
    end
    local loading, fallback = false, nil
    for _, id in ipairs(cands) do
        local kind = pieceKind(id)
        if not kind then loading = true
        elseif kind == want then return id, KIND_TEXT[kind] .. " set"
        elseif not fallback and want ~= "tank" and kind ~= "tank" and kind ~= "heal" then fallback = id end
    end
    if loading then return nil, "loading" end
    if fallback then return fallback, KIND_TEXT[pieceKind(fallback)] .. " set" end
    return cands[1], "tier"
end


-- ---------------------------------------------- what players have got ---
-- Tick items a player got in their gear window (click them in the raid list). Awards made
-- with the addon are ticked by themselves. A tier piece also counts for its token.
local function gotKey(name) return name and LCF.ShortName(name):lower() end

function LCF:HasGot(name, itemID)
    local g = self.db.got[gotKey(name)]
    return g and itemID and g[itemID] ~= nil or false
end

function LCF:SetGot(name, ids, on, quiet)
    if not quiet and not self:CanEdit() then self:RefreshUI() return end
    local key = gotKey(name)
    if not key then return end
    self.db.got[key] = self.db.got[key] or {}
    for _, id in ipairs(ids) do
        if id then self.db.got[key][id] = on and time() or nil end
    end
    if not next(self.db.got[key]) then self.db.got[key] = nil end
    self:RefreshUI()
    if self.RefreshPlayer then self:RefreshPlayer() end
    if self.RefreshCouncil then self:RefreshCouncil() end
    if not quiet then self:QueueSync() end
end

-- the BiS spec shown for a player: the one you picked, else from their role (parse data)
function LCF:SpecsForClass(class)
    local out = {}
    for label, set in pairs(ns.BIS_SETS or {}) do
        if set.class == class then out[#out + 1] = label end
    end
    table.sort(out)
    return out
end

function LCF:PlayerSpec(name, class)
    local specs = self:SpecsForClass(class)
    if #specs == 0 then return nil end
    local saved = self.db.playerSpec[gotKey(name)]
    for _, l in ipairs(specs) do if l == saved then return l end end
    local role = self:ParseRole(name)
    for _, l in ipairs(specs) do
        if role == "tank" and isTankSpec(l) then return l end
        if role == "healer" and isHealSpec(l) then return l end
    end
    -- DPS: the spec where they've got the most items, else the first one
    local best, bestN = nil, -1
    for _, l in ipairs(specs) do
        if not isTankSpec(l) and not isHealSpec(l) then
            local n = 0
            for _, e in pairs(ns.BIS_SETS[l].slots) do
                if self:HasGot(name, e[1]) or (e[3] and self:HasGot(name, e[3])) then n = n + 1 end
            end
            if n > bestN then best, bestN = l, n end
        end
    end
    return best or specs[1]
end


-- Inspect a player and tick what they wear: items on any of their class's BiS lists, items
-- from the loot list, and tier pieces (with their token). Only adds ticks, never removes.
function LCF:InspectAndTick(name, unit)
    if not unit or not UnitExists(unit) then
        self:Print("Can't find " .. tostring(name) .. " - target them (or have them in your group) and press Inspect again.")
        return
    end
    if CanInspect and not CanInspect(unit) then
        self:Print("Can't inspect " .. tostring(name) .. " right now - get closer to them.")
        return
    end
    local req = { guid = UnitGUID(unit), name = name, unit = unit, time = time() }
    self.pendingInspect = req
    self:Print(("Inspecting %s (%s)..."):format(name, UnitName(unit) or unit))
    local ok = false
    if InspectUnit then ok = pcall(InspectUnit, unit) end
    if not ok and NotifyInspect then pcall(NotifyInspect, unit) end
    C_Timer.After(5, function()
        if self.pendingInspect == req then
            self.pendingInspect = nil
            self:Print(("No answer from the game when inspecting %s - try again a bit closer to them."):format(name))
        end
    end)
end

local pieceToken
local function tokenForPiece(id)
    if not pieceToken then
        pieceToken = {}
        for tok, byClass in pairs(ns.TIER_PIECES or {}) do
            for _, list in pairs(byClass) do
                for _, pid in ipairs(list) do pieceToken[pid] = tok end
            end
        end
        for _, set in pairs(ns.BIS_SETS or {}) do
            for _, e in pairs(set.slots) do
                if e[3] and e[3] ~= e[1] then pieceToken[e[1]] = e[3] end
            end
        end
    end
    return pieceToken[id]
end

function LCF:INSPECT_READY(guid)
    local p = self.pendingInspect
    if not p then return end
    if guid and p.guid and guid ~= p.guid and not (issecretvalue and (issecretvalue(guid) or issecretvalue(p.guid))) then
        return                                   -- an inspect of someone else (e.g. another addon)
    end
    self.pendingInspect = nil
    local unit = p.unit
    if not UnitExists(unit) then return end
    -- everything on the BiS lists of their class
    local _, class = UnitClass(unit)
    local onBis = {}
    for _, set in pairs(ns.BIS_SETS or {}) do
        if set.class == class then
            for _, e in pairs(set.slots) do onBis[e[1]] = true end
        end
    end
    local tick, found, items = {}, {}, {}
    for slot = 1, 18 do
        local link = GetInventoryItemLink(unit, slot)
        local id = link and self.ItemID and self.ItemID(link) or (link and tonumber(link:match("item:(%d+)")))
        if id then
            local tok = tokenForPiece(id)
            if onBis[id] or self.db.items[id] or tok then
                tick[#tick + 1] = id
                items[#items + 1] = id
                if tok then tick[#tick + 1] = tok end
                found[#found + 1] = link
            end
        end
    end
    local new = 0
    for _, id in ipairs(items) do if not self:HasGot(p.name, id) then new = new + 1 end end
    if #tick > 0 and self:CanEdit() then
        self:SetGot(p.name, tick, true)
        self:Print(("Inspected %s: wears %d BiS / raid items, %d newly ticked."):format(p.name, #found, new))
    elseif #tick == 0 then
        local any = false
        for slot = 1, 18 do if GetInventoryItemLink(unit, slot) then any = true break end end
        self:Print(any and ("Inspected %s: none of their BiS or raid items are equipped."):format(p.name)
            or ("Inspected %s, but the game sent no gear - try again in a moment."):format(p.name))
    end
end

function LCF.FormatStatDelta(d)
    local v = (math.abs(d - math.floor(d)) > 0.05) and ("%.1f"):format(math.abs(d)) or tostring(math.floor(math.abs(d) + 0.5))
    return (d > 0 and "|cff40ff40+" or "|cffff4040-") .. v
end

-- ------------------------------------------------------ Gargul rolls ---
-- When Gargul starts a roll, follow it: rollers, their roll, worn gear in that slot.

LCF.SLOTS = SLOTS

local function gargul()
    local GL = _G.Gargul
    if type(GL) == "table" and type(GL.RollOff) == "table" and type(GL.Events) == "table" then return GL end
end

local function gargulGear(GL, player, itemID)
    local ok, key = pcall(GL.RollOff.gearPlayerKey, GL.RollOff, player)
    local gear = ok and key and GL.RollOff.EquippedGearByPlayer and GL.RollOff.EquippedGearByPlayer[key]
    if type(gear) ~= "table" then return nil end
    local slots = LCF.SlotsFor(itemID)
    local out = {}
    for _, slot in ipairs(slots or {}) do
        local istr = gear[slot]
        if type(istr) == "string" then out[#out + 1] = istr:find("^item:") and istr or ("item:" .. istr) end
    end
    return out
end

function LCF:UpdateGargulSession()
    local GL = gargul()
    local s = self.gargulSession and self.sessions[self.gargulSession]
    if not GL or not s then return end
    local cur = GL.RollOff.CurrentRollOff or {}
    local responses = {}
    for _, roll in ipairs(cur.Rolls or {}) do
        local name = self.ShortName(roll.player)
        local prev = responses[name]
        local better = not prev
            or (roll.priority or 99) < (prev.prio or 99)
            or ((roll.priority or 99) == (prev.prio or 99) and (roll.amount or 0) > (prev.roll or 0))
        if better then
            local answer = (roll.min == 1 or roll.min == nil) and self.ROLL_RANGE_ANSWER[roll.max]
            responses[name] = { resp = answer or roll.classification or "Roll", roll = roll.amount, prio = roll.priority,
                                eq = gargulGear(GL, roll.player, s.itemID), class = roll.class }
        end
    end
    s.responses = responses
    if self.RefreshCouncil then self:RefreshCouncil() end
    self:RefreshUI()
end

function LCF:OnGargulStart()
    local GL = gargul()
    local cur = GL and GL.RollOff.CurrentRollOff
    local link = cur and cur.itemLink
    local itemID = cur and (cur.itemID or self.ItemID(link))
    if not itemID then return end
    local id = ("gargul-%d-%d"):format(time() % 100000, itemID)
    local s = { id = id, itemID = itemID, link = link, by = "Gargul", time = time(), responses = {}, gargul = true }
    self.sessions[id] = s
    table.insert(self.sessionOrder, 1, id)
    self.gargulSession = id
    local raid = self:CurrentRaid()
    self:AddItem(itemID, link, raid, nil)
    if raid then self:RecordDrop(itemID, link, raid, nil) end
    if (self:IsLC(itemID) or not self.db.gargulOnlyLC) and self.ShowCouncil then
        self:ShowCouncil(id)
    end
    self:UpdateGargulSession()
end

function LCF:OnGargulStop()
    local s = self.gargulSession and self.sessions[self.gargulSession]
    if s then s.closed = true end
    self:UpdateGargulSession()
end

function LCF:HookGargul()
    local GL = gargul()
    if not GL or self.gargulHooked then return end
    self.gargulHooked = true
    local function safe(fn)
        return function() local ok, err = pcall(fn, LCF) if not ok then LCF:Print("Gargul: " .. tostring(err)) end end
    end
    pcall(GL.Events.register, GL.Events, "LCF_RollStarted", "GL.ROLLOFF_STARTED", safe(LCF.OnGargulStart))
    pcall(GL.Events.register, GL.Events, "LCF_RollAccepted", "GL.ROLLOFF_ROLL_ACCEPTED", safe(LCF.UpdateGargulSession))
    pcall(GL.Events.register, GL.Events, "LCF_GearReceived", "GL.ROLLOFF_GEAR_RECEIVED", safe(LCF.UpdateGargulSession))
    pcall(GL.Events.register, GL.Events, "LCF_RollStopped", "GL.ROLLOFF_STOPPED", safe(LCF.OnGargulStop))
    pcall(GL.Events.register, GL.Events, "LCF_ItemAwarded", "GL.ITEM_AWARDED", function(...)
        local ok, err = pcall(LCF.OnGargulAward, ...)
        if not ok then LCF:Print("Gargul: " .. tostring(err)) end
    end)
    self:Print("Connected to Gargul - its rolls will open the Loot Council window.")
end


-- ------------------------------------------------------ officer votes ---
-- While a roll is open, officers vote by typing a player's name in officer chat,
-- e.g. "Vulkan", "vote vulkan", "+1 vulk". Each officer has one vote; a new
-- name replaces the old one. "unvote" takes it back. Long messages are ignored
-- so normal talk ("kaizen already has it, right?") isn't counted.
local VOTE_MAX_WORDS = 4
local VOTE_WINDOW = 20 * 60     -- votes count for 20 minutes after the roll started

local function words(msg)
    local out = {}
    for w in msg:gmatch("[^%s,%.!%?:;]+") do out[#out + 1] = w end
    return out
end

-- the roll the votes go to: the one shown in the roll window, else the newest one
function LCF:VoteSession()
    local shown = self.CouncilSessionID and self:CouncilSessionID()
    local s = shown and self.sessions[shown]
    if s and not s.awardedTo then return s end
    local id = self.sessionOrder[1]
    s = id and self.sessions[id]
    if not s then return nil, "no roll is open" end
    if s.awardedTo then return nil, "the last roll was already awarded" end
    if time() - (s.time or 0) > VOTE_WINDOW then return nil, "the last roll started over 20 minutes ago" end
    return s
end

local function voteDebug(text)
    if LCF.db and LCF.db.voteDebug then LCF:Print("|cff999999vote check:|r " .. text) end
end

-- names can carry colour codes, links or odd spaces (e.g. a no-break space between first
-- name and surname) - keep only the letters, lower case, words split by single spaces
local function cleanName(s)
    s = tostring(s or "")
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("|T.-|t", "")
    s = s:gsub("\194\160", " "):gsub("\226\128[\128-\143\168-\175]", " ")   -- no-break / zero-width spaces
    s = s:gsub("%-.*$", "")                                                     -- "-Realm"
    s = s:gsub("[%c%p]", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    return s:lower()
end
LCF.CleanName = cleanName

-- which candidate (a player in the roll) does this message name?
-- first name, surname, full name or the start of a name (3+ letters) all count
function LCF:VoteTarget(s, msg)
    local list = words(msg)
    if #list == 0 or #list > VOTE_MAX_WORDS then return nil end
    local found = {}
    for _, w in ipairs(list) do
        local lw = cleanName((w:gsub("^%+1", "")))
        if #lw >= 3 then
            for name in pairs(s.responses) do
                if not isSecret(name) then
                    local ln = cleanName(name)
                    local hit = ln == lw or ln:sub(1, #lw) == lw
                    if not hit then
                        for part in ln:gmatch("%S+") do
                            if part == lw or (#lw >= 3 and part:sub(1, #lw) == lw) then hit = true break end
                        end
                    end
                    if hit then found[name] = true end
                end
            end
        end
    end
    local hit, n = nil, 0
    for name in pairs(found) do hit, n = name, n + 1 end
    if n == 1 then return hit end
    return nil, n > 1
end


function LCF:CHAT_MSG_OFFICER(msg, sender)
    if type(msg) ~= "string" or isSecret(msg) or isSecret(sender) then
        voteDebug("WoW hid this message from addons (happens during boss fights) - vote again after the fight")
        return
    end
    if msg:find("|K", 1, true) then
        voteDebug("WoW scrambles officer chat for addons here - click the Votes number in the roll window to vote instead")
        return
    end
    if msg:find("^LC vote: ") then return end     -- our own vote button already counted this
    local s, why = self:VoteSession()
    if not s then voteDebug("ignored \"" .. msg .. "\": " .. (why or "no roll")) return end
    local voter = self.ShortName(sender)
    if not voter then return end
    s.votes = s.votes or {}
    local low = msg:lower():gsub("^%s+", ""):gsub("%s+$", "")
    if low == "unvote" or low == "novote" or low == "-vote" then
        if s.votes[voter] then
            s.votes[voter] = nil
            self:Print(("|cffffd100Vote|r: %s took back their vote"):format(voter))
            if self.RefreshCouncil then self:RefreshCouncil() end
        end
        return
    end
    local target, twoNames = self:VoteTarget(s, msg)
    if not target then
        local n = 0
        for _ in pairs(s.responses) do n = n + 1 end
        if #words(msg) > VOTE_MAX_WORDS then
            voteDebug(("ignored \"%s\": more than %d words (treated as normal talk)"):format(msg, VOTE_MAX_WORDS))
        elseif twoNames then
            voteDebug(("ignored \"%s\": names more than one player"):format(msg))
        elseif n == 0 then
            voteDebug(("ignored \"%s\": nobody has rolled on this item yet"):format(msg))
        else
            local names = {}
            for name in pairs(s.responses) do names[#names + 1] = name end
            table.sort(names)
            local hidden = 0
            for name in pairs(s.responses) do if isSecret(name) then hidden = hidden + 1 end end
            if hidden > 0 then
                voteDebug(("ignored \"%s\": WoW is hiding %d roller name(s) from addons right now (boss fight / instance lock)")
                    :format(msg, hidden))
            else
                local detail = {}
                for _, nm in ipairs(names) do detail[#detail + 1] = ("%s [%s]"):format(nm, cleanName(nm)) end
                voteDebug(("ignored \"%s\" [%s]: no player who rolled is named (rolled: %s)")
                    :format(msg, cleanName(msg), table.concat(detail, ", ")))
            end
        end
        return
    end
    if s.votes[voter] == target then return end
    s.votes[voter] = target
    local tally = self:VoteTally(s)
    local parts = {}
    for name, t in pairs(tally) do parts[#parts + 1] = { name, t[1] } end
    table.sort(parts, function(x, y) return x[2] > y[2] end)
    local summary = {}
    for _, p in ipairs(parts) do summary[#summary + 1] = p[1] .. " " .. p[2] end
    self:Print(("|cffffd100Vote|r: %s -> %s   (%s)"):format(voter, target, table.concat(summary, ", ")))
    if self.RefreshCouncil then self:RefreshCouncil() end
end

-- voting from the roll window (click a player's Votes number). Goes to everyone's addon
-- through addon messages, which WoW doesn't scramble like it can do with officer chat.
local function findVoteSession(itemID)
    local shown = LCF.CouncilSessionID and LCF:CouncilSessionID()
    local s = shown and LCF.sessions[shown]
    if s and s.itemID == itemID and not s.awardedTo then return s end
    for _, id in ipairs(LCF.sessionOrder) do
        local x = LCF.sessions[id]
        if x and x.itemID == itemID and not x.awardedTo and time() - (x.time or 0) <= VOTE_WINDOW then return x end
    end
end

local function printTally(s, line)
    local parts = {}
    for name, t in pairs(LCF:VoteTally(s)) do parts[#parts + 1] = { name, t[1] } end
    table.sort(parts, function(x, y) return x[2] > y[2] end)
    local summary = {}
    for _, p in ipairs(parts) do summary[#summary + 1] = p[1] .. " " .. p[2] end
    LCF:Print(line .. (#summary > 0 and ("   (" .. table.concat(summary, ", ") .. ")") or ""))
end

function LCF:ApplyVote(voter, itemID, target)
    local s = itemID and findVoteSession(itemID)
    if not s or not voter then return end
    if IsInGroup() and not self:IsCouncil(voter) then
        voteDebug(voter .. " voted but isn't raid leader / assistant - not counted")
        return
    end
    s.votes = s.votes or {}
    if target == "-" then
        if s.votes[voter] then
            s.votes[voter] = nil
            printTally(s, ("|cffffd100Vote|r: %s took back their vote"):format(voter))
        end
    else
        local want = cleanName(target)
        local hit
        for name in pairs(s.responses) do
            if not isSecret(name) and cleanName(name) == want then hit = name end
        end
        if not hit or s.votes[voter] == hit then return end
        s.votes[voter] = hit
        printTally(s, ("|cffffd100Vote|r: %s -> %s"):format(voter, hit))
    end
    if self.RefreshCouncil then self:RefreshCouncil() end
end

function LCF:CastVote(sessionID, target)
    local s = self.sessions[sessionID]
    if not s or s.awardedTo then return end
    local me = self.ShortName(UnitName("player"))
    local mine = s.votes and s.votes[me]
    local undo = mine and cleanName(mine) == cleanName(target)
    self:Send(("VOTE^%d^%s"):format(s.itemID, undo and "-" or cleanName(target)))
    if not undo and IsInGuild and IsInGuild() then
        local short = (target or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        pcall(SendChatMessage, "LC vote: " .. short, "OFFICER")
    end
end

-- votes per candidate: { [name] = { count, { voters } } }
function LCF:VoteTally(s)
    local out = {}
    for voter, target in pairs(s and s.votes or {}) do
        local t = out[target] or { 0, {} }
        t[1] = t[1] + 1
        t[2][#t[2] + 1] = voter
        out[target] = t
    end
    for _, t in pairs(out) do table.sort(t[2]) end
    return out
end

function LCF:PARTY_LOOT_METHOD_CHANGED()
    self.lastML = nil
    self:GROUP_ROSTER_UPDATE()
end

function LCF:PLAYER_LOGIN()
    self:HookGargul()
    C_Timer.After(8, function() if IsInGroup() then LCF.lastML = nil; LCF:GROUP_ROSTER_UPDATE() end end)
    pcall(self.RememberGroup, self)
end

-- remember everyone you raid with (name, realm, class) so the Discord bot can look up
-- their Warcraft Logs parses too - also players who aren't in your guild or its logs
local SEEN_DAYS = 30
function LCF:RememberGroup()
    if not self.db or not IsInGroup() then return end
    -- never remember battleground / arena groups, only your own raid or party
    local _, instanceType = GetInstanceInfo()
    if instanceType == "pvp" or instanceType == "arena" then return end
    if LE_PARTY_CATEGORY_HOME and not IsInGroup(LE_PARTY_CATEGORY_HOME) then return end
    self.db.seen = self.db.seen or {}
    local myRealm = (GetRealmName and GetRealmName()) or ""
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    local unit = IsInRaid() and "raid" or "party"
    local now = time()
    for i = 1, n do
        local u = unit .. i
        if unit == "party" and i == n then u = "player" end
        local name, realm = UnitName(u)
        if name and not isSecret(name) and name ~= UNKNOWNOBJECT and name ~= "Unknown" and not self:IsHidden(name) then
            local _, class = UnitClass(u)
            if realm and isSecret(realm) then realm = nil end
            self.db.seen[name] = { realm = (realm and realm ~= "") and realm or myRealm, class = class, last = now }
        end
    end
    for name, s in pairs(self.db.seen) do
        if type(s) ~= "table" or now - (s.last or 0) > SEEN_DAYS * 86400 then self.db.seen[name] = nil end
    end
end

-- players you removed from the list (right-click in the list; /lc restore brings them back)
function LCF:IsHidden(name)
    local h = self.db and self.db.hidden
    if not h or not name then return false end
    if h[name] then return true end
    local low = name:lower()
    for n in pairs(h) do
        if n:lower() == low then return true end
    end
    return false
end

function LCF:HidePlayer(name)
    self.db.hidden = self.db.hidden or {}
    self.db.hidden[name] = true
    if self.db.seen then
        for n in pairs(self.db.seen) do
            if n:lower() == name:lower() or name:lower():find("^" .. n:lower():gsub("%p", "%%%0") .. " ") then
                self.db.seen[n] = nil
            end
        end
    end
    self:Print(("Removed %s from the player list. The bot stops looking them up after your next /reload. /lc restore brings them back."):format(name))
    self:RefreshUI()
end

function LCF:GROUP_ROSTER_UPDATE()
    pcall(self.RememberGroup, self)
    local ml = self:MasterLooter()
    if ml ~= self.lastML then
        self.lastML = ml
        if self:CanEdit(true) then self:QueueSync(3) else C_Timer.After(4, function() self:RequestSync() end) end
    end
    self:RefreshUI()
end

-- --------------------------------------------------------------- events ---

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON then return end
        LCF:InitDB()
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        for _, e in ipairs({ "LOOT_READY", "CHAT_MSG_LOOT", "CHAT_MSG_ADDON", "CHAT_MSG_SYSTEM", "CHAT_MSG_OFFICER",
                             "GET_ITEM_INFO_RECEIVED", "PLAYER_REGEN_ENABLED", "PLAYER_LOGIN", "GROUP_ROSTER_UPDATE", "PARTY_LOOT_METHOD_CHANGED", "INSPECT_READY" }) do
            frame:RegisterEvent(e)
        end
        LCF:HookTooltips()
        LCF:ImportAtlas(true)
        LCF:ApplyBisEdits()
        frame:UnregisterEvent("ADDON_LOADED")
        return
    end
    local handler = LCF[event]
    if handler then
        local ok, err = pcall(handler, LCF, ...)
        if not ok then LCF:Print("error in " .. event .. ": " .. tostring(err)) end
    end
end)

function LCF:RefreshUI() end   -- replaced in UI.lua

-- -------------------------------------------------------------- slash ---

SLASH_LOOTCOUNCILFOREVER1 = "/lc"
SLASH_LOOTCOUNCILFOREVER2 = "/lootcouncil"
SlashCmdList.LOOTCOUNCILFOREVER = function(input)
    input = input or ""
    local cmd, rest = input:match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()
    if cmd == "add" or cmd == "remove" or cmd == "mark" or cmd == "unmark" then
        local id = LCF.ItemID(rest) or tonumber(rest)
        if not id then LCF:Print("Shift-click an item into the chat after /lc " .. cmd) return end
        if cmd == "remove" then
            LCF:RemoveItem(id)
        else
            local it = LCF:AddItem(id, rest, LCF:CurrentRaid(), nil)
            if cmd == "mark" then LCF:SetLC(id, true) end
            if cmd == "unmark" then LCF:SetLC(id, false) end
            local label = (cmd == "mark" and "Marked as Loot Council: ")
                       or (cmd == "unmark" and "Unmarked: ") or "Added: "
            LCF:Print(label .. (it.link or it.name or id))
        end
        LCF:RefreshUI()
    elseif cmd == "scan" then
        LCF:ImportAtlas(false)
    elseif cmd == "test" then
        for id, it in pairs(LCF.db.items) do
            if it.lc then
                LCF.recentDrop[id] = nil
                LCF:RecordDrop(id, it.link, it.raid, "Test")
                LCF:StartRoll(id, it.link)
                return
            end
        end
        LCF:Print("Mark at least one item as Loot Council first.")
    elseif cmd == "restore" then
        local n = 0
        for _ in pairs(LCF.db.hidden or {}) do n = n + 1 end
        LCF.db.hidden = {}
        LCF:Print(("Brought back %d removed player(s)."):format(n))
        LCF:RefreshUI()
    elseif cmd == "votes" then
        LCF.db.voteDebug = not LCF.db.voteDebug
        LCF:Print("Vote check messages " .. (LCF.db.voteDebug and "ON - you'll see why an officer chat message wasn't counted."
            or "OFF."))
    elseif cmd == "rolls" then
        LCF:ShowCouncil()
    elseif cmd == "parses" then
        if not LCF:HasParses() then LCF:Print("No Warcraft Logs data. Run /lc_sync in Discord, then /reload.") return end
        local label = LCF:ParseInfo()
        LCF:Print("Latest log: " .. (label or "?"))
        local units = {}
        if IsInRaid() then for i = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. i end
        else units[1] = "player"; for i = 1, GetNumSubgroupMembers() do units[#units + 1] = "party" .. i end end
        for _, u in ipairs(units) do
            local n = UnitName(u)
            if n then
                local p = LCF:ParseRecord(n)
                LCF:Print(("%s -> %s"):format(n, p and ("%s  today %s  hist %s"):format(p.name,
                    LCF.FormatParse(p.today), LCF.FormatParse(p.hist)) or "|cff999999not in the latest log|r"))
            end
        end
    elseif cmd == "help" then
        LCF:Print("/lc - open the window | /lc mark [item] | /lc unmark [item] | /lc add [item] | /lc remove [item] | /lc scan (reload the AtlasLoot list) | /lc rolls (open the roll window) | /lc parses (check Warcraft Logs names) | /lc restore (bring back removed players) | /lc votes (show why an officer chat vote was not counted) | /lc test")
    else
        LCF:ShowMain()
    end
end
