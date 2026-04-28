WVDebugData = WVDebugData or {}
WVDebugLog = WVDebugLog or {}

-- Session tracking: find highest existing session, increment for this session
local currentSession = 0
for _, entry in ipairs(WVDebugLog) do
    if entry.session and entry.session > currentSession then
        currentSession = entry.session
    end
end
currentSession = currentSession + 1

-- Prune entries older than 3 sessions
local keepFrom = currentSession - 3
local pruned = 0
if keepFrom > 0 then
    local kept = {}
    for _, entry in ipairs(WVDebugLog) do
        if entry.session and entry.session >= keepFrom then
            tinsert(kept, entry)
        else
            pruned = pruned + 1
        end
    end
    WVDebugLog = kept
end

local logIndex = #WVDebugLog

local function logEntry(entry)
    logIndex = logIndex + 1
    entry.index = logIndex
    entry.session = currentSession
    entry.time = date("%Y-%m-%d %H:%M:%S")
    tinsert(WVDebugLog, entry)
    return logIndex
end

if pruned > 0 then
    print("WVDebug: Session " .. currentSession .. ", pruned " .. pruned .. " old entries.")
else
    print("WVDebug: Session " .. currentSession)
end

local function safeCall(frame, method, ...)
    if not frame[method] then return end
    local ok, r1, r2 = pcall(frame[method], frame, ...)
    if ok then return r1, r2 end
end

local function flattenTable(t, depth)
    if type(t) ~= "table" or depth <= 0 then return tostring(t) end
    local flat = {}
    for k, v in pairs(t) do
        if type(v) == "function" or type(v) == "userdata" then
            flat[tostring(k)] = type(v)
        elseif type(v) == "table" then
            flat[tostring(k)] = flattenTable(v, depth - 1)
        else
            flat[tostring(k)] = tostring(v)
        end
    end
    return flat
end

local idResolvers = {
    { field = "resultID", resolve = function(id)
        if not C_LFGList or not C_LFGList.GetSearchResultInfo then return nil end
        return C_LFGList.GetSearchResultInfo(tonumber(id) or id)
    end },
    { field = "activityIDs", resolve = function(ids)
        if type(ids) ~= "table" or not C_LFGList or not C_LFGList.GetActivityInfoTable then return nil end
        local results = {}
        for i, id in pairs(ids) do
            local ok, info = pcall(C_LFGList.GetActivityInfoTable, tonumber(id) or id)
            if ok and info then results[tostring(i)] = flattenTable(info, 2) end
        end
        return next(results) and results or nil
    end },
    { field = "activityID", resolve = function(id)
        if not C_LFGList or not C_LFGList.GetActivityInfoTable then return nil end
        return C_LFGList.GetActivityInfoTable(tonumber(id) or id)
    end },
    { field = "spellID", resolve = function(id)
        if not GetSpellInfo then return nil end
        local name, _, icon, castTime, minRange, maxRange = GetSpellInfo(tonumber(id) or id)
        if name then return { name = name, castTime = castTime } end
    end },
    { field = "itemID", resolve = function(id)
        if not GetItemInfo then return nil end
        local name, link, quality, ilvl, reqLevel, class, subclass = GetItemInfo(tonumber(id) or id)
        if name then return { name = name, quality = quality, itemLevel = ilvl, requiredLevel = reqLevel, class = class, subclass = subclass } end
    end },
    { field = "questID", resolve = function(id)
        if not C_QuestLog or not C_QuestLog.GetQuestInfo then return nil end
        return C_QuestLog.GetQuestInfo(tonumber(id) or id)
    end },
}

local function resolveIDs(rawData, depth)
    depth = depth or 1
    if type(rawData) ~= "table" or depth > 2 then return nil end
    local resolved = {}
    for _, resolver in ipairs(idResolvers) do
        local value = rawData[resolver.field]
        if value ~= nil then
            local ok, result = pcall(resolver.resolve, value)
            if ok and result then
                if type(result) == "table" then
                    local flat = flattenTable(result, 2)
                    local nested = resolveIDs(result, depth + 1)
                    if nested then flat._resolved = nested end
                    resolved[resolver.field] = flat
                else
                    resolved[resolver.field] = tostring(result)
                end
            end
        end
    end
    if next(resolved) then return resolved end
    return nil
