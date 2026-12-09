# CORKS' JUKEBOX

CORKS' JUKEBOX (Jukebox for short) plays your own `.mp3`, `.ogg` and `.wav` files inside World of Warcraft, with shuffle and loop.
Your normal playlist comes from an **AmbianceMode** folder, and a **DungeonMode** folder can replace it inside dungeons and raids.
It can also switch to combat music from a separate **CombatMode** folder whenever you enter combat, to elite music from an **EliteMode** folder while an elite is engaged, and to boss music from a **BossMode** folder while a boss is engaged.

## Installing

1. Copy the `CorksJukeBox` folder into `World of Warcraft\_forever_\Interface\AddOns\`.
2. Start the game and make sure **CORKS' JUKEBOX** is ticked in the AddOns list on the character screen.

The addon's folder must stay named `CorksJukeBox`: WoW only loads an addon whose folder matches its `.toc` file, and keeps your settings under that name.

## Adding music

WoW can only play songs inside the addon's own folder, so Jukebox can't play straight from your music library. **`AddSongs.bat`** copies them in for you. Double-click it in the `CorksJukeBox` folder to open the **Add Songs** window:

1. **Browse...** to a folder of songs (subfolders are included).
2. Choose the **Playlist**:

   | Playlist | Plays |
   | --- | --- |
   | Ambient | Your normal playlist. |
   | Dungeon | Replaces the normal playlist while you're in a dungeon or raid. |
   | Combat | A random song when you enter combat. |
   | Elite | A random song while an elite is engaged. |
   | Boss | A random song while a boss is engaged. |

   Leave any playlist empty if you don't want that kind of music.
3. Leave **Keep in sync** ticked to have the folder remembered.
4. Click **Add Songs**.
5. **Restart the game.** A `/reload` is not enough: WoW only notices new sound files when it starts.

It copies the songs into `Sounds\<playlist folder>\<your folder's name>\`, leaving your own folder untouched. On the way it:

- converts songs WoW can't play (`.wma`, `.m4a`, `.flac` and similar) to `.mp3`;
- makes the new songs equally loud, if that box is ticked;
- updates `Playlist.lua`, the list of songs and their lengths that Jukebox reads.

**Folders kept in sync** are listed in the window. **Sync all** copies any songs you've added to those folders since. It never deletes anything from Jukebox, and a song you've removed from Jukebox yourself isn't copied back. **Stop syncing** forgets the selected folder; songs already added stay. Converting and volume matching need ffmpeg (see below).

**Remove all songs...** resets Jukebox to empty. After you confirm, it deletes every song in the `Sounds` folder, forgets all folders kept in sync and the volume-matching record, and rebuilds an empty `Playlist.lua`. Your own music folders are not touched. To get songs back, add them again. Restart the game afterwards.

It also works from a command prompt in the `CorksJukeBox` folder:

| Command | What it does |
| --- | --- |
| `AddSongs.bat -Folder "D:\Music\Calm" -Playlist Ambient` | Add a folder and keep it in sync. Add `-NoSync` for a one-off copy. |
| `AddSongs.bat -SyncAll` | Copy new songs from every folder kept in sync. |
| `-NoNormalize` | With either: don't make the new songs equally loud. |
| `AddSongs.bat -RemoveAll` | Delete every song and reset Jukebox to empty. Asks you to type YES first. |

### Adding or removing songs by hand

