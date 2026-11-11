-- AutoPopRelease_GUI.lua
-- Standalone configuration window for AutoPopRelease.
-- WotLK 3.3.5a-safe: no external libraries and no modern BackdropTemplate API.

local addonName = "AutoPopRelease"
local API = _G.AutoPopReleaseAPI
if not API then
    return
end

local VERSION = (type(GetAddOnMetadata) == "function" and GetAddOnMetadata(addonName, "Version")) or "1.06.002"

local ACCENT_R, ACCENT_G, ACCENT_B = 0.20, 1.00, 0.62
local BG_R, BG_G, BG_B = 0.035, 0.045, 0.055
local PANEL_R, PANEL_G, PANEL_B = 0.075, 0.085, 0.095
local MUTED_R, MUTED_G, MUTED_B = 0.58, 0.62, 0.66

local FRAME_BACKDROP = {
    bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
}

local PANEL_BACKDROP = {
    bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local mainFrame
local profileMenu
local profileMenuRows = {}
local pages = {}
local navButtons = {}
local controls = { environments = {} }
local currentPage = "general"
local refreshing = false
local liveRefreshElapsed = 0

local function SetBackdrop(frame, r, g, b, a, br, bg, bb, ba)
    frame:SetBackdrop(PANEL_BACKDROP)
    frame:SetBackdropColor(r or PANEL_R, g or PANEL_G, b or PANEL_B, a or 0.94)
    frame:SetBackdropBorderColor(br or 0.22, bg or 0.24, bb or 0.27, ba or 1)
end

local function SetTextColorMuted(fontString)
    fontString:SetTextColor(MUTED_R, MUTED_G, MUTED_B)
end

local function CreateText(parent, template, text, anchor, relativeTo, relativePoint, x, y, width)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlight")
    fs:SetPoint(anchor or "TOPLEFT", relativeTo or parent, relativePoint or anchor or "TOPLEFT", x or 0, y or 0)
    if width then
        fs:SetWidth(width)
        fs:SetJustifyH("LEFT")
    end
    fs:SetText(text or "")
    return fs
end

local function CreateButton(parent, text, width, height)
    local button = CreateFrame("Button", nil, parent)
    button:SetWidth(width or 110)
    button:SetHeight(height or 24)
    button:EnableMouse(true)
    SetBackdrop(button, 0.10, 0.11, 0.12, 0.98, 0.28, 0.31, 0.34, 1)

    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("CENTER", button, "CENTER", 0, 0)
    label:SetText(text or "Button")
    button.label = label

    button:SetScript("OnEnter", function(self)
        if self:IsEnabled() then
            self:SetBackdropColor(0.13, 0.15, 0.16, 1)
            self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.80)
        end
    end)
    button:SetScript("OnLeave", function(self)
        if self.selected then
            self:SetBackdropColor(0.07, 0.16, 0.12, 1)
            self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        else
            self:SetBackdropColor(0.10, 0.11, 0.12, 0.98)
            self:SetBackdropBorderColor(0.28, 0.31, 0.34, 1)
        end
    end)

    return button
end

local function CreateSection(parent, title, x, y, width, height)
    local section = CreateFrame("Frame", nil, parent)
    section:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    section:SetWidth(width)
    section:SetHeight(height)
    SetBackdrop(section, PANEL_R, PANEL_G, PANEL_B, 0.78, 0.18, 0.20, 0.23, 1)

    local header = CreateText(section, "GameFontNormal", title, "TOPLEFT", section, "TOPLEFT", 14, -12)
    header:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B)

    local line = section:CreateTexture(nil, "ARTWORK")
    line:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    line:SetPoint("TOPLEFT", section, "TOPLEFT", 12, -34)
    line:SetPoint("TOPRIGHT", section, "TOPRIGHT", -12, -34)
    line:SetHeight(1)
    line:SetVertexColor(0.25, 0.28, 0.30, 0.7)

    section.header = header
    return section
end

