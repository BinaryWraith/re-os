#!/usr/bin/env bash
# ============================================================================
#  add-jadx-theme.sh - Catppuccin Mocha for jadx-gui, matching the rice
# ============================================================================
#  jadx-gui has no way to load a theme file, so this builds two small jars
#  from jadx-theme/ and makes the jadx-gui command load them:
#
#    jadx-catppuccin.jar  replaces two of jadx's bundled themes
#      Preferences > Appearance > Theme "FlatLaf macOS Dark" -> Catppuccin window
#      Preferences > Appearance > Editor theme "Druid"        -> Catppuccin code
#    jadx-rice-agent.jar  colours names by kind: methods, parameters, locals,
#      fields, classes and import paths (jadx itself colours them all white)
#
#      ./add-jadx-theme.sh            build and install (re-run after updating jadx)
#      ./add-jadx-theme.sh --remove   put the plain jadx-gui command back
#
#  Needs the upstream jadx from install-android-re.sh (~/.android-re/jadx) and
#  a JDK (javac, jar). No sudo. jadx itself is never modified.
# ============================================================================
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/jadx-theme"
AND_ROOT="${AND_ROOT:-$HOME/.android-re}"
JADX_HOME="${JADX_HOME:-$AND_ROOT/jadx}"
OUT="$AND_ROOT/jadx-theme"
BIN="$HOME/.local/bin"
WRAPPER="$BIN/jadx-gui"
MARK="# rice: add-jadx-theme.sh"

