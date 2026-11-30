#!/usr/bin/env bash
# Copy the plugin into the Omarchy shell's plugin folder and enable it.
# Re-run after editing to update the installed copy; the shell hot-reloads it.
#
#   ./install.sh                     place it just after the indicators (where
#                                    the screen recording button is), left of
#                                    the clock
#   ./install.sh --section right     or any other `omarchy bar put` placement
#   ./install.sh --indicator         add AudioClip into your cloned indicators
#                                    group (omarchy plugin clone
#                                    omarchy.indicators), replacing the
#                                    built-in omarchy.indicators on the bar
#                                    with one shared hover-reveal group. Also
#                                    installs IPC/state-file shims for Stay
#                                    Awake, Do Not Disturb, Night Light, and
#                                    Remote Session so every indicator works
#                                    in the clone.
set -euo pipefail
umask 022

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
id="io.github.mattwolfgang.audio-clip-recorder"
dest="$HOME/.config/omarchy/plugins/$id"
indicator_files=(AudioClip.qml StayAwake.qml Dnd.qml NightLight.qml RemoteSession.qml)

mode=plain
[[ ${1:-} == --indicator ]] && mode=indicator

# The --indicator edits, run first with "check" (every check and every new
# file computed, nothing written) and then with "apply".
indicator_edit() {
  python3 -I - "$1" "$HOME/.config/omarchy/plugins/$clone" "$src/indicator" "$id" \
    "$HOME/.config/omarchy/shell.json" "${OMARCHY_PATH:-/usr/share/omarchy}" <<'PY'
import json, os, re, stat, sys, tempfile

mode, cdir, indicator_dir, plugin_id, shell_json, omarchy_path = sys.argv[1:7]
clone_id = os.path.basename(cdir)
NAME, AFTER, SOURCE = "AudioClip", "ScreenRecording", "omarchy.indicators"
INDICATOR_FILES = ("AudioClip.qml", "StayAwake.qml", "Dnd.qml", "NightLight.qml", "RemoteSession.qml")
STOCK_DEFAULTS = [
    "PasswordlessSudo", "ScreenRecording", "RemoteSession",
    "Reminder", "NightLight", "Dnd", "StayAwake",
]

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

def write_atomic(path, text, file_mode):
    fd, tmp = tempfile.mkstemp(prefix=".audio-clip-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.chmod(tmp, file_mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise

def entry_id(e):
    return e.get("id") if isinstance(e, dict) else e

def insert_after(items, name, after):
    if any(entry_id(x) == name for x in items):
        return list(items)
    out = list(items)
    ids = [entry_id(x) for x in out]
    at = ids.index(after) + 1 if after in ids else len(out)
    out.insert(at, name)
    return out

_stock_qml_cache = False

def _safe_dir_chain(path, uid, allow_symlinks=False):
    cur = os.path.dirname(path)
    while True:
        st_dir = os.lstat(cur)
        if allow_symlinks and stat.S_ISLNK(st_dir.st_mode):
            if st_dir.st_uid not in (0, uid):
                return False
        else:
            if not stat.S_ISDIR(st_dir.st_mode) or st_dir.st_uid not in (0, uid):
                return False
            if (st_dir.st_mode & 0o022) and not (st_dir.st_uid == 0 and (st_dir.st_mode & stat.S_ISVTX)):
                return False
        parent = os.path.dirname(cur)
        if parent == cur:
            return True
        cur = parent

def read_stock_indicators_qml():
    global _stock_qml_cache
    if _stock_qml_cache is not False:
        return _stock_qml_cache
    stock_qml = os.path.join(omarchy_path, "shell", "plugins", "bar", "widgets", "Indicators.qml")
    uid = os.getuid()
    limit = 4 * 1024 * 1024
    fd = -1
    try:
        orig = os.path.abspath(stock_qml)
        resolved = os.path.realpath(orig)
        if not _safe_dir_chain(orig, uid, allow_symlinks=True) or not _safe_dir_chain(resolved, uid, allow_symlinks=False):
            _stock_qml_cache = None
            return None
        fd = os.open(resolved, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid not in (0, uid) or (st.st_mode & 0o022):
            _stock_qml_cache = None
            return None
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(limit + 1)
        if len(data) > limit:
            _stock_qml_cache = None
            return None
        _stock_qml_cache = data.decode()
    except (OSError, UnicodeDecodeError):
        _stock_qml_cache = None
    finally:
        if fd >= 0:
            os.close(fd)
    return _stock_qml_cache

def stock_defaults():
    stock_qml_text = read_stock_indicators_qml()
    if stock_qml_text:
        m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", stock_qml_text)
        if m:
            found = re.findall(r'"([A-Za-z][A-Za-z0-9_]*)"', m.group(1))
            if found:
                return found
    return list(STOCK_DEFAULTS)

check_owned(cdir, "dir")
check_owned(os.path.join(cdir, "indicators"), "dir")
qml_path = os.path.join(cdir, "Indicators.qml")
manifest_path = os.path.join(cdir, "manifest.json")
check_owned(qml_path, "file")
check_owned(manifest_path, "file")
for fname in INDICATOR_FILES:
    target = os.path.join(cdir, "indicators", fname)
    if os.path.lexists(target):
        check_owned(target, "file")

# The clone replaces omarchy.indicators on the bar so every indicator shares
# one hover-reveal group. Insert AudioClip right after ScreenRecording in
# defaultIndicatorEntries (restoring the stock entries if an older install.sh
# stripped the clone down to AudioClip alone), and keep the IPC target as
# omarchy.indicators so system scripts (screen recording, DND, sudo, reminders)
# keep refreshing this widget.
qml = read(qml_path)
m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", qml)
if not m or not re.fullmatch(r'\s*("[A-Za-z][A-Za-z0-9_]*"\s*,\s*)*("[A-Za-z][A-Za-z0-9_]*"\s*)?', m.group(1)):
    fail("could not find a plain defaultIndicatorEntries list in " + qml_path)
existing = re.findall(r'"([A-Za-z][A-Za-z0-9_]*)"', m.group(1))
if not existing or existing == [NAME]:
    existing = stock_defaults()
# If the clone still uses the legacy bar.centerSectionRevealHeld binding
# after Omarchy replaced it with hiddenBlockZone in stock Indicators.qml,
# apply a targeted in-place migration of the hover-reveal blocks so custom
# handlers, styling, and the clone's indicators/ loader path stay intact.
LEGACY_HOVER_PATCHES = (
    (
        "  readonly property bool alwaysShowIndicators: setting(\"alwaysShow\", false) === true\n"
        "  readonly property bool revealInactiveIndicators: alwaysShowIndicators || indicatorAreaHovered || indicatorItemHovered || (bar && bar.centerSectionRevealHeld === true && bar.centerHoverRevealSuppressed !== true)",
        "  property bool hoverRevealHeld: false\n"
        "  readonly property bool alwaysShowIndicators: setting(\"alwaysShow\", false) === true\n"
        "  readonly property bool revealInactiveIndicators: alwaysShowIndicators || inTraySection || hoverRevealHeld",
    ),
    (
        "  function setIndicatorAreaHovered(hovered) {\n"
        "    indicatorAreaHovered = hovered\n"
        "    if (hovered) indicatorHideTimer.stop()\n"
        "    else indicatorHideTimer.restart()\n"
        "  }\n\n"
        "  function setIndicatorItemHovered(hovered) {\n"
        "    if (hovered) {\n"
        "      indicatorItemHovered = true\n"
        "      indicatorHideTimer.stop()\n"
        "    } else {\n"
        "      indicatorHideTimer.restart()\n"
        "    }\n"
        "  }",
        "  function setIndicatorAreaHovered(hovered) {\n"
        "    indicatorAreaHovered = hovered\n"
        "    syncHoverReveal()\n"
        "  }\n\n"
        "  function setIndicatorItemHovered(hovered) {\n"
        "    indicatorItemHovered = hovered\n"
        "    syncHoverReveal()\n"
        "  }\n\n"
        "  function syncHoverReveal() {\n"
        "    if (indicatorAreaHovered || indicatorItemHovered) {\n"
        "      indicatorHideTimer.stop()\n"
        "      hoverRevealHeld = true\n"
        "    } else {\n"
        "      indicatorHideTimer.restart()\n"
        "    }\n"
        "  }",
    ),
    (
        "  Timer {\n"
        "    id: indicatorHideTimer\n"
        "    interval: 120\n"
        "    onTriggered: {\n"
        "      if (!root.indicatorAreaHovered)\n"
        "        root.indicatorItemHovered = false\n"
        "    }\n"
        "  }",
        "  Timer {\n"
        "    id: indicatorHideTimer\n"
        "    interval: 120\n"
        "    onTriggered: if (!root.indicatorAreaHovered && !root.indicatorItemHovered) root.hoverRevealHeld = false\n"
        "  }",
    ),
    (
        "  Loader {\n"
        "    id: orientationLoader\n"
        "    sourceComponent: root.vertical ? verticalIndicatorsTree : horizontalIndicatorsTree\n"
        "  }",
        "  Loader {\n"
        "    id: orientationLoader\n"
        "    sourceComponent: root.vertical ? verticalIndicatorsTree : horizontalIndicatorsTree\n"
        "  }\n\n"
        "  Item {\n"
        "    objectName: \"hiddenBlockZone\"\n\n"
        "    readonly property real reach: (orientationLoader.item ? orientationLoader.item.inactiveLength : 0) * (root.revealInactiveIndicators ? 0.5 : 1)\n"
        "    readonly property real alongStart: root.fixedAtStart ? 0 : -reach\n"
        "    readonly property real alongLength: (root.vertical ? root.implicitHeight : root.implicitWidth) + reach\n\n"
        "    x: root.vertical ? 0 : alongStart\n"
        "    y: root.vertical ? alongStart : 0\n"
        "    width: root.vertical ? root.implicitWidth : alongLength\n"
        "    height: root.vertical ? alongLength : root.implicitHeight\n\n"
        "    HoverHandler {\n"
        "      onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "    }\n"
        "  }",
    ),
    (
        "  Component {\n"
        "    id: horizontalIndicatorsTree\n\n"
        "    Item {\n"
        "      implicitWidth: activeHorizontalBlock.implicitWidth + inactiveHorizontalArea.implicitWidth\n"
        "      implicitHeight: Math.max(activeHorizontalBlock.implicitHeight, inactiveHorizontalArea.implicitHeight)\n"
        "      width: implicitWidth\n"
        "      height: implicitHeight\n\n"
        "      HoverHandler {\n"
        "        onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "      }",
        "  Component {\n"
        "    id: horizontalIndicatorsTree\n\n"
        "    Item {\n"
        "      readonly property real inactiveLength: inactiveHorizontalBlock.implicitWidth\n\n"
        "      implicitWidth: activeHorizontalBlock.implicitWidth + inactiveHorizontalArea.implicitWidth\n"
        "      implicitHeight: Math.max(activeHorizontalBlock.implicitHeight, inactiveHorizontalArea.implicitHeight)\n"
        "      width: implicitWidth\n"
        "      height: implicitHeight",
    ),
    (
        "          horizontal: true\n"
        "          reportActiveState: !root.vertical\n"
        "        }\n\n"
        "        HoverHandler {\n"
        "          onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "        }\n"
        "      }",
        "          horizontal: true\n"
        "          reportActiveState: !root.vertical\n"
        "        }\n"
        "      }",
    ),
    (
        "  Component {\n"
        "    id: verticalIndicatorsTree\n\n"
        "    Item {\n"
        "      implicitWidth: Math.max(activeVerticalBlock.implicitWidth, inactiveVerticalArea.implicitWidth)\n"
        "      implicitHeight: activeVerticalBlock.implicitHeight + inactiveVerticalArea.implicitHeight\n"
        "      width: implicitWidth\n"
        "      height: implicitHeight\n\n"
        "      HoverHandler {\n"
        "        onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "      }",
        "  Component {\n"
        "    id: verticalIndicatorsTree\n\n"
        "    Item {\n"
        "      readonly property real inactiveLength: inactiveVerticalBlock.implicitHeight\n\n"
        "      implicitWidth: Math.max(activeVerticalBlock.implicitWidth, inactiveVerticalArea.implicitWidth)\n"
        "      implicitHeight: activeVerticalBlock.implicitHeight + inactiveVerticalArea.implicitHeight\n"
        "      width: implicitWidth\n"
        "      height: implicitHeight",
    ),
    (
        "          horizontal: false\n"
        "          reportActiveState: root.vertical\n"
        "        }\n\n"
        "        HoverHandler {\n"
        "          onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "        }\n"
        "      }",
        "          horizontal: false\n"
        "          reportActiveState: root.vertical\n"
        "        }\n"
        "      }",
    ),
    (
        "  HoverHandler {\n"
        "    onHoveredChanged: root.setIndicatorAreaHovered(hovered)\n"
        "  }\n\n"
        "  component ActiveIndicatorBlock: Item {",
        "  component ActiveIndicatorBlock: Item {",
    ),
)

