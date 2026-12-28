-- Loot Council Forever - windows
local ADDON, ns = ...
local LCF = ns.LCF

local ROW_H = 24
local RAID_ORDER = { ["Barrow Deeps"] = 1, ["Hyjal Summit"] = 2, ["Onyxia's Lair"] = 3 }

-- --------------------------------------------------------------- helpers ---

local function itemIcon(id)
    local icon = id and select(5, LCF.GetItemInfoInstant(id))
    return icon or 134400 -- question mark
end

-- item tooltips from the main window open beside the window, so they never
-- cover the boss panel / BiS list; elsewhere they open to the right as usual
local function placeTip(owner)
    local main = _G.LootCouncilForeverMain
    local inMain, p = false, owner
    while p do
        if p == main then inMain = true break end
        p = p.GetParent and p:GetParent() or nil
    end
    if not (inMain and main:IsShown()) then
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
        return
    end
    GameTooltip:SetOwner(owner, "ANCHOR_NONE")
    GameTooltip:ClearAllPoints()
    local scale = main:GetEffectiveScale() or 1
    local right = (main:GetRight() or 0) * scale
    local screenW = (UIParent:GetWidth() or 0) * (UIParent:GetEffectiveScale() or 1)
    if type(right) == "number" and type(screenW) == "number" and screenW - right > 340 * scale then
        GameTooltip:SetPoint("TOPLEFT", main, "TOPRIGHT", 4, -24)
    else
        GameTooltip:SetPoint("TOPRIGHT", main, "TOPLEFT", -4, -24)
    end
end
LCF.PlaceTip = placeTip

local function showItemTip(owner, linkOrID)
    if not linkOrID then return end
    placeTip(owner)
    if type(linkOrID) == "number" then
        GameTooltip:SetHyperlink("item:" .. linkOrID)
    else
        GameTooltip:SetHyperlink(linkOrID)
    end
    GameTooltip:Show()
end

local function hideTip() GameTooltip:Hide() end

-- shift-click: link in chat; ctrl-click: try it on in the Dressing Room (like in WoW)
local function linkToChat(link, itemID)
    link = link or (itemID and ("item:" .. itemID))
    if not link then return end
    if IsModifiedClick and IsModifiedClick("DRESSUP") then
        local ok
        if DressUpItemLink then ok = pcall(DressUpItemLink, link)
        elseif DressUpLink then ok = pcall(DressUpLink, link) end
        if ok then return true end
    end
    if IsModifiedClick and IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
        return true
    end
end

local function makeButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w or 90, h or 22)
    b:SetText(text)
    return b
end

local function makeWindow(name, title, w, h)
    local f = CreateFrame("Frame", name, UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(w, h)
    f:SetPoint("CENTER")
    f:SetFrameStrata("HIGH")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.title:SetPoint("TOP", 0, -5)
    f.title:SetText(title)
    tinsert(UISpecialFrames, name)
    f:Hide()
    return f
end


-- ---- scaling: drag a window's bottom-right corner and everything in it grows or shrinks
-- together (same layout). Each window remembers its size; right-click the corner to reset.
local SCALE_MIN, SCALE_MAX = 0.6, 1.6
local scalables = {}   -- key -> { frames }

local function savedScale(key)
    local s = LCF.db and LCF.db.scale and LCF.db.scale[key]
    return type(s) == "number" and s or 1
end

-- change the scale but keep the window's top-left corner where it is on screen
local function setScaleKeepCorner(f, scale)
    local old = f:GetScale() or 1
    local l, t = f:GetLeft(), f:GetTop()
    f:SetScale(scale)
    if l and t then
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l * old / scale, t * old / scale)
    end
end

local function applyScale(key)
    for _, f in ipairs(scalables[key] or {}) do
        local s = savedScale(key)
        if math.abs((f:GetScale() or 1) - s) > 0.001 then
            if f:IsShown() and not f.lcfNoKeepCorner then setScaleKeepCorner(f, s) else f:SetScale(s) end
        end
    end
end
LCF.ApplyScale = function(_, key) applyScale(key) end

local function makeScalable(f, key)
    scalables[key] = scalables[key] or {}
    table.insert(scalables[key], f)
    local g = CreateFrame("Button", nil, f)
    g:SetSize(16, 16)
    g:SetPoint("BOTTOMRIGHT", -2, 2)
    g:SetFrameLevel((f:GetFrameLevel() or 1) + 20)
    g:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    g:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    g:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    g:RegisterForClicks("RightButtonUp")
    g:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        local ui = UIParent:GetEffectiveScale()
        local cx = GetCursorPosition() / ui
        local scale = f:GetScale() or 1
        self.start = { x = cx, scale = scale, width = f:GetWidth() * scale,
                       left = (f:GetLeft() or 0) * scale, top = (f:GetTop() or 0) * scale }
        self:SetScript("OnUpdate", function(me)
            local st = me.start
            if not st then return end
            local x = GetCursorPosition() / UIParent:GetEffectiveScale()
            local w = math.max(50, st.width + (x - st.x))
            local s = math.max(SCALE_MIN, math.min(SCALE_MAX, st.scale * w / st.width))
            f:SetScale(s)
            f:ClearAllPoints()
            f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", st.left / s, st.top / s)
        end)
    end)
    g:SetScript("OnMouseUp", function(self, button)
        if button ~= "LeftButton" then return end
        self:SetScript("OnUpdate", nil)
        self.start = nil
        LCF.db.scale = LCF.db.scale or {}
        local s = f:GetScale() or 1
        LCF.db.scale[key] = (math.abs(s - 1) < 0.01) and nil or math.floor(s * 100 + 0.5) / 100
        applyScale(key)          -- the other windows of the same kind (roll popups) follow
    end)
    g:SetScript("OnClick", function()
        if LCF.db.scale then LCF.db.scale[key] = nil end
        setScaleKeepCorner(f, 1)
        applyScale(key)
    end)
    g:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
        GameTooltip:SetText("Drag to make the window bigger or smaller")
        GameTooltip:AddLine("Right-click: normal size", 1, 1, 1)
        GameTooltip:Show()
    end)
    g:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f:HookScript("OnShow", function() applyScale(key) end)
    return g
end


-- ---- edge resizing: drag the right edge (width) or the bottom edge (height). Contents keep
-- their size; each window remembers its size. The corner grip still scales everything.
local function savedSize(key)
    local s = LCF.db and LCF.db.size and LCF.db.size[key]
    return type(s) == "table" and s or nil
end

local function makeEdgeResizable(f, key, minW, minH, onDrag)
    f:SetResizable(true)
    f.lcfMinW, f.lcfMinH = minW, minH
    local function bounds()
        if f.SetResizeBounds then f:SetResizeBounds(f.lcfMinW, f.lcfMinH, 2400, 1400)
        elseif f.SetMinResize then f:SetMinResize(f.lcfMinW, f.lcfMinH) end
    end
    bounds()
    f.lcfBounds = bounds
    local function edge(point, w, h, anchor1, x1, y1, anchor2, x2, y2, cursorTip)
        local e = CreateFrame("Frame", nil, f)
        e:SetFrameLevel((f:GetFrameLevel() or 1) + 15)
        if w then e:SetWidth(w) else e:SetHeight(h) end
        e:SetPoint(anchor1, f, anchor1, x1, y1)
        e:SetPoint(anchor2, f, anchor2, x2, y2)
        e:EnableMouse(true)
        e.hl = e:CreateTexture(nil, "OVERLAY")
        e.hl:SetAllPoints()
        e.hl:SetColorTexture(1, 0.82, 0, 0.35)
        e.hl:Hide()
        e:SetScript("OnEnter", function(self)
            self.hl:Show()
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:SetText(cursorTip)
            GameTooltip:AddLine("Right-click: back to the normal size", 1, 1, 1)
            GameTooltip:Show()
        end)
        e:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
        e:SetScript("OnMouseDown", function(self, button)
            if button ~= "LeftButton" then return end
            local l, t = f:GetLeft(), f:GetTop()
            if l and t then
                f:ClearAllPoints()
                f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
            end
            bounds()
            f:StartSizing(point, true)
            if onDrag then self:SetScript("OnUpdate", function() onDrag(f) end) end
        end)
        e:SetScript("OnMouseUp", function(self, button)
            if button == "RightButton" then
                if LCF.db.size then LCF.db.size[key] = nil end
                f.lcfReset = true
                if onDrag then onDrag(f, true) end
                return
            end
            self:SetScript("OnUpdate", nil)
            f:StopMovingOrSizing()
            LCF.db.size = LCF.db.size or {}
            local w, h = f:GetSize()
            LCF.db.size[key] = { math.floor(w + 0.5), math.floor(h + 0.5) }
            if onDrag then onDrag(f, true) end
        end)
        return e
    end
    edge("RIGHT", 8, nil, "TOPRIGHT", 2, -26, "BOTTOMRIGHT", 2, 22, "Drag to make it narrower / wider")
    edge("BOTTOM", nil, 8, "BOTTOMLEFT", 22, -2, "BOTTOMRIGHT", -22, -2, "Drag to make it shorter / taller")
end

local function makeScroll(parent, left, top, width, height)
    local sf = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", left, top)
    sf:SetSize(width, height)
    local content = CreateFrame("Frame", nil, sf)
    content:SetSize(width, 1)
    sf:SetScrollChild(content)
    return sf, content
end

-- An item cell: icon + name, tooltip on hover, shift-click to link, ctrl-click to try on
local function makeItemCell(parent, width)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, ROW_H - 2)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetSize(ROW_H - 4, ROW_H - 4)
    b.icon:SetPoint("LEFT")
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("LEFT", b.icon, "RIGHT", 4, 0)
    b.text:SetPoint("RIGHT")
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false)
    b:SetScript("OnEnter", function(self) showItemTip(self, self.link or self.itemID) end)
    b:SetScript("OnLeave", hideTip)
    b:SetScript("OnClick", function(self) linkToChat(self.link, self.itemID) end)
    function b:SetItem(itemID, link, name)
        self.itemID, self.link = itemID, link
        self.icon:SetTexture(itemIcon(itemID or link))
        self.text:SetText(link or name or (itemID and ("item " .. itemID)) or "")
    end
    return b
end

-- ============================================================ main window ===

local W, H = 1110, 600
local LIST_W = 540
local ROSTER_W = 220

-- Blizzard's standard window (like the Dungeon Journal), with a plain fallback
local main
do
    local ok, f = pcall(CreateFrame, "Frame", "LootCouncilForeverMain", UIParent, "PortraitFrameTemplate")
    if not ok or not f then
        f = CreateFrame("Frame", "LootCouncilForeverMain", UIParent, "BasicFrameTemplateWithInset")
    end
    main = f
end
main:SetSize(W, H)
main:SetPoint("CENTER")
main:SetFrameStrata("HIGH")
main:SetMovable(true)
main:EnableMouse(true)
main:RegisterForDrag("LeftButton")
main:SetScript("OnDragStart", main.StartMoving)
main:SetScript("OnDragStop", main.StopMovingOrSizing)
main:SetClampedToScreen(true)
tinsert(UISpecialFrames, "LootCouncilForeverMain")
main:Hide()
makeScalable(main, "main")
makeEdgeResizable(main, "main", 1000, H, function(f, done)
    if done and f.lcfReset then f.lcfReset = nil; f:SetSize(W, H) end
end)
main:HookScript("OnShow", function(self)
    local s = savedSize("main")
    if s then self:SetSize(math.max(1000, s[1]), math.max(H, s[2])) end
end)
if main.SetTitle then
    main:SetTitle("Loot Council Forever")
else
    main.title = main:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    main.title:SetPoint("TOP", 0, -5)
    main.title:SetText("Loot Council Forever")
end
if main.SetPortraitToAsset then
    pcall(main.SetPortraitToAsset, main, "Interface\\Icons\\INV_Misc_Head_Dragon_01")
end
local hasPortrait = main.SetPortraitToAsset ~= nil


main.filter, main.lcOnly, main.search, main.view = "All", false, "", "items"

-- dark background behind everything
main.bgArt = main:CreateTexture(nil, "BACKGROUND", nil, -7)
main.bgArt:SetPoint("TOPLEFT", 4, -24)
main.bgArt:SetPoint("BOTTOMRIGHT", -4, 4)
main.bgArt:SetColorTexture(0.05, 0.04, 0.035, 0.96)

-- view tabs
main.itemsTab = makeButton(main, "Loot list", 110, 24)
main.itemsTab:SetPoint("TOPLEFT", hasPortrait and 64 or 12, -30)
main.dropsTab = makeButton(main, "Drops & Rolls", 130, 24)
main.dropsTab:SetPoint("LEFT", main.itemsTab, "RIGHT", 6, 0)
main.bisTab = makeButton(main, "BiS by spec", 120, 24)
main.bisTab:SetPoint("LEFT", main.dropsTab, "RIGHT", 6, 0)

