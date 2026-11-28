-- PomPom: Prayer of Mending tracker (self-cast only).
-- Layout: icon (left) with bounce-count badge, target name (top-right),
-- gold 30s duration bar and blue 10s recast cooldown bar (stacked below name).

-- ── API shims ────────────────────────────────────────────────────────
-- WoW Forever runs the modern engine, where the old spell and combat log
-- globals moved under C_Spell, C_SpellBook and C_CombatLog. Classic clients
-- still have the old globals. Try the new API first, then the old one.

local function SpellName(spell)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(spell) end
    if GetSpellInfo then return (GetSpellInfo(spell)) end
end

-- Spell ID for a spell name, or nil if the player doesn't know it.
local function SpellIDByName(name)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(name)
        return info and info.spellID
    end
    if GetSpellInfo then return select(7, GetSpellInfo(name)) end
end

local function SpellTexture(id)
    if C_Spell and C_Spell.GetSpellTexture then return C_Spell.GetSpellTexture(id) end
    if GetSpellTexture then return GetSpellTexture(id) end
end

local function SpellCooldown(id)
    if C_Spell and C_Spell.GetSpellCooldown then
        local cd = C_Spell.GetSpellCooldown(id)
        if cd then return cd.startTime, cd.duration end
        return
    end
    if GetSpellCooldown then return GetSpellCooldown(id) end
end

local function SpellKnown(id)
    if not id then return false end
    if IsPlayerSpell and IsPlayerSpell(id) then return true end
    if IsSpellKnown and IsSpellKnown(id) then return true end
    if C_SpellBook and C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(id) then return true end
    return false
end

local CombatLogInfo = (C_CombatLog and C_CombatLog.GetCurrentEventInfo) or CombatLogGetCurrentEventInfo

-- Forever (project 18) and Retail (1) make COMBAT_LOG_EVENT_UNFILTERED a
-- protected event: registering it, or unregistering it, raises
-- ADDON_ACTION_FORBIDDEN. BigWigs and ElvUI skip the combat log there too.
local COMBAT_LOG_BLOCKED = WOW_PROJECT_ID == 18 or WOW_PROJECT_ID == 1

-- Forever can hand addons "secret" values in combat. Comparing or doing math
-- on one is an error, so callers skip them.
local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) or false
end

-- 33076 is Prayer of Mending in TBC Classic. Forever may give its talent
-- version another ID, so CheckAvailability also looks it up by name.
local POM_SPELL_ID   = 33076
local POM_SPELL_NAME = SpellName(POM_SPELL_ID) or "Prayer of Mending"
local POM_ICON       = "Interface\\Icons\\Spell_Holy_PrayerofMending"
local POM_MAX        = 5
local POM_DURATION   = 30
local POM_COOLDOWN   = 10
local IDLE_GRACE     = 0.3 -- seconds to wait after AURA_REMOVED before declaring idle (lets bounces land)

PomPomDB = PomPomDB or {}
local defaults = {
    point = "CENTER", relPoint = "CENTER", x = 0, y = 0,
    scale = 1.0,
    locked = true,
    bgAlpha = 0.85,
    sound = true,
    soundIndex = 1,
    fadeOOC = true,
}

-- Sound presets: id is either a file/fileID (PlaySoundFile) or a SOUNDKIT number (PlaySound)
local SOUND_PRESETS = {
    { name = "Beep 1", id = "Interface\\AddOns\\PomPom\\sounds\\beep1.ogg", kit = false },
    { name = "Beep 2", id = "Interface\\AddOns\\PomPom\\sounds\\beep2.ogg", kit = false },
    { name = "Beep 3", id = "Interface\\AddOns\\PomPom\\sounds\\beep3.ogg", kit = false },
    { name = "Beep 4", id = "Interface\\AddOns\\PomPom\\sounds\\beep4.ogg", kit = false },
}

local function PlayPomSound(idx)
    local s = SOUND_PRESETS[idx or (PomPomDB and PomPomDB.soundIndex) or 1]
    if not s then return end
    if s.kit then
        PlaySound(s.id, "Master")
    else
        PlaySoundFile(s.id, "Master")
    end
end

local function DB()
    for k, v in pairs(defaults) do
        if PomPomDB[k] == nil then PomPomDB[k] = v end
    end
    return PomPomDB
end

local state = {
    active     = false,
    targetName = nil,
    charges    = 0,
    bounceEnd  = 0,
    idleAt     = 0,
    hidden     = false, -- Forever in combat: buff details can't be read
}

local main, iconTex, iconGlow, iconGlow2, countBg, countText, nameText, durationBar, cdBar, dragHandle
local config, configLock, configScale, configBgAlpha, configSound, configSoundPick, configSoundTest, configFadeOOC, availabilityLabel
local wasCdReady = true -- edge-trigger for the recast-ready sound
local readyCue = false  -- Forever, in combat: PoM came off cooldown and hasn't been recast
local pomAvailable = false
local availabilityReason = nil
local inCombat = false
local mainCreated = false
local UpdateLockVisuals, ApplyBgAlpha, ApplyConfigAvailability, ApplyFadeState, UpdateAvailability

-- ── Helpers ──────────────────────────────────────────────────────────

local function StripRealm(name)
    if not name then return nil end
    local base = strsplit("-", name)
    return base
end

local function IsMe(guid)
    return guid == UnitGUID("player")
end

