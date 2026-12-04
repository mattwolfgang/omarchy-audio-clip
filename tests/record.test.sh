#!/usr/bin/env bash
# Checks are single-quoted on purpose: check() evals them later.
# shellcheck disable=SC2016,SC2034
# Tests for scripts/record.sh. They run against a fake pw-record, so no
# microphone or PipeWire is needed:  bash tests/record.test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$here/scripts/record.sh"
work="$(mktemp -d)" || exit 1
[[ -d $work && $work == /* && $work != / ]] || exit 1
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/home/.config"
# The fake recorder writes a few bytes and waits to be signalled, like pw-record.
cat >"$work/bin/pw-record" <<'EOF'
#!/usr/bin/env bash
for last; do :; done
head -c 4096 /dev/zero >"$last"
trap 'exit 0' INT TERM
while :; do sleep 0.05; done
EOF
chmod +x "$work/bin/pw-record"

export HOME="$work/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_STATE_HOME="$HOME/.local/state"
unset OMARCHY_AUDIO_CLIP_DIR
unset OMARCHY_AUDIO_CLIP_STATE_DIR
export PATH="$work/bin:$PATH"
[[ $(command -v pw-record) == "$work/bin/pw-record" ]] || { echo "fake pw-record not first on PATH" >&2; exit 1; }

fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# Default folder without user-dirs.dirs.
check "default folder is ~/Music/Clips" '[[ $(bash "$script" folder) == "$HOME/Music/Clips" ]]'

# XDG music dir is read as data, with $HOME expanded.
printf 'XDG_MUSIC_DIR="$HOME/Tunes"\n' >"$XDG_CONFIG_HOME/user-dirs.dirs"
check "XDG_MUSIC_DIR with \$HOME" '[[ $(bash "$script" folder) == "$HOME/Tunes/Clips" ]]'

# Command substitution in user-dirs.dirs is never run.
printf 'XDG_MUSIC_DIR="$(touch %s/pwned)"\n' "$work" >"$XDG_CONFIG_HOME/user-dirs.dirs"
out=$(bash "$script" folder)
check "user-dirs.dirs is not executed" '[[ ! -e $work/pwned && $out == "$HOME/Music/Clips" ]]'
rm -f "$XDG_CONFIG_HOME/user-dirs.dirs"

# Override, and refusal of relative and symlinked folders.
export OMARCHY_AUDIO_CLIP_DIR="$work/clips"
check "OMARCHY_AUDIO_CLIP_DIR override" '[[ $(bash "$script" folder) == "$work/clips" ]]'
OMARCHY_AUDIO_CLIP_DIR=relative bash "$script" folder >/dev/null 2>&1
check "relative folder refused (exit 4)" '[[ $? -eq 4 ]]'
mkdir -p "$work/real"
ln -s "$work/real" "$work/link"
OMARCHY_AUDIO_CLIP_DIR="$work/link" bash "$script" folder >/dev/null 2>&1
check "symlinked folder refused (exit 4)" '[[ $? -eq 4 ]]'

# Time limit validation.
for bad in "" 0 -5 abc 86401 "1;id" 999999; do
  bash "$script" record "$bad" >/dev/null 2>&1
  check "time limit '$bad' refused (exit 2)" '[[ $? -eq 2 ]]'
done

# A leading zero is decimal, not octal ("09" would be invalid octal).
bash "$script" record 01 >/dev/null 2>&1
check "time limit '01' accepted (exit 124 at the limit)" '[[ $? -eq 124 ]]'

# A recording prints its path first, stops on SIGINT and leaves the file.
bash "$script" record 30 >"$work/out" 2>/dev/null &
pid=$!
for _ in $(seq 50); do [[ -s $work/out ]] && break; sleep 0.05; done
sleep 0.3
start=$SECONDS
kill -INT "$pid"
wait "$pid"
status=$?
check "SIGINT stops the recording promptly" '(( SECONDS - start <= 2 && status != 124 ))'
path=$(head -n1 "$work/out")
check "path printed is inside the clips folder" '[[ $path == "$work/clips/clip-"*.wav ]]'
check "clip file written" '[[ -s $path ]]'
check "clip is private (0600)" '[[ $(stat -c %a "$path") == 600 ]]'

# The time limit stops the recording with exit 124.
bash "$script" record 1 >/dev/null 2>&1
check "time limit stops recording (exit 124)" '[[ $? -eq 124 ]]'

# An existing clip is never overwritten: a same-second name gets a suffix.
# Taken names for this second and the next, so a tick cannot dodge the case.
stamps=("$(date +%Y-%m-%d_%H-%M-%S)" "$(date -d '+1 second' +%Y-%m-%d_%H-%M-%S)")
for st in "${stamps[@]}"; do printf 'keep' >"$work/clips/clip-$st.wav"; done
bash "$script" record 1 >"$work/out2" 2>/dev/null
second=$(head -n1 "$work/out2")
check "existing clip kept, new one suffixed" '[[ $(cat "$work/clips/clip-${stamps[0]}.wav") == keep && $(cat "$work/clips/clip-${stamps[1]}.wav") == keep && $second == "$work/clips/clip-"*-2.wav ]]'

# A name taken by a FIFO is skipped, never opened (which would block).
fifo_stamp=$(date +%Y-%m-%d_%H-%M-%S)
for st in "$fifo_stamp" "$(date -d '+1 second' +%Y-%m-%d_%H-%M-%S)"; do mkfifo "$work/clips/clip-$st.wav" 2>/dev/null; done
timeout 5 bash "$script" record 1 >"$work/out3" 2>/dev/null
check "FIFO name skipped without blocking" '[[ $? -eq 124 && $(head -n1 "$work/out3") == "$work/clips/clip-"*-2.wav ]]'

# discard deletes only an empty clip of ours.
: >"$work/clips/clip-2026-01-01_00-00-00.wav"
bash "$script" discard "$work/clips/clip-2026-01-01_00-00-00.wav" 2>/dev/null
check "discard removes an empty clip" '[[ ! -e $work/clips/clip-2026-01-01_00-00-00.wav ]]'
bash "$script" discard "$second" 2>/dev/null
check "discard keeps a clip with audio" '[[ -e $second ]]'
: >"$work/clips/notes.txt"
bash "$script" discard "$work/clips/notes.txt" 2>/dev/null
check "discard refuses other files" '[[ -e $work/clips/notes.txt ]]'
: >"$work/elsewhere.wav"
bash "$script" discard "$work/clips/../elsewhere.wav" 2>/dev/null
check "discard refuses paths outside the folder" '[[ -e $work/elsewhere.wav ]]'

# A folder others can write to, a writable/symlinked ancestor, or a name with a newline is refused.
mkdir -p "$work/shared" && chmod 777 "$work/shared"
OMARCHY_AUDIO_CLIP_DIR="$work/shared" bash "$script" folder >/dev/null 2>&1
check "world-writable folder refused (exit 4)" '[[ $? -eq 4 ]]'
OMARCHY_AUDIO_CLIP_DIR="$work/shared/nested" bash "$script" folder >/dev/null 2>&1
check "world-writable ancestor refused before mkdir (exit 4)" '[[ $? -eq 4 && ! -e "$work/shared/nested" ]]'
OMARCHY_AUDIO_CLIP_DIR="$work/link/nested" bash "$script" folder >/dev/null 2>&1
check "symlinked ancestor refused before mkdir (exit 4)" '[[ $? -eq 4 && ! -e "$work/real/nested" ]]'
OMARCHY_AUDIO_CLIP_DIR="$work/new"$'\n'"line" bash "$script" folder >/dev/null 2>&1
check "folder name with newline refused (exit 4)" '[[ $? -eq 4 && ! -e $work/new ]]'

# Abrupt SIGKILL of record.sh still terminates a stubborn pw-record that ignores SIGINT/SIGTERM,
# and while the detached supervisor is shutting down, probe reports active and a second record
# is refused with exit 5 until the supervisor releases recorder.lock.
probe_before=$(bash "$script" probe)
check "probe reports idle before recording" '[[ $probe_before == "idle" ]]'
cat >"$work/bin/pw-record" <<'EOF'
#!/usr/bin/env bash
for last; do :; done
echo "$$" >"$(dirname "$0")/../stubborn.pid"
head -c 128 /dev/zero >"$last"
trap '' INT TERM
while :; do sleep 0.05; done
EOF
chmod +x "$work/bin/pw-record"
bash "$script" record 60 >"$work/out-kill" 2>/dev/null &
kpid=$!
for _ in $(seq 50); do [[ -s "$work/stubborn.pid" ]] && break; sleep 0.05; done
spid=$(cat "$work/stubborn.pid" 2>/dev/null || echo "")
kill -KILL "$kpid" 2>/dev/null || true
wait "$kpid" 2>/dev/null || true
probe_during=$(bash "$script" probe)
check "probe reports active while detached supervisor is still shutting down" '[[ $probe_during =~ ^active\ [0-9]+$ ]]'
bash "$script" record 60 >/dev/null 2>&1
second_rc=$?
check "second record is refused (exit 5) while previous supervisor still holds lock" '[[ $second_rc -eq 5 ]]'
alive=1
for _ in $(seq 70); do
  if [[ -n $spid ]] && ! kill -0 "$spid" 2>/dev/null; then
    alive=0
    break
  fi
  sleep 0.1
done
check "abrupt SIGKILL of record.sh still terminates stubborn pw-record" '[[ -n $spid && $alive -eq 0 ]]'
probe_after=""
for _ in $(seq 20); do
  probe_after=$(bash "$script" probe)
  [[ $probe_after == "idle" ]] && break
  sleep 0.1
done
check "probe returns to idle once supervisor finishes shutdown" '[[ $probe_after == "idle" ]]'

# Missing pw-record.
rm "$work/bin/pw-record"
PATH="$work/bin:/usr/bin:/bin" bash -c 'command -v pw-record' >/dev/null 2>&1 && skip_missing=1 || skip_missing=0
if ((skip_missing == 0)); then
  PATH="$work/bin:/usr/bin:/bin" bash "$script" record 5 >/dev/null 2>&1
  check "missing pw-record (exit 3)" '[[ $? -eq 3 ]]'
fi

bash "$script" bogus >/dev/null 2>&1
check "unknown command refused (exit 2)" '[[ $? -eq 2 ]]'

if ((fails)); then
  printf '\n%d test(s) failed\n' "$fails"
  exit 1
fi
printf '\nall tests passed\n'