main.mlText = main:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
main.mlText:SetPoint("LEFT", main.bisTab, "RIGHT", 12, 0)
function LCF:RefreshMasterText()
    if not IsInGroup() then
        main.mlText:SetText("Solo: you can edit your own lists")
        return
    end
    local ml, real = self:MasterLooter()
    if self:CanEdit(true) then
        main.mlText:SetText(("|cff40ff40You are the %s|r - your changes go to everyone"):format(real and "master looter" or "raid leader (no master looter set)"))
    else
        main.mlText:SetText(("|cffaaaaaaView only - %s (%s) controls the lists|r"):format(ml or "?", real and "master looter" or "raid leader"))
    end
end

-- reopen the roll window any time, and the Gargul setting
main.rollsBtn = makeButton(main, "Roll window", 110, 24)
main.rollsBtn:SetPoint("TOPRIGHT", -14, -30)
main.rollsBtn:SetScript("OnClick", function() LCF:ShowCouncil() end)
main.onlyLC = CreateFrame("CheckButton", nil, main, "UICheckButtonTemplate")
main.onlyLC:SetPoint("RIGHT", main.rollsBtn, "LEFT", -250, 0)
main.onlyLC.label = main.onlyLC:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
main.onlyLC.label:SetPoint("LEFT", main.onlyLC, "RIGHT", 2, 0)
main.onlyLC.label:SetText("Gargul: open roll window only for LC items")
main.onlyLC:SetScript("OnShow", function(self) self:SetChecked(LCF.db and LCF.db.gargulOnlyLC) end)
main.onlyLC:SetScript("OnClick", function(self) LCF.db.gargulOnlyLC = self:GetChecked() and true or nil end)


-- ---- raid roster with Warcraft Logs parses (left side)
local roster = CreateFrame("Frame", nil, main)
roster:SetPoint("TOPLEFT", 10, -64)
roster:SetPoint("BOTTOMLEFT", 10, 14)
roster:SetWidth(ROSTER_W)
roster.bg = roster:CreateTexture(nil, "BACKGROUND")
roster.bg:SetAllPoints()
roster.bg:SetColorTexture(0, 0, 0, 0.35)
roster.title = roster:CreateFontString(nil, "OVERLAY", "GameFontNormal")
roster.title:SetPoint("TOPLEFT", 8, -8)
roster.title:SetText("Hyjal Summit - Avg parse")
roster.info = roster:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
roster.info:SetPoint("TOPLEFT", roster.title, "BOTTOMLEFT", 0, -3)
roster.info:SetPoint("RIGHT", -8, 0)
roster.info:SetJustifyH("LEFT")
roster.head = roster:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
roster.head:SetPoint("TOPLEFT", 8, -40)
roster.head:SetText("Player")
local rScroll, rContent = makeScroll(roster, 4, -56, ROSTER_W - 30, H - 64 - 14 - 64)
rScroll:SetPoint("BOTTOMLEFT", 4, 8)
local RROW_W = ROSTER_W - 32
local R_TODAY_X, R_HIST_X, R_COL_W = RROW_W - 84, RROW_W - 42, 40
roster.headT = roster:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
roster.headT:SetPoint("BOTTOMLEFT", rScroll, "TOPLEFT", R_TODAY_X, 2)
roster.headT:SetWidth(R_COL_W)
roster.headT:SetJustifyH("CENTER")
roster.headT:SetText("Today")
roster.headH = roster:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
roster.headH:SetPoint("BOTTOMLEFT", rScroll, "TOPLEFT", R_HIST_X, 2)
roster.headH:SetWidth(R_COL_W)
roster.headH:SetJustifyH("CENTER")
roster.headH:SetText("Hist")
local rRows = {}
local RROW_H = 18

