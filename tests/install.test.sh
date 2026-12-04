#!/usr/bin/env bash
# Regression tests for install.sh --indicator against a temporary HOME and
# fake omarchy/omarchy-shell commands.
set -euo pipefail
umask 022

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail=0
pass() { printf 'ok   %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

setup_env() {
  local case_dir="$1"
  mkdir -p "$case_dir/bin" \
           "$case_dir/home/.config/omarchy/plugins/user.indicators/indicators" \
           "$case_dir/omarchy/shell/plugins/bar/widgets"

  cat >"$case_dir/bin/omarchy" <<'SH'
#!/usr/bin/env bash
if [[ $1 == plugin && $2 == validate ]]; then
  exit 0
fi
if [[ $1 == plugin && $2 == list && $3 == --json ]]; then
  printf '[{"id":"user.indicators","clonedFrom":"omarchy.indicators","enabled":true}]\n'
  exit 0
fi
exit 0
SH
  chmod 0755 "$case_dir/bin/omarchy"

  cat >"$case_dir/bin/omarchy-shell" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod 0755 "$case_dir/bin/omarchy-shell"

  cat >"$case_dir/omarchy/shell/plugins/bar/widgets/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "RemoteSession", "Reminder", "NightLight", "Dnd", "StayAwake" ]
  property bool hoverRevealHeld: false
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || inTraySection || hoverRevealHeld
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
  Loader { source: Qt.resolvedUrl("../indicators/" + indicatorSlot.indicatorId + ".qml") }
}
QML

  cat >"$case_dir/home/.config/omarchy/plugins/user.indicators/manifest.json" <<'JSON'
{
  "id": "user.indicators",
  "barWidget": {
    "schema": [
      {
        "key": "items",
        "options": [
          { "value": "PasswordlessSudo", "label": "Passwordless sudo" },
          { "value": "ScreenRecording", "label": "Screen recording" }
        ]
      }
    ]
  },
  "omarchy": { "clonedFrom": "omarchy.indicators" }
}
JSON

  cat >"$case_dir/home/.config/omarchy/shell.json" <<'JSON'
{
  "bar": {
    "layout": {
      "centerBegin": [
        { "id": "user.indicators" }
      ],
      "centerEnd": [
        { "id": "io.github.mattwolfgang.audio-clip-recorder" }
      ]
    }
  },
  "plugins": []
}
JSON
}

