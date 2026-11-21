-- Jukebox: play your own .mp3 / .wav files in game, with shuffle, loop and combat music.
local ADDON = ...
local SOUND_DIR = "Interface\\AddOns\\" .. ADDON .. "\\Sounds\\"
local AMBIANCE_FOLDER = "ambiancemode" -- Sounds\AmbianceMode: the normal background playlist
local DUNGEON_FOLDER  = "dungeonmode"  -- Sounds\DungeonMode: background playlist inside dungeons and raids
local WAR_FOLDER      = "combatmode"   -- Sounds\CombatMode: plays during combat
local ELITE_FOLDER    = "elitemode"    -- Sounds\EliteMode: plays while an elite is engaged
local BOSS_FOLDER     = "bossmode"     -- Sounds\BossMode: plays while a boss is engaged
local COMBAT_GRACE = 3          -- seconds out of combat before combat music ends
-- Every switch between music (playlist <-> combat, combat -> elite -> boss, ambient <-> dungeon,
-- playlist -> off) fades the old music out over the Fade out time and the new music in over the
-- Fade in time. Different channels crossfade; on the same channel the new song waits for the old
-- one to fade out, because fading in works by moving the channel's volume.
-- Volume a channel drops to while muted. Not 0: the game may stop or stop tracking a
-- sound whose channel is at exactly 0, and then the song can't come back after combat.
local DUCK_FLOOR   = 0.01