local function CreateCheckRow(parent, labelText, descriptionText, x, y, onClick)
    local row = CreateFrame("Frame", nil, parent)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    row:SetWidth(parent:GetWidth() - x - 16)
    row:SetHeight(descriptionText and 54 or 30)

    local check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    check:SetPoint("TOPLEFT", row, "TOPLEFT", -2, 1)
    check:SetWidth(26)
    check:SetHeight(26)
    check:SetScript("OnClick", function(self)
        if refreshing then return end
        if onClick then
            onClick(self:GetChecked() and true or false)
        end
    end)

    local label = CreateText(row, "GameFontHighlight", labelText, "TOPLEFT", row, "TOPLEFT", 29, -2)
    label:SetTextColor(0.94, 0.95, 0.96)

    if descriptionText then
        local desc = CreateText(row, "GameFontHighlightSmall", descriptionText, "TOPLEFT", label, "BOTTOMLEFT", 0, -4, row:GetWidth() - 38)
        SetTextColorMuted(desc)
    end

    row.check = check
    row.label = label
    return row
end

local function CreatePage(parent, title, subtitle)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints(parent)
    page:Hide()

    local titleText = CreateText(page, "GameFontNormalLarge", title, "TOPLEFT", page, "TOPLEFT", 18, -18)
    titleText:SetTextColor(0.96, 0.97, 0.98)

    local subtitleText = CreateText(page, "GameFontHighlightSmall", subtitle, "TOPLEFT", titleText, "BOTTOMLEFT", 0, -7, 560)
    SetTextColorMuted(subtitleText)

    page.titleText = titleText
    page.subtitleText = subtitleText
    return page
end

local function FormatOnOff(value)
    return value and "|cff55ff99ON|r" or "|cffff6b6bOFF|r"
end

local function FormatServerTimer(value)
    if value == -1 then
        return "None reported"
    elseif value and value > 0 then
        return API.FormatDelay(value)
    end
    return "Not active"
end

local function RefreshLiveStatus()
    if not mainFrame or not mainFrame:IsShown() then
        return
    end

    local state = API.GetState()
    if not state or not state.profile then
        return
    end

    if controls.headerProfileText then
        controls.headerProfileText:SetText(state.currentProfile or "Default")
    end

    if controls.statusPillText and controls.statusPill then
        if state.profile.enabled then
            controls.statusPillText:SetText("ENABLED")
            controls.statusPill:SetBackdropColor(0.05, 0.18, 0.12, 0.95)
            controls.statusPill:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.95)
            controls.statusPillText:SetTextColor(0.55, 1, 0.72)
        else
            controls.statusPillText:SetText("DISABLED")
            controls.statusPill:SetBackdropColor(0.18, 0.07, 0.07, 0.95)
            controls.statusPill:SetBackdropBorderColor(0.9, 0.3, 0.3, 0.95)
            controls.statusPillText:SetTextColor(1, 0.55, 0.55)
        end
    end

    if controls.liveArea then
        controls.liveArea:SetText("Current area: |cffffffff" .. (state.environmentName or "Unknown") .. "|r")
    end
    if controls.liveGroup then
        controls.liveGroup:SetText("Grouped: " .. (state.grouped and "|cffffcc66Yes|r" or "|cff55ff99No|r"))
    end
    if controls.liveSelfRes then
        controls.liveSelfRes:SetText("Self-resurrection: " .. (state.selfResText and ("|cffffcc66" .. state.selfResText .. "|r") or "|cff55ff99None available|r"))
    end
    if controls.liveServer then
        controls.liveServer:SetText("Server forced-release timer: |cffffffff" .. FormatServerTimer(state.serverReleaseRemaining) .. "|r")
    end
    if controls.livePending then
        if state.releasePending then
            local text = "Pending auto-release: |cffffffff" .. API.FormatDelay(math.max(0, state.releaseRemaining or 0)) .. "|r"
            if state.holdReason then
                text = text .. "\n|cffffcc66Held: " .. state.holdReason .. "|r"
            elseif state.releaseAttemptInFlight then
                text = text .. "\n|cff55ff99Release request sent; awaiting confirmation.|r"
            end
            controls.livePending:SetText(text)
        else
            controls.livePending:SetText("Pending auto-release: |cff9aa1a8None|r")
        end
    end

    if controls.footerStatus then
        local areaAllowed = state.profile.environments and state.profile.environments[state.environmentKey]
        controls.footerStatus:SetText("Profile: |cffffffff" .. (state.currentProfile or "Default") .. "|r   -   " .. (state.environmentName or "Unknown") .. ": " .. (areaAllowed and "|cff55ff99allowed|r" or "|cffff6b6bblocked|r"))
    end
