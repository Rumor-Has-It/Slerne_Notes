-- The Reminders plugin: send TimelineReminders reminders to the group. The leader pastes a
-- TimelineReminders export string and picks the boss and difficulty to send it as; it does not
-- depend on the open canvas. Slerne Notes Viewer offers each raider to load it into the Default
-- profile of their own TimelineReminders for that fight (SlerneNotesViewer/modules/Reminders.lua).
local addonName, SlerneNotes = ...
local Skin = SlerneNotes.Skin
local Theme = SlerneNotes.Theme
local tab = SlerneNotes.remindersTab

local TR_PREFIX = "SlerneTR"
-- 2: "2\t<encounterID>\t<difficulty>\t<boss name>\t<!TR2: line>"
local PROTOCOL = "2"

local DIFFICULTIES = { 1, 2 }
local DIFFICULTY_LABELS = { [1] = "Normal / Heroic", [2] = "Mythic" }

-- The fight in data/Arenas.lua with this encounter ID, if any.
local function FindFight(encounterID)
    for _, s in ipairs(SlerneNotes.Arenas or {}) do
        for _, r in ipairs(s.raids or {}) do
            for _, f in ipairs(r.fights or {}) do
                if f.encounterID == encounterID and not f.mapOnly then return f end
            end
        end
    end
end

local function BossName(encounterID)
    local fight = FindFight(encounterID)
    return fight and fight.label or ("boss " .. tostring(encounterID))
end

local DAMAGED = "The string is damaged or cut off. Copy it again from TimelineReminders."

-- Reads a TimelineReminders export the way TimelineReminders does
-- (EncodeDecode/Parsers/Serialized.lua): base64, then deflate, then CBOR.
-- An export is a "!TRH1:" header line, then one "!TR2:" line per boss and difficulty
-- (Interface/ImportExport/ExportFrame.lua). The header only describes the lines, so it is
-- skipped. Line breaks can be lost on paste, so each "!TR2:" part is found wherever it is:
-- base64 never holds a "!", which is where the next part starts.
-- Returns info about it, or nil and a reason to show.
local function ReadExportString(text)
    text = text or ""
    if strtrim(text) == "" then return nil end

    local parts = {}
    for encoded in text:gmatch("!TR2:([%w+/=]+)") do parts[#parts + 1] = encoded end
    if #parts == 0 then
        if text:match("!TR:") then
            return nil, "This string comes from an old TimelineReminders. Export it again."
        end
        return nil, "This isn't a TimelineReminders export string."
    end
    if #parts > 1 then
        return nil, "This string holds more than one boss or difficulty. Turn off Multi-export in TimelineReminders and export one boss at a time."
    end

    local encoded = parts[1]
    local line = "!TR2:" .. encoded
    if not (C_EncodingUtil and C_EncodingUtil.DecodeBase64) then
        return nil, "This client can't read TimelineReminders strings."
    end

    local ok, decoded = pcall(C_EncodingUtil.DecodeBase64, encoded, Enum.Base64Variant.Standard)
    if not ok or not decoded then return nil, DAMAGED end
    local ok2, raw = pcall(C_EncodingUtil.DecompressString, decoded, Enum.CompressionMethod.Deflate)
    if not ok2 or not raw then return nil, DAMAGED end
    local ok3, data = pcall(C_EncodingUtil.DeserializeCBOR, raw)
    if not ok3 or type(data) ~= "table" then return nil, DAMAGED end

    if not tonumber(data.v) then return nil, DAMAGED end
    local count = 0
    if type(data.r) == "table" then
        for _ in pairs(data.r) do count = count + 1 end
    end
    if count == 0 then return nil, "The string holds no reminders." end

    local difficulty = tonumber(data.d)
    return {
        line = line,
        count = count,
        encounterID = tonumber(data.id),                                     -- nil when not tied to a boss
        difficulty = (difficulty == 1 or difficulty == 2) and difficulty or nil,
    }
end

----------------------------------------------------------------------------------------------------
-- Send panel

local PANEL_W, INNER_W = 760, 712

local panel = CreateFrame("Frame", nil, tab, "BackdropTemplate")
panel:SetSize(PANEL_W, 500)
panel:SetPoint("TOPLEFT", 0, 0)
Skin.Panel(panel)

local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOP", 0, -14); title:SetText("Send TimelineReminders")
Skin.Title(title)

local help = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
help:SetPoint("TOPLEFT", 24, -48); help:SetWidth(INNER_W); help:SetJustifyH("LEFT")
help:SetText("Paste a TimelineReminders export string, pick the boss and difficulty, and send it to your group.")
help:SetTextColor(0.8, 0.8, 0.8)

local stringLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stringLabel:SetPoint("TOPLEFT", 24, -80); stringLabel:SetText("Export string")

local box = CreateFrame("Frame", nil, panel, "BackdropTemplate")
box:SetSize(INNER_W, 190); box:SetPoint("TOPLEFT", 24, -98)
Skin.Panel(box, Theme.slotBG, Theme.border)

local scroll = CreateFrame("ScrollFrame", nil, box, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 8, -8); scroll:SetPoint("BOTTOMRIGHT", -28, 8)

local edit = CreateFrame("EditBox", nil, scroll)
edit:SetMultiLine(true)
edit:SetAutoFocus(false)
edit:SetFontObject(GameFontHighlightSmall)
edit:SetWidth(INNER_W - 36)
edit:SetMaxLetters(0)
if edit.SetMaxBytes then edit:SetMaxBytes(0) end
scroll:SetScrollChild(edit)
edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
edit:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)