local function ClassColorFor(name)
    if not name or not RAID_CLASS_COLORS then return nil end
    local short = StripRealm(name)

    if UnitName("player") == short then
        local _, cls = UnitClass("player")
        return RAID_CLASS_COLORS[cls]
    end
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists(u) and UnitName(u) == short then
            local _, cls = UnitClass(u)
            return RAID_CLASS_COLORS[cls]
        end
    end
    for i = 1, 40 do
        local u = "raid" .. i
        if UnitExists(u) and UnitName(u) == short then
            local _, cls = UnitClass(u)
            return RAID_CLASS_COLORS[cls]
        end
    end
    return nil
end

local function ResolveIcon()
    local t = SpellTexture(POM_SPELL_ID)
    if t and t ~= "" then return t end
    return POM_ICON
end

-- ── Visual state ─────────────────────────────────────────────────────

local function ApplyActiveVisual()
    iconTex:SetDesaturated(false)
    iconTex:SetAlpha(1.0)
    -- While hidden (Forever, in combat) charges can't be followed, so no badge.
    -- The name is then whoever we last cast PoM on.
    if state.hidden then
        countBg:Hide()
    else
        countText:SetText(tostring(state.charges))
        countBg:Show()
    end

    nameText:SetText(StripRealm(state.targetName) or "")
    local c = ClassColorFor(state.targetName)
    if c then
        nameText:SetTextColor(c.r, c.g, c.b, 1)
    else
        nameText:SetTextColor(1, 1, 1, 1)
    end
end

local function ApplyIdleVisual()
    iconTex:SetDesaturated(true)
    iconTex:SetAlpha(0.55)
    countBg:Hide()
    nameText:SetText("No target")
    nameText:SetTextColor(0.72, 0.70, 0.64, 1)
end

local function GoActive(target, charges)
    state.active     = true
    state.targetName = target
    state.charges    = charges or POM_MAX
    state.bounceEnd  = GetTime() + POM_DURATION
    state.idleAt     = 0
    ApplyActiveVisual()
end

local function GoIdle()
    state.active     = false
    state.targetName = nil
    state.charges    = 0
    state.bounceEnd  = 0
    state.idleAt     = 0
    ApplyIdleVisual()
    if iconGlow then iconGlow:Hide() end
    if iconGlow2 then iconGlow2:Hide() end
end

-- ── Availability + combat fade ──────────────────────────────────

local function CheckAvailability()
    local _, class = UnitClass("player")
    if class ~= "PRIEST" then
        return false, "PomPom is priest-only."
    end
    if not SpellKnown(POM_SPELL_ID) then
        -- Not known under the TBC ID: look the spell up by name instead,
        -- and track that ID from now on if the player has it.
        local id = SpellIDByName(POM_SPELL_NAME)
        if not SpellKnown(id) then
            return false, "Prayer of Mending is not in your spellbook."
        end
        POM_SPELL_ID = id
    end
    return true
end

function ApplyFadeState()
    if not main or not pomAvailable then return end
    local d = DB()
    local shouldFadeOut = d.fadeOOC and not inCombat
    local target = shouldFadeOut and 0.25 or 1.0
    local current = main:GetAlpha() or 1.0
    if math.abs(current - target) < 0.01 then return end
    if target < current then
        UIFrameFadeOut(main, 0.4, current, target)
    else
        UIFrameFadeIn(main, 0.4, current, target)
    end
end

function ApplyConfigAvailability()
    if not config then return end
    local enabled = pomAvailable

    local checks = { configLock, configSound, configFadeOOC }
    for _, cb in ipairs(checks) do
        if cb then
            if enabled then cb:Enable() else cb:Disable() end
        end
    end
    if configScale then
        if enabled then configScale:Enable() else configScale:Disable() end
    end
    if configBgAlpha then
        if enabled then configBgAlpha:Enable() else configBgAlpha:Disable() end
    end
    if configSoundPick then
        if enabled and DB().sound then
            UIDropDownMenu_EnableDropDown(configSoundPick)
        else
            UIDropDownMenu_DisableDropDown(configSoundPick)
        end
    end
    if configSoundTest then
        if enabled and DB().sound then
            configSoundTest:Enable()
        else
            configSoundTest:Disable()
        end
    end
    if availabilityLabel then
        if enabled then
            availabilityLabel:SetText("")
            availabilityLabel:Hide()
        else
            availabilityLabel:SetText(availabilityReason or "")
            availabilityLabel:Show()
        end
    end
end

-- ── Combat log ───────────────────────────────────────────────────────

local function HandleCombatLog()
    local _, event, _, srcGUID, _, _, _,
          _, dstName, _, _,
          spellID, spellName = CombatLogInfo()
    local rest = { select(15, CombatLogInfo()) }

    if IsSecret(srcGUID) or IsSecret(spellID) or IsSecret(spellName)
        or IsSecret(dstName) or IsSecret(rest[2]) then
        return
    end
    if not IsMe(srcGUID) then return end
    if spellID ~= POM_SPELL_ID and spellName ~= POM_SPELL_NAME then return end

    if event == "SPELL_AURA_APPLIED" then
        -- Don't trust rest[2] on APPLIED here — some Classic clients report a
        -- wrong value (the max stack, not the current). Infer purely from state:
        -- if we were already tracking and the target changed, it's a bounce.
        if state.active and dstName ~= state.targetName then
            GoActive(dstName, math.max(1, state.charges - 1))
        else
            GoActive(dstName, POM_MAX)
        end
    elseif event == "SPELL_AURA_APPLIED_DOSE" then
        -- rest = { auraType, amount }
        local amount = rest[2] or state.charges
        GoActive(dstName, amount)
    elseif event == "SPELL_AURA_REFRESH" then
        GoActive(dstName, POM_MAX)
    elseif event == "SPELL_AURA_REMOVED" then
        if state.active and dstName == state.targetName then
            state.idleAt = GetTime() + IDLE_GRACE
        end
    end
