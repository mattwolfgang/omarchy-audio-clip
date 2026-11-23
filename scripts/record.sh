#!/usr/bin/env bash
# Audio Clip Recorder helper, run by Service.qml.
#
#   record.sh record <max-seconds>   record the default microphone to a new WAV
#                                    file; prints its path, then records until
#                                    SIGINT/SIGTERM or the time limit
#   record.sh open-folder            open the clips folder in the file manager
#   record.sh folder                 print the clips folder
#   record.sh discard <path>         delete a clip this script created, only
#                                    if it holds no audio (64 bytes or less)
#
# Clips go to $OMARCHY_AUDIO_CLIP_DIR, or else "<XDG music dir>/Clips"
# (~/Music/Clips by default).
#
# Exit codes: 2 bad arguments, 3 pw-record missing, 4 clips folder unusable,
# 124 the time limit stopped the recording (the file is still complete).
set -euo pipefail
umask 077

die() {
  printf 'audio-clip: %s\n' "$1" >&2
  exit "$2"
}

# The music directory from ~/.config/user-dirs.dirs, read as data rather than
# sourced: only a quoted value with an optional leading $HOME is accepted.
music_dir() {
  local file="${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs" line value
  if [[ -f $file && ! -L $file && $(stat -c %s -- "$file") -le 65536 ]]; then
    # shellcheck disable=SC2016 # a literal $HOME in the file, matched as text
    line=$(grep -m1 -E '^XDG_MUSIC_DIR="[^"$`\\]*(\$HOME[^"$`\\]*)?"$' -- "$file" || true)
    if [[ -n $line ]]; then
      value=${line#XDG_MUSIC_DIR=\"}
      value=${value%\"}
      value=${value/#\$HOME/$HOME}
      if [[ $value == /* && $value != "$HOME" && $value != "$HOME/" ]]; then
        printf '%s\n' "$value"
        return
      fi
    fi
  fi
  printf '%s\n' "$HOME/Music"
}

clips_dir() {
  local dir="${OMARCHY_AUDIO_CLIP_DIR:-$(music_dir)/Clips}"
  [[ $dir == /* ]] || die "clips folder must be an absolute path" 4
  # The path goes back to the shell as one line of text, so no control
  # characters (a newline would split it).
  [[ $dir != *[[:cntrl:]]* && ${#dir} -le 3800 ]] || die "unusable clips folder name" 4
  dir=${dir%/}
  mkdir -p -- "$dir" 2>/dev/null || die "cannot create clips folder" 4
  # Refuse a folder that is not a real directory owned by this user, or that
  # anyone else may write to: they could swap a clip while it is recorded.
  [[ -d $dir && ! -L $dir && -O $dir && -w $dir ]] || die "unusable clips folder: $dir" 4
  (( (8#$(stat -c %a -- "$dir")) & 8#022 )) && die "clips folder is writable by others: $dir" 4
  printf '%s\n' "$dir"
}

record() {
  local max=${1:-}
  [[ $max =~ ^[0-9]{1,5}$ ]] || die "invalid time limit" 2
  max=$((10#$max)) # a leading zero is not octal
  ((max >= 1 && max <= 86400)) || die "invalid time limit" 2
  command -v pw-record >/dev/null 2>&1 || die "pw-record not found" 3

  local dir stamp path n=1
  dir=$(clips_dir)
  stamp=$(date +%Y-%m-%d_%H-%M-%S)
  path="$dir/clip-$stamp.wav"
  # Claim the name atomically so an existing file is never overwritten: an
  # exclusive create that fails on any existing name (FIFOs and dangling links
  # included), with mode 0600 given to open() itself, so a default ACL on the
  # folder cannot widen access to the clip even for a moment.
  until python3 -I -c 'import os, sys
os.close(os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600))' "$path" 2>/dev/null; do
    ((n++ < 100)) || die "no free file name in $dir" 4
    path="$dir/clip-$stamp-$n.wav"
  done
  [[ -f $path && ! -L $path && ! -s $path ]] || die "could not create a clip file in $dir" 4

  # The path is the only thing the shell reads; nothing else may reach its
  # pipe, so stdout goes nowhere once it is sent.
  printf '%s\n' "$path"
  exec >/dev/null

  # timeout enforces the limit and forwards SIGINT/SIGTERM to pw-record, which
  # finalizes the WAV on either. Each process gets a parent-death signal, so
  # if the shell (or timeout) goes away the recording is closed, not orphaned.
  exec setpriv --pdeathsig TERM \
    timeout --signal=INT --kill-after=5 "$max" \
    setpriv --pdeathsig INT \
    pw-record --media-category Capture --media-role Communication \
    -P '{ node.name = "audio-clip-recorder" node.description = "Audio Clip Recorder" }' \
    -- "$path"
}

# Delete an empty clip after a failed recording. Only a regular file named
# like this script's clips, directly in the clips folder, and 64 bytes or less.
discard() {
  local path=${1:-} dir name size
  dir=$(clips_dir)
  name=${path##*/}
  [[ $path == "$dir/$name" && $name =~ ^clip-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(-[0-9]{1,3})?\.wav$ ]] ||
    die "not a clip: $path" 2
  [[ -f $path && ! -L $path && -O $path ]] || die "not a clip file: $path" 2
  size=$(stat -c %s -- "$path")
  ((size <= 64)) || die "clip has audio, kept: $path" 2
  rm -f -- "$path"
}

case ${1:-} in
record) record "${2:-}" ;;
discard) discard "${2:-}" ;;
folder) clips_dir ;;
open-folder)
  dir=$(clips_dir)
  exec xdg-open "$dir"
  ;;
*) die "usage: record.sh record <max-seconds> | discard <path> | folder | open-folder" 2 ;;
esac