-- The AmbianceMode and DungeonMode playlists always play on the Ambience channel
-- (the "Ambient Sounds" slider in WoW's Sound settings).
local PLAYLIST_CHANNEL = "Ambience"
-- Combat, elite and boss songs always play on the SFX channel (the "Effects" slider).
local COMBAT_CHANNEL = "SFX"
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
    playlistMode  = "ambient", -- Playlist button: "off" | "ambient" | "dungeon" (anything but off turns WoW's music off)
    autoplay      = false,     -- start playing on login
    combatmode    = true,      -- play a random CombatMode track in combat
    elitemode     = true,      -- play a random EliteMode track while an elite is engaged
    bossmode      = true,      -- play a random BossMode track while a boss is engaged
    keepPlaying   = true,      -- keep the playlist song running (muted) during combat
    fadeOut       = 3,         -- seconds the old music fades out over when the music switches
    fadeIn        = 2,         -- seconds the new music fades in over when the music switches (0 = full volume)
    shown         = true,
}

local db
local ambianceTracks = {} -- normal playlist (Sounds\AmbianceMode): { file, name, length }
local dungeonTracks  = {} -- dungeon playlist (Sounds\DungeonMode)
local PLAYLISTS = { ambiance = ambianceTracks, dungeon = dungeonTracks, none = {} }
local playlistKind = "ambiance" -- which playlist is active: "ambiance", "dungeon", or "none" (both turned off)
local tracks    = ambianceTracks -- the active playlist
local ignoredFiles = 0 -- songs outside every mode folder
local warTracks = {}   -- combat tracks (Sounds\CombatMode)
local eliteTracks = {} -- elite tracks (Sounds\EliteMode)
local bossTracks = {}  -- boss tracks (Sounds\BossMode)
local order     = {}   -- play order: indexes into tracks
local pos       = 0    -- current position in order
local main = {}        -- the playlist song: handle, start, track, index
local war  = {}        -- the combat song (CombatMode, EliteMode or BossMode): handle, start, track, index
local inWar, resumeIndex, combatEndAt
local combatKind = "war"        -- which combat songs are playing: "war", "elite" or "boss"
local lastPlayed = {}           -- per kind: index of the last combat song, to avoid repeats
local encounterActive = false   -- between ENCOUNTER_START and ENCOUNTER_END
local pendingResume, resumeAt   -- playlist track waiting for the old music to fade out
local pendingWarAt              -- combat -> elite -> boss: when the new song starts, after the old one fades out
local checkMainAt               -- after combat: when to check the playlist song survived being muted
local fader                     -- volume fade in progress on the playlist channel
local warFader                  -- volume fade-in in progress on the combat channel
local quickFails = 0
local warnedNoLength = false
local UpdateUI, RefreshList     -- forward declarations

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
-- Fade settings and combat song options
------------------------------------------------------------------------
local function FadeInTime() return db.fadeIn or 0 end
local function FadeOutTime() return db.fadeOut or 0 end

-- Fade-in works by raising the combat channel's (SFX) volume.
local function WarFadeIn() return FadeInTime() > 0 end

-- Keep the playlist song running muted during combat. Possible because combat songs (SFX)
-- and the playlist (Ambience) are on different channels.
local function CanDuck()
    return db.keepPlaying
end

------------------------------------------------------------------------
-- Game music muting (restores the player's own setting afterwards)
------------------------------------------------------------------------
-- WoW's own music is off whenever the Playlist button is Ambient or Dungeon, playing or not.
-- Combat songs never use the Music channel, so muting it never silences Jukebox.
local function GameMusicShouldBeOff()
    return db.playlistMode ~= "off"
end

local function SetGameMusicMuted(mute)
    if mute then
        if db.savedMusicCVar == nil then
            db.savedMusicCVar = GetCVar("Sound_EnableMusic")
            SetCVar("Sound_EnableMusic", "0")
            Debug("game music off (was Sound_EnableMusic=%s)", tostring(db.savedMusicCVar))
        elseif GetCVar("Sound_EnableMusic") ~= "0" then
            -- Something else (another addon, or the game) turned music back on.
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
    local cvar = VOLUME_CVAR[PLAYLIST_CHANNEL]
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

-- Drop the playlist channel to near silent right now, so the next song can fade in from there.
local function MutePlaylistNow()
    local cvar = VOLUME_CVAR[PLAYLIST_CHANNEL]
    if not db.duck then
        local original = GetCVar(cvar)
        db.duck = { cvar = cvar, original = original, value = tonumber(original) or 1 }
    end
    fader = nil
    SetCVar(cvar, format("%.3f", math.min(DUCK_FLOOR, db.duck.value)))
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
    local cvar = VOLUME_CVAR[COMBAT_CHANNEL]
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
    pendingResume, resumeAt, checkMainAt, pendingWarAt = nil, nil, nil, nil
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
    if not HasIsPlaying and not t.length and not warnedNoLength then
        warnedNoLength = true
        Print("This track has no length set, so it can't move to the next track on its own. Run UpdatePlaylist.bat to fill in lengths.")
    end
    return true
end

-- Leave combat music now (used when the player picks a playlist song by hand during combat).
-- The combat song fades out; the playlist channel is left for PlayIndex to fade back in.
local function ExitWar()
    inWar, resumeIndex, combatEndAt, pendingWarAt = false, nil, nil, nil
    StopVoice(war, FadeOutTime() * 1000)
    RestoreWarVolume()
end

-- auto = true when the playlist moves on by itself (song ended, or resuming after combat).
local function PlayIndex(index, auto)
    local t = tracks[index]
    if not t then return end
    pendingResume, resumeAt, checkMainAt = nil, nil, nil
    local leavingWar = inWar and not auto
    if leavingWar then ExitWar() end
    StartVoice(main, t, index, PLAYLIST_CHANNEL)
    -- Crossfade from combat music: the playlist channel was muted, so fade it back in.
    if leavingWar and db.duck then Unduck(FadeInTime()) end
    UpdateUI()
end

-- Start a playlist song that fades in over the Fade in time (after a switch or after combat).
local function StartWithFadeIn(index)
    if not tracks[index] then return end
    if inWar then return PlayIndex(index, true) end   -- under combat music: it stays muted until combat ends
    if FadeInTime() > 0 then MutePlaylistNow() end
    PlayIndex(index, true)
    if db.duck then Unduck(FadeInTime()) end   -- 0 puts the volume straight back
end

-- The songs for the current kind of combat music.
local TRACKS_BY_KIND = { war = warTracks, elite = eliteTracks, boss = bossTracks }
local function CombatTracks()
    return TRACKS_BY_KIND[combatKind] or warTracks
end

local function PlayWar()
    local list = CombatTracks()
    local n = #list
    pendingWarAt = nil
    if n == 0 then return end
    local i = random(n)
    if n > 1 and i == lastPlayed[combatKind] then i = i % n + 1 end   -- never the same song twice in a row
    if WarFadeIn() then BeginWarFadeIn() end
    if StartVoice(war, list[i], i, COMBAT_CHANNEL) then
        lastPlayed[combatKind], inWar = i, true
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
    if playlistKind == "none" then
        Print("The Playlist button is Off. Set it to Ambient or Dungeon in the Jukebox window, or with /jb playlist ambient.")
        return
    end
    if #tracks == 0 then
        Print(format("Playlist is empty. Put .mp3/.wav files in Interface\\AddOns\\Jukebox\\Sounds\\%s, run UpdatePlaylist.bat, then restart the game.",
            playlistKind == "dungeon" and "DungeonMode" or "AmbianceMode"))
        return
    end
    if pos < 1 or pos > #order then
        BuildOrder()
        pos = 1
    end
    quickFails = 0
    PlayIndex(order[pos])
end

------------------------------------------------------------------------
-- Ambiance / dungeon playlists
------------------------------------------------------------------------
-- Switch to the other background playlist. If a song was playing, the new playlist starts from its first song:
-- the old song fades out over the Fade out time, then the new one fades in (both use the Ambience channel).
local function SetPlaylistKind(kind)
    if kind == playlistKind then return end
    Debug("playlist: %s -> %s", playlistKind, kind)
    playlistKind = kind
    local wasPlaying = main.handle ~= nil
    local muted = inWar and db.duck ~= nil   -- silent under combat music: no fade needed
    StopVoice(main, (wasPlaying and not muted) and FadeOutTime() * 1000 or nil)
    tracks = PLAYLISTS[kind]
    BuildOrder()
    pos = #order > 0 and 1 or 0
    if RefreshList then RefreshList() end
    local first = order[1]
    if not first then
        pendingResume, resumeAt, resumeIndex = nil, nil, nil
    else
        -- A song waiting to come back now comes from the new playlist.
        if pendingResume then pendingResume = first end
        if resumeIndex then resumeIndex = first end
        if wasPlaying then
            if inWar and not db.duck then
                resumeIndex = first          -- restart mode: play it after combat
            elseif muted then
                PlayIndex(first, true)       -- under combat music it plays muted, like the old one did
            elseif FadeOutTime() > 0 then
                pendingResume, resumeAt = first, GetTime() + FadeOutTime()
            else
                StartWithFadeIn(first)
            end
        end
    end
    UpdateUI()
end

local function InDungeon()
    local inInstance, instanceType = IsInInstance()
    return inInstance and (instanceType == "party" or instanceType == "raid") or false
end

-- The Playlist button: "off", "ambient" (Sounds\AmbianceMode) or "dungeon" (Sounds\DungeonMode).
local PLAYLIST_MODES = { "off", "ambient", "dungeon" }
local PLAYLIST_MODE_LABEL = { off = "Off", ambient = "Ambient", dungeon = "Dungeon" }
local KIND_FOR_MODE = { off = "none", ambient = "ambiance", dungeon = "dungeon" }

local function SetPlaylistMode(mode)
    db.playlistMode = mode
    SetPlaylistKind(KIND_FOR_MODE[mode])
    SetGameMusicMuted(GameMusicShouldBeOff())
    UpdateUI()
end

-- Entering or leaving a dungeon/raid moves the button to Dungeon or Ambient (unless it's Off).
-- Only a change of instance does this, so a choice made by hand lasts until the next one.
local lastInDungeon
local function FollowZone()
    local inDungeon = InDungeon()
    if inDungeon == lastInDungeon then return end
    lastInDungeon = inDungeon
    if db.playlistMode == "off" then return end
    local mode = (inDungeon and #dungeonTracks > 0) and "dungeon" or "ambient"
    if mode ~= db.playlistMode then Debug("zone: playlist button -> %s", mode) end
    SetPlaylistMode(mode)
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

local function SetKeepPlaying(on)
    db.keepPlaying = on and true or false
    UpdateUI()
end

------------------------------------------------------------------------
-- Boss and elite detection
------------------------------------------------------------------------
local function InCombat()
    return InCombatLockdown() or UnitAffectingCombat("player")
end

-- A hostile, living enemy that is in combat.
local function IsHostileInCombat(unit)
    return UnitExists(unit) and not UnitIsDead(unit) and UnitCanAttack("player", unit)
        and UnitAffectingCombat(unit) and true or false
end

local function IsBossUnit(unit)
    return IsHostileInCombat(unit)
        and (UnitClassification(unit) == "worldboss" or (UnitIsBossMob and UnitIsBossMob(unit)) or false)
end

local function IsEliteUnit(unit)
    if not IsHostileInCombat(unit) then return false end
    local c = UnitClassification(unit)
    return c == "elite" or c == "rareelite"
end

local SCAN_UNITS = { "target", "focus", "mouseover", "targettarget", "pettarget" }
for i = 1, 4 do SCAN_UNITS[#SCAN_UNITS + 1] = "party" .. i .. "target" end

-- Look through every unit we can see for one that passes test. Returns a reason string, or nil.
local function FindUnit(test)
    for _, u in ipairs(SCAN_UNITS) do
        if test(u) then return u .. " " .. (UnitName(u) or "?") end
    end
    if C_NamePlate and C_NamePlate.GetNamePlates then
        for _, plate in ipairs(C_NamePlate.GetNamePlates()) do
            local u = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
            if u and test(u) then return "nameplate " .. (UnitName(u) or "?") end
        end
    end
end

local function BossEngaged()
    if encounterActive then return "encounter" end
    for i = 1, 5 do
        if UnitExists("boss" .. i) then return "boss" .. i end
    end
    return FindUnit(IsBossUnit)
end

local function EliteEngaged()
    return FindUnit(IsEliteUnit)
end

-- Kinds of combat music, lowest priority first. A fight only ever switches up.
local RANK = { war = 1, elite = 2, boss = 3 }
local KIND_LABEL = { war = "combat", elite = "elite", boss = "boss" }

-- Which combat songs should play right now: "boss", "elite", "war", or nil for none.
local function WantedCombatKind()
    if db.bossmode and #bossTracks > 0 then
        local why = BossEngaged()
        if why then return "boss", why end
    end
    if not InCombat() then return end
    if db.elitemode and #eliteTracks > 0 then
        local why = EliteEngaged()
        if why then return "elite", why end
    end
    if db.combatmode and #warTracks > 0 then return "war" end
end

------------------------------------------------------------------------
-- Combat (CombatMode / EliteMode / BossMode)
------------------------------------------------------------------------
local function OnCombatStart()
    combatEndAt, checkMainAt = nil, nil
    local kind, why = WantedCombatKind()
    if not kind then return end
    if inWar then
        -- Already playing combat music: only switch up (combat -> elite -> boss).
        if RANK[kind] > RANK[combatKind] then
            Debug("%s engaged (%s): switching to %s music", KIND_LABEL[kind], why, KIND_LABEL[kind])
            combatKind = kind
            quickFails = 0
            -- Same channel: fade the old song out, then fade the new one in.
            StopVoice(war, FadeOutTime() * 1000)
            if FadeOutTime() > 0 then
                pendingWarAt = GetTime() + FadeOutTime()
                UpdateUI()
            else
                PlayWar()
            end
        end
        return
    end
    combatKind = kind
    quickFails = 0
    if why then Debug("%s engaged (%s)", KIND_LABEL[kind], why) end
    Debug("combat start (%s): playlist song=%s, channel=%s, keep playing=%s", kind,
        main.handle and ("\"" .. main.track.name .. "\"") or "none", PLAYLIST_CHANNEL, tostring(CanDuck()))
    if CanDuck() then
        -- Keep the playlist song running and fade its channel (Ambience) out while combat music
        -- fades in on its own channel (SFX).
        if pendingResume and not main.handle then
            -- A playlist song was waiting to fade in: start it now, silent under the combat music.
            local r = pendingResume
            pendingResume, resumeAt = nil, nil
            MutePlaylistNow()
            PlayIndex(r, true)
        elseif main.handle then
            Duck(FadeOutTime())
        end
        PlayWar()
    else
        -- Keep song playing is off: fade the playlist song out, and restart it after combat.
        local r = (main.handle and main.index) or pendingResume
        StopVoice(main, FadeOutTime() * 1000)
        pendingResume, resumeAt = nil, nil
        PlayWar()
        if inWar then resumeIndex = r end
    end
end

local function EndCombatMode()
    combatEndAt, pendingWarAt = nil, nil
    if not inWar then return end
    inWar = false
    local fade = FadeOutTime()
    StopVoice(war, fade * 1000)
    quickFails = 0
    if resumeIndex and tracks[resumeIndex] and not main.handle then
        -- Keep song playing is off: start the playlist song once the combat song has faded out.
        local r = resumeIndex
        if fade > 0 then
            pendingResume, resumeAt = r, GetTime() + fade
        else
            StartWithFadeIn(r)
        end
    elseif db.duck then
        local fadeIn = FadeInTime()
        if main.handle then
            Debug("combat over: playlist song \"%s\" at %s, game says playing=%s",
                main.track.name, FormatTime(GetTime() - main.start),
                tostring(not HasIsPlaying or C_Sound.IsPlaying(main.handle)))
            -- Once the volume is fully back, make sure the song survived being muted.
            checkMainAt = GetTime() + fadeIn + 0.3
        else
            Debug("combat over: no playlist song to bring back")
        end
        Unduck(fadeIn)   -- fade the playlist in while the combat song fades out (different channels)
    end
    resumeIndex = nil
    UpdateUI()
end

-- Turn one kind of combat music on or off. key is its setting in db.
local function SetMusicKind(key, kind, on)
    db[key] = on and true or false
    if not db[key] and inWar and combatKind == kind then
        EndCombatMode()
        if InCombat() then OnCombatStart() end   -- fall back to another kind if one fits
    elseif db[key] and InCombat() then
        OnCombatStart()
    end
    UpdateUI()
end

local function SetCombatMode(on) SetMusicKind("combatmode", "war", on) end
local function SetElitemode(on) SetMusicKind("elitemode", "elite", on) end
local function SetBossmode(on) SetMusicKind("bossmode", "boss", on) end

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

    if combatEndAt and now >= combatEndAt then EndCombatMode() end
    -- An elite or boss can join a fight that's already going: switch up when one does.
    if InCombat() and not (inWar and combatKind == "boss") then
        local kind = WantedCombatKind()
        if kind and kind ~= "war" and (not inWar or RANK[kind] > RANK[combatKind]) then OnCombatStart() end
    end
    if resumeAt and now >= resumeAt then
        local r = pendingResume
        pendingResume, resumeAt = nil, nil
        if r then StartWithFadeIn(r) end
    end
    if pendingWarAt and now >= pendingWarAt and inWar then PlayWar() end

    if war.handle then
        local ended, played, why = VoiceEnded(war, now)
        if ended then
            Debug("%s song \"%s\" ended after %s (%s)", KIND_LABEL[combatKind],
                war.track.name, FormatTime(played), why)
            war.handle = nil
            if CheckQuickFail(played, #CombatTracks()) then PlayWar() end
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

    -- Keep game music off while a playlist is enabled (other addons may turn it back on).
    SetGameMusicMuted(GameMusicShouldBeOff())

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
    frame:SetSize(320, 512)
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
    frame.autoplay = MakeCheck(frame, "Play on login", 16, -128, function(on) db.autoplay = on end)
    frame.combatmode = MakeCheck(frame, "Combat music", 16, -152, SetCombatMode)
    frame.keep = MakeCheck(frame, "Keep song playing", 16, -176, SetKeepPlaying)
    frame.bossmode = MakeCheck(frame, "Boss music", 16, -200, SetBossmode)
    frame.elitemode = MakeCheck(frame, "Elite music", 16, -224, SetElitemode)

    frame.loop = MakeButton(frame, "", 120, function() SetLoop(CycleValue(LOOP_MODES, db.loop)) end)
    frame.loop:SetPoint("TOPRIGHT", -18, -104)
    frame.fade = MakeButton(frame, "", 120, function()
        db.fadeOut = CycleValue(FADE_CHOICES, db.fadeOut)
        UpdateUI()
    end)
    frame.fade:SetPoint("TOPRIGHT", -18, -128)
    frame.fadeIn = MakeButton(frame, "", 120, function()
        db.fadeIn = CycleValue(FADE_CHOICES, db.fadeIn)
        UpdateUI()
    end)
    frame.fadeIn:SetPoint("TOPRIGHT", -18, -152)
    frame.playlistMode = MakeButton(frame, "", 120, function()
        SetPlaylistMode(CycleValue(PLAYLIST_MODES, db.playlistMode))
    end)
    frame.playlistMode:SetPoint("TOPRIGHT", -18, -176)

    -- Track list
    local listBg = CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
    listBg:SetPoint("TOPLEFT", 12, -254)
    listBg:SetPoint("BOTTOMRIGHT", -12, 12)

    local scroll = CreateFrame("ScrollFrame", nil, listBg, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", -28, 6)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(250, 1)
    scroll:SetScrollChild(child)
    frame.list = child
    frame.scroll = scroll

    frame.empty = listBg:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.empty:SetPoint("TOPLEFT", 12, -12)
    frame.empty:SetPoint("BOTTOMRIGHT", -12, 12)
    frame.empty:SetJustifyV("TOP")

    RefreshList()
    tinsert(UISpecialFrames, "JukeboxFrame")   -- Escape closes it
end

-- Fill the track list with the active playlist. Rows are reused when the playlist changes.
RefreshList = function()
    if not frame then return end
    local child = frame.list
    for i, t in ipairs(tracks) do
        local r = rows[i]
        if not r then
            r = CreateFrame("Button", nil, child)
            r:SetHeight(ROW_HEIGHT)
            r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
            r:SetPoint("RIGHT", frame.scroll, "RIGHT", 0, 0)
            r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            r.label = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            r.label:SetPoint("LEFT", 4, 0)
            r.label:SetPoint("RIGHT", -40, 0)
            r.label:SetJustifyH("LEFT")
            r.label:SetWordWrap(false)
            r.len = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            r.len:SetPoint("RIGHT", -4, 0)
            r:SetScript("OnClick", function() PlayTrack(i) end)
            rows[i] = r
        end
        r.label:SetText(i .. ". " .. t.name)
        r.len:SetText(t.length and FormatTime(t.length) or "")
        r:Show()
    end
    for i = #tracks + 1, #rows do rows[i]:Hide() end
    child:SetHeight(math.max(1, #tracks * ROW_HEIGHT))
    if playlistKind == "none" then
        frame.empty:SetText("The Playlist button is Off.\n\nClick it to choose Ambient or Dungeon. WoW's own music plays while it's Off.")
        return
    end
    local folder = playlistKind == "dungeon" and "DungeonMode" or "AmbianceMode"
    frame.empty:SetText("No tracks.\n\nPut .mp3 or .wav files in\nInterface\\AddOns\\Jukebox\\Sounds\\" .. folder
        .. "\n(dungeon playlist: Sounds\\DungeonMode,\ncombat: Sounds\\CombatMode,\nelite: Sounds\\EliteMode,\nboss: Sounds\\BossMode)\nthen run UpdatePlaylist.bat in the Jukebox folder and restart the game.")
end

UpdateUI = function()
    if not frame then return end
    local v = (inWar and war.track) and war or main
    if inWar and pendingWarAt then
        frame.now:SetText("Switching to " .. KIND_LABEL[combatKind] .. " music...")
        frame.time:SetText("")
    elseif v.track then
        local tag = ""
        if v == war then
            tag = (combatKind == "boss" and "|cffff8000[Boss]|r ")
                or (combatKind == "elite" and "|cffffd100[Elite]|r ")
                or "|cffff4040[CombatMode]|r "
        elseif playlistKind == "dungeon" then
            tag = "|cff8080ff[Dungeon]|r "
        end
        frame.now:SetText(tag .. v.track.name)
        frame.time:SetText(FormatTime(GetTime() - v.start) .. " / " .. (v.track.length and FormatTime(v.track.length) or "--:--"))
    elseif pendingResume then
        frame.now:SetText("Fading out...")
        frame.time:SetText("Next: " .. tracks[pendingResume].name)
    else
        local which = playlistKind == "dungeon" and "Dungeon playlist" or "Playlist"
        if playlistKind == "none" then
            frame.now:SetText("Playlist off")
        else
            frame.now:SetText(#tracks > 0 and ("Stopped (" .. which:lower() .. ")") or (which .. " is empty"))
        end
        frame.time:SetText(format("%d ambiance, %d dungeon, %d combat, %d elite, %d boss",
            #ambianceTracks, #dungeonTracks, #warTracks, #eliteTracks, #bossTracks))
    end
    frame.play:SetEnabled(not main.handle and not pendingResume and #tracks > 0)
    frame.shuffle:SetChecked(db.shuffle)
    frame.playlistMode:SetText("Playlist: " .. PLAYLIST_MODE_LABEL[db.playlistMode])
    frame.autoplay:SetChecked(db.autoplay)
    frame.combatmode:SetChecked(db.combatmode)
    frame.keep:SetChecked(db.keepPlaying)
    frame.bossmode:SetChecked(db.bossmode)
    frame.elitemode:SetChecked(db.elitemode)
    frame.loop:SetText("Loop: " .. LOOP_LABEL[db.loop])
    frame.fade:SetText(db.fadeOut > 0 and ("Fade out: " .. db.fadeOut .. "s") or "Fade out: Off")
    frame.fadeIn:SetText(db.fadeIn > 0 and ("Fade in: " .. db.fadeIn .. "s") or "Fade in: Off")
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
    Print("  /jb playlist [off|ambient|dungeon] - which background playlist to use (game music is off unless it's off)")
    Print("  /jb combatmode [on|off] - random CombatMode track in combat")
    Print("  /jb elitemode [on|off] - random EliteMode track while an elite is engaged")
    Print("  /jb bossmode [on|off] - random BossMode track while a boss is engaged")
    Print("  /jb keep [on|off] - keep the playlist song playing muted in combat (needs a different channel from combat songs)")
    Print("  /jb fade <seconds> - how long the old music fades out when the music switches (0 = off)")
    Print("  /jb fadein <seconds> - how long the new music fades in when the music switches (0 = off)")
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
    elseif cmd == "playlist" then
        local mode = (arg == "off" or arg == "ambient" or arg == "dungeon") and arg
            or (arg == "ambiance" and "ambient")
            or CycleValue(PLAYLIST_MODES, db.playlistMode)
        SetPlaylistMode(mode)
        local count = mode == "ambient" and #ambianceTracks or (mode == "dungeon" and #dungeonTracks)
        Print("playlist " .. PLAYLIST_MODE_LABEL[mode]
            .. ((count == 0) and (" (no tracks in Sounds\\" .. (mode == "ambient" and "AmbianceMode" or "DungeonMode") .. ")") or "")
            .. (mode == "off" and "; game music restored" or ""))
    elseif cmd == "combatmode" then
        SetCombatMode(OnOff(arg, db.combatmode))
        Print("combat music " .. (db.combatmode and "on" or "off") .. (#warTracks == 0 and " (no tracks in Sounds\\CombatMode)" or ""))
    elseif cmd == "elitemode" or cmd == "elite" then
        SetElitemode(OnOff(arg, db.elitemode))
        Print("elite music " .. (db.elitemode and "on" or "off") .. (#eliteTracks == 0 and " (no tracks in Sounds\\EliteMode)" or ""))
    elseif cmd == "bossmode" or cmd == "boss" then
        SetBossmode(OnOff(arg, db.bossmode))
        Print("boss music " .. (db.bossmode and "on" or "off") .. (#bossTracks == 0 and " (no tracks in Sounds\\BossMode)" or ""))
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
        Print("fade out " .. (db.fadeOut > 0 and (db.fadeOut .. " seconds") or "off"))
    elseif cmd == "fadein" then
        local n = tonumber(arg)
        if n then
            db.fadeIn = math.min(math.max(n, 0), 30)
        else
            db.fadeIn = CycleValue(FADE_CHOICES, db.fadeIn)
        end
        UpdateUI()
        Print("fade in " .. (db.fadeIn > 0 and (db.fadeIn .. " seconds") or "off"))
    elseif cmd == "debug" then
        db.debug = OnOff(arg, db.debug)
        Print("debug messages " .. (db.debug and "on" or "off"))
    elseif cmd == "list" then
        if playlistKind == "none" then
            Print("Playlist is Off")
        else
            Print((playlistKind == "dungeon" and "DungeonMode" or "AmbianceMode") .. " playlist (in use):")
            if #tracks == 0 then Print("  empty") end
            for i, t in ipairs(tracks) do
                Print(format("%d. %s %s", i, t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
            end
        end
        for _, p in ipairs({ { "ambiance", "AmbianceMode", ambianceTracks }, { "dungeon", "DungeonMode", dungeonTracks } }) do
            if playlistKind ~= p[1] and #p[3] > 0 then
                Print(p[2] .. " playlist:")
                for _, t in ipairs(p[3]) do
                    Print(format("  %s %s", t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
                end
            end
        end
        if #warTracks > 0 then
            Print("CombatMode (combat) tracks:")
            for _, t in ipairs(warTracks) do
                Print(format("  %s %s", t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
            end
        end
        if #eliteTracks > 0 then
            Print("EliteMode (elite) tracks:")
            for _, t in ipairs(eliteTracks) do
                Print(format("  %s %s", t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
            end
        end
        if #bossTracks > 0 then
            Print("BossMode (boss) tracks:")
            for _, t in ipairs(bossTracks) do
                Print(format("  %s %s", t.name, t.length and ("(" .. FormatTime(t.length) .. ")") or ""))
            end
        end
    else
        Help()
    end
end

------------------------------------------------------------------------
-- Surviving /reload
------------------------------------------------------------------------
-- A /reload wipes Jukebox's memory, but WoW keeps playing its sounds. Without the sound handles
-- Jukebox could never stop them, so they're saved on the way out (PLAYER_LOGOUT also fires for a
-- reload) and picked up again when the UI comes back.
local RELOAD_WINDOW = 120   -- seconds: older saved handles are from a real logout and are ignored

local function SaveForReload()
    db.reload = { at = GetTime() }
    if main.handle then
        db.reload.main = { handle = main.handle, start = main.start, file = main.track.file }
    else
        -- A playlist song waiting to start (after a fade out, or after combat with Keep song playing off).
        local waiting = tracks[pendingResume or resumeIndex or 0]
        if waiting then db.reload.pending = waiting.file end
    end
    if war.handle then db.reload.war = war.handle end
end

-- Returns true if a playlist song was picked up again.
local function ResumeAfterReload()
    local saved = db.reload
    db.reload = nil
    if not saved or not saved.at or GetTime() - saved.at > RELOAD_WINDOW or GetTime() < saved.at then return false end
    -- Combat songs start fresh: stop the old one (a new one starts below if still in combat).
    if saved.war then StopSound(saved.war, 500) end
    local function find(file)
        for i, t in ipairs(tracks) do
            if t.file == file then return i end
        end
    end
    if saved.pending and find(saved.pending) then
        -- Start it straight away (with a fade in), or under the combat music if the fight is still on.
        pendingResume, resumeAt = find(saved.pending), GetTime()
        return false
    end
    local m = saved.main
    if not m then return false end
    local stillPlaying = not HasIsPlaying or C_Sound.IsPlaying(m.handle)
    local index = find(m.file)
    if not stillPlaying then return false end
    if not index then
        StopSound(m.handle, 500)   -- no longer in the playlist in use: stop it rather than lose it
        Debug("after reload: stopped \"%s\" (not in the current playlist)", m.file)
        return false
    end
    main.handle, main.start, main.track, main.index = m.handle, m.start, tracks[index], index
    SetPosTo(index)
    Debug("after reload: picked up \"%s\" at %s", tracks[index].name, FormatTime(GetTime() - m.start))
    return true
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
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
-- Boss encounter events; pcall in case a client doesn't have them.
pcall(events.RegisterEvent, events, "ENCOUNTER_START")
pcall(events.RegisterEvent, events, "ENCOUNTER_END")
events:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        JukeboxDB = JukeboxDB or {}
        db = JukeboxDB
        -- The combat music setting was renamed from "warmode": keep the player's choice.
        if db.combatmode == nil and db.warmode ~= nil then db.combatmode = db.warmode end
        db.warmode = nil
        -- The ambiance / dungeon checkboxes became the Playlist button: both off means Off.
        if db.playlistMode == nil and db.ambiancemode == false and db.dungeonmode == false then db.playlistMode = "off" end
        db.ambiancemode, db.dungeonmode = nil, nil
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        db.warChannel = nil      -- combat songs are fixed to the SFX channel now
        db.muteGameMusic = nil   -- replaced by the Playlist button
        if not KIND_FOR_MODE[db.playlistMode] then db.playlistMode = "ambient" end
        -- If the game closed mid-song, give the player back their sound settings.
        if db.savedMusicCVar ~= nil then SetGameMusicMuted(false) end
        RestoreVolumes()
        -- The playlist channel is fixed to Ambience now, so these settings are no longer used.
        db.channel, db.channelMoved, db.announceChannelMove = nil, nil, nil

        for _, t in ipairs(Jukebox_Tracks or {}) do
            if type(t) == "string" then t = { file = t } end
            if type(t) == "table" and t.file then
                local file = t.file:gsub("/", "\\")
                local name = t.name or file:gsub("^.*\\", ""):gsub("%.%w+$", "")
                local len = tonumber(t.length)
                local entry = { file = file, name = name, length = (len and len > 0) and len or nil }
                local lower = file:lower()
                if lower:find("^" .. AMBIANCE_FOLDER .. "\\") then
                    ambianceTracks[#ambianceTracks + 1] = entry
                elseif lower:find("^" .. DUNGEON_FOLDER .. "\\") then
                    dungeonTracks[#dungeonTracks + 1] = entry
                elseif lower:find("^" .. WAR_FOLDER .. "\\") then
                    warTracks[#warTracks + 1] = entry
                elseif lower:find("^" .. ELITE_FOLDER .. "\\") then
                    eliteTracks[#eliteTracks + 1] = entry
                elseif lower:find("^" .. BOSS_FOLDER .. "\\") then
                    bossTracks[#bossTracks + 1] = entry
                else
                    ignoredFiles = ignoredFiles + 1   -- not in a mode folder
                end
            end
        end
        BuildOrder()
    elseif event == "PLAYER_LOGIN" then
        SetPlaylistKind(KIND_FOR_MODE[db.playlistMode])
        -- After a /reload, take back the song that's still playing (before FollowZone, so a zone
        -- switch can fade it out properly instead of leaving it playing on its own).
        ResumeAfterReload()
        FollowZone()   -- logging in inside a dungeon starts on the dungeon playlist
        SetGameMusicMuted(GameMusicShouldBeOff())
        CreateUI()
        if db.shown then frame:Show() else frame:Hide() end
        UpdateUI()
        if ignoredFiles > 0 then
            local one = ignoredFiles == 1
            Print(format("%d song%s in Sounds %s in a mode folder and won't play. The normal playlist is now Sounds\\AmbianceMode: move %s there, run UpdatePlaylist.bat and restart the game.",
                ignoredFiles, one and "" or "s", one and "isn't" or "aren't", one and "it" or "them"))
        end
        if db.autoplay and #tracks > 0 then Play() end
        -- Reloaded mid-fight: no PLAYER_REGEN_DISABLED is coming, so start the combat music now.
        if InCombat() then OnCombatStart() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        OnCombatStart()
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- During a boss encounter the boss music keeps going until ENCOUNTER_END.
        if inWar and not (combatKind == "boss" and encounterActive) then combatEndAt = GetTime() + COMBAT_GRACE end
    elseif event == "ENCOUNTER_START" then
        encounterActive = true
        Debug("ENCOUNTER_START: %s (%s)", tostring(arg2), tostring(arg1))
        OnCombatStart()
    elseif event == "ENCOUNTER_END" then
        encounterActive = false
        Debug("ENCOUNTER_END")
        if inWar and not InCombat() then combatEndAt = GetTime() + COMBAT_GRACE end
    elseif event == "PLAYER_ENTERING_WORLD" then
        encounterActive = false
        FollowZone()
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        FollowZone()
    elseif event == "PLAYER_LOGOUT" then
        SaveForReload()
        RestoreVolumes()
        SetGameMusicMuted(false)
    end
end)
