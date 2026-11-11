-- AutoPopRelease.lua
-- Automatically releases spirit after death with configurable safety rules.
-- Designed for WotLK 3.3.5a private servers where RepopMe() is permitted.
-- v1.06.000 adds a standalone configuration GUI while preserving the Blizzard Interface panel.

local addonName = "AutoPopRelease"
local frame = CreateFrame("Frame", addonName .. "Frame")

local PROFILE_DEFAULTS = {
    enabled = true,
    delay = 0.5,
    disableWhileGrouped = false,
    protectSelfRes = true,
    feedback = true,
    environments = {
        world = true,
        party = false,
        raid = false,
        pvp = true,
        arena = false,
    },
}

-- Standard WoW auto-release occurs after 6 minutes. Private servers may
-- override that behavior, but delays beyond this point normally have no
-- practical effect because the server/client will release the player first.
local MAX_DELAY = 360
local RELEASE_RETRY_INTERVAL = 1.0
local RESURRECT_EVENT_GRACE = 0.25
local RESURRECT_FALLBACK_TIMEOUT = 60

-- A pending release is kept as a small state machine rather than being
-- discarded as soon as RepopMe() is called. This lets us suspend safely for
-- self-resurrection, incoming resurrection, Spirit of Redemption/final-death
-- transitions, falling, and temporary server refusal, then retry when safe.
local releasePending = false
local releaseRemaining = 0
local releaseAttemptInFlight = false
local releaseRetryRemaining = 0
local releaseAttemptAnnounced = false
local releaseFailureAnnounced = false
local lastCountdownSecond
local lastHoldReason
local resurrectionOfferPending = false
local resurrectionOfferElapsed = 0
local reconcileRemaining

local optionsPanel
local optionsScrollFrame
local optionsContent
local enabledCheck
local delaySlider
local delayValueText
local profileDropdown
local newProfileEditBox
local deleteProfileButton
local renameProfileButton
local currentProfileText
local groupSafetyCheck
local selfResCheck
local feedbackCheck
local environmentChecks = {}

local function Trim(text)
    return (text or ""):match("^%s*(.-)%s*$")
end

local function Print(message)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99" .. addonName .. "|r - " .. message)
end

local function CopyProfile(source)
    source = type(source) == "table" and source or PROFILE_DEFAULTS
    local result = {
        enabled = source.enabled ~= false,
        delay = tonumber(source.delay) or PROFILE_DEFAULTS.delay,
        disableWhileGrouped = source.disableWhileGrouped == true,
        protectSelfRes = source.protectSelfRes ~= false,
        feedback = source.feedback ~= false,
        environments = {},
    }

    if result.delay < 0 then
        result.delay = 0
    elseif result.delay > MAX_DELAY then
        result.delay = MAX_DELAY
    end

    local sourceEnvironments = type(source.environments) == "table" and source.environments or {}
    for key, defaultValue in pairs(PROFILE_DEFAULTS.environments) do
        if type(sourceEnvironments[key]) == "boolean" then
            result.environments[key] = sourceEnvironments[key]
        else
            result.environments[key] = defaultValue
        end
    end

    return result
end

local function ValidateProfile(profile)
    if type(profile) ~= "table" then
        return CopyProfile(PROFILE_DEFAULTS)
    end

    if type(profile.enabled) ~= "boolean" then
        profile.enabled = PROFILE_DEFAULTS.enabled
    end

    local delay = tonumber(profile.delay)
    if not delay then
        delay = PROFILE_DEFAULTS.delay
    end
    if delay < 0 then
        delay = 0
    elseif delay > MAX_DELAY then
        delay = MAX_DELAY
    end
    profile.delay = math.floor(delay * 10 + 0.5) / 10

    if type(profile.disableWhileGrouped) ~= "boolean" then
        profile.disableWhileGrouped = PROFILE_DEFAULTS.disableWhileGrouped
    end
    if type(profile.protectSelfRes) ~= "boolean" then
        profile.protectSelfRes = PROFILE_DEFAULTS.protectSelfRes
    end
    if type(profile.feedback) ~= "boolean" then
        profile.feedback = PROFILE_DEFAULTS.feedback
    end

    if type(profile.environments) ~= "table" then
        profile.environments = {}
    end
    for key, defaultValue in pairs(PROFILE_DEFAULTS.environments) do
        if type(profile.environments[key]) ~= "boolean" then
            profile.environments[key] = defaultValue
        end
    end

    return profile
end

local function InitializeDB()
    if type(AutoPopReleaseDB) ~= "table" then
        AutoPopReleaseDB = {}
    end

    -- Migration path for the older flat settings layout. This is mainly useful
    -- if a global copy of an older SavedVariables table exists. v1.02.000 used
    -- per-character SavedVariables, so those files are intentionally not used
    -- to auto-create character-named profiles.
    if type(AutoPopReleaseDB.profiles) ~= "table" then
        local migratedProfile
        if type(AutoPopReleaseDB.enabled) == "boolean"
            or tonumber(AutoPopReleaseDB.delay)
            or type(AutoPopReleaseDB.environments) == "table" then
            migratedProfile = CopyProfile(AutoPopReleaseDB)
        end

        AutoPopReleaseDB = {
            currentProfile = "Default",
            profiles = {
                Default = migratedProfile or CopyProfile(PROFILE_DEFAULTS),
            },
        }
    end

    if type(AutoPopReleaseDB.profiles.Default) ~= "table" then
        AutoPopReleaseDB.profiles.Default = CopyProfile(PROFILE_DEFAULTS)
    end

    for name, profile in pairs(AutoPopReleaseDB.profiles) do
        if type(name) == "string" and name ~= "" then
            AutoPopReleaseDB.profiles[name] = ValidateProfile(profile)
        else
            AutoPopReleaseDB.profiles[name] = nil
        end
    end

    if type(AutoPopReleaseDB.currentProfile) ~= "string"
        or type(AutoPopReleaseDB.profiles[AutoPopReleaseDB.currentProfile]) ~= "table" then
        AutoPopReleaseDB.currentProfile = "Default"
    end