end

local function RefreshProfileMenu()
    if not profileMenu then return end

    local names = API.GetProfileNames()
    local total = #names
    local rowHeight = 24
    local visibleRows = math.min(total, 8)
    local menuHeight = math.max(38, visibleRows * rowHeight + 14)
    profileMenu:SetHeight(menuHeight)

    local content = profileMenu.content
    content:SetHeight(math.max(1, total * rowHeight + 2))

    local state = API.GetState()
    for i, name in ipairs(names) do
        local row = profileMenuRows[i]
        if not row then
            row = CreateButton(content, "", 184, 22)
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((i - 1) * rowHeight))
            row:SetScript("OnClick", function(self)
                local profileName = self.profileName
                if profileName then
                    API.SwitchProfile(profileName)
                    profileMenu:Hide()
                end
            end)
            profileMenuRows[i] = row
        end
        row.profileName = name
        row.label:SetText(name)
        row.selected = false
        row:SetBackdropColor(0.08, 0.09, 0.10, 0.98)
        row:SetBackdropBorderColor(0.18, 0.20, 0.22, 1)
        if state and state.currentProfile == name then
            row.selected = true
            row:SetBackdropColor(0.07, 0.16, 0.12, 1)
            row:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        end
        row:Show()
    end

    for i = total + 1, #profileMenuRows do
        profileMenuRows[i]:Hide()
    end
end

local function ShowPage(key)
    if not pages[key] then return end
    currentPage = key
    for name, page in pairs(pages) do
        if name == key then page:Show() else page:Hide() end
    end
    for name, button in pairs(navButtons) do
        button.selected = (name == key)
        if button.selected then
            button:SetBackdropColor(0.07, 0.16, 0.12, 1)
            button:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
            button.label:SetTextColor(0.72, 1, 0.84)
        else
            button:SetBackdropColor(0.07, 0.08, 0.09, 0.94)
            button:SetBackdropBorderColor(0.17, 0.19, 0.21, 1)
            button.label:SetTextColor(0.80, 0.82, 0.84)
        end
    end
end

local function RefreshAll()
    if not mainFrame then return end

    refreshing = true
    local state = API.GetState()
    if not state or not state.profile then
        refreshing = false
        return
    end
    local profile = state.profile

    if controls.masterCheck then controls.masterCheck:SetChecked(profile.enabled) end
    if controls.delaySlider then controls.delaySlider:SetValue(profile.delay or 0) end
    if controls.delayValue then controls.delayValue:SetText(API.FormatDelay(profile.delay or 0)) end

    for key, row in pairs(controls.environments) do
        if row and row.check then
            row.check:SetChecked(profile.environments and profile.environments[key])
        end
    end

    if controls.groupCheck then controls.groupCheck:SetChecked(profile.disableWhileGrouped) end
    if controls.selfResCheck then controls.selfResCheck:SetChecked(profile.protectSelfRes) end
    if controls.feedbackCheck then controls.feedbackCheck:SetChecked(profile.feedback) end

    if controls.profileCurrent then
        controls.profileCurrent:SetText("Active profile: |cffffffff" .. (state.currentProfile or "Default") .. "|r")
    end
    if controls.profileHeaderButton then
        controls.profileHeaderButton.label:SetText(state.currentProfile or "Default")
    end
    if controls.profilePageSelector then
        controls.profilePageSelector.label:SetText(state.currentProfile or "Default")
    end

    local isDefault = string.lower(state.currentProfile or "default") == "default"
    if controls.renameProfileButton then
        if isDefault then
            controls.renameProfileButton:Disable()
            controls.renameProfileButton:SetAlpha(0.42)
        else
            controls.renameProfileButton:Enable()
            controls.renameProfileButton:SetAlpha(1)
        end
    end
    if controls.deleteProfileButton then
        if isDefault then
            controls.deleteProfileButton:Disable()
            controls.deleteProfileButton:SetAlpha(0.42)
        else
            controls.deleteProfileButton:Enable()
            controls.deleteProfileButton:SetAlpha(1)
        end
    end

    refreshing = false
    RefreshLiveStatus()
    if profileMenu and profileMenu:IsShown() then
        RefreshProfileMenu()
    end