def strip_qml_comments(text):
    out = []
    i = 0
    n = len(text)
    quote = None
    while i < n:
        ch = text[i]
        if quote is not None:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == quote:
                quote = None
            i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            out.append(ch)
            i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            nl = text.find("\n", i + 2)
            if nl == -1:
                break
            out.append("\n")
            i = nl + 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            end = text.find("*/", i + 2)
            if end == -1:
                break
            out.append(" ")
            i = end + 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)

qml_code = strip_qml_comments(qml)
if re.search(r"\bbar\.centerSectionRevealHeld\b", qml_code):
    stock_qml_text = read_stock_indicators_qml()
    if not stock_qml_text:
        fail("cannot read trusted stock Indicators.qml to verify compatibility for legacy clone " + qml_path)
    stock_code = strip_qml_comments(stock_qml_text)
    if (not re.search(r"\bbar\.centerSectionRevealHeld\b", stock_code)
            and re.search(r'\bobjectName[ \t]*:[ \t]*"hiddenBlockZone"', stock_code)):
        if re.search(r'\bobjectName[ \t]*:[ \t]*"hiddenBlockZone"', qml_code):
            fail(qml_path + " mixes hiddenBlockZone with removed bar.centerSectionRevealHeld; remove and re-clone omarchy.indicators, then re-run ./install.sh --indicator")
        migrated = qml
        for old_block, new_block in LEGACY_HOVER_PATCHES:
            if migrated.count(old_block) != 1:
                fail(qml_path + " uses removed bar.centerSectionRevealHeld and could not be migrated automatically; remove and re-clone omarchy.indicators, then re-run ./install.sh --indicator")
            migrated = migrated.replace(old_block, new_block, 1)
        if re.search(r"\bbar\.centerSectionRevealHeld\b", strip_qml_comments(migrated)):
            fail(qml_path + " still references removed bar.centerSectionRevealHeld after migration; remove and re-clone omarchy.indicators, then re-run ./install.sh --indicator")
        qml = migrated
        m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", qml)