end

local function GetActiveProfile()
    InitializeDB()
    return AutoPopReleaseDB.profiles[AutoPopReleaseDB.currentProfile]
end

local function SortedProfileNames()
    InitializeDB()
    local names = {}
    for name in pairs(AutoPopReleaseDB.profiles) do
        table.insert(names, name)
    end
    table.sort(names, function(a, b)
        return string.lower(a) < string.lower(b)
    end)
    return names
end

local function FindProfileName(name)
    InitializeDB()
    local wanted = string.lower(Trim(name))
    if wanted == "" then
        return nil
    end
    for profileName in pairs(AutoPopReleaseDB.profiles) do
        if string.lower(profileName) == wanted then
            return profileName
        end
    end
    return nil
end

local function GetEnvironmentKey()
    if type(IsInInstance) == "function" then
        local inInstance, instanceType = IsInInstance()
        if inInstance then
            if instanceType == "party" then
                return "party"
            elseif instanceType == "raid" then
                return "raid"
            elseif instanceType == "pvp" then
                return "pvp"
            elseif instanceType == "arena" then
                return "arena"
            end
        end
    end
    return "world"
end

local function EnvironmentName(key)
    if key == "party" then
        return "5-player dungeon"
    elseif key == "raid" then
        return "raid"
    elseif key == "pvp" then
        return "battleground"
    elseif key == "arena" then
        return "arena"
    end
    return "open world"
end

local function IsEnvironmentEnabled()
    local profile = GetActiveProfile()
    local key = GetEnvironmentKey()
    return profile.environments[key] and true or false, key
end

local function IsPlayerGrouped()
    if type(GetNumRaidMembers) == "function" and (GetNumRaidMembers() or 0) > 0 then
        return true
    end
    if type(GetNumPartyMembers) == "function" and (GetNumPartyMembers() or 0) > 0 then
        return true
    end
    return false
end

local function Feedback(message)
    local profile = GetActiveProfile()
    if profile.feedback then
        Print(message)
    end
end

local function ResetReleaseState()
    releasePending = false
    releaseRemaining = 0
    releaseAttemptInFlight = false
    releaseRetryRemaining = 0
    releaseAttemptAnnounced = false
    releaseFailureAnnounced = false
    lastCountdownSecond = nil
    lastHoldReason = nil
end

local function CancelPendingRelease(reason)
    local wasPending = releasePending
    ResetReleaseState()
    if wasPending and reason then
        Feedback("auto-release cancelled: " .. reason .. ".")
    end
end

local function CompletePendingRelease()
    ResetReleaseState()
    resurrectionOfferPending = false
    resurrectionOfferElapsed = 0
end

local function IsPlayerDeadOrGhost()
    if type(UnitIsDeadOrGhost) == "function" then
        return UnitIsDeadOrGhost("player") and true or false
    end
    return false
end

local function IsPlayerGhost()
    if type(UnitIsGhost) == "function" then
        return UnitIsGhost("player") and true or false
    end
    return false
end

local function GetSelfResurrectionText()
    if type(HasSoulstone) ~= "function" then
        return nil
    end

    local ok, text = pcall(HasSoulstone)
    if ok and text and text ~= "" then
        return tostring(text)
    end
    return nil
end

local function IsPlayerFallingBlocked()
    if type(IsFalling) ~= "function" or not IsFalling() then
        return false
    end
    if type(IsOutOfBounds) == "function" and IsOutOfBounds() then
        return false
    end
    return true
end

local function GetServerReleaseTimeRemaining()
    if type(GetReleaseTimeRemaining) ~= "function" then
        return nil
    end

    local ok, value = pcall(GetReleaseTimeRemaining)
    if not ok then
        return nil
    end

    value = tonumber(value)
    if not value then
        return nil
    end
    return value
end

local function GetEffectiveDelay(configuredDelay)
    local delay = tonumber(configuredDelay) or 0
    if delay < 0 then
        delay = 0
    elseif delay > MAX_DELAY then
        delay = MAX_DELAY
    end

    local serverRemaining = GetServerReleaseTimeRemaining()
    if serverRemaining and serverRemaining > 0 and serverRemaining < delay then
        delay = serverRemaining
    end
    return delay, serverRemaining
end

local function HasIncomingResurrection()
    if not resurrectionOfferPending then
        return false, nil
    end

    -- Give the client a fraction of a second after RESURRECT_REQUEST to make
    -- ResurrectGetOfferer() authoritative. Without that grace window some
    -- 3.3.5 clients update the event before the query function is populated.
    if type(ResurrectGetOfferer) == "function" and resurrectionOfferElapsed >= RESURRECT_EVENT_GRACE then
        local ok, offerer = pcall(ResurrectGetOfferer)
        if ok and offerer and offerer ~= "" then
            return true, tostring(offerer)
        elseif ok then
            resurrectionOfferPending = false
            resurrectionOfferElapsed = 0
            return false, nil
        end
    end

    -- Fallback for clients/servers where ResurrectGetOfferer is absent or
    -- unreliable. Blizzard's own resurrection popups are a useful signal.
    if type(StaticPopup_Visible) == "function" and resurrectionOfferElapsed >= RESURRECT_EVENT_GRACE then
        local visible = StaticPopup_Visible("RESURRECT")
            or StaticPopup_Visible("RESURRECT_NO_SICKNESS")
            or StaticPopup_Visible("RESURRECT_NO_TIMER")
        if visible then
            return true, nil
        end
    end

    -- Last-resort timeout matches the normal resurrection popup lifetime so a
    -- missed decline/expiry can never suspend AutoPopRelease forever.
    if resurrectionOfferElapsed >= RESURRECT_FALLBACK_TIMEOUT then
        resurrectionOfferPending = false
        resurrectionOfferElapsed = 0
        return false, nil
    end

    return true, nil