end

local function inspectExtra(frame)
    local extra = {}

    local checked = safeCall(frame, "GetChecked")
    if checked ~= nil then extra.checked = checked end

    local enabled = safeCall(frame, "IsEnabled")
    if enabled == false then extra.enabled = false end

    local value = safeCall(frame, "GetValue")
    if value then
        extra.value = value
        local min, max = safeCall(frame, "GetMinMaxValues")
        if min then extra.minValue = min; extra.maxValue = max end
    end

    local elemData = safeCall(frame, "GetElementData")
    if elemData then
        extra.elementData = flattenTable(elemData, 2)
        local resolved = resolveIDs(elemData)
        if resolved then extra.elementDataResolved = resolved end
    end

    local dp = safeCall(frame, "GetDataProvider")
    if dp and type(dp) == "table" then
        local dpInfo = {}
        local ok, size = pcall(function() return dp:GetSize() end)
        if ok and size then
            dpInfo.size = size
            if size > 0 and dp.Find then
                local ok2, entry = pcall(dp.Find, dp, 1)
                if ok2 and entry then
                    dpInfo.sampleEntry = flattenTable(entry, 2)
                    local resolved = resolveIDs(entry)
                    if resolved then dpInfo.sampleEntryResolved = resolved end
                end
            end
        end
        if next(dpInfo) then extra.dataProvider = dpInfo end
    end

    if next(extra) == nil then return nil end
    return extra
end

local function inspectChildren(frame, depth, maxDepth)
    if not frame or depth > maxDepth then return nil end
    local result = {}
    local ok, children = pcall(function() return { frame:GetChildren() } end)
    if not ok then return nil end
    for i, child in ipairs(children) do
        local cOk, info = pcall(function()
            return {
                name = child:GetName() or "unnamed",
                type = child:GetObjectType(),
                shown = child:IsShown(),
                id = child.GetID and child:GetID() or nil,
            }
        end)
        if not cOk then
            info = { name = "forbidden", type = "unknown", shown = false }
        end
        if child.GetText then
            local tOk, txt = pcall(child.GetText, child)
            if tOk and txt then info.text = txt end
        end
        local rOk, regions = pcall(function() return { child:GetRegions() } end)
        local texts = {}
        if rOk and regions then
            for _, r in ipairs(regions) do
                if r.GetText then
                    local rtOk, rt = pcall(r.GetText, r)
                    if rtOk and rt then tinsert(texts, rt) end
                end
            end
        end
        if #texts > 0 then
            info.regionTexts = texts
        end
        info.extra = inspectExtra(child)
        info.children = inspectChildren(child, depth + 1, maxDepth)
        tinsert(result, info)
    end
    if #result == 0 then return nil end
    return result
end

local function inspectFrame(frame)
    local name = frame:GetName() or "unnamed"
    return {
        name = name,
        type = frame:GetObjectType(),
        shown = frame:IsShown(),
        id = frame.GetID and frame:GetID() or nil,
        text = frame.GetText and frame:GetText() or nil,
        children = inspectChildren(frame, 1, 4),
    }
end

local knownFrames = {
    "TradeFrame",
    "MerchantFrame",
    "GossipFrame",
    "QuestFrame",
    "QuestLogFrame",
    "QuestLogDetailFrame",
    "ClassTrainerFrame",
    "TaxiFrame",
    "ItemSocketingFrame",
    "ItemTextFrame",
    "LootFrame",
    "CharacterFrame",
    "SpellBookFrame",
    "TalentFrame",
    "PlayerTalentFrame",
    "PaperDollFrame",
    "ReputationFrame",
    "SkillFrame",
    "HonorFrame",
    "PVPFrame",
    "TokenFrame",
    "FriendsFrame",
    "GuildFrame",
    "WhoFrame",
    "RaidFrame",
    "LFGParentFrame",
    "LFDParentFrame",
    "MailFrame",
    "InboxFrame",
    "OpenMailFrame",
    "SendMailFrame",
    "AuctionFrame",
    "AuctionHouseFrame",
    "TradeSkillFrame",
    "CollectionsJournal",
    "PetJournalParent",
    "MountJournal",
    "GearManagerDialog",
    "MacroFrame",
    "BankFrame",
    "GuildBankFrame",
    "WorldMapFrame",
    "GameMenuFrame",
    "InterfaceOptionsFrame",
    "VideoOptionsFrame",
    "KeyBindingFrame",
    "StaticPopup1",
    "StaticPopup2",
    "StaticPopup3",
    "StaticPopup4",
    "RolePollPopup",
    "LFDRoleCheckPopup",
    "ReadyCheckFrame",
    "LFGDungeonReadyDialog",
    "DressUpFrame",
    "InspectFrame",
    "AddonList",
    "HelpFrame",
    "CinematicFrame",
    "BarberShopFrame",
    "VoidStorageFrame",
    "TransmogrifyFrame",
}