write_legacy_clone_qml() {
  cat >"$1" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool alwaysShowIndicators: setting("alwaysShow", false) === true
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || indicatorAreaHovered || indicatorItemHovered || (bar && bar.centerSectionRevealHeld === true && bar.centerHoverRevealSuppressed !== true)

  function customHandler() { return "keep-me" }

  function setIndicatorAreaHovered(hovered) {
    indicatorAreaHovered = hovered
    if (hovered) indicatorHideTimer.stop()
    else indicatorHideTimer.restart()
  }

  function setIndicatorItemHovered(hovered) {
    if (hovered) {
      indicatorItemHovered = true
      indicatorHideTimer.stop()
    } else {
      indicatorHideTimer.restart()
    }
  }

  ShellIpc { target: "user.indicators" }

  Timer {
    id: indicatorHideTimer
    interval: 120
    onTriggered: {
      if (!root.indicatorAreaHovered)
        root.indicatorItemHovered = false
    }
  }

  Loader {
    id: orientationLoader
    sourceComponent: root.vertical ? verticalIndicatorsTree : horizontalIndicatorsTree
  }

  Component {
    id: horizontalIndicatorsTree

    Item {
      implicitWidth: activeHorizontalBlock.implicitWidth + inactiveHorizontalArea.implicitWidth
      implicitHeight: Math.max(activeHorizontalBlock.implicitHeight, inactiveHorizontalArea.implicitHeight)
      width: implicitWidth
      height: implicitHeight

      HoverHandler {
        onHoveredChanged: root.setIndicatorAreaHovered(hovered)
      }

      Item {
        id: inactiveHorizontalArea
        IndicatorBlock {
          id: inactiveHorizontalBlock
          horizontal: true
          reportActiveState: !root.vertical
        }

        HoverHandler {
          onHoveredChanged: root.setIndicatorAreaHovered(hovered)
        }
      }
    }
  }

  Component {
    id: verticalIndicatorsTree

    Item {
      implicitWidth: Math.max(activeVerticalBlock.implicitWidth, inactiveVerticalArea.implicitWidth)
      implicitHeight: activeVerticalBlock.implicitHeight + inactiveVerticalArea.implicitHeight
      width: implicitWidth
      height: implicitHeight

      HoverHandler {
        onHoveredChanged: root.setIndicatorAreaHovered(hovered)
      }

      Item {
        id: inactiveVerticalArea
        IndicatorBlock {
          id: inactiveVerticalBlock
          horizontal: false
          reportActiveState: root.vertical
        }

        HoverHandler {
          onHoveredChanged: root.setIndicatorAreaHovered(hovered)
        }
      }
    }
  }

  HoverHandler {
    onHoveredChanged: root.setIndicatorAreaHovered(hovered)
  }

  component ActiveIndicatorBlock: Item {}

  component CustomBox: Item {
    HoverHandler {
      onHoveredChanged: root.setIndicatorAreaHovered(hovered)
    }
  }

  Loader {
    source: Qt.resolvedUrl("indicators/" + indicatorSlot.indicatorId + ".qml")
  }
}
QML
}

# 1. Legacy clone using removed bar.centerSectionRevealHeld (even with a custom
#    handler) receives the targeted hover-reveal migration, preserves custom
#    code and the clone's indicators/ loader path, inserts AudioClip after
#    ScreenRecording, and removes the standalone centerEnd entry.
c1="$work/case1"
setup_env "$c1"
write_legacy_clone_qml "$c1/home/.config/omarchy/plugins/user.indicators/Indicators.qml"

HOME="$c1/home" OMARCHY_PATH="$c1/omarchy" PATH="$c1/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null

qml1="$c1/home/.config/omarchy/plugins/user.indicators/Indicators.qml"
if grep -q 'objectName: "hiddenBlockZone"' "$qml1" && ! grep -q 'centerSectionRevealHeld' "$qml1"; then
  pass "legacy Indicators.qml migrated to hiddenBlockZone"
else
  bad "legacy Indicators.qml was not migrated to hiddenBlockZone"
fi

if grep -q 'function customHandler() { return "keep-me" }' "$qml1"; then
  pass "legacy Indicators.qml migration preserves custom handler"
else
  bad "legacy Indicators.qml migration dropped custom handler"
fi

if python3 -I - "$qml1" <<'PY'
import sys
text = open(sys.argv[1]).read()
idx = text.index("component CustomBox: Item")
assert "onHoveredChanged: root.setIndicatorAreaHovered(hovered)" in text[idx:]
PY
then
  pass "legacy Indicators.qml migration preserves identical HoverHandler in custom component"
else
  bad "legacy Indicators.qml migration removed HoverHandler from custom component"
fi

if grep -q 'Qt.resolvedUrl("indicators/"' "$qml1" && ! grep -q '\.\./indicators/' "$qml1" && [[ -f "$c1/home/.config/omarchy/plugins/user.indicators/indicators/AudioClip.qml" ]]; then
  pass "clone loader path resolves to installed indicators/AudioClip.qml"
else
  bad "clone loader path broken or AudioClip.qml missing"
fi

if grep -q 'defaultIndicatorEntries: \[ "PasswordlessSudo", "ScreenRecording", "AudioClip", "StayAwake" \]' "$qml1"; then
  pass "existing indicator entries preserved with AudioClip after ScreenRecording"