end

local function AnnounceHold(reason)
    if not reason or reason == lastHoldReason then
        return
    end
    lastHoldReason = reason
    Feedback("auto-release held: " .. reason .. ".")
end

-- One authoritative safety gate for every path that may ultimately call
-- RepopMe(). The third return value describes how the caller should react:
--   policy    = stop this death's automatic release entirely
--   temporary = keep the pending release and wait until the condition clears
--   terminal  = release is no longer needed because the player already moved on
-- The fourth return value tells the countdown whether it should pause.
local function CanAutoReleaseNow()
    local profile = GetActiveProfile()

    if not profile.enabled then
        return false, "the active profile is disabled", "policy", false
    end

    local environmentEnabled, environmentKey = IsEnvironmentEnabled()
    if not environmentEnabled then
        return false, EnvironmentName(environmentKey) .. " is blocked by the active profile", "policy", false
    end

    if profile.disableWhileGrouped and IsPlayerGrouped() then
        return false, "you are grouped", "policy", false
    end

    if IsPlayerGhost() then
        return false, "you have already released", "terminal", false
    end

    -- UnitIsDeadOrGhost is false during intermediate states such as Priest
    -- Spirit of Redemption. A death session can already exist at this point,
    -- so wait for the final corpse state rather than calling RepopMe().
    if not IsPlayerDeadOrGhost() then
        return false, "waiting for the final releasable death state", "temporary", true
    end

    if profile.protectSelfRes then
        local selfResText = GetSelfResurrectionText()
        if selfResText then
            return false, "self-resurrection is available (" .. selfResText .. ")", "temporary", true
        end
    end

    local incomingRes, offerer = HasIncomingResurrection()
    if incomingRes then
        if offerer then
            return false, "an incoming resurrection from " .. offerer .. " is pending", "temporary", true
        end
        return false, "an incoming resurrection is pending", "temporary", true
    end

    -- Blizzard disables the normal Release Spirit button while the corpse is
    -- still falling (unless the player is out of bounds). Keep the timer at 0
    -- and retry as soon as falling ends.
    if IsPlayerFallingBlocked() then
        return false, "release is temporarily unavailable while falling", "temporary", false
    end

    return true, nil, nil, false
end

local function TryAutoRelease()
    if not releasePending then
        return false
    end

    local allowed, reason, kind = CanAutoReleaseNow()
    if not allowed then
        if kind == "terminal" then
            CompletePendingRelease()
        elseif kind == "policy" then
            CancelPendingRelease(reason)
        else
            AnnounceHold(reason)
        end
        return false
    end

    lastHoldReason = nil

    if type(RepopMe) ~= "function" then
        CancelPendingRelease("RepopMe() is unavailable on this client")
        return false
    end

    if not releaseAttemptAnnounced then
        Feedback("releasing spirit now.")
        releaseAttemptAnnounced = true
    end

    local ok = pcall(RepopMe)
    releaseAttemptInFlight = true
    releaseRetryRemaining = RELEASE_RETRY_INTERVAL

    if not ok and not releaseFailureAnnounced then
        Feedback("the release call was refused; AutoPopRelease will retry while it remains safe.")
        releaseFailureAnnounced = true
    end

    -- A successful Lua call does not prove that the server accepted the
    -- release. PLAYER_ALIVE/ghost state will confirm success; otherwise the
    -- retry timer calls this function again.
    return ok
end

local function FormatDelay(seconds)
    if seconds == 0 then
        return "instant"
    end

    if seconds >= 60 and math.floor(seconds) == seconds then
        local minutes = math.floor(seconds / 60)
        local remainder = seconds - (minutes * 60)
        if remainder == 0 then
            return string.format("%d minute%s", minutes, minutes == 1 and "" or "s")
        end
        return string.format("%d minute%s %d second%s", minutes, minutes == 1 and "" or "s", remainder, remainder == 1 and "" or "s")
    end

    if math.floor(seconds) == seconds then
        return string.format("%.0f second%s", seconds, seconds == 1 and "" or "s")
    end
    return string.format("%.1f seconds", seconds)
end

local function QueueRelease(source)
    CancelPendingRelease()
    local profile = GetActiveProfile()

    if not profile.enabled then
        return
    end

    local environmentEnabled, environmentKey = IsEnvironmentEnabled()
    if not environmentEnabled then
        Feedback("auto-release blocked in " .. EnvironmentName(environmentKey) .. ".")
        return
    end

    if profile.disableWhileGrouped and IsPlayerGrouped() then
        Feedback("auto-release blocked because you are grouped.")
        return
    end

    releasePending = true
    releaseAttemptInFlight = false
    releaseAttemptAnnounced = false
    releaseFailureAnnounced = false
    lastHoldReason = nil

    local effectiveDelay, serverRemaining = GetEffectiveDelay(profile.delay)
    releaseRemaining = effectiveDelay

    if effectiveDelay <= 5 and effectiveDelay > 0 then
        lastCountdownSecond = math.ceil(effectiveDelay)
    else
        lastCountdownSecond = nil
    end

    if effectiveDelay > 0 then
        if serverRemaining and serverRemaining > 0 and serverRemaining < profile.delay then
            Feedback("auto-release queued in " .. FormatDelay(effectiveDelay) .. " because the server's forced-release timer is sooner than your configured delay.")
        else
            Feedback("auto-release queued in " .. FormatDelay(effectiveDelay) .. ".")
        end
    else
        TryAutoRelease()
    end