entries = insert_after(existing, NAME, AFTER)
formatted = " " + ", ".join('"%s"' % x for x in entries) + " "
qml = qml[:m.start(1)] + formatted + qml[m.end(1):]

own_target = 'target: "%s"' % clone_id
stock_target = 'target: "%s"' % SOURCE
if stock_target not in qml:
    if qml.count(own_target) != 1:
        fail("could not find the IPC target in " + qml_path)
    qml = qml.replace(own_target, stock_target)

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

# shell.json: replace omarchy.indicators with the clone (removing any extra
# omarchy.indicators entry left from an older install.sh), take the standalone
# button off the bar, and keep the plugin enabled through the top-level
# plugins list so Service.qml keeps running.
if not os.path.lexists(shell_json):
    fail(shell_json + " is missing; run 'omarchy refresh shell' or place any widget on the bar first")
check_owned(shell_json, "file")
config = json.loads(read(shell_json))
layout = config.get("bar", {}).get("layout", {})
if not isinstance(layout, dict):
    fail("bar.layout in " + shell_json + " is not an object")

source_settings = None
for items in layout.values():
    if not isinstance(items, list):
        continue
    for e in items:
        if entry_id(e) == SOURCE and isinstance(e, dict):
            source_settings = {k: v for k, v in e.items() if k != "id"}
            break
    if source_settings is not None:
        break

