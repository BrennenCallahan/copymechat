--[[
CopyMeChat
=============
WoW addons cannot write to the operating system clipboard directly (the only
clipboard call is protected and reserved for Blizzard's own UI). So everything
here uses the standard workaround: show the text in a pre-selected edit box,
and you press Ctrl+C (Cmd+C on Mac). The box closes itself right after.

Ways to copy:
  1. Click the small marker next to a chat message  -> copy that line,
     with buttons to switch between Full line / Message only / Sender name.
  2. Right-click a player name in chat -> "Copy Name" (added to Blizzard's menu).
  3. The "Copy" button in the top-right corner of each chat window (or /copyme window)
     -> copy the whole window's history.

Built to survive game updates:
  * Every game API that has changed between clients (Retail, WoW: Forever,
    Classic) is looked up defensively, and a missing one only switches off the
    one feature that needs it.
  * The chat filter, the only code that runs on every message, is wrapped so a
    failure can never block or garble chat. After repeated errors the markers
    switch themselves off for the session and tell you why.
  * Midnight-style "secret values": while Blizzard locks chat away from addons,
    message text cannot be read or changed. This addon then does nothing.
  * /copyme status prints what this client supports and the last error, if any.
]]

local ADDON = ...

local LINK_PREFIX = "addon:CopyMeChat:"
local MAX_ERRORS  = 5

---------------------------------------------------------------------------
-- Compatibility shims
---------------------------------------------------------------------------

-- Exists on Midnight-era clients (Retail 12.0+, WoW: Forever); a harmless
-- fallback everywhere else.
local issecretvalue = _G.issecretvalue or function() return false end

local function After(delay, fn)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, fn)
    else
        fn()
    end
end

local function SetEnabled(button, enabled)
    if button.SetEnabled then
        button:SetEnabled(enabled)
    elseif enabled then
        button:Enable()
    else
        button:Disable()
    end
end

-- hooksecurefunc errors if the function does not exist; this does not.
local function HookFunction(name, fn)
    if type(_G[name]) == "function" then
        hooksecurefunc(name, fn)
        return true
    end
    return false
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local DEFAULTS = {
    enabled     = true,
    marker      = "[c]",
    markerColor = "9d9d9d",
    position    = "before",   -- "before" the message text, or "after" it
    autoClose   = true,       -- close the copy box after Ctrl+C
    history     = 400,        -- how many lines to remember for click-to-copy
}

local db
local entries, byLine, nextId = {}, {}, 0
local health = { errors = 0, off = false, last = nil }
local stats  = { windows = 0, menus = 0, filters = 0 }

local function Say(text)
    print("|cff33ff99CopyMeChat:|r " .. text)
end

local function Record(where, err)
    health.last = tostring(where) .. ": " .. tostring(err)
end

local function TripBreaker()
    if health.off then return end
    health.off = true
    Say("click markers switched off for this session after repeated errors ("
        .. tostring(health.last) .. "). Chat itself is unaffected. "
        .. "|cffffff00/copyme status|r shows details, |cffffff00/copyme marker on|r tries again.")
end

-- Wraps a function so an error is reported in chat instead of thrown.
local function Safe(where, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            Record(where, err)
            Say("something went wrong in " .. where .. ": " .. tostring(err)
                .. " (|cffffff00/copyme status|r for details)")
        end
    end
end

---------------------------------------------------------------------------
-- Text helpers
---------------------------------------------------------------------------

-- Returns s only if it is a normal, readable string (not secret, not a
-- Battle.net |K...|k placeholder).
local function Plain(s)
    if issecretvalue(s) then return nil end
    if type(s) ~= "string" or s == "" then return nil end
    if s:find("|K", 1, true) then return nil end
    return s
end

-- Turns a formatted chat line into plain text.
local function CleanText(s)
    if type(s) ~= "string" then return "" end
    s = s:gsub("|n", "\n")
    -- our own click markers (color wrapper + link + optional trailing space)
    s = s:gsub("|cff%x%x%x%x%x%x|Haddon:CopyMeChat:%d+|h.-|h|r ?", "")
    -- raid target icons become {rt1}..{rt8}, other textures/atlases are dropped
    s = s:gsub("|T[^|]-RaidTargetingIcon_(%d)[^|]-|t", "{rt%1}")
    s = s:gsub("|T.-|t", "")
    s = s:gsub("|A.-|a", "")
    -- colors
    s = s:gsub("|c%x%x%x%x%x%x%x%x", "")
    s = s:gsub("|r", "")
    -- hyperlinks keep only their visible text, e.g. |Hitem:..|h[Sword]|h -> [Sword]
    s = s:gsub("|H.-|h(.-)|h", "%1")
    -- Battle.net name placeholders cannot be decoded by addons
    s = s:gsub("|K.-|k", "<bnet>")
    -- escaped pipes typed by players
    s = s:gsub("||", "|")
    s = s:gsub("%s+$", "")
    return s
end

-- true = chat is locked away from addons (or we cannot tell): stay out of it.
local function ChatLocked()
    local info = _G.C_ChatInfo
    local fn = info and info.InChatMessagingLockdown
    if not fn then return false end
    local ok, locked = pcall(fn)
    if not ok or issecretvalue(locked) then return true end
    return locked and true or false
end

---------------------------------------------------------------------------
-- Copy popup (pre-selected edit box; user presses Ctrl+C)
---------------------------------------------------------------------------

local popup
local ShowEntry   -- defined below; the popup's mode buttons call it

local function IsCopyKeyDown(key)
    local mod = IsControlKeyDown() or (IsMetaKeyDown and IsMetaKeyDown())
    return mod and (key == "C" or key == "X")
end

local function MakeButton(parent, label, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(label)
    return b
end

local function GetPopup()
    if popup then return popup end

    local f = CreateFrame("Frame", "CopyMeChatPopup", UIParent,
        BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(560, 340)
    f:SetPoint("CENTER", 0, 80)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetBackdrop({
        bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:Hide()

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOP", 0, -16)

    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.hint:SetPoint("TOP", f.title, "BOTTOM", 0, -4)
    f.hint:SetText("Press Ctrl+C (Cmd+C on Mac) to copy. Ctrl+A selects everything.")

    local scroll = CreateFrame("ScrollFrame", "CopyMeChatScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -54)
    scroll:SetPoint("BOTTOMRIGHT", -40, 52)
    f.scroll = scroll

    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(ChatFontNormal)
    edit:SetMaxLetters(99999)
    edit:SetWidth(500)
    scroll:SetScrollChild(edit)
    f.edit = edit

    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    -- keep the box read-only: any typed change is undone
    edit:SetScript("OnTextChanged", function(self, userInput)
        if userInput and f.text and self:GetText() ~= f.text then
            self:SetText(f.text)
            self:HighlightText()
        end
    end)
    local function MaybeClose(_, key)
        if db and db.autoClose and IsCopyKeyDown(key) then
            After(0.15, function() if f:IsShown() then f:Hide() end end)
        end
    end
    edit:SetScript("OnKeyDown", MaybeClose)
    edit:SetScript("OnKeyUp", MaybeClose)

    f:SetScript("OnHide", function() edit:ClearFocus() end)

    -- mode buttons (only shown when copying a single chat line)
    f.modeButtons = {}
    local x = 20
    for _, m in ipairs({
        { "line", "Full line", 90 },
        { "msg",  "Message",   80 },
        { "name", "Name",      70 },
    }) do
        local key = m[1]
        local b = MakeButton(f, m[2], m[3])
        b:SetPoint("BOTTOMLEFT", x, 18)
        b:SetScript("OnClick", function()
            if f.entry then ShowEntry(f.entry, key) end
        end)
        f.modeButtons[key] = b
        x = x + m[3] + 6
    end

    local close = MakeButton(f, "Close", 70)
    close:SetPoint("BOTTOMRIGHT", -20, 18)
    close:SetScript("OnClick", function() f:Hide() end)

    local selectAll = MakeButton(f, "Select all", 85)
    selectAll:SetPoint("RIGHT", close, "LEFT", -6, 0)
    selectAll:SetScript("OnClick", function()
        edit:SetFocus()
        edit:HighlightText()
    end)

    tinsert(UISpecialFrames, "CopyMeChatPopup")
    popup = f
    return f
end

local function Present(text, title, entry, mode, scrollToEnd)
    local p = GetPopup()
    p.text = text
    p.entry = entry
    p.title:SetText(title)
    p.edit:SetText(text)
    p.edit:SetCursorPosition(0)

    for key, b in pairs(p.modeButtons) do
        if entry then
            b:Show()
            local unavailable = (key == "name" and not entry.name)
            SetEnabled(b, key ~= mode and not unavailable)
        else
            b:Hide()
        end
    end

    p:Show()
    p.edit:SetFocus()
    p.edit:HighlightText()

    if scrollToEnd then
        After(0.05, function()
            p.scroll:SetVerticalScroll(p.scroll:GetVerticalScrollRange())
        end)
    else
        p.scroll:SetVerticalScroll(0)
    end
end

local TITLES = { line = "Copy line", msg = "Copy message", name = "Copy sender name" }

function ShowEntry(entry, mode)
    local text
    if mode == "name" then
        text = entry.name or ""
    elseif mode == "msg" then
        text = entry.msg
    else
        mode = "line"
        text = entry.line
    end
    Present(text, TITLES[mode], entry, mode, false)
end

local function CopyText(text, title)
    Present(text, title or "Copy", nil, nil, false)
end

---------------------------------------------------------------------------
-- Whole chat window copy
---------------------------------------------------------------------------

local function ChatFrameLabel(chatFrame)
    if type(chatFrame.name) == "string" and chatFrame.name ~= "" then
        return chatFrame.name
    end
    local ok, name = pcall(GetChatWindowInfo, chatFrame:GetID())
    if ok and type(name) == "string" and name ~= "" then return name end
    return chatFrame:GetName() or "chat"
end

local function CopyWindow(chatFrame)
    chatFrame = chatFrame or _G.SELECTED_CHAT_FRAME or _G.DEFAULT_CHAT_FRAME
    if not chatFrame or not chatFrame.GetNumMessages or not chatFrame.GetMessageInfo then
        Say("Could not read that chat window on this client.")
        return
    end

    local lines, hidden = {}, 0
    for i = 1, chatFrame:GetNumMessages() do
        local ok, text = pcall(chatFrame.GetMessageInfo, chatFrame, i)
        if ok and not issecretvalue(text) and type(text) == "string" then
            lines[#lines + 1] = CleanText(text)
        else
            hidden = hidden + 1
        end
    end

    local out = table.concat(lines, "\n")
    if hidden > 0 then
        out = "-- " .. hidden .. " line(s) could not be read (Blizzard's chat lockdown, or the combat log) --\n" .. out
    end
    if out == "" then
        Say("Nothing readable in that chat window right now.")
        return
    end
    Present(out, "Chat history: " .. ChatFrameLabel(chatFrame), nil, nil, true)
end

---------------------------------------------------------------------------
-- Click-to-copy markers on chat messages
---------------------------------------------------------------------------

local EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_EMOTE",
    "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_BN_WHISPER", "CHAT_MSG_BN_WHISPER_INFORM",
    "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER", "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER",
    "CHAT_MSG_CHANNEL", "CHAT_MSG_COMMUNITIES_CHANNEL",
}

local LABELS = {
    CHAT_MSG_SAY = "Say", CHAT_MSG_YELL = "Yell",
    CHAT_MSG_WHISPER = "Whisper from", CHAT_MSG_WHISPER_INFORM = "Whisper to",
    CHAT_MSG_BN_WHISPER = "Whisper from", CHAT_MSG_BN_WHISPER_INFORM = "Whisper to",
    CHAT_MSG_PARTY = "Party", CHAT_MSG_PARTY_LEADER = "Party Leader",
    CHAT_MSG_RAID = "Raid", CHAT_MSG_RAID_LEADER = "Raid Leader",
    CHAT_MSG_RAID_WARNING = "Raid Warning",
    CHAT_MSG_INSTANCE_CHAT = "Instance", CHAT_MSG_INSTANCE_CHAT_LEADER = "Instance Leader",
    CHAT_MSG_GUILD = "Guild", CHAT_MSG_OFFICER = "Officer",
    CHAT_MSG_COMMUNITIES_CHANNEL = "Community",
}

local function BuildEntry(event, rawMsg, author, channelName, bnSenderID)
    local msg = CleanText(rawMsg)

    local name = Plain(author)
    if name then
        name = CleanText(name)
    elseif bnSenderID and C_BattleNet and C_BattleNet.GetAccountInfoByID then
        local ok, info = pcall(C_BattleNet.GetAccountInfoByID, bnSenderID)
        if ok and type(info) == "table" then
            name = Plain(info.accountName) or Plain(info.battleTag)
        end
    end

    local label = LABELS[event]
    if event == "CHAT_MSG_CHANNEL" then
        label = Plain(channelName) or "Channel"
    end

    local stamp = date("%H:%M:%S")
    local line
    if event == "CHAT_MSG_EMOTE" then
        line = "[" .. stamp .. "] " .. (name and (name .. " ") or "") .. msg
    else
        line = "[" .. stamp .. "]"
            .. (label and (" [" .. label .. "]") or "")
            .. " " .. (name and (name .. ": ") or "") .. msg
    end

    return { line = line, msg = msg, name = name }
end

local function Remember(entry, lineID)
    nextId = nextId + 1
    local id = nextId
    entries[id] = entry
    if lineID then
        entry.lineID = lineID
        byLine[lineID] = id
    end

    local old = id - (db.history or 400)
    local oldEntry = entries[old]
    if oldEntry then
        if oldEntry.lineID and byLine[oldEntry.lineID] == old then
            byLine[oldEntry.lineID] = nil
        end
        entries[old] = nil
    end
    return id
end

local function MakeLink(id)
    local marker = db.marker or DEFAULTS.marker
    marker = marker:gsub("|", "")
    return "|cff" .. db.markerColor .. "|H" .. LINK_PREFIX .. id .. "|h" .. marker .. "|h|r"
end

-- Builds the new message text for one chat line, or nil to leave it alone.
-- Runs inside pcall (see Filter), so a surprise here cannot break chat.
local function Decorate(event, msg, author, channelName, lineID, bnSenderID)
    -- never touch secret values: just let Blizzard display the line untouched
    if issecretvalue(msg) or issecretvalue(author) or issecretvalue(channelName)
        or issecretvalue(lineID) or issecretvalue(bnSenderID) then
        return nil
    end
    if type(msg) ~= "string" then return nil end

    local hasLine = type(lineID) == "number" and lineID > 0
    local id = hasLine and byLine[lineID] or nil
    if not (id and entries[id]) then
        id = Remember(BuildEntry(event, msg, author, channelName, bnSenderID),
            hasLine and lineID or nil)
    end

    local link = MakeLink(id)
    if db.position == "after" or event == "CHAT_MSG_EMOTE" then
        return msg .. " " .. link
    end
    return link .. " " .. msg
end

-- Chat event filter. Must return: filtered?, then every event argument.
-- Any problem results in "false" only, meaning the line shows up unchanged.
local function Filter(self, event, msg, author, lang, channelName, target, flags,
                      zoneChannelID, channelIndex, channelBaseName, langID,
                      lineID, guid, bnSenderID, ...)
    if not db or not db.enabled or health.off or ChatLocked() then return false end

    local ok, newMsg = pcall(Decorate, event, msg, author, channelName, lineID, bnSenderID)
    if not ok then
        health.errors = health.errors + 1
        Record("chat filter", newMsg)
        if health.errors >= MAX_ERRORS then TripBreaker() end
        return false
    end
    if not newMsg then return false end

    return false, newMsg, author, lang, channelName, target, flags, zoneChannelID,
        channelIndex, channelBaseName, langID, lineID, guid, bnSenderID, ...
end

---------------------------------------------------------------------------
-- Clicking a marker
---------------------------------------------------------------------------

local lastOpen = 0

local function HandleLink(link)
    if issecretvalue(link) or type(link) ~= "string" then return end
    local id = link:match("^" .. LINK_PREFIX .. "(%d+)$")
    if not id then return end

    -- Both the chat frame and SetItemRef report the same click; open once.
    local now = GetTime()
    if now - lastOpen < 0.3 then return end
    lastOpen = now

    local entry = entries[tonumber(id)]
    if entry then
        ShowEntry(entry, "line")
    else
        Say("That line has scrolled out of the click-to-copy history. Try |cffffff00/copyme window|r instead.")
    end
end

local HandleLinkSafe = Safe("click-to-copy", HandleLink)

---------------------------------------------------------------------------
-- Chat window buttons + marker tooltip
---------------------------------------------------------------------------

local tooltipShown = false

local function SetupChatFrame(chatFrame)
    if not chatFrame or chatFrame.copyMeDone or not chatFrame.HookScript then return end
    chatFrame.copyMeDone = true

    local ok, err = pcall(function()
        local b = CreateFrame("Button", nil, chatFrame, "UIPanelButtonTemplate")
        b:SetSize(42, 18)
        b:SetText("Copy")
        local fs = b:GetFontString()
        if fs and GameFontNormalSmall then fs:SetFontObject(GameFontNormalSmall) end
        b:SetPoint("TOPRIGHT", chatFrame, "TOPRIGHT", -2, -2)
        b:SetAlpha(0.3)
        b:SetScript("OnEnter", function(self)
            self:SetAlpha(1)
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:SetText("Copy this chat window", 1, 1, 1)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function(self)
            self:SetAlpha(0.3)
            GameTooltip:Hide()
        end)
        b:SetScript("OnClick", Safe("window copy", function() CopyWindow(chatFrame) end))
        chatFrame.copyMeButton = b
    end)
    if not ok then Record("copy button", err) end

    ok, err = pcall(function()
        chatFrame:HookScript("OnHyperlinkClick", function(_, link)
            HandleLinkSafe(link)
        end)
        chatFrame:HookScript("OnHyperlinkEnter", function(self, link)
            if issecretvalue(link) or type(link) ~= "string" then return end
            if link:sub(1, #LINK_PREFIX) == LINK_PREFIX then
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Click to copy this line", 1, 1, 1)
                GameTooltip:AddLine("Switch between full line, message and name in the window.", 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
                tooltipShown = true
            end
        end)
        chatFrame:HookScript("OnHyperlinkLeave", function()
            if tooltipShown then
                GameTooltip:Hide()
                tooltipShown = false
            end
        end)
    end)
    if not ok then Record("chat frame hooks", err) end

    stats.windows = stats.windows + 1
end

-- Every chat window, including ones the player opens later.
local function SetupAllChatFrames()
    local seen = {}
    local function Visit(f)
        if f and not seen[f] then
            seen[f] = true
            SetupChatFrame(f)
        end
    end
    if type(_G.CHAT_FRAMES) == "table" then
        for _, name in ipairs(_G.CHAT_FRAMES) do Visit(_G[name]) end
    end
    for i = 1, (_G.NUM_CHAT_WINDOWS or 10) do Visit(_G["ChatFrame" .. i]) end
end

---------------------------------------------------------------------------
-- "Copy Name" in the player right-click menu
---------------------------------------------------------------------------

local MENU_TAGS = {
    "MENU_UNIT_PLAYER", "MENU_UNIT_ENEMY_PLAYER",
    "MENU_UNIT_FRIEND", "MENU_UNIT_FRIEND_OFFLINE",
    "MENU_UNIT_BN_FRIEND", "MENU_UNIT_BN_FRIEND_OFFLINE",
    "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_RAID",
    "MENU_UNIT_GUILD", "MENU_UNIT_GUILD_OFFLINE",
    "MENU_UNIT_CHAT_ROSTER",
    "MENU_UNIT_COMMUNITIES_WOW_MEMBER", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER",
}

local function AddCopyNameUnsafe(_, rootDescription, contextData)
    if type(contextData) ~= "table" then return end

    -- never run a truth test on a possibly-secret value, so check it first
    local name = contextData.name
    if issecretvalue(name) then return end
    if name == nil then
        name = contextData.chatTarget
        if issecretvalue(name) then return end
    end
    if name == nil and contextData.unit and UnitExists(contextData.unit) then
        name = GetUnitName(contextData.unit, true)
    end
    name = Plain(name)
    if not name then return end

    local server = Plain(contextData.server)
    if server and not name:find("-", 1, true) then
        name = name .. "-" .. server
    end

    rootDescription:CreateDivider()
    rootDescription:CreateButton("Copy Name", Safe("copy name", function()
        CopyText(name, "Copy player name")
    end))
end

-- A broken menu hook must never stop Blizzard's menu from opening.
local function AddCopyName(...)
    local ok, err = pcall(AddCopyNameUnsafe, ...)
    if not ok then Record("copy name menu", err) end
end

local function RegisterMenus()
    local menu = _G.Menu
    if not (menu and menu.ModifyMenu) then return end
    for _, tag in ipairs(MENU_TAGS) do
        if pcall(menu.ModifyMenu, tag, AddCopyName) then
            stats.menus = stats.menus + 1
        end
    end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function Status()
    local ok, version, build, _, toc = pcall(GetBuildInfo)
    Say("status")
    if ok then
        print("  game " .. tostring(version) .. " (build " .. tostring(build)
            .. "), interface |cffffff00" .. tostring(toc) .. "|r, project id "
            .. tostring(_G.WOW_PROJECT_ID))
    end
    local state = "on"
    if not db.enabled then
        state = "off (you turned it off)"
    elseif health.off then
        state = "off (switched off after repeated errors)"
    end
    print("  click markers: " .. state)
    print("  chat locked away from addons right now: " .. (ChatLocked() and "yes (or unknown)" or "no"))
    print("  chat windows set up: " .. stats.windows .. ", right-click menus hooked: " .. stats.menus
        .. (stats.menus == 0 and " (not available here; use the Name button in the copy box)" or ""))
    print("  chat filters registered: " .. stats.filters)
    if health.last then print("  last error: " .. health.last) end
end

local function Help()
    Say("commands (|cffffff00/copyme|r or |cffffff00/copymechat|r):")
    print("  |cffffff00/copyme window|r  - copy the current chat window's history")
    print("  |cffffff00/copyme marker on|off|r  - show or hide the click markers")
    print("  |cffffff00/copyme text <chars>|r  - marker text (default [c])")
    print("  |cffffff00/copyme color RRGGBB|r  - marker color")
    print("  |cffffff00/copyme pos before|after|r  - marker before or after the message")
    print("  |cffffff00/copyme autoclose on|off|r  - close the box after Ctrl+C")
    print("  |cffffff00/copyme status|r  - what this client supports, plus the last error")
    print("  |cffffff00/copyme reset|r  - restore defaults")
    print("  Right-click a player name -> Copy Name. Marker changes apply to new messages.")
end

local function OnOff(word)
    word = (word or ""):lower()
    if word == "on" then return true end
    if word == "off" then return false end
    return nil
end

local function Slash(input)
    local cmd, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()

    if cmd == "window" or cmd == "all" then
        CopyWindow(_G.SELECTED_CHAT_FRAME or _G.DEFAULT_CHAT_FRAME)
    elseif cmd == "status" then
        Status()
    elseif cmd == "marker" then
        local v = OnOff(rest)
        if v == nil then return Help() end
        db.enabled = v
        if v then health.errors, health.off = 0, false end
        Say("markers " .. (v and "on" or "off") .. ".")
    elseif cmd == "text" then
        rest = rest:gsub("|", "")
        db.marker = (rest ~= "") and rest or DEFAULTS.marker
        Say("marker text is now " .. db.marker)
    elseif cmd == "color" then
        local hex = rest:match("^#?(%x%x%x%x%x%x)$")
        if not hex then return Say("use a 6-digit hex color, e.g. |cffffff00/copyme color ffd100|r") end
        db.markerColor = hex:lower()
        Say("marker color updated.")
    elseif cmd == "pos" then
        rest = rest:lower()
        if rest ~= "before" and rest ~= "after" then return Help() end
        db.position = rest
        Say("marker goes " .. rest .. " the message text.")
    elseif cmd == "autoclose" then
        local v = OnOff(rest)
        if v == nil then return Help() end
        db.autoClose = v
        Say("auto-close " .. (v and "on" or "off") .. ".")
    elseif cmd == "reset" then
        for k, v in pairs(DEFAULTS) do db[k] = v end
        health.errors, health.off = 0, false
        Say("settings reset.")
    else
        Help()
    end
end

SLASH_COPYMECHAT1 = "/copyme"
SLASH_COPYMECHAT2 = "/copymechat"
SlashCmdList["COPYMECHAT"] = Safe("command", Slash)

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:RegisterEvent("PLAYER_LOGIN")

-- Chat windows get created and reshuffled at runtime. These events are the
-- stable way to hear about it; a client that lacks one just skips it.
for _, evt in ipairs({ "UPDATE_CHAT_WINDOWS", "UPDATE_FLOATING_CHAT_WINDOWS" }) do
    pcall(loader.RegisterEvent, loader, evt)
end

loader:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        CopyMeChatDB = CopyMeChatDB or {}
        db = CopyMeChatDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        if type(_G.ChatFrame_AddMessageEventFilter) == "function" then
            for _, e in ipairs(EVENTS) do
                if pcall(_G.ChatFrame_AddMessageEventFilter, e, Filter) then
                    stats.filters = stats.filters + 1
                end
            end
        end
    elseif event == "PLAYER_LOGIN" then
        SetupAllChatFrames()
        RegisterMenus()
        -- Blizzard's own entry point for link clicks; the per-frame hook above
        -- covers the same click, HandleLink makes sure it only opens once.
        HookFunction("SetItemRef", function(link) HandleLinkSafe(link) end)
        HookFunction("FCF_OpenNewWindow", SetupAllChatFrames)
        HookFunction("FCF_OpenTemporaryWindow", SetupAllChatFrames)
    else
        -- UPDATE_CHAT_WINDOWS / UPDATE_FLOATING_CHAT_WINDOWS
        if db then SetupAllChatFrames() end
    end
end)