end

local RefreshOptionsPanel

local function SwitchProfile(name, quiet)
    InitializeDB()
    local actualName = FindProfileName(name)
    if not actualName then
        if not quiet then
            Print("profile not found: " .. Trim(name) .. ".")
        end
        return false
    end

    AutoPopReleaseDB.currentProfile = actualName
    CancelPendingRelease()
    if RefreshOptionsPanel then
        RefreshOptionsPanel()
    end

    if not quiet then
        Print("switched to profile |cffffffff" .. actualName .. "|r.")
    end
    return true
end

local function CreateProfile(name, quiet)
    InitializeDB()
    name = Trim(name)
    if name == "" then
        if not quiet then
            Print("enter a profile name first.")
        end
        return false
    end
    if #name > 32 then
        if not quiet then
            Print("profile names are limited to 32 characters.")
        end
        return false
    end
    if FindProfileName(name) then
        if not quiet then
            Print("a profile named " .. name .. " already exists.")
        end
        return false
    end

    AutoPopReleaseDB.profiles[name] = CopyProfile(GetActiveProfile())
    AutoPopReleaseDB.currentProfile = name
    CancelPendingRelease()
    if RefreshOptionsPanel then
        RefreshOptionsPanel()
    end

    if not quiet then
        Print("created profile |cffffffff" .. name .. "|r as a copy of the previous profile.")
    end
    return true
end

local function RenameProfile(name, quiet)
    InitializeDB()
    local currentName = AutoPopReleaseDB.currentProfile
    if string.lower(currentName) == "default" then
        if not quiet then
            Print("the Default profile cannot be renamed.")
        end
        return false
    end

    name = Trim(name)
    if name == "" then
        if not quiet then
            Print("enter a new profile name first.")
        end
        return false
    end
    if #name > 32 then
        if not quiet then
            Print("profile names are limited to 32 characters.")
        end
        return false
    end

    local existing = FindProfileName(name)
    if existing and existing ~= currentName then
        if not quiet then
            Print("a profile named " .. name .. " already exists.")
        end
        return false
    end
    if existing == currentName then
        if not quiet then
            Print("the profile is already named " .. currentName .. ".")
        end
        return false
    end

    AutoPopReleaseDB.profiles[name] = AutoPopReleaseDB.profiles[currentName]
    AutoPopReleaseDB.profiles[currentName] = nil
    AutoPopReleaseDB.currentProfile = name
    CancelPendingRelease()
    if RefreshOptionsPanel then
        RefreshOptionsPanel()
    end

    if not quiet then
        Print("renamed profile |cffffffff" .. currentName .. "|r to |cffffffff" .. name .. "|r.")
    end
    return true
end

local function DuplicateProfile(name, quiet)
    InitializeDB()
    local sourceName = AutoPopReleaseDB.currentProfile
    name = Trim(name)

    if name == "" then
        local base = sourceName .. " Copy"
        name = base
        local suffix = 2
        while FindProfileName(name) do
            name = base .. " " .. suffix
            suffix = suffix + 1
        end
    else
        if #name > 32 then
            if not quiet then
                Print("profile names are limited to 32 characters.")
            end
            return false
        end
        if FindProfileName(name) then
            if not quiet then
                Print("a profile named " .. name .. " already exists.")
            end
            return false
        end
    end

    AutoPopReleaseDB.profiles[name] = CopyProfile(AutoPopReleaseDB.profiles[sourceName])
    AutoPopReleaseDB.currentProfile = name
    CancelPendingRelease()
    if RefreshOptionsPanel then
        RefreshOptionsPanel()
    end

    if not quiet then
        Print("duplicated profile |cffffffff" .. sourceName .. "|r as |cffffffff" .. name .. "|r.")
    end
    return true
end

local function DeleteProfile(name, quiet)
    InitializeDB()
    local actualName = FindProfileName(name)
    if not actualName then
        if not quiet then
            Print("profile not found: " .. Trim(name) .. ".")
        end
        return false
    end
    if string.lower(actualName) == "default" then
        if not quiet then
            Print("the Default profile cannot be deleted.")
        end
        return false
    end

    local wasCurrent = AutoPopReleaseDB.currentProfile == actualName
    AutoPopReleaseDB.profiles[actualName] = nil
    if wasCurrent then
        AutoPopReleaseDB.currentProfile = "Default"
        CancelPendingRelease()
    end
    if RefreshOptionsPanel then
        RefreshOptionsPanel()
    end

    if not quiet then
        Print("deleted profile |cffffffff" .. actualName .. "|r" .. (wasCurrent and " and switched to Default." or "."))
    end
    return true
end