else
  bad "defaultIndicatorEntries not preserved as expected: $(grep defaultIndicatorEntries "$qml1")"
fi

if grep -q 'target: "omarchy.indicators"' "$qml1"; then
  pass "IPC target set to omarchy.indicators"
else
  bad "IPC target not set to omarchy.indicators"
fi

shell1="$c1/home/.config/omarchy/shell.json"
if python3 -I - "$shell1" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
layout = cfg["bar"]["layout"]
assert layout["centerBegin"] == [{"id": "user.indicators"}], layout["centerBegin"]
assert layout["centerEnd"] == [], layout["centerEnd"]
assert {"id": "io.github.mattwolfgang.audio-clip-recorder"} in cfg["plugins"], cfg["plugins"]
PY
then
  pass "standalone centerEnd button removed and top-level plugin entry kept"
else
  bad "shell.json layout or plugins unexpected"
fi

# 2. Up-to-date clone with a custom handler and a comment mentioning
#    centerSectionRevealHeld keeps its custom edits (and is not migrated).
c2="$work/case2"
setup_env "$c2"
cat >"$c2/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  // custom user comment mentioning centerSectionRevealHeld
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || hoverRevealHeld
  function customHandler() { return true }
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
}
QML

HOME="$c2/home" OMARCHY_PATH="$c2/omarchy" PATH="$c2/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null

qml2="$c2/home/.config/omarchy/plugins/user.indicators/Indicators.qml"
if grep -q 'function customHandler()' "$qml2" && grep -q '"AudioClip"' "$qml2"; then
  pass "up-to-date Indicators.qml with centerSectionRevealHeld comment preserves custom handler"
else
  bad "up-to-date Indicators.qml lost custom handler or AudioClip"
fi

# 3. Current clone succeeds even when stock Indicators.qml is invalid UTF-8
#    (stock QML read is deferred until actually needed).
c3="$work/case3"
setup_env "$c3"
printf '\xff\xfe\xfd' >"$c3/omarchy/shell/plugins/bar/widgets/Indicators.qml"
cat >"$c3/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || hoverRevealHeld
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
}
QML

HOME="$c3/home" OMARCHY_PATH="$c3/omarchy" PATH="$c3/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null

qml3="$c3/home/.config/omarchy/plugins/user.indicators/Indicators.qml"
if grep -q '"AudioClip"' "$qml3"; then
  pass "current clone ignores unreadable/invalid stock Indicators.qml"
else
  bad "current clone failed with invalid stock Indicators.qml"
fi

# 4. World-writable stock Indicators.qml is refused for a legacy clone (fails cleanly without writing).
c4="$work/case4"
setup_env "$c4"
chmod 0666 "$c4/omarchy/shell/plugins/bar/widgets/Indicators.qml"
write_legacy_clone_qml "$c4/home/.config/omarchy/plugins/user.indicators/Indicators.qml"

if HOME="$c4/home" OMARCHY_PATH="$c4/omarchy" PATH="$c4/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null 2>&1; then
  bad "world-writable stock Indicators.qml should fail compatibility check for legacy clone"
else
  qml4="$c4/home/.config/omarchy/plugins/user.indicators/Indicators.qml"
  if ! grep -q 'hiddenBlockZone' "$qml4" && ! grep -q 'AudioClip' "$qml4"; then
    pass "world-writable stock Indicators.qml fails cleanly without modifying legacy clone"
  else
    bad "world-writable stock Indicators.qml modified legacy clone despite failing"
  fi
fi

# 5. Multiline legacy binding that cannot be auto-migrated fails cleanly without writing.
c5="$work/case5"
setup_env "$c5"
cat >"$c5/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators:
    alwaysShowIndicators ||
    (bar && bar.centerSectionRevealHeld === true)
  ShellIpc { target: "user.indicators" }
}
QML

if HOME="$c5/home" OMARCHY_PATH="$c5/omarchy" PATH="$c5/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null 2>&1; then
  bad "multiline legacy clone should fail instead of silently succeeding or overwriting"