end

_G.AutoPopReleaseGUI_Refresh = RefreshAll

local function CreateProfileMenu(parentButton)
    local menu = CreateFrame("Frame", addonName .. "StandaloneProfileMenu", mainFrame)
    menu:SetWidth(230)
    menu:SetHeight(120)
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:SetFrameLevel(mainFrame:GetFrameLevel() + 30)
    menu:SetPoint("TOPRIGHT", parentButton, "BOTTOMRIGHT", 0, -4)
    SetBackdrop(menu, 0.035, 0.045, 0.055, 0.99, ACCENT_R, ACCENT_G, ACCENT_B, 0.80)
    menu:Hide()

    local scroll = CreateFrame("ScrollFrame", addonName .. "StandaloneProfileScroll", menu, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", menu, "TOPLEFT", 10, -8)
    scroll:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", -28, 8)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetWidth(184)
    content:SetHeight(1)
    scroll:SetScrollChild(content)

    menu.scroll = scroll
    menu.content = content
    profileMenu = menu
end

local function SaveWindowPosition()
    if not mainFrame or type(AutoPopReleaseDB) ~= "table" then return end
    local x, y = mainFrame:GetCenter()
    local ux, uy = UIParent:GetCenter()
    if not x or not y or not ux or not uy then return end
    AutoPopReleaseDB.gui = AutoPopReleaseDB.gui or {}
    AutoPopReleaseDB.gui.x = math.floor((x - ux) + 0.5)
    AutoPopReleaseDB.gui.y = math.floor((y - uy) + 0.5)
end

local function RestoreWindowPosition()
    if not mainFrame then return end
    mainFrame:ClearAllPoints()
    if type(AutoPopReleaseDB) == "table" and type(AutoPopReleaseDB.gui) == "table" then
        local x = tonumber(AutoPopReleaseDB.gui.x) or 0
        local y = tonumber(AutoPopReleaseDB.gui.y) or 0
        mainFrame:SetPoint("CENTER", UIParent, "CENTER", x, y)
    else
        mainFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    end
end

local function CreateGeneralPage(content)
    local page = CreatePage(content, "General", "Core release behavior and a live view of the current death-state rules.")
    pages.general = page

    local releaseSection = CreateSection(page, "Automatic Release", 18, -76, 565, 205)

    local master = CreateCheckRow(releaseSection, "Enable automatic release", "Master switch for the active profile. Disabling it immediately cancels any pending automatic release.", 14, -48, function(value)
        API.SetEnabled(value, true)
    end)
    controls.masterCheck = master.check

    local delayLabel = CreateText(releaseSection, "GameFontHighlight", "Release delay", "TOPLEFT", releaseSection, "TOPLEFT", 18, -115)
    local delayValue = CreateText(releaseSection, "GameFontNormal", "0.5 seconds", "TOPRIGHT", releaseSection, "TOPRIGHT", -18, -115)
    delayValue:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B)
    controls.delayValue = delayValue

    local slider = CreateFrame("Slider", addonName .. "StandaloneDelaySlider", releaseSection, "OptionsSliderTemplate")
    slider:SetPoint("TOPLEFT", releaseSection, "TOPLEFT", 24, -146)
    slider:SetWidth(510)
    slider:SetMinMaxValues(0, API.maxDelay or 360)
    slider:SetValueStep(0.1)
    _G[slider:GetName() .. "Low"]:SetText("0s")
    _G[slider:GetName() .. "High"]:SetText("6m")
    _G[slider:GetName() .. "Text"]:SetText("")
    slider:SetScript("OnValueChanged", function(self, value)
        local rounded = math.floor((value or 0) * 10 + 0.5) / 10
        if controls.delayValue then
            controls.delayValue:SetText(API.FormatDelay(rounded))
        end
    end)
    slider:SetScript("OnMouseUp", function(self)
        if refreshing then return end
        API.SetDelay(self:GetValue(), true)
        RefreshAll()
    end)
    controls.delaySlider = slider

    local presetDefs = {
        { "Instant", 0 }, { "0.5s", 0.5 }, { "5s", 5 }, { "30s", 30 }, { "1m", 60 }, { "6m", 360 },
    }
    local previous
    for i, def in ipairs(presetDefs) do
        local presetLabel = def[1]
        local presetValue = def[2]
        local b = CreateButton(releaseSection, presetLabel, 70, 22)
        if i == 1 then
            b:SetPoint("TOPLEFT", releaseSection, "TOPLEFT", 18, -174)
        else
            b:SetPoint("LEFT", previous, "RIGHT", 7, 0)
        end
        b:SetScript("OnClick", function()
            API.SetDelay(presetValue, true)
            RefreshAll()
        end)
        previous = b
    end

    local liveSection = CreateSection(page, "Live Status", 18, -287, 565, 198)
    controls.liveArea = CreateText(liveSection, "GameFontHighlight", "Current area:", "TOPLEFT", liveSection, "TOPLEFT", 16, -48)
    controls.liveGroup = CreateText(liveSection, "GameFontHighlight", "Grouped:", "TOPLEFT", liveSection, "TOPLEFT", 16, -73)
    controls.liveSelfRes = CreateText(liveSection, "GameFontHighlight", "Self-resurrection:", "TOPLEFT", liveSection, "TOPLEFT", 16, -98, 520)
    controls.liveServer = CreateText(liveSection, "GameFontHighlight", "Server forced-release timer:", "TOPLEFT", liveSection, "TOPLEFT", 16, -123, 520)
    controls.livePending = CreateText(liveSection, "GameFontHighlight", "Pending auto-release:", "TOPLEFT", liveSection, "TOPLEFT", 16, -150, 520)