-- Clicking anywhere in the box types into it, even below a short string.
local function FocusEdit() edit:SetFocus() end
box:EnableMouse(true); box:SetScript("OnMouseDown", FocusEdit)
scroll:EnableMouse(true); scroll:SetScript("OnMouseDown", FocusEdit)

local status = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
status:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -10)
status:SetWidth(INNER_W); status:SetJustifyH("LEFT")

local current -- what the pasted string holds, when it reads
local UpdateSendButton -- set below, once the button exists

-- Boss
local bossDropdown = CreateFrame("DropdownButton", "SlerneNotesRemindersBoss", panel, "WowStyle1DropdownTemplate")
bossDropdown:SetWidth(300); bossDropdown:SetPoint("TOPLEFT", box, "BOTTOMLEFT", -2, -70)
Skin.Dropdown(bossDropdown)
if bossDropdown.SetDefaultText then bossDropdown:SetDefaultText("Pick a boss") end
bossDropdown.selected = nil

local bossLabel = bossDropdown:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
bossLabel:SetPoint("BOTTOMLEFT", bossDropdown, "TOPLEFT", 2, 5); bossLabel:SetText("Boss")

local function SelectBoss(encounterID)
    bossDropdown.selected = encounterID
    bossDropdown:GenerateMenu()
    UpdateSendButton()
end

bossDropdown:SetupMenu(function(dropdown, root)
    -- A boss the raid list doesn't have can still be sent as the string's own.
    local own = current and current.encounterID
    if own and not FindFight(own) then
        root:CreateRadio(BossName(own) .. " (from the string)",
            function() return bossDropdown.selected == own end,
            function() SelectBoss(own) end)
    end
    for _, season in ipairs(SlerneNotes.Arenas or {}) do
        local sMenu = root:CreateButton(season.season)
        for _, raid in ipairs(season.raids or {}) do
            local rMenu = sMenu:CreateButton(raid.raid)
            for _, fight in ipairs(raid.fights or {}) do
                if fight.encounterID and not fight.mapOnly then
                    local id = fight.encounterID
                    rMenu:CreateRadio(fight.label,
                        function() return bossDropdown.selected == id end,
                        function() SelectBoss(id) end)
                end
            end
        end
    end
end)

-- Difficulty
local diffDropdown = CreateFrame("DropdownButton", "SlerneNotesRemindersDifficulty", panel, "WowStyle1DropdownTemplate")
diffDropdown:SetWidth(180); diffDropdown:SetPoint("LEFT", bossDropdown, "RIGHT", 24, 0)
Skin.Dropdown(diffDropdown)
diffDropdown.selected = 2

local diffLabel = diffDropdown:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
diffLabel:SetPoint("BOTTOMLEFT", diffDropdown, "TOPLEFT", 2, 5); diffLabel:SetText("Difficulty")

diffDropdown:SetupMenu(function(dropdown, root)
    for _, d in ipairs(DIFFICULTIES) do
        root:CreateRadio(DIFFICULTY_LABELS[d],
            function() return diffDropdown.selected == d end,
            function() diffDropdown.selected = d; diffDropdown:GenerateMenu() end)
    end
end)

-- Buttons
local sendBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
sendBtn:SetSize(150, 30); sendBtn:SetPoint("TOPLEFT", bossDropdown, "BOTTOMLEFT", 2, -28)
sendBtn:SetText("Send to Group")
Skin.Button(sendBtn)

local clearBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
clearBtn:SetSize(100, 30); clearBtn:SetPoint("LEFT", sendBtn, "RIGHT", 12, 0)
clearBtn:SetText("Clear")
clearBtn:SetScript("OnClick", function()
    edit:SetText("")
    edit:ClearFocus()
end)
Skin.Button(clearBtn)

