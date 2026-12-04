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
#                                    installs IPC/probe shims for Stay Awake,
#                                    Do Not Disturb, Night Light, and Remote
#                                    Session so every indicator works in the
#                                    clone.
set -euo pipefail
umask 022

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
id="io.github.mattwolfgang.audio-clip-recorder"
dest="$HOME/.config/omarchy/plugins/$id"
indicator_files=(AudioClip.qml StayAwake.qml Dnd.qml NightLight.qml RemoteSession.qml)

mode=plain
[[ ${1:-} == --indicator ]] && mode=indicator

# The --indicator edits, run first with "check" (every check and every new
# file computed, nothing written; prints shell.json's SHA-256) and then with
# "apply <expected-shell-sha>".
indicator_edit() {
  python3 -I - "$1" "$HOME/.config/omarchy/plugins/$clone" "$src/indicator" "$id" \
    "$HOME/.config/omarchy/shell.json" "${OMARCHY_PATH:-/usr/share/omarchy}" \
    "$HOME/.local/state/omarchy-audio-clip" "${2:-}" <<'PY'
import fcntl, hashlib, json, os, re, secrets, signal, stat, sys, tempfile, unicodedata

signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))

mode, cdir, indicator_dir, plugin_id, shell_json, omarchy_path, state_dir, expected_shell_sha = sys.argv[1:9]
clone_id = os.path.basename(cdir)
NAME, AFTER, SOURCE = "AudioClip", "ScreenRecording", "omarchy.indicators"
INDICATOR_FILES = ("AudioClip.qml", "StayAwake.qml", "Dnd.qml", "NightLight.qml", "RemoteSession.qml")
STOCK_DEFAULTS = [
    "PasswordlessSudo", "ScreenRecording", "RemoteSession",
    "Reminder", "NightLight", "Dnd", "StayAwake",
]
# SHA-256 digests of unmodified indicator shims shipped by earlier releases so
# upgrades from pre-hash-tracking installs keep working while user edits stay
# untouched.
KNOWN_PRIOR_SHIM_HASHES = {
    "AudioClip.qml": frozenset({
        "9312a034edb4f5e07f6032e99dc1fbab9a3d1fbf818647389900ecf5cdf81bd9",
        "f834a9ed135ec18571130e301b24550647fb27560741c7485f7a9450aa0d65fa",
    }),
    "Dnd.qml": frozenset({
        "88417537fcd1bb260737080569bfce35cd87e7943a93236d6b8e4bb5eccc150c",
        "8c5fb02429fcd28767bf555bd2d5ff4606f6074eb119b9c065a3dde0db1417ba",
    }),
    "NightLight.qml": frozenset({
        "210cb668e1211a1d3b2a4ce98e68e3ecc8f3bf87f7ef3167bdf33e2968de6e05",
        "49914011f7086f7ba86c68c47b89b52fdcfb047f74163d0d6a2211516fc4be48",
        "c16ac301bbadb7a2485c578337f2bc92792ca021ffa8d1428db4998e4c23fb97",
    }),
    "RemoteSession.qml": frozenset({
        "02aff612e6fc8dea0a101aa29d246e479cd6d0afcc789f4f24df0895488a51ae",
        "cfcdb1a90b98b093c55d9f3dfcd488f735fb41688cfad59c522dd2598ece3779",
    }),
    "StayAwake.qml": frozenset({
        "4d7a7a4013dd467b2018dd30907aeb5eaece2936d6018816febcf818fd06f2fa",
        "f0b4fcf302a531536b6b3f33b12aab02fdc368d06db7bd248260219578cf23cd",
    }),
}

uid = os.getuid()

def term_safe(value):
    out = []
    for ch in str(value):
        code = ord(ch)
        if code < 32 or code == 127 or (0x80 <= code <= 0x9F) or unicodedata.category(ch) == "Cf":
            out.append(f"\\x{code:02x}" if code < 256 else f"\\u{code:04x}")
        else:
            out.append(ch)
    return "".join(out)

def fail(message):
    sys.exit("install.sh --indicator: " + term_safe(message))

def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()

_pinned_dir_fds = {}

def open_pinned_dir(path, create=False, create_mode=0o755):
    """Walk path from '/' using O_DIRECTORY|O_NOFOLLOW dirfds, validating every
    ancestor, and cache the pinned descriptor for safe dir_fd operations."""
    norm = os.path.abspath(path)
    if norm in _pinned_dir_fds:
        return _pinned_dir_fds[norm]
    parts = [p for p in norm.split("/") if p]
    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for idx, part in enumerate(parts):
            is_last = idx == len(parts) - 1
            try:
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
            except FileNotFoundError:
                if not create:
                    fail(norm + " is missing")
                os.mkdir(part, create_mode, dir_fd=cur_fd)
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
            except OSError as exc:
                fail(norm + " is not a safe directory: " + str(exc))
            os.close(cur_fd)
            cur_fd = next_fd
            st = os.fstat(cur_fd)
            if is_last:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or (st.st_mode & 0o022):
                    fail(norm + " must be a directory owned by you and writable only by you")
            else:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid not in (0, uid):
                    fail(norm + " has an untrusted parent directory")
                if (st.st_mode & 0o022) and not (st.st_uid == 0 and (st.st_mode & stat.S_ISVTX)):
                    fail(norm + " has a parent directory writable by others")
        _pinned_dir_fds[norm] = cur_fd
        cur_fd = -1
        return _pinned_dir_fds[norm]
    finally:
        if cur_fd >= 0:
            os.close(cur_fd)