else
  if ! grep -q 'AudioClip' "$c5/home/.config/omarchy/plugins/user.indicators/Indicators.qml"; then
    pass "multiline legacy clone fails cleanly without writing"
  else
    bad "multiline legacy clone was modified despite failing"
  fi
fi

# 6. Customized indicator files and their permissions are preserved; unmodified
#    stock indicator files are upgraded while preserving their permissions;
#    re-running upgrades unmodified managed shims while preserving modes.
c6="$work/case6"
setup_env "$c6"
mkdir -p "$c6/omarchy/shell/plugins/bar/indicators"
cat >"$c6/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || hoverRevealHeld
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
}
QML
printf '// stock Dnd indicator\nItem {}\n' >"$c6/omarchy/shell/plugins/bar/indicators/Dnd.qml"
cp "$c6/omarchy/shell/plugins/bar/indicators/Dnd.qml" "$c6/home/.config/omarchy/plugins/user.indicators/indicators/Dnd.qml"
chmod 0600 "$c6/home/.config/omarchy/plugins/user.indicators/indicators/Dnd.qml"

printf '// custom StayAwake component\nItem { property string custom: "mine" }\n' \
  >"$c6/home/.config/omarchy/plugins/user.indicators/indicators/StayAwake.qml"
chmod 0600 "$c6/home/.config/omarchy/plugins/user.indicators/indicators/StayAwake.qml"

printf '// custom AudioClip component\nItem { property string custom: "mine" }\n' \
  >"$c6/home/.config/omarchy/plugins/user.indicators/indicators/AudioClip.qml"
chmod 0600 "$c6/home/.config/omarchy/plugins/user.indicators/indicators/AudioClip.qml"

HOME="$c6/home" OMARCHY_PATH="$c6/omarchy" PATH="$c6/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null 2>"$c6/stderr.txt"

ind6="$c6/home/.config/omarchy/plugins/user.indicators/indicators"
if grep -q 'custom: "mine"' "$ind6/StayAwake.qml" && [[ $(stat -c '%a' "$ind6/StayAwake.qml") == 600 ]] \
   && grep -q 'custom: "mine"' "$ind6/AudioClip.qml" && [[ $(stat -c '%a' "$ind6/AudioClip.qml") == 600 ]]; then
  pass "customized indicator files and 0600 modes are preserved"
else
  bad "customized indicator files or modes were overwritten"
fi

if cmp -s "$repo/indicator/Dnd.qml" "$ind6/Dnd.qml" && [[ $(stat -c '%a' "$ind6/Dnd.qml") == 600 ]]; then
  pass "unmodified stock indicator is upgraded while preserving 0600 mode"
else
  bad "unmodified stock indicator was not upgraded or lost its 0600 mode"
fi

if cmp -s "$repo/indicator/NightLight.qml" "$ind6/NightLight.qml" && cmp -s "$repo/indicator/RemoteSession.qml" "$ind6/RemoteSession.qml"; then
  pass "missing indicator shims are installed"
else
  bad "missing indicator shims were not installed"
fi

# 7. Concurrent shell.json modification between check and apply is detected;
#    shell.json's concurrent edit is kept and clone files remain untouched.
c7="$work/case7"
setup_env "$c7"
cat >"$c7/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || hoverRevealHeld
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
}
QML
cat >"$c7/bin/omarchy-shell" <<SH
#!/usr/bin/env bash
if [[ \$1 == shell && \$2 == rescanPlugins ]]; then
  python3 -I - "$c7/home/.config/omarchy/shell.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["concurrentEdit"] = True
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
fi
exit 0
SH
chmod 0755 "$c7/bin/omarchy-shell"

if HOME="$c7/home" OMARCHY_PATH="$c7/omarchy" PATH="$c7/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null 2>&1; then
  bad "concurrent shell.json edit should abort install.sh --indicator"
