#!/usr/bin/env bash
# Copy the plugin into the Omarchy shell's plugin folder and enable it.
# Re-run after editing to update the installed copy; the shell hot-reloads it.
#
#   ./install.sh                     place it just after the indicators (where
#                                    the screen recording button is), left of
#                                    the clock
#   ./install.sh --section right     or any other `omarchy bar put` placement
#   ./install.sh --indicator         join the indicators group instead (screen
#                                    recording, stay awake, ...): shown grayed
#                                    out on hover while idle. Needs a clone of
#                                    omarchy.indicators (`omarchy plugin clone
#                                    omarchy.indicators`); the standalone button
#                                    comes off the bar.
set -euo pipefail
umask 022

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
id="io.github.mattwolfgang.audio-clip-recorder"
dest="$HOME/.config/omarchy/plugins/$id"

mode=plain
[[ ${1:-} == --indicator ]] && mode=indicator

# The --indicator edits, run first with "check" (every check and every new
# file computed, nothing written) and then with "apply".
indicator_edit() {
  python3 -I - "$1" "$HOME/.config/omarchy/plugins/$clone" "$src/indicator/AudioClip.qml" "$id" \
    "$HOME/.config/omarchy/shell.json" <<'PY'
import json, os, re, stat, sys, tempfile

mode, cdir, indicator_src, plugin_id, shell_json = sys.argv[1:6]
clone_id = os.path.basename(cdir)
NAME, AFTER = "AudioClip", "ScreenRecording"

def fail(message):
    sys.exit("install.sh --indicator: " + message)

def check_owned(path, kind):
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        fail(path + " is missing")
    ok = stat.S_ISDIR(st.st_mode) if kind == "dir" else stat.S_ISREG(st.st_mode)
    if not ok or st.st_uid != os.getuid() or st.st_mode & 0o022:
        fail(path + " must be a " + ("directory" if kind == "dir" else "regular file")
             + " owned by you and writable only by you")

def read(path, limit=4 * 1024 * 1024):
    with open(path, "rb") as f:
        data = f.read(limit + 1)
    if len(data) > limit:
        fail(path + " is too large")
    return data.decode()

def write_atomic(path, text, mode):
    fd, tmp = tempfile.mkstemp(prefix=".audio-clip-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise

def insert_after(items, name, after):
    items = list(items)
    if name in items:
        return items
    items.insert(items.index(after) + 1 if after in items else len(items), name)
    return items

check_owned(cdir, "dir")
check_owned(os.path.join(cdir, "indicators"), "dir")
qml_path = os.path.join(cdir, "Indicators.qml")
manifest_path = os.path.join(cdir, "manifest.json")
check_owned(qml_path, "file")
check_owned(manifest_path, "file")
target = os.path.join(cdir, "indicators", NAME + ".qml")
if os.path.lexists(target):
    check_owned(target, "file")

# The widget's default list, edited as text so every other entry stays as
# it is: AudioClip goes right after "ScreenRecording", or else at the end.
qml = read(qml_path)
m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", qml)
if not m:
    fail("could not find defaultIndicatorEntries in " + qml_path + "; add \"" + NAME + "\" to it by hand")
entries = m.group(1)
if '"%s"' % NAME not in entries:
    after = '"%s"' % AFTER
    if after in entries:
        entries = entries.replace(after, after + ', "%s"' % NAME, 1)
    elif entries.strip():
        entries = entries.rstrip() + ', "%s" ' % NAME
    else:
        fail("the default indicator list in " + qml_path + " is empty; add \"" + NAME + "\" to it by hand")
    qml = qml[:m.start(1)] + entries + qml[m.end(1):]

# The options its settings offer.
manifest = json.loads(read(manifest_path))
for field in manifest.get("barWidget", {}).get("schema", []):
    if field.get("key") == "items" and isinstance(field.get("options"), list):
        options = field["options"]
        if not any(o.get("value") == NAME for o in options):
            values = [o.get("value") for o in options]
            at = values.index(AFTER) + 1 if AFTER in values else len(options)
            options.insert(at, {"value": NAME, "label": "Audio clip",
                                "description": "Audio Clip Recorder: record a clip from the microphone"})

# shell.json: an explicit list (items, or the older indicators) gets the new
# indicator; the plugin stays enabled through the plugins list; and the
# standalone button comes off the bar.
if not os.path.lexists(shell_json):
    fail(shell_json + " is missing; run 'omarchy refresh shell' or place any widget on the bar first")
check_owned(shell_json, "file")
config = json.loads(read(shell_json))
if True:
    layout = config.get("bar", {}).get("layout", {})
    for section, items in list(layout.items()):
        if not isinstance(items, list):
            continue
        for e in items:
            if isinstance(e, dict) and e.get("id") == clone_id:
                for key in ("items", "indicators"):
                    if isinstance(e.get(key), list) and e[key]:
                        e[key] = insert_after(e[key], NAME, AFTER)
        layout[section] = [e for e in items
                           if not ((isinstance(e, dict) and e.get("id") == plugin_id) or e == plugin_id)]
    plugins = config.setdefault("plugins", [])
    if not isinstance(plugins, list):
        fail("plugins in " + shell_json + " is not a list")
    if not any(isinstance(p, dict) and p.get("id") == plugin_id for p in plugins):
        plugins.append({"id": plugin_id})

if mode == "check":
    sys.exit(0)

# Each file is replaced atomically, one after another.
write_atomic(target, read(indicator_src), 0o644)
write_atomic(qml_path, qml, stat.S_IMODE(os.stat(qml_path).st_mode))
write_atomic(manifest_path, json.dumps(manifest, indent=2) + "\n", stat.S_IMODE(os.stat(manifest_path).st_mode))
write_atomic(shell_json, json.dumps(config, indent=2) + "\n", stat.S_IMODE(os.stat(shell_json).st_mode))
PY
}

omarchy plugin validate "$src"

# The shell runs whatever is here, so only ever into a real directory.
if [[ -L $dest || ( -e $dest && ! -d $dest ) ]]; then
  echo "Refusing to install: $dest is not a plain directory" >&2
  exit 1
fi

if [[ $mode == indicator ]]; then
  clone="$(omarchy plugin list --json | python3 -I -c '
import json, sys
ids = [p["id"] for p in json.load(sys.stdin) if p.get("clonedFrom") == "omarchy.indicators" and p.get("enabled")]
print(ids[0] if len(ids) == 1 else "")
')"
  if [[ ! $clone =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "Need exactly one enabled clone of omarchy.indicators: run 'omarchy plugin clone omarchy.indicators' first" >&2
    exit 1
  fi
  indicator_edit check
fi

# Run from a checkout that is itself the installed folder (cloned straight
# into the plugins directory), there is nothing to copy; just make sure every
# runtime file is there, is no symlink, and is owned and writable only by you.
if [[ $src -ef $dest ]]; then
  catalogs=("$dest"/i18n/*.json)
  for f in . i18n scripts indicator manifest.json Service.qml BarWidget.qml ClipIcon.qml LICENSE \
      "${catalogs[@]#"$dest/"}" scripts/record.sh indicator/AudioClip.qml; do
    p="$dest/$f"
    if [[ $f == . || $f == i18n || $f == scripts || $f == indicator ]]; then
      kind=directory; [[ -d $p ]] && ok=1 || ok=0
    else
      kind="regular file"; [[ -f $p && -r $p ]] && ok=1 || ok=0
    fi
    read -r owner perms < <(stat -c '%u %a' -- "$p" 2>/dev/null || echo "- 0")
    if [[ -L $p || $ok != 1 || $owner != "$(id -u)" ]] || (( 8#$perms & 8#022 )); then
      echo "Refusing to install: $p must be a $kind owned by you and writable only by you" >&2
      exit 1
    fi
  done
else
  mkdir -p "$dest/i18n" "$dest/scripts"
  cp "$src/manifest.json" "$src/Service.qml" "$src/BarWidget.qml" "$src/ClipIcon.qml" "$src/LICENSE" "$dest/"
  cp "$src"/i18n/*.json "$dest/i18n/"
  install -m 755 "$src/scripts/record.sh" "$dest/scripts/record.sh"
fi

# A first install is a new folder the shell may not have scanned yet.
omarchy-shell shell rescanPlugins >/dev/null

if [[ $mode == indicator ]]; then
  indicator_edit apply
  echo "Added the AudioClip indicator to $clone"
else
  # Placed on the bar already? (Enabled alone is not enough: --indicator keeps
  # the plugin enabled with no button on the bar.)
  placed="$(python3 -I -c '
import json, sys
try:
    layout = json.load(open(sys.argv[2])).get("bar", {}).get("layout", {})
except (OSError, ValueError):
    layout = {}
print(any(isinstance(e, dict) and e.get("id") == sys.argv[1] or e == sys.argv[1]
          for items in layout.values() if isinstance(items, list) for e in items))
' "$id" "$HOME/.config/omarchy/shell.json")"
  if [[ $placed != True ]]; then
    if (($#)); then
      omarchy plugin enable "$id" "$@" || omarchy bar put "$id" "$@"
    else
      omarchy plugin enable "$id" --section centerBegin || omarchy bar put "$id" --section centerBegin
      if grep -q '"omarchy.indicators"' "$HOME/.config/omarchy/shell.json" 2>/dev/null; then
        omarchy bar move "$id" --after omarchy.indicators
      fi
    fi
  fi
fi

echo "Installed $id to $dest"