RefreshOptionsPanel = function()
    if not AutoPopReleaseDB then
        return
    end

    local profile = GetActiveProfile()

    if currentProfileText then
        currentProfileText:SetText("Current profile: |cffffffff" .. AutoPopReleaseDB.currentProfile .. "|r")
    end

    if profileDropdown and type(UIDropDownMenu_SetText) == "function" then
        UIDropDownMenu_SetText(profileDropdown, AutoPopReleaseDB.currentProfile)
    end

    if deleteProfileButton then
        if string.lower(AutoPopReleaseDB.currentProfile) == "default" then
            deleteProfileButton:Disable()
        else
            deleteProfileButton:Enable()
        end
    end
    if renameProfileButton then
        if string.lower(AutoPopReleaseDB.currentProfile) == "default" then
            renameProfileButton:Disable()
        else
            renameProfileButton:Enable()
        end
    end

    if enabledCheck then
        enabledCheck:SetChecked(profile.enabled)
    end

    if delaySlider then
        delaySlider:SetValue(profile.delay)
    end

    if delayValueText then
        delayValueText:SetText("Current delay: " .. FormatDelay(profile.delay))
    end

    if groupSafetyCheck then
        groupSafetyCheck:SetChecked(profile.disableWhileGrouped)
    end
    if selfResCheck then
        selfResCheck:SetChecked(profile.protectSelfRes)
    end
    if feedbackCheck then
        feedbackCheck:SetChecked(profile.feedback)
    end

    for key, check in pairs(environmentChecks) do
        if check then
            check:SetChecked(profile.environments[key])
        end
    end

    -- Keep the optional standalone GUI synchronized with changes made from
    -- slash commands or the Blizzard Interface Options panel.
    if type(_G.AutoPopReleaseGUI_Refresh) == "function" then
        pcall(_G.AutoPopReleaseGUI_Refresh)
    end
end

local function SetEnabled(enabled, quiet)
    local profile = GetActiveProfile()
    profile.enabled = enabled and true or false

    if not profile.enabled then
        CancelPendingRelease()
    end

    RefreshOptionsPanel()

    if not quiet then
        Print(profile.enabled and "enabled." or "disabled.")
    end
end

local function SetGroupSafety(enabled, quiet)
    local profile = GetActiveProfile()
    profile.disableWhileGrouped = enabled and true or false
    if profile.disableWhileGrouped and IsPlayerGrouped() then
        CancelPendingRelease("group safety was enabled")
    end
    RefreshOptionsPanel()
    if not quiet then
        Print("disable while grouped: " .. (profile.disableWhileGrouped and "enabled." or "disabled."))
    end
end

local function SetSelfResProtection(enabled, quiet)
    local profile = GetActiveProfile()
    profile.protectSelfRes = enabled and true or false
    RefreshOptionsPanel()

    if releasePending and not profile.protectSelfRes and releaseRemaining <= 0 then
        TryAutoRelease()
    end

    if not quiet then
        Print("self-resurrection protection: " .. (profile.protectSelfRes and "enabled." or "disabled."))
    end
end

local function SetFeedback(enabled, quiet)
    local profile = GetActiveProfile()
    profile.feedback = enabled and true or false
    RefreshOptionsPanel()
    if not quiet then
        Print("countdown/status feedback: " .. (profile.feedback and "enabled." or "disabled."))
    end
end

local function SetEnvironment(key, enabled, quiet)
    local profile = GetActiveProfile()
    if PROFILE_DEFAULTS.environments[key] == nil then
        return false
    end

    profile.environments[key] = enabled and true or false

    -- If the current environment was disabled while a release was pending,
    -- cancel it immediately.
    local currentKey = GetEnvironmentKey()
    if currentKey == key and not profile.environments[key] then
        CancelPendingRelease()
    end

    RefreshOptionsPanel()

    if not quiet then
        Print(string.format("automatic release in %s: %s.", EnvironmentName(key), profile.environments[key] and "enabled" or "disabled"))
    end
    return true
end

local function SetDelay(seconds, quiet)
    local profile = GetActiveProfile()

    seconds = tonumber(seconds)
    if not seconds then
        return false
    end

    if seconds < 0 then
        seconds = 0
    elseif seconds > MAX_DELAY then
        seconds = MAX_DELAY
    end

    -- Keep values readable and stable in SavedVariables/UI.
    seconds = math.floor(seconds * 10 + 0.5) / 10
    profile.delay = seconds

    -- If a release is already pending, apply the newly selected delay to it.
    -- Any immediate release still goes through the same safety gate as every
    -- other RepopMe() path.
    if releasePending then
        releaseAttemptInFlight = false
        releaseRetryRemaining = 0
        releaseAttemptAnnounced = false
        releaseFailureAnnounced = false
        lastHoldReason = nil

        local effectiveDelay = GetEffectiveDelay(seconds)
        releaseRemaining = effectiveDelay
        if effectiveDelay <= 5 and effectiveDelay > 0 then
            lastCountdownSecond = math.ceil(effectiveDelay)
        else
            lastCountdownSecond = nil
        end

        if effectiveDelay <= 0 then
            TryAutoRelease()
        end
    end

    RefreshOptionsPanel()

    if not quiet then
        Print("release timing set to " .. FormatDelay(seconds) .. ".")
    end
    return true
end

local function ResetSettings()
    InitializeDB()
    AutoPopReleaseDB.profiles[AutoPopReleaseDB.currentProfile] = CopyProfile(PROFILE_DEFAULTS)
    CancelPendingRelease()
    RefreshOptionsPanel()
    Print("profile " .. AutoPopReleaseDB.currentProfile .. " reset: enabled, 0.5 second delay; world/BG on, dungeon/raid/arena off; group safety off; self-res protection on; feedback on.")
end

local function PrintProfiles()
    InitializeDB()
    local names = SortedProfileNames()
    Print("profiles (current: |cffffffff" .. AutoPopReleaseDB.currentProfile .. "|r): " .. table.concat(names, ", ") .. ".")
end