else
  if grep -q '"concurrentEdit": true' "$c7/home/.config/omarchy/shell.json" \
     && ! grep -q '"AudioClip"' "$c7/home/.config/omarchy/plugins/user.indicators/Indicators.qml" \
     && [[ ! -e "$c7/home/.config/omarchy/plugins/user.indicators/indicators/AudioClip.qml" ]]; then
    pass "concurrent shell.json edit aborts cleanly without partial conversion"
  else
    bad "concurrent shell.json edit clobbered config or left partial conversion"
  fi
fi

# 8. Write failure during apply (e.g. unwritable ~/.config/omarchy for shell.json)
#    aborts cleanly with zero partial edits to Indicators.qml, manifest.json, or indicators/.
c8="$work/case8"
setup_env "$c8"
cat >"$c8/home/.config/omarchy/plugins/user.indicators/Indicators.qml" <<'QML'
BarWidget {
  id: root
  readonly property var defaultIndicatorEntries: [ "PasswordlessSudo", "ScreenRecording", "StayAwake" ]
  readonly property bool revealInactiveIndicators: alwaysShowIndicators || hoverRevealHeld
  ShellIpc { target: "omarchy.indicators" }
  Item { objectName: "hiddenBlockZone" }
}
QML
cat >"$c8/bin/omarchy-shell" <<SH
#!/usr/bin/env bash
if [[ \$1 == shell && \$2 == rescanPlugins ]]; then
  chmod 0555 "$c8/home/.config/omarchy"
fi
exit 0
SH
chmod 0755 "$c8/bin/omarchy-shell"

if HOME="$c8/home" OMARCHY_PATH="$c8/omarchy" PATH="$c8/bin:$PATH" \
  bash "$repo/install.sh" --indicator >/dev/null 2>&1; then
  chmod 0755 "$c8/home/.config/omarchy"
  bad "unwritable shell.json dir should fail apply"
else
  chmod 0755 "$c8/home/.config/omarchy"
  if ! grep -q '"AudioClip"' "$c8/home/.config/omarchy/plugins/user.indicators/Indicators.qml" \
     && ! grep -q '"AudioClip"' "$c8/home/.config/omarchy/plugins/user.indicators/manifest.json" \
     && [[ ! -e "$c8/home/.config/omarchy/plugins/user.indicators/indicators/AudioClip.qml" ]]; then
    pass "apply write failure leaves clone and shell.json untouched"
  else
    bad "apply write failure left partial changes in clone"
  fi
fi

# 9. Indicator state-read failure resilience, v2 handshake, and cross-reload lock probe checks.
if python3 -I - "$repo/indicator/AudioClip.qml" "$repo/Service.qml" "$repo/BarWidget.qml" <<'PY'
import sys
ind = open(sys.argv[1]).read()
svc = open(sys.argv[2]).read()
bar = open(sys.argv[3]).read()
assert "property bool stateUnknown: false" in ind
assert "active: recording || stateUnknown" in ind
assert "retryTimer.restart()" in ind
assert 'else if (exitCode === 0 && text === "idle")' in ind
assert "function handleStateFailure()" in ind
assert "id: reconcileTimer" in ind
assert "running: !root.stateUnknown" in ind
assert 'function version(): string { return "2" }' in ind
assert "stateV2" in ind
assert "indicatorRefreshRetry" in svc
assert "indicatorRefreshProc" in svc
assert "function stateV2(): string" in svc
assert "id: indicatorCheckProc" in svc
assert "id: lockProbeProc" in svc
assert "property bool lingeringRecording: false" in svc
assert "registerWidget()" in bar and "unregisterWidget()" in bar
PY
then
  pass "AudioClip.qml v2 handshake, failure resilience, and Service.qml cross-reload lock probe invariants hold"
else
  bad "AudioClip.qml, Service.qml, or BarWidget.qml missing invariants"
fi

exit "$fail"