end

-- ── Aura tracking (clients without the combat log) ──────────────────
-- Forever doesn't give addons the combat log, so there PomPom watches the
-- Prayer of Mending buff itself on the player and the group. In combat,
-- Forever may hide aura data as secret values or throw on aura reads, so
-- every read is pcall'd and secret results are skipped. /pom probe reports
-- what the client actually exposes.

-- The buff PoM leaves on its target: 401877 on Forever (cast 401859, seen
-- with /pom probe 2026-11-27), 41635 in TBC (cast 33076).
local POM_AURA_IDS = { 401877, 41635, 33076 }
local auraStatus = "not scanned yet" -- last scan result, for /pom probe
local nextAuraScan = 0
local lastPomCastAt = 0 -- GetTime() of our last PoM cast
local knownCooldown = POM_COOLDOWN -- PoM's real cooldown, read whenever it isn't secret

local function GroupUnits()
    local units = { "player" }
    if IsInRaid and IsInRaid() then
        for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do
            units[#units + 1] = "raid" .. i
        end
    else
        for i = 1, 4 do units[#units + 1] = "party" .. i end
    end
    return units
end

local function PomIDs()
    local ids = { POM_SPELL_ID }
    for _, id in ipairs(POM_AURA_IDS) do
        if id ~= POM_SPELL_ID then ids[#ids + 1] = id end
    end
    return ids
end

-- One aura lookup. Returns the aura (or nil) and how it went:
-- "ok", "none", "error" (the call threw), "secret" or "missing".
local function TryLookup(fn, ...)
    if not fn then return nil, "missing" end
    local ok, aura = pcall(fn, ...)
    if not ok then return nil, "error" end
    if IsSecret(aura) then return nil, "secret" end
    if not aura then return nil, "none" end
    return aura, "ok"
end

local function FindPomAura(unit)
    local U = C_UnitAuras
    if not U then return nil, "missing" end
    local worst = "none"
    for _, id in ipairs(PomIDs()) do
        local aura, how = TryLookup(U.GetUnitAuraBySpellID, unit, id)
        if aura then return aura, how end
        if how == "error" or how == "secret" then worst = how end
    end
    local aura, how = TryLookup(U.GetAuraDataBySpellName, unit, POM_SPELL_NAME, "HELPFUL")
    if aura then return aura, how end
    if how == "error" or how == "secret" then worst = how end
    return nil, worst
end

-- Only track our own PoM. If the caster is hidden, assume it's ours.
local function IsMine(aura)
    local src = aura.sourceUnit
    if src == nil or IsSecret(src) then return true end
    return UnitIsUnit(src, "player") and true or false
end

local function ScanAuras()
    -- In combat Forever answers "none" for PoM even while it's up, so a scan
    -- would wrongly go idle. Keep the last known state until combat ends.
    if inCombat then return end
    local foundUnit, foundAura
    local status = "none"
    for _, unit in ipairs(GroupUnits()) do
        if UnitExists(unit) then
            local aura, how = FindPomAura(unit)
            if aura and IsMine(aura) then
                foundUnit, foundAura, status = unit, aura, "ok"
                break
            end
            if how == "error" or how == "secret" then status = how end
        end
    end

    if foundAura then
        local name    = UnitName(foundUnit)
        local charges = foundAura.applications
        local expires = foundAura.expirationTime
        if IsSecret(name) or IsSecret(charges) or IsSecret(expires) then
            auraStatus = "found on " .. foundUnit .. ", but its fields are secret"
            return
        end
        auraStatus = "found on " .. foundUnit
        if not charges or charges < 1 then charges = 1 end
        state.active     = true
        state.targetName = name
        state.charges    = charges
        state.bounceEnd  = (expires and expires > 0) and expires or (GetTime() + POM_DURATION)
        state.idleAt     = 0
        ApplyActiveVisual()
    else
        auraStatus = status
        -- Only go idle on a clean "not there"; on an error or a secret, keep
        -- what we last saw rather than guess.
        -- Right after a cast the buff may not have landed yet; don't count that.
        if status == "none" and state.active and state.idleAt == 0
            and GetTime() - lastPomCastAt > 2 then
            state.idleAt = GetTime() + IDLE_GRACE
        end
    end
end

local function Show(v)
    if IsSecret(v) then return "<secret>" end
    return tostring(v)
end

-- ── Own casts (clients without the combat log) ──────────────────────
-- Buff reads are blocked in combat, but our own cast still tells us PoM
-- went out: restart the 30s timer with full charges on the cast target.
-- The cast is caught from UNIT_SPELLCAST_SUCCEEDED, or, if Forever hides
-- the spell ID there, from PoM's cooldown starting.

local sent = { spell = nil, target = nil, at = 0 } -- last UNIT_SPELLCAST_SENT
local lastCast = "none seen"  -- for /pom probe
local lastCdStart = 0

local function OnPomCast(via)
    local now = GetTime()
    if now - lastPomCastAt < 1 then return end -- event and cooldown both fired
    lastPomCastAt = now

    -- The target from SENT, if it was this cast; else the current target.
    local target
    if now - sent.at < 5 then target = sent.target end
    if target == nil or target == "" then target = UnitName("target") end
    lastCast = ("%s at %.1f, target %s"):format(via, now, Show(target))
    if IsSecret(target) or target == "" then target = nil end

    state.active     = true
    state.targetName = target
    state.charges    = POM_MAX
    state.bounceEnd  = now + POM_DURATION
    state.idleAt     = 0
    ApplyActiveVisual()
end

local function OnSpellcastSent(unit, target, _, spellID)
    if unit ~= "player" then return end
    sent.spell, sent.target, sent.at = spellID, target, GetTime()
end

local function OnSpellcastSucceeded(unit, _, spellID)
    if unit ~= "player" then return end
    if IsSecret(spellID) then
        lastCast = "a cast succeeded but its spell ID is secret"
        return -- the cooldown check in OnUpdate catches PoM instead
    end
    if spellID == POM_SPELL_ID then OnPomCast("cast event") end
end

-- Called every update with PoM's cooldown: a fresh cooldown start means
-- we just cast it.
local function CheckCooldownCast(start, duration, now)
    if start == nil or duration == nil or duration <= 1.5 then return end
    if start ~= lastCdStart then
        lastCdStart = start
        if now - start < 1 then OnPomCast("cooldown start") end
    end
end

local function Probe()
    local function p(...) print("|cffFFD100PomPom probe|r", ...) end
    p("v6 | project", Show(WOW_PROJECT_ID), "in combat", Show(UnitAffectingCombat("player")))
    p("spell", Show(POM_SPELL_NAME), "id", Show(POM_SPELL_ID), "known", Show(SpellKnown(POM_SPELL_ID)))

    if C_Secrets and C_Secrets.GetSpellAuraSecrecy then
        if Enum and Enum.SecrecyLevel then
            local levels = {}
            for k, v in pairs(Enum.SecrecyLevel) do levels[#levels + 1] = k .. "=" .. Show(v) end
            p("secrecy levels:", table.concat(levels, " "))
        end
        for _, id in ipairs(PomIDs()) do
            local ok, s = pcall(C_Secrets.GetSpellAuraSecrecy, id)
            p("aura secrecy for", id, ok and Show(s) or "error")
        end
    else
        p("C_Secrets.GetSpellAuraSecrecy: not available")
    end

    local U = C_UnitAuras
    if not U then p("C_UnitAuras: not available") return end
    for _, unit in ipairs(GroupUnits()) do
        if UnitExists(unit) then
            local tries = {}
            for _, id in ipairs(PomIDs()) do
                tries[#tries + 1] = { "by ID " .. id, U.GetUnitAuraBySpellID, unit, id }
            end
            tries[#tries + 1] = { "by name", U.GetAuraDataBySpellName, unit, POM_SPELL_NAME, "HELPFUL" }
            for _, t in ipairs(tries) do
                local aura, how = TryLookup(t[2], t[3], t[4], t[5])
                if aura then
                    p(unit, Show(UnitName(unit)), t[1] .. ":", "spellId", Show(aura.spellId),
                      "stacks", Show(aura.applications), "expires", Show(aura.expirationTime),
                      "duration", Show(aura.duration), "source", Show(aura.sourceUnit))
                else
                    p(unit, t[1] .. ":", how)
                end
            end

            -- Walk the unit's buffs with each filter. HealBot uses
            -- RAID_IN_COMBAT on Forever in combat; it may show PoM when the
            -- direct lookups don't. List PoM matches and unreadable entries.
            local pomIDs = {}
            for _, id in ipairs(PomIDs()) do pomIDs[id] = true end
            for _, filter in ipairs({ "HELPFUL|PLAYER", "HELPFUL", "RAID_IN_COMBAT" }) do
                local n, hidden, err, hits = 0, 0, nil, {}
                if U.GetAuraDataByIndex then
                    for i = 1, 40 do
                        local ok, a = pcall(U.GetAuraDataByIndex, unit, i, filter)
                        if not ok then err = "error at #" .. i break end
                        if a == nil then break end
                        if IsSecret(a) then
                            hidden = hidden + 1
                        else
                            n = n + 1
                            local sid, nm = a.spellId, a.name
                            local match = (not IsSecret(sid) and pomIDs[sid])
                                or (not IsSecret(nm) and nm == POM_SPELL_NAME)
                            if (match or IsSecret(sid)) and #hits < 6 then
                                hits[#hits + 1] = ("#%d %s id %s stacks %s inst %s src %s"):format(i,
                                    match and "POM" or "?", Show(sid), Show(a.applications),
                                    Show(a.auraInstanceID), Show(a.sourceUnit))
                            end
                        end
                    end
                else
                    err = "GetAuraDataByIndex missing"
                end
                p(unit, "list " .. filter .. ":", n .. " auras,", hidden .. " hidden", err or "",
                  #hits > 0 and ("| " .. table.concat(hits, "; ")) or "")
            end
        end
    end
    local cs, cd = SpellCooldown(POM_SPELL_ID)
    p("cooldown: start", Show(cs), "duration", Show(cd), "| now", ("%.1f"):format(GetTime()))
    p("last cast:", lastCast)
    p("last scan:", auraStatus, "| tracking:", state.active and (Show(state.targetName) .. " x" .. Show(state.charges)) or "idle",
      state.hidden and "(hidden in combat)" or "")
end

-- ── Update loop ──────────────────────────────────────────────────────

local throttle = 0
local function OnUpdate(self, elapsed)
    throttle = throttle + elapsed
    if throttle < 0.05 then return end
    throttle = 0

    local now = GetTime()

    -- Backup aura scan once a second, in case UNIT_AURA misses a bounce.
    if COMBAT_LOG_BLOCKED and pomAvailable and now >= nextAuraScan then
        nextAuraScan = now + 1
        ScanAuras()
    end

    -- Idle grace
    if state.idleAt > 0 and now >= state.idleAt then
        GoIdle()
    end
    -- Duration expiry. Not while hidden: PoM may still be bouncing, and we
    -- can't see it. The rescan at the end of combat settles it.
    if state.active and now >= state.bounceEnd and not state.hidden then
        GoIdle()
    end

    -- Duration bar
    if state.active then
        local remain = math.max(0, state.bounceEnd - now)
        durationBar:SetValue(remain / POM_DURATION)
    else
        durationBar:SetValue(0)
    end

    -- Cooldown bar (from actual spell CD)
    local start, duration = SpellCooldown(POM_SPELL_ID)
    local cdReady = true
    if IsSecret(start) or IsSecret(duration) then
        -- Forever hides the cooldown in combat. Time it ourselves from the last
        -- PoM cast we caught, using the duration last read out of combat.
        local remain = math.max(0, (lastPomCastAt + knownCooldown) - now)
        cdBar:SetValue(remain / POM_COOLDOWN)
        if remain > 0 then cdReady = false end
    elseif start and duration and duration > 1.5 then
        knownCooldown = duration
        if COMBAT_LOG_BLOCKED then CheckCooldownCast(start, duration, now) end
        local remain = math.max(0, (start + duration) - now)
        cdBar:SetValue(remain / POM_COOLDOWN)
        if remain > 0 then cdReady = false end
    else
        cdBar:SetValue(0)
    end

    -- Forever in combat: PoM can't be followed, so the cue is simply "the
    -- cooldown ended this fight and you haven't recast yet". Not at the pull.
    if not cdReady then
        readyCue = false
    elseif not wasCdReady and inCombat then
        readyCue = true
    end
    local pulse
    if state.hidden then
        pulse = readyCue
    else
        pulse = state.active and cdReady
    end

    -- Pulse the icon glow whenever recast is available but PoM is still bouncing.
    if pulse then
        if not iconGlow:IsShown() then
            iconGlow:Show()
            iconGlow2:Show()
        end
        local pulse = 0.55 + 0.45 * math.sin(now * 8) -- fast pulse, alpha 0.10-1.00
        iconGlow:SetAlpha(pulse)
        iconGlow2:SetAlpha(pulse * 0.55)
    elseif iconGlow:IsShown() then
        iconGlow:Hide()
        iconGlow2:Hide()
    end

    -- Edge-trigger: recast just became available while PoM is still active
    -- (on Forever, where that can't be known in combat: whenever it comes off
    -- cooldown). Only beep in combat; an OOC ready-cue would be noise.
    if (state.active or state.hidden) and cdReady and not wasCdReady and inCombat then
        if DB().sound then PlayPomSound() end
    end
    wasCdReady = cdReady
end

-- ── Main frame ───────────────────────────────────────────────────────

local function CreateMainFrame()
    local db = DB()

    main = CreateFrame("Frame", "PomPomMain", UIParent, "BackdropTemplate")
    main:SetSize(240, 54)
    main:ClearAllPoints()
    main:SetPoint(db.point, UIParent, db.relPoint, db.x, db.y)
    main:SetScale(db.scale)
    main:SetMovable(true)
    main:SetClampedToScreen(true)
    main:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
        insets   = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    main:SetBackdropColor(0.06, 0.05, 0.08, db.bgAlpha or 0.85)
    main:SetBackdropBorderColor(0, 0, 0, 0.9)

    main:SetScript("OnMouseDown", function(self, button)
        if button == "LeftButton" and not DB().locked then
            self:StartMoving()
        end
    end)
    main:SetScript("OnMouseUp", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        local d = DB()
        d.point, d.relPoint, d.x, d.y = p, rp, x, y
    end)
    main:SetScript("OnUpdate", OnUpdate)

    -- Icon container
    local iconSize = 44
    local iconFrame = CreateFrame("Frame", nil, main, "BackdropTemplate")
    iconFrame:SetSize(iconSize, iconSize)
    iconFrame:SetPoint("LEFT", main, "LEFT", 7, 0)
    iconFrame:SetBackdrop({
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    iconFrame:SetBackdropBorderColor(0, 0, 0, 0.85)

    iconTex = iconFrame:CreateTexture(nil, "ARTWORK")
    iconTex:SetTexture(ResolveIcon())
    iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    iconTex:SetPoint("TOPLEFT", iconFrame, "TOPLEFT", 1, -1)
    iconTex:SetPoint("BOTTOMRIGHT", iconFrame, "BOTTOMRIGHT", -1, 1)

    -- Bounce count badge (black backdrop + text, drawn above glow via frame level)
    countBg = CreateFrame("Frame", nil, iconFrame, "BackdropTemplate")
    countBg:SetSize(22, 20)
    countBg:SetPoint("BOTTOMRIGHT", iconFrame, "BOTTOMRIGHT", 4, -3)
    countBg:SetFrameLevel(iconFrame:GetFrameLevel() + 8)
    countBg:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    countBg:SetBackdropColor(0, 0, 0, 0.88)
    countBg:SetBackdropBorderColor(0, 0, 0, 0.95)
    countBg:Hide()

    countText = countBg:CreateFontString(nil, "OVERLAY")
    countText:SetFont("Fonts\\FRIZQT__.TTF", 16, "OUTLINE")
    countText:SetTextColor(1, 0.82, 0, 1)
    countText:SetPoint("CENTER", countBg, "CENTER", 0, -1)

    -- Pulsing glow: two additive layers — an outer soft halo and an inner brightener.
    iconGlow = iconFrame:CreateTexture(nil, "OVERLAY", nil, 1)
    iconGlow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    iconGlow:SetBlendMode("ADD")
    iconGlow:SetVertexColor(1, 0.85, 0.30, 1)
    iconGlow:SetPoint("TOPLEFT", iconFrame, "TOPLEFT", -16, 16)
    iconGlow:SetPoint("BOTTOMRIGHT", iconFrame, "BOTTOMRIGHT", 16, -16)
    iconGlow:Hide()

    iconGlow2 = iconFrame:CreateTexture(nil, "OVERLAY", nil, 0)
    iconGlow2:SetTexture("Interface\\Buttons\\WHITE8X8")
    iconGlow2:SetBlendMode("ADD")
    iconGlow2:SetVertexColor(1, 0.68, 0.15, 1)
    iconGlow2:SetPoint("TOPLEFT", iconFrame, "TOPLEFT", -4, 4)
    iconGlow2:SetPoint("BOTTOMRIGHT", iconFrame, "BOTTOMRIGHT", 4, -4)
    iconGlow2:Hide()

    -- Target name (upper-right of icon)
    nameText = main:CreateFontString(nil, "OVERLAY")
    nameText:SetFont("Fonts\\FRIZQT__.TTF", 14, "OUTLINE")
    nameText:SetJustifyH("LEFT")
    nameText:SetPoint("TOPLEFT", iconFrame, "TOPRIGHT", 9, -1)
    nameText:SetShadowColor(0, 0, 0, 1)
    nameText:SetShadowOffset(1, -1)

    -- Cooldown bar (top, blue) — the shorter timer
    cdBar = CreateFrame("StatusBar", nil, main, "BackdropTemplate")
    cdBar:SetSize(170, 7)
    cdBar:SetPoint("TOPLEFT", nameText, "BOTTOMLEFT", 0, -5)
    cdBar:SetMinMaxValues(0, 1)
    cdBar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    cdBar:SetStatusBarColor(0.31, 0.58, 0.96, 1)
    cdBar:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    cdBar:SetBackdropColor(0, 0, 0, 0.6)
    cdBar:SetBackdropBorderColor(0, 0, 0, 0.9)

    -- Duration bar (bottom, gold) — the longer timer
    durationBar = CreateFrame("StatusBar", nil, main, "BackdropTemplate")
    durationBar:SetSize(170, 7)
    durationBar:SetPoint("TOPLEFT", cdBar, "BOTTOMLEFT", 0, -3)
    durationBar:SetMinMaxValues(0, 1)
    durationBar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    durationBar:SetStatusBarColor(0.95, 0.76, 0.29, 1)
    durationBar:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    durationBar:SetBackdropColor(0, 0, 0, 0.6)
    durationBar:SetBackdropBorderColor(0, 0, 0, 0.9)

    -- Drag handle (shown when unlocked)
    dragHandle = main:CreateTexture(nil, "OVERLAY")
    dragHandle:SetTexture("Interface\\Buttons\\WHITE8X8")
    dragHandle:SetVertexColor(1, 0.84, 0, 0.75)
    dragHandle:SetSize(4, 30)
    dragHandle:SetPoint("RIGHT", main, "LEFT", -4, 0)
    dragHandle:Hide()

    ApplyIdleVisual()
end

-- ── Config frame ─────────────────────────────────────────────────────

function ApplyBgAlpha()
    if not main then return end
    main:SetBackdropColor(0.06, 0.05, 0.08, DB().bgAlpha or 0.85)
end

function UpdateLockVisuals()
    if DB().locked then
        dragHandle:Hide()
        main:SetBackdropBorderColor(0, 0, 0, 0.9)
        main:EnableMouse(false)
    else
        dragHandle:Show()
        main:SetBackdropBorderColor(1, 0.84, 0, 0.75)
        main:EnableMouse(true)
    end
end

local function CreateConfigFrame()
    config = CreateFrame("Frame", "PomPomConfig", UIParent, "BackdropTemplate")
    config:SetSize(292, 296)
    config:SetPoint("CENTER")
    config:SetFrameStrata("DIALOG")
    config:SetMovable(true)
    config:EnableMouse(true)
    config:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
        insets   = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    config:SetBackdropColor(0.09, 0.09, 0.10, 0.70)
    config:SetBackdropBorderColor(0.02, 0.02, 0.02, 0.95)
    config:Hide()

    config:SetScript("OnMouseDown", function(self) self:StartMoving() end)
    config:SetScript("OnMouseUp",   function(self) self:StopMovingOrSizing() end)

    -- Title: bold gold "PomPom" + small-caps subtitle sharing the baseline
    local title = config:CreateFontString(nil, "OVERLAY")
    title:SetFont("Fonts\\FRIZQT__.TTF", 17, "OUTLINE")
    title:SetTextColor(1, 0.82, 0, 1)
    title:SetShadowColor(0, 0, 0, 1)
    title:SetShadowOffset(1, -1)
    title:SetPoint("TOPLEFT", config, "TOPLEFT", 14, -14)
    title:SetText("PomPom")

    local subtitle = config:CreateFontString(nil, "OVERLAY")
    subtitle:SetFont("Fonts\\FRIZQT__.TTF", 10, "OUTLINE")
    subtitle:SetTextColor(0.72, 0.68, 0.60, 1)
    subtitle:SetPoint("BOTTOMLEFT", title, "BOTTOMRIGHT", 10, 2)
    subtitle:SetText("PRAYER OF MENDING TRACKER")

    -- Hairline divider under the title
    local rule = config:CreateTexture(nil, "OVERLAY")
    rule:SetTexture("Interface\\Buttons\\WHITE8X8")
    rule:SetVertexColor(1, 0.82, 0, 0.35)
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    rule:SetPoint("RIGHT", subtitle, "RIGHT", 0, 0)

    local close = CreateFrame("Button", nil, config, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", config, "TOPRIGHT", -3, -3)

    -- Lock checkbox
    configLock = CreateFrame("CheckButton", "PomPomConfigLock", config, "UICheckButtonTemplate")
    configLock:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -14)
    _G[configLock:GetName() .. "Text"]:SetText("Lock frame")
    configLock:SetScript("OnClick", function(self)
        DB().locked = self:GetChecked() and true or false
        UpdateLockVisuals()
    end)

    local function ApplySoundEnabledUI()
        if not configSoundPick then return end
        -- When PoM isn't available, availability owns the disable — don't fight it.
        if not pomAvailable then
            UIDropDownMenu_DisableDropDown(configSoundPick)
            if configSoundTest then configSoundTest:Disable() end
            return
        end
        if DB().sound then
            UIDropDownMenu_EnableDropDown(configSoundPick)
            configSoundTest:Enable()
        else
            UIDropDownMenu_DisableDropDown(configSoundPick)
            configSoundTest:Disable()
        end
    end

    -- Enable sounds checkbox
    configSound = CreateFrame("CheckButton", "PomPomConfigSound", config, "UICheckButtonTemplate")
    configSound:SetPoint("TOPLEFT", configLock, "BOTTOMLEFT", 0, -6)
    _G[configSound:GetName() .. "Text"]:SetText("Enable sounds")
    configSound:SetScript("OnClick", function(self)
        DB().sound = self:GetChecked() and true or false
        ApplySoundEnabledUI()
    end)

    -- Fade out of combat checkbox
    configFadeOOC = CreateFrame("CheckButton", "PomPomConfigFadeOOC", config, "UICheckButtonTemplate")
    configFadeOOC:SetPoint("TOPLEFT", configSound, "BOTTOMLEFT", 0, -6)
    _G[configFadeOOC:GetName() .. "Text"]:SetText("Fade out of combat")
    configFadeOOC:SetScript("OnClick", function(self)
        DB().fadeOOC = self:GetChecked() and true or false
        ApplyFadeState()
    end)

    -- Sound dropdown + Test button
    configSoundPick = CreateFrame("Frame", "PomPomConfigSoundPick", config, "UIDropDownMenuTemplate")
    configSoundPick:SetPoint("TOPLEFT", configFadeOOC, "BOTTOMLEFT", -12, -2)
    UIDropDownMenu_SetWidth(configSoundPick, 150)

    local function OnPick(self, idx)
        if not SOUND_PRESETS[idx] then return end
        DB().soundIndex = idx
        UIDropDownMenu_SetSelectedID(configSoundPick, idx)
        UIDropDownMenu_SetText(configSoundPick, SOUND_PRESETS[idx].name)
    end

    UIDropDownMenu_Initialize(configSoundPick, function(self, level)
        for i, snd in ipairs(SOUND_PRESETS) do
            local info = UIDropDownMenu_CreateInfo()
            info.text     = snd.name
            info.value    = i
            info.checked  = (DB().soundIndex == i)
            info.func     = function(btn) OnPick(btn, i) end
            UIDropDownMenu_AddButton(info, level)
        end
    end)

    -- Scale the flyout list to 75% when our sound picker opens it.
    -- The list frame (DropDownListN) is parented to UIParent, so scaling
    -- the picker itself wouldn't affect the flyout — we hook after ToggleDropDownMenu.
    hooksecurefunc("ToggleDropDownMenu", function(level)
        level = level or 1
        local list = _G["DropDownList" .. level]
        if list and list:IsShown() and UIDROPDOWNMENU_OPEN_MENU == configSoundPick then
            list:SetScale(0.75)
        end
    end)

    configSoundTest = CreateFrame("Button", "PomPomConfigSoundTest", config, "UIPanelButtonTemplate")
    configSoundTest:SetSize(60, 22)
    configSoundTest:SetPoint("LEFT", configSoundPick, "RIGHT", -10, 2)
    configSoundTest:SetText("Test")
    configSoundTest:SetScript("OnClick", function() PlayPomSound(DB().soundIndex) end)

    -- Scale slider
    configScale = CreateFrame("Slider", "PomPomConfigScale", config, "OptionsSliderTemplate")
    configScale:SetPoint("TOPLEFT", configSoundPick, "BOTTOMLEFT", 12, -20)
    configScale:SetSize(240, 16)
    configScale:SetMinMaxValues(0.5, 2.0)
    configScale:SetValueStep(0.05)
    if configScale.SetObeyStepOnDrag then configScale:SetObeyStepOnDrag(true) end
    _G[configScale:GetName() .. "Low"]:SetText("0.5")
    _G[configScale:GetName() .. "High"]:SetText("2.0")
    _G[configScale:GetName() .. "Text"]:SetText("Scale")
    configScale:SetScript("OnValueChanged", function(self, value)
        DB().scale = value
        if main then main:SetScale(value) end
    end)

    -- Background opacity slider
    configBgAlpha = CreateFrame("Slider", "PomPomConfigBgAlpha", config, "OptionsSliderTemplate")
    configBgAlpha:SetPoint("TOPLEFT", configScale, "BOTTOMLEFT", 0, -32)
    configBgAlpha:SetSize(240, 16)
    configBgAlpha:SetMinMaxValues(0, 1)
    configBgAlpha:SetValueStep(0.05)
    if configBgAlpha.SetObeyStepOnDrag then configBgAlpha:SetObeyStepOnDrag(true) end
    _G[configBgAlpha:GetName() .. "Low"]:SetText("0%")
    _G[configBgAlpha:GetName() .. "High"]:SetText("100%")
    _G[configBgAlpha:GetName() .. "Text"]:SetText("Background opacity")
    configBgAlpha:SetScript("OnValueChanged", function(self, value)
        DB().bgAlpha = value
        ApplyBgAlpha()
    end)

    -- Availability message (shown when PoM is not usable on this character)
    availabilityLabel = config:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    availabilityLabel:SetPoint("BOTTOMLEFT", config, "BOTTOMLEFT", 14, 14)
    availabilityLabel:SetPoint("BOTTOMRIGHT", config, "BOTTOMRIGHT", -14, 14)
    availabilityLabel:SetJustifyH("LEFT")
    availabilityLabel:SetJustifyV("MIDDLE")
    availabilityLabel:SetTextColor(1, 0.55, 0.35, 1)
    availabilityLabel:Hide()

    config:SetScript("OnShow", function()
        local d = DB()
        configLock:SetChecked(d.locked and true or false)
        configScale:SetValue(d.scale or 1.0)
        configBgAlpha:SetValue(d.bgAlpha or 0.85)
        configSound:SetChecked(d.sound and true or false)
        configFadeOOC:SetChecked(d.fadeOOC and true or false)
        local idx = d.soundIndex or 1
        if not SOUND_PRESETS[idx] then idx = 1; d.soundIndex = 1 end
        UIDropDownMenu_SetSelectedID(configSoundPick, idx)
        UIDropDownMenu_SetText(configSoundPick, SOUND_PRESETS[idx].name)
        ApplySoundEnabledUI()
        ApplyConfigAvailability()
    end)
end

-- ── Slash command ────────────────────────────────────────────────────

SLASH_POMPOM1 = "/pom"
SLASH_POMPOM2 = "/pompom"
SlashCmdList["POMPOM"] = function(msg)
    if msg and msg:lower():match("^%s*probe") then Probe() return end
    if not config then return end
    if config:IsShown() then config:Hide() else config:Show() end
end

-- ── Init ─────────────────────────────────────────────────────────────

local ev = CreateFrame("Frame")

function UpdateAvailability()
    pomAvailable, availabilityReason = CheckAvailability()

    if pomAvailable and not mainCreated then
        CreateMainFrame()
        UpdateLockVisuals()
        mainCreated = true
    end

    if main then
        if pomAvailable then
            main:Show()
        else
            main:Hide()
            GoIdle()
        end
    end

    if COMBAT_LOG_BLOCKED then
        -- no combat log here: track the buff itself instead
        if pomAvailable then
            ev:RegisterEvent("UNIT_AURA")
            ev:RegisterEvent("GROUP_ROSTER_UPDATE")
            ev:RegisterEvent("UNIT_SPELLCAST_SENT")
            ev:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
            ScanAuras()
        else
            ev:UnregisterEvent("UNIT_AURA")
            ev:UnregisterEvent("GROUP_ROSTER_UPDATE")
            ev:UnregisterEvent("UNIT_SPELLCAST_SENT")
            ev:UnregisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        end
    elseif pomAvailable then
        ev:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    else
        ev:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    end

    ApplyConfigAvailability()
    ApplyFadeState()
end

ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_LOGIN" then
        DB()
        CreateConfigFrame()
        inCombat = UnitAffectingCombat("player") and true or false
        self:RegisterEvent("SPELLS_CHANGED")
        self:RegisterEvent("PLAYER_REGEN_ENABLED")
        self:RegisterEvent("PLAYER_REGEN_DISABLED")
        UpdateAvailability()
        print("|cffFFD100PomPom|r loaded. Use |cffFFD100/pom|r for options.")
        if COMBAT_LOG_BLOCKED then
            print("|cffFFD100PomPom|r: this client blocks the combat log, so PomPom tracks the Prayer of Mending buff out of combat. In combat it beeps whenever PoM comes off cooldown. |cffFFD100/pom probe|r shows what it can see.")
        end
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        HandleCombatLog()
    elseif event == "UNIT_AURA" then
        local unit = ...
        if unit == "player" or (type(unit) == "string" and not IsSecret(unit)
            and (unit:match("^party%d") or unit:match("^raid%d"))) then
            ScanAuras()
        end
    elseif event == "GROUP_ROSTER_UPDATE" then
        ScanAuras()
    elseif event == "UNIT_SPELLCAST_SENT" then
        OnSpellcastSent(...)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        OnSpellcastSucceeded(...)
    elseif event == "PLAYER_REGEN_DISABLED" then
        inCombat = true
        if COMBAT_LOG_BLOCKED then
            state.hidden = true
            if durationBar then durationBar:Hide() end
            if state.active then ApplyActiveVisual() end
        end
        ApplyFadeState()
    elseif event == "PLAYER_REGEN_ENABLED" then
        inCombat = false
        if COMBAT_LOG_BLOCKED then
            state.hidden = false
            readyCue = false
            if durationBar then durationBar:Show() end
            if state.active then ApplyActiveVisual() end
            ScanAuras() -- buffs are readable again: resync
        end
        ApplyFadeState()
    elseif event == "SPELLS_CHANGED" then
        UpdateAvailability()
    end
end)