local lastSent = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
lastSent:SetPoint("TOPLEFT", sendBtn, "BOTTOMLEFT", 0, -14)
lastSent:SetWidth(INNER_W); lastSent:SetJustifyH("LEFT")
lastSent:SetTextColor(0.6, 0.6, 0.6)

UpdateSendButton = function()
    sendBtn:SetEnabled(current ~= nil and bossDropdown.selected ~= nil)
end

local function Refresh()
    local info, reason = ReadExportString(edit:GetText())
    local isNew = info and not (current and current.line == info.line)
    current = info
    if isNew then
        -- A new string: start from the boss and difficulty it was exported for.
        bossDropdown.selected = info.encounterID
        if info.difficulty then diffDropdown.selected = info.difficulty end
    end
    bossDropdown:GenerateMenu()
    diffDropdown:GenerateMenu()

    if info then
        local from = info.encounterID and string.format("%s, %s", BossName(info.encounterID),
            DIFFICULTY_LABELS[info.difficulty] or "?") or "no boss"
        status:SetText(string.format("%d reminder%s, exported from %s.", info.count,
            info.count == 1 and "" or "s", from))
        status:SetTextColor(0.55, 1, 0.55)
    elseif reason then
        status:SetText(reason)
        status:SetTextColor(1, 0.45, 0.45)
    else
        status:SetText("")
    end
    UpdateSendButton()
end

edit:SetScript("OnTextChanged", function() Refresh() end)

local function CanSend()
    if C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        return false, "Addon messages are blocked during an encounter. Send the reminders before the pull."
    end
    if IsInGroup() and not (UnitIsGroupLeader("player") or UnitIsGroupAssistant("player")) then
        return false, "Only the group leader or an assistant can send reminders."
    end
    return true
end

sendBtn:SetScript("OnClick", function()
    local encounterID = bossDropdown.selected
    if not (current and encounterID) then return end
    local ok, reason = CanSend()
    if not ok then
        print("Slerne Notes: " .. reason)
        return
    end

    local difficulty = diffDropdown.selected or 2
    local bossName = BossName(encounterID):gsub("\t", " ")
    local payload = table.concat({ PROTOCOL, tostring(encounterID), tostring(difficulty), bossName, current.line }, "\t")
    local chatType, target = SlerneNotes.GetBroadcastChannel()
    local list = SlerneNotes.ChunkMessage(payload)

    local what = string.format("%d reminder%s for %s (%s)", current.count, current.count == 1 and "" or "s",
        bossName, DIFFICULTY_LABELS[difficulty])
    if chatType == "WHISPER" then
        print("Slerne Notes: you're not in a group, so the reminders go to you as a test.")
    end
    print(string.format("Slerne Notes: sending %s (%d part%s)...", what, #list, #list == 1 and "" or "s"))
    SlerneNotes._QueueBroadcast(list, chatType, target, TR_PREFIX,
        "Slerne Notes: reminders sent. Raiders with Slerne Notes Viewer are asked to load them.")
    lastSent:SetText(string.format("Last sent at %s: %s%s.", date("%H:%M"), what,
        chatType == "WHISPER" and ", to you as a test" or ""))
end)

----------------------------------------------------------------------------------------------------
-- How it works

local info = CreateFrame("Frame", nil, tab, "BackdropTemplate")
info:SetSize(460, 500)
info:SetPoint("TOPLEFT", panel, "TOPRIGHT", 20, 0)
Skin.Panel(info)

local infoTitle = info:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
infoTitle:SetPoint("TOP", 0, -14); infoTitle:SetText("How it works")
Skin.Title(infoTitle)

local infoText = info:CreateFontString(nil, "OVERLAY", "GameFontNormal")
infoText:SetPoint("TOPLEFT", 24, -52); infoText:SetWidth(412); infoText:SetJustifyH("LEFT")
infoText:SetSpacing(4)
infoText:SetTextColor(0.9, 0.9, 0.9)
infoText:SetText(table.concat({
    "1. In TimelineReminders, export one boss with Multi-export off, and paste the string here.",
    "2. Pick the boss and difficulty to send it as. They start on what the string was exported for.",
    "3. Press Send to Group. Only the group leader or an assistant can send, and not during an encounter.",
    "",
    "Raiders with Slerne Notes Viewer and TimelineReminders are asked to import it. Importing replaces the reminders in their Default profile for that fight and makes it their active profile. Profiles they made themselves aren't touched.",
    "",
    "Outside a group, the reminders go to you as a test.",
}, "\n"))

tab:SetScript("OnShow", function() Refresh() end)