You can also copy `.mp3`, `.ogg` or `.wav` files straight into the folders inside `CorksJukeBox\Sounds\`: `AmbianceMode`, `DungeonMode`, `CombatMode`, `EliteMode` or `BossMode`. Subfolders inside these are fine. Songs placed directly in `Sounds\`, or in any other folder, are not played; Jukebox tells you at login if it finds any.

After adding, removing or renaming songs by hand, double-click **`UpdatePlaylist.bat`**, then restart the game. It rebuilds `Playlist.lua`, shows how many songs each folder has and warns about any file it left out.

WoW plays `.mp3`, `.ogg` and `.wav` files only. Songs in other formats, such as `.wma`, `.m4a` or `.flac`, are left out and listed. Add them with `AddSongs.bat` instead, which converts them, or convert them to `.mp3` yourself (in VLC, use **Media › Convert / Save**).

> Song lengths matter. Jukebox uses them to know when a song has finished and to move on to the next one.
> If you edit `Playlist.lua` by hand, include `length = <seconds>` for each song.

### Making songs equally loud

Songs from different sources can differ a lot in loudness, and WoW has no per-song volume. Double-click **`NormalizeSongs.bat`** to adjust the song files themselves so they all sound equally loud. Do this after adding songs, then restart the game.

- It needs **ffmpeg**, a free tool. Install it once with `winget install Gyan.FFmpeg` in a command prompt.
- Each song is measured, then adjusted to **−16 LUFS**, a common level for streaming music. Loudness is matched to how loud a song sounds, not to its peaks.
- Songs are adjusted in place, so no second copy takes up disk space. Your originals stay in the folders you added them from. Changing the level later adjusts the already adjusted songs, which costs a little sound quality each time.
- Songs already done are skipped, so re-running it only handles new or replaced songs. It updates `Playlist.lua` at the end.
- `-Target` and `-CombatBoost` are remembered, so later runs (including from `AddSongs.bat`) keep the same level.
- Each song is re-encoded once at 192 kbps. That takes about 10–20 seconds per song.

You can add options by running it from a command prompt in the `CorksJukeBox` folder:

| Command | What it does |
| --- | --- |
| `NormalizeSongs.bat -Target -14` | Everything louder (closer to 0 is louder). |
| `NormalizeSongs.bat -CombatBoost 2` | Combat, elite and boss songs 2 dB louder than the playlists. |
| `NormalizeSongs.bat -Force` | Redo every song, even ones already done. |

Songs that were much louder than the rest will now be quieter. If everything sounds too quiet, raise the **Ambient Sounds** and **Effects** sliders, or use `-Target -14`.

## The window

Type `/jb`, or click the drum button on the minimap, to show or hide the window. You can drag it anywhere, and Escape closes it. It has two tabs along the bottom.

### Player tab

<p>
  <img src="Main.png" alt="Corks' Jukebox" height="500">
</p>

| Control | What it does |
| --- | --- |
| Badge | Shows what's playing: **AMBIENT**, **DUNGEON**, **COMBAT**, **ELITE**, **BOSS**, or **OFF**. |
| Title and progress bar | The song playing now, how far in it is, and its length. A line underneath explains anything else, such as "Playlist muted under boss music". |
| **◀** / **▶** | Previous / next song. During combat they pick another random combat, elite or boss song. |
| Round button | **Play** when stopped, **Stop** when playing. Stop also stops combat music. |
| **Playlist** | **Off \| Ambient \| Dungeon**. Ambient plays `Sounds\AmbianceMode`, Dungeon plays `Sounds\DungeonMode`, and Off plays no background playlist. It switches by itself when you enter or leave a dungeon or raid. Unless it's Off, WoW's own music is turned off. See **Ambiance and dungeon playlists** below. |
| Track list | The songs in the playlist in use. **Double-click** a song to play it. The song playing now has a green dot. Hover over a song to see its full name. |
| **–** (top right) | Switch to the mini player. |

### Settings tab

<p>
  <img src="Settings.png" alt="Corks' Jukebox Settings" height="500">
</p>

| Control | What it does |
| --- | --- |
| **Shuffle** | Plays every song once in random order, then reshuffles. The same song never plays twice in a row. |
| **Play on login** | Starts the playlist automatically when you log in. |
| **Keep song playing in combat** | Your playlist song keeps running silently during combat and fades back in afterwards, instead of restarting. |
| **Loop** | **Off:** stop after the last song. **All:** repeat the playlist. **One:** repeat the current song. |
| **Combat** | Plays a random song from `Sounds\CombatMode` when you enter combat. |
| **Elite** | Plays a random song from `Sounds\EliteMode` while an elite or rare elite is engaged. |
| **Boss** | Plays a random song from `Sounds\BossMode` while a boss is engaged. See **How boss and elite music works** below. |
| **Fade out** | How long the old music takes to fade out whenever the music switches (see **Fading between music** below): Off to 8 seconds. Default is 3. |
| **Fade in** | How long the new music takes to fade in from near silent whenever the music switches: Off to 8 seconds. Default is 2. |

Combat, Elite and Boss show how many songs their folder has, and are greyed out when it's empty. While **Playlist** is set to Dungeon, all three are locked: Combat and Elite show "Off in Dungeon mode", Boss shows "On in Dungeon mode" (see **Dungeon mode: boss music only** below).

### Mini player

<p>
  <img src="Minimized.png" alt="Corks' Jukebox minimized" height="300">
</p>

A small bar with the badge, the song title, previous, Play/Stop and next, and a thin progress line. Drag it anywhere. Its **+** button opens the full window. Type `/jb mini`, right-click the minimap button, or click **–** in the window to switch to it.

### Minimap button

The drum on the edge of the minimap. Click: open or close the window. Right-click: mini player. Drag: move it around the minimap. Hover: see what's playing. `/jb minimap` hides or shows it.

Whichever you had open (the window, the mini player, or neither) comes back at your next login and after a `/reload`.

The AmbianceMode and DungeonMode playlists always play on WoW's **Ambience** channel, so the **Ambient Sounds** volume slider in WoW's Sound settings sets how loud they are.

All settings are saved per account and kept between sessions.

## Slash commands

`/jb` and `/jukebox` do the same thing.

| Command | What it does |
| --- | --- |
| `/jb` | Show or hide the window. |
| `/jb mini` | Show or hide the mini player. |
| `/jb minimap` | Hide or show the minimap button. |
| `/jb play` | Start the playlist. |
| `/jb play <number>` | Play song number *n* (see `/jb list`). |
| `/jb stop` | Stop all music. |
| `/jb next` | Next song (another combat song during combat). |
| `/jb prev` | Previous song (another combat song during combat). |
| `/jb list` | List the songs in the playlist in use, with their numbers and lengths, then the other playlist and the combat, elite and boss songs. |
| `/jb shuffle [on\|off]` | Turn shuffle on or off. Without on/off it toggles. |
| `/jb loop [off\|all\|one]` | Set the loop mode. Without a value it cycles through them. |
| `/jb playlist [off\|ambient\|dungeon]` | Set the **Playlist** choice. Without a value it moves to the next one. |
| `/jb combatmode [on\|off]` | Turn combat music on or off. |
| `/jb elitemode [on\|off]` | Turn elite music on or off. |
| `/jb bossmode [on\|off]` | Turn boss music on or off. |
| `/jb keep [on\|off]` | Keep the playlist song playing muted during combat. |
| `/jb fade <seconds>` | Fade-out time, 0 to 30 seconds. `0` stops the old music at once. |
| `/jb fadein <seconds>` | Fade-in time, 0 to 30 seconds. `0` starts the new music at full volume. |
| `/jb debug [on\|off]` | Print what Jukebox is doing in chat, for troubleshooting. |
| `/jb help` | Show the command list in chat. |

## Ambiance and dungeon playlists

The **Playlist** choice on the Player tab (or `/jb playlist`) picks which songs play in the background:

| Choice | Background playlist |
| --- | --- |
| **Off** | None. **Play** does nothing. Combat, elite and boss music still play. |
| **Ambient** | `Sounds\AmbianceMode` |
| **Dungeon** | `Sounds\DungeonMode` |

It follows you when you enter or leave an instance:

- Entering a dungeon or raid sets it to **Dungeon**, as long as `Sounds\DungeonMode` has songs.
- Leaving sets it back to **Ambient**. Battlegrounds and arenas count as outside.
- A click overrides it until the next time you enter or leave a dungeon or raid.
- **Off** stays Off everywhere.

### Dungeon mode: boss music only

While **Playlist** is set to Dungeon (by entering a dungeon or raid, or by hand):

- **Combat and elite music are off.** Trash fights keep the dungeon playlist playing at full volume.
- **Boss music is on**, even if you turned it off yourself, so a boss always gets boss music.
- These can't be changed while Dungeon is set. The checkboxes are locked, and `/jb combatmode on`, `/jb elitemode on` and `/jb bossmode off` explain why instead.
- Your own choices for Combat, Elite and Boss are kept and come back when **Playlist** changes to Ambient or Off.
- If Dungeon is set during a fight, any combat or elite music fades out and the dungeon playlist takes over.

### WoW's own music

While the button is Ambient or Dungeon, Jukebox turns WoW's own music off, even when nothing is playing. If another addon (such as DBM) turns it back on, Jukebox turns it off again. When you set the button to Off, WoW's music comes back, but only if it was on before Jukebox turned it off. Logging out also gives it back, and logging in turns it off again.

Combat songs can't use the Music channel, because Jukebox keeps that channel off.

### Zoning

- If a song is playing when you zone in or out, the old song fades out and the other playlist then fades in, starting from its first song (a random one with **Shuffle** on).
- If Jukebox is stopped, it stays stopped. The track list and **Play** switch to the other playlist.
- Both playlists play on the Ambience channel. Shuffle, Loop and **Keep song playing** work the same for both.
- Combat, elite and boss music play over either playlist in the same way.

## Fading between music

Every time the music switches, the old music fades out over the **Fade out** time and the new music fades in over the **Fade in** time:

| Switch | Channels | How it fades |
| --- | --- | --- |
| Playlist → combat, elite or boss music | Ambient Sounds → Effects | Crossfade: both at once |
| Combat, elite or boss music → playlist | Effects → Ambient Sounds | Crossfade: both at once |
| Combat → elite → boss music | Effects → Effects | The old song fades out, then the new one fades in |
| Ambient ↔ Dungeon (zoning or the **Playlist** choice) | Ambient Sounds → Ambient Sounds | The old song fades out, then the new one fades in |
| Playlist → Off | Ambient Sounds | The song fades out |
| Picking a playlist song during combat | Effects → Ambient Sounds | Crossfade |

Songs on the same channel can't crossfade, because fading in works by turning the channel's volume up from near silent. That would cut off the old song while it's still fading out, so the new song waits until the old one has finished. With the defaults, that switch takes 5 seconds: 3 to fade out and 2 to fade in.

Set both to Off for instant switches.

## How combat music works

When you enter combat with **Combat** ticked on the Settings tab and at least one song in `Sounds\CombatMode`:

1. A random combat song starts on the **Effects** (SFX) channel. With **Fade in** on, the Effects volume rises from near silent to your setting over the fade-in time.
2. Your playlist song keeps playing, but the Ambience volume fades almost to silent (1%) over the fade-out time, so you can't hear it under the combat music.
3. If a fight outlasts the combat song, another random combat song follows. The same one never plays twice in a row. Each new combat song fades in the same way.
4. When combat ends, Jukebox waits **3 seconds**. If you start another fight in that time, the combat song simply carries on.
5. The combat song then fades out over the fade-out time while the Ambience volume rises back to your setting over the fade-in time. You rejoin your playlist song wherever it has got to.
6. Once the volume is back, Jukebox checks your song is still playing. If the game stopped it while it was muted, Jukebox starts it again from the beginning.

If you weren't playing anything before the fight, the combat song just fades to silence.

### Channels

Jukebox uses two fixed channels, each set by its own volume slider in WoW's Sound settings:

| Music | Channel | Volume slider |
| --- | --- | --- |
| AmbianceMode and DungeonMode playlists | Ambience | **Ambient Sounds** |
| CombatMode, EliteMode and BossMode songs | SFX | **Effects** |

Because they're on different channels, your playlist song can be muted on its own during combat and pick up where it left off afterwards.

### With Keep song playing off

With **Keep song playing** turned off, Jukebox instead:

- fades your playlist song out and stops it when combat starts, and
- after combat, fades the combat song out, then fades your playlist song in again **from the beginning**.

### Things to know

- The **Ambient Sounds** volume slider in WoW's Sound settings sets how loud your playlist is.
- The **Effects** volume slider sets how loud combat, elite and boss music is. It also sets how loud spell and combat sound effects are, so the two can't be balanced separately.
- With **Fade in** on, spell and combat sound effects are also quiet for the first moments of each combat song, because the fade moves the Effects volume. In the same way, the game's own ambient sounds are quiet while a playlist song fades in.
- WoW's own ambient sounds (wind, birds and so on) are also silent during combat.
- Jukebox saves your original volume and puts it back if you log out mid-fight, or the next time you log in if the game crashed.
- After a `/reload`, the playlist song carries on and Jukebox takes control of it again, so **Stop**, **Next** and the track list keep working. A combat, elite or boss song is replaced by a fresh one if you're still in combat. A song that was waiting to fade in starts after the reload.
- In Classic, nearly every fight puts you in combat, so expect the music to switch often while questing. Use `/jb combatmode off` to turn it off.

## How boss and elite music works

Elite and boss music work just like combat music: the same channel, fade in, fade out and muting of your playlist. Each needs its option on and at least one song in its folder. When more than one fits, the highest wins:

1. **Boss music** (`Sounds\BossMode`)
2. **Elite music** (`Sounds\EliteMode`)
3. **Combat music** (`Sounds\CombatMode`)

A fight only ever moves up this list. If an elite joins an ordinary fight, the combat song fades out and then an elite song fades in. If a boss then joins, a boss song takes over the same way. Once the elite or boss dies, its music keeps playing until combat ends.

### Elites

An elite counts as engaged when a hostile **elite** or **rare elite** that is in combat is your target, focus, mouseover, your target's target, your pet's target, a party member's target, or has a visible nameplate. Elites that haven't been pulled don't count.

Nearly every enemy in a dungeon is elite. That doesn't matter while **Playlist** is set to Dungeon, because elite music is off in Dungeon mode; if you pick Ambient inside a dungeon, dungeon trash gets elite music.

### Bosses

A boss counts as engaged when any of these is true:

- the game has started a boss encounter (the same signal DBM uses for dungeon and raid bosses),
- the game shows boss unit frames (`boss1` to `boss5`),
- a hostile **world boss** in combat is your target, focus, mouseover, your target's target, your pet's target, a party member's target, or has a visible nameplate.

During a boss encounter, boss music keeps playing until the encounter ends, even if you drop out of combat for a moment (for example, Feign Death).

Dungeon bosses that don't start an encounter, and aren't world bosses, are treated as elites.

### Picking what gets music

- Music only for bosses: untick **Combat** and **Elite**.
- Music only for elites and bosses: untick **Combat**.
- With **Elite** unticked, elites get ordinary combat music.
- In Dungeon mode only bosses get music, whatever these are set to (see **Dungeon mode: boss music only**).

`/jb debug on` prints "elite engaged" or "boss engaged" with the reason when that music starts.

## Limitations

- **No pause or seeking.** WoW can only start and stop a sound, so **Stop** followed by **Play** starts the song over.
- **No per-song volume.** Volume is controlled by the channel's slider in WoW's Sound settings.
- **No fade when starting or stopping by hand.** **Play** starts at full volume and **Stop** fades over half a second. Moving to the next song in a playlist doesn't fade either. The fade settings apply when the music switches between playlists, combat, elite and boss music.
- **New songs need a game restart**, not just a `/reload`.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Playlist is empty" | Add songs to the Ambient playlist (or Dungeon, for the dungeon playlist) with `AddSongs.bat`, then restart the game. |
| Songs added by hand don't play | Run `UpdatePlaylist.bat`, then restart the game. |
| "… isn't in a mode folder and won't play" | Songs directly in `Sounds\` or in another folder are no longer played. Move them to `Sounds\AmbianceMode\`, run `UpdatePlaylist.bat`, then restart the game. |
| Dungeon playlist doesn't play | Check the Dungeon playlist has songs (add them with `AddSongs.bat`) and **Playlist** isn't set to Off. `/jb debug on` prints "playlist: ambiance -> dungeon" when it switches. |
| "Can't play …" | Check the file is still there and that Ambient Sounds (playlists) or Effects (combat, elite and boss songs), and Master, aren't muted or disabled in WoW's Sound settings. |
| "Tracks stop right after they start" | Usually new files the game hasn't seen yet. Restart the game. Otherwise the sound channel is muted. |
| Songs don't move on to the next one | The song has no length. Run `UpdatePlaylist.bat` again. |
| WoW music still plays | Check **Playlist** isn't set to Off. `/jb debug on` shows when game music is turned off and on. |
| WoW music doesn't come back | Set **Playlist** to Off. If it's still off, it was off before Jukebox muted it: turn it on in WoW's Sound settings. |
| Nothing plays when I press Play | **Playlist** is set to Off. Choose Ambient or Dungeon. |
| Music stops and restarts when you click outside the game window | Turn on **Sound in Background** in WoW's audio settings. With it off, the game silences everything when it loses focus, and Jukebox thinks the song has finished. |
| Playlist is too quiet | Raise the **Ambient Sounds** volume slider in WoW's Sound settings. |
| No combat music | Check the Combat playlist has songs (add them with `AddSongs.bat`) and `/jb combatmode on`. `/jb list` shows the combat songs it found. |
| No elite music | Check the Elite playlist has songs (add them with `AddSongs.bat`) and `/jb elitemode on`. Turn on `/jb debug on`: an "elite engaged" line means Jukebox saw the elite. |
| No boss music | Check the Boss playlist has songs (add them with `AddSongs.bat`) and `/jb bossmode on`. Turn on `/jb debug on`: a "boss engaged" line means Jukebox saw the boss. |
| Ambient sounds stayed silent | Log out and back in; Jukebox restores the saved volume. Or reset the Ambience slider by hand. |
| Playlist song doesn't come back after combat | Type `/jb debug on`, get into and out of a fight, and look at the grey "Jukebox debug" lines in chat. They show whether the song was still playing and what happened to the volume. Turn them off with `/jb debug off`. |

## Files

| File | Purpose |
| --- | --- |
| `CorksJukeBox.toc` | Tells WoW about the addon. |
| `CorksJukeBox.lua` | The addon itself. |
| `Playlist.lua` | The song list. Written for you by `AddSongs.bat`, and can be edited by hand. |
| `AddSongs.bat` | Double-click to copy songs in from any folder, and keep folders in sync. |
| `AddSongs.ps1` | The script that `.bat` runs. |
| `NormalizeSongs.bat` | Double-click to make all songs equally loud (needs ffmpeg). |
| `NormalizeSongs.ps1` | The script that `.bat` runs. |
| `UpdatePlaylist.bat` | Double-click to rebuild `Playlist.lua` after changing songs by hand. |
| `UpdatePlaylist.ps1` | The script that `.bat` runs. `AddSongs` and `NormalizeSongs` use it too. |
| `Sources.json` | The folders `AddSongs.bat` keeps in sync. |
| `Normalized.json` | The songs `NormalizeSongs.bat` has already adjusted, so it only adjusts new ones. |
| `NormalizeSettings.json` | The level `NormalizeSongs.bat` last used (`-Target`, `-CombatBoost`). |
| `Sounds\` | Holds the folders below. Songs placed directly here are not played. |
| `Sounds\AmbianceMode\` | Your normal playlist. |
| `Sounds\DungeonMode\` | Your dungeon and raid playlist. |
| `Sounds\CombatMode\` | Your combat songs. |
| `Sounds\EliteMode\` | Your elite songs. |
| `Sounds\BossMode\` | Your boss songs. |