end

local function CreateEnvironmentPage(content)
    local page = CreatePage(content, "Release Rules", "Choose exactly where the active profile is allowed to release your spirit automatically.")
    pages.environments = page

    local section = CreateSection(page, "Allowed Environments", 18, -76, 565, 332)
    local defs = {
        { "world", "Open world", "Normal outdoor and city zones. Enabled in the Default profile." },
        { "party", "5-player dungeons", "Disabled by default so a healer or combat resurrection can still save the run." },
        { "raid", "Raids", "Disabled by default. Auto-releasing during raid encounters is usually undesirable." },
        { "pvp", "Battlegrounds", "Enabled by default. Battleground insignia/forced-release behavior is also handled safely." },
        { "arena", "Arenas", "Disabled by default." },
    }

    local y = -48
    for _, def in ipairs(defs) do
        local key = def[1]
        local row = CreateCheckRow(section, def[2], def[3], 14, y, function(value)
            API.SetEnvironment(key, value, true)
            RefreshAll()
        end)
        controls.environments[key] = row
        y = y - 55
    end

    local hintSection = CreateSection(page, "Rule Priority", 18, -420, 565, 68)
    local hint = CreateText(hintSection, "GameFontHighlightSmall", "Environment rules are checked before release. Group safety can still block an otherwise allowed area; resurrection/falling safeguards can temporarily hold a pending release.", "TOPLEFT", hintSection, "TOPLEFT", 16, -43, 525)
    SetTextColorMuted(hint)
end