local function PrintStatus()
    local profile = GetActiveProfile()
    local currentKey = GetEnvironmentKey()
    Print(string.format(
        "profile: %s; status: %s; release timing: %s; current area: %s (%s).",
        AutoPopReleaseDB.currentProfile,
        profile.enabled and "enabled" or "disabled",
        FormatDelay(profile.delay),
        EnvironmentName(currentKey),
        profile.environments[currentKey] and "allowed" or "blocked"
    ))
    Print(string.format(
        "areas: world %s, dungeon %s, raid %s, battleground %s, arena %s.",
        profile.environments.world and "on" or "off",
        profile.environments.party and "on" or "off",
        profile.environments.raid and "on" or "off",
        profile.environments.pvp and "on" or "off",
        profile.environments.arena and "on" or "off"
    ))
    Print(string.format(
        "group safety: %s; currently grouped: %s; self-res protection: %s; countdown/status feedback: %s.",
        profile.disableWhileGrouped and "on" or "off",
        IsPlayerGrouped() and "yes" or "no",
        profile.protectSelfRes and "on" or "off",
        profile.feedback and "on" or "off"
    ))

    local selfResText = GetSelfResurrectionText()
    if selfResText then
        Print("self-resurrection currently available: " .. selfResText .. ".")
    end

    local serverRemaining = GetServerReleaseTimeRemaining()
    if serverRemaining == -1 then
        Print("server forced-release timer: none reported.")
    elseif serverRemaining and serverRemaining > 0 then
        Print("server forced-release timer: approximately " .. FormatDelay(serverRemaining) .. " remaining.")
    end

    if releasePending then
        local allowed, reason = CanAutoReleaseNow()
        Print("pending auto-release: approximately " .. FormatDelay(math.max(0, releaseRemaining)) .. " remaining" .. (allowed and "." or "; currently held because " .. reason .. "."))
    end
end

local function CreateOptionsPanel()
    if optionsPanel then
        return
    end

    local panel = CreateFrame("Frame", addonName .. "OptionsPanel")
    panel.name = addonName
    optionsPanel = panel

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, -16)
    title:SetText(addonName)

    local description = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    description:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    description:SetWidth(470)
    description:SetJustifyH("LEFT")
    description:SetText("Automatically release spirit after death with configurable timing, safety rules, and global profiles.")

    -- Keep Blizzard's Interface Options entry intentionally tiny. The
    -- standalone window is the only real configuration surface.
    local launcher = CreateFrame("Button", addonName .. "InterfaceLauncherButton", panel)
    launcher:SetPoint("TOPLEFT", description, "BOTTOMLEFT", 0, -22)
    launcher:SetWidth(150)
    launcher:SetHeight(28)
    launcher:EnableMouse(true)
    launcher:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    launcher:SetBackdropColor(0.10, 0.11, 0.12, 0.98)
    launcher:SetBackdropBorderColor(0.28, 0.31, 0.34, 1)

    local label = launcher:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("CENTER", launcher, "CENTER", 0, 0)
    label:SetText("Open Full GUI")
    launcher.label = label

    launcher:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.13, 0.15, 0.16, 1)
        self:SetBackdropBorderColor(0.20, 1.00, 0.62, 0.80)
    end)
    launcher:SetScript("OnLeave", function(self)
        self:SetBackdropColor(0.10, 0.11, 0.12, 0.98)
        self:SetBackdropBorderColor(0.28, 0.31, 0.34, 1)
    end)
    launcher:SetScript("OnMouseDown", function(self)
        self:SetBackdropColor(0.07, 0.16, 0.12, 1)
        if self.label then
            self.label:ClearAllPoints()
            self.label:SetPoint("CENTER", self, "CENTER", 1, -1)
        end
    end)
    launcher:SetScript("OnMouseUp", function(self)
        self:SetBackdropColor(0.13, 0.15, 0.16, 1)
        if self.label then
            self.label:ClearAllPoints()
            self.label:SetPoint("CENTER", self, "CENTER", 0, 0)
        end
    end)
    launcher:SetScript("OnClick", function()
        if type(_G.AutoPopRelease_OpenStandalone) == "function" then
            if InterfaceOptionsFrame and InterfaceOptionsFrame:IsShown() then
                InterfaceOptionsFrame:Hide()
            end
            _G.AutoPopRelease_OpenStandalone()
        else
            Print("standalone GUI is unavailable; try /reload.")
        end
    end)

    local slashHint = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    slashHint:SetPoint("TOPLEFT", launcher, "BOTTOMLEFT", 0, -12)
    slashHint:SetText("Slash command: /apr gui")

    panel:SetScript("OnShow", function()
        InitializeDB()
    end)

    if type(InterfaceOptions_AddCategory) == "function" then
        InterfaceOptions_AddCategory(panel)
    end
end

local function OpenOptions()
    CreateOptionsPanel()
    if type(InterfaceOptionsFrame_OpenToCategory) == "function" then
        -- Calling twice works around category-scroll behavior in some older
        -- Interface Options implementations.
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
    else
        Print("Interface Options API is unavailable; use /apr gui instead.")
    end
end

local function ScheduleDeathReconcile(delay)
    reconcileRemaining = tonumber(delay) or 0.5
end

local function ReconcileDeathState()
    reconcileRemaining = nil

    if IsPlayerGhost() then
        CompletePendingRelease()
        return
    end

    if IsPlayerDeadOrGhost() then
        if not releasePending then
            QueueRelease("reconcile")
        end
        return
    end

    -- If we are genuinely alive, no death session should survive login/zoning.
    -- An intermediate death form (for example Spirit of Redemption) is already
    -- covered when a PLAYER_DEAD-created pending session exists.
    if releasePending then
        local allowed, reason, kind = CanAutoReleaseNow()
        if kind == "temporary" then
            AnnounceHold(reason)
        else
            CompletePendingRelease()
        end
    end