def _safe_dir_chain(path, uid, allow_symlinks=False):
    cur = os.path.dirname(os.path.abspath(path))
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

def check_owned_dir(path):
    open_pinned_dir(path, create=False)

def read_owned_file(path, limit=4 * 1024 * 1024):
    dfd = open_pinned_dir(os.path.dirname(path), create=False)
    name = os.path.basename(path)
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022:
            fail(path + " must be a regular file owned by you and writable only by you")
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(limit + 1)
    except FileNotFoundError:
        fail(path + " is missing")
    except OSError as exc:
        fail(path + " could not be read: " + str(exc))
    finally:
        if fd >= 0:
            os.close(fd)
    if len(data) > limit:
        fail(path + " is too large")
    fp = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, sha256_hex(data))
    return data, stat.S_IMODE(st.st_mode), fp

def read_source_bytes(path, limit=4 * 1024 * 1024):
    fd = -1
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            fail(path + " is not a regular file")
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(limit + 1)
    except OSError as exc:
        fail(path + " could not be read: " + str(exc))
    finally:
        if fd >= 0:
            os.close(fd)
    if len(data) > limit:
        fail(path + " is too large")
    return data

def stage_bytes(path, data, file_mode):
    dfd = open_pinned_dir(os.path.dirname(path), create=False)
    for _ in range(32):
        tmp_name = ".audio-clip-" + secrets.token_hex(8)
        fd = -1
        try:
            fd = os.open(tmp_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dfd)
        except FileExistsError:
            continue
        try:
            os.fchmod(fd, file_mode)
            with os.fdopen(fd, "wb") as f:
                fd = -1
                f.write(data)
                f.flush()
            return (dfd, tmp_name)
        except BaseException:
            if fd >= 0:
                os.close(fd)
            try:
                os.unlink(tmp_name, dir_fd=dfd)
            except OSError:
                pass
            raise
    fail("could not create temporary file in " + os.path.dirname(path))

def write_atomic_bytes(path, data, file_mode):
    dfd, tmp_name = stage_bytes(path, data, file_mode)
    try:
        os.replace(tmp_name, os.path.basename(path), src_dir_fd=dfd, dst_dir_fd=dfd)
    except BaseException:
        try:
            os.unlink(tmp_name, dir_fd=dfd)
        except OSError:
            pass
        raise

def ensure_safe_state_dir(path):
    open_pinned_dir(path, create=True, create_mode=0o700)