-- /wdframes -- scan all known open windows plus unknown visible top-level frames
SLASH_WDFRAMES1 = "/wdframes"
SlashCmdList["WDFRAMES"] = function(msg)
    local data = {
        windows = {},
        unknownVisible = {},
    }

    for _, name in ipairs(knownFrames) do
        local frame = _G[name]
        if frame and frame.IsShown and frame:IsShown() and frame.IsVisible and frame:IsVisible() then
            data.windows[name] = inspectFrame(frame)
        end
    end

    -- Catch-all: visible named top-level frames not in knownFrames
    -- Uses pcall per child because UIParent can contain forbidden frames
    if UIParent then
        local children = { UIParent:GetChildren() }
        for _, child in ipairs(children) do
            local childOk, childName = pcall(function() return child:GetName() end)
            local childShown = childOk and childName and pcall(function() return child:IsShown() and child:IsVisible() end)
            if childOk and childName and childShown then
                if not data.windows[childName]
                    and childName ~= "UIParent"
                    and not strmatch(childName, "^Chat")
                    and not strmatch(childName, "^Tooltip")
                    and not strmatch(childName, "^GameTooltip")
                    and not strmatch(childName, "^Minimap")
                    and not strmatch(childName, "^BuffFrame")
                    and not strmatch(childName, "^ActionBar")
                    and not strmatch(childName, "^MainMenu")
                    and not strmatch(childName, "^PlayerFrame")
                    and not strmatch(childName, "^TargetFrame")
                    and not strmatch(childName, "^PartyMember")
                    and not strmatch(childName, "^CompactRaid")
                    and not strmatch(childName, "^NamePlate")
                    and not strmatch(childName, "^WorldFrame")
                    and not strmatch(childName, "^ObjectiveTracker")
                    and not strmatch(childName, "^QuestWatchFrame")
                    and not strmatch(childName, "^CastingBar")
                    and not strmatch(childName, "^UIError")
                    and not strmatch(childName, "^MultiBar")
                then
                    tinsert(data.unknownVisible, inspectFrame(child))
                end
            end
        end
    end

    local count = 0
    for _ in pairs(data.windows) do count = count + 1 end
    count = count + #data.unknownVisible

    WVDebugData = data
    local id = logEntry({ command = "wdframes", data = data })
    print("WVDebug #" .. id .. ": Captured " .. count .. " open window(s). /reload or exit to save.")
end

-- /wdframe <FrameName> -- inspect a specific frame by name
SLASH_WDFRAME1 = "/wdframe"
SlashCmdList["WDFRAME"] = function(msg)
    local name = strtrim(msg or "")
    if name == "" then
        print("WVDebug: Usage: /wdframe FrameName")
        return
    end

    local frame = _G[name]
    if not frame then
        local entry = { error = "Frame not found: " .. name }
        WVDebugData = entry
        local id = logEntry({ command = "wdframe", target = name, data = entry })
        print("WVDebug #" .. id .. ": Frame not found: " .. name .. ". /reload or exit to save.")
        return
    end

    if not frame.GetObjectType then
        local entry = { error = name .. " exists but is not a frame (type: " .. type(frame) .. ")" }
        WVDebugData = entry
        local id = logEntry({ command = "wdframe", target = name, data = entry })
        print("WVDebug #" .. id .. ": " .. name .. " is not a frame. /reload or exit to save.")
        return
    end

    local entry = {
        target = name,
        frame = inspectFrame(frame),
    }
    WVDebugData = entry
    local id = logEntry({ command = "wdframe", target = name, data = entry })
    print("WVDebug #" .. id .. ": Captured " .. name .. ". /reload or exit to save.")
