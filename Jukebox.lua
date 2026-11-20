-- Jukebox: play your own .mp3 / .wav files in game, with shuffle, loop and combat music.
local ADDON = ...
local SOUND_DIR = "Interface\\AddOns\\" .. ADDON .. "\\Sounds\\"
local WAR_FOLDER   = "warmode"  -- tracks in Sounds\Warmode play during combat
local COMBAT_GRACE = 3          -- seconds out of combat before combat music ends
local DUCK_TIME    = 1          -- seconds to fade the playlist down when combat starts
-- Volume the playlist channel drops to in combat. Not 0: the game may stop or stop tracking a
-- sound whose channel is at exactly 0, and then the song can't come back after combat.
local DUCK_FLOOR   = 0.01

-- Master isn't offered: Jukebox fades and mutes by moving a channel's volume,
-- and doing that to Master would affect every game sound.
local CHANNELS   = { "Music", "SFX", "Ambience", "Dialog" }
local WAR_CHANNELS = { "Auto", "Music", "SFX", "Ambience", "Dialog" }
local LOOP_MODES = { "off", "all", "one" }
local LOOP_LABEL = { off = "Off", all = "All", one = "One" }
local FADE_CHOICES = { 0, 1, 2, 3, 5, 8 }
-- Volume setting for each channel Jukebox can play on.
local VOLUME_CVAR = {
    Music    = "Sound_MusicVolume",
    SFX      = "Sound_SFXVolume",
    Ambience = "Sound_AmbienceVolume",
    Dialog   = "Sound_DialogVolume",
}

local DEFAULTS = {
    shuffle       = false,
    loop          = "all",     -- "off" | "all" | "one"
    channel       = "Ambience",
    muteGameMusic = true,      -- turn off WoW's own music while a track plays
    autoplay      = false,     -- start playing on login
    warmode       = true,      -- play a random Warmode track in combat
    keepPlaying   = true,      -- keep the playlist song running (muted) during combat
    fadeOut       = 3,         -- seconds to fade out combat music when combat ends
    fadeIn        = 2,         -- seconds to fade combat music in when it starts (0 = start at full volume)
    warChannel    = "Auto",    -- channel for combat songs: "Auto" or one of CHANNELS
    shown         = true,
}

local db
local tracks    = {}   -- normal playlist: { file, name, length }
local warTracks = {}   -- combat tracks (Sounds\Warmode)
local order     = {}   -- play order: indexes into tracks
local pos       = 0    -- current position in order
local main = {}        -- the playlist song: handle, start, track, index
local war  = {}        -- the combat song:   handle, start, track, index, last
local inWar, resumeIndex, combatEndAt
local pendingResume, resumeAt   -- restart mode: playlist track waiting for the combat song to fade
local checkMainAt               -- after combat: when to check the playlist song survived being muted
local fader                     -- volume fade in progress on the playlist channel
local warFader                  -- volume fade-in in progress on the combat channel
local tailUntil = 0             -- a fading song is still audible until this time
local quickFails = 0
local warnedNoLength = false
local UpdateUI                  -- forward declaration

local floor, random, format = math.floor, math.random, string.format
local HasIsPlaying = C_Sound and C_Sound.IsPlaying and true or false

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffJukebox:|r " .. msg)
end

local function Debug(fmt, ...)
    if db and db.debug then
        DEFAULT_CHAT_FRAME:AddMessage("|cff888888Jukebox debug:|r " .. format(fmt, ...))
    end
end

local function FormatTime(s)
    s = floor((s or 0) + 0.5)
    if s < 0 then s = 0 end
    return format("%d:%02d", floor(s / 60), s % 60)
end

------------------------------------------------------------------------
-- Which channel combat songs play on
------------------------------------------------------------------------
-- Combat songs never use Master: fade-in works by raising the combat channel's volume,
-- and fading Master would fade every game sound.
local function WarFadeIn() return (db.fadeIn or 0) > 0 end

-- Auto: Dialog, or Ambience if the playlist is already on Dialog.
local function WarChannel()
    if db.warChannel ~= "Auto" and VOLUME_CVAR[db.warChannel] then return db.warChannel end
    return db.channel == "Dialog" and "Ambience" or "Dialog"
end

-- The playlist can only be muted on its own if combat songs use a different channel.
local function CanDuck()
    return db.keepPlaying and VOLUME_CVAR[db.channel] ~= nil and WarChannel() ~= db.channel
end