end

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_DEAD")
frame:RegisterEvent("PLAYER_ALIVE")
frame:RegisterEvent("PLAYER_UNGHOST")
frame:RegisterEvent("PLAYER_SKINNED")
frame:RegisterEvent("RESURRECT_REQUEST")

frame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_LOGIN" then
        InitializeDB()
        CreateOptionsPanel()
        ScheduleDeathReconcile(0.75)
    elseif event == "PLAYER_ENTERING_WORLD" then
        ScheduleDeathReconcile(0.75)
    elseif event == "PLAYER_DEAD" then
        resurrectionOfferPending = false
        resurrectionOfferElapsed = 0
        QueueRelease("death")
    elseif event == "RESURRECT_REQUEST" then
        if releasePending then
            resurrectionOfferPending = true
            resurrectionOfferElapsed = 0
            AnnounceHold("an incoming resurrection is pending")
        end
    elseif event == "PLAYER_SKINNED" then
        -- In battlegrounds, insignia removal normally forces the game's own
        -- release. Stop our current attempt so we never race that repop path.
        -- PLAYER_ALIVE/ghost state will confirm the transition afterward.
        ResetReleaseState()
        resurrectionOfferPending = false
        resurrectionOfferElapsed = 0
    elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        -- PLAYER_ALIVE covers both releasing to the graveyard and accepting a
        -- resurrection before release. PLAYER_UNGHOST covers returning to life
        -- from ghost form. Either one completes our current death session.
        CompletePendingRelease()
    end
end)

-- WotLK 3.3.5a does not provide C_Timer.After, so use one OnUpdate state
-- machine for countdown, safety suspension, release verification, retries, and
-- login/zoning reconciliation.
frame:SetScript("OnUpdate", function(self, elapsed)
    if resurrectionOfferPending then
        resurrectionOfferElapsed = resurrectionOfferElapsed + elapsed
    end

    if reconcileRemaining then
        reconcileRemaining = reconcileRemaining - elapsed
        if reconcileRemaining <= 0 then
            ReconcileDeathState()
        end
    end

    if not releasePending then
        return
    end

    if IsPlayerGhost() then
        CompletePendingRelease()
        return
    end

    local allowed, reason, kind, pauseTimer = CanAutoReleaseNow()
    if not allowed then
        if kind == "terminal" then
            CompletePendingRelease()
            return
        elseif kind == "policy" then
            CancelPendingRelease(reason)
            return
        else
            AnnounceHold(reason)
            if pauseTimer then
                return
            end
        end
    else
        lastHoldReason = nil
    end

    -- Once RepopMe() has been attempted, do not assume success. Wait for
    -- PLAYER_ALIVE/ghost state; if neither arrives, retry through the exact same
    -- safety gate after a short interval.
    if releaseAttemptInFlight then
        releaseRetryRemaining = releaseRetryRemaining - elapsed
        if releaseRetryRemaining <= 0 then
            releaseAttemptInFlight = false
            TryAutoRelease()
        end
        return
    end

    if releaseRemaining > 0 then
        releaseRemaining = releaseRemaining - elapsed
        if releaseRemaining < 0 then
            releaseRemaining = 0
        end

        local profile = GetActiveProfile()
        if profile.feedback and releaseRemaining > 0 and releaseRemaining <= 5 then
            local second = math.ceil(releaseRemaining)
            if second >= 1 and second ~= lastCountdownSecond then
                lastCountdownSecond = second
                Print("auto-release in " .. second .. "...")
            end
        end

        if releaseRemaining > 0 then
            return
        end
    end

    TryAutoRelease()
end)

-- Public bridge used by the standalone GUI. Core behavior remains here so the
-- GUI never duplicates death-state logic or profile rules.
_G.AutoPopReleaseAPI = {
    addonName = addonName,
    maxDelay = MAX_DELAY,
    GetState = function()
        local profile = GetActiveProfile()
        local environmentKey = GetEnvironmentKey()
        local releaseAllowed, holdReason, holdKind = CanAutoReleaseNow()
        return {
            currentProfile = AutoPopReleaseDB.currentProfile,
            profile = profile,
            environmentKey = environmentKey,
            environmentName = EnvironmentName(environmentKey),
            grouped = IsPlayerGrouped(),
            selfResText = GetSelfResurrectionText(),
            serverReleaseRemaining = GetServerReleaseTimeRemaining(),
            releasePending = releasePending,
            releaseRemaining = releaseRemaining,
            releaseAttemptInFlight = releaseAttemptInFlight,
            releaseAllowed = releaseAllowed,
            holdReason = holdReason,
            holdKind = holdKind,
        }
    end,
    GetProfileNames = SortedProfileNames,
    FindProfileName = FindProfileName,
    SwitchProfile = SwitchProfile,
    CreateProfile = CreateProfile,
    RenameProfile = RenameProfile,
    DuplicateProfile = DuplicateProfile,
    DeleteProfile = DeleteProfile,
    ResetProfile = ResetSettings,
    SetEnabled = SetEnabled,
    SetDelay = SetDelay,
    SetEnvironment = SetEnvironment,
    SetGroupSafety = SetGroupSafety,
    SetSelfResProtection = SetSelfResProtection,
    SetFeedback = SetFeedback,
    FormatDelay = FormatDelay,
    EnvironmentName = EnvironmentName,
    PrintStatus = PrintStatus,
    OpenBlizzardOptions = OpenOptions,
}

