# Jukebox

Plays your own `.mp3` and `.wav` files inside World of Warcraft, with shuffle and loop.
It can also switch to combat music from a separate **Warmode** folder whenever you enter combat.

## Installing

1. Copy the `Jukebox` folder into `World of Warcraft\_forever_\Interface\AddOns\`.
2. Start the game and make sure **Jukebox** is ticked in the AddOns list on the character screen.

## Adding music

WoW addons can't look inside folders or tell how long a song is. The included script does that for them.

1. Put your songs in `Jukebox\Sounds\`. Subfolders are fine.
2. Put combat songs in `Jukebox\Sounds\Warmode\`.
3. Double-click **`UpdatePlaylist.bat`** in the `Jukebox` folder. It writes `Playlist.lua`, which lists every song and its length.
4. **Restart the game.** A `/reload` is not enough: WoW only notices new sound files when it starts.

Repeat steps 3 and 4 whenever you add, remove or rename songs.

> Song lengths matter. Jukebox uses them to know when a song has finished and to move on to the next one.
> If you edit `Playlist.lua` by hand, include `length = <seconds>` for each song.

## The player window

Type `/jb` to show or hide it. You can drag it anywhere, and Escape closes it.

| Control | What it does |
| --- | --- |
| **\|<** / **>\|** | Previous / next song. During combat they pick another random combat song. |
| **Play** | Starts the playlist. |
| **Stop** | Stops everything, including combat music. |
| Track list | Click a song to play it. The song playing now is shown in green. |
| **Shuffle** | Plays every song once in random order, then reshuffles. The same song never plays twice in a row. |
| **Loop** | **Off:** stop after the last song. **All:** repeat the playlist. **One:** repeat the current song. |
| **Channel** | Which WoW volume slider controls your playlist: Music, SFX, Ambience or Dialog. Default is **Ambience**. Master is not offered, because Jukebox fades and mutes by moving a channel's volume, and doing that to Master would affect every game sound. |
| **Mute game music** | Turns off WoW's own music while a Jukebox song plays, and turns it back on when Jukebox stops. If another addon (such as DBM) turns music back on mid-song, Jukebox turns it off again. Greyed out when the playlist or combat songs are on the **Music** channel, because it would mute your songs too. |
| **Play on login** | Starts the playlist automatically when you log in. |
| **Fade out** | How long combat music takes to fade out after combat: Off, 1, 2, 3, 5 or 8 seconds. Default is 3. |
| **Fade in** | How long each combat song takes to fade in from near silent: Off, 1, 2, 3, 5 or 8 seconds. Default is 2. |
| **Combat** | Which channel combat songs play on: **Auto**, Music, SFX, Ambience or Dialog. Default is Auto (see below). |
| **Combat music** | Plays a random song from `Sounds\Warmode` when you enter combat. |
| **Keep song playing** | Your playlist song keeps running silently during combat and fades back in afterwards, instead of restarting. Greyed out when the playlist and combat songs are on the same channel, because one can't be muted without the other. |

All settings are saved per account and kept between sessions.

## Slash commands

`/jb` and `/jukebox` do the same thing.

| Command | What it does |
| --- | --- |
| `/jb` | Show or hide the player window. |
| `/jb play` | Start the playlist. |
| `/jb play <number>` | Play song number *n* (see `/jb list`). |
| `/jb stop` | Stop all music. |
| `/jb next` | Next song (another combat song during combat). |
| `/jb prev` | Previous song (another combat song during combat). |
| `/jb list` | List all songs with their numbers and lengths, then the combat songs. |
| `/jb shuffle [on\|off]` | Turn shuffle on or off. Without on/off it toggles. |
| `/jb loop [off\|all\|one]` | Set the loop mode. Without a value it cycles through them. |
| `/jb channel [Music\|Music\|SFX\|Ambience\|Dialog]` | Choose the playlist's sound channel. Without a value it cycles. |
| `/jb mutemusic [on\|off]` | Mute WoW's own music while your songs play. |
| `/jb warmode [on\|off]` | Turn combat music on or off. |
| `/jb keep [on\|off]` | Keep the playlist song playing muted during combat. |
| `/jb fade <seconds>` | Combat music fade-out time, 0 to 30 seconds. `0` turns fading off. |
| `/jb fadein <seconds>` | Combat music fade-in time, 0 to 30 seconds. `0` starts combat songs at full volume. |
| `/jb warchannel [Auto\|Music\|SFX\|Ambience\|Dialog]` | Choose the combat songs' channel. Without a value it cycles. |
| `/jb debug [on\|off]` | Print what Jukebox is doing in chat, for troubleshooting. |
| `/jb help` | Show the command list in chat. |

## How combat music works

When you enter combat with **Combat music** on and at least one song in `Sounds\Warmode`:

1. A random combat song starts on the combat channel (see **Choosing the combat channel** below). With **Fade in** on, that channel's volume rises from near silent to your setting over the fade-in time.
2. Your playlist song keeps playing, but the Ambience volume fades almost to silent (1%) over 1 second, so you can't hear it under the combat music.
3. If a fight outlasts the combat song, another random combat song follows. The same one never plays twice in a row. Each new combat song fades in the same way.
4. When combat ends, Jukebox waits **3 seconds**. If you start another fight in that time, the combat song simply carries on.
5. The combat song then fades out while the Ambience volume rises back to your setting over the same time. You rejoin your playlist song wherever it has got to.
6. Once the volume is back, Jukebox checks your song is still playing. If the game stopped it while it was muted, Jukebox starts it again from the beginning.

If you weren't playing anything before the fight, the combat song just fades to silence.

### Choosing the combat channel

The **Combat** button (or `/jb warchannel`) picks the channel combat songs play on. That channel's volume slider then sets how loud combat music is.

| Combat channel | What happens |
| --- | --- |
| **Auto** (default) | **Dialog**, or **Ambience** if your playlist is on Dialog. |
| **Music** | Works, but **Mute game music** can't be used: it turns off the whole Music channel, which would silence combat songs too. |
| **SFX** | Works, but spell and combat sound effects are also quiet while each combat song fades in. |
| **Ambience** or **Dialog** | Works. The game's own sounds on that channel are quiet while each combat song fades in. |

If the combat channel is the same as the playlist's channel, Jukebox can't mute one without the other. It falls back to restarting your song after combat (next section).

### If the playlist can't be muted on its own

The trick above relies on turning the playlist's channel down while combat music plays on a different one. That can't work if your playlist is on the same channel as combat songs, so in that case Jukebox instead:

- stops your playlist song when combat starts, and
- after combat, fades the combat song out and starts your playlist song again **from the beginning**.

The same happens if **Keep song playing** is turned off.

### Things to know

- With the playlist on Ambience, the **Ambience volume slider** in WoW's Sound settings sets how loud your playlist is.
- With the combat channel on Auto, the **Dialog volume slider** sets how loud combat music is. NPC voices and boss yells are also quiet for the first moments of each combat song.
- WoW's own ambient sounds (wind, birds and so on) are also silent during combat.
- Jukebox saves your original volume and puts it back if you log out mid-fight, or the next time you log in if the game crashed.
- In Classic, nearly every fight puts you in combat, so expect the music to switch often while questing. Use `/jb warmode off` to turn it off.

## Limitations

- **No pause or seeking.** WoW can only start and stop a sound, so **Stop** followed by **Play** starts the song over.
- **No per-song volume.** Volume is controlled by the channel's slider in WoW's Sound settings.
- **No fade-in when starting a song by hand.** Fading in only happens after combat, because it works by moving the channel's volume slider.
- **New files need a game restart**, plus a run of `UpdatePlaylist.bat`.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Playlist is empty" | Put songs in `Sounds\`, run `UpdatePlaylist.bat`, then restart the game. |
| "Can't play …" | Check the file is still there and that the chosen channel (and Master) isn't muted or disabled in WoW's Sound settings. |
| "Tracks stop right after they start" | Usually new files the game hasn't seen yet. Restart the game. Otherwise the sound channel is muted. |
| Songs don't move on to the next one | The song has no length. Run `UpdatePlaylist.bat` again. |
| WoW music still plays | Check a Jukebox song is actually playing (the option does nothing when Jukebox is stopped) and that **Channel** is not set to Music. `/jb debug on` shows when game music is turned off and on. |
| Music stops and restarts when you click outside the game window | Turn on **Sound in Background** in WoW's audio settings. With it off, the game silences everything when it loses focus, and Jukebox thinks the song has finished. |
| Playlist is too quiet | Raise the **Ambience** volume slider, or pick another channel with `/jb channel`. |
| No combat music | Check `Sounds\Warmode` has songs, `UpdatePlaylist.bat` was run, and `/jb warmode on`. `/jb list` shows the combat songs it found. |
| Ambient sounds stayed silent | Log out and back in; Jukebox restores the saved volume. Or reset the Ambience slider by hand. |
| Playlist song doesn't come back after combat | Type `/jb debug on`, get into and out of a fight, and look at the grey "Jukebox debug" lines in chat. They show whether the song was still playing and what happened to the volume. Turn them off with `/jb debug off`. |

## Files

| File | Purpose |
| --- | --- |
| `Jukebox.toc` | Tells WoW about the addon. |
| `Jukebox.lua` | The addon itself. |
| `Playlist.lua` | The song list. Written by `UpdatePlaylist.bat`, and can be edited by hand. |
| `UpdatePlaylist.bat` | Double-click to rebuild `Playlist.lua`. |
| `UpdatePlaylist.ps1` | The script the `.bat` runs. |
| `Sounds\` | Your songs. |
| `Sounds\Warmode\` | Your combat songs. |