local function getRosterRow(i)
    local r = rRows[i]
    if r then return r end
    r = CreateFrame("Frame", nil, rContent)
    r:SetSize(RROW_W, RROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * RROW_H)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 4, 0)
    r.name:SetWidth(R_TODAY_X - 8)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.today = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.today:SetPoint("LEFT", r, "LEFT", R_TODAY_X, 0)
    r.today:SetWidth(R_COL_W)
    r.today:SetJustifyH("CENTER")
    r.hist = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.hist:SetPoint("LEFT", r, "LEFT", R_HIST_X, 0)
    r.hist:SetWidth(R_COL_W)
    r.hist:SetJustifyH("CENTER")
    -- right-click a player: remove them from the list (e.g. people from a battleground)
    r:EnableMouse(true)
    r:SetScript("OnMouseUp", function(self, button)
        if not self.player then return end
        if button == "RightButton" then LCF:HidePlayer(self.player)
        elseif button == "LeftButton" then LCF:ShowPlayer(self.player, self.class) end
    end)
    r:SetScript("OnEnter", function(self)
        if not self.player then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(self.player)
        GameTooltip:AddLine("Click: their BiS gear - tick what they got", 1, 1, 1)
        GameTooltip:AddLine("Right-click: remove from this list", 1, 1, 1)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", hideTip)
    rRows[i] = r
    return r
end

local function groupMembers()
    local out = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local name, _, _, _, _, class = GetRaidRosterInfo(i)
            if name then out[#out + 1] = { name = LCF.ShortName(name), class = class } end
        end
    else
        out[1] = { name = UnitName("player"), class = select(2, UnitClass("player")) }
        if IsInGroup() then
            for i = 1, GetNumSubgroupMembers() do
                local unit = "party" .. i
                local n = UnitName(unit)
                if n then out[#out + 1] = { name = n, class = select(2, UnitClass(unit)) } end
            end
        end
    end
    return out
end

local function refreshRoster()
    local raid = LCF:CurrentRaid()
    local label, updated = LCF:ParseInfo()
    if not LCF:HasParses() then
        roster.info:SetText("No log data yet. Set up Warcraft Logs in the bot, then /reload.")
    else
        local mins = updated and math.floor((time() - updated) / 60) or 0
        roster.info:SetText(("Latest log: %s  (synced %s)"):format(label or "?",
            mins < 60 and (mins .. " min ago") or (math.floor(mins / 60) .. " h ago")))
    end
    local inGroup = IsInGroup()
    local ranked, missing = {}, {}
    if inGroup then
        for _, m in ipairs(groupMembers()) do
            if LCF:IsHidden(m.name) then
                -- removed by you
            else
            local p = LCF:ParseRecord(m.name)
            if p then
                m.wcl, m.today, m.hist = p.name, LCF:ParseFor(m.name, raid)
                ranked[#ranked + 1] = m
            else
                missing[#missing + 1] = m
            end
            end
        end
    else
        for _, m in ipairs(LCF:ParsePlayerList()) do
            if not LCF:IsHidden(m.name) then
                m.wcl, m.today, m.hist = m.name, LCF:ParseFor(m.name, raid)
                ranked[#ranked + 1] = m
            end
        end
    end
    table.sort(ranked, function(a, b)
        if (a.today or -1) ~= (b.today or -1) then return (a.today or -1) > (b.today or -1) end
        if (a.hist or -1) ~= (b.hist or -1) then return (a.hist or -1) > (b.hist or -1) end
        return a.name < b.name
    end)
    table.sort(missing, function(a, b) return a.name < b.name end)

    local n = 0
    local function row(text, today, hist, player, class)
        n = n + 1
        local r = getRosterRow(n)
        r.player, r.class = player, class
        r.name:SetText(text)
        r.today:SetText(today or "")
        r.hist:SetText(hist or "")
        r:Show()
    end
    -- DPS first, then tanks and healers in their own sections (their parses aren't DPS parses)
    local groups = { dps = {}, tank = {}, healer = {} }
    for _, m in ipairs(ranked) do
        local role = LCF:ParseRole(m.name)
        table.insert(groups[(role == "tank" or role == "healer") and role or "dps"], m)
    end
    local function showGroup(list)
        for _, m in ipairs(list) do
            local class = m.class and m.class:upper():gsub("%s+", "")
            local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
            local label = m.wcl or m.name
            row(LCF:RoleIcon(m.name) .. (c and c.colorStr and ("|c%s%s|r"):format(c.colorStr, label) or label),
                LCF.FormatParse(m.today), LCF.FormatParse(m.hist), m.wcl or m.name, class)
        end
    end
    showGroup(groups.dps)
    if #groups.tank > 0 then
        row("|cffffd100Tanks|r")
        showGroup(groups.tank)
    end
    if #groups.healer > 0 then
        row("|cff40ff40Healers|r |cff888888(healing parses)|r")
        showGroup(groups.healer)
    end
    if #missing > 0 then
        row("|cff888888Not in the latest log:|r")
        for _, m in ipairs(missing) do
            row("|cff777777" .. m.name .. "|r", nil, nil, m.name, m.class and m.class:upper():gsub("%s+", ""))
        end
    end
    local hiddenN = 0
    for _ in pairs(LCF.db.hidden or {}) do hiddenN = hiddenN + 1 end
    if hiddenN > 0 then row(("|cff666666%d removed - type /lc restore to bring them back|r"):format(hiddenN)) end
    for i = n + 1, #rRows do rRows[i]:Hide() end
    local list = { n = n }
    rContent:SetHeight(math.max(1, n * RROW_H))
    roster.title:SetText(inGroup and ("Group: %d in the log, %d not"):format(#ranked, #missing)
        or ("Latest log (%d) - Avg parse"):format(#ranked))
end

-- ---- items view
local itemsView = CreateFrame("Frame", nil, main)
itemsView:SetPoint("TOPLEFT", ROSTER_W + 12, -60)
itemsView:SetPoint("BOTTOMRIGHT")

local filterButtons = {}
local prev
for _, raid in ipairs({ "All", "Barrow Deeps", "Hyjal Summit", "Onyxia's Lair" }) do
    local b = makeButton(itemsView, raid, raid == "All" and 56 or 120, 24)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 14, -4) end
    b:SetScript("OnClick", function() main.filter = raid; LCF:RefreshUI() end)
    filterButtons[raid] = b
    prev = b
end

local lcOnly = CreateFrame("CheckButton", nil, itemsView, "UICheckButtonTemplate")
lcOnly:SetPoint("TOPLEFT", 12, -32)
lcOnly.label = lcOnly:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
lcOnly.label:SetPoint("LEFT", lcOnly, "RIGHT", 2, 0)
lcOnly.label:SetText("Loot Council only")
lcOnly:SetScript("OnClick", function(self) main.lcOnly = self:GetChecked(); LCF:RefreshUI() end)

local search = CreateFrame("EditBox", nil, itemsView, "SearchBoxTemplate")
search:SetSize(160, 20)
search:SetPoint("LEFT", lcOnly.label, "RIGHT", 16, 0)
search:SetScript("OnTextChanged", function(self)
    if SearchBoxTemplate_OnTextChanged then SearchBoxTemplate_OnTextChanged(self) end
    main.search = (self:GetText() or ""):lower()
    LCF:RefreshUI()
end)

local closeAll = makeButton(itemsView, "Close all", 76)
closeAll:SetPoint("TOPLEFT", LIST_W + 10 - 76, -34)
local openAll = makeButton(itemsView, "Open all", 76)
openAll:SetPoint("RIGHT", closeAll, "LEFT", -4, 0)

-- list background
local listBg = itemsView:CreateTexture(nil, "BACKGROUND")
listBg:SetPoint("TOPLEFT", 10, -60)
listBg:SetWidth(LIST_W + 4)
listBg:SetPoint("BOTTOMLEFT", 10, 36)
listBg:SetColorTexture(0, 0, 0, 0.35)

local itemsScroll, itemsContent = makeScroll(itemsView, 12, -62, LIST_W - 24, H - 60 - 64 - 36)
itemsScroll:SetPoint("BOTTOMLEFT", 12, 38)
local itemRows, headRows = {}, {}
local ROW_W = LIST_W - 26

local function getItemRow(i)
    local r = itemRows[i]
    if r then return r end
    r = CreateFrame("Frame", nil, itemsContent)
    r:SetSize(ROW_W, ROW_H)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.check = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
    r.check:SetSize(22, 22)
    r.check:SetPoint("LEFT", 2, 0)
    r.check:SetScript("OnClick", function(self) LCF:SetLC(r.itemID, self:GetChecked()) end)
    r.check:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Mark as Loot Council")
        GameTooltip:Show()
    end)
    r.check:SetScript("OnLeave", hideTip)
    r.item = makeItemCell(r, 250)
    r.item:SetPoint("LEFT", r.check, "RIGHT", 6, 0)
    r.item:HookScript("OnEnter", function() if LCF.ShowBisPanel then LCF:ShowBisPanel(r.itemID) end end)
    r.item:HookScript("OnLeave", function() if LCF.ShowBisPanel then LCF:ShowBisPanel(nil) end end)
    -- remove button for items you added yourself (not from the AtlasLoot raid lists)
    r.remove = CreateFrame("Button", nil, r, "UIPanelCloseButton")
    r.remove:SetSize(20, 20)
    r.remove:SetPoint("RIGHT", -2, 0)
    r.remove:SetScript("OnClick", function() LCF:RemoveItem(r.itemID) end)
    r.remove:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Remove this item from Loot Council Forever")
        GameTooltip:Show()
    end)
    r.remove:SetScript("OnLeave", hideTip)
    r.tag = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.tag:SetPoint("RIGHT", -26, 0)
    r.bis = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.bis:SetPoint("LEFT", r.item, "RIGHT", 6, 0)
    r.bis:SetPoint("RIGHT", r.tag, "LEFT", -6, 0)
    r.bis:SetJustifyH("LEFT")
    r.bis:SetWordWrap(false)
    itemRows[i] = r
    return r
end

local function isOpen(key, kind)
    local v = LCF.db.open[key]
    if v == nil then return kind == "raid" end   -- raids start open, bosses start closed
    return v
end

local RAID_COLOR = {
    ["Barrow Deeps"]  = { 0.45, 0.30, 0.75 },
    ["Hyjal Summit"]  = { 0.25, 0.65, 0.35 },
    ["Onyxia's Lair"] = { 0.80, 0.25, 0.15 },
}
local function raidColor(raid) return RAID_COLOR[raid] or { 0.6, 0.45, 0.2 } end

local function getHeadRow(i)
    local h = headRows[i]
    if h then return h end
    h = CreateFrame("Button", nil, itemsContent)
    h:SetSize(ROW_W, ROW_H)
    h.bg = h:CreateTexture(nil, "BACKGROUND")
    h.bg:SetAllPoints()
    h.stripe = h:CreateTexture(nil, "BORDER")
    h.stripe:SetPoint("TOPLEFT")
    h.stripe:SetPoint("BOTTOMLEFT")
    h.stripe:SetWidth(3)
    h:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    h.arrow = h:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    h.arrow:SetPoint("LEFT", 8, 0)
    h.arrow:SetWidth(14)
    h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h.text:SetPoint("LEFT", h.arrow, "RIGHT", 4, 0)
    h.count = h:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    h.count:SetPoint("RIGHT", -10, 0)
    h:SetScript("OnClick", function(self)
        LCF.db.open[self.key] = not isOpen(self.key, self.kind)
        if self.kind == "boss" then main.selected = { raid = self.raid, boss = self.boss } end
        LCF:RefreshUI()
    end)
    headRows[i] = h
    return h
end

-- ---- boss panel (right side)

local panel = CreateFrame("Frame", nil, itemsView)
panel:SetPoint("TOPLEFT", LIST_W + 24, -4)
panel:SetPoint("BOTTOMRIGHT", -14, 44)
panel.bg = panel:CreateTexture(nil, "BACKGROUND")
panel.bg:SetAllPoints()
panel.bg:SetColorTexture(1, 1, 1, 1)
panel.glow = panel:CreateTexture(nil, "BORDER")
panel.glow:SetPoint("BOTTOMLEFT")
panel.glow:SetPoint("BOTTOMRIGHT")
panel.glow:SetHeight(120)
panel.glow:SetColorTexture(0, 0, 0, 0.55)
panel.border = panel:CreateTexture(nil, "BORDER")
panel.border:SetPoint("TOPLEFT")
panel.border:SetPoint("TOPRIGHT")
panel.border:SetHeight(3)

local function setPanelColor(raid)
    local c = raidColor(raid)
    panel.border:SetColorTexture(c[1], c[2], c[3], 1)
    local ok = pcall(function()
        panel.bg:SetGradient("VERTICAL", CreateColor(0.03, 0.03, 0.03, 1), CreateColor(c[1] * 0.45, c[2] * 0.45, c[3] * 0.45, 1))
    end)
    if not ok then panel.bg:SetColorTexture(c[1] * 0.25, c[2] * 0.25, c[3] * 0.25, 1) end
end

panel.model = CreateFrame("PlayerModel", nil, panel)
panel.model:SetPoint("TOPLEFT", 6, -6)
panel.model:SetPoint("TOPRIGHT", -6, -6)
panel.model:SetHeight(165)
panel.model.rot = 0          -- facing straight ahead, no spinning (lighter on the PC)

panel.icon = panel:CreateTexture(nil, "ARTWORK")
panel.icon:SetSize(72, 72)
panel.icon:SetPoint("CENTER", panel.model, "CENTER")
panel.icon:Hide()

panel.name = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
panel.name:SetPoint("TOPLEFT", panel.model, "BOTTOMLEFT", 6, -6)
panel.name:SetPoint("TOPRIGHT", panel.model, "BOTTOMRIGHT", -6, -6)
panel.name:SetJustifyH("LEFT")
panel.name:SetWordWrap(false)
panel.raid = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
panel.raid:SetPoint("TOPLEFT", panel.name, "BOTTOMLEFT", 0, -4)
panel.counts = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
panel.counts:SetPoint("TOPLEFT", panel.raid, "BOTTOMLEFT", 0, -4)

-- who is the hovered item best in slot for
panel.bisBg = panel:CreateTexture(nil, "BORDER")
panel.bisBg:SetPoint("TOPLEFT", panel.counts, "BOTTOMLEFT", -6, -8)
panel.bisBg:SetPoint("BOTTOMRIGHT", -6, 42)
panel.bisBg:SetColorTexture(0, 0, 0, 0.45)
panel.bisTitle = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
panel.bisTitle:SetPoint("TOPLEFT", panel.bisBg, "TOPLEFT", 8, -8)
panel.bisTitle:SetPoint("RIGHT", panel.bisBg, "RIGHT", -8, 0)
panel.bisTitle:SetJustifyH("LEFT")
panel.bisTitle:SetWordWrap(false)
panel.bisList = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
panel.bisList:SetPoint("TOPLEFT", panel.bisTitle, "BOTTOMLEFT", 0, -6)
panel.bisList:SetPoint("BOTTOMRIGHT", panel.bisBg, "BOTTOMRIGHT", -8, 6)
panel.bisList:SetJustifyH("LEFT")
panel.bisList:SetJustifyV("TOP")
panel.bisList:SetSpacing(2)

function LCF:ShowBisPanel(itemID)
    if not itemID then
        panel.bisTitle:SetText("|cff00ff96Best in slot|r")
        panel.bisList:SetText("|cff999999Hover over an item to see who it is best in slot for.\n\n" ..
            "From your WoWSims Phase 1 gear lists.|r")
        return
    end
    local it = self.db.items[itemID]
    panel.bisTitle:SetText(it and (it.link or it.name) or ("item " .. itemID))
    local list = self:BisFor(itemID)
    if not list then
        panel.bisList:SetText("|cff999999Not best in slot for any spec.|r")
        return
    end
    local lines = {}
    for _, e in ipairs(list) do lines[#lines + 1] = self.ClassText(e[1], e[2]) end
    panel.bisList:SetText("|cff00ff96Best in slot for:|r\n" .. table.concat(lines, "\n"))
end

-- the two buttons share the panel's width, so they fit however narrow the window is
panel.markAll = makeButton(panel, "Mark all LC", 120, 22)
panel.markAll:ClearAllPoints()
panel.markAll:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 12, 12)
panel.markAll:SetPoint("RIGHT", panel, "BOTTOM", -3, 0)
panel.unmarkAll = makeButton(panel, "Unmark all", 120, 22)
panel.unmarkAll:ClearAllPoints()
panel.unmarkAll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 12)
panel.unmarkAll:SetPoint("LEFT", panel, "BOTTOM", 3, 0)

local function markBoss(on)
    local sel = main.selected
    if not sel then return end
    if not LCF:CanEdit() then return end
    for id, it in pairs(LCF.db.items) do
        if it.raid == sel.raid and (it.boss or "Other drops") == sel.boss then it.lc = on and true or false end
    end
    LCF:RefreshUI()
    LCF:QueueSync()
end
panel.markAll:SetScript("OnClick", function() markBoss(true) end)
panel.unmarkAll:SetScript("OnClick", function() markBoss(false) end)

local function zoomFor(npc)
    local z = LCF.db and LCF.db.modelZoom and LCF.db.modelZoom[npc]
    return z or 1
end

local function poseModel(m)
    m:SetRotation(0)
    if m.SetPortraitZoom then m:SetPortraitZoom(0) end
    if m.SetCamDistanceScale then m:SetCamDistanceScale(zoomFor(m.npc)) end
    if m.SetAnimation then pcall(m.SetAnimation, m, 0) end   -- "Stand" animation
end

-- start the standing animation only once the model has really loaded,
-- otherwise the game shows the raw unposed mesh (arms out, parts floating)
panel.model:SetScript("OnModelLoaded", function(self) poseModel(self) end)
panel.model:SetScript("OnAnimFinished", function(self)
    if self.SetAnimation then pcall(self.SetAnimation, self, 0) end
end)

-- mouse wheel: zoom in/out (remembered per boss); right-click: show a picture instead
panel.model:EnableMouse(true)
panel.model:EnableMouseWheel(true)
panel.model:SetScript("OnMouseWheel", function(self, delta)
    if not self.npc then return end
    LCF.db.modelZoom = LCF.db.modelZoom or {}
    local z = math.max(0.5, math.min(3, zoomFor(self.npc) - delta * 0.1))
    LCF.db.modelZoom[self.npc] = (math.abs(z - 1) < 0.01) and nil or z
    if self.SetCamDistanceScale then self:SetCamDistanceScale(z) end
end)
panel.model:SetScript("OnMouseUp", function(self, button)
    if button ~= "RightButton" or not self.npc then return end
    LCF.db.noModel = LCF.db.noModel or {}
    LCF.db.noModel[self.npc] = true
    LCF:RefreshUI()
end)
panel.model:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Boss model")
    GameTooltip:AddLine("Mouse wheel: zoom in / out", 1, 1, 1)
    GameTooltip:AddLine("Right-click: show a picture instead", 1, 1, 1)
    GameTooltip:Show()
end)
panel.model:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- the picture (shown instead of the model): right-click it to get the model back
panel.iconBtn = CreateFrame("Button", nil, panel)
panel.iconBtn:SetAllPoints(panel.icon)
panel.iconBtn:RegisterForClicks("RightButtonUp")
panel.iconBtn:SetScript("OnClick", function()
    local sel = main.selected
    local npcs = sel and ns.BOSS_NPC and ns.BOSS_NPC[sel.raid]
    local npc = npcs and npcs[sel.boss]
    if npc and LCF.db.noModel then LCF.db.noModel[npc] = nil end
    panel.model.npc = nil
    LCF:RefreshUI()
end)
panel.iconBtn:SetScript("OnEnter", function(self)
    local sel = main.selected
    local npcs = sel and ns.BOSS_NPC and ns.BOSS_NPC[sel.raid]
    if not (npcs and npcs[sel.boss]) then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Right-click: show the 3D model again")
    GameTooltip:Show()
end)
panel.iconBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local function showBossModel(npc)
    local m = panel.model
    m.npc = npc
    if not npc then
        m:ClearModel()
        return
    end
    m:SetCreature(npc)
    poseModel(m)
    -- the game may need a moment to load the creature; try again
    for _, delay in ipairs({ 0.4, 1.5, 4 }) do
        C_Timer.After(delay, function()
            if m.npc ~= npc then return end
            local fid = m.GetModelFileID and m:GetModelFileID()
            if not fid or fid == 0 then m:SetCreature(npc) end
            poseModel(m)
        end)
    end
end

local function refreshPanel(stats)
    local sel = main.selected
    if not sel then
        panel:Hide()
        return
    end
    panel:Show()
    if not panel.bisShown then panel.bisShown = true; LCF:ShowBisPanel(nil) end
    setPanelColor(sel.raid)
    panel.name:SetText(sel.boss)
    panel.raid:SetText(sel.raid)
    local st = stats and stats[sel.raid .. ":" .. sel.boss]
    panel.counts:SetText(st and ("%d items   |cffff8000%d Loot Council|r"):format(st.count, st.lc) or "")
    local npcs = ns.BOSS_NPC and ns.BOSS_NPC[sel.raid]
    local npc = npcs and npcs[sel.boss]
    if npc and not (LCF.db.noModel and LCF.db.noModel[npc]) then
        panel.icon:Hide()
        panel.iconBtn:Hide()
        if panel.model.npc ~= npc then showBossModel(npc) end
        panel.model:Show()
    else
        showBossModel(nil)
        panel.model:Hide()
        panel.icon:SetTexture(st and st.icon or 134400)
        panel.icon:Show()
        panel.iconBtn:Show()
    end
end

local status = itemsView:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
status:SetPoint("BOTTOMLEFT", 16, 18)
status:SetPoint("BOTTOMRIGHT", -16, 18)
status:SetJustifyH("LEFT")

-- ---- drops view
local dropsView = CreateFrame("Frame", nil, main)
dropsView:SetPoint("TOPLEFT", ROSTER_W + 12, -60)
dropsView:SetPoint("BOTTOMRIGHT")
dropsView:Hide()

local dropsHelp = dropsView:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
dropsHelp:SetPoint("TOPLEFT", 16, -8)
dropsHelp:SetPoint("TOPRIGHT", -16, -8)
dropsHelp:SetJustifyH("LEFT")
dropsHelp:SetText("Items that dropped in your raids. Loot Council items are tagged |cffff8000LC|r. "
    .. "Click Roll to let the raid roll - you will see each player's answer and equipped item.")

local dropsBg = dropsView:CreateTexture(nil, "BACKGROUND")
dropsBg:SetPoint("TOPLEFT", 10, -34)
dropsBg:SetPoint("BOTTOMRIGHT", -10, 14)
dropsBg:SetColorTexture(0, 0, 0, 0.35)

local DROP_W = W - ROSTER_W - 70
local dropsScroll, dropsContent = makeScroll(dropsView, 12, -36, DROP_W, H - 60 - 56)
dropsScroll:SetPoint("BOTTOMLEFT", 12, 20)
local dropRows = {}

local function getDropRow(i)
    local r = dropRows[i]
    if r then return r end
    r = CreateFrame("Frame", nil, dropsContent)
    r:SetSize(DROP_W - 10, ROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    r.tag = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.tag:SetPoint("LEFT", 4, 0)
    r.tag:SetWidth(26)
    r.item = makeItemCell(r, 360)
    r.item:SetPoint("LEFT", r.tag, "RIGHT", 2, 0)
    r.info = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.info:SetPoint("LEFT", r.item, "RIGHT", 12, 0)
    r.info:SetWidth(260)
    r.info:SetJustifyH("LEFT")
    r.info:SetWordWrap(false)
    r.roll = makeButton(r, "Roll", 70, 20)
    r.roll:SetPoint("RIGHT", -80, 0)
    r.roll:SetScript("OnClick", function() LCF:StartRoll(r.itemID, r.link) end)
    r.open = makeButton(r, "Results", 74, 20)
    r.open:SetPoint("RIGHT", -2, 0)
    r.open:SetScript("OnClick", function() LCF:ShowCouncil(r.sessionID) end)
    dropRows[i] = r
    return r
end

-- ---- refresh

local function setView(v)
    main.view = v
    itemsView:SetShown(v == "items")
    dropsView:SetShown(v == "drops")
    if main.bisView then main.bisView:SetShown(v == "bis") end
    main.itemsTab:SetEnabled(v ~= "items")
    main.dropsTab:SetEnabled(v ~= "drops")
    main.bisTab:SetEnabled(v ~= "bis")
    LCF:RefreshUI()
end
main.itemsTab:SetScript("OnClick", function() setView("items") end)
main.dropsTab:SetScript("OnClick", function() setView("drops") end)
main.bisTab:SetScript("OnClick", function() setView("bis") end)

local function sessionFor(itemID)
    for _, id in ipairs(LCF.sessionOrder) do
        local s = LCF.sessions[id]
        if s and s.itemID == itemID then return id end
    end
end

local function refreshItems()
    local total, marked = 0, 0
    local raids, stats = {}, {}
    for id, it in pairs(LCF.db.items) do
        total = total + 1
        if it.lc then marked = marked + 1 end
        local raidName = it.raid or "Other"
        local bossName = it.boss or "Other drops"
        local key = raidName .. ":" .. bossName
        local st = stats[key] or { count = 0, lc = 0 }
        stats[key] = st
        st.count = st.count + 1
        if it.lc then st.lc = st.lc + 1 end
        if not st.icon or (it.order and (not st.order or it.order < st.order)) then
            st.icon, st.order = itemIcon(id), it.order
        end
        local ok = (main.filter == "All" or it.raid == main.filter)
            and (not main.lcOnly or it.lc)
            and (main.search == "" or ((it.name or ""):lower():find(main.search, 1, true)))
        if ok then
            local raid = raids[raidName] or { bosses = {}, count = 0, lc = 0 }
            raids[raidName] = raid
            local boss = raid.bosses[bossName] or { items = {}, order = math.huge, lc = 0 }
            raid.bosses[bossName] = boss
            boss.items[#boss.items + 1] = { id = id, it = it }
            boss.order = math.min(boss.order, it.order or math.huge)
            raid.count = raid.count + 1
            if it.lc then raid.lc, boss.lc = raid.lc + 1, boss.lc + 1 end
        end
    end

    local raidNames = {}
    for name in pairs(raids) do raidNames[#raidNames + 1] = name end
    table.sort(raidNames, function(a, b)
        local ra, rb = RAID_ORDER[a] or 9, RAID_ORDER[b] or 9
        if ra ~= rb then return ra < rb end
        return a < b
    end)

    local searching = main.search ~= ""
    local y, ni, nh = 0, 0, 0
    local firstBoss
    local function placeHead(key, kind, text, count, indent, raidName, bossName)
        nh = nh + 1
        local h = getHeadRow(nh)
        h.key, h.kind, h.raid, h.boss = key, kind, raidName, bossName
        local open = searching or isOpen(key, kind)
        local c = raidColor(raidName)
        h:ClearAllPoints()
        h:SetPoint("TOPLEFT", indent, -y)
        h:SetWidth(ROW_W - indent)
        h.arrow:SetText(open and "-" or "+")
        h.count:SetText(count)
        h.stripe:SetColorTexture(c[1], c[2], c[3], 1)
        local selected = kind == "boss" and main.selected and main.selected.raid == raidName and main.selected.boss == bossName
        if kind == "raid" then
            h:SetHeight(ROW_H + 6)
            h.text:SetFontObject("GameFontNormalLarge")
            h.text:SetText(text)
            h.bg:SetColorTexture(c[1], c[2], c[3], 0.30)
            y = y + ROW_H + 8
        else
            h:SetHeight(ROW_H)
            h.text:SetFontObject(selected and "GameFontNormal" or "GameFontHighlight")
            h.text:SetText(text)
            h.bg:SetColorTexture(c[1], c[2], c[3], selected and 0.28 or 0.10)
            y = y + ROW_H + 1
        end
        h:Show()
        return open
    end

    for _, raidName in ipairs(raidNames) do
        local raid = raids[raidName]
        local raidOpen = placeHead("raid:" .. raidName, "raid", raidName,
            ("%d items  |cffff8000%d LC|r"):format(raid.count, raid.lc), 0, raidName)
        if raidOpen then
            local bossNames = {}
            for name in pairs(raid.bosses) do bossNames[#bossNames + 1] = name end
            table.sort(bossNames, function(a, b)
                local oa, ob = raid.bosses[a].order, raid.bosses[b].order
                if oa ~= ob then return oa < ob end
                return a < b
            end)
            for _, bossName in ipairs(bossNames) do
                local boss = raid.bosses[bossName]
                firstBoss = firstBoss or { raid = raidName, boss = bossName }
                local bossOpen = placeHead("boss:" .. raidName .. ":" .. bossName, "boss", bossName,
                    ("%d items%s"):format(#boss.items, boss.lc > 0 and ("  |cffff8000" .. boss.lc .. " LC|r") or ""),
                    14, raidName, bossName)
                if bossOpen then
                    table.sort(boss.items, function(a, b)
                        local oa, ob = a.it.order or math.huge, b.it.order or math.huge
                        if oa ~= ob then return oa < ob end
                        return (a.it.name or "") < (b.it.name or "")
                    end)
                    for _, e in ipairs(boss.items) do
                        ni = ni + 1
                        local r = getItemRow(ni)
                        r.itemID = e.id
                        r:ClearAllPoints()
                        r:SetPoint("TOPLEFT", 30, -y)
                        r:SetWidth(ROW_W - 30)
                        if e.id == main.highlight then
                            r.bg:SetColorTexture(1, 0.5, 0, 0.35)
                            main.highlightY = y
                        else
                            r.bg:SetColorTexture(1, 1, 1, ni % 2 == 0 and 0.04 or 0.015)
                        end
                        r.check:SetChecked(e.it.lc)
                        r.item:SetItem(e.id, e.it.link, e.it.name)
                        r.tag:SetText(e.it.lc and "|cffff8000LC|r" or "")
                        r.bis:SetText(LCF:BisShort(e.id, 2))
                        r.remove:SetShown(e.it.order == nil)   -- only items not from AtlasLoot
                        r:Show()
                        y = y + ROW_H
                    end
                    y = y + 4
                end
            end
        end
    end
    for i = ni + 1, #itemRows do itemRows[i]:Hide() end
    for i = nh + 1, #headRows do headRows[i]:Hide() end
    itemsContent:SetHeight(math.max(1, y))
    if main.scrollToHighlight and main.highlightY then
        main.scrollToHighlight = nil
        local target = math.max(0, main.highlightY - 120)
        C_Timer.After(0, function()
            local maxScroll = itemsScroll:GetVerticalScrollRange() or target
            itemsScroll:SetVerticalScroll(math.min(target, maxScroll))
        end)
    end

    if not main.selected or not stats[main.selected.raid .. ":" .. main.selected.boss] then
        main.selected = firstBoss
    end
    refreshPanel(stats)

    for raid, b in pairs(filterButtons) do b:SetEnabled(raid ~= main.filter) end
    if total == 0 then
        status:SetText("No items yet. Type /lc scan to load the AtlasLoot list, or /lc add and shift-click an item.")
    else
        status:SetText(("%d items, %d marked as Loot Council.  Type /reload after marking so the Discord bot sees it.")
            :format(total, marked))
    end
end

local function setAllOpen(open)
    for _, it in pairs(LCF.db.items) do
        local raidName = it.raid or "Other"
        LCF.db.open["raid:" .. raidName] = open
        LCF.db.open["boss:" .. raidName .. ":" .. (it.boss or "Other drops")] = open
    end
    LCF:RefreshUI()
end
openAll:SetScript("OnClick", function() setAllOpen(true) end)
closeAll:SetScript("OnClick", function() setAllOpen(false) end)

local function refreshDrops()
    local drops = LCF.db.drops
    for i, d in ipairs(drops) do
        local r = getDropRow(i)
        r.itemID, r.link = d.itemID, d.link
        r.sessionID = sessionFor(d.itemID)
        r.tag:SetText(LCF:IsLC(d.itemID) and "|cffff8000LC|r" or "")
        r.item:SetItem(d.itemID, d.link, LCF.db.items[d.itemID] and LCF.db.items[d.itemID].name)
        r.info:SetText((d.boss or d.raid or "") .. "  " .. date("%H:%M", d.time))
        r.roll:SetShown(LCF:IsCouncil("player"))
        r.open:SetShown(r.sessionID ~= nil)
        r:Show()
    end
    for i = #drops + 1, #dropRows do dropRows[i]:Hide() end
    dropsContent:SetHeight(math.max(1, #drops * ROW_H))
end

-- ---- BiS by spec view
local bisView = CreateFrame("Frame", nil, main)
bisView:SetPoint("TOPLEFT", ROSTER_W + 12, -60)
bisView:SetPoint("BOTTOMRIGHT")
bisView:Hide()
main.bisView = bisView

local CLASS_ORDER = { DRUID = 1, HUNTER = 2, MAGE = 3, PALADIN = 4, PRIEST = 5, ROGUE = 6, SHAMAN = 7, WARLOCK = 8, WARRIOR = 9 }
local specList
local function buildSpecs()
    if specList then return end
    specList = {}
    for label, set in pairs(ns.BIS_SETS or {}) do
        specList[#specList + 1] = { class = set.class, label = label, key = label }
    end
    table.sort(specList, function(a, b)
        if a.class ~= b.class then return (CLASS_ORDER[a.class] or 99) < (CLASS_ORDER[b.class] or 99) end
        return a.label < b.label
    end)
end

local specBg = bisView:CreateTexture(nil, "BACKGROUND")
specBg:SetPoint("TOPLEFT", 10, -4)
specBg:SetWidth(214)
specBg:SetPoint("BOTTOMLEFT", 10, 18)
specBg:SetColorTexture(0, 0, 0, 0.35)
local specScroll, specContent = makeScroll(bisView, 12, -8, 186, H - 60 - 30)
specScroll:SetPoint("BOTTOMLEFT", 12, 22)
local specButtons = {}

-- character-screen style gear view
local doll = CreateFrame("Frame", nil, bisView)
doll:SetPoint("TOPLEFT", 232, -4)
doll:SetPoint("BOTTOMRIGHT", -12, 18)
doll.bg = doll:CreateTexture(nil, "BACKGROUND")
doll.bg:SetAllPoints()
doll.bg:SetColorTexture(0, 0, 0, 0.35)
doll.title = doll:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
doll.title:SetPoint("TOP", 0, -10)
doll.hint = doll:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
doll.hint:SetPoint("TOP", doll.title, "BOTTOM", 0, -4)
doll.hint:SetText("Click a slot to change its item from the loot list. Your picks are shown in |cff33ccffblue|r.")

local SLOT_NAMES = {
    [1] = "HeadSlot", [2] = "NeckSlot", [3] = "ShoulderSlot", [15] = "BackSlot", [5] = "ChestSlot",
    [4] = "ShirtSlot", [19] = "TabardSlot", [9] = "WristSlot", [10] = "HandsSlot", [6] = "WaistSlot",
    [7] = "LegsSlot", [8] = "FeetSlot", [11] = "Finger0Slot", [12] = "Finger1Slot", [13] = "Trinket0Slot",
    [14] = "Trinket1Slot", [16] = "MainHandSlot", [17] = "SecondaryHandSlot", [18] = "RangedSlot",
}
local LEFT_SLOTS = { 1, 2, 3, 15, 5, 4, 19, 9 }
local RIGHT_SLOTS = { 10, 6, 7, 8, 11, 12, 13, 14 }
local BOTTOM_SLOTS = { 16, 17, 18 }
local SLOT = 36
local dollSlots = {}

local function emptySlotTexture(slot)
    if GetInventorySlotInfo then
        local ok, _, tex = pcall(GetInventorySlotInfo, SLOT_NAMES[slot])
        if ok and tex then return tex end
    end
    return "Interface\\PaperDoll\\UI-Backpack-EmptySlot"
end

local function makeSlot(slot, side)
    local b = CreateFrame("Button", nil, doll)
    b:SetSize(SLOT, SLOT)
    b.slot = slot
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints()
    b.border = b:CreateTexture(nil, "OVERLAY")
    b.border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    b.border:SetBlendMode("ADD")
    b.border:SetSize(SLOT * 1.8, SLOT * 1.8)
    b.border:SetPoint("CENTER")
    b.border:Hide()
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b.name = doll:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.sub = doll:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    b.name:SetWordWrap(false)
    b.sub:SetWordWrap(false)
    if side == "left" then
        b.name:SetPoint("TOPLEFT", b, "TOPRIGHT", 6, -3)
        b.name:SetWidth(200)
        b.name:SetJustifyH("LEFT")
        b.sub:SetPoint("TOPLEFT", b.name, "BOTTOMLEFT", 0, -2)
        b.sub:SetWidth(200)
        b.sub:SetJustifyH("LEFT")
    elseif side == "right" then
        b.name:SetPoint("TOPRIGHT", b, "TOPLEFT", -6, -3)
        b.name:SetWidth(200)
        b.name:SetJustifyH("RIGHT")
        b.sub:SetPoint("TOPRIGHT", b.name, "BOTTOMRIGHT", 0, -2)
        b.sub:SetWidth(200)
        b.sub:SetJustifyH("RIGHT")
    else
        b.name:SetPoint("TOP", b, "BOTTOM", 0, -3)
        b.name:SetWidth(170)
        b.name:SetJustifyH("CENTER")
        b.sub:SetPoint("TOP", b.name, "BOTTOM", 0, -2)
        b.sub:SetWidth(170)
        b.sub:SetJustifyH("CENTER")
    end
    -- Loot Council checkbox for raid items / tokens (same as in the Loot list)
    b.lc = CreateFrame("CheckButton", nil, doll, "UICheckButtonTemplate")
    b.lc:SetSize(20, 20)
    if side == "left" then
        b.lc:SetPoint("LEFT", b, "RIGHT", 210, 0)
    elseif side == "right" then
        b.lc:SetPoint("RIGHT", b, "LEFT", -210, 0)
    else
        b.lc:SetPoint("RIGHT", b, "LEFT", -4, 0)
    end
    b.lc.label = b.lc:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if side == "right" then
        b.lc.label:SetPoint("RIGHT", b.lc, "LEFT", 0, 0)
    else
        b.lc.label:SetPoint("LEFT", b.lc, "RIGHT", 0, 0)
    end
    b.lc.label:SetText("|cffff8000LC|r")
    b.lc:SetScript("OnClick", function(self)
        if b.jump then LCF:SetLC(b.jump, self:GetChecked() and true or false) end
        LCF:RefreshUI()
    end)
    b.lc:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Mark as Loot Council")
        if b.jump and b.jump ~= b.itemID then
            GameTooltip:AddLine("Marks the tier token this piece comes from", 1, 1, 1)
        end
        GameTooltip:Show()
    end)
    b.lc:SetScript("OnLeave", hideTip)
    b.lc:Hide()
    b:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        placeTip(self)
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", hideTip)
    b:SetScript("OnClick", function(self)
        if self.itemID then
            local _, link = LCF.GetItemInfo(self.itemID)
            if linkToChat(link, self.itemID) then return end
        end
        LCF:ShowBisPicker(main.bisSpec, self.slot, self)
    end)
    dollSlots[slot] = b
    return b
end

for i, slot in ipairs(LEFT_SLOTS) do
    makeSlot(slot, "left"):SetPoint("TOPLEFT", doll, "TOPLEFT", 14, -50 - (i - 1) * (SLOT + 8))
end
for i, slot in ipairs(RIGHT_SLOTS) do
    makeSlot(slot, "right"):SetPoint("TOPRIGHT", doll, "TOPRIGHT", -14, -50 - (i - 1) * (SLOT + 8))
end
for i, slot in ipairs(BOTTOM_SLOTS) do
    makeSlot(slot, "bottom"):SetPoint("TOP", doll, "TOP", (i - 2) * 190, -50 - 8 * (SLOT + 8) - 6)
end

local QUALITY_COLOR = { [2] = "ff1eff00", [3] = "ff0070dd", [4] = "ffa335ee", [5] = "ffff8000" }

function LCF:JumpToItem(itemID)
    local it = self.db.items[itemID]
    if not it then return end
    local raid, boss = it.raid or "Other", it.boss or "Other drops"
    main.filter = "All"
    main.lcOnly = false
    main.search = ""
    if search.SetText then search:SetText("") end
    lcOnly:SetChecked(false)
    self.db.open["raid:" .. raid] = true
    self.db.open["boss:" .. raid .. ":" .. boss] = true
    main.selected = { raid = raid, boss = boss }
    main.highlight, main.highlightY, main.scrollToHighlight = itemID, nil, true
    setView("items")
    if self.ShowBisPanel then self:ShowBisPanel(itemID) end
end


-- ---- BiS slot picker: choose an item from the loot list for one slot
local SLOT_LABEL = { [1] = "Head", [2] = "Neck", [3] = "Shoulders", [4] = "Shirt", [5] = "Chest", [6] = "Waist",
    [7] = "Legs", [8] = "Feet", [9] = "Wrist", [10] = "Hands", [11] = "Ring 1", [12] = "Ring 2",
    [13] = "Trinket 1", [14] = "Trinket 2", [15] = "Back", [16] = "Main Hand", [17] = "Off Hand",
    [18] = "Ranged / Relic", [19] = "Tabard" }

local picker = makeWindow("LootCouncilForeverBisPicker", "Change BiS item", 380, 470)
picker:SetFrameStrata("DIALOG")
picker.sub = picker:CreateFontString(nil, "OVERLAY", "GameFontNormal")
picker.sub:SetPoint("TOPLEFT", 14, -30)
picker.sub:SetPoint("TOPRIGHT", -14, -30)
picker.sub:SetJustifyH("LEFT")
picker.cur = picker:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
picker.cur:SetPoint("TOPLEFT", picker.sub, "BOTTOMLEFT", 0, -4)
picker.cur:SetPoint("RIGHT", -14, 0)
picker.cur:SetJustifyH("LEFT")
picker.cur:SetWordWrap(false)

picker.jumpBtn = makeButton(picker, "Show in Loot list", 120, 22)
picker.jumpBtn:SetPoint("TOPLEFT", 12, -66)
picker.jumpBtn:SetScript("OnClick", function()
    local j = picker.jump
    picker:Hide()
    if j then LCF:JumpToItem(j) end
end)
picker.resetBtn = makeButton(picker, "Reset to WoWSims", 120, 22)
picker.resetBtn:SetPoint("LEFT", picker.jumpBtn, "RIGHT", 4, 0)
picker.resetBtn:SetScript("OnClick", function()
    LCF:SetBisSlot(picker.spec, picker.slot, nil)
    picker:Hide()
end)
picker.clearBtn = makeButton(picker, "Empty slot", 90, 22)
picker.clearBtn:SetPoint("LEFT", picker.resetBtn, "RIGHT", 4, 0)
picker.clearBtn:SetScript("OnClick", function()
    LCF:SetBisSlot(picker.spec, picker.slot, 0)
    picker:Hide()
end)

picker.search = CreateFrame("EditBox", nil, picker, "SearchBoxTemplate")
picker.search:SetSize(200, 20)
picker.search:SetPoint("TOPLEFT", 18, -96)
picker.search:SetAutoFocus(false)
picker.search:SetScript("OnTextChanged", function(self)
    if SearchBoxTemplate_OnTextChanged then SearchBoxTemplate_OnTextChanged(self) end
    LCF:RefreshBisPicker()
end)
picker.allSlots = CreateFrame("CheckButton", nil, picker, "UICheckButtonTemplate")
picker.allSlots:SetSize(22, 22)
picker.allSlots:SetPoint("LEFT", picker.search, "RIGHT", 10, 0)
picker.allSlots.label = picker:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
picker.allSlots.label:SetPoint("LEFT", picker.allSlots, "RIGHT", 0, 0)
picker.allSlots.label:SetText("Show all")
picker.allSlots:SetScript("OnClick", function() LCF:RefreshBisPicker() end)

local pBg = picker:CreateTexture(nil, "BACKGROUND")
pBg:SetPoint("TOPLEFT", 10, -122)
pBg:SetPoint("BOTTOMRIGHT", -10, 10)
pBg:SetColorTexture(0, 0, 0, 0.35)
local pScroll, pContent = makeScroll(picker, 12, -124, 330, 330)
picker.empty = picker:CreateFontString(nil, "OVERLAY", "GameFontDisable")
picker.empty:SetPoint("TOP", pBg, "TOP", 0, -20)
picker.empty:SetWidth(320)
local pRows = {}
local PROW_H = 30

local function getPickRow(i)
    local r = pRows[i]
    if r then return r end
    r = CreateFrame("Button", nil, pContent)
    r:SetSize(326, PROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * PROW_H)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(24, 24)
    r.icon:SetPoint("LEFT", 4, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, -1)
    r.name:SetPoint("RIGHT", -4, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.where = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.where:SetPoint("TOPLEFT", r.name, "BOTTOMLEFT", 0, -2)
    r.where:SetPoint("RIGHT", -4, 0)
    r.where:SetJustifyH("LEFT")
    r.where:SetWordWrap(false)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(picker, "ANCHOR_NONE")
        GameTooltip:SetPoint("TOPLEFT", picker, "TOPRIGHT", 4, 0)
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", hideTip)
    r:SetScript("OnClick", function(self)
        local _, link = LCF.GetItemInfo(self.itemID)
        if linkToChat(link, self.itemID) then return end
        LCF:SetBisSlot(picker.spec, picker.slot, self.itemID)
        picker:Hide()
    end)
    pRows[i] = r
    return r
end

function LCF:RefreshBisPicker()
    if not picker:IsShown() then return end
    local set = ns.BIS_SETS and ns.BIS_SETS[picker.spec]
    local e = set and set.slots[picker.slot]
    local curID = e and e[1]
    picker.sub:SetText(LCF.ClassText(set and set.class, picker.spec) .. "  -  " .. (SLOT_LABEL[picker.slot] or "Slot"))
    picker.cur:SetText(e and ("Now: " .. (LCF.GetItemInfo(curID) or e[2])) or "Now: empty")
    picker.jump = e and e[3]
    picker.jumpBtn:SetEnabled(picker.jump ~= nil)
    picker.resetBtn:SetEnabled(self:IsBisEdited(picker.spec, picker.slot))
    picker.clearBtn:SetEnabled(e ~= nil)

    local q = (picker.search:GetText() or ""):lower()
    local all = picker.allSlots:GetChecked()
    local n = 0
    for _, a in ipairs(ns.ATLAS_LOOT or {}) do
        local raid, boss, id, name = a[1], a[2], a[3], a[4]
        local fits = all or (LCF.ItemFitsSlot(id, picker.slot, name) and LCF.ItemFitsClass(id, set and set.class, name))
        local iname = LCF.GetItemInfo(id) or name
        if fits and (q == "" or iname:lower():find(q, 1, true) or boss:lower():find(q, 1, true)) then
            n = n + 1
            local r = getPickRow(n)
            r.itemID = id
            r.icon:SetTexture(itemIcon(id))
            local _, _, quality = LCF.GetItemInfo(id)
            r.name:SetText(("|c%s%s|r"):format(QUALITY_COLOR[quality or 4] or "ffa335ee", iname))
            r.where:SetText(raid .. " - " .. boss .. (self:IsLC(id) and "  |cffff8000LC|r" or ""))
            local isCur = (id == curID) or (e and id == e[3])
            r.bg:SetColorTexture(1, 0.82, 0, isCur and 0.18 or 0)
            r:Show()
        end
    end
    for i = n + 1, #pRows do pRows[i]:Hide() end
    pContent:SetHeight(math.max(1, n * PROW_H))
    picker.empty:SetText(n == 0 and "No loot list item fits this slot for this class.\nTick \"Show all\" to see everything." or "")
end

function LCF:ShowBisPicker(spec, slot, anchor)
    if not spec or not slot then return end
    picker.spec, picker.slot = spec, slot
    picker.search:SetText("")
    picker.allSlots:SetChecked(false)
    picker:ClearAllPoints()
    picker:SetPoint("CENTER", main, "CENTER", 0, 0)
    picker:Show()
    self:RefreshBisPicker()
end

main:HookScript("OnHide", function() picker:Hide() end)


-- ---- a player's gear window: their spec's BiS items by slot, tick what they got
local PSLOTS = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14, 16, 17, 18 }
local PSLOT_NAME = { [1] = "Head", [2] = "Neck", [3] = "Shoulders", [15] = "Back", [5] = "Chest", [9] = "Wrist",
    [10] = "Hands", [6] = "Waist", [7] = "Legs", [8] = "Feet", [11] = "Ring 1", [12] = "Ring 2", [13] = "Trinket 1",
    [14] = "Trinket 2", [16] = "Main Hand", [17] = "Off Hand", [18] = "Ranged / Relic" }
local PROW_H2 = 26
-- find a player in the group. Names in the list come from Warcraft Logs ("First Surname"),
-- so match like the parse list does: full name, without spaces, or the first name
local function sameName(a, b)
    a, b = LCF.ShortName(a):lower(), LCF.ShortName(b):lower()
    return a == b or a:gsub("%s+", "") == b:gsub("%s+", "")
        or (a:match("^(%S+)") == b:match("^(%S+)"))
end
local function unitFor(name)
    if not name then return nil end
    local function is(u)
        if not UnitExists(u) or not UnitIsPlayer(u) then return false end
        local n = UnitName(u)
        return n and not (issecretvalue and issecretvalue(n)) and sameName(n, name)
    end
    if sameName(UnitName("player") or "", name) then return "player" end
    -- your target / mouseover / focus first: works outside a group too
    for _, u in ipairs({ "target", "mouseover", "focus" }) do if is(u) then return u end end
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do
        if is(prefix .. i) then return prefix .. i end
    end
    for i = 1, 40 do                              -- players around you (nameplates)
        if is("nameplate" .. i) then return "nameplate" .. i end
    end
end
LCF.UnitFor = unitFor
local function colored(name, class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    return c and c.colorStr and ("|c%s%s|r"):format(c.colorStr, name) or name
end
local pwin = makeWindow("LootCouncilForeverPlayer", "Player gear", 470, 120 + #PSLOTS * PROW_H2)
pwin:SetFrameStrata("HIGH")
makeScalable(pwin, "player")
pwin.who = pwin:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
pwin.who:SetPoint("TOPLEFT", 16, -32)
pwin.prev = makeButton(pwin, "<", 24, 20)
pwin.prev:SetPoint("TOPLEFT", 16, -58)
pwin.spec = pwin:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
pwin.spec:SetPoint("LEFT", pwin.prev, "RIGHT", 8, 0)
pwin.next = makeButton(pwin, ">", 24, 20)
pwin.next:SetPoint("LEFT", pwin.spec, "RIGHT", 8, 0)
pwin.count = pwin:CreateFontString(nil, "OVERLAY", "GameFontNormal")
pwin.count:SetPoint("TOPRIGHT", -16, -36)
pwin.inspect = makeButton(pwin, "Inspect & tick", 110, 20)
pwin.inspect:SetPoint("TOPRIGHT", -16, -58)
pwin.inspect:SetScript("OnClick", function()
    LCF:InspectAndTick(pwin.player, pwin.player and unitFor(pwin.player))
end)
pwin.inspect:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Inspect & tick")
    GameTooltip:AddLine("Inspects them and ticks the BiS and raid items they wear.", 1, 1, 1, true)
    GameTooltip:AddLine("They need to be close by: in your group, or just target them. Never unticks anything.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
pwin.inspect:SetScript("OnLeave", hideTip)
pwin.hint = pwin:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
pwin.hint:SetPoint("BOTTOMLEFT", 16, 12)
pwin.hint:SetPoint("BOTTOMRIGHT", -16, 12)
pwin.hint:SetJustifyH("LEFT")
pwin.hint:SetWordWrap(true)

local pRows2 = {}
for i, slot in ipairs(PSLOTS) do
    local r = CreateFrame("Button", nil, pwin)
    r:SetSize(438, PROW_H2)
    r:SetPoint("TOPLEFT", 16, -86 - (i - 1) * PROW_H2)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.slot = slot
    r.slotName = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.slotName:SetPoint("LEFT", 2, 0)
    r.slotName:SetWidth(78)
    r.slotName:SetJustifyH("LEFT")
    r.slotName:SetText(PSLOT_NAME[slot])
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(20, 20)
    r.icon:SetPoint("LEFT", 82, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, 1)
    r.name:SetWidth(240)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.where = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.where:SetPoint("TOPLEFT", r.name, "BOTTOMLEFT", 0, -1)
    r.where:SetWidth(240)
    r.where:SetJustifyH("LEFT")
    r.where:SetWordWrap(false)
    r.got = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
    r.got:SetSize(22, 22)
    r.got:SetPoint("RIGHT", -30, 0)
    r.gotLabel = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.gotLabel:SetPoint("LEFT", r.got, "RIGHT", 0, 0)
    r.gotLabel:SetText("Got")
    r.got:SetScript("OnClick", function(self)
        if not r.itemID then return end
        LCF:SetGot(pwin.player, { r.itemID, r.jump }, self:GetChecked() and true or false)
    end)
    r:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        placeTip(self)
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", hideTip)
    r:SetScript("OnClick", function(self)
        if not self.itemID then return end
        local _, link = LCF.GetItemInfo(self.itemID)
        linkToChat(link, self.itemID)
    end)
    pRows2[i] = r
end

local function cycleSpec(dir)
    local specs = LCF:SpecsForClass(pwin.class)
    if #specs < 2 then return end
    local cur = LCF:PlayerSpec(pwin.player, pwin.class)
    local idx = 1
    for i, l in ipairs(specs) do if l == cur then idx = i end end
    idx = (idx - 1 + dir) % #specs + 1
    LCF.db.playerSpec[LCF.ShortName(pwin.player):lower()] = specs[idx]
    LCF:RefreshPlayer()
end
pwin.prev:SetScript("OnClick", function() cycleSpec(-1) end)
pwin.next:SetScript("OnClick", function() cycleSpec(1) end)

function LCF:RefreshPlayer()
    if not pwin:IsShown() or not pwin.player then return end
    local class = pwin.class
    pwin.who:SetText(colored(pwin.player, class))
    local label = self:PlayerSpec(pwin.player, class)
    local set = label and ns.BIS_SETS and ns.BIS_SETS[label]
    pwin.spec:SetText(label and self.ClassText(class, label) or "|cff999999no BiS list for this class|r")
    local have, total = 0, 0
    for _, r in ipairs(pRows2) do
        local e = set and set.slots[r.slot]
        if e then
            local id, name, jump, where = e[1], e[2], e[3], e[4]
            r.itemID, r.jump = id, jump
            r.icon:SetTexture(itemIcon(id))
            local iname, _, quality = self.GetItemInfo(id)
            r.name:SetText(("|c%s%s|r"):format(QUALITY_COLOR[quality or 4] or "ffa335ee", iname or name))
            local src = where
            if jump then
                local it = self.db.items[jump]
                src = it and ((it.raid or "") .. " - " .. (it.boss or "")) or ""
                if jump ~= id and it then src = (it.name or "Tier token") .. " (" .. (it.boss or "") .. ")" end
            end
            r.where:SetText(src or "")
            local got = self:HasGot(pwin.player, id) or (jump and self:HasGot(pwin.player, jump))
            r.got:SetChecked(got and true or false)
            r.got:Show(); r.gotLabel:Show()
            total = total + 1
            if got then have = have + 1 end
            r.bg:SetColorTexture(got and 0.2 or 1, got and 1 or 1, got and 0.2 or 1, got and 0.12 or ((r.slot % 2 == 0) and 0.04 or 0))
            r.icon:SetDesaturated(false)
        else
            r.itemID, r.jump = nil, nil
            r.icon:SetTexture(134400)
            r.icon:SetDesaturated(true)
            r.name:SetText("|cff666666-|r")
            r.where:SetText("")
            r.got:Hide(); r.gotLabel:Hide()
            r.bg:SetColorTexture(1, 1, 1, 0)
        end
    end
    pwin.count:SetText(("%d / %d BiS items got"):format(have, total))
    -- other items they got (awards / ticks) that aren't on this list
    local extra = {}
    local onList = {}
    for _, r in ipairs(pRows2) do if r.itemID then onList[r.itemID] = true; if r.jump then onList[r.jump] = true end end end
    for id in pairs(self.db.got[self.ShortName(pwin.player):lower()] or {}) do
        if not onList[id] then extra[#extra + 1] = self.GetItemInfo(id) or (self.AtlasName and self.AtlasName(id)) or ("item " .. id) end
    end
    table.sort(extra)
    pwin.hint:SetText((#extra > 0 and ("|cffffd100Also got:|r " .. table.concat(extra, ", ") .. "\n") or "")
        .. "Tick what they got. Awards from the roll window are ticked by themselves. < > changes the spec.")
end

function LCF:ShowPlayer(name, class)
    if not name then return end
    if not class then
        local p = self.ParseRecord and self:ParseRecord(name)
        class = p and p.class and p.class:upper():gsub("%s+", "")
        if not class then class = select(2, UnitClass(name)) end
    end
    pwin.player, pwin.class = name, class
    pwin:Show()
    self:RefreshPlayer()
end

local function refreshBis()
    buildSpecs()
    if not main.bisSpec and specList[1] then main.bisSpec = specList[1].key end
    local lastClass
    local y = 0
    for i, sp in ipairs(specList) do
        local b = specButtons[i]
        if not b then
            b = CreateFrame("Button", nil, specContent)
            b:SetSize(180, 20)
            b.bg = b:CreateTexture(nil, "BACKGROUND")
            b.bg:SetAllPoints()
            b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            b.text:SetPoint("LEFT", 8, 0)
            b:SetScript("OnClick", function(self) main.bisSpec = self.key; LCF:RefreshUI() end)
            specButtons[i] = b
        end
        if lastClass and lastClass ~= sp.class then y = y + 6 end
        lastClass = sp.class
        b.key = sp.key
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", 0, -y)
        b.text:SetText(LCF.ClassText(sp.class, sp.label))
        b.bg:SetColorTexture(1, 1, 1, sp.key == main.bisSpec and 0.18 or 0)
        b:Show()
        y = y + 20
    end
    specContent:SetHeight(math.max(1, y))

    local set = ns.BIS_SETS and ns.BIS_SETS[main.bisSpec]
    doll.title:SetText(set and LCF.ClassText(set.class, main.bisSpec) or "")
    for slot, b in pairs(dollSlots) do
        local e = set and set.slots[slot]
        if e then
            local id, name, jump, where = e[1], e[2], e[3], e[4]
            b.itemID, b.jump = id, jump
            local icon = select(5, LCF.GetItemInfoInstant(id))
            b.icon:SetTexture(icon or 134400)
            b.icon:SetDesaturated(false)
            local iname, _, quality = LCF.GetItemInfo(id)
            local color = QUALITY_COLOR[quality or 4] or "ffa335ee"
            b.name:SetText(("|c%s%s|r"):format(color, iname or name))
            local src = where
            if jump then
                local it = LCF.db.items[jump]
                src = it and ((it.raid or "") .. " - " .. (it.boss or "")) or ""
                if jump ~= id and it then src = (it.name or "Tier token") .. " (" .. (it.boss or "") .. ")" end
                if it then
                    b.lc:SetChecked(LCF:IsLC(jump) and true or false)
                    b.lc:Show()
                else
                    b.lc:Hide()
                end
                b.border:Show()
                b.border:SetVertexColor(LCF:IsLC(jump) and 1 or 0.2, LCF:IsLC(jump) and 0.5 or 0.8, LCF:IsLC(jump) and 0 or 0.4)
            else
                b.lc:Hide()
                b.border:Hide()
            end
            if LCF:IsBisEdited(main.bisSpec, slot) then
                src = "|cff33ccffYour pick|r" .. ((src and src ~= "") and (" - " .. src) or "")
            end
            b.sub:SetText(src or "")
        else
            b.itemID, b.jump = nil, nil
            b.icon:SetTexture(emptySlotTexture(slot))
            b.icon:SetDesaturated(true)
            b.name:SetText("")
            b.sub:SetText(LCF:IsBisEdited(main.bisSpec, slot) and "|cff33ccffEmptied by you|r" or "")
            b.lc:Hide()
            b.border:Hide()
        end
    end
end

function LCF:RefreshUI()
    if self.RefreshMasterText then pcall(self.RefreshMasterText, self) end
    if not main:IsShown() or not self.db then return end
    refreshRoster()
    if main.view == "items" then refreshItems()
    elseif main.view == "bis" then refreshBis()
    else refreshDrops() end
end

function LCF:ShowMain(view)
    if self.db then self.db.mainSize = nil end
    main:Show()
    setView(view or main.view or "items")
end

-- ============================================================= roll popup ===

local popups = {}

local function layoutPopups()
    local y = -160
    for _, p in ipairs(popups) do
        if p:IsShown() then
            p:ClearAllPoints()
            p:SetPoint("TOP", UIParent, "TOP", 0, y)
            y = y - p:GetHeight() - 6
        end
    end
end

local function getPopup()
    for _, p in ipairs(popups) do
        if not p:IsShown() then return p end
    end
    local p = CreateFrame("Frame", nil, UIParent, "BasicFrameTemplateWithInset")
    p:SetSize(360, 96)
    p:SetFrameStrata("DIALOG")
    p.lcfNoKeepCorner = true          -- popups are placed by layoutPopups
    makeScalable(p, "popup")
    p.title = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.title:SetPoint("TOP", 0, -5)
    p.item = makeItemCell(p, 320)
    p.item:SetPoint("TOPLEFT", 14, -30)
    local x = 12
    p.buttons = {}
    for _, key in ipairs({ "need", "off", "xmog", "pass" }) do
        local b = makeButton(p, LCF.RESPONSES[key].text, 80, 22)
        b:SetPoint("BOTTOMLEFT", x, 10)
        b:SetScript("OnClick", function()
            LCF:Respond(p.sessionID, key)
            p:Hide()
            layoutPopups()
        end)
        x = x + 84
        p.buttons[key] = b
    end
    p.CloseButton:HookScript("OnClick", function() layoutPopups() end)
    popups[#popups + 1] = p
    return p
end

function LCF:ShowRollPopup(s)
    local p = getPopup()
    p.sessionID = s.id
    p.title:SetText("Roll - started by " .. (s.by or "?"))
    p.item:SetItem(s.itemID, s.link, nil)
    p:Show()
    layoutPopups()
    if PlaySound and SOUNDKIT and SOUNDKIT.READY_CHECK then PlaySound(SOUNDKIT.READY_CHECK) end
end

function LCF:HideRollPopup(sessionID)
    for _, p in ipairs(popups) do
        if p.sessionID == sessionID then p:Hide() end
    end
    layoutPopups()
end

-- ========================================================= council window ===

local council = makeWindow("LootCouncilForeverCouncil", "Loot Council - rolls", 900, 260)
makeScalable(council, "council")
council:ClearAllPoints()
council:SetPoint("CENTER", 0, 60)

council:HookScript("OnHide", function() if council.pulse then council.pulse:Stop() end end)

council.prevBtn = makeButton(council, "<", 26, 22)
council.prevBtn:SetPoint("TOPLEFT", 12, -30)
council.nextBtn = makeButton(council, ">", 26, 22)
council.nextBtn:SetPoint("LEFT", council.prevBtn, "RIGHT", 2, 0)
council.item = makeItemCell(council, 360)
council.item:SetPoint("LEFT", council.nextBtn, "RIGHT", 10, 0)
-- pulsing orange glow + tag when the item is marked Loot Council
council.glow = council.item:CreateTexture(nil, "OVERLAY")
council.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
council.glow:SetBlendMode("ADD")
council.glow:SetVertexColor(1, 0.5, 0)
council.glow:SetSize(52, 52)
council.glow:SetPoint("CENTER", council.item.icon, "CENTER")
council.glow:Hide()
council.pulse = council.glow:CreateAnimationGroup()
council.pulse:SetLooping("BOUNCE")
local fade = council.pulse:CreateAnimation("Alpha")
fade:SetFromAlpha(1)
fade:SetToAlpha(0.25)
fade:SetDuration(0.8)
council.lcTag = council:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
council.lcTag:SetPoint("LEFT", council.item.text, "LEFT", 0, 0)
council.lcTag:SetText("|cffff8000LOOT COUNCIL|r")
council.lcTag:Hide()

council.state = council:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
council.state:SetPoint("TOPRIGHT", -16, -36)


local cScroll, cContent = makeScroll(council, 10, -76, 860, 3 * ROW_H)
council.best = council:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
council.best:SetPoint("TOPLEFT", cScroll, "BOTTOMLEFT", 4, -6)
council.best:SetPoint("RIGHT", council, "RIGHT", -16, 0)
council.best:SetJustifyH("LEFT")
council.best:SetWordWrap(false)

-- column layout shared by the titles and the rows: x, width, alignment
local CCOL = {   -- x is worked out by layoutCouncil (columns sit next to each other)
    name  = { 4, 124, "LEFT",   "Player" },
    today = { 0, 40,  "CENTER", "Today" },
    hist  = { 0, 40,  "CENTER", "Hist" },
    resp  = { 0, 62,  "LEFT",   "Answer" },
    roll  = { 0, 36,  "CENTER", "Roll" },
    votes = { 0, 42,  "CENTER", "Votes" },
    eq1   = { 0, 130, "LEFT",   "Equipped" },
    eq2   = { 0, 130, "LEFT",   "" },
    bis   = { 0, 130, "LEFT",   "BiS" },
    stats = { 0, 190, "LEFT",   "Stat change if equipped" },
}
local CCOL_ORDER = { "name", "today", "hist", "resp", "roll", "votes", "eq1", "eq2", "bis", "stats" }
local AWARD_W = 62
do
    local x = 4
    for _, key in ipairs(CCOL_ORDER) do CCOL[key][1] = x; x = x + CCOL[key][2] + 4 end
end
-- column titles; Today / Hist / Answer / Roll can be clicked to sort
council.sortTitles = {}
local SORTABLE = { today = true, hist = true, resp = true, votes = true }
for _, key in ipairs({ "name", "today", "hist", "resp", "roll", "votes", "eq1", "bis", "stats" }) do
    local c = CCOL[key]
    local holder = council
    if SORTABLE[key] then
        holder = CreateFrame("Button", nil, council)
        holder:SetSize(c[2] + 10, 16)
        holder:SetPoint("BOTTOMLEFT", cScroll, "TOPLEFT", c[1] - 5, 2)
        holder:SetScript("OnClick", function()
            local cur = LCF.db.rollSort or { key = "resp", desc = false }
            if cur.key == key then
                cur.desc = not cur.desc
            else
                cur = { key = key, desc = (key ~= "resp") }   -- parses/votes: highest first
            end
            LCF.db.rollSort = cur
            LCF:RefreshCouncil()
        end)
        holder:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText("Click to sort by " .. c[4])
            GameTooltip:Show()
        end)
        holder:SetScript("OnLeave", hideTip)
    end
    local t = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if holder == council then
        t:SetPoint("BOTTOMLEFT", cScroll, "TOPLEFT", c[1], 4)
        t:SetWidth(key == "eq1" and 260 or c[2])
        t:SetJustifyH(c[3])
    else
        t:SetAllPoints()
        t:SetJustifyH(c[3] == "LEFT" and "LEFT" or "CENTER")
        if c[3] == "LEFT" then t:SetPoint("LEFT", 5, 0) end
    end
    t:SetText(c[4])
    council.sortTitles[key] = { fs = t, title = c[4], holder = holder }
end

-- MS first, then Upgrade, then OS, then the rest
local ANSWER_RANK = { MS = 1, MAINSPEC = 1, NEED = 1, UPGRADE = 2, OS = 3, OFFSPEC = 3, ["OFF-SPEC"] = 3,
                      TMOG = 4, TRANSMOG = 4, XMOG = 4, PASS = 9 }
local function answerRank(r)
    local text = r.resp and LCF.RESPONSES[r.resp] and LCF.RESPONSES[r.resp].text or r.resp or ""
    return ANSWER_RANK[tostring(text):upper():gsub("%s+", "")] or (5 + (r.prio or 0) / 100)
end

local function placeCol(parent, region, key)
    local c = CCOL[key]
    region:ClearAllPoints()
    region:SetPoint("LEFT", parent, "LEFT", c[1], 0)
    region:SetWidth(c[2])
    if region.SetJustifyH then region:SetJustifyH(c[3]) end
end

council.allRolls = CreateFrame("CheckButton", nil, council, "UICheckButtonTemplate")
council.allRolls:SetPoint("BOTTOMLEFT", 10, 8)
council.allRolls.label = council.allRolls:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
council.allRolls.label:SetPoint("LEFT", council.allRolls, "RIGHT", 2, 0)
council.allRolls.label:SetText("Only open this window for Gargul rolls on Loot Council items")
council.allRolls:SetScript("OnShow", function(self) self:SetChecked(LCF.db and LCF.db.gargulOnlyLC) end)
council.allRolls:SetScript("OnClick", function(self)
    LCF.db.gargulOnlyLC = self:GetChecked() and true or nil
    if main.onlyLC then main.onlyLC:SetChecked(LCF.db.gargulOnlyLC) end
end)
local cRows = {}

local function getCouncilRow(i)
    local r = cRows[i]
    if r then return r end
    r = CreateFrame("Frame", nil, cContent)
    r:SetSize(860, ROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    for _, key in ipairs({ "name", "today", "hist", "resp", "roll", "bis" }) do
        r[key] = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r[key]:SetWordWrap(false)
        placeCol(r, r[key], key)
    end
    -- votes: count, hover shows who voted
    r.votes = CreateFrame("Button", nil, r)
    r.votes:SetHeight(ROW_H)
    placeCol(r, r.votes, "votes")
    r.votes.text = r.votes:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    r.votes.text:SetAllPoints()
    r.votes:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    r.votes:SetScript("OnClick", function() LCF:CastVote(council.sessionID, r.player) end)
    r.votes:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Click to vote for " .. (r.player or "this player"))
        GameTooltip:AddLine("Click again to take your vote back", 0.8, 0.8, 0.8)
        if self.voters and #self.voters > 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Votes:", 1, 0.82, 0)
            for _, v in ipairs(self.voters) do GameTooltip:AddLine(v, 1, 1, 1) end
        end
        GameTooltip:Show()
    end)
    r.votes:SetScript("OnLeave", hideTip)
    r.lead = r:CreateTexture(nil, "BACKGROUND", nil, 1)
    r.lead:SetAllPoints()
    r.lead:SetColorTexture(1, 0.82, 0, 0.12)
    r.lead:Hide()
    r.eq1 = makeItemCell(r, CCOL.eq1[2])
    placeCol(r, r.eq1, "eq1")
    r.eq2 = makeItemCell(r, CCOL.eq2[2])
    placeCol(r, r.eq2, "eq2")
    -- stat change if they equip the item (hover: the full list)
    r.stats = CreateFrame("Button", nil, r)
    r.stats:SetHeight(ROW_H)
    placeCol(r, r.stats, "stats")
    r.stats.text = r.stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.stats.text:SetAllPoints()
    r.stats.text:SetJustifyH("LEFT")
    r.stats.text:SetWordWrap(false)
    r.stats:SetScript("OnEnter", function(self)
        if not self.list then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("If " .. (r.player or "they") .. " equips it")
        if self.note then GameTooltip:AddLine(self.note, 0.7, 0.7, 0.7, true) end
        if #self.list == 0 then GameTooltip:AddLine("No stat changes", 1, 1, 1) end
        for _, st in ipairs(self.list) do
            local p = self.parts and self.parts[st.key]
            local pts = (p and math.abs(p) >= 0.05) and (("  |cff999999(%s%.1f)|r"):format(p > 0 and "+" or "", p)) or
                (self.parts and "  |cff555555(not counted)|r" or "")
            GameTooltip:AddDoubleLine(st.name, LCF.FormatStatDelta(st.delta) .. "|r" .. pts, 1, 1, 1)
        end
        if self.score then
            GameTooltip:AddLine(" ")
            GameTooltip:AddDoubleLine(("Upgrade score (%s, offensive stats only)"):format(self.kind or "?"),
                ("%s%.1f"):format(self.score >= 0 and "|cff40ff40+" or "|cffff4040", self.score), 1, 0.82, 0)
        end
        GameTooltip:Show()
    end)
    r.stats:SetScript("OnLeave", hideTip)
    r.award = makeButton(r, "Award", 56, 20)
    r.award:SetPoint("RIGHT", -2, 0)
    r.award:SetScript("OnClick", function() LCF:Award(council.sessionID, r.player) end)
    cRows[i] = r
    return r
end

local function classColorName(name)
    local _, class = UnitClass(name)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c and c.colorStr then return ("|c%s%s|r"):format(c.colorStr, name) end
    return name
end

local function setEquipped(cell, istr)
    if not istr then cell:Hide() return end
    local _, link = LCF.GetItemInfo(istr)
    cell:SetItem(LCF.ItemID(istr), link or istr, nil)
    if not link then cell.text:SetText("|cff999999loading...|r") end
    cell.link = link or istr
    cell:Show()
end


-- size the roll window to what it shows: the second "Equipped" column only when someone
-- wears two items for that slot (rings, trinkets, weapons); height grows with the rollers
local COUNCIL_MAX_ROWS = 12
local function layoutCouncil(showEq2, nRows)
    local x = 4
    for _, key in ipairs(CCOL_ORDER) do
        if key ~= "eq2" or showEq2 then
            CCOL[key][1] = x
            x = x + CCOL[key][2] + 4
        end
    end
    local rowW = x + AWARD_W
    for key, t in pairs(council.sortTitles) do
        local c = CCOL[key]
        if t.holder ~= council then
            t.holder:ClearAllPoints()
            t.holder:SetPoint("BOTTOMLEFT", cScroll, "TOPLEFT", c[1] - 5, 2)
        else
            t.fs:ClearAllPoints()
            t.fs:SetPoint("BOTTOMLEFT", cScroll, "TOPLEFT", c[1], 4)
            if key == "eq1" then t.fs:SetWidth(showEq2 and (c[2] * 2 + 4) or c[2]) end
        end
    end
    for _, r in ipairs(cRows) do
        r:SetWidth(rowW)
        for _, key in ipairs(CCOL_ORDER) do
            if r[key] then placeCol(r, r[key], key) end
        end
        if not showEq2 then r.eq2:Hide() end
    end
    local rows = math.max(3, math.min(COUNCIL_MAX_ROWS, nRows or 0))
    local minW = math.max(560, rowW + 44)
    local w, h = minW, 76 + rows * ROW_H + 60
    local s = savedSize("council")              -- your size (edges), if you set one
    if s then
        w = math.max(minW, s[1])
        h = math.max(76 + 3 * ROW_H + 60, s[2])
    end
    council.lcfMinW, council.lcfMinH = minW, 76 + 3 * ROW_H + 60
    if council.lcfBounds then council.lcfBounds() end
    council.lcfRowW = rowW
    council:SetSize(w, h)
    -- extra width goes to the Stat change column
    local extra = w - minW
    if extra > 0 then
        for _, r in ipairs(cRows) do
            r:SetWidth(rowW + extra)
            r.stats:SetWidth(CCOL.stats[2] + extra)
            if r.award then
                r.award:ClearAllPoints()
                r.award:SetPoint("RIGHT", r, "RIGHT", -2, 0)
            end
        end
        rowW = rowW + extra
    end
    cScroll:SetSize(rowW, h - 76 - 60)
    cContent:SetWidth(rowW)
end

makeEdgeResizable(council, "council", 560, 76 + 3 * ROW_H + 60, function(f, done)
    if not done then
        cScroll:SetHeight(math.max(3 * ROW_H, (f:GetHeight() or 0) - 76 - 60))   -- live while dragging
        return
    end
    f.lcfReset = nil
    LCF:RefreshCouncil()
end)

function LCF:RefreshCouncil()
    if not council:IsShown() then return end
    local s = self.sessions[council.sessionID]
    if not s then return end
    council.item:SetItem(s.itemID, s.link, nil)
    if self:IsLC(s.itemID) then
        council.glow:Show()
        -- right after the item name
        council.lcTag:ClearAllPoints()
        council.lcTag:SetPoint("LEFT", council.item.text, "LEFT", (council.item.text:GetStringWidth() or 0) + 10, 0)
        council.lcTag:Show()
        if not council.pulse:IsPlaying() then council.pulse:Play() end
    else
        council.pulse:Stop()
        council.glow:Hide()
        council.lcTag:Hide()
    end
    local stateText = (s.awardedTo and ("|cff40ff40Awarded to " .. s.awardedTo .. "|r")
        or (s.gargul and (s.closed and "|cffaaaaaaGargul roll ended|r" or "|cff40ff40Gargul roll running|r"))
        or ("%d answers"):format((function() local n = 0 for _ in pairs(s.responses) do n = n + 1 end return n end)()))

    do
        local best, bestN, tie = nil, 0, false
        for name, t in pairs(self:VoteTally(s)) do
            if t[1] > bestN then best, bestN, tie = name, t[1], false
            elseif t[1] == bestN then tie = true end
        end
        if best and not s.awardedTo then
            stateText = stateText .. "   |cffffd100Votes: " ..
                (tie and ("tie at %d"):format(bestN) or ("%s leads with %d"):format(best, bestN)) .. "|r"
        end
    end
    council.state:SetText(stateText)
    local canAward = self:IsCouncil("player") and not s.awardedTo and not s.gargul
    local raid = (self.db.items[s.itemID] and self.db.items[s.itemID].raid) or self:CurrentRaid()
    local tally = self:VoteTally(s)
    local topVotes = 0
    for _, t in pairs(tally) do if t[1] > topVotes then topVotes = t[1] end end
    local list = {}
    for name, r in pairs(s.responses) do
        local today, hist = LCF:ParseFor(name, raid)
        local t = tally[name]
        list[#list + 1] = { name = name, r = r, today = today, hist = hist, rank = answerRank(r),
                            votes = t and t[1] or 0, voters = t and t[2] or {} }
    end

    local sort = self.db.rollSort or { key = "resp", desc = false }
    if sort.key == "roll" then sort = { key = "resp", desc = false }; self.db.rollSort = sort end
    local function byAnswer(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if (a.r.roll or 0) ~= (b.r.roll or 0) then return (a.r.roll or 0) > (b.r.roll or 0) end
        return a.name < b.name
    end
    table.sort(list, function(a, b)
        local va, vb
        if sort.key == "today" then va, vb = a.today, b.today
        elseif sort.key == "hist" then va, vb = a.hist, b.hist
        elseif sort.key == "votes" then va, vb = a.votes, b.votes
        else
            if sort.desc then return byAnswer(b, a) end
            return byAnswer(a, b)
        end
        if va == vb then return byAnswer(a, b) end
        if va == nil then return false end          -- players without a number go last
        if vb == nil then return true end
        if sort.desc then return va > vb end
        return va < vb
    end)
    for key, t in pairs(council.sortTitles) do
        if key == sort.key then
            t.fs:SetText("|cffff8000" .. t.title .. (sort.desc and " v" or " ^") .. "|r")
        else
            t.fs:SetText(t.title)
        end
    end
    for i, e in ipairs(list) do
        local row = getCouncilRow(i)
        row.player = e.name
        local resp = LCF.RESPONSES[e.r.resp]
        row.name:SetText(LCF:RoleIcon(e.name) .. classColorName(e.name))
        -- is this item best in slot for one of the roller's class specs?
        local class = e.r.class or select(2, UnitClass(e.name))
        local specs, _, mismatch = LCF:LikelyBisSpecs(s.itemID, s.link, class, e.name)
        if #specs == 0 then
            row.bis:SetText("|cff666666-|r")
        elseif mismatch then
            row.bis:SetText(("|cff999999%s (%s)|r"):format(table.concat(specs, ", "), mismatch))
        else
            row.bis:SetText("|cff00ff96BiS:|r " .. table.concat(specs, ", "))
        end
        if LCF:HasGot(e.name, s.itemID) then
            row.bis:SetText("|cffff8000Already has it|r  |cff777777" .. (row.bis:GetText() or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "|r")
        end
        row.today:SetText(LCF.FormatParse(e.today))
        row.hist:SetText(LCF.FormatParse(e.hist))
        row.resp:SetText(resp and ("|c%s%s|r"):format(resp.color, resp.text) or (e.r.resp or ""))
        row.roll:SetText(e.r.roll and tostring(e.r.roll) or "-")
        row.votes.voters = e.voters
        local leading = e.votes > 0 and e.votes == topVotes
        local me = LCF.ShortName(UnitName("player"))
        local mineHere = s.votes and s.votes[me] == e.name
        row.votes.text:SetText((e.votes == 0 and "|cff666666-|r"
            or (leading and ("|cffffd100%d|r"):format(e.votes) or tostring(e.votes)))
            .. (mineHere and " |cff00ff00*|r" or ""))
        row.lead:SetShown(leading)
        setEquipped(row.eq1, e.r.eq and e.r.eq[1])
        setEquipped(row.eq2, e.r.eq and e.r.eq[2])
        if not (e.r.eq and e.r.eq[1]) then
            row.eq1:SetItem(nil, nil, (s.gargul and e.r.eq == nil) and "|cff999999waiting for gear...|r" or "|cff999999nothing / token|r")
            row.eq1.icon:SetTexture(nil)
            row.eq1:Show()
        end
        -- what they gain / lose with it
        -- a tier token has no stats: compare the piece it gives this player's class / spec
        local newLink = s.link or ("item:" .. s.itemID)
        local pieceNote
        local cls = class and class:upper():gsub("%s+", "")
        local pieceID, pieceSpec = LCF:TierPieceFor(s.itemID, cls, e.name, e.r.eq)
        local list, why
        if pieceID then
            newLink = "item:" .. pieceID
            pieceNote = ("Compared as the tier piece %s (%s)."):format(
                LCF.GetItemInfo(pieceID) or ("item " .. pieceID), pieceSpec)
            list, why = LCF:StatChange(newLink, e.r.eq)
        elseif pieceSpec == "loading" then
            list, why = nil, "loading"
        else
            list, why = LCF:StatChange(newLink, e.r.eq)
        end
        row.stats.list = list
        local score, kind, parts
        if list then score, kind, parts = LCF:UpgradeScore(list, class and class:upper():gsub("%s+", ""), e.name, s.itemID) end
        e.score = (e.r.resp ~= "pass") and score or nil
        row.stats.score, row.stats.kind, row.stats.parts = score, kind, parts
        row.stats.note = pieceNote or (why == "empty") and "Compared with an empty slot." or
            ((select(4, LCF.GetItemInfoInstant(s.itemID)) == "INVTYPE_2HWEAPON") and "Compared with main hand + off hand."
             or (e.r.eq and #e.r.eq >= 2) and "Compared with the weaker of the two they wear." or nil)
        if not list then
            row.stats.text:SetText(why == "loading" and "|cff999999loading...|r" or "")
        elseif #list == 0 then
            row.stats.text:SetText("|cff999999no change|r")
        else
            local parts = {}
            for _, st in ipairs(list) do parts[#parts + 1] = LCF.FormatStatDelta(st.delta) .. " " .. st.short .. "|r" end
            row.stats.text:SetText(table.concat(parts, "  "))
        end
        row.award:SetShown(canAward and e.r.resp ~= "pass")
        row:Show()
    end
    for i = #list + 1, #cRows do cRows[i]:Hide() end
    cContent:SetHeight(math.max(1, #list * ROW_H))
    local showEq2 = false
    for _, e in ipairs(list) do if e.r.eq and e.r.eq[2] then showEq2 = true end end
    layoutCouncil(showEq2, #list)

    -- who gets the most out of it (rough score from the stat change, see the Stat change column)
    local ups = {}
    for _, e in ipairs(list) do
        if e.score and e.score > 0.5 then ups[#ups + 1] = e end
    end
    table.sort(ups, function(a, b) return a.score > b.score end)
    if #ups == 0 then
        council.best:SetText(#list > 0 and "|cff999999Biggest upgrade: nobody gains stats from it (or still loading)|r" or "")
    else
        local parts = {}
        for i = 1, math.min(3, #ups) do
            parts[#parts + 1] = ("%d. %s |cff40ff40(+%d)|r"):format(i, classColorName(ups[i].name), math.floor(ups[i].score + 0.5))
        end
        council.best:SetText("|cffffd100Biggest upgrade:|r  " .. table.concat(parts, "   ")
            .. "   |cff777777(rough score from the stat change)|r")
    end

    local idx
    for i, id in ipairs(self.sessionOrder) do if id == council.sessionID then idx = i end end
    council.prevBtn:SetEnabled(idx and idx < #self.sessionOrder)
    council.nextBtn:SetEnabled(idx and idx > 1)
end

local function step(dir)
    for i, id in ipairs(LCF.sessionOrder) do
        if id == council.sessionID then
            local nid = LCF.sessionOrder[i + dir]
            if nid then council.sessionID = nid; LCF:RefreshCouncil() end
            return
        end
    end
end
council.prevBtn:SetScript("OnClick", function() step(1) end)   -- older
council.nextBtn:SetScript("OnClick", function() step(-1) end)  -- newer

function LCF:CouncilSessionID()
    return council:IsShown() and council.sessionID or nil
end

function LCF:ShowCouncil(sessionID)
    sessionID = sessionID or self.sessionOrder[1]
    if not sessionID then self:Print("No rolls yet.") return end
    council.sessionID = sessionID
    council:Show()
    self:RefreshCouncil()
    self:RefreshUI()
end