def load_managed_hashes():
    path = os.path.join(state_dir, "managed-indicators.json")
    if not os.path.lexists(state_dir):
        return {}
    dfd = open_pinned_dir(state_dir, create=False)
    fd = -1
    try:
        try:
            fd = os.open("managed-indicators.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
        except FileNotFoundError:
            return {}
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022:
            fail(path + " must be a regular file owned by you and writable only by you")
        with os.fdopen(fd, "rb") as f:
            fd = -1
            raw = f.read(256 * 1024 + 1)
        if len(raw) > 256 * 1024:
            fail(path + " exceeds size limit")
        parsed = json.loads(raw.decode("utf-8"))
        if not isinstance(parsed, dict):
            fail(path + " is not a JSON object")
        return parsed
    except (OSError, ValueError) as exc:
        fail(path + " could not be read or parsed: " + str(exc))
    finally:
        if fd >= 0:
            os.close(fd)

def save_managed_hashes(data):
    ensure_safe_state_dir(state_dir)
    path = os.path.join(state_dir, "managed-indicators.json")
    if os.path.lexists(path):
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022:
            fail(path + " must be a regular file owned by you and writable only by you")
    write_atomic_bytes(path, (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8"), 0o600)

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

_stock_file_cache = {}

def read_stock_file(*rel_parts):
    if rel_parts in _stock_file_cache:
        return _stock_file_cache[rel_parts]
    stock_path = os.path.join(omarchy_path, *rel_parts)
    limit = 4 * 1024 * 1024
    fd = -1
    result = None
    try:
        orig = os.path.abspath(stock_path)
        resolved = os.path.realpath(orig)
        if not _safe_dir_chain(orig, uid, allow_symlinks=True) or not _safe_dir_chain(resolved, uid, allow_symlinks=False):
            result = None
        else:
            fd = os.open(resolved, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            st = os.fstat(fd)
            if stat.S_ISREG(st.st_mode) and st.st_uid in (0, uid) and not (st.st_mode & 0o022):
                with os.fdopen(fd, "rb") as f:
                    fd = -1
                    data = f.read(limit + 1)
                if len(data) <= limit:
                    result = data
    except OSError:
        result = None
    finally:
        if fd >= 0:
            os.close(fd)
    _stock_file_cache[rel_parts] = result
    return result

def read_stock_indicators_qml():
    raw = read_stock_file("shell", "plugins", "bar", "widgets", "Indicators.qml")
    if raw is None:
        return None
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return None

def stock_defaults():
    stock_qml_text = read_stock_indicators_qml()
    if stock_qml_text:
        m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", stock_qml_text)
        if m:
            found = re.findall(r'"([A-Za-z][A-Za-z0-9_]*)"', m.group(1))
            if found:
                return found
    return list(STOCK_DEFAULTS)

lock_fd = -1
if mode == "apply":
    ensure_safe_state_dir(state_dir)
    lock_path = os.path.join(state_dir, "install.lock")
    if os.path.lexists(lock_path):
        st_lock = os.lstat(lock_path)
        if not stat.S_ISREG(st_lock.st_mode) or st_lock.st_uid != uid or st_lock.st_mode & 0o022:
            fail(lock_path + " must be a regular file owned by you and writable only by you")
    lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    fcntl.flock(lock_fd, fcntl.LOCK_EX)

check_owned_dir(cdir)
check_owned_dir(os.path.join(cdir, "indicators"))
check_owned_dir(os.path.dirname(shell_json))
qml_path = os.path.join(cdir, "Indicators.qml")
manifest_path = os.path.join(cdir, "manifest.json")

managed_all = load_managed_hashes()
managed_clone = managed_all.get(clone_id) if isinstance(managed_all.get(clone_id), dict) else {}

indicator_plan = []
new_managed_clone = dict(managed_clone)
preserved_custom = []
for fname in INDICATOR_FILES:
    src_bytes = read_source_bytes(os.path.join(indicator_dir, fname))
    src_sha = sha256_hex(src_bytes)
    target = os.path.join(cdir, "indicators", fname)
    if not os.path.lexists(target):
        indicator_plan.append({
            "path": target,
            "data": src_bytes,
            "mode": 0o644,
            "existed": False,
            "orig_bytes": None,
            "orig_mode": None,
            "orig_fp": None,
        })
        new_managed_clone[fname] = src_sha
        continue
    orig_bytes, orig_mode, orig_fp = read_owned_file(target)
    if orig_bytes == src_bytes:
        new_managed_clone[fname] = src_sha
        continue
    orig_sha = orig_fp[4]
    stock_bytes = None if fname == "AudioClip.qml" else read_stock_file("shell", "plugins", "bar", "indicators", fname)
    is_known_shim = (
        orig_sha == managed_clone.get(fname)
        or orig_sha in KNOWN_PRIOR_SHIM_HASHES.get(fname, ())
    )
    is_unmodified_stock = stock_bytes is not None and orig_bytes == stock_bytes
    if is_known_shim or is_unmodified_stock:
        indicator_plan.append({
            "path": target,
            "data": src_bytes,
            "mode": orig_mode,
            "existed": True,
            "orig_bytes": orig_bytes,
            "orig_mode": orig_mode,
            "orig_fp": orig_fp,
        })
        new_managed_clone[fname] = src_sha
    else:
        preserved_custom.append(fname)

# The clone replaces omarchy.indicators on the bar so every indicator shares
# one hover-reveal group. Insert AudioClip right after ScreenRecording in
# defaultIndicatorEntries (restoring the stock entries if an older install.sh
# stripped the clone down to AudioClip alone), and keep the IPC target as
# omarchy.indicators so system scripts (screen recording, DND, sudo, reminders)
# keep refreshing this widget.
qml_orig_bytes, qml_mode, qml_fp = read_owned_file(qml_path)
try:
    qml = qml_orig_bytes.decode("utf-8")
except UnicodeDecodeError:
    fail(qml_path + " is not valid UTF-8")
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
manifest_orig_bytes, manifest_mode, manifest_fp = read_owned_file(manifest_path)
try:
    manifest = json.loads(manifest_orig_bytes.decode("utf-8"))
except (UnicodeDecodeError, ValueError) as exc:
    fail(manifest_path + " is not valid JSON: " + str(exc))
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
shell_orig_bytes, shell_mode, shell_fp = read_owned_file(shell_json)
if mode == "apply" and expected_shell_sha and shell_fp[4] != expected_shell_sha:
    fail(shell_json + " changed concurrently during installation; re-run ./install.sh --indicator")
try:
    config = json.loads(shell_orig_bytes.decode("utf-8"))
except (UnicodeDecodeError, ValueError) as exc:
    fail(shell_json + " is not valid JSON: " + str(exc))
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
disabled_plugins = config.get("disabledPlugins")
if isinstance(disabled_plugins, list) and plugin_id in disabled_plugins:
    config["disabledPlugins"] = [p for p in disabled_plugins if p != plugin_id]

if mode == "check":
    print(shell_fp[4])
    sys.exit(0)

plan = list(indicator_plan)
qml_new_bytes = qml.encode("utf-8")
if qml_new_bytes != qml_orig_bytes:
    plan.append({
        "path": qml_path,
        "data": qml_new_bytes,
        "mode": qml_mode,
        "existed": True,
        "orig_bytes": qml_orig_bytes,
        "orig_mode": qml_mode,
        "orig_fp": qml_fp,
    })
manifest_new_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
if manifest_new_bytes != manifest_orig_bytes:
    plan.append({
        "path": manifest_path,
        "data": manifest_new_bytes,
        "mode": manifest_mode,
        "existed": True,
        "orig_bytes": manifest_orig_bytes,
        "orig_mode": manifest_mode,
        "orig_fp": manifest_fp,
    })
shell_new_bytes = (json.dumps(config, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
if shell_new_bytes != shell_orig_bytes:
    plan.append({
        "path": shell_json,
        "data": shell_new_bytes,
        "mode": shell_mode,
        "existed": True,
        "orig_bytes": shell_orig_bytes,
        "orig_mode": shell_mode,
        "orig_fp": shell_fp,
    })

def verify_unchanged(entry):
    path = entry["path"]
    dfd = open_pinned_dir(os.path.dirname(path), create=False)
    name = os.path.basename(path)
    if not entry["existed"]:
        try:
            os.lstat(name, dir_fd=dfd)
        except FileNotFoundError:
            return
        raise RuntimeError(path + " appeared concurrently during installation")
    _, _, cur_fp = read_owned_file(path)
    if cur_fp != entry["orig_fp"]:
        raise RuntimeError(path + " changed concurrently during installation")

def rollback(applied_entries):
    errors = []
    for entry in reversed(applied_entries):
        try:
            dfd = open_pinned_dir(os.path.dirname(entry["path"]), create=False)
            name = os.path.basename(entry["path"])
            expected_fp = entry.get("installed_fp")
            expected_sha = entry.get("installed_sha")
            if expected_fp is not None or expected_sha is not None:
                try:
                    cur_data, _, cur_fp = read_owned_file(entry["path"])
                except SystemExit as exc:
                    errors.append(f"preserving {entry['path']} after concurrent change ({exc})")
                    continue
                if expected_fp is not None:
                    if cur_fp != expected_fp:
                        errors.append(f"preserving {entry['path']} (modified concurrently after write)")
                        continue
                elif sha256_hex(cur_data) != expected_sha:
                    errors.append(f"preserving {entry['path']} (modified concurrently after write)")
                    continue
            if entry["existed"]:
                write_atomic_bytes(entry["path"], entry["orig_bytes"], entry["orig_mode"])
            else:
                try:
                    os.unlink(name, dir_fd=dfd)
                except FileNotFoundError:
                    pass
        except BaseException as exc:
            errors.append(f"{entry['path']}: {exc}")
    return errors

staged = []
applied = []
try:
    for entry in plan:
        entry["tmp"] = stage_bytes(entry["path"], entry["data"], entry["mode"])
        staged.append(entry)
    for entry in plan:
        verify_unchanged(entry)
    if shell_new_bytes == shell_orig_bytes:
        _, _, cur_shell_fp = read_owned_file(shell_json)
        if cur_shell_fp != shell_fp:
            raise RuntimeError(shell_json + " changed concurrently during installation")
    for entry in plan:
        verify_unchanged(entry)
        entry["installed_sha"] = sha256_hex(entry["data"])
        dfd, tmp_name = entry["tmp"]
        target_name = os.path.basename(entry["path"])
        os.replace(tmp_name, target_name, src_dir_fd=dfd, dst_dir_fd=dfd)
        entry["tmp"] = None
        applied.append(entry)
        st_new = os.lstat(target_name, dir_fd=dfd)
        entry["installed_fp"] = (st_new.st_dev, st_new.st_ino, st_new.st_size, st_new.st_mtime_ns, entry["installed_sha"])
    managed_all[clone_id] = new_managed_clone
    save_managed_hashes(managed_all)
except BaseException as exc:
    for entry in staged:
        tmp = entry.get("tmp")
        if tmp:
            t_dfd, t_name = tmp
            try:
                os.unlink(t_name, dir_fd=t_dfd)
            except OSError:
                pass
    rb_errors = rollback(applied)
    msg = str(exc)
    if msg.startswith("install.sh --indicator: "):
        msg = msg[len("install.sh --indicator: "):]
    if rb_errors:
        fail(f"{msg} (rollback errors: {'; '.join(rb_errors)})")
    fail(msg)
finally:
    if lock_fd >= 0:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        finally:
            os.close(lock_fd)
    for _dfd in _pinned_dir_fds.values():
        try:
            os.close(_dfd)
        except OSError:
            pass

for fname in preserved_custom:
    print("install.sh --indicator: preserving customized indicators/" + fname, file=sys.stderr)
PY
}

safe_print() {
  python3 -I -c '
import sys, unicodedata
def term_safe(v):
    return "".join(f"\\x{ord(c):02x}" if ord(c) < 32 or ord(c) == 127 or 0x80 <= ord(c) <= 0x9F else (f"\\u{ord(c):04x}" if unicodedata.category(c) == "Cf" else c) for c in str(v))
print(" ".join(term_safe(a) for a in sys.argv[1:]))
' "$@"
}

timeout -k 1 30 omarchy plugin validate "$src"

# The shell runs whatever is here, so only ever into a real directory.
if [[ -L $dest || ( -e $dest && ! -d $dest ) ]]; then
  safe_print "Refusing to install:" "$dest" "is not a plain directory" >&2
  exit 1
fi

if [[ $mode == indicator ]]; then
  clone="$(timeout -k 1 30 omarchy plugin list --json | python3 -I -c '
import json, sys
ids = [p["id"] for p in json.load(sys.stdin) if p.get("clonedFrom") == "omarchy.indicators" and p.get("enabled")]
print(ids[0] if len(ids) == 1 else "")
')"
  if [[ ! $clone =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "Need exactly one enabled clone of omarchy.indicators: run 'omarchy plugin clone omarchy.indicators' first" >&2
    exit 1
  fi
  shell_sha="$(indicator_edit check)"
fi

dest_backup=""
install_succeeded=0
rollback_dest() {
  if [[ -n $dest_backup && -f "$dest_backup/manifest.json" ]]; then
    python3 -I - "$dest_backup/manifest.json" <<'PY'
import hashlib, json, os, secrets, stat, sys, unicodedata
uid = os.getuid()
def term_safe(v):
    return "".join(f"\\x{ord(c):02x}" if ord(c) < 32 or ord(c) == 127 or 0x80 <= ord(c) <= 0x9F else (f"\\u{ord(c):04x}" if unicodedata.category(c) == "Cf" else c) for c in str(v))
def pin_dir(path):
    parts = [p for p in os.path.abspath(path).split("/") if p]
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for i, part in enumerate(parts):
            nfd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)
            os.close(fd); fd = nfd
            st = os.fstat(fd)
            if i == len(parts) - 1:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or (st.st_mode & 0o022):
                    raise OSError("untrusted dir")
            else:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid not in (0, uid):
                    raise OSError("untrusted ancestor")
                if (st.st_mode & 0o022) and not (st.st_uid == 0 and (st.st_mode & stat.S_ISVTX)):
                    raise OSError("writable ancestor")
        out = fd; fd = -1; return out
    finally:
        if fd >= 0: os.close(fd)

m = json.load(open(sys.argv[1], encoding="utf-8"))
errors = []
for entry in reversed(m.get("files", [])):
    dst = entry["dst"]
    dfd = -1
    try:
        dfd = pin_dir(os.path.dirname(dst))
        name = os.path.basename(dst)
        try:
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
        except FileNotFoundError:
            if not entry["existed"]:
                continue
            raise
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:
                errors.append(f"skipping {dst} (unexpected file type/owner)")
                continue
            with os.fdopen(fd, "rb") as f:
                fd = -1
                cur = f.read(4 * 1024 * 1024 + 1)
        finally:
            if fd >= 0: os.close(fd)
        cur_sha = hashlib.sha256(cur).hexdigest()
        if entry["existed"] and entry.get("orig_sha") and cur_sha == entry["orig_sha"]:
            continue
        if cur_sha != entry["sha"]:
            errors.append(f"preserving {dst} (modified concurrently)")
            continue
        if entry["existed"] and entry.get("backup"):
            orig = open(entry["backup"], "rb").read()
            tmp = ".audio-clip-rb-" + secrets.token_hex(8)
            tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dfd)
            try:
                os.fchmod(tfd, entry["orig_mode"])
                with os.fdopen(tfd, "wb") as f:
                    tfd = -1
                    f.write(orig)
                    f.flush()
                os.replace(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd)
            except BaseException:
                if tfd >= 0: os.close(tfd)
                try: os.unlink(tmp, dir_fd=dfd)
                except OSError: pass
                raise
        else:
            os.unlink(name, dir_fd=dfd)
    except OSError as exc:
        errors.append(f"{dst}: {exc}")
    finally:
        if dfd >= 0: os.close(dfd)
for d in reversed(m.get("created_dirs", [])):
    try:
        os.rmdir(d)
    except OSError:
        pass
if errors:
    print("install.sh rollback warnings: " + term_safe("; ".join(errors)), file=sys.stderr)
    sys.exit(1)
PY
  fi
}

cleanup_on_exit() {
  local rc=$?
  if (( install_succeeded == 0 )) && [[ -n $dest_backup && -f "$dest_backup/manifest.json" ]]; then
    if rollback_dest; then
      rm -rf "$dest_backup"
    else
      safe_print "install.sh: rollback was incomplete; backups retained at" "$dest_backup" >&2
    fi
  elif [[ -n $dest_backup && -d $dest_backup ]]; then
    rm -rf "$dest_backup"
  fi
  return "$rc"
}
trap cleanup_on_exit EXIT

# Run from a checkout that is itself the installed folder (cloned straight
# into the plugins directory), there is nothing to copy; just make sure every
# runtime file and its ancestor chain are real, owned, and writable only by you.
if [[ $src -ef $dest ]]; then
  python3 -I - "$dest" "${indicator_files[@]}" <<'PY'
import glob, os, stat, sys, unicodedata

dest = os.path.abspath(sys.argv[1])
indicator_files = sys.argv[2:]
uid = os.getuid()

def term_safe(v):
    return "".join(f"\\x{ord(c):02x}" if ord(c) < 32 or ord(c) == 127 or 0x80 <= ord(c) <= 0x9F else (f"\\u{ord(c):04x}" if unicodedata.category(c) == "Cf" else c) for c in str(v))

def fail(msg):
    sys.exit("Refusing to install: " + term_safe(msg))

def check_ancestors(path):
    cur = os.path.dirname(path)
    while True:
        st = os.lstat(cur)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid not in (0, uid):
            fail(cur + " must be a real trusted directory")
        if (st.st_mode & 0o022) and not (st.st_uid == 0 and (st.st_mode & stat.S_ISVTX)):
            fail(cur + " must not be writable by others")
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent

check_ancestors(dest)
for rel in (".", "i18n", "scripts", "indicator"):
    p = os.path.join(dest, rel) if rel != "." else dest
    st = os.lstat(p)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022:
        fail(p + " must be a directory owned by you and writable only by you")

catalogs = sorted(glob.glob(os.path.join(dest, "i18n", "*.json")))
required = [
    os.path.join(dest, f) for f in ("manifest.json", "Service.qml", "BarWidget.qml", "ClipIcon.qml", "LICENSE")
] + catalogs + [os.path.join(dest, "scripts", "record.sh")] + [
    os.path.join(dest, "indicator", f) for f in indicator_files
]
for p in required:
    try:
        st = os.lstat(p)
    except OSError:
        fail(p + " is missing")
    if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o022 or not os.access(p, os.R_OK):
        fail(p + " must be a regular file owned by you and writable only by you")
PY
else
  dest_backup="$(mktemp -d)"
  chmod 0700 "$dest_backup"
  # Copy files transactionally into real, ancestor-verified user-owned
  # directories (never following symlinks at the destination).
  python3 -I - "$src" "$dest" "$dest_backup" "${indicator_files[@]}" <<'PY'
import glob, hashlib, json, os, secrets, signal, stat, sys, unicodedata

signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))

src, dest, backup_dir = sys.argv[1:4]
indicator_files = sys.argv[4:]
uid = os.getuid()
LIMIT = 4 * 1024 * 1024

def term_safe(v):
    return "".join(f"\\x{ord(c):02x}" if ord(c) < 32 or ord(c) == 127 or 0x80 <= ord(c) <= 0x9F else (f"\\u{ord(c):04x}" if unicodedata.category(c) == "Cf" else c) for c in str(v))

def fail(message):
    sys.exit("Refusing to install: " + term_safe(message))

pinned = {}
created_dirs = []

def pin_dir(path, create=False):
    norm = os.path.abspath(path)
    if norm in pinned:
        return pinned[norm]
    parts = [p for p in norm.split("/") if p]
    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    cur_path = ""
    try:
        for idx, part in enumerate(parts):
            cur_path = cur_path + "/" + part
            is_last = idx == len(parts) - 1
            try:
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
            except FileNotFoundError:
                if not create:
                    fail(cur_path + " is missing")
                os.mkdir(part, 0o755, dir_fd=cur_fd)
                created_dirs.append(cur_path)
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
            except OSError as exc:
                fail(cur_path + " is not a safe directory: " + str(exc))
            os.close(cur_fd)
            cur_fd = next_fd
            st = os.fstat(cur_fd)
            if is_last:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or (st.st_mode & 0o022):
                    fail(cur_path + " must be a real directory owned by you and writable only by you")
            else:
                if not stat.S_ISDIR(st.st_mode) or st.st_uid not in (0, uid):
                    fail(cur_path + " must be a real trusted directory")
                if (st.st_mode & 0o022) and not (st.st_uid == 0 and (st.st_mode & stat.S_ISVTX)):
                    fail(cur_path + " must not be writable by others")
        pinned[norm] = cur_fd
        cur_fd = -1
        return pinned[norm]
    finally:
        if cur_fd >= 0:
            os.close(cur_fd)

def read_bounded_regular(path, dir_fd=None, require_owned=False):
    fd = -1
    try:
        if dir_fd is not None:
            fd = os.open(os.path.basename(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dir_fd)
        else:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            fail(path + " is not a regular file")
        if require_owned and (st.st_uid != uid or st.st_mode & 0o022):
            fail(path + " must be a regular file owned by you and writable only by you")
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(LIMIT + 1)
    except OSError as exc:
        fail(path + " could not be read: " + str(exc))
    finally:
        if fd >= 0:
            os.close(fd)
    if len(data) > LIMIT:
        fail(path + " exceeds size limit")
    fp = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, hashlib.sha256(data).hexdigest())
    return data, stat.S_IMODE(st.st_mode), fp

try:
    pin_dir(os.path.dirname(os.path.abspath(dest)), create=True)
    pin_dir(dest, create=True)
    for sub in ("i18n", "scripts", "indicator"):
        pin_dir(os.path.join(dest, sub), create=True)

    copy_specs = [
        (os.path.join(src, fname), os.path.join(dest, fname), 0o644)
        for fname in ("manifest.json", "Service.qml", "BarWidget.qml", "ClipIcon.qml", "LICENSE")
    ] + [
        (path, os.path.join(dest, "i18n", os.path.basename(path)), 0o644)
        for path in sorted(glob.glob(os.path.join(src, "i18n", "*.json")))
    ] + [
        (os.path.join(src, "indicator", fname), os.path.join(dest, "indicator", fname), 0o644)
        for fname in indicator_files
    ] + [
        (os.path.join(src, "scripts", "record.sh"), os.path.join(dest, "scripts", "record.sh"), 0o755)
    ]

    plan = []
    for src_path, dst_path, file_mode in copy_specs:
        data, _, _ = read_bounded_regular(src_path, require_owned=False)
        dfd = pin_dir(os.path.dirname(dst_path), create=False)
        name = os.path.basename(dst_path)
        existed = True
        try:
            os.lstat(name, dir_fd=dfd)
        except FileNotFoundError:
            existed = False
        orig_data, orig_mode, orig_fp = (None, None, None)
        target_mode = file_mode
        if existed:
            orig_data, orig_mode, orig_fp = read_bounded_regular(dst_path, dir_fd=dfd, require_owned=True)
            # Preserve existing restrictive user permissions while ensuring
            # executable scripts remain runnable by the owner.
            target_mode = (orig_mode | (0o100 if (file_mode & 0o100) else 0)) & ~0o022
        plan.append({
            "dst": dst_path,
            "dfd": dfd,
            "name": name,
            "data": data,
            "mode": target_mode,
            "existed": existed,
            "orig_data": orig_data,
            "orig_mode": orig_mode,
            "orig_fp": orig_fp,
            "sha": hashlib.sha256(data).hexdigest(),
            "tmp": None,
        })

    applied = []
    try:
        for idx, entry in enumerate(plan):
            tmp = ".audio-clip-" + secrets.token_hex(8)
            tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=entry["dfd"])
            try:
                os.fchmod(tfd, entry["mode"])
                with os.fdopen(tfd, "wb") as f:
                    tfd = -1
                    f.write(entry["data"])
                    f.flush()
            except BaseException:
                if tfd >= 0: os.close(tfd)
                try: os.unlink(tmp, dir_fd=entry["dfd"])
                except OSError: pass
                raise
            entry["tmp"] = tmp
            if entry["existed"]:
                bk = os.path.join(backup_dir, f"{idx}.bak")
                with open(bk, "wb") as f:
                    f.write(entry["orig_data"])
                entry["backup"] = bk
        # Write rollback manifest BEFORE the first os.replace so even an abrupt
        # interruption mid-copy leaves the EXIT trap able to roll back applied
        # files (rollback verifies SHA match, so unapplied entries are skipped).
        manifest = {
            "created_dirs": created_dirs,
            "files": [
                {"dst": e["dst"], "existed": e["existed"], "orig_mode": e["orig_mode"],
                 "orig_sha": e["orig_fp"][4] if e["orig_fp"] else None,
                 "backup": e.get("backup"), "sha": e["sha"]}
                for e in plan
            ],
        }
        with open(os.path.join(backup_dir, "manifest.json"), "w", encoding="utf-8") as f:
            json.dump(manifest, f)
            f.flush()
        for entry in plan:
            if entry["existed"]:
                _, _, cur_fp = read_bounded_regular(entry["dst"], dir_fd=entry["dfd"], require_owned=True)
                if cur_fp != entry["orig_fp"]:
                    fail(entry["dst"] + " changed concurrently during installation")
            else:
                try:
                    os.lstat(entry["name"], dir_fd=entry["dfd"])
                    fail(entry["dst"] + " appeared concurrently during installation")
                except FileNotFoundError:
                    pass
            os.replace(entry["tmp"], entry["name"], src_dir_fd=entry["dfd"], dst_dir_fd=entry["dfd"])
            entry["tmp"] = None
            applied.append(entry)
    except BaseException:
        for entry in plan:
            if entry["tmp"]:
                try: os.unlink(entry["tmp"], dir_fd=entry["dfd"])
                except OSError: pass
        inner_ok = True
        for entry in reversed(applied):
            try:
                cur_data, _, _ = read_bounded_regular(entry["dst"], dir_fd=entry["dfd"], require_owned=True)
                if hashlib.sha256(cur_data).hexdigest() != entry["sha"]:
                    inner_ok = False
                    continue
                if entry["existed"]:
                    tmp = ".audio-clip-rb-" + secrets.token_hex(8)
                    tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=entry["dfd"])
                    try:
                        os.fchmod(tfd, entry["orig_mode"])
                        with os.fdopen(tfd, "wb") as f:
                            tfd = -1
                            f.write(entry["orig_data"])
                            f.flush()
                        os.replace(tmp, entry["name"], src_dir_fd=entry["dfd"], dst_dir_fd=entry["dfd"])
                    except BaseException:
                        if tfd >= 0: os.close(tfd)
                        try: os.unlink(tmp, dir_fd=entry["dfd"])
                        except OSError: pass
                        inner_ok = False
                else:
                    os.unlink(entry["name"], dir_fd=entry["dfd"])
            except (OSError, SystemExit):
                inner_ok = False
        if inner_ok:
            for d in reversed(created_dirs):
                try: os.rmdir(d)
                except OSError: pass
            try: os.unlink(os.path.join(backup_dir, "manifest.json"))
            except OSError: pass
        raise
finally:
    for dfd in pinned.values():
        try: os.close(dfd)
        except OSError: pass
PY
fi

# A first install is a new folder the shell may not have scanned yet.
timeout -k 1 30 omarchy-shell shell rescanPlugins >/dev/null

if [[ $mode == indicator ]]; then
  indicator_edit apply "$shell_sha"
  echo "Added the AudioClip indicator to $clone (replacing omarchy.indicators on the bar)"
else
  # If AudioClip is already actively configured inside an enabled cloned
  # indicators widget on the bar, do not also add the standalone button (which
  # would show two icons/counters).
  active_indicator_clone="$(python3 -I -c '
import json, os, re, stat, sys
shell_json, plugins_dir = sys.argv[1:3]
def read_reg(path, limit=4 * 1024 * 1024):
    fd = -1
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(limit + 1)
        return data if len(data) <= limit else None
    except OSError:
        return None
    finally:
        if fd >= 0:
            os.close(fd)
if os.path.lexists(shell_json):
    raw = read_reg(shell_json)
    if raw is None:
        sys.exit("Refusing to install: shell.json could not be read safely")
    try:
        config = json.loads(raw)
    except ValueError:
        sys.exit("Refusing to install: shell.json is not valid JSON")
    if not isinstance(config, dict):
        sys.exit("Refusing to install: shell.json is not a JSON object")
else:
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
            qml_raw = read_reg(os.path.join(plugins_dir, eid, "Indicators.qml"), 1024 * 1024)
            if qml_raw is None:
                continue
            text = qml_raw.decode("utf-8", errors="replace")
            m = re.search(r"defaultIndicatorEntries: \[([^\]]*)\]", text)
            if m and "AudioClip" in re.findall(r"\"([A-Za-z][A-Za-z0-9_]*)\"", m.group(1)):
                print(eid)
                sys.exit(0)
' "$HOME/.config/omarchy/shell.json" "$HOME/.config/omarchy/plugins")"
  if [[ -n $active_indicator_clone ]]; then
    echo "AudioClip is already active in $active_indicator_clone; skipping standalone button placement."
    echo "Run './install.sh --indicator' to update $active_indicator_clone, or 'omarchy plugin enable omarchy.indicators' first to switch back to the standalone button."
  else
    # Placed on the bar already? Also check whether omarchy.indicators is on
    # the bar from the same bounded O_NOFOLLOW snapshot.
    bar_state="$(python3 -I -c '
import json, os, stat, sys
fd = -1
if os.path.lexists(sys.argv[2]):
    try:
        fd = os.open(sys.argv[2], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            sys.exit("Refusing to install: shell.json is not a regular file")
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(4 * 1024 * 1024 + 1)
        if len(data) > 4 * 1024 * 1024:
            sys.exit("Refusing to install: shell.json exceeds size limit")
        parsed = json.loads(data)
        if not isinstance(parsed, dict):
            sys.exit("Refusing to install: shell.json is not a JSON object")
        layout = parsed.get("bar", {}).get("layout", {})
    except (OSError, ValueError) as exc:
        sys.exit("Refusing to install: shell.json could not be read: " + str(exc))
    finally:
        if fd >= 0:
            os.close(fd)
else:
    layout = {}
def has_id(target):
    return any((isinstance(e, dict) and e.get("id") == target) or e == target
               for items in layout.values() if isinstance(items, list) for e in items)
print("1" if has_id(sys.argv[1]) else "0", "1" if has_id("omarchy.indicators") else "0")
' "$id" "$HOME/.config/omarchy/shell.json")"
    read -r placed has_indicators <<<"$bar_state"
    if [[ $placed != 1 ]]; then
      if (($#)); then
        timeout -k 1 30 omarchy plugin enable "$id" "$@" || timeout -k 1 30 omarchy bar put "$id" "$@"
        install_succeeded=1
      else
        timeout -k 1 30 omarchy plugin enable "$id" --section centerBegin || timeout -k 1 30 omarchy bar put "$id" --section centerBegin
        install_succeeded=1
        if [[ $has_indicators == 1 ]]; then
          timeout -k 1 30 omarchy bar move "$id" --after omarchy.indicators || \
            echo "Warning: could not reposition $id next to omarchy.indicators; plugin is still enabled." >&2
        fi
      fi
    fi
  fi
fi

install_succeeded=1
safe_print "Installed" "$id" "to" "$dest"
