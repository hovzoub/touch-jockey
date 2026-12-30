# Touch Jockey

A beginner DJ tool, and a DJ **learning tool**. The Mac does all the audio; phones
and tablets are touch controllers. Beginners start on simplified controls: a
transition is three **handoff lanes** (lows, mids, highs) that move energy from
the outgoing track to the incoming one, and a flicked lane swaps on the next bar.
Each simplified control is swapped for the real one (a two-channel mixer with EQ,
volume faders and a crossfader; flicks that land when you flick) once the user
steps that technique up on the [learning ladder](#learning-ladder).

Design doc: <https://claude.ai/artifact/DciH8vHF7wfWi2PrbkKuY8>

## Status: milestone 1 ("prove the feel")

Working:

- Beat analysis on load (BPM and first downbeat), under a second per track.
- Two decks: sync with key lock, and a phase lock that keeps the beats aligned within a millisecond.
- The incoming track starts on the outgoing track's next bar or phrase.
- **Cue a match** on the incoming deck loads a library track that suits the outgoing one at bar 1: tempo within 6%, then scored by Camelot key, genre, how close the tempo is, a different artist, and the Like tag (`TrackPicker`), drawn at random from the best few, so each press offers a different one. No other version of the same song. A track already on this Mac counts for a lot here, since you're waiting.
- Library: sortable columns including **Remixer** (read from the title's brackets by `Remixer`: "One By One (Stephen Jusko & DJ Blacklow Remix)" is Stephen Jusko & DJ Blacklow's; words that only describe the version, such as Extended, 2021 or Tech House, are dropped, and a longer name that starts with another remixer's is theirs; the artist stays the original one, as in Beatport and Rekordbox), **Genre** (from the file's tag, or guessed from the audio, in italics, where the tag is missing or vague: see [Genres guessed from the audio](#genres-guessed-from-the-audio)), tempo **Fit** and Camelot **Key** against the playing track, and **Tags**. **Crates** (your own track lists) and **tags** (labels such as Warm-up, Peak, Vocal) are set by right-clicking a track (tags also from the **Tag** button on each deck card) and shown with the Crates and Tags buttons; they're saved in `~/Library/Application Support/TouchJockey/crates.json`.
- **Music server** (Settings → Library): the library can come from a folder on another computer, reached over SSH (keys or ssh-agent, never a password). Every track there is listed; its audio is downloaded into a mirror folder on this Mac when it's loaded, and a few tracks that blend with the playing one are fetched ahead, so Cue a match and Auto rarely wait. **Space on this Mac** caps the mirror: past it, the copies played longest ago are deleted (never a file the server lacks, nor one on a deck). Tracks are analysed once (the audio is downloaded, analysed, and deleted again), so BPM and key show for everything. When the server can't be reached, only tracks on this Mac play and the rest are greyed out; it's tried again every minute. Settings live in UserDefaults (`remoteSourceOn`, `remoteSourceHost`, `remoteSourceRoot`, `remoteSourceMirror`, `audioCacheCapGB`).
- **Get songs** in the Library header searches YouTube and SoundCloud together. Click a result to preview it on your selected headphones (or the Mac’s default output), edit the artist and title, then **Save to library**. **Paste a link** accepts a full HTTPS link to one public track. **Downloads** shows the queue, cancellation and the option to load a finished track. Only save music you have permission to download and use.
  - The built-in importer copies compatible AAC audio into a tagged M4A without re-encoding it. Availability depends on the source. Live, private, protected, sign-in-only and incompatible tracks may be unavailable. The app sends search terms to both services and uses no browser cookies. It starts no local server for imports.
  - Songs go to the **New songs in** subfolder (default `HotRip/`) in Settings → Library. With a music server, they go into the mirror and upload to the server. A failed connection retries every minute and at next launch. A name collision never replaces an existing song. Change the title to save a separate copy.
  - For the original **HotRip** integration, enable **Use external HotRip after restart** in Settings → Library, set the HotRip folder and relaunch. The external Docker engine supplies Mixcloud, Spotify/Shazam matching and FLAC or MP3 output. Its default address is `127.0.0.1:4820`.
- **Song editor** (right-click a track): the title, artist, album, remixer and genre the library shows, and the track's crates and tags (nothing saved until Save). Details are saved as overrides in `~/Library/Application Support/TouchJockey/detail-overrides.json` (`DetailOverrides`) and `genre-overrides.json`. Files aren't changed, so it works for tracks only on the music server; other apps still see the file's tags.
- **Delete song** (in the song editor, or the **Delete** chip on a deck card, after a confirmation that names each file): deletes the file on the music server for good (`RemoteSource.delete`), its cached copy on this Mac (a file only on this Mac goes to the Trash instead), its analysis, crates, tags, edited details and recents. When Lidarr runs on the server in Docker and manages the file, it's told first (`RemoteSource.forgetInLidarr`, through its API from inside the container): the album is unmonitored and Lidarr deletes the file, so it isn't downloaded again. A track on a deck can be deleted: the deck holds the file open and plays on until another track is loaded there, and its card shows **Deleted**. Not while it's loading or downloading. `scripts/delete_test.sh` checks the server side with a throwaway file. Deleted server tracks are also listed in `removed-tracks.json`, so a stale listing can't bring them back; a new file of another size at that path shows again.
- **Auto** (status line): Touch Jockey DJs by itself, for listening or a party. While a track plays it loads one that blends on the other deck (scored as Cue a match is, but with where the audio is as only a tiebreak, no artist again within four tracks, tempo compared with the tempo the playing track will be at, BPMs at least 0.5 sure unless nothing else is left, and an **energy** term; from the crate or tag the library is showing, otherwise the whole library, without repeats). The arrow on the Auto button opens its **Vibe** menu: the energy arc (**Steady**, the default, **Build**, or **Up and down**) and the genres it keeps to for a party, grouped by family (House, Techno, …, with track counts), each family a submenu of the genres the library has, where clicks tick several in a row without closing the menu; with none picked it follows the genre of what's playing and drifts only to related ones. It reads both tracks' shape from their cached waveforms (`TrackStructure`: phrase lines, intro, outro, where the music really ends, energy, and a rough vocal hint) and plans the transition (`AutoTransition`): the new track's intro over the old track's last phrases, cued so its bassline lands on the bass swap, a phrase line before the old track's music ends. It picks a style (`AutoBlend`): **long** (two or three phrases: HIGH, then MID slide, LOW flicked on the downbeat), **short** (one phrase; with two vocals over each other the mids swap with the bass), or **echo cut** (clashing keys, two radio edits, no room: everything flicks over on the phrase line while the old track echoes out), and logs which and why. It trims the new track's level to match (`Loudness`, ±6 dB, kept by the deck), bails out with an echo cut if the beats drift apart mid-blend, and after each handoff glides the new track back to its own tempo over two phrases so tempo changes don't stack. Without a readable shape it plans as before: four phrases before the end of the file. A track you load on the waiting deck yourself goes next. It holds the blend at the handoff lanes and SYNC on while it runs, puts them back after, and its handoffs don't count towards levels. **Skip** (beside the Auto button while it's on, ⌘→, or SKIP on an All device) moves on from a track you don't like: Auto mixes the next one in with a four-bar blend from the playing track's next 4-bar line (`AutoTransition.soon`; an echo cut on the next bar for clashing keys or a new track without an intro), or as soon as the next one is loaded; clicked again mid-blend, it cuts to the new track on the next bar. The Vibe menu's **Next song** picks the artist of Auto's next song (a searchable list of the library's artists): a waiting track by someone else makes way, Auto loads the one of theirs that blends best, then picks as usual again. Only the Auto button turns it off: with the music stopped it waits, and takes over when something plays. Level 0 starts by watching it do one handoff. Energy profiles for the library are worked out from the analysis cache in the background and kept in `profiles-v2.json`.
- Three-band handoff with 24 dB/octave crossovers at 200 Hz and 2.5 kHz and equal-power lanes.
- Flick to swap a band on the next bar. When every lane reaches the incoming side, the handoff finishes on the next bar and the decks swap roles. A deck playing on its own is always the outgoing deck (at the handoff level the lanes follow it), so the start buttons sit on the deck that is waiting.
- **Game mode**: numbered levels, one skill each, each with a goal of clean handoffs; passing one opens the next, which takes away a helper (Cue a match, library colours, the suggested start) or adds a real control (free timing, CUE). Earlier levels can be replayed. **Free practice** sets every control and helper by hand. A **start screen** after the launch splash chooses between them (the mode played last time answers Return), and comes back with View → Start Screen (⇧⌘H) or the house button in the status line; switching never stops the music. A level badge in the status line opens Settings → Levels. See [Game mode and Free practice](#game-mode-and-free-practice).
- A handoff scorecard after every handoff at the handoff level, saying how it counted towards the level, and a level-up screen when a level is passed.
- Lessons: in Game mode, the level's lesson sits beside the library: a short intro, steps that tick off by themselves as they're done (`LessonTracker` watches loads, playback, phrase lines, the lanes and finished handoffs), the goal's progress, **Practice tracks** and **Read more** (its guide chapter). Level 0, the basics, passes by its checklist; its first step is to watch **Auto** do a handoff (nothing Auto does ticks the other steps). The guide marks each chapter with its level (passed, open, locked) and offers **Play level N**.
- Guide practice: **Go practice** on a chapter without a level (the mixer chapters) parks two tracks (the ones loaded, or a tempo- and key-matched pair from the library) on phrase lines, the outgoing one four phrases from its end; at the mixer level it also resets the mixer (EQs centred, outgoing fader up, incoming fader down, or for the crossfader chapter both faders up and the crossfader on the outgoing side). The practice bar has Reset and New pair.
- A conventional two-channel mixer at the mixer level: per-deck HIGH/MID/LOW EQ (kill at the bottom, 0 dB at the centre, +6 dB at the top), a volume fader per deck, and a crossfader. Mixer and lanes never act at once (see [Gain model](#gain-model)).
- Effects per deck (`Effects.swift`), on the deck cards and the phone: a **filter** (one level: low-pass to the left, high-pass to the right, off in the centre), an **echo** that repeats on the beat (½, 1 or 2 beats, following the tempo; off lets the repeats ring out), **Echo out** (echo on, the track stops on its next heard beat, the echoes ring out) and **Brake** (the track slows to a stop over two beats, pitch falling with it, then pauses). They sit after the deck's fader, wired once at start-up and switched by parameters (see `Deck.swift`). Echo out and Brake end in a pause, so if the other deck plays it becomes the master.
- Speakers and headphones (Settings → Audio): each deck gets a headphones button that sends it to the headphones before the bands, lanes and faders, so a deck silent in the speakers is still heard there; a cue-mix slider beside the mixer sets what the headphones play (cued decks, the speaker mix, or both). Separate devices are joined in a private aggregate device; a device with four or more outputs can carry the headphones on channels 3–4.
- If a selected speaker disappears, choose an available output in Settings → Audio to resume. Touch Jockey waits for the selected headphones to return and restores the route when both decks are idle. Selecting None cancels the retry.
- Speakers and Headphones have separate saved output gains in Handoff and Mixer. Each starts at 15%. CUE–MIX still controls the monitor source. For AirPlay, connect headphones first, then add the receiver in Audio MIDI Setup → + → Connect AirPlay Device. Choose AirPlay as the only speaker output in Settings → Audio.
- **Output timing** in Settings → Audio delays the earlier output by up to 3000 ms. Pause both decks and use **Test sound** at low volume to compare four taps. Move right to delay headphones or left to delay speakers. Choose **Fine** to zoom in around the current delay and use the ±1 or ±10 ms buttons to adjust it. The offset defaults to zero and is saved per Core Audio device pair. Recheck it when changing AirPlay rooms.
- Web surface for any phone or tablet:
  - relative drags and multi-touch
  - just the controls: no track names or now-playing line (the Mac's window shows those); the top keeps only the Start / Bring in button and the bars-to-drop countdown, and only while there's one to show
  - touch ownership, so two devices never fight over a lane or a mixer control
  - at the mixer level, a mixer screen (two channel strips and a crossfader) instead of the lanes
  - an effects row per deck (filter, echo, its length (tap to step ½ → 1 → 2 beats), echo out, brake); with two or more devices each shows its own deck's (chosen in its gear menu or in Settings → Connect a phone)
  - with two or more devices, each chooses what it shows: its deck's **mixer** channel, its **effects** (then they fill the screen), or both. The lanes and the crossfader move both decks at once, so they show on one device only. The A / A+B / B deck buttons are on each device's main screen at every level (under the crossfader on the mixer, under the lanes or effects at the handoff level). At the handoff level a deck has no channel strip yet, so a device set to Mixer that doesn't have the lanes shows its deck's effects instead of an empty screen. Each phone's choices are saved by its device id, so they survive restarts
  - keeps the phone or tablet from locking while the page is open: the Screen Wake Lock where the page is https, otherwise (the Mac serves plain http) a tiny silent looping video, the NoSleep.js trick; it starts on the first tap
  - **All** (Shows, in the gear menu; a lone device can choose it too): the whole controller on one screen, for a big iPad. A transport row per deck (PLAY/PAUSE; on the waiting deck SYNC, Next bar, Next phrase, Previous / Next match), Play all and Stop all (and Skip while Auto runs on the Mac), then the lanes or the mixer for both decks, then both decks' effects. It takes the lanes and the crossfader, and the Mac's deck cards drop those buttons and their effects while it's connected. The space left in each deck's row is kept for hot-cue pads
  - two-finger tap to go back to the outgoing track
  - beat and bar display
- Mac window:
  - load tracks
  - start, cue and stop
  - Play all (or **Space**): both decks start together, beats lined up
  - a **line-up** view: both whole tracks stacked; drag the waiting track under the playing one to plan the bar it comes in on (snapped to phrases), and the engine starts it there by itself (`MixEngine.plannedEntry`); with both decks stopped it can be dragged to start before the other, which swaps the roles (`MixEngine.swapRoles`) so it goes first
  - a shared timeline of both decks that zooms from 12 to 128 bars, so a whole blend fits; with both decks stopped it lines them up as Play all will start them, and a dragged deck snaps to the beat, bar or phrase depending on the zoom, or to the beat at any zoom while Option is held (a slower fine-tuning drag); it pans ahead of or behind the playhead with a sideways scroll or by dragging the playing lane, and NOW scrolls back
  - a blend panel: at the handoff level the phone's lanes (with mouse sliders and Flick), Back to and Stop all; at the mixer level two channel strips (EQ and volume fader) and a crossfader. Sliders a connected phone or tablet shows (the lanes, a deck's channel strip, the crossfader, and a deck's effects row on its card) are left out of the window while it shows them, with a one-line note saying where they are, so the library gets the room; they come back when it disconnects
  - a status-line indicator of connected phones; click it for the QR code
  - opens full screen on the laptop's built-in display
- Settings window (**⌘,**, or the gear in the status line), so the main window keeps its space for DJing:
  - Connect a phone: QR code and address by the Mac's Bonjour name (`name.local`, so a home-screen app survives IP changes), the IP address as a fallback, steps, connected count
  - Levels: Game mode's levels (play, replay, open all, start over), or the Free practice setup; the waveform style
  - Display: text size (80-160%) and help icons
  - Library: music folder, rescan, the music server (SSH host, folder, space on this Mac), re-analyse all tracks
  - Playback: SYNC on by default, keep the Mac awake while a deck plays
  - Audio: the speakers' and the headphones' output devices
  - App: version and restart

Not yet built (see the design doc's milestones):

- Timeline with sections
- Transition window
- Tension pad, loops and moments
- More learning features (beat-matching by ear, lessons)
- Native iOS app with haptics

## Run it

```bash
./build.sh
open build/TouchJockey.app
```

Load a track into each deck from the window. Then open Settings (**⌘,**, or click
**0 connected** in the status line), scan the QR code with a phone on the same Wi-Fi, tap **Start A**, then
**Bring in B next phrase**, and drag the lanes.

### Record a set

Click **Record set** in the Mac status line or press **⌘R**. Wait for the timer, then mix by hand or with Auto. Click **Stop** beside the timer to finish without interrupting playback. **Saved** reveals the file in Finder. Use **File → Show Recorded Sets in Finder** to return to the folder.

Sets are dated stereo M4A files in `~/Music/Touch Jockey Sets` (AAC, 44.1 kHz, 256 kbps, about 115 MB per hour). The library skips this folder when scanning Music. The tap captures the main mix after faders and effects, before speaker and headphone levels, cues and output delays. No microphone or system audio is captured. Pauses record silence. **Stop all**, changing outputs and normal quit finalize the file.

Run `bash scripts/recording_test.sh` to check the saved channels, cue isolation, faders and file handling using generated tracks with the hardware output muted.

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| **⌘,** | Settings |
| **⌘+** / **⌘−** / **⌘0** | Bigger, smaller, actual-size text |
| **⌘F** | Search the library |
| **⌘R** | Start or finish recording a set |
| **⌥⌘R** | Restart Touch Jockey |
| **Esc** / **Return** | Close Settings |

Developer shortcuts:

```bash
open build/TouchJockey.app --args --volume 0.3 --a "path/to/a.mp3" --b "path/to/b.mp3"
build/tj-analyze ~/Music/serenity/*/*/*.mp3    # check the beat analysis
scripts/drive.py                               # scripted handoff over the WebSocket, like a phone
scripts/mixer_test.sh                          # muted engine test of the blend levels, hand-overs, role swap and Flick timing
scripts/effects_test.sh                        # muted engine test of the filter, echo, echo out and brake
scripts/coach_test.sh                          # handoff scorecard and unlocks, no audio
scripts/crates_test.sh                         # crates and tags, no audio
```

## Building

`build.sh` compiles with `swiftc` and assembles `build/TouchJockey.app`, with the
official icon from `../branding`. There are no third-party dependencies.

`Package.swift` describes the same targets for SwiftPM and Xcode. However,
`swift build` needs a full Xcode install. On this Mac there are only the Command
Line Tools (Swift 5.8, macOS 13.3 SDK), and SwiftPM fails there looking up the
platform path. Once Xcode is installed, pin its version in `.xcode-version`.

## Genres guessed from the audio

Many files' genre tags are missing or vague ("Electronic", "Dance"). `scripts/genres/tj-genres.sh`
guesses better ones from the audio with a music style model, Essentia's Discogs-EffNet (400
Discogs styles), and Touch Jockey shows them, in italics, where a track's tag is missing or vague
and you haven't set a genre yourself. Auto and Cue a match use them too.

```sh
scripts/genres/tj-genres.sh             # every track on this Mac not done yet
scripts/genres/tj-genres.sh --limit 20  # at most 20
scripts/genres/tj-genres.sh --force     # do them all again
scripts/genres/tj-genres.sh --remote    # also the tracks only on the music server
scripts/genres/apply-genres.sh          # dry run: which genres the guesses would replace
scripts/genres/apply-genres.sh --apply  # write them (quit Touch Jockey first)
```

- Needs **Docker**. The first run builds the `tj-essentia` image (Essentia with TensorFlow; x86-64
  Linux only, so it runs under emulation on Apple silicon) and downloads the model, about 20 MB,
  into `~/Library/Caches/TouchJockey/essentia-models`.
- About 2–8 s a track. The music folders are mounted read-only. With `--remote`, tracks only on
  the music server are copied over SSH, three at a time, into `~/Library/Caches/TouchJockey/genre-fetch`
  and deleted once classified; nothing on the server changes, and the app's mirror folder isn't used.
- Results go to `~/Library/Application Support/TouchJockey/genre-suggestions.json` (the top five
  raw Discogs labels with scores, and each file's size and date), saved every 10 tracks, so Ctrl-C
  is safe and a rerun skips tracks already done. A changed file is done again.
- `GenreSuggestions` maps the labels to the app's genre names ("Electronic---Psy-Trance" is
  Psytrance, "Pop---K-pop" is Pop) and keeps up to two styles scored 0.30 or more. It's read at
  launch and at each Rescan.
- `apply-genres.sh` goes further: it writes the guess as the track's genre (a genre override, so
  files aren't changed) where the model scores 0.45 or more and the current genre is missing,
  vague, or far off (not in the model's top three, and not a close genre by `TrackPicker`). Close
  genres stay, since Discogs has no Melodic Techno, Melodic House or Indie Dance. `--csv` lists
  every change. Back up `genre-overrides.json` first; restoring it undoes the change.
- The model is by the Music Technology Group (UPF) and licensed **CC BY-NC-SA 4.0**: fine for
  personal use, not for selling.
- To remove it: `docker rmi tj-essentia`, and delete the models folder above.

## Architecture

```
Sources/
  TJCore/                  audio and networking, no UI
    BeatAnalyzer.swift     onset envelope + comb search → BPM and first downbeat
    Deck.swift             player → time-pitch (key lock) → 3 band filters → band gains → filter → echo; headphone cue send
    AudioOutputs.swift     output devices; the private speakers + headphones aggregate device
    MixEngine.swift        two decks, handoff lanes, flicks, role swap, phase lock; EQ, faders, crossfader
    Effects.swift          per-deck filter, echo, echo out and brake
    SkillLadder.swift      the learning ladder: techniques and their levels
    HandoffCoach.swift     scores a handoff (HandoffReport)
    Progression.swift      Game mode levels, assists, Free practice setup (Progression)
    Crates.swift           the user's crates and track tags (crates.json)
    Library.swift          library scan and track cache (library-v2.json), merged with a remote listing
    RemoteSource.swift     a music folder on another computer over SSH: list with find, fetch with cat
    AudioCache.swift       which downloaded tracks to keep: least recently used out, copies only
    ControlServer.swift    HTTP for the surface (8080) + WebSocket for control (8081)
  TouchJockey/             the Mac app
    App.swift              window (SwiftUI)
    MixerPanel.swift       the blend panel: handoff lanes or mixer by level; MixerSlider
    Settings.swift         Settings sheet (incl. Levels) and its UserDefaults keys
    WindowPlacement.swift  full screen on the built-in display at launch
    AppModel.swift         connects engine, window and surfaces; 30 Hz state broadcast
    Surface/index.html     the web surface served to phones and tablets
  tj-analyze/              command-line beat analysis
scripts/drive.py           test driver that speaks the surface protocol
scripts/mixer_test.*       muted engine test of the blend levels (links build/obj/libTJCore.a)
scripts/effects_test.*     muted engine test of the filter, echo, echo out and brake
scripts/remote_test.*      remote library: listing, eviction, merging, analysis keys, a live fetch
scripts/outputs_test.*     muted engine test of speakers + headphones (needs a second output device)
```

### Learning ladder

`SkillLadder` (TJCore) holds the level the engine runs each technique at. It comes from
the Game mode level being played, or from the Free practice setup (see below); switching
up or down works at any time.

| Technique | Levels (beginner first) |
| --- | --- |
| Blend | `handoff`: the phone's lanes do the blend, the mixer is held neutral. `mixer`: EQ, faders and crossfader; the lanes are bypassed. |
| Bass-swap timing | `snap`: a Flick lands on the next bar. `free`: a Flick lands now, with a 20 ms ramp. |
| Tempo | `sync`: SYNC matches tempo and beat. (Beat-matching by ear comes later.) |
| Reading the waveform | `single`: each deck's waveform in its own colour, the bright core the bass. `spectrum`: coloured by frequency (red bass, green mids, blue highs), as in club DJ software. A display choice, not a skill: it's set in Settings → Display, in both modes. |

A new level is one `SkillLevel` case plus its text in `Settings.swift` and whatever
behaviour it changes.

### Game mode and Free practice

`Progression` (TJCore, saved in UserDefaults under `progression`) holds the mode, the
highest level reached, the level being played, handoffs counted per level, and the Free
practice setup. A **setup** is a ladder plus a set of **assists** (`Assist`): `cueMatch`,
`libraryHints` (Fit column and key colours), `startSuggestion` (line-up view) and
`cueButtons`. Each `GameLevel` fixes a setup and a goal:

| Level | Setup | Goal |
| --- | --- | --- |
| 0 The basics | as level 1 | its lesson's checklist, once |
| 1 First handoff | lanes, snap, every assist but CUE | 3 clean handoffs |
| 2 Choose the next track | no Cue a match | 5 clean, each with a track the user picked that fits |
| 3 Time it yourself | free timing, CUE buttons | 5 clean, own fitting pick |
| 4 Read the keys | no library colours, no suggested start | 5 clean, own fitting pick |

Only handoffs on the highest level reached count; replaying an earlier level or Free
practice is scored but not counted. A pick is the user's own unless Cue a match or Go
practice loaded it (`AppModel.load(…, assisted:)`); it fits when its tempo is within 6%
(half and double too) and its Camelot key is within one step, or unknown. The waveform
style is a display choice outside the setup. Settings saved before Game mode migrate:
the old ladder becomes the Free practice setup, Free timing earned opens level 3,
"unlock everything" opens every level, and someone on the mixer starts in Free practice.

### The handoff scorecard

`HandoffCoach` (TJCore) scores each handoff at
the handoff blend level from the lanes as heard, in the outgoing deck's beats; the
engine reports it through `onHandoffReport` when the roles swap (or when the old
track ends first). A handoff is **clean** when it passes all five checks:

| Check | Passes when |
| --- | --- |
| Came in on a phrase line | the incoming track started within a beat of a phrase line (32 beats) |
| Bass swap on a phrase line | LOWS last crossed half-way within a bar (4 beats) of a phrase line; the detail says how many bars early or late |
| Basslines together under a bar | LOWS spent under 4 beats between 0.2 and 0.8 |
| Blend over 8 bars or more | 32+ beats from the first lane leaving the old track to the finish |
| Finished before the track ran out | the lanes finished before the old track's last beat |

At **free** timing the report also gives the bass swap's offset from the nearest bar
line in milliseconds.


**Switching blend level never jumps the sound.** Handoff → mixer sets each deck's
EQ to the gain its lane was giving that band (faders full, crossfader centred);
gains below the EQ's lowest step (about −29 dB) round to that step or a kill.
Mixer → handoff sets each lane to the A/B balance the mixer was giving that band
(EQ × fader × crossfader), counting only playing decks, then resets the mixer.
Lanes are equal power and hold only the balance, so the level the mixer gave a band
(both faders down, a band turned down on both decks) carries over as a trim that
glides back to full over two seconds: no jump, and the handoff level, which has no
level controls, ends up at full. A band silent on every playing deck goes to a
stopped deck's side, so it stays silent.

### Gain model

Each deck's signal path is player → time-pitch → three band filters → band
gains → deck output → speaker bus → router → main mixer (see Outputs in the audio-engine skill). Which layer drives those nodes depends on the
blend level:

```
                handoff level          mixer level
band gain   =   lane gain              EQ gain                    (each band's AVAudioMixerNode)
deck volume =   1                      fader gain × crossfader    (each deck's output AVAudioMixerNode)
```

- **Lane gain**: equal power along the lane, A = cos(x·π/2), B = sin(x·π/2).
- **EQ gain**: control position 0…1. The upper half is 0 to +6 dB, the lower half
  0 to −30 dB (both linear in dB), and the bottom 2% is a full kill.
- **Fader gain**: position squared, so half-way is about −12 dB.
- **Crossfader gain**: both decks full at the centre. Towards one side, the other
  deck fades out over that half with a quarter-sine: A = cos((x−0.5)·π) for
  x > 0.5, B = sin(x·π) for x < 0.5. Smooth, with no dip in the middle.

At the handoff level, the lanes finish a handoff: when all three reach the
incoming side, the outgoing deck stops on the next bar, paused on that bar (so
PLAY or bringing it back in carries on from there), and the roles swap. Calling the
handoff off before that bar drops the queued finish: Back to, Stop all, or the
incoming deck stopping (pause, CUE, stop, a new track), which also glides the lanes
back to the outgoing deck so it plays in full. Anything that puts the lanes somewhere
new also cancels a snapped Flick that hasn't landed yet. The
mixer ignores input. At the mixer level, the roles swap when the outgoing deck
stops or pauses while the incoming deck plays (so the deck you hear is the
master and SYNC follows it), and lane, flick and stable messages are ignored.
Stop all leaves the mixer alone.

### Surface protocol (JSON over the WebSocket)

From a surface:

| Message | Meaning |
| --- | --- |
| `grab` / `release` + `band` or `control` | A finger is on or off a control: a lane (`band`), or `control` = `eq:A:low`, `vol:B`, `xfade`, `filter:A`. While grabbed, other devices can't move it. |
| `lane` + `band` + `v` | Lane value from 0 (deck A) to 1 (deck B). Handoff level only. |
| `flick` + `band` + `to` | Jump the band to 0 or 1: on the next bar (`snap`) or now (`free`). Handoff level only. |
| `stable` | Everything back to the outgoing track. Handoff level only. |
| `play` | Start the outgoing deck. |
| `cue` + `every` | Start the incoming deck on the next multiple of `every` beats. |
| `eq` + `deck` + `band` + `v` | EQ position from 0 (kill) through 0.5 (unity) to 1 (+6 dB). `deck` is 0/1 or `"A"`/`"B"`. |
| `volume` + `deck` + `v` | Channel fader from 0 (silent) to 1 (full). |
| `xfade` + `v` | Crossfader from 0 (A only) through 0.5 (both full) to 1 (B only). |
| `hello` + `device` + `kind` | Sent on connect: a stable id the page keeps in its storage, and `iPhone`, `iPad`, `Android phone`… |
| `filter` + `deck` + `v` | Filter from −1 (low-pass, only the bass) through 0 (off) to 1 (high-pass, only the hats). |
| `echo` + `deck` + `on` | Echo on or off (off lets the repeats ring out). |
| `echoBeats` + `deck` + `beats` | Echo repeat length: 0.5, 1 or 2 beats. |
| `echoOut` + `deck` | Echo out: the deck stops on its next beat and the echoes ring out. |
| `brake` + `deck` | Brake: the deck slows to a stop over two beats. |
| `assign` + `deck` | This device's deck: `"A"`, `"B"` or `"both"`. It shows that deck's effects, and at the mixer level its channel. |
| `show` + `show` | What this device shows: `"mixer"`, `"effects"` or `"both"`. |
| `crossHere` | Put the lanes and the crossfader on this device; the others drop them. |
| `skip` | While Auto runs: mix the next track in now (again mid-blend: cut to it on the next bar). |

`eq`, `volume` and `xfade` work at the mixer level only.

From the Mac, about 30 times a second: `state`, with roles, lanes, lane owners,
both decks (title, artist, BPM, playing, beat, and `fx`: `{filter, echo, echoBeats, echoOut, brake}`), the outgoing beat and BPM,
`startsIn` (beats until the incoming deck starts), and the mixer: `eq` (per deck,
`{low, mid, high}`), `volume` (per deck) and `xfade`, on the same scales as the
messages above, and `ladder` (`{"blend": "handoff" | "mixer", "timing": "snap" | "free",
"tempo": "sync"}`). `owners` maps control ids (a band, or `eq:A:low` and so on) to
the client holding them. `devices` lists the surfaces that said hello
(`{id, name, deck, show, cross}`; `cross` marks the one showing the lanes and crossfader), and `page` is the phone page's version: the server stamps the
version into the page it serves, and a surface whose stamp differs reloads itself
(once no finger is on a control), so a new build reaches every phone on its own.

## Building and checking Get songs

Use `./build.sh` to assemble the app. The first build needs internet access for the pinned [yt-dlp](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12) and [Deno](https://github.com/denoland/deno/releases/tag/v2.9.10) tools. Subsequent builds reuse the SHA-256 verified cache under `build/tools/`. Neither helper needs a separate installation. The app runs these executables from Contents/Helpers for each request. For a universal release, run `bash scripts/bundle_songs_tools.sh "$APP"` after combining the app executable slices and before signing. Include the notices under Contents/Resources/song-tools and provide the corresponding helper sources when distributing the bundle.

Run `bash scripts/native_songs_test.sh` for generated audio and a temporary library. Add `--live` to check public metadata, preview loading and silent decoding of two Creative Commons examples in temporary storage. The tests do not connect to the configured music server.