SLASH_AUTOPOPRELEASE1 = "/apr"
SlashCmdList["AUTOPOPRELEASE"] = function(msg)
    local raw = Trim(msg)
    local command, argument = raw:match("^(%S+)%s*(.-)$")
    command = (command or ""):lower()
    argument = Trim(argument)

    if command == "on" or command == "enable" then
        SetEnabled(true)
    elseif command == "off" or command == "disable" then
        SetEnabled(false)
    elseif command == "toggle" then
        local profile = GetActiveProfile()
        SetEnabled(not profile.enabled)
    elseif command == "group" or command == "grouped" then
        local value = argument:lower()
        if value == "on" or value == "enable" or value == "1" then
            SetGroupSafety(true)
        elseif value == "off" or value == "disable" or value == "0" then
            SetGroupSafety(false)
        elseif value == "" then
            local profile = GetActiveProfile()
            Print("disable while grouped: " .. (profile.disableWhileGrouped and "enabled." or "disabled."))
        else
            Print("use on or off, for example: /apr group on")
        end
    elseif command == "selfres" or command == "self-res" or command == "selfresurrection" then
        local value = argument:lower()
        if value == "on" or value == "enable" or value == "1" then
            SetSelfResProtection(true)
        elseif value == "off" or value == "disable" or value == "0" then
            SetSelfResProtection(false)
        elseif value == "" then
            local profile = GetActiveProfile()
            Print("self-resurrection protection: " .. (profile.protectSelfRes and "enabled." or "disabled."))
        else
            Print("use on or off, for example: /apr selfres on")
        end
    elseif command == "feedback" or command == "countdown" then
        local value = argument:lower()
        if value == "on" or value == "enable" or value == "1" then
            SetFeedback(true)
        elseif value == "off" or value == "disable" or value == "0" then
            SetFeedback(false)
        elseif value == "" then
            local profile = GetActiveProfile()
            Print("countdown/status feedback: " .. (profile.feedback and "enabled." or "disabled."))
        else
            Print("use on or off, for example: /apr feedback on")
        end
    elseif command == "world" or command == "dungeon" or command == "party" or command == "raid" or command == "bg" or command == "battleground" or command == "pvp" or command == "arena" then
        local key = command
        if key == "dungeon" or key == "party" then
            key = "party"
        elseif key == "bg" or key == "battleground" or key == "pvp" then
            key = "pvp"
        end

        local value = argument:lower()
        if value == "on" or value == "enable" or value == "1" then
            SetEnvironment(key, true)
        elseif value == "off" or value == "disable" or value == "0" then
            SetEnvironment(key, false)
        elseif value == "" then
            local profile = GetActiveProfile()
            Print(string.format("automatic release in %s: %s.", EnvironmentName(key), profile.environments[key] and "enabled" or "disabled"))
        else
            Print("use on or off, for example: /apr raid off")
        end
    elseif command == "delay" then
        if argument == "" then
            local profile = GetActiveProfile()
            Print("current release timing: " .. FormatDelay(profile.delay) .. ".")
        else
            local value = tonumber(argument)
            if not value then
                Print("invalid delay. Example: /apr delay 0.5")
            elseif value < 0 or value > MAX_DELAY then
                Print("delay must be between 0 and " .. MAX_DELAY .. " seconds.")
            else
                SetDelay(value)
            end
        end
    elseif command == "instant" then
        SetDelay(0)
    elseif command == "profile" or command == "profiles" then
        if argument == "" or argument:lower() == "list" then
            PrintProfiles()
        else
            local subcommand, rest = argument:match("^(%S+)%s*(.-)$")
            subcommand = (subcommand or ""):lower()
            rest = Trim(rest)
            if subcommand == "new" or subcommand == "create" then
                CreateProfile(rest)
            elseif subcommand == "duplicate" or subcommand == "copy" then
                DuplicateProfile(rest)
            elseif subcommand == "rename" then
                RenameProfile(rest)
            elseif subcommand == "delete" or subcommand == "remove" then
                DeleteProfile(rest)
            elseif subcommand == "use" or subcommand == "switch" then
                SwitchProfile(rest)
            else
                SwitchProfile(argument)
            end
        end
    elseif command == "status" then
        PrintStatus()
    elseif command == "gui" or command == "standalone" then
        if type(_G.AutoPopRelease_OpenStandalone) == "function" then
            _G.AutoPopRelease_OpenStandalone()
        else
            Print("standalone GUI is unavailable; try /reload.")
        end
    elseif command == "options" or command == "config" then
        OpenOptions()
    elseif command == "reset" then
        ResetSettings()
    elseif command == "" or command == "help" then
        PrintStatus()
        Print("commands:")
        print("/apr on | off | toggle - enable or disable the active profile")
        print("/apr delay <0-360> - set delay in seconds (example: /apr delay 0.5)")
        print("/apr instant - set delay to 0")
        print("/apr world on|off - open-world behavior")
        print("/apr dungeon on|off - 5-player dungeon behavior")
        print("/apr raid on|off - raid behavior")
        print("/apr bg on|off - battleground behavior")
        print("/apr arena on|off - arena behavior")
        print("/apr group on|off - disable auto-release while grouped")
        print("/apr selfres on|off - protect Soulstone/Reincarnation and other self-resurrection")
        print("/apr feedback on|off - countdown/status chat feedback")
        print("/apr profile - list profiles")
        print("/apr profile <name> - switch profile")
        print("/apr profile new <name> - create and switch to a copied profile")
        print("/apr profile duplicate [name] - duplicate current profile")
        print("/apr profile rename <name> - rename current non-Default profile")
        print("/apr profile delete <name> - delete a non-Default profile")
        print("/apr status - show current settings")
        print("/apr gui - open the standalone configuration window")
        print("/apr options - open the minimal Blizzard Interface launcher")
        print("/apr reset - reset only the active profile")
    else
        Print("unknown command. Use /apr help.")
    end
end