end

-- /wdeval <expression> -- evaluate a Lua expression and save the result
SLASH_WDEVAL1 = "/wdeval"
SlashCmdList["WDEVAL"] = function(msg)
    local expr = strtrim(msg or "")
    if expr == "" then
        print("WVDebug: Usage: /wdeval <expression>")
        return
    end

    local fn, err = loadstring("return " .. expr)
    if not fn then
        local entry = { expression = expr, error = "Parse error: " .. tostring(err) }
        WVDebugData = entry
        local id = logEntry({ command = "wdeval", data = entry })
        print("WVDebug #" .. id .. ": Parse error. /reload or exit to save.")
        return
    end

    local ok, result = pcall(fn)
    if not ok then
        local entry = { expression = expr, error = "Runtime error: " .. tostring(result) }
        WVDebugData = entry
        local id = logEntry({ command = "wdeval", data = entry })
        print("WVDebug #" .. id .. ": Runtime error. /reload or exit to save.")
        return
    end

    local entry
    if type(result) == "table" then
        entry = { expression = expr, result = flattenTable(result, 3) }
    else
        entry = { expression = expr, result = tostring(result) }
    end
    WVDebugData = entry
    local id = logEntry({ command = "wdeval", data = entry })
    print("WVDebug #" .. id .. ": Dumped result. /reload or exit to save.")
end

-- /wdwindows -- capture WowVision's rendered element tree for all open windows
local function inspectElement(element, depth, maxDepth)
    if not element or depth > maxDepth then return nil end

    local node = {}

    local ok, typeKey = pcall(function() return element.typeKey end)
    if ok and typeKey then node.type = typeKey end

    local ok2, label = pcall(function() return element:getLabel() end)
    if ok2 and label and label ~= "" then node.label = label end

    local ok3, focusStr = pcall(function() return element:getFocusString() end)
    if ok3 and focusStr and focusStr ~= "" then node.focusString = focusStr end

    local ok4, typeStr = pcall(function() return element:getTypeString() end)
    if ok4 and typeStr and typeStr ~= "" then node.typeString = typeStr end

    local ok5, extras = pcall(function() return element:getExtrasString() end)
    if ok5 and extras and extras ~= "" then node.extras = extras end

    local ok6, focused = pcall(function() return element._focused end)
    if ok6 and focused then node.focused = true end

    local ok7, announce = pcall(function() return element.shouldAnnounce end)
    if ok7 and announce == false then node.shouldAnnounce = false end

    local ok8, dir = pcall(function() return element.direction end)
    if ok8 and dir then node.direction = dir end

    -- Proxy frame info
    local ok9, frame = pcall(function() return element.frame end)
    if ok9 and frame then
        local okN, fn = pcall(function() return element.frameName end)
        if okN and fn then node.frameName = fn end

        local okS, shown = pcall(function() return frame:IsShown() end)
        if okS then node.frameShown = shown end

        local okE, enabled = pcall(function() return frame:IsEnabled() end)
        if okE then node.frameEnabled = enabled end

        local okT, text = pcall(function() return frame:GetText() end)
        if okT and text and text ~= "" then node.frameText = text end
    end

    -- Widget value
    local ok10, val = pcall(function() return element:getValue() end)
    if ok10 and val ~= nil then node.value = tostring(val) end

    -- SyncedContainer properties
    local ok11, idx = pcall(function() return element.currentIndex end)
    if ok11 and idx and idx ~= -1 then node.currentIndex = idx end

    local ok12, num = pcall(function() return element:getNumEntries() end)
    if ok12 and num then node.numEntries = num end

    -- SyncedContainer childPanel (separate from children)
    local ok13, cp = pcall(function() return element.childPanel end)
    if ok13 and cp then
        node.childPanel = inspectElement(cp, depth + 1, maxDepth)
    end

    -- Container children
    local ok14, isC = pcall(function() return element:isContainer() end)
    if ok14 and isC then
        local ok15, kids = pcall(function() return element.children end)
        if ok15 and kids and #kids > 0 then
            node.children = {}
            for i = 1, #kids do
                local child = inspectElement(kids[i], depth + 1, maxDepth)
                if child then tinsert(node.children, child) end
            end
            if #node.children == 0 then node.children = nil end
        end
    end

    return node