local function CreateSafetyPage(content)
    local page = CreatePage(content, "Safety", "Profile-specific protection plus the always-on death-state safeguards introduced in v1.05.000.")
    pages.safety = page

    local profileSection = CreateSection(page, "Profile Safety", 18, -76, 565, 228)
    local groupRow = CreateCheckRow(profileSection, "Disable auto-release while grouped", "Extra protection for open-world parties and any grouped situation, even when the current environment is otherwise allowed.", 14, -48, function(value)
        API.SetGroupSafety(value, true)
        RefreshAll()
    end)
    controls.groupCheck = groupRow.check

    local selfResRow = CreateCheckRow(profileSection, "Protect available self-resurrection", "Pauses automatic release while Soulstone, Reincarnation, or another HasSoulstone()-reported self-resurrection is available.", 14, -112, function(value)
        API.SetSelfResProtection(value, true)
        RefreshAll()
    end)
    controls.selfResCheck = selfResRow.check

    local feedbackRow = CreateCheckRow(profileSection, "Show countdown/status feedback in chat", "Shows queue, hold, cancel and 5-4-3-2-1 countdown messages.", 14, -176, function(value)
        API.SetFeedback(value, true)
        RefreshAll()
    end)
    controls.feedbackCheck = feedbackRow.check

    local alwaysSection = CreateSection(page, "Always-on Safeguards", 18, -312, 565, 180)
    local items = {
        "Incoming resurrection offers suspend the countdown instead of destroying it.",
        "Priest Spirit of Redemption / intermediate death states are never treated as releasable corpses.",
        "Release waits while the corpse is falling or the client temporarily refuses release.",
        "RepopMe() is verified and retried safely instead of assuming the server accepted it.",
        "Reload/reconnect while dead reconciles the death state and resumes safely.",
    }
    local y = -48
    for _, text in ipairs(items) do
        local bullet = CreateText(alwaysSection, "GameFontHighlightSmall", "-  " .. text, "TOPLEFT", alwaysSection, "TOPLEFT", 18, y, 520)
        bullet:SetTextColor(0.78, 0.81, 0.84)
        y = y - 27
    end
end

local function CreateProfilesPage(content)
    local page = CreatePage(content, "Profiles", "Global profiles only. AutoPopRelease never creates a profile just because you log another character.")
    pages.profiles = page

    local section = CreateSection(page, "Profile Management", 18, -76, 565, 300)
    controls.profileCurrent = CreateText(section, "GameFontHighlight", "Active profile:", "TOPLEFT", section, "TOPLEFT", 16, -50, 520)

    local selector = CreateButton(section, "Default", 220, 26)
    selector:SetPoint("TOPLEFT", section, "TOPLEFT", 16, -80)
    selector:SetScript("OnClick", function()
        if profileMenu:IsShown() then
            profileMenu:Hide()
        else
            RefreshProfileMenu()
            profileMenu:ClearAllPoints()
            profileMenu:SetPoint("TOPLEFT", selector, "BOTTOMLEFT", 0, -4)
            profileMenu:Show()
        end
    end)
    controls.profilePageSelector = selector

    local nameLabel = CreateText(section, "GameFontNormalSmall", "Profile name", "TOPLEFT", section, "TOPLEFT", 16, -126)
    local edit = CreateFrame("EditBox", addonName .. "StandaloneProfileEdit", section, "InputBoxTemplate")
    edit:SetPoint("TOPLEFT", nameLabel, "BOTTOMLEFT", 5, -7)
    edit:SetWidth(220)
    edit:SetHeight(24)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(32)
    edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    edit:SetScript("OnEnterPressed", function(self)
        local name = self:GetText() or ""
        if API.CreateProfile(name) then
            self:SetText("")
            self:ClearFocus()
            RefreshAll()
        end
    end)
    controls.profileEdit = edit

    local create = CreateButton(section, "Create", 92, 24)
    create:SetPoint("TOPLEFT", section, "TOPLEFT", 16, -190)
    create:SetScript("OnClick", function()
        if API.CreateProfile(edit:GetText() or "") then
            edit:SetText("")
            edit:ClearFocus()
            RefreshAll()
        end
    end)

    local duplicate = CreateButton(section, "Duplicate", 92, 24)
    duplicate:SetPoint("LEFT", create, "RIGHT", 8, 0)
    duplicate:SetScript("OnClick", function()
        API.DuplicateProfile("")
        RefreshAll()
    end)

    local rename = CreateButton(section, "Rename", 92, 24)
    rename:SetPoint("LEFT", duplicate, "RIGHT", 8, 0)
    rename:SetScript("OnClick", function()
        if API.RenameProfile(edit:GetText() or "") then
            edit:SetText("")
            edit:ClearFocus()
            RefreshAll()
        end
    end)
    controls.renameProfileButton = rename

    local delete = CreateButton(section, "Delete", 92, 24)
    delete:SetPoint("LEFT", rename, "RIGHT", 8, 0)
    delete:SetScript("OnClick", function()
        local state = API.GetState()
        if state and state.currentProfile then
            API.DeleteProfile(state.currentProfile)
            RefreshAll()
        end
    end)
    controls.deleteProfileButton = delete

    local reset = CreateButton(section, "Reset Active Profile", 192, 24)
    reset:SetPoint("TOPLEFT", create, "BOTTOMLEFT", 0, -12)
    reset:SetScript("OnClick", function()
        API.ResetProfile()
        RefreshAll()
    end)

    local hint = CreateText(section, "GameFontHighlightSmall", "New profiles copy the active profile. Default cannot be renamed or deleted. Profiles are shared by every character on the account and are only created when you explicitly create them.", "TOPLEFT", reset, "BOTTOMLEFT", 0, -14, 520)
    SetTextColorMuted(hint)

    local storageSection = CreateSection(page, "Storage Model", 18, -390, 565, 94)
    local storage = CreateText(storageSection, "GameFontHighlightSmall", "SavedVariables are global (AutoPopReleaseDB). Changing characters keeps the same active profile instead of silently creating character-named profiles.", "TOPLEFT", storageSection, "TOPLEFT", 16, -44, 520)
    storage:SetTextColor(0.78, 0.81, 0.84)
