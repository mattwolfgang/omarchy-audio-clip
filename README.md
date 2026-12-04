# Audio Clip Recorder

An Omarchy bar button and keybinding that start and stop recording an audio clip from your microphone.

![Recording: the clip icon and elapsed time beside the clock](preview.png)

- **Left click** the button, or press a key you bind to it ([Keybinding](#keybinding) below suggests **Shift+Print**), to start recording. Do it again to stop.
- **Right click** opens the clips folder.
- While recording, the icon turns your theme's urgent color and its waveform moves (unless animations are off with `omarchy toggle animations`). On a horizontal bar the elapsed time shows beside it; on a vertical bar it is in the tooltip.
- When a clip is saved, a notification offers **Play** and **Show folder**.

The icon is a short waveform between a pair of clip markers, the in and out brackets from an editor's timeline. It is drawn on whole pixels, so it stays sharp at bar size.

## Requirements

- The Omarchy shell (developed against Omarchy 4.5)
- `pw-record` (PipeWire, included with Omarchy)
- `timeout`, `setpriv` and `python3` (coreutils, util-linux and Python, included with Omarchy)

## Install

```sh
omarchy plugin add https://github.com/mattwolfgang/omarchy-audio-clip --enable
```

To put the button just left of the clock, next to the screen recording indicator:

```sh
omarchy bar move io.github.mattwolfgang.audio-clip-recorder --section centerBegin --after omarchy.indicators
```

From a checkout, `./install.sh` copies the plugin into `~/.config/omarchy/plugins/`, enables it, and places it there for you.

### In the indicators group instead

The recorder can also sit inside the bar's indicators group, right after screen recording (alongside stay awake and do not disturb): grayed out and shown only when you hover the indicators while idle, and always shown, red and with the elapsed time, while recording.

Omarchy's indicators group loads only its own packaged indicators, so this uses your own clone of it, replacing the built-in `omarchy.indicators` on the bar so every indicator shares one hover-reveal group:

```sh
omarchy plugin clone omarchy.indicators   # once; switches the bar to <you>.indicators
./install.sh --indicator
```

Omarchy does not expose its internal `firstPartyServiceFor(...)` API to cloned widgets, so stock copies of `StayAwake`, `Dnd`, `NightLight`, and `RemoteSession` stop toggling inside a clone. `--indicator` therefore installs `indicator/AudioClip.qml` along with clone-compatible shims for those four indicators (`StayAwake.qml`, `Dnd.qml`, `NightLight.qml`, and `RemoteSession.qml`) that talk to Omarchy's existing IPC targets and `gliff-server` process check (`idle`, `notifications`, `nightlight`, and `pgrep` for `gliff-server`), inserts `"AudioClip"` right after `"ScreenRecording"` in the clone's indicator list, keeps `omarchy.indicators` as the clone's IPC target (so system scripts keep refreshing it), removes the built-in `omarchy.indicators` and the standalone button from `bar.layout`, and keeps the recorder service enabled through the top-level `plugins` list in `shell.json`. Left click starts and stops a recording; right click opens the clips folder.

Omarchy lets a plugin reach only its own service, and the indicator belongs to the indicators widget. So, like Omarchy's screen recording indicator, `AudioClip` asks the recorder for its state over IPC (`omarchy-shell audio-clip-recorder stateV2`), and the recorder asks it to refresh (`omarchy-shell audio-clip-recorder.indicator refresh`) whenever it starts or stops. In a clone, `AudioClip`, `StayAwake`, `Dnd`, `NightLight`, and `RemoteSession` run bounded periodic reconciliation checks (every 5 seconds, and every 2 seconds for `RemoteSession` while a session is active) with backoff retries on read failures, keeping a visible active/unknown indication until state is confirmed so a missed notification or transient error cannot leave an active indicator hidden. Recording requires either the standalone bar widget or an up-to-date v2 `AudioClip` indicator in your clone; after a Marketplace update, re-run `./install.sh --indicator` if you use a cloned indicators group so the clone stays in sync.

`--indicator` checks everything before it changes anything: the clone's files and `shell.json` must exist, be owned by you and be writable only by you. It then replaces each file atomically, keeping its permissions, edits `Indicators.qml` as text while preserving the rest, and updates `manifest.json` and `shell.json` via JSON serialization. To update the plugin later, run `./install.sh --indicator` again; plain `./install.sh` skips placing the standalone button while an indicator clone is active.

A clone no longer follows Omarchy's updates to `Indicators.qml` automatically (`--indicator` does apply a targeted hover-reveal migration if the clone still uses the removed `bar.centerSectionRevealHeld` API; for other upstream changes, remove and re-clone `omarchy.indicators`, then re-run `./install.sh --indicator`). To go back to the standalone button: `omarchy plugin enable omarchy.indicators` takes the clone off the bar, then `./install.sh` puts the standalone button back.

### Keybinding

Add this to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SHIFT + PRINT", "Audio clip recording", { ipc = "audio-clip-recorder.toggle" })
```

Shift+Print sits beside Omarchy's own capture keys (Print for a screenshot, Alt+Print for a screen recording). Any other key works too. The same IPC target answers `start`, `stop`, `toggle`, `status`, `state` and `openFolder`:

```sh
omarchy-shell audio-clip-recorder toggle
omarchy-shell audio-clip-recorder status   # recording | idle | unknown
omarchy-shell audio-clip-recorder state    # recording <start time, ms since epoch> | idle | unknown
```

## Where clips go

Clips are saved as WAV files (16-bit, 48 kHz stereo, uncompressed: about 11 MB a minute) in `Clips` inside your music folder: `~/Music/Clips`, or the `XDG_MUSIC_DIR` from `~/.config/user-dirs.dirs`. Set `OMARCHY_AUDIO_CLIP_DIR` in the shell's environment to use another absolute path, somewhere in your own space rather than under a folder other users can write to. Files are named `clip-YYYY-MM-DD_HH-MM-SS.wav`, are readable only by you, and never overwrite an existing file.

The recording comes from the default input device, the one selected in Omarchy's audio settings.

## Limits and safety

- One clip is capped at **60 minutes** (about 690 MB). At the limit the recording stops by itself, and the clip is kept.
- Recording happens in a single shell service, so every monitor's bar shows the same recording. Capture requires an active recording indicator (either the standalone bar widget or an up-to-date v2 `AudioClip` indicator in your indicators clone) so an outdated clone or missing indicator cannot hide a live microphone capture.
- `pw-record` runs under a detached-session supervisor in `scripts/record.sh` that holds an exclusive lock on `~/.local/state/omarchy-audio-clip/recorder.lock` for the entire lifetime of `pw-record`, enforces the 60-minute limit, and monitors a control pipe from the shell. When you stop recording—or if the shell restarts, unloads the component, or crashes mid-recording—the supervisor sends `SIGINT` so `pw-record` finalizes the WAV cleanly, and escalates to `SIGKILL` of its process group after 5 seconds even if `pw-record` ignores `SIGINT`. On reload, `Service.qml` probes `recorder.lock` so it continues reporting `recording` and refuses a second capture (exit `5`) until the prior supervisor finishes shutting down. If a stop takes more than 8 seconds from the shell's side, the shell forces termination too, and the notification says the clip may be incomplete.
- The clips folder and every ancestor directory above it are walked with `O_DIRECTORY | O_NOFOLLOW` dirfds before creating anything, and the clip file is created exclusively with mode `0600` and kept open on `/dev/fd/3` for `pw-record` without reopening by pathname. Any symlinked or untrusted writable directory is refused.
- After a recording, the plugin checks the clip's size. A clip of 64 bytes or less (no audio captured) is deleted via its verified directory descriptor, and only if it is a `clip-*.wav` file directly in the clips folder. If the check itself fails, the clip is kept and the notification says so.
- The plugin makes no network requests and reads no clipboard. It runs its own `scripts/record.sh` (through `bash`, `setpriv`, and `python3 -I`), which uses `pw-record` and `gio open` (falling back to `xdg-open`); plus `stat`, `head`, and `timeout` to check a finished clip and bound indicator replies, Quickshell's `signal(9)` for a recorder that will not stop, `omarchy-shell` (the indicator refresh and state queries), `pgrep`/`id`/`tr`/`sed` (for the clone's `RemoteSession` indicator), and `omarchy-notification-send` (bounded single-flight queue) with `xdg-open` to play a clip or open the folder.

## Remove

```sh
omarchy plugin remove io.github.mattwolfgang.audio-clip-recorder
```

Then delete the keybinding line, if you added it. If you used `--indicator`, also take your clone off the bar (`omarchy plugin enable omarchy.indicators`), or its indicator fails to load. Your clips stay where they are.

## Development

```sh
bash tests/record.test.sh   # tests for scripts/record.sh, against a fake pw-record
./install.sh                # copy this checkout into the shell
omarchy restart shell       # needed to see QML edits: a rescan can keep cached components
```

## License

MIT. See `LICENSE`.