end

local function inspectWVWindow(instance, maxDepth)
    local entry = {
        name = instance.name,
    }

    local ref = instance.ref
    if ref then
        local ok, cn = pcall(function() return ref.class and ref.class.name end)
        if ok and cn then entry.windowType = cn end
        local ok2, fn = pcall(function() return ref.frameName end)
        if ok2 and fn then entry.frameName = fn end
    end

    local ctx = instance.context
    if ctx then
        entry.context = inspectElement(ctx, 1, maxDepth)
    end

    return entry
end

SLASH_WDWINDOWS1 = "/wdwindows"
SlashCmdList["WDWINDOWS"] = function(msg)
    if not WowVision or not WowVision.UIHost then
        print("WVDebug: WowVision addon not loaded.")
        return
    end

    local wm = WowVision.UIHost.windowManager
    if not wm or not wm.openWindows then
        print("WVDebug: No WindowManager found.")
        return
    end

    local maxDepth = tonumber(msg) or 10
    local data = { windows = {} }
    local count = 0

    for i = 1, #wm.openWindows do
        local instance = wm.openWindows[i]
        if instance and instance.name then
            data.windows[instance.name] = inspectWVWindow(instance, maxDepth)
            count = count + 1
        end
    end

    if count == 0 then
        print("WVDebug: No open WowVision windows found.")
        return
    end

    WVDebugData = data
    local id = logEntry({ command = "wdwindows", data = data })
    print("WVDebug #" .. id .. ": Captured " .. count .. " WowVision window(s). /reload or exit to save.")
end

-- /wdsku -- capture Sku's current menu state: breadcrumb, siblings, children
local function describeSkuItem(item)
    if type(item) ~= "table" then return tostring(item) end
    local node = {}

    local ok, name = pcall(function() return item.name end)
    if ok and name then node.name = tostring(name) end

    local ok2, t = pcall(function() return item.type end)
    if ok2 and t then node.itemType = t end

    local ok3, sel = pcall(function() return item.isSelect end)
    if ok3 and sel then node.isSelect = true end

    local ok4, msel = pcall(function() return item.isMultiselect end)
    if ok4 and msel then node.isMultiselect = true end

    local ok5, dyn = pcall(function() return item.dynamic end)
    if ok5 and dyn then node.dynamic = true end

    local ok6, tf = pcall(function() return item.textFull end)
    if ok6 and tf and tf ~= "" then node.textFull = tostring(tf) end

    local ok7, v = pcall(function() return item.value end)
    if ok7 and v ~= nil then node.value = tostring(v) end

    if type(item.GetCurrentValue) == "function" then
        local ok8, cv = pcall(item.GetCurrentValue, item)
        if ok8 and cv ~= nil then node.currentValue = tostring(cv) end
    end

    local ok9, kids = pcall(function() return item.children end)
    if ok9 and type(kids) == "table" then node.numChildren = #kids end

    if type(item.BuildChildren) == "function" then node.hasBuildChildren = true end

    return node
end