clone_present = any(entry_id(e) == clone_id for items in layout.values()
                    if isinstance(items, list) for e in items)
clone_placed = False
for section, items in list(layout.items()):
    if not isinstance(items, list):
        continue
    out = []
    for e in items:
        eid = entry_id(e)
        if eid == plugin_id:
            continue
        if eid == SOURCE:
            if clone_present:
                continue
            # Clone is not on the bar yet: replace omarchy.indicators in place.
            e = dict(e) if isinstance(e, dict) else {"id": clone_id}
            e["id"] = clone_id
            eid = clone_id
        if eid == clone_id:
            clone_placed = True
            if not isinstance(e, dict):
                e = {"id": clone_id}
            if source_settings:
                for k, v in source_settings.items():
                    if k not in e:
                        e[k] = v
            for key in ("items", "indicators"):
                if isinstance(e.get(key), list) and e[key]:
                    e[key] = insert_after(e[key], NAME, AFTER)
        out.append(e)
    layout[section] = out

if not clone_placed:
    fail(clone_id + " is not on the bar; place it with 'omarchy bar put " + clone_id + "' first")

plugins = config.setdefault("plugins", [])
if not isinstance(plugins, list):
    fail("plugins in " + shell_json + " is not a list")
if not any(isinstance(p, dict) and p.get("id") == plugin_id for p in plugins):
    plugins.append({"id": plugin_id})

