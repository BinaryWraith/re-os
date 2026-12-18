#!/usr/bin/env bash
# ============================================================================
#  Install JetBrainsMono Nerd Font for the current user
#  ---------------------------------------------------------------------------
#  Neither Ubuntu nor Kali packages a Nerd Font. The plain fonts-jetbrains-mono
#  package is the UNPATCHED upstream font — same glyphs, no icons — which is
#  why Polybar/Starship/Kitty show boxes when it is the only thing installed.
#
#  This fetches the patched build from the official nerd-fonts GitHub release
#  into ~/.local/share/fonts (no root needed, nothing system-wide touched).
#
#  Afterwards, re-run your rice installer: it detects the font and rewrites
#  kitty.conf, polybar/config.ini, rofi/*.rasi and dunst/dunstrc to use it.
#
#  Usage:
#      chmod +x install-nerd-font.sh
#      ./install-nerd-font.sh              # JetBrainsMono (default)
#      ./install-nerd-font.sh FiraCode     # or any nerd-fonts release name
# ============================================================================

set -Eeuo pipefail

FONT_NAME="${1:-JetBrainsMono}"
NF_VERSION="v3.2.1"
FONT_DIR="$HOME/.local/share/fonts/${FONT_NAME}NerdFont"
URL="https://github.com/ryanoasis/nerd-fonts/releases/download/${NF_VERSION}/${FONT_NAME}.zip"

if [[ ${EUID} -eq 0 && -z "${ALLOW_ROOT:-}" ]]; then
    echo "[!] Running as root installs the font into /root only."
    echo "    That is correct if you log into the desktop as root."
    echo "    Otherwise run this as your normal user."
    read -rp "    Continue? [y/N] " a || a=""
    [[ "$a" =~ ^[Yy]$ ]] || exit 1
fi

for tool in curl unzip fc-cache; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "[!] Missing '$tool'. Install it first:"
        echo "    sudo apt install curl unzip fontconfig"
        exit 1
    }
done

# Already there?
if grep -qi "${FONT_NAME} Nerd Font" <<<"$(fc-list 2>/dev/null || true)"; then
    echo "[ok] '${FONT_NAME} Nerd Font' is already installed:"
    fc-list | grep -i "${FONT_NAME} Nerd Font" | head -3 | sed 's/^/     /'
    echo
    echo "     Nothing to do. Re-run your rice installer to pick it up."
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "[..] Downloading ${FONT_NAME} Nerd Font ${NF_VERSION}…"
echo "     $URL"
if ! curl -fL --retry 3 --progress-bar -o "$TMP/font.zip" "$URL"; then
    echo
    echo "[!] Download failed. Either there is no network, or '${FONT_NAME}' is"
    echo "    not a valid release name. Browse the list at:"
    echo "        https://github.com/ryanoasis/nerd-fonts/releases/tag/${NF_VERSION}"
    exit 1
fi

echo "[..] Extracting into ${FONT_DIR/#$HOME/\~}…"
mkdir -p "$FONT_DIR"
unzip -oq "$TMP/font.zip" -d "$FONT_DIR" -x 'LICENSE*' 'README*' 'OFL*' 'LICENCE*'

echo "[..] Rebuilding the font cache…"
fc-cache -f "$FONT_DIR" >/dev/null 2>&1 || true
fc-cache -f            >/dev/null 2>&1 || true

# --- Did anything actually land? -------------------------------------------
FILES_FOUND="$(find "$FONT_DIR" -type f \( -iname '*.ttf' -o -iname '*.otf' \) 2>/dev/null | wc -l)"
echo "     ${FILES_FOUND} font file(s) under ${FONT_DIR/#$HOME/\~}"

if [[ "$FILES_FOUND" -eq 0 ]]; then
    echo
    echo "[!] The archive extracted but contained no .ttf/.otf files."
    echo "    Look at what is actually there:"
    echo "        ls -R '${FONT_DIR}' | head -40"
    exit 1
fi

# --- Ask the FILE what it calls itself -------------------------------------
# fc-scan reads the font directly, so this works even when the fontconfig
# cache is stale or the directory is not being scanned. Guessing the family
# name from the release name is what made the previous check unreliable:
# nerd-fonts ships several families per archive ("... Nerd Font",
# "... Nerd Font Mono", "... Nerd Font Propo") and the naming has changed
# between releases.
SAMPLE="$(find "$FONT_DIR" -type f -iname '*.ttf' 2>/dev/null | sort | head -1)"
REAL_FAMILY=""
[[ -n "$SAMPLE" ]] && REAL_FAMILY="$(fc-scan --format '%{family[0]}\n' "$SAMPLE" 2>/dev/null | head -1)"

echo "     Files declare the family as: ${REAL_FAMILY:-<unreadable>}"
echo

if [[ -n "$REAL_FAMILY" ]] && grep -qF "$REAL_FAMILY" <<<"$(fc-list 2>/dev/null || true)"; then
    echo "[ok] Installed and visible to fontconfig."
    echo
    echo "     Family name to use in configs (copy exactly):"
    echo "         ${REAL_FAMILY}"
    echo
    echo "     All families this archive provided:"
    fc-list : family 2>/dev/null | tr ',' '\n' | grep -i "nerd font" \
        | sort -u | sed 's/^/         /'
    echo
    echo "  Next — re-run your rice installer. It detects the font and rewrites"
    echo "  kitty.conf, polybar/config.ini, rofi/*.rasi and dunst/dunstrc to use"
    echo "  it, backing up the current versions first:"
    echo "         desktop/install-ubuntu-xfce-rice.sh   # or install-kali-rice.sh"
    echo
    echo "  Then restart the bar, and open a NEW terminal window:"
    echo "         ~/.config/polybar/launch.sh"
    exit 0
fi

# --- Not visible: work out why ---------------------------------------------
echo "[!] The files are in place but fontconfig is not reporting them."
echo

echo "    1. Is fontconfig scanning that directory?"
if fc-cache -v 2>/dev/null | grep -qF "$FONT_DIR"; then
    echo "       yes — ${FONT_DIR/#$HOME/\~} is in the scan list."
else
    echo "       NO. This is the problem."
    echo "       XDG_DATA_HOME = ${XDG_DATA_HOME:-<unset, so ~/.local/share is used>}"
    echo
    echo "       Fix by using the legacy per-user font directory instead:"
    echo "           mkdir -p ~/.fonts"
    echo "           cp '${FONT_DIR}'/*.ttf ~/.fonts/"
    echo "           fc-cache -f"
fi
echo

echo "    2. Any Nerd Font visible at all?"
NERD_COUNT="$(fc-list 2>/dev/null | grep -ci 'nerd font' || true)"
echo "       fc-list reports ${NERD_COUNT} Nerd Font entries."
[[ "${NERD_COUNT:-0}" -gt 0 ]] && {
    echo "       Families found — one of these may be usable already:"
    fc-list : family 2>/dev/null | tr ',' '\n' | grep -i 'nerd font' | sort -u | sed 's/^/           /'
}
echo

echo "    3. Force a full, verbose rebuild and read the tail:"
echo "           fc-cache -rv 2>&1 | tail -20"
echo
echo "    4. Check permissions (the files must be readable by you):"
echo "           ls -l '${FONT_DIR}' | head -5"
exit 1