if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; D=$'\e[2m'; R=$'\e[0m'; else G=; Y=; D=; R=; fi
ok()   { printf '  %s+%s %s\n' "$G" "$R" "$*"; }
skip() { printf '  %s-%s %s\n' "$D" "$R" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$R" "$*"; }
die()  { warn "$*"; exit 1; }

ours() { [[ -f "$1" && ! -L "$1" ]] && grep -qxF "$MARK" "$1"; }

if [[ "${1:-}" == "--remove" ]]; then
    if ours "$WRAPPER"; then
        rm -f "$WRAPPER"
        if [[ -x "$JADX_HOME/bin/jadx-gui" ]]; then
            ln -s "$JADX_HOME/bin/jadx-gui" "$WRAPPER"
            ok "jadx-gui links straight to jadx again"
        else
            ok "removed ${WRAPPER/#$HOME/\~}"
        fi
    else
        skip "jadx-gui wrapper not installed"
    fi
    rm -rf "$OUT" && ok "removed ${OUT/#$HOME/\~}"
    exit 0
elif [[ -n "${1:-}" ]]; then
    sed -n '3,19p' "$0" | sed 's/^#  \{0,1\}//'; exit 2
fi

shopt -s nullglob
jars=("$JADX_HOME"/lib/jadx-*-all.jar)
shopt -u nullglob
[[ ${#jars[@]} -gt 0 && -x "$JADX_HOME/bin/jadx-gui" ]] \
    || die "upstream jadx not found in ${JADX_HOME/#$HOME/\~} - install it with android/install-android-re.sh --only static"
JADX_JAR="${jars[0]}"
for t in java javac jar unzip; do
    command -v "$t" >/dev/null || die "$t not found - install a JDK: sudo apt install openjdk-21-jdk"
done
[[ -f "$SRC/catppuccin-mocha.xml" ]] || die "theme sources missing: ${SRC/#$HOME/\~}"

# A wrapper that isn't ours (someone's own script) is left alone.
if [[ -e "$WRAPPER" && ! -L "$WRAPPER" ]] && ! ours "$WRAPPER"; then
    die "${WRAPPER/#$HOME/\~} is a script this didn't write - move it aside and re-run"
fi

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
mkdir -p "$OUT"

# -- Colours jar: jadx's own macOS Dark properties with Catppuccin appended
#    (later keys win), and the editor theme in place of druid.xml. Taking the
#    base file from the installed jadx keeps it right after a jadx update.
RES="$BUILD/res"
PROPS="com/formdev/flatlaf/themes/FlatMacDarkLaf.properties"
mkdir -p "$RES/org/fife/ui/rsyntaxtextarea/themes"
unzip -qo "$JADX_JAR" "$PROPS" -d "$RES" 2>/dev/null \
    || die "this jadx has no $PROPS - its FlatLaf changed; the theme needs updating"
{ printf '\n'; cat "$SRC/flatlaf-catppuccin-mocha.properties"; } >>"$RES/$PROPS"
cp "$SRC/catppuccin-mocha.xml" "$RES/org/fife/ui/rsyntaxtextarea/themes/druid.xml"
jar cf "$OUT/jadx-catppuccin.jar" -C "$RES" .
ok "colours: ${OUT/#$HOME/\~}/jadx-catppuccin.jar"

# -- Name colouring agent, compiled against this jadx. If a jadx update
#    changes the classes it uses, skip it: the colours still work.
AGENT=1
mkdir -p "$BUILD/classes"
printf 'Premain-Class: rice.jadx.Agent\n' >"$BUILD/manifest.txt"
if javac --release 21 -nowarn -cp "$JADX_JAR" -d "$BUILD/classes" "$SRC"/agent/rice/jadx/*.java 2>"$BUILD/javac.log"; then
    jar cfm "$OUT/jadx-rice-agent.jar" "$BUILD/manifest.txt" -C "$BUILD/classes" .
    ok "name colouring: ${OUT/#$HOME/\~}/jadx-rice-agent.jar"
else
    AGENT=0
    rm -f "$OUT/jadx-rice-agent.jar"
    warn "name colouring skipped: it doesn't compile against $(basename "$JADX_JAR")"
    sed 's/^/      /' "$BUILD/javac.log" | head -5
fi

# -- The jadx-gui command (and the app menu launcher, which runs it).
opts="-Xbootclasspath/a:\$T/jadx-catppuccin.jar"
[[ $AGENT -eq 1 ]] && opts+=" -javaagent:\$T/jadx-rice-agent.jar"
mkdir -p "$BIN"
rm -f "$WRAPPER"
cat >"$WRAPPER" <<EOF
#!/bin/sh
$MARK
# jadx-gui with the rice's Catppuccin Mocha theme. The jars are built from the
# rice repo's jadx-theme/ folder; undo with: add-jadx-theme.sh --remove
T="$OUT"
JADX_GUI_OPTS="\${JADX_GUI_OPTS:+\$JADX_GUI_OPTS }$opts"
export JADX_GUI_OPTS
exec "$JADX_HOME/bin/jadx-gui" "\$@"
EOF
chmod +x "$WRAPPER"
ok "jadx-gui now loads the theme (${WRAPPER/#$HOME/\~})"

# Check that java starts with these options (jadx prints its version and exits).
if ! "$WRAPPER" --version >/dev/null 2>&1; then
    warn "jadx-gui --version failed with the theme loaded - run ./add-jadx-theme.sh --remove"
    exit 1
fi

# -- Select the two themes in jadx's settings, unless jadx is open (it would
#    write its own settings back on exit).
CFG="${XDG_CONFIG_HOME:-$HOME/.config}/jadx/gui.json"
if [[ -f "$CFG" ]] && command -v jq >/dev/null \
   && jq -e '.lafTheme == "FlatLaf macOS Dark" and .editorTheme == "RSTA:druid"' "$CFG" >/dev/null 2>&1; then
    skip "already selected in jadx (restart jadx if it's open)"
elif pgrep -f "$(basename "$JADX_JAR")" >/dev/null; then
    skip "jadx is running: restart it, then pick the themes in Preferences > Appearance"
elif [[ -f "$CFG" ]] && command -v jq >/dev/null; then
    tmp="$(mktemp)"
    if jq '.lafTheme = "FlatLaf macOS Dark" | .editorTheme = "RSTA:druid"' "$CFG" >"$tmp"; then
        cat "$tmp" >"$CFG"
        ok "selected in jadx: Theme \"FlatLaf macOS Dark\", Editor theme \"Druid\""
    fi
    rm -f "$tmp"
else
    skip "after jadx's first start, pick Theme \"FlatLaf macOS Dark\" and Editor theme \"Druid\" in Preferences > Appearance"
fi