if mode == "check":
    sys.exit(0)

# Each file is replaced atomically, one after another.
for fname in INDICATOR_FILES:
    write_atomic(os.path.join(cdir, "indicators", fname), read(os.path.join(indicator_dir, fname)), 0o644)
write_atomic(qml_path, qml, stat.S_IMODE(os.stat(qml_path).st_mode))
write_atomic(manifest_path, json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", stat.S_IMODE(os.stat(manifest_path).st_mode))
write_atomic(shell_json, json.dumps(config, indent=2, ensure_ascii=False) + "\n", stat.S_IMODE(os.stat(shell_json).st_mode))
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
  indicator_paths=("${indicator_files[@]/#/indicator/}")
  for f in . i18n scripts indicator manifest.json Service.qml BarWidget.qml ClipIcon.qml LICENSE \
      "${catalogs[@]#"$dest/"}" scripts/record.sh "${indicator_paths[@]}"; do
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
  # Copy files atomically into real, user-owned directories (never following
  # symlinks at the destination).
  python3 -I - "$src" "$dest" "${indicator_files[@]}" <<'PY'
import glob, os, stat, sys, tempfile

src, dest = sys.argv[1:3]
indicator_files = sys.argv[3:]
uid = os.getuid()

def fail(message):
    sys.exit("Refusing to install: " + message)

def ensure_safe_dir(path):
    if os.path.lexists(path):
        st = os.lstat(path)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022:
            fail(path + " must be a real directory owned by you and writable only by you")
    else:
        os.mkdir(path, 0o755)

def copy_atomic(src_path, dst_path, file_mode):
    st_src = os.lstat(src_path)
    if not stat.S_ISREG(st_src.st_mode):
        fail(src_path + " is not a regular file")
    if os.path.lexists(dst_path):
        st_dst = os.lstat(dst_path)
        if not stat.S_ISREG(st_dst.st_mode) or st_dst.st_uid != uid or st_dst.st_mode & 0o022:
            fail(dst_path + " must be a regular file owned by you and writable only by you")
    with open(src_path, "rb") as f:
        data = f.read()
    fd, tmp = tempfile.mkstemp(prefix=".audio-clip-", dir=os.path.dirname(dst_path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, file_mode)
        os.replace(tmp, dst_path)
    except BaseException:
        os.unlink(tmp)
        raise

ensure_safe_dir(os.path.dirname(dest))
ensure_safe_dir(dest)
for sub in ("i18n", "scripts", "indicator"):
    ensure_safe_dir(os.path.join(dest, sub))

for fname in ("manifest.json", "Service.qml", "BarWidget.qml", "ClipIcon.qml", "LICENSE"):
    copy_atomic(os.path.join(src, fname), os.path.join(dest, fname), 0o644)
for path in sorted(glob.glob(os.path.join(src, "i18n", "*.json"))):
    copy_atomic(path, os.path.join(dest, "i18n", os.path.basename(path)), 0o644)
for fname in indicator_files:
    copy_atomic(os.path.join(src, "indicator", fname), os.path.join(dest, "indicator", fname), 0o644)
copy_atomic(os.path.join(src, "scripts", "record.sh"), os.path.join(dest, "scripts", "record.sh"), 0o755)
PY
fi

# A first install is a new folder the shell may not have scanned yet.
omarchy-shell shell rescanPlugins >/dev/null

if [[ $mode == indicator ]]; then
  indicator_edit apply
  echo "Added the AudioClip indicator to $clone (replacing omarchy.indicators on the bar)"
else
  # If AudioClip is already actively configured inside an enabled cloned
  # indicators widget on the bar, do not also add the standalone button (which
  # would show two icons/counters).
  active_indicator_clone="$(python3 -I -c '
import json, os, re, stat, sys
shell_json, plugins_dir = sys.argv[1:3]
try:
    config = json.load(open(shell_json))
except (OSError, ValueError):
    config = {}
layout = config.get("bar", {}).get("layout", {})
disabled = set(config.get("disabledPlugins", [])) if isinstance(config.get("disabledPlugins"), list) else set()
def entry_id(x):
    return x.get("id") if isinstance(x, dict) else x
if isinstance(layout, dict):
    for items in layout.values():
        if not isinstance(items, list):
            continue
        for e in items:
            eid = entry_id(e)
            if not isinstance(eid, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", eid) or eid in disabled:
                continue
            ind_file = os.path.join(plugins_dir, eid, "indicators", "AudioClip.qml")
            try:
                if not stat.S_ISREG(os.lstat(ind_file).st_mode):
                    continue
            except OSError:
                continue
            explicit = None
            if isinstance(e, dict):
                for key in ("items", "indicators"):
                    if isinstance(e.get(key), list) and e[key]:
                        explicit = [entry_id(x) for x in e[key]]
                        break
            if explicit is not None:
                if "AudioClip" in explicit:
                    print(eid)
                    sys.exit(0)
                continue
            qml_path = os.path.join(plugins_dir, eid, "Indicators.qml")
            try:
                text = open(qml_path, "r", encoding="utf-8").read(1024 * 1024)
            except OSError:
                continue
            m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", text)
            if m and "AudioClip" in re.findall(r"\"([A-Za-z][A-Za-z0-9_]*)\"", m.group(1)):
                print(eid)
                sys.exit(0)
' "$HOME/.config/omarchy/shell.json" "$HOME/.config/omarchy/plugins")"
  if [[ -n $active_indicator_clone ]]; then
    echo "AudioClip is already active in $active_indicator_clone; skipping standalone button placement."
    echo "Run './install.sh --indicator' to update $active_indicator_clone, or 'omarchy plugin enable omarchy.indicators' first to switch back to the standalone button."
  else
    # Placed on the bar already?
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
fi

echo "Installed $id to $dest"