SLASH_WDSKU1 = "/wdsku"
SlashCmdList["WDSKU"] = function(msg)
    if not SkuOptions then
        print("WVDebug: Sku addon not loaded.")
        return
    end

    local current = SkuOptions.currentMenuPosition
    if not current then
        print("WVDebug: No Sku menu open.")
        return
    end

    local data = {
        current = describeSkuItem(current),
        breadcrumb = {},
        siblings = {},
        children = {},
    }

    -- Breadcrumb: root → current via parent chain
    local seen = {}
    local node = current
    while node and not seen[node] do
        seen[node] = true
        local ok, parent = pcall(function() return node.parent end)
        if not ok or not parent then break end
        local ok2, pname = pcall(function() return parent.name end)
        if ok2 and pname then tinsert(data.breadcrumb, 1, tostring(pname)) end
        node = parent
    end

    -- Siblings: rewind via prev, then sweep forward via next
    seen = {}
    local first = current
    while first and not seen[first] do
        seen[first] = true
        local ok, p = pcall(function() return first.prev end)
        if not ok or not p then break end
        first = p
    end

    seen = {}
    local sib = first
    while sib and not seen[sib] do
        seen[sib] = true
        local desc = describeSkuItem(sib)
        if sib == current then desc.focused = true end
        tinsert(data.siblings, desc)
        local ok, n = pcall(function() return sib.next end)
        if not ok or not n then break end
        sib = n
    end

    -- Children of the focused item
    local okC, kids = pcall(function() return current.children end)
    if okC and type(kids) == "table" then
        for i = 1, #kids do
            tinsert(data.children, describeSkuItem(kids[i]))
        end
    end

    WVDebugData = data
    local id = logEntry({ command = "wdsku", data = data })
    print("WVDebug #" .. id .. ": Captured Sku menu (" .. #data.siblings .. " siblings, " .. #data.children .. " children). /reload or exit to save.")
end

-- /wdwatchwindows -- toggle auto-capture of WV element tree on window open
local windowDumpEnabled = false

SLASH_WDWATCHWINDOWS1 = "/wdwatchwindows"
SlashCmdList["WDWATCHWINDOWS"] = function(msg)
    windowDumpEnabled = not windowDumpEnabled
    print("WVDebug: Auto window dump " .. (windowDumpEnabled and "ON" or "OFF"))
end

local function hookWindowManager()
    if not WowVision or not WowVision.UIHost or not WowVision.UIHost.windowManager then
        return false
    end
    local wm = WowVision.UIHost.windowManager

    hooksecurefunc(wm, "notifyOpened", function(self, window, instance)
        if not windowDumpEnabled or not instance or not instance.name then return end
        -- Delay to let the generator run at least one cycle
        C_Timer.After(0.1, function()
            if not instance.context then return end
            local data = inspectWVWindow(instance, 10)
            logEntry({
                command = "windowopen",
                window = instance.name,
                data = data,
            })
            print("WVDebug: Captured " .. instance.name .. " open")
        end)
    end)

    print("WVDebug: Window auto-capture hooked")
    return true
end

-- WowVision may not be initialized yet; retry each frame until ready
if not hookWindowManager() then
    local hookFrame = CreateFrame("Frame")
    hookFrame:SetScript("OnUpdate", function(self)
        if hookWindowManager() then
            self:SetScript("OnUpdate", nil)
        end
    end)
end

-- /wdwatchtabs -- toggle tree capture on structural changes (tab switches etc.)
local tabDumpEnabled = false
local windowFingerprints = {}

local function getTreeFingerprint(element, depth)
    if not element or depth > 4 then return "" end
    local parts = {}
    local ok, typeKey = pcall(function() return element.typeKey end)
    if ok and typeKey then tinsert(parts, typeKey) end
    local ok2, label = pcall(function() return element:getLabel() end)
    if ok2 and label then tinsert(parts, label) end
    local ok3, isC = pcall(function() return element:isContainer() end)
    if ok3 and isC then
        local ok4, kids = pcall(function() return element.children end)
        if ok4 and kids then
            tinsert(parts, "#" .. #kids)
            for i = 1, #kids do
                tinsert(parts, getTreeFingerprint(kids[i], depth + 1))
            end
        end
    end
    return table.concat(parts, "|")
end

SLASH_WDWATCHTABS1 = "/wdwatchtabs"
SlashCmdList["WDWATCHTABS"] = function(msg)
    tabDumpEnabled = not tabDumpEnabled
    windowFingerprints = {}
    print("WVDebug: Tab/structure tracking " .. (tabDumpEnabled and "ON" or "OFF"))
end

local tabDumpFrame = CreateFrame("Frame")
tabDumpFrame:SetScript("OnUpdate", function(self)
    if not tabDumpEnabled then return end
    if not WowVision or not WowVision.UIHost or not WowVision.UIHost.windowManager then return end
    local wm = WowVision.UIHost.windowManager
    if not wm.openWindows then return end
    for i = 1, #wm.openWindows do
        local instance = wm.openWindows[i]
        if instance and instance.name and instance.context then
            local fp = getTreeFingerprint(instance.context, 1)
            local prev = windowFingerprints[instance.name]
            if prev and prev ~= fp then
                -- Structure changed — capture full tree
                local data = inspectWVWindow(instance, 10)
                logEntry({
                    command = "tabchange",
                    window = instance.name,
                    data = data,
                })
                print("WVDebug: Captured " .. instance.name .. " structure change")
            end
            windowFingerprints[instance.name] = fp
        end
    end
end)

-- /wdwatchfocus -- toggle per-focus-change logging to diagnose silent tab stops
local focusTrackingEnabled = false
local lastFocusedString = nil

local function findFocusedElement(element, depth)
    if not element or depth > 15 then return nil end
    local ok, focused = pcall(function() return element._focused end)
    if not ok then return nil end
    -- Depth-first: find the deepest focused element
    local ok2, isC = pcall(function() return element:isContainer() end)
    if ok2 and isC then
        local ok3, kids = pcall(function() return element.children end)
        if ok3 and kids then
            for i = 1, #kids do
                local found = findFocusedElement(kids[i], depth + 1)
                if found then return found end
            end
        end
    end
    local ok4, cp = pcall(function() return element.childPanel end)
    if ok4 and cp then
        local found = findFocusedElement(cp, depth + 1)
        if found then return found end
    end
    if focused then return element end
    return nil
end

local function describeElement(element)
    local info = {}
    local ok, typeKey = pcall(function() return element.typeKey end)
    if ok and typeKey then info.type = typeKey end
    local ok2, label = pcall(function() return element:getLabel() end)
    if ok2 and label and label ~= "" then info.label = label end
    local ok3, focusStr = pcall(function() return element:getFocusString() end)
    if ok3 and focusStr and focusStr ~= "" then info.focusString = focusStr end
    local ok4, typeStr = pcall(function() return element:getTypeString() end)
    if ok4 and typeStr and typeStr ~= "" then info.typeString = typeStr end
    local ok5, extras = pcall(function() return element:getExtrasString() end)
    if ok5 and extras and extras ~= "" then info.extras = extras end
    local ok6, announce = pcall(function() return element.shouldAnnounce end)
    if ok6 and announce == false then info.shouldAnnounce = false end
    local ok7, frame = pcall(function() return element.frame end)
    if ok7 and frame then
        local okN, fn = pcall(function() return element.frameName end)
        if okN and fn then info.frameName = fn end
        local okS, shown = pcall(function() return frame:IsShown() end)
        if okS then info.frameShown = shown end
        local okE, enabled = pcall(function() return frame:IsEnabled() end)
        if okE then info.frameEnabled = enabled end
        local okT, text = pcall(function() return frame:GetText() end)
        if okT and text and text ~= "" then info.frameText = text end
    end
    return info
end

SLASH_WDWATCHFOCUS1 = "/wdwatchfocus"
SlashCmdList["WDWATCHFOCUS"] = function(msg)
    focusTrackingEnabled = not focusTrackingEnabled
    lastFocusedString = nil
    print("WVDebug: Focus tracking " .. (focusTrackingEnabled and "ON" or "OFF"))
end

local focusTrackFrame = CreateFrame("Frame")
focusTrackFrame:SetScript("OnUpdate", function(self)
    if not focusTrackingEnabled then return end
    if not WowVision or not WowVision.UIHost or not WowVision.UIHost.windowManager then return end
    local wm = WowVision.UIHost.windowManager
    if not wm.openWindows or #wm.openWindows == 0 then return end
    -- Search from topmost window down
    for i = #wm.openWindows, 1, -1 do
        local instance = wm.openWindows[i]
        if instance and instance.context then
            local focused = findFocusedElement(instance.context, 1)
            if focused then
                local ok, fs = pcall(function() return focused:getFocusString() end)
                local focusStr = ok and fs or "?"
                if focusStr ~= lastFocusedString then
                    lastFocusedString = focusStr
                    local info = describeElement(focused)
                    info.window = instance.name
                    -- Check which Blizzard EditBoxes currently hold keyboard focus
                    local blizFocus = {}
                    local editBoxes = {
                        "SendMailNameEditBox", "SendMailSubjectEditBox",
                        "SendMailMoneyGold", "SendMailMoneySilver", "SendMailMoneyCopper",
                    }
                    for _, name in ipairs(editBoxes) do
                        local eb = _G[name]
                        if eb and eb.HasFocus and pcall(eb.HasFocus, eb) then
                            local ok, hf = pcall(eb.HasFocus, eb)
                            if ok and hf then tinsert(blizFocus, name) end
                        end
                    end
                    -- Also check MailEditBox inner EditBox
                    if MailEditBox then
                        local body = MailEditBox.GetEditBox and MailEditBox:GetEditBox() or MailEditBox
                        if body and body.HasFocus then
                            local ok, hf = pcall(body.HasFocus, body)
                            if ok and hf then tinsert(blizFocus, "MailEditBox(inner)") end
                        end
                    end
                    if #blizFocus > 0 then
                        info.blizzardEditBoxFocus = blizFocus
                    end
                    logEntry({
                        command = "tabfocus",
                        window = instance.name,
                        data = info,
                    })
                end
                return
            end
        end
    end
end)

-- /wdwatcherrors -- toggle logging of UIErrorsFrame:AddMessage and :FlashFontString calls
local messageTrackingEnabled = false
local messageTrackingHooked = false

local function hookErrorMessages()
    if messageTrackingHooked then return end
    if not UIErrorsFrame then return end

    hooksecurefunc(UIErrorsFrame, "AddMessage", function(frame, message, r, g, b, alpha, messageType, ...)
        if not messageTrackingEnabled then return end
        local extras = { ... }
        logEntry({
            command = "errmsg_add",
            message = tostring(message),
            r = r,
            g = g,
            b = b,
            alpha = alpha,
            messageType = messageType,
            extras = #extras > 0 and flattenTable(extras, 2) or nil,
        })
    end)

    hooksecurefunc(UIErrorsFrame, "FlashFontString", function(frame, fontString)
        if not messageTrackingEnabled then return end
        local text
        if fontString and fontString.GetText then
            local ok, t = pcall(fontString.GetText, fontString)
            if ok then text = t end
        end
        logEntry({
            command = "errmsg_flash",
            fontStringText = tostring(text),
            fontStringName = fontString and fontString.GetName and fontString:GetName() or nil,
        })
    end)

    messageTrackingHooked = true
end

SLASH_WDWATCHERRORS1 = "/wdwatcherrors"
SlashCmdList["WDWATCHERRORS"] = function(msg)
    messageTrackingEnabled = not messageTrackingEnabled
    if messageTrackingEnabled then
        hookErrorMessages()
    end
    print("WVDebug: Error message tracking " .. (messageTrackingEnabled and "ON" or "OFF"))
end

-- /wdmenu -- inspect the currently open dropdown menu's children and their regions
SLASH_WDMENU1 = "/wdmenu"
SlashCmdList["WDMENU"] = function(msg)
    local manager = Menu:GetManager()
    if not manager then
        print("WVDebug: No menu manager found.")
        return
    end
    local menuFrame = manager:GetOpenMenu()
    if not menuFrame then
        print("WVDebug: No dropdown menu is currently open.")
        return
    end

    local children = { menuFrame:GetChildren() }
    local data = { numChildren = #children, children = {} }

    for i, child in ipairs(children) do
        local info = {
            index = i,
            type = child:GetObjectType(),
            shown = child:IsShown(),
            name = child:GetName() or "unnamed",
        }
        if child.GetText then
            local ok, txt = pcall(child.GetText, child)
            if ok and txt then info.text = txt end
        end
        local rOk, regions = pcall(function() return { child:GetRegions() } end)
        if rOk and regions then
            info.numRegions = #regions
            info.regions = {}
            for j, r in ipairs(regions) do
                local rInfo = { type = r:GetObjectType() }
                if r.GetTexture then
                    local tOk, tex = pcall(r.GetTexture, r)
                    if tOk then rInfo.texture = tostring(tex) end
                end
                if r.GetAtlas then
                    local aOk, atlas = pcall(r.GetAtlas, r)
                    if aOk and atlas and atlas ~= "" then rInfo.atlas = atlas end
                end
                if r.GetText then
                    local tOk, txt = pcall(r.GetText, r)
                    if tOk then rInfo.text = txt end
                end
                tinsert(info.regions, rInfo)
            end
        end
        tinsert(data.children, info)
    end

    WVDebugData = data
    local id = logEntry({ command = "wdmenu", data = data })
    print("WVDebug #" .. id .. ": Captured " .. #children .. " menu children. /reload or exit to save.")
end