end

local function CreateMainFrame()
    if mainFrame then return end

    local frame = CreateFrame("Frame", addonName .. "StandaloneFrame", UIParent)
    frame:SetWidth(780)
    frame:SetHeight(610)
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:SetBackdrop(FRAME_BACKDROP)
    frame:SetBackdropColor(BG_R, BG_G, BG_B, 0.98)
    frame:SetBackdropBorderColor(0.16, 0.18, 0.20, 1)
    frame:Hide()
    mainFrame = frame

    RestoreWindowPosition()

    if type(UISpecialFrames) == "table" then
        table.insert(UISpecialFrames, frame:GetName())
    end

    local accent = frame:CreateTexture(nil, "ARTWORK")
    accent:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    accent:SetPoint("TOPLEFT", frame, "TOPLEFT", 7, -7)
    accent:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -7, -7)
    accent:SetHeight(3)
    accent:SetVertexColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)

    local header = CreateFrame("Frame", nil, frame)
    header:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -11)
    header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -11)
    header:SetHeight(50)
    header:EnableMouse(true)
    header:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            frame:StartMoving()
        end
    end)
    header:SetScript("OnMouseUp", function()
        frame:StopMovingOrSizing()
        SaveWindowPosition()
    end)

    local title = CreateText(header, "GameFontNormalLarge", addonName, "LEFT", header, "LEFT", 14, 4)
    title:SetTextColor(0.96, 0.98, 0.99)
    local version = CreateText(header, "GameFontHighlightSmall", "v" .. tostring(VERSION) .. "  -  WotLK 3.3.5a", "TOPLEFT", title, "BOTTOMLEFT", 1, -3)
    SetTextColorMuted(version)

    local statusPill = CreateFrame("Frame", nil, header)
    statusPill:SetPoint("RIGHT", header, "RIGHT", -260, 0)
    statusPill:SetWidth(82)
    statusPill:SetHeight(24)
    SetBackdrop(statusPill, 0.05, 0.18, 0.12, 0.95, ACCENT_R, ACCENT_G, ACCENT_B, 0.95)
    local statusText = CreateText(statusPill, "GameFontNormalSmall", "ENABLED", "CENTER", statusPill, "CENTER", 0, 0)
    controls.statusPill = statusPill
    controls.statusPillText = statusText

    local profileButton = CreateButton(header, "Default", 174, 26)
    profileButton:SetPoint("RIGHT", header, "RIGHT", -56, 0)
    profileButton:SetScript("OnClick", function()
        if profileMenu:IsShown() then
            profileMenu:Hide()
        else
            RefreshProfileMenu()
            profileMenu:ClearAllPoints()
            profileMenu:SetPoint("TOPRIGHT", profileButton, "BOTTOMRIGHT", 0, -4)
            profileMenu:Show()
        end
    end)
    controls.profileHeaderButton = profileButton
    controls.headerProfileText = profileButton.label

    local close = CreateFrame("Button", nil, header, "UIPanelCloseButton")
    close:SetPoint("RIGHT", header, "RIGHT", -8, 0)
    close:SetScript("OnClick", function() frame:Hide() end)

    CreateProfileMenu(profileButton)

    local sidebar = CreateFrame("Frame", nil, frame)
    sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -66)
    sidebar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 44)
    sidebar:SetWidth(150)
    SetBackdrop(sidebar, 0.045, 0.052, 0.058, 0.96, 0.14, 0.16, 0.18, 1)

    local navTitle = CreateText(sidebar, "GameFontNormalSmall", "CONFIGURATION", "TOPLEFT", sidebar, "TOPLEFT", 14, -14)
    navTitle:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B)

    local navDefs = {
        { "general", "General" },
        { "environments", "Release Rules" },
        { "safety", "Safety" },
        { "profiles", "Profiles" },
    }
    local previous
    for i, def in ipairs(navDefs) do
        local key, label = def[1], def[2]
        local button = CreateButton(sidebar, label, 124, 32)
        if _G.GameFontHighlight then button.label:SetFontObject(_G.GameFontHighlight) end
        if i == 1 then
            button:SetPoint("TOPLEFT", navTitle, "BOTTOMLEFT", 0, -14)
        else
            button:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -8)
        end
        button:SetScript("OnClick", function()
            profileMenu:Hide()
            ShowPage(key)
        end)
        navButtons[key] = button
        previous = button
    end

    local sidebarHint = CreateText(sidebar, "GameFontHighlightSmall", "Global profiles\nNo automatic\ncharacter profiles", "BOTTOMLEFT", sidebar, "BOTTOMLEFT", 14, 16, 120)
    SetTextColorMuted(sidebarHint)

    local content = CreateFrame("Frame", nil, frame)
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", 170, -66)
    content:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 44)
    SetBackdrop(content, 0.045, 0.052, 0.058, 0.65, 0.13, 0.15, 0.17, 1)

    CreateGeneralPage(content)
    CreateEnvironmentPage(content)
    CreateSafetyPage(content)
    CreateProfilesPage(content)

    local footer = CreateFrame("Frame", nil, frame)
    footer:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 10)
    footer:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 10)
    footer:SetHeight(28)

    local footerStatus = CreateText(footer, "GameFontHighlightSmall", "", "LEFT", footer, "LEFT", 4, 0, 350)
    SetTextColorMuted(footerStatus)
    controls.footerStatus = footerStatus

    local oldOptions = CreateButton(footer, "Blizzard Options", 118, 24)
    oldOptions:SetPoint("RIGHT", footer, "RIGHT", -228, 0)
    oldOptions:SetScript("OnClick", function()
        profileMenu:Hide()
        API.OpenBlizzardOptions()
    end)

    local chatStatus = CreateButton(footer, "Status to Chat", 104, 24)
    chatStatus:SetPoint("LEFT", oldOptions, "RIGHT", 8, 0)
    chatStatus:SetScript("OnClick", function()
        API.PrintStatus()
    end)

    local closeFooter = CreateButton(footer, "Close", 100, 24)
    closeFooter:SetPoint("LEFT", chatStatus, "RIGHT", 8, 0)
    closeFooter:SetScript("OnClick", function() frame:Hide() end)

    frame:SetScript("OnShow", function()
        profileMenu:Hide()
        RefreshAll()
        ShowPage(currentPage)
    end)
    frame:SetScript("OnHide", function()
        if profileMenu then profileMenu:Hide() end
    end)
    frame:SetScript("OnUpdate", function(_, elapsed)
        liveRefreshElapsed = liveRefreshElapsed + elapsed
        if liveRefreshElapsed >= 0.25 then
            liveRefreshElapsed = 0
            RefreshLiveStatus()
        end
    end)

    ShowPage(currentPage)
    RefreshAll()
end

_G.AutoPopRelease_OpenStandalone = function()
    CreateMainFrame()
    mainFrame:Show()
    RefreshAll()
end