------------------------------------------------------------------------
-- Game music muting (restores the player's own setting afterwards)
------------------------------------------------------------------------
-- Muting game music turns off the whole Music channel, so it would also mute
-- our own songs if either the playlist or the combat songs play there.
local function CanMuteGameMusic()
    return db.muteGameMusic and db.channel ~= "Music" and WarChannel() ~= "Music"
end

local function SetGameMusicMuted(mute)
    if mute and not CanMuteGameMusic() then mute = false end   -- give music back if we can't keep it off
    if mute then
        if db.savedMusicCVar == nil then
            db.savedMusicCVar = GetCVar("Sound_EnableMusic")
            SetCVar("Sound_EnableMusic", "0")
            Debug("game music off (was Sound_EnableMusic=%s)", tostring(db.savedMusicCVar))
        elseif GetCVar("Sound_EnableMusic") ~= "0" then
            -- Something else (another addon, or the game) turned music back on while our song plays.
            SetCVar("Sound_EnableMusic", "0")
            Debug("game music was turned back on by something else; turned it off again")
        end
    elseif db.savedMusicCVar ~= nil then
        SetCVar("Sound_EnableMusic", db.savedMusicCVar)
        Debug("game music restored (Sound_EnableMusic=%s)", tostring(db.savedMusicCVar))
        db.savedMusicCVar = nil
    end
end

------------------------------------------------------------------------
-- Muting the playlist channel during combat ("ducking")
------------------------------------------------------------------------

local function Duck(dur)
    local cvar = VOLUME_CVAR[db.channel]
    if not cvar then return end
    if not db.duck then
        local original = GetCVar(cvar)
        db.duck = { cvar = cvar, original = original, value = tonumber(original) or 1 }
    end
    local to = math.min(DUCK_FLOOR, db.duck.value)
    fader = { from = tonumber(GetCVar(db.duck.cvar)) or db.duck.value, to = to, t0 = GetTime(), dur = dur }
    Debug("muting %s: %s -> %.3f over %.1fs (original %s)", cvar, GetCVar(cvar), to, dur, db.duck.original)
end

-- Bring the playlist channel back to the player's volume, over dur seconds (0 = now).
local function Unduck(dur)
    if not db.duck then fader = nil return end
    if not dur or dur <= 0 then
        fader = nil
        SetCVar(db.duck.cvar, db.duck.original)
        Debug("%s restored to %s", db.duck.cvar, db.duck.original)
        db.duck = nil
        return
    end
    fader = { from = tonumber(GetCVar(db.duck.cvar)) or 0, to = db.duck.value, t0 = GetTime(), dur = dur, restore = true }
    Debug("fading %s back in: %s -> %s over %.1fs", db.duck.cvar, GetCVar(db.duck.cvar), db.duck.original, dur)
end

local function UpdateFader()
    if not db.duck then fader = nil return end
    local p = (GetTime() - fader.t0) / math.max(fader.dur, 0.01)
    if p >= 1 then
        if fader.restore then
            Unduck(0)
        else
            SetCVar(db.duck.cvar, format("%.3f", fader.to))
            fader = nil
        end
    else
        SetCVar(db.duck.cvar, format("%.3f", fader.from + (fader.to - fader.from) * p))
    end
end

-- Put the combat channel back to the player's volume right away.
local function RestoreWarVolume()
    warFader = nil
    if db.warVol then
        SetCVar(db.warVol.cvar, db.warVol.original)
        Debug("%s restored to %s", db.warVol.cvar, db.warVol.original)
        db.warVol = nil
    end
end

-- Call just before a combat song starts, so it begins quiet.
local function BeginWarFadeIn()
    local cvar = VOLUME_CVAR[WarChannel()]
    if not cvar then return end
    if db.warVol and db.warVol.cvar ~= cvar then RestoreWarVolume() end   -- combat channel changed
    if not db.warVol then
        local original = GetCVar(cvar)
        db.warVol = { cvar = cvar, original = original, value = tonumber(original) or 1 }
    end
    -- Start near silent, not at 0: the game may drop a sound whose channel is at exactly 0.
    local from = math.min(DUCK_FLOOR, db.warVol.value)
    SetCVar(cvar, format("%.3f", from))
    warFader = { from = from, to = db.warVol.value, t0 = GetTime(), dur = db.fadeIn }
    Debug("fading combat music in: %s %.3f -> %s over %.1fs", cvar, from, db.warVol.original, db.fadeIn)
end

local function UpdateWarFader()
    if not db.warVol then warFader = nil return end
    local p = (GetTime() - warFader.t0) / math.max(warFader.dur, 0.01)
    if p >= 1 then
        RestoreWarVolume()
    else
        SetCVar(db.warVol.cvar, format("%.3f", warFader.from + (warFader.to - warFader.from) * p))
    end
end

-- Put every channel Jukebox has changed back to the player's volume.
local function RestoreVolumes()
    Unduck(0)
    RestoreWarVolume()
end

------------------------------------------------------------------------
-- Play order
------------------------------------------------------------------------
local function BuildOrder(first)
    wipe(order)
    for i = 1, #tracks do order[i] = i end
    if db.shuffle then
        for i = #order, 2, -1 do
            local j = random(i)
            order[i], order[j] = order[j], order[i]
        end
    end
    if first and db.shuffle then
        for i, v in ipairs(order) do
            if v == first then table.remove(order, i) break end
        end
        table.insert(order, 1, first)
    end
end

local function SetPosTo(index)
    for i, v in ipairs(order) do
        if v == index then pos = i return end
    end
    pos = 0
end

------------------------------------------------------------------------
-- Playback
------------------------------------------------------------------------
local function StopVoice(v, fadeMs)
    if v.handle then
        if fadeMs and fadeMs > 0 then
            StopSound(v.handle, fadeMs)
            tailUntil = math.max(tailUntil, GetTime() + fadeMs / 1000)
        else
            StopSound(v.handle)
        end
    end
    v.handle, v.start, v.track, v.index = nil, nil, nil, nil
end

-- Stop everything. Also used as the Stop button's OnClick, so fadeMs may not be a number.
local function Stop(fadeMs)
    fadeMs = type(fadeMs) == "number" and fadeMs or 500
    StopVoice(main, fadeMs)
    StopVoice(war, fadeMs)
    inWar, resumeIndex, combatEndAt = false, nil, nil
    pendingResume, resumeAt, checkMainAt = nil, nil, nil
    quickFails = 0
    RestoreVolumes()
    UpdateUI()
end

local function StartVoice(v, t, index, channel)
    StopVoice(v)
    local willPlay, h = PlaySoundFile(SOUND_DIR .. t.file, channel)
    if not willPlay then
        Print(format("Can't play \"%s\". Check that the file exists and that the %s sound channel isn't muted or disabled.", t.name, channel))
        Stop(0)
        return false
    end
    v.handle, v.start, v.track, v.index = h, GetTime(), t, index
    SetGameMusicMuted(true)
    if not HasIsPlaying and not t.length and not warnedNoLength then
        warnedNoLength = true
        Print("This track has no length set, so it can't move to the next track on its own. Run UpdatePlaylist.bat to fill in lengths.")
    end
    return true
end

-- Leave combat music right away (used when the player picks a playlist song by hand).
local function ExitWar(fadeMs)
    inWar, resumeIndex, combatEndAt = false, nil, nil
    StopVoice(war, fadeMs)
    RestoreVolumes()
end

-- auto = true when the playlist moves on by itself (song ended, or resuming after combat).
local function PlayIndex(index, auto)
    local t = tracks[index]
    if not t then return end
    pendingResume, resumeAt, checkMainAt = nil, nil, nil
    if inWar and not auto then ExitWar(500) end
    StartVoice(main, t, index, db.channel)
    UpdateUI()
end

local function PlayWar()
    local n = #warTracks
    if n == 0 then return end
    local i = random(n)
    if n > 1 and i == war.last then i = i % n + 1 end   -- never the same song twice in a row
    if WarFadeIn() then BeginWarFadeIn() end
    if StartVoice(war, warTracks[i], i, WarChannel()) then
        war.last, inWar = i, true
    end
    UpdateUI()
end

local function Advance(step, auto)
    if #tracks == 0 then return end
    if auto and db.loop == "one" and main.index then
        return PlayIndex(main.index, true)
    end
    if #order ~= #tracks then BuildOrder(main.index); SetPosTo(main.index) end

    local newPos = pos + step
    if newPos > #order then
        if auto and db.loop == "off" then
            StopVoice(main)
            UpdateUI()
            return
        end
        if db.shuffle then
            local last = order[#order]
            BuildOrder()
            if #order > 1 and order[1] == last then order[1], order[2] = order[2], order[1] end
        end
        newPos = 1
    elseif newPos < 1 then
        newPos = #order
    end
    pos = newPos
    PlayIndex(order[pos], auto)
end

-- Next / previous buttons: during combat they pick another combat song.
local function Skip(step)
    quickFails = 0
    if inWar then PlayWar() else Advance(step) end
end

local function PlayTrack(index)            -- explicit choice, e.g. clicking the list
    if not tracks[index] then return end
    if db.shuffle then BuildOrder(index) end
    SetPosTo(index)
    quickFails = 0
    PlayIndex(index)
end

local function Play()
    if main.handle then return end
    if #tracks == 0 then
        Print("Playlist is empty. Put .mp3/.wav files in Interface\\AddOns\\Jukebox\\Sounds, run UpdatePlaylist.bat, then restart the game.")
        return
    end
    if pos < 1 or pos > #order then
        BuildOrder()
        pos = 1
    end
    quickFails = 0
    PlayIndex(order[pos])
end

local function SetShuffle(on)
    db.shuffle = on and true or false
    local cur = main.index or resumeIndex or pendingResume or order[pos]
    BuildOrder(cur)
    if cur then SetPosTo(cur) else pos = 0 end
    UpdateUI()
end

local function SetLoop(mode)
    db.loop = mode
    UpdateUI()
end

local function SetChannel(ch)
    local mainIndex = main.handle and main.index
    local warTrack, warIndex = war.handle and war.track, war.index
    RestoreVolumes()
    db.channel = ch
    if not CanMuteGameMusic() then SetGameMusicMuted(false) end
    -- Restart whatever was playing on the new channel(s).
    if mainIndex then StartVoice(main, tracks[mainIndex], mainIndex, ch) end
    if inWar and warTrack then
        StartVoice(war, warTrack, warIndex, WarChannel())
        if main.handle then
            if CanDuck() then
                Duck(0.1)
            else
                resumeIndex = main.index   -- can't mute this channel: restart the song after combat
                StopVoice(main)
            end
        end
    end
    UpdateUI()
end

local function SetWarChannel(ch)
    db.warChannel = ch
    -- If a combat song is playing, restart everything on the new channels.
    if inWar then SetChannel(db.channel) else RestoreWarVolume() end
    if not CanMuteGameMusic() then SetGameMusicMuted(false) end
    UpdateUI()
end

local function SetKeepPlaying(on)
    db.keepPlaying = on and true or false
    UpdateUI()
end

------------------------------------------------------------------------
-- Combat (Warmode)
------------------------------------------------------------------------
local function OnCombatStart()
    combatEndAt, checkMainAt = nil, nil
    if inWar or not db.warmode or #warTracks == 0 then return end
    quickFails = 0
    Debug("combat start: playlist song=%s, channel=%s, keep playing=%s",
        main.handle and ("\"" .. main.track.name .. "\"") or "none", db.channel, tostring(CanDuck()))
    if CanDuck() then
        -- Keep the playlist song running, fade its channel to silent, play combat music on its own channel.
        if main.handle then Duck(DUCK_TIME) end
        PlayWar()
    else
        -- The playlist can't be muted on its own: stop it and restart it after combat.
        local r = (main.handle and main.index) or pendingResume
        StopVoice(main)
        pendingResume, resumeAt = nil, nil
        PlayWar()
        if inWar then resumeIndex = r end
    end
end

local function EndWarmode()
    combatEndAt = nil
    if not inWar then return end
    inWar = false
    local fade = db.fadeOut or 0
    StopVoice(war, fade * 1000)
    quickFails = 0
    if db.duck then
        local fadeIn = math.max(fade, 0.5)
        if main.handle then
            Debug("combat over: playlist song \"%s\" at %s, game says playing=%s",
                main.track.name, FormatTime(GetTime() - main.start),
                tostring(not HasIsPlaying or C_Sound.IsPlaying(main.handle)))
            -- Once the volume is fully back, make sure the song survived being muted.
            checkMainAt = GetTime() + fadeIn + 0.3
        else
            Debug("combat over: no playlist song to bring back")
        end
        Unduck(fadeIn)   -- fade the playlist back in while the combat song fades out
    elseif resumeIndex and tracks[resumeIndex] then
        local r = resumeIndex
        if fade > 0 then
            pendingResume, resumeAt = r, GetTime() + fade
        else
            PlayIndex(r, true)
        end
    end
    resumeIndex = nil
    UpdateUI()
end

local function SetWarmode(on)
    db.warmode = on and true or false
    if not db.warmode then
        EndWarmode()
    elseif InCombatLockdown() or UnitAffectingCombat("player") then
        OnCombatStart()
    end
    UpdateUI()
end

------------------------------------------------------------------------
-- Watch for songs ending, leaving combat, and volume fades.
------------------------------------------------------------------------
-- lengthOnly: ignore the game's "is it playing" answer (used while the song is muted,
-- because the game may report a silent sound as not playing).
local function VoiceEnded(v, now, lengthOnly)
    local played = now - v.start
    if HasIsPlaying and not lengthOnly and played > 0.75 and not C_Sound.IsPlaying(v.handle) then
        return true, played, "game says it stopped"
    end
    local len = v.track and v.track.length
    if len and len > 0 and played >= len + 0.5 then return true, played, "length reached" end
    return false, played
end

-- Returns false (and stops) if songs keep ending the moment they start.
local function CheckQuickFail(played, poolSize)
    if played < 2 then
        quickFails = quickFails + 1
        if quickFails >= math.max(poolSize, 1) then
            Print("Tracks stop right after they start. Files may be missing (restart the game after adding new files) or the sound channel may be muted.")
            Stop(0)
            return false
        end
    else
        quickFails = 0
    end
    return true
end

local ticker = CreateFrame("Frame")
local acc = 0
ticker:SetScript("OnUpdate", function(_, elapsed)
    if fader then UpdateFader() end
    if warFader then UpdateWarFader() end
    acc = acc + elapsed
    if acc < 0.2 then return end
    acc = 0
    local now = GetTime()

    if combatEndAt and now >= combatEndAt then EndWarmode() end
    if resumeAt and now >= resumeAt then
        local r = pendingResume
        pendingResume, resumeAt = nil, nil
        if r then PlayIndex(r, true) end
    end

    if war.handle then
        local ended, played, why = VoiceEnded(war, now)
        if ended then
            Debug("combat song \"%s\" ended after %s (%s)", war.track.name, FormatTime(played), why)
            war.handle = nil
            if CheckQuickFail(played, #warTracks) then PlayWar() end
        end
    end
    if checkMainAt and now >= checkMainAt then
        checkMainAt = nil
        if main.handle and HasIsPlaying and not C_Sound.IsPlaying(main.handle) then
            -- The game dropped the song while it was muted: start it again.
            Debug("playlist song \"%s\" was stopped by the game while muted; restarting it", main.track.name)
            PlayIndex(main.index, true)
        elseif main.handle then
            Debug("playlist song \"%s\" is back at %s", main.track.name, FormatTime(now - main.start))
        end
    end
    if main.handle then
        -- While muted (or just unmuted), only trust the song's length to decide it has ended.
        local ended, played, why = VoiceEnded(main, now, db.duck ~= nil or checkMainAt ~= nil)
        if ended then
            Debug("playlist song \"%s\" ended after %s (%s)%s", main.track.name, FormatTime(played), why,
                db.duck and ", while muted" or "")
            main.handle = nil
            if CheckQuickFail(played, #tracks) then Advance(1, true) end
        end
    end

    -- Keep game music off while our songs play (other addons may turn it back on),
    -- and give it back once nothing of ours is audible.
    if main.handle or war.handle or pendingResume then
        SetGameMusicMuted(true)
    elseif now >= tailUntil then
        SetGameMusicMuted(false)
    end

    if JukeboxFrame and JukeboxFrame:IsShown() then
        local v = (inWar and war.handle) and war or main
        if v.handle then
            JukeboxFrame.time:SetText(FormatTime(now - v.start) .. " / " .. (v.track.length and FormatTime(v.track.length) or "--:--"))
        end
    end
end)

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------
local frame, rows = nil, {}
local ROW_HEIGHT = 18

local function CycleValue(list, cur)
    for i, v in ipairs(list) do
        if v == cur then return list[i % #list + 1] end
    end
    return list[1]
end

local function MakeCheck(parent, label, x, y, onClick)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", x, y)
    local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    fs:SetText(label)
    cb.label = fs
    cb:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
    return cb
end

local function MakeButton(parent, text, w, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local function CreateUI()
    frame = CreateFrame("Frame", "JukeboxFrame", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(320, 488)
    frame:SetPoint("CENTER")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        db.point = { p, rp, x, y }
    end)
    frame:SetScript("OnShow", function() db.shown = true; UpdateUI() end)
    frame:SetScript("OnHide", function() db.shown = false end)
    if db.point then
        frame:ClearAllPoints()
        frame:SetPoint(db.point[1], UIParent, db.point[2], db.point[3], db.point[4])
    end

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("Jukebox")

    frame.now = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.now:SetPoint("TOPLEFT", 16, -36)
    frame.now:SetPoint("TOPRIGHT", -16, -36)
    frame.now:SetJustifyH("CENTER")
    frame.now:SetWordWrap(false)

    frame.time = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.time:SetPoint("TOP", frame.now, "BOTTOM", 0, -4)

    -- Transport buttons
    local prev = MakeButton(frame, "|<", 50, function() Skip(-1) end)
    prev:SetPoint("TOPLEFT", 22, -72)
    local play = MakeButton(frame, "Play", 80, Play)
    play:SetPoint("LEFT", prev, "RIGHT", 6, 0)
    local stop = MakeButton(frame, "Stop", 80, Stop)
    stop:SetPoint("LEFT", play, "RIGHT", 6, 0)
    local nxt = MakeButton(frame, ">|", 50, function() Skip(1) end)
    nxt:SetPoint("LEFT", stop, "RIGHT", 6, 0)
    frame.play = play

    -- Settings
    frame.shuffle = MakeCheck(frame, "Shuffle", 16, -104, SetShuffle)
    frame.mute = MakeCheck(frame, "Mute game music", 16, -128, function(on)
        db.muteGameMusic = on
        if not on then SetGameMusicMuted(false) elseif main.handle or war.handle then SetGameMusicMuted(true) end
    end)
    frame.autoplay = MakeCheck(frame, "Play on login", 16, -152, function(on) db.autoplay = on end)
    frame.warmode = MakeCheck(frame, "Combat music", 16, -176, SetWarmode)
    frame.keep = MakeCheck(frame, "Keep song playing", 16, -200, SetKeepPlaying)

    frame.loop = MakeButton(frame, "", 120, function() SetLoop(CycleValue(LOOP_MODES, db.loop)) end)
    frame.loop:SetPoint("TOPRIGHT", -18, -104)
    frame.channel = MakeButton(frame, "", 120, function() SetChannel(CycleValue(CHANNELS, db.channel)) end)
    frame.channel:SetPoint("TOPRIGHT", -18, -128)
    frame.fade = MakeButton(frame, "", 120, function()
        db.fadeOut = CycleValue(FADE_CHOICES, db.fadeOut)
        UpdateUI()
    end)
    frame.fade:SetPoint("TOPRIGHT", -18, -152)
    frame.fadeIn = MakeButton(frame, "", 120, function()
        db.fadeIn = CycleValue(FADE_CHOICES, db.fadeIn)
        UpdateUI()
    end)
    frame.fadeIn:SetPoint("TOPRIGHT", -18, -176)
    frame.warChannel = MakeButton(frame, "", 120, function()
        SetWarChannel(CycleValue(WAR_CHANNELS, db.warChannel))
    end)
    frame.warChannel:SetPoint("TOPRIGHT", -18, -200)

    -- Track list
    local listBg = CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
    listBg:SetPoint("TOPLEFT", 12, -230)
    listBg:SetPoint("BOTTOMRIGHT", -12, 12)

    local scroll = CreateFrame("ScrollFrame", nil, listBg, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", -28, 6)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(250, 1)
    scroll:SetScrollChild(child)
    frame.list = child

    frame.empty = listBg:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.empty:SetPoint("TOPLEFT", 12, -12)
    frame.empty:SetPoint("BOTTOMRIGHT", -12, 12)
    frame.empty:SetJustifyV("TOP")
    frame.empty:SetText("No tracks.\n\nPut .mp3 or .wav files in\nInterface\\AddOns\\Jukebox\\Sounds\n(combat music goes in Sounds\\Warmode)\nthen run UpdatePlaylist.bat in the Jukebox folder and restart the game.")

    for i, t in ipairs(tracks) do
        local r = CreateFrame("Button", nil, child)
        r:SetHeight(ROW_HEIGHT)
        r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
        r:SetPoint("RIGHT", scroll, "RIGHT", 0, 0)
        r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        r.label = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.label:SetPoint("LEFT", 4, 0)
        r.label:SetPoint("RIGHT", -40, 0)
        r.label:SetJustifyH("LEFT")
        r.label:SetWordWrap(false)
        r.label:SetText(i .. ". " .. t.name)
        r.len = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.len:SetPoint("RIGHT", -4, 0)
        r.len:SetText(t.length and FormatTime(t.length) or "")
        r:SetScript("OnClick", function() PlayTrack(i) end)
        rows[i] = r
    end
    child:SetHeight(math.max(1, #tracks * ROW_HEIGHT))

    tinsert(UISpecialFrames, "JukeboxFrame")   -- Escape closes it
end

UpdateUI = function()
    if not frame then return end
    local v = (inWar and war.track) and war or main
    if v.track then
        frame.now:SetText((v == war and "|cffff4040[Warmode]|r " or "") .. v.track.name)
        frame.time:SetText(FormatTime(GetTime() - v.start) .. " / " .. (v.track.length and FormatTime(v.track.length) or "--:--"))
    elseif pendingResume then
        frame.now:SetText("Fading out combat music...")
        frame.time:SetText("Next: " .. tracks[pendingResume].name)
    else
        frame.now:SetText(#tracks > 0 and "Stopped" or "Playlist is empty")
        frame.time:SetText(format("%d track%s, %d combat", #tracks, #tracks == 1 and "" or "s", #warTracks))
    end
    frame.play:SetEnabled(not main.handle and not pendingResume and #tracks > 0)
    frame.shuffle:SetChecked(db.shuffle)
    frame.mute:SetChecked(db.muteGameMusic)
    -- Not possible on the Music channel: it would mute our own songs too.
    local musicChannel = not (db.channel ~= "Music" and WarChannel() ~= "Music")
    frame.mute:SetEnabled(not musicChannel)
    if musicChannel then frame.mute.label:SetTextColor(0.5, 0.5, 0.5) else frame.mute.label:SetTextColor(1, 1, 1) end
    frame.autoplay:SetChecked(db.autoplay)
    frame.warmode:SetChecked(db.warmode)
    frame.keep:SetChecked(db.keepPlaying)
    frame.loop:SetText("Loop: " .. LOOP_LABEL[db.loop])
    frame.channel:SetText("Channel: " .. db.channel)
    frame.fade:SetText(db.fadeOut > 0 and ("Fade out: " .. db.fadeOut .. "s") or "Fade out: Off")
    frame.fadeIn:SetText(db.fadeIn > 0 and ("Fade in: " .. db.fadeIn .. "s") or "Fade in: Off")
    frame.warChannel:SetText("Combat: " .. db.warChannel)
    -- "Keep song playing" can't work when combat songs share the playlist's channel.
    local canKeep = VOLUME_CVAR[db.channel] ~= nil and WarChannel() ~= db.channel
    if canKeep then frame.keep.label:SetTextColor(1, 1, 1) else frame.keep.label:SetTextColor(0.5, 0.5, 0.5) end
    frame.empty:SetShown(#tracks == 0)
    for i, r in ipairs(rows) do
        if i == main.index then
            r.label:SetTextColor(0.2, 1, 0.2)
        else
            r.label:SetTextColor(1, 1, 1)
        end
    end
end

local function ToggleUI()
    if frame:IsShown() then frame:Hide() else frame:Show() end
end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------
local function Help()
    Print("commands:")
    Print("  /jb - show or hide the player")
    Print("  /jb play [number] | stop | next | prev | list")
    Print("  /jb shuffle [on|off]")
    Print("  /jb loop [off|all|one]")
    Print("  /jb channel [Music|SFX|Ambience|Dialog]")
    Print("  /jb mutemusic [on|off]")
    Print("  /jb warmode [on|off] - random Warmode track in combat")
    Print("  /jb keep [on|off] - keep the playlist song playing muted in combat (needs a different channel from combat songs)")
    Print("  /jb fade <seconds> - fade out combat music when combat ends (0 = off)")
    Print("  /jb fadein <seconds> - fade combat music in when it starts (0 = off)")
    Print("  /jb warchannel [Auto|Music|SFX|Ambience|Dialog] - channel for combat songs")
    Print("  /jb debug [on|off] - print what Jukebox is doing, for troubleshooting")
end

local function OnOff(arg, cur)
    if arg == "on" then return true elseif arg == "off" then return false end
    return not cur
end

SLASH_JUKEBOX1, SLASH_JUKEBOX2 = "/jukebox", "/jb"
SlashCmdList.JUKEBOX = function(msg)
    local cmd, arg = strsplit(" ", strtrim(msg or ""):lower(), 2)
    arg = arg and strtrim(arg)
    if cmd == "" or cmd == "show" then
        ToggleUI()
    elseif cmd == "play" then
        local n = tonumber(arg)
        if n then PlayTrack(n) else Play() end
    elseif cmd == "stop" then
        Stop()
    elseif cmd == "next" then
        Skip(1)
    elseif cmd == "prev" then
        Skip(-1)
    elseif cmd == "shuffle" then
        SetShuffle(OnOff(arg, db.shuffle))
        Print("shuffle " .. (db.shuffle and "on" or "off"))
    elseif cmd == "loop" then
        if arg == "off" or arg == "all" or arg == "one" then SetLoop(arg) else SetLoop(CycleValue(LOOP_MODES, db.loop)) end
        Print("loop " .. db.loop)
    elseif cmd == "channel" then
        local found
        for _, c in ipairs(CHANNELS) do
            if c:lower() == arg then found = c end
        end
        SetChannel(found or CycleValue(CHANNELS, db.channel))
        Print("channel " .. db.channel .. ((db.keepPlaying and WarChannel() == db.channel) and " (same as combat songs, so songs will restart after combat instead of playing muted)" or ""))
    elseif cmd == "mutemusic" then
        db.muteGameMusic = OnOff(arg, db.muteGameMusic)
        if not db.muteGameMusic then SetGameMusicMuted(false) elseif main.handle or war.handle then SetGameMusicMuted(true) end
        UpdateUI()
        Print("mute game music " .. (db.muteGameMusic and "on" or "off")
            .. ((db.muteGameMusic and db.channel == "Music") and " (has no effect while the playlist is on the Music channel)" or ""))
    elseif cmd == "warmode" then
        SetWarmode(OnOff(arg, db.warmode))
        Print("combat music " .. (db.warmode and "on" or "off") .. (#warTracks == 0 and " (no tracks in Sounds\\Warmode)" or ""))
    elseif cmd == "keep" then
        SetKeepPlaying(OnOff(arg, db.keepPlaying))
        Print("keep song playing in combat " .. (db.keepPlaying and "on" or "off"))
    elseif cmd == "fade" then
        local n = tonumber(arg)
        if n then
            db.fadeOut = math.min(math.max(n, 0), 30)
        else
            db.fadeOut = CycleValue(FADE_CHOICES, db.fadeOut)
        end
        UpdateUI()
        Print("combat music fade out " .. (db.fadeOut > 0 and (db.fadeOut .. " seconds") or "off"))
    elseif cmd == "fadein" then
        local n = tonumber(arg)
        if n then
            db.fadeIn = math.min(math.max(n, 0), 30)
        else
            db.fadeIn = CycleValue(FADE_CHOICES, db.fadeIn)
        end
        UpdateUI()
        Print("combat music fade in " .. (db.fadeIn > 0 and (db.fadeIn .. " seconds") or "off"))
    elseif cmd == "warchannel" then
        local found
        for _, c in ipairs(WAR_CHANNELS) do
            if c:lower() == arg then found = c end
        end
        SetWarChannel(found or CycleValue(WAR_CHANNELS, db.warChannel))
        local notes = {}
        if db.warChannel == "Auto" then notes[#notes + 1] = "using " .. WarChannel() end
        if db.keepPlaying and WarChannel() == db.channel then notes[#notes + 1] = "same as the playlist, so songs restart after combat" end
        if WarChannel() == "Music" and db.muteGameMusic then notes[#notes + 1] = "game music can't be muted on this channel" end
        Print("combat channel " .. db.warChannel .. (#notes > 0 and (" (" .. table.concat(notes, "; ") .. ")") or ""))
    elseif cmd == "debug" then
        db.debug = OnOff(arg, db.debug)
        Print("debug messages " .. (db.debug and "on" or "off"))
    elseif cmd == "list" then
        if #tracks == 0 then Print("playlist is empty") end
        for i, t in ipairs(tracks) do
            Print(format("%d. %s %s", i, t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
        end
        if #warTracks > 0 then
            Print("Warmode (combat) tracks:")
            for _, t in ipairs(warTracks) do
                Print(format("  %s %s", t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
            end
        end
    else
        Help()
    end
end

------------------------------------------------------------------------
-- Startup
------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("PLAYER_REGEN_DISABLED")   -- entering combat
events:RegisterEvent("PLAYER_REGEN_ENABLED")    -- leaving combat
events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        local isNew = JukeboxDB == nil
        JukeboxDB = JukeboxDB or {}
        db = JukeboxDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        -- Combat songs can no longer use Master.
        if db.warChannel ~= "Auto" and not VOLUME_CVAR[db.warChannel] then db.warChannel = "Auto" end
        -- If the game closed mid-song, give the player back their sound settings.
        if db.savedMusicCVar ~= nil then SetGameMusicMuted(false) end
        RestoreVolumes()
        -- The playlist can no longer use Master (older versions defaulted to it).
        if not VOLUME_CVAR[db.channel] then
            db.channel = (db.warChannel == "Ambience") and "Dialog" or "Ambience"
            if not isNew then db.announceChannelMove = true end
        end
        db.channelMoved = nil   -- no longer used

        for _, t in ipairs(Jukebox_Tracks or {}) do
            if type(t) == "string" then t = { file = t } end
            if type(t) == "table" and t.file then
                local file = t.file:gsub("/", "\\")
                local name = t.name or file:gsub("^.*\\", ""):gsub("%.%w+$", "")
                local len = tonumber(t.length)
                local entry = { file = file, name = name, length = (len and len > 0) and len or nil }
                if file:lower():find("^" .. WAR_FOLDER .. "\\") then
                    warTracks[#warTracks + 1] = entry
                else
                    tracks[#tracks + 1] = entry
                end
            end
        end
        BuildOrder()
    elseif event == "PLAYER_LOGIN" then
        CreateUI()
        if db.shown then frame:Show() else frame:Hide() end
        UpdateUI()
        if db.announceChannelMove then
            db.announceChannelMove = nil
            Print(format("The Master channel is no longer used, so your playlist now plays on the %s channel. Set its volume with the %s slider in WoW's Sound settings.", db.channel, db.channel))
        end
        if db.autoplay and #tracks > 0 then Play() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        OnCombatStart()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if inWar then combatEndAt = GetTime() + COMBAT_GRACE end
    elseif event == "PLAYER_LOGOUT" then
        RestoreVolumes()
        SetGameMusicMuted(false)
    end
end)
