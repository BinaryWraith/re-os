#!/usr/bin/env bash
# ============================================================================
#  Android Reverse-Engineering Toolkit Installer
#  ---------------------------------------------------------------------------
#  Target : Ubuntu 24.04 or 26.04 LTS (Debian-family generally). On bare
#           metal the emulator runs under KVM and is far faster than in a VM.
#  Goal   : A complete Android app security testing workstation, installed
#           idempotently on top of whatever you already have.
#
#  Built for the vulnerability classes taught by mobile app security courses:
#  insecure storage, exported components and IPC, deep links, WebView flaws,
#  certificate pinning, root detection, crypto misuse, and native JNI.
#
#  Nothing is uninstalled. Nothing already present is reinstalled. Every item
#  is detected first and reported as "already present" or "installed now".
#  Re-running this script is always safe and is the intended way to top up.
#
#  Usage:
#      chmod +x install-android-re.sh
#      ./install-android-re.sh --check          # report state, change nothing
#      ./install-android-re.sh                  # default groups, interactive
#      ./install-android-re.sh -y               # assume yes to all prompts
#      ./install-android-re.sh --all            # everything incl. heavy extras
#      ./install-android-re.sh --only static,dynamic
#      ./install-android-re.sh --skip device
#      ./install-android-re.sh --help
# ============================================================================

set -Eeuo pipefail

ANDRE_VERSION="1.0"

# One directory for everything that is not an apt package, so the whole
# toolkit can be removed with a single rm -rf if you ever want it gone.
AND_ROOT="${AND_ROOT:-$HOME/.android-re}"
AND_VENV="$AND_ROOT/venv"
AND_BIN="$HOME/.local/bin"
# Tools and pipx apps land in $AND_BIN. Put it on this run's PATH up front so
# every "is it installed?" check - including --check - can see them, even when
# the calling shell does not have it (zsh never reads ~/.profile, which is
# where Ubuntu adds it). ORIG_PATH keeps the caller's PATH for the warning.
ORIG_PATH="$PATH"
case ":$PATH:" in *":$AND_BIN:"*) ;; *) export PATH="$AND_BIN:$PATH" ;; esac

STAGE="$AND_ROOT/staged"

# ---------------------------------------------------------------------------
# Groups
# ---------------------------------------------------------------------------
#   core      JDK, adb/fastboot, scrcpy, python/pipx, build basics
#   static    jadx, apktool, dex2jar, smali, apkid, apkleaks, androguard,
#             hermes-dec (React Native), Cpp2IL (Unity), blutter (Flutter)
#   dynamic   frida-tools (+ objection), drozer, medusa, frida-server-up
#   network   mitmproxy, Burp (staged), CA install helper
#   native    Ghidra, radare2, binutils — for .so libraries
#   device    Android cmdline-tools + emulator, KVM check, rootAVD, Waydroid (staged)
#   mobsf     Mobile Security Framework (Docker, several GB) — opt-in
#
# Default = core,static,dynamic,network,native
# --all     = every group above, including device and mobsf
# ---------------------------------------------------------------------------
ALL_GROUPS=(core static dynamic network native device mobsf)
DEFAULT_GROUPS=(core static dynamic network native)

ASSUME_YES=0
DRY_RUN=0
CHECK_ONLY=0
ONLY_GROUPS=""
SKIP_GROUPS=""

usage() {
    cat <<'USAGE'
Android RE Toolkit Installer

  -y, --yes               Assume "yes" for every prompt (non-interactive).
      --check             Detect and report what is present. Changes nothing.
                          Run this first if you already have tools installed.
      --dry-run           Show every action without performing it.
      --all               Install every group, including device and MobSF.
      --only  <a,b,c>     Install only these groups.
      --skip  <a,b,c>     Install the defaults except these groups.
  -h, --help              Show this help.

Groups:
  core      JDK 21, adb/fastboot, scrcpy, python3/pipx, build basics
  static    jadx, apktool, dex2jar, smali/baksmali, apkid, apkleaks,
            androguard, quark-engine, uber-apk-signer
  dynamic   frida-tools (+ objection), drozer, Medusa, frida-server-up helper
  network   mitmproxy, Burp Suite (staged), CA helper script
  native    Ghidra, radare2, binutils — for reversing bundled .so files
  device    Android cmdline-tools + emulator, Waydroid (staged)
  mobsf     Mobile Security Framework, Docker-based (large)

Examples:
  ./install-android-re.sh --check
  ./install-android-re.sh --only static,dynamic
  ./install-android-re.sh --all -y
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)     ASSUME_YES=1 ;;
        --check)      CHECK_ONLY=1 ;;
        --dry-run)    DRY_RUN=1 ;;
        --all)        ONLY_GROUPS="$(IFS=,; echo "${ALL_GROUPS[*]}")" ;;
        --only)       [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; ONLY_GROUPS="$2"; shift ;;
        --only=*)     ONLY_GROUPS="${1#*=}" ;;
        --skip)       [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; SKIP_GROUPS="$2"; shift ;;
        --skip=*)     SKIP_GROUPS="${1#*=}" ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'; C_ACC=$'\033[38;5;79m';  C_GREEN=$'\033[38;5;114m'
    C_RED=$'\033[38;5;203m'; C_YELLOW=$'\033[38;5;179m'; C_DIM=$'\033[2m'
    C_BOLD=$'\033[1m'
else
    C_RESET=; C_ACC=; C_GREEN=; C_RED=; C_YELLOW=; C_DIM=; C_BOLD=
fi

step() { printf '\n%s==>%s %s%s%s\n' "$C_ACC" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
ok()   { printf '    %s[ok]%s   %s\n'   "$C_GREEN"  "$C_RESET" "$*"; }
info() { printf '    %s[..]%s   %s\n'   "$C_DIM"    "$C_RESET" "$*"; }
warn() { printf '    %s[!!]%s   %s\n'   "$C_YELLOW" "$C_RESET" "$*"; }
err()  { printf '    %s[xx]%s   %s\n'   "$C_RED"    "$C_RESET" "$*" >&2; }
skip() { printf '    %s[--]%s   %s\n'   "$C_DIM"    "$C_RESET" "$*"; }

NOTES=(); INSTALLED=(); ALREADY=(); FAILED=(); MISSING_PKGS=(); DEFERRED=()
note() { NOTES+=("$1"); }

# sha_ok <file> <sha256 or empty> <name>: false only when a published checksum
# does not match. When the vendor's API published none, the download is still
# used (other parts of the setup depend on these tools) but the run says so,
# here and in the closing notes, instead of passing silently.
sha_ok() {
    if [[ -z "$2" ]]; then
        warn "$3: no checksum was published for this download - using it UNVERIFIED."
        note "$3 was installed without a checksum check: none was published for the download. It came over HTTPS from the vendor's release page."
        return 0
    fi
    [[ "$(sha256sum "$1" | cut -d' ' -f1)" == "$2" ]]
}

trap 'err "Failed on line ${LINENO}: ${BASH_COMMAND}"' ERR

ask() {
    local q="$1" default="${2:-N}" reply
    if [[ $ASSUME_YES -eq 1 ]]; then return 0; fi
    if [[ ! -t 0 ]]; then
        [[ "$default" == "Y" ]] && return 0 || return 1
    fi
    local hint="[y/N]"; [[ "$default" == "Y" ]] && hint="[Y/n]"
    read -rp "    ${C_ACC}??${C_RESET}   $q $hint " reply || reply=""
    reply="${reply:-$default}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

have() { command -v "$1" >/dev/null 2>&1; }

run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  %s\n' "$C_YELLOW" "$C_RESET" "$*"
        return 0
    fi
    "$@"
}

# ---------------------------------------------------------------------------
# Detection helpers
# ---------------------------------------------------------------------------
dpkg_have() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "^install ok installed$"
}
pipx_have() {
    [[ -d "$HOME/.local/share/pipx/venvs/$1" ]] || [[ -d "$HOME/.local/pipx/venvs/$1" ]]
}
venv_have() {
    [[ -x "$AND_VENV/bin/python" ]] && \
        "$AND_VENV/bin/python" -c "import $1" >/dev/null 2>&1
}
git_repo_have() { [[ -d "$1/.git" ]]; }

# ---------------------------------------------------------------------------
# Group selection
# ---------------------------------------------------------------------------
in_list() { [[ ",$2," == *",$1,"* ]]; }

SELECTED=()
if [[ -n "$ONLY_GROUPS" ]]; then
    IFS=',' read -r -a SELECTED <<< "$ONLY_GROUPS"
else
    SELECTED=("${DEFAULT_GROUPS[@]}")
fi

if [[ -n "$SKIP_GROUPS" ]]; then
    filtered=()
    for g in "${SELECTED[@]}"; do
        in_list "$g" "$SKIP_GROUPS" || filtered+=("$g")
    done
    SELECTED=("${filtered[@]}")
fi

for g in "${SELECTED[@]}"; do
    found=0
    for valid in "${ALL_GROUPS[@]}"; do
        [[ "$g" == "$valid" ]] && found=1 && break
    done
    if [[ $found -eq 0 ]]; then
        err "Unknown group: '$g'"
        err "Valid groups: ${ALL_GROUPS[*]}"
        exit 2
    fi
done

SELECTED_CSV="$(IFS=,; echo "${SELECTED[*]}")"
want() { in_list "$1" "$SELECTED_CSV"; }

cat <<BANNER

${C_ACC}============================================================${C_RESET}
${C_BOLD}    ANDROID RE TOOLKIT INSTALLER  v${ANDRE_VERSION}${C_RESET}
${C_ACC}============================================================${C_RESET}

  Groups      ${SELECTED_CSV}
  Toolkit     ${AND_ROOT}
  Python env  ${AND_VENV}
  Wrappers    ${AND_BIN}

  Idempotent: everything already installed is detected and skipped.

BANNER

# ===========================================================================
#                          PRE-FLIGHT
# ===========================================================================
step "Pre-flight checks"

if [[ ${EUID} -eq 0 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    err "You ran this with sudo from the account '${SUDO_USER}'."
    err "This installs per-user tooling. Under sudo it all lands in /root."
    err "Run it as yourself — it calls sudo only where it needs to."
    exit 1
fi

if [[ ! -r /etc/os-release ]]; then
    err "Cannot read /etc/os-release — cannot identify this system."
    exit 1
fi
# shellcheck disable=SC1091
. /etc/os-release

case "${ID:-}" in
    ubuntu) ok "Ubuntu detected: ${PRETTY_NAME:-ubuntu}" ;;
    debian|kali|linuxmint|pop)
        warn "This script targets Ubuntu. Detected: ${PRETTY_NAME:-unknown}"
        warn "Debian-family should work; a few package names may differ."
        [[ $CHECK_ONLY -eq 1 ]] || ask "Continue?" "Y" || { info "Aborted."; exit 1; } ;;
    *)
        err "Not a Debian-family system (ID=${ID:-unknown}). Refusing."
        exit 1 ;;
esac

if ! have apt-get; then
    err "apt-get not found."
    exit 1
fi

if [[ ${EUID} -eq 0 ]]; then
    SUDO=""
else
    if ! have sudo; then
        err "sudo is not installed, and you are not root."
        exit 1
    fi
    SUDO="sudo"
fi

export DEBIAN_FRONTEND=noninteractive
APT_ENV=(DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true)

# ===========================================================================
#                          --check
# ===========================================================================
report_line() {
    local label="$1" present="$2" detail="${3:-}"
    if [[ "$present" == "yes" ]]; then
        printf '    %-22s %sinstalled%s  %s\n' "$label" "$C_GREEN" "$C_RESET" "$detail"
    else
        printf '    %-22s %smissing%s    %s\n' "$label" "$C_YELLOW" "$C_RESET" "$detail"
    fi
}
check_bin()  { if have "$1";      then report_line "$2" yes "$(command -v "$1")"; else report_line "$2" no "${3:-}"; fi; }
check_pipx() { if pipx_have "$1"; then report_line "$2" yes "pipx: $1";           else report_line "$2" no "pipx: $1"; fi; }
check_dir()  { if [[ -e "$1" ]];  then report_line "$2" yes "$1";                 else report_line "$2" no "$1"; fi; }

if [[ $CHECK_ONLY -eq 1 ]]; then
    step "Current state of your Android RE toolchain"

    printf '\n  %sCore%s\n' "$C_BOLD" "$C_RESET"
    check_bin  java       "Java (JDK)"
    check_bin  adb        "adb"
    check_bin  fastboot   "fastboot"
    check_bin  scrcpy     "scrcpy"
    check_bin  pipx       "pipx"

    printf '\n  %sStatic analysis%s\n' "$C_BOLD" "$C_RESET"
    check_bin  jadx       "jadx"
    check_bin  jadx-gui   "jadx-gui"
    check_bin  apktool    "apktool"
    check_bin  d2j-dex2jar "dex2jar"
    check_bin  baksmali   "baksmali"
    check_pipx apkid      "apkid"
    check_pipx apkleaks   "apkleaks"
    check_pipx androguard "androguard"
    check_pipx quark-engine "quark-engine"
    check_bin  uber-apk-signer "uber-apk-signer"
    check_bin  hbc-decompiler "hermes-dec"
    check_bin  cpp2il     "Cpp2IL"
    check_bin  blutter    "blutter"

    printf '\n  %sDynamic%s\n' "$C_BOLD" "$C_RESET"
    check_bin  frida      "frida"
    check_pipx frida-tools "frida-tools"
    check_bin  objection  "objection"
    check_bin  frida-server-up "frida-server-up"
    check_pipx drozer     "drozer"
    check_dir  "$AND_ROOT/medusa" "Medusa"

    printf '\n  %sNetwork%s\n' "$C_BOLD" "$C_RESET"
    check_pipx mitmproxy  "mitmproxy"
    check_bin  burpsuite  "Burp Suite"

    printf '\n  %sNative%s\n' "$C_BOLD" "$C_RESET"
    check_bin  ghidraRun  "Ghidra"
    check_dir  "$AND_ROOT/ghidra" "Ghidra (local)"
    check_bin  radare2    "radare2"

    printf '\n  %sDevice%s\n' "$C_BOLD" "$C_RESET"
    check_bin  sdkmanager "cmdline-tools"
    check_bin  emulator   "Android emulator"
    check_bin  waydroid   "Waydroid"

    printf '\n  %sAutomated%s\n' "$C_BOLD" "$C_RESET"
    check_bin  docker     "Docker"
    check_dir  "$AND_ROOT/mobsf" "MobSF"

    printf '\n'
    info "Nothing was changed. Drop --check to install what is missing."
    exit 0
fi

# ===========================================================================
#                          APT PLUMBING
# ===========================================================================
pkg_available() {
    local cand
    # No "exit" in the awk — under pipefail it would SIGPIPE apt-cache.
    cand="$(apt-cache policy "$1" 2>/dev/null | awk -F': ' '/Candidate:/{print $2}')"
    [[ -n "$cand" && "$cand" != "(none)" ]]
}

apt_install() {
    local label="$1"; shift
    local p avail=() missing=() present=()
    for p in "$@"; do
        if dpkg_have "$p"; then present+=("$p")
        elif pkg_available "$p"; then avail+=("$p")
        else missing+=("$p"); fi
    done

    if [[ ${#present[@]} -gt 0 ]]; then
        skip "already present: ${present[*]}"
        ALREADY+=("${present[@]}")
    fi
    if [[ ${#missing[@]} -gt 0 ]]; then
        warn "Not in this system's repositories: ${missing[*]}"
        MISSING_PKGS+=("${missing[@]}")
    fi
    [[ ${#avail[@]} -eq 0 ]] && return 0

    info "$label: installing ${avail[*]}"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  apt-get install -y %s\n' "$C_YELLOW" "$C_RESET" "${avail[*]}"
        return 0
    fi

    if $SUDO env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"; then
        INSTALLED+=("${avail[@]}")
        return 0
    fi

    warn "apt errored on the '$label' group. Repairing, then retrying…"
    $SUDO env "${APT_ENV[@]}" dpkg --configure -a             || true
    $SUDO env "${APT_ENV[@]}" apt-get -y --fix-broken install || true

    if $SUDO env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"; then
        ok "Repair succeeded — '$label' installed."
        INSTALLED+=("${avail[@]}")
        return 0
    fi

    warn "Still failing. Falling back to one package at a time."
    for p in "${avail[@]}"; do
        if $SUDO env "${APT_ENV[@]}" apt-get install -y "$p" >/dev/null 2>&1; then
            info "  ok      $p"; INSTALLED+=("$p")
        else
            err  "  FAILED  $p"; FAILED+=("$p")
        fi
    done
    return 0
}

step "Refreshing package lists"
if [[ $DRY_RUN -eq 1 ]]; then
    printf '    %s[dry]%s  apt-get update\n' "$C_YELLOW" "$C_RESET"
else
    $SUDO env "${APT_ENV[@]}" apt-get update || warn "apt update had errors — continuing."
fi

# ---------------------------------------------------------------------------
# Shared helpers
# ---------------------------------------------------------------------------
pipx_install() {
    local name="$1" spec="$2"; shift 2
    if pipx_have "$name"; then
        skip "already present: $name (pipx)"; ALREADY+=("$name"); return 0
    fi
    if ! have pipx; then
        warn "pipx unavailable — skipping $name"; FAILED+=("$name"); return 0
    fi
    info "pipx install $spec"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  pipx install %s %s\n' "$C_YELLOW" "$C_RESET" "$spec" "$*"
        return 0
    fi
    if pipx install "$spec" "$@" >/dev/null 2>&1; then
        ok "$name installed"; INSTALLED+=("$name")
    else
        warn "pipx could not install $name — run 'pipx install $spec' to see why"
        FAILED+=("$name")
    fi
}

git_clone_or_pull() {
    local url="$1" dest="$2" label="$3"
    if git_repo_have "$dest"; then
        skip "already present: $label — updating"; ALREADY+=("$label")
        [[ $DRY_RUN -eq 0 ]] && { git -C "$dest" pull --ff-only >/dev/null 2>&1 \
            || warn "$label: could not fast-forward. Left as-is."; }
        return 0
    fi
    info "Cloning $label"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  git clone %s %s\n' "$C_YELLOW" "$C_RESET" "$url" "$dest"
        return 0
    fi
    if git clone --depth 1 "$url" "$dest" >/dev/null 2>&1; then
        ok "$label cloned to $dest"; INSTALLED+=("$label")
    else
        warn "Could not clone $label"; FAILED+=("$label"); return 1
    fi
}

# ---------------------------------------------------------------------------
# Ghidra theme: "base16 Atelier Dune" from github.com/lr-m/Ghidra-Themes.
# That repo has no licence, so the file is fetched from upstream rather than
# shipped here: pinned to one commit and checked against its SHA-256, so a
# change upstream can never slip in unnoticed.
#
# Ghidra reads user themes from <settings>/themes/*.theme and remembers the
# active one as "Theme=File:<path>" in <settings>/preferences, where
# <settings> is ~/.config/ghidra/ghidra_<version>_<release>. Each Ghidra
# version has its own, so re-run after upgrading Ghidra.
# ---------------------------------------------------------------------------
GHIDRA_THEME_URL="https://raw.githubusercontent.com/lr-m/Ghidra-Themes/cd0547426807d72b8867ef5ed0b490772bf9bb80/highlight_js_themes/base16-atelier-dune.theme"
GHIDRA_THEME_SHA256="4c686f9b891747c346d2cb5e42af542624b50ef7717b1e6dbca00be92b9f935d"
GHIDRA_THEME_FILE="base16-atelier-dune.theme"

install_ghidra_theme() {
    local gdir="$1" props ver rel cfg settings themes target prefs tmp font current
    props="$gdir/Ghidra/application.properties"
    if [[ ! -f "$props" ]]; then
        warn "No Ghidra/application.properties under $gdir - theme skipped"
        return 0
    fi
    ver="$(awk -F= '/^application.version=/{print $2; exit}' "$props")"
    rel="$(awk -F= '/^application.release.name=/{print $2; exit}' "$props")"
    if [[ -z "$ver" ]]; then
        warn "Could not read the Ghidra version - theme skipped"; return 0
    fi

    if [[ "${ver%%.*}" -ge 11 ]]; then
        cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
        # Ghidra adds the user name when the config dir is outside $HOME.
        if [[ "$cfg" == "$HOME"/* ]]; then settings="$cfg/ghidra"
        else settings="$cfg/$(id -un)-ghidra"; fi
        settings="$settings/ghidra_${ver}_${rel:-PUBLIC}"
    else
        settings="$HOME/.ghidra/.ghidra_${ver}_${rel:-PUBLIC}"
    fi
    themes="$settings/themes"
    target="$themes/$GHIDRA_THEME_FILE"
    prefs="$settings/preferences"

    if [[ -f "$target" ]]; then
        skip "already present: Ghidra theme Atelier Dune (Ghidra $ver)"
        ALREADY+=("ghidra-theme")
    elif [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  fetch %s -> %s\n' "$C_YELLOW" "$C_RESET" "$GHIDRA_THEME_FILE" "$themes"
        return 0
    else
        tmp="$(mktemp)"
        if ! curl -fsSL --retry 3 "$GHIDRA_THEME_URL" -o "$tmp"; then
            warn "Could not download the Ghidra theme"; FAILED+=("ghidra-theme")
            rm -f "$tmp"; return 0
        fi
        if [[ "$(sha256sum "$tmp" | cut -d' ' -f1)" != "$GHIDRA_THEME_SHA256" ]]; then
            warn "Ghidra theme checksum mismatch - not installed"; FAILED+=("ghidra-theme")
            rm -f "$tmp"; return 0
        fi

        # The theme asks for Ubuntu Mono. If Java cannot find a font it falls
        # back to a proportional one, which wrecks the listing's columns, so
        # use the nearest installed monospaced font instead. (The font list is
        # read once: "fc-list | grep -q" can fail at random under pipefail.)
        has_font() { grep -qiE "(^|,)$1(,|\$)" <<<"$(fc-list : family 2>/dev/null || true)"; }
        if ! has_font "Ubuntu Mono"; then
            pkg_available fonts-ubuntu && apt_install "ghidra theme font" fonts-ubuntu
        fi
        if ! has_font "Ubuntu Mono"; then
            has_font "JetBrains Mono" || apt_install "ghidra theme font" fonts-jetbrains-mono
            if has_font "JetBrains Mono"; then
                font="JetBrains Mono"
            else
                font="DejaVu Sans Mono"
            fi
            sed -i "s/^font\.monospaced = .*/font.monospaced = ${font}-PLAIN-12/" "$tmp"
            info "Ubuntu Mono is not installed - the theme uses ${font} instead"
        fi

        mkdir -p "$themes"
        mv "$tmp" "$target"
        chmod 644 "$target"
        ok "Ghidra theme installed: ${target/#$HOME/\~}"
        INSTALLED+=("ghidra-theme")
    fi

    # Make it the active theme, unless you have picked a different one.
    current=""
    [[ -f "$prefs" ]] && current="$(sed -n 's/^Theme=//p' "$prefs" | tail -1)"
    current="${current//\\:/:}"
    if [[ "$current" == "File:$target" ]]; then
        return 0
    fi
    if pgrep -f 'ghidra\.GhidraRun' >/dev/null 2>&1; then
        note "Ghidra is running, so the Atelier Dune theme was installed but not switched on (Ghidra rewrites its preferences when it closes). Pick it in Edit > Theme > Switch..., or close Ghidra and re-run."
        return 0
    fi
    if [[ -n "$current" && "$current" != "Class:generic.theme.builtin.FlatDarkTheme" && "$current" != "Default" ]]; then
        ask "Ghidra already uses another theme ($current). Switch to Atelier Dune?" "N" || {
            note "Atelier Dune is installed but not active. Switch any time: Edit > Theme > Switch..."
            return 0
        }
    fi
    mkdir -p "$settings"
    [[ -f "$prefs" ]] && cp -a "$prefs" "$prefs.bak-$(date +%Y%m%d-%H%M%S)"
    if [[ -f "$prefs" ]] && grep -q '^Theme=' "$prefs"; then
        sed -i "s|^Theme=.*|Theme=File:${target}|" "$prefs"
    else
        printf 'Theme=File:%s\n' "$target" >>"$prefs"
    fi
    ok "Ghidra $ver will open with the Atelier Dune theme"
}

# gh_latest_asset <owner/repo> <grep-pattern>  -> asset download URL
gh_latest_asset() {
    curl -fsSL "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
        | grep -o '"browser_download_url": *"[^"]*"' \
        | cut -d'"' -f4 \
        | grep -E "$2" \
        | head -1 || true
}

write_wrapper() {
    local path="$1" content="$2" label="$3" verb="installed"
    if [[ -f "$path" ]] && grep -q "android-re-wrapper" "$path" 2>/dev/null; then
        # Ours already. Identical: leave it. Different: this script has a newer
        # version of the helper, so replace it - otherwise fixes never land.
        if [[ "$(cat "$path")" == "$content" ]]; then
            skip "already present: $label"; ALREADY+=("$label"); return 0
        fi
        verb="updated"
    elif [[ -e "$path" ]]; then
        warn "$path exists and is not one of this script's helpers - left alone"
        FAILED+=("$label"); return 0
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  write %s\n' "$C_YELLOW" "$C_RESET" "$path"
        return 0
    fi
    printf '%s\n' "$content" > "$path"
    chmod +x "$path"
    ok "$label $verb -> $path"
    INSTALLED+=("$label")
}

# ---------------------------------------------------------------------------
# Helper: android-install-ca
# ---------------------------------------------------------------------------
CA_HELPER="$(cat <<'CAHELPER'
#!/usr/bin/env bash
# android-re-wrapper: put a proxy CA into Android's SYSTEM trust store
#
#   android-install-ca <cert>             any Android version; until reboot
#   android-install-ca --persist <cert>   Android 13 and older; survives reboot
#
# Takes PEM or DER (Burp exports DER as cacert.der). Needs root: an emulator
# image WITHOUT Google Play (adb root works there) or a rooted phone with su.
#
# Why two modes: Android 14 moved the trust store into the Conscrypt APEX
# module (/apex/com.android.conscrypt/cacerts). Pushing a file into
# /system/etc/security/cacerts still "works" but no app reads it any more.
#
# The default mode works on every version and changes nothing on disk. It
# lays a tmpfs over the system cert folder holding the existing certs plus
# yours, then, on 14+, bind-mounts that over the APEX folder inside zygote and
# every running app's mount namespace (the method HTTP Toolkit uses). New apps
# fork from zygote and inherit it. A reboot undoes it: just run this again.
set -euo pipefail

PERSIST=0
[[ "${1:-}" == "--persist" ]] && { PERSIST=1; shift; }
CA="${1:?usage: android-install-ca [--persist] <ca.pem|ca.der|ca.crt>}"
[[ -r "$CA" ]] || { echo "Cannot read $CA" >&2; exit 1; }
command -v adb >/dev/null 2>&1 || { echo "adb not found" >&2; exit 1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
if ! openssl x509 -inform PEM -in "$CA" -out "$TMP/ca.pem" 2>/dev/null; then
    openssl x509 -inform DER -in "$CA" -out "$TMP/ca.pem" 2>/dev/null \
        || { echo "$CA is neither a PEM nor a DER certificate" >&2; exit 1; }
fi
# Android names each cert <subject_hash_old>.0
HASH="$(openssl x509 -subject_hash_old -noout -in "$TMP/ca.pem")"
CERT="$TMP/$HASH.0"
cp "$TMP/ca.pem" "$CERT"
openssl x509 -text -fingerprint -noout -in "$TMP/ca.pem" >>"$CERT"
echo "[*] Certificate: $HASH.0"

adb get-state >/dev/null 2>&1 || { echo "[!] No device found. Check: adb devices" >&2; exit 1; }
SDK="$(adb shell getprop ro.build.version.sdk | tr -d '\r')"
echo "[*] Android API level ${SDK}"

# A root shell: adbd itself on emulators and userdebug builds, else su.
adb root >/dev/null 2>&1 && adb wait-for-device >/dev/null 2>&1 || true
if [[ "$(adb shell id -u | tr -d '\r')" == "0" ]]; then
    ROOT=adbd
elif adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r' | grep -qx 0; then
    ROOT=su
else
    echo "[!] No root on this device. Use an emulator image without Google Play" >&2
    echo "    (adb root works there), or a rooted phone." >&2
    exit 1
fi
as_root() {
    if [[ $ROOT == adbd ]]; then adb shell "$1"; else adb shell "su -c '$1'"; fi
}

if [[ $PERSIST -eq 1 ]]; then
    if (( SDK >= 34 )); then
        echo "[!] --persist cannot work on Android 14+: the APEX store is read-only." >&2
        echo "    Run without --persist (re-run after each reboot), or use a Magisk" >&2
        echo "    module such as Cert-Fixer on a rooted phone." >&2
        exit 1
    fi
    [[ $ROOT == adbd ]] || { echo "[!] --persist needs adb root (emulator). On a phone use a Magisk module." >&2; exit 1; }
    adb remount >/dev/null 2>&1 || {
        echo "[!] adb remount failed. Relaunch the emulator with -writable-system." >&2
        exit 1
    }
    adb push "$CERT" /system/etc/security/cacerts/ >/dev/null
    as_root "chmod 644 /system/etc/security/cacerts/$HASH.0"
    adb reboot
    echo "[+] Installed permanently. Device rebooting."
    exit 0
fi

cat >"$TMP/inject.sh" <<INJECT
SYS=/system/etc/security/cacerts
APEX=/apex/com.android.conscrypt/cacerts
STAGE=/data/local/tmp/rice-cacerts
fail() { echo "inject: \$1" >&2; rm -rf \$STAGE; exit 1; }
rm -rf \$STAGE && mkdir -p -m 700 \$STAGE || fail "cannot create \$STAGE"
# Start from what apps trust now: the APEX store on 14+, /system before.
if [ -d \$APEX ]; then cp \$APEX/* \$STAGE/; else cp \$SYS/* \$STAGE/; fi || fail "cannot copy the current CA store"
cp /data/local/tmp/$HASH.0 \$STAGE/ || fail "cannot stage the new CA"
# A second run reuses the tmpfs from the first instead of stacking another.
# Stop before anything is bind-mounted over the live store if the tmpfs or
# the copy fails; an empty tmpfs is unmounted so /system's own store returns.
grep -q " \$SYS tmpfs " /proc/mounts || mount -t tmpfs tmpfs \$SYS || fail "cannot mount a tmpfs on \$SYS"
cp \$STAGE/* \$SYS/ || { umount \$SYS 2>/dev/null; fail "cannot copy the CA store into \$SYS"; }
chown root:root \$SYS/*
chmod 644 \$SYS/*
chcon u:object_r:system_file:s0 \$SYS/* 2>/dev/null
if [ -d \$APEX ]; then
    for Z in \$(pidof zygote zygote64); do
        nsenter --mount=/proc/\$Z/ns/mnt -- /bin/mount --bind \$SYS \$APEX
        for P in \$(ps -o PID -P \$Z | grep -v PID); do
            nsenter --mount=/proc/\$P/ns/mnt -- /bin/mount --bind \$SYS \$APEX &
        done
    done
    wait
fi
rm -rf \$STAGE /data/local/tmp/$HASH.0 /data/local/tmp/rice-ca-inject.sh
echo ok
INJECT

adb push "$CERT" "/data/local/tmp/$HASH.0" >/dev/null
adb push "$TMP/inject.sh" /data/local/tmp/rice-ca-inject.sh >/dev/null
if as_root "sh /data/local/tmp/rice-ca-inject.sh" | tr -d '\r' | grep -qx ok; then
    echo "[+] Trusted system-wide until the next reboot."
    echo "    Force-stop the target app (adb shell am force-stop <pkg>) so it reloads its trust store."
else
    echo "[!] Injection failed. Run with bash -x to see where." >&2
    exit 1
fi
CAHELPER
)"

# ---------------------------------------------------------------------------
# Helper: frida-server-up
# ---------------------------------------------------------------------------
FRIDA_PUSH_HELPER="$(cat <<'FRIDAPUSH'
#!/usr/bin/env bash
# android-re-wrapper: push and start the frida-server matching your Frida
#
#   frida-server-up            download if needed, push, start, check it answers
#   frida-server-up --stop     stop it
#   frida-server-up --status   is it running, and which version?
#
# frida-server must match the client's Frida version exactly and the device's
# CPU. This reads both, caches downloads in ~/.cache/frida-server, and starts
# it as root (adb root on emulators, su on rooted phones).
set -euo pipefail

command -v adb   >/dev/null 2>&1 || { echo "adb not found" >&2; exit 1; }
command -v frida >/dev/null 2>&1 || { echo "frida not found (pipx install frida-tools)" >&2; exit 1; }
adb get-state >/dev/null 2>&1 || { echo "[!] No device found. Check: adb devices" >&2; exit 1; }

REMOTE=/data/local/tmp/frida-server
adb root >/dev/null 2>&1 && adb wait-for-device >/dev/null 2>&1 || true
if [[ "$(adb shell id -u | tr -d '\r')" == "0" ]]; then
    as_root() { adb shell "$1"; }
elif adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r' | grep -qx 0; then
    as_root() { adb shell "su -c '$1'"; }
else
    echo "[!] frida-server needs root. Use an emulator image without Google Play," >&2
    echo "    a rooted phone, or embed frida-gadget in the APK instead." >&2
    exit 1
fi

case "${1:-}" in
    --stop)
        as_root "pkill -f $REMOTE" >/dev/null 2>&1 || true
        echo "[+] frida-server stopped."; exit 0 ;;
    --status)
        if as_root "pidof frida-server" >/dev/null 2>&1; then
            echo "[+] running: $(adb shell "$REMOTE --version" 2>/dev/null | tr -d '\r')  (client: $(frida --version))"
        else
            echo "[-] not running"
        fi
        exit 0 ;;
    "") ;;
    *) echo "usage: frida-server-up [--stop|--status]" >&2; exit 2 ;;
esac

VER="$(frida --version)"
ABI="$(adb shell getprop ro.product.cpu.abi | tr -d '\r')"
case "$ABI" in
    arm64-v8a)           ARCH=arm64 ;;
    armeabi-v7a|armeabi) ARCH=arm ;;
    x86_64)              ARCH=x86_64 ;;
    x86)                 ARCH=x86 ;;
    *) echo "[!] Unknown device ABI: $ABI" >&2; exit 1 ;;
esac
echo "[*] Frida ${VER}, device ${ABI}"

CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/frida-server"
BIN="$CACHE/frida-server-${VER}-android-${ARCH}"
if [[ ! -x "$BIN" ]]; then
    mkdir -p "$CACHE"
    URL="https://github.com/frida/frida/releases/download/${VER}/frida-server-${VER}-android-${ARCH}.xz"
    echo "[*] Downloading $URL"
    curl -fsSL --retry 3 "$URL" -o "$BIN.xz" || { echo "[!] Download failed" >&2; rm -f "$BIN.xz"; exit 1; }
    xz -d -f "$BIN.xz" && chmod 755 "$BIN"
fi

# Restart cleanly: an older server left running would answer instead.
as_root "pkill -f $REMOTE" >/dev/null 2>&1 || true
adb push "$BIN" "$REMOTE" >/dev/null
as_root "chmod 755 $REMOTE"
# Redirect on the device: a daemon holding the shell's stdio keeps adb shell open.
as_root "$REMOTE -D >/dev/null 2>&1 </dev/null" >/dev/null 2>&1 || true

for _ in 1 2 3 4 5 6 7 8 9 10; do
    if frida-ps -U >/dev/null 2>&1; then
        echo "[+] frida-server ${VER} is running. Try: frida-ps -Uai"
        exit 0
    fi
    sleep 1
done
echo "[!] frida-server was pushed but is not answering. On the device, check: $REMOTE --version" >&2
exit 1
FRIDAPUSH
)"

# ===========================================================================
#  GROUP: core
# ===========================================================================
# Every group downloads into $STAGE and writes wrappers into $AND_BIN, so they
# must exist whichever groups were chosen (--only static, --skip core).
run mkdir -p "$AND_ROOT" "$AND_BIN" "$STAGE"

if want core; then
    step "Core: base packages"

    apt_install "base" build-essential git curl wget unzip zip jq \
        python3 python3-dev python3-venv python3-pip pipx \
        ca-certificates sqlite3 xxd file

    step "Core: Java"
    # jadx, apktool, uber-apk-signer and Ghidra are all JVM applications.
    # 21 is the current LTS and what Ghidra targets.
    apt_install "java" openjdk-21-jdk
    if ! have java; then
        apt_install "java-fallback" default-jdk
    fi

    step "Core: Android platform tools"
    # The distro adb is usually fine and tracks the platform well enough.
    # If you need a bleeding-edge adb, the SDK cmdline-tools in the "device"
    # group installs its own and takes precedence on PATH.
    apt_install "platform-tools" adb fastboot android-sdk-platform-tools-common

    step "Core: device interaction"
    apt_install "device" scrcpy usbutils

    run mkdir -p "$AND_ROOT" "$AND_BIN" "$STAGE"

    if ! printf '%s' ":$ORIG_PATH:" | grep -q ":$AND_BIN:"; then
        warn "$AND_BIN is not on your shell's PATH - adding it to your shell startup files."
        for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
            [[ -f "$rc" ]] || continue
            grep -q '\.local/bin' "$rc" && continue
            if [[ $DRY_RUN -eq 0 ]]; then
                printf '\n# Added by install-android-re.sh: pipx apps and the RE wrappers live here.\nexport PATH="$HOME/.local/bin:$PATH"\n' >>"$rc"
                info "added ~/.local/bin to PATH in ${rc/#$HOME/\~}"
            fi
        done
        note "~/.local/bin was not on your PATH; it has been added to your shell startup files. Open a new terminal (or run: exec \$SHELL) for jadx, apktool, frida-server-up and the other tools to be found."
    fi

    have pipx && run pipx ensurepath >/dev/null 2>&1 || true

    # udev rules so adb sees a physical device without sudo.
    if [[ ! -f /etc/udev/rules.d/51-android.rules ]]; then
        if ask "Install udev rules so adb sees USB devices without sudo?" "Y"; then
            if [[ $DRY_RUN -eq 0 ]]; then
                $SUDO mkdir -p /etc/udev/rules.d
                $SUDO tee /etc/udev/rules.d/51-android.rules >/dev/null <<'UDEV'
# Android devices — adb/fastboot access for the plugdev group.
SUBSYSTEM=="usb", ATTR{idVendor}=="18d1", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="04e8", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="22b8", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="2717", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="2a70", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="12d1", MODE="0664", GROUP="plugdev"
SUBSYSTEM=="usb", ATTR{idVendor}=="0bb4", MODE="0664", GROUP="plugdev"
UDEV
                $SUDO udevadm control --reload-rules || true
                $SUDO usermod -aG plugdev "$USER" || true
                ok "udev rules installed"
                note "You were added to the 'plugdev' group. Log out and back in before adb sees a USB device as a normal user."
            fi
        fi
    else
        skip "already present: /etc/udev/rules.d/51-android.rules"
    fi
fi

# ===========================================================================
#  GROUP: static
# ===========================================================================
if want static; then
    step "Static: jadx"
    # The distro jadx lags badly and jadx moves fast on obfuscated apps, so
    # prefer the upstream release and fall back to apt only if that fails.
    if have jadx && [[ ! -d "$AND_ROOT/jadx" ]]; then
        skip "already present: jadx ($(command -v jadx))"
        ALREADY+=("jadx")
    elif [[ -d "$AND_ROOT/jadx" ]]; then
        skip "already present: jadx ($AND_ROOT/jadx)"
        ALREADY+=("jadx")
    else
        JADX_URL="$(gh_latest_asset skylot/jadx 'jadx-[0-9].*\.zip$')"
        if [[ -n "$JADX_URL" && $DRY_RUN -eq 0 ]]; then
            info "Downloading jadx from upstream…"
            mkdir -p "$AND_ROOT/jadx"
            if curl -fsSL "$JADX_URL" -o "$STAGE/jadx.zip" \
               && unzip -qo "$STAGE/jadx.zip" -d "$AND_ROOT/jadx"; then
                chmod +x "$AND_ROOT/jadx/bin/"* 2>/dev/null || true
                ln -sf "$AND_ROOT/jadx/bin/jadx"     "$AND_BIN/jadx"
                ln -sf "$AND_ROOT/jadx/bin/jadx-gui" "$AND_BIN/jadx-gui"
                rm -f "$STAGE/jadx.zip"
                ok "jadx installed to $AND_ROOT/jadx"
                INSTALLED+=("jadx")
            else
                # Leave no half-made directory: it would read as "already
                # present" on every later run and upstream jadx never retried.
                rm -rf -- "${AND_ROOT:?}/jadx"
                rm -f "$STAGE/jadx.zip"
                warn "jadx download failed — falling back to apt"
                apt_install "jadx" jadx
            fi
        else
            apt_install "jadx" jadx
        fi
    fi

    # Catppuccin Mocha for jadx-gui, matching the rice (window, code colours,
    # and methods/parameters/fields coloured apart). Upstream jadx only.
    JADX_THEME="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/add-jadx-theme.sh"
    if [[ -d "$AND_ROOT/jadx" && -x "$JADX_THEME" && $DRY_RUN -eq 0 ]]; then
        info "jadx theme (add-jadx-theme.sh)"
        AND_ROOT="$AND_ROOT" "$JADX_THEME" \
            || warn "jadx theme not applied - jadx works as normal; see add-jadx-theme.sh"
    fi

    step "Static: apktool"
    if have apktool; then
        skip "already present: apktool ($(command -v apktool))"
        ALREADY+=("apktool")
    else
        APKTOOL_URL="$(gh_latest_asset iBotPeaches/Apktool 'apktool_.*\.jar$')"
        if [[ -n "$APKTOOL_URL" && $DRY_RUN -eq 0 ]]; then
            mkdir -p "$AND_ROOT/apktool"
            if curl -fsSL "$APKTOOL_URL" -o "$AND_ROOT/apktool/apktool.jar"; then
                write_wrapper "$AND_BIN/apktool" \
"#!/usr/bin/env bash
# android-re-wrapper: apktool
exec java -jar ${AND_ROOT}/apktool/apktool.jar \"\$@\"" \
                    "apktool"
            else
                warn "apktool download failed — falling back to apt"
                apt_install "apktool" apktool
            fi
        else
            apt_install "apktool" apktool
        fi
    fi

    step "Static: smali / dex2jar"
    # Neither is packaged on Ubuntu (Kali has both). dex2jar's own release
    # bundles smali and baksmali as d2j-smali / d2j-baksmali, so one pinned,
    # checksummed download covers all three. Wrappers rather than symlinks:
    # the d2j scripts find their jars relative to their own location.
    D2J_VER="2.4"
    D2J_SHA="ee7c45eb3c1d2474a6145d8d447e651a736a22d9664b6d3d3be5a5a817dda23a"
    D2J_HOME="$AND_ROOT/dex-tools-v${D2J_VER}"
    if have d2j-dex2jar; then
        skip "already present: dex2jar ($(command -v d2j-dex2jar))"; ALREADY+=("dex2jar")
    elif pkg_available dex2jar; then
        apt_install "smali" dex2jar smali
    elif [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  fetch dex-tools v%s -> %s\n' "$C_YELLOW" "$C_RESET" "$D2J_VER" "$D2J_HOME"
    else
        D2J_ZIP="$(mktemp --suffix=.zip)"
        if curl -fsSL --retry 3 -o "$D2J_ZIP" \
               "https://github.com/pxb1988/dex2jar/releases/download/v${D2J_VER}/dex-tools-v${D2J_VER}.zip" \
           && [[ "$(sha256sum "$D2J_ZIP" | cut -d' ' -f1)" == "$D2J_SHA" ]] \
           && unzip -qo "$D2J_ZIP" -d "$AND_ROOT"; then
            chmod +x "$D2J_HOME"/*.sh
            ok "dex2jar ${D2J_VER} unpacked to $D2J_HOME"
            INSTALLED+=("dex2jar")
        else
            warn "Could not fetch dex2jar (or its checksum did not match)"; FAILED+=("dex2jar")
        fi
        rm -f "$D2J_ZIP"
    fi
    if [[ -x "$D2J_HOME/d2j-dex2jar.sh" ]]; then
        for pair in d2j-dex2jar:d2j-dex2jar baksmali:d2j-baksmali smali:d2j-smali; do
            have "${pair%%:*}" && [[ ! -f "$AND_BIN/${pair%%:*}" ]] && continue
            write_wrapper "$AND_BIN/${pair%%:*}" "#!/usr/bin/env bash
# android-re-wrapper: ${pair%%:*} (from dex2jar ${D2J_VER})
exec \"${D2J_HOME}/${pair#*:}.sh\" \"\$@\"" "${pair%%:*}"
        done
    fi

    step "Static: analysis tooling"
    # APKiD  — "PEiD for APKs": detects packers, obfuscators, anti-debug.
    # apkleaks — regexes the decompiled app for endpoints, keys, secrets.
    # androguard — the library everything else is built on; also a CLI.
    # quark-engine — scores behaviour against known malicious patterns.
    pipx_install apkid        apkid
    pipx_install apkleaks     apkleaks
    pipx_install androguard   androguard
    pipx_install quark-engine quark-engine

    step "Static: uber-apk-signer"
    # Repacked APKs must be re-signed before they will install. This wraps
    # zipalign + apksigner and handles debug-key generation for you.
    if have uber-apk-signer; then
        skip "already present: uber-apk-signer"
        ALREADY+=("uber-apk-signer")
    else
        UAS_URL="$(gh_latest_asset patrickfav/uber-apk-signer 'uber-apk-signer-.*\.jar$')"
        if [[ -n "$UAS_URL" && $DRY_RUN -eq 0 ]]; then
            mkdir -p "$AND_ROOT/uber-apk-signer"
            if curl -fsSL "$UAS_URL" -o "$AND_ROOT/uber-apk-signer/uas.jar"; then
                write_wrapper "$AND_BIN/uber-apk-signer" \
"#!/usr/bin/env bash
# android-re-wrapper: uber-apk-signer
exec java -jar ${AND_ROOT}/uber-apk-signer/uas.jar \"\$@\"" \
                    "uber-apk-signer"
            else
                warn "uber-apk-signer download failed"
                FAILED+=("uber-apk-signer")
            fi
        fi
    fi

    # -- Apps that are not really Java. jadx shows a near-empty shell for them:
    #    the logic lives in a bytecode blob or a native library instead.
    step "Static: React Native (hermes-dec)"
    # Hermes bytecode in assets/index.android.bundle -> readable pseudo-JS.
    pipx_install hermes-dec hermes-dec

    step "Static: Unity (Cpp2IL)"
    # IL2CPP games: libil2cpp.so + global-metadata.dat -> C# type and method
    # names, as DLLs dnSpy/ILSpy can read, or a Ghidra script that names
    # every function in libil2cpp.so.
    if have cpp2il; then
        skip "already present: cpp2il"; ALREADY+=("cpp2il")
    elif [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  fetch Cpp2IL -> %s\n' "$C_YELLOW" "$C_RESET" "$AND_BIN/cpp2il"
    else
        C2I_JSON="$(curl -fsSL 'https://api.github.com/repos/SamboyCoding/Cpp2IL/releases?per_page=1' 2>/dev/null || true)"
        C2I_URL="$(jq -r '.[0].assets[] | select(.name | endswith("-Linux")) | .browser_download_url' <<<"$C2I_JSON" 2>/dev/null || true)"
        C2I_SHA="$(jq -r '.[0].assets[] | select(.name | endswith("-Linux")) | .digest // ""' <<<"$C2I_JSON" 2>/dev/null || true)"
        C2I_SHA="${C2I_SHA#sha256:}"
        C2I_TMP="$(mktemp)"
        if [[ -n "$C2I_URL" ]] && curl -fsSL --retry 3 "$C2I_URL" -o "$C2I_TMP" \
           && sha_ok "$C2I_TMP" "$C2I_SHA" "Cpp2IL"; then
            install -m 755 "$C2I_TMP" "$AND_BIN/cpp2il"
            ok "Cpp2IL -> $AND_BIN/cpp2il"; INSTALLED+=("cpp2il")
        else
            warn "Could not fetch Cpp2IL (or its checksum did not match)"; FAILED+=("cpp2il")
        fi
        rm -f "$C2I_TMP"
    fi

    step "Static: Flutter (blutter)"
    # Flutter apps compile Dart to lib/arm64-v8a/libapp.so. blutter recovers
    # class, function and object-pool names from it and writes a Frida
    # script with ready-made hooks. It builds a helper for each Dart version
    # it meets, on first use, so it needs a C++ toolchain (gcc 13+).
    apt_install "blutter-deps" python3-pyelftools python3-requests git cmake \
        ninja-build build-essential pkg-config libicu-dev libcapstone-dev
    git_clone_or_pull "https://github.com/worawit/blutter.git" \
                      "$AND_ROOT/blutter" "blutter" || true
    write_wrapper "$AND_BIN/blutter" '#!/usr/bin/env bash
# android-re-wrapper: blutter (Flutter libapp.so analyser)
#   usage: blutter <app>/lib/arm64-v8a <out_dir>
exec python3 "'"$AND_ROOT"'/blutter/blutter.py" "$@"' "blutter"
fi

# ===========================================================================
#  GROUP: dynamic
# ===========================================================================
if want dynamic; then
    step "Dynamic: Frida"
    pipx_install frida-tools frida-tools

    step "Dynamic: objection"
    # Frida without writing Frida scripts: SSL pinning bypass, root detection
    # bypass, keystore dumping, heap search, all from a REPL.
    #
    # objection drives Frida too, and frida-server on the device must match
    # the client's Frida version exactly. In its own pipx environment it pulls
    # its own Frida, which drifts from frida-tools' and leaves one of the two
    # unable to talk to the device. So it goes INTO frida-tools' environment:
    # one Frida, one frida-server to match.
    if pipx_have objection; then
        warn "objection has its own pipx environment, so its Frida can differ from frida-tools'."
        if ask "Move objection into frida-tools' environment (one shared Frida)?" "Y"; then
            if [[ $DRY_RUN -eq 1 ]]; then
                printf '    %s[dry]%s  pipx uninstall objection\n' "$C_YELLOW" "$C_RESET"
            else
                pipx uninstall objection >/dev/null 2>&1 && ok "Removed the separate objection environment"
            fi
        fi
    fi
    if pipx_have objection; then
        skip "objection left in its own environment"; ALREADY+=("objection")
    elif ! pipx_have frida-tools; then
        warn "frida-tools is not installed, so objection has nowhere to go"; FAILED+=("objection")
    elif pipx runpip frida-tools show objection >/dev/null 2>&1; then
        skip "already present: objection (in frida-tools' environment)"; ALREADY+=("objection")
    elif [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  pipx inject --include-apps frida-tools objection\n' "$C_YELLOW" "$C_RESET"
    elif pipx inject --include-apps frida-tools objection >/dev/null 2>&1; then
        ok "objection installed alongside frida-tools (Frida $(PATH="$HOME/.local/bin:$PATH" frida --version 2>/dev/null || echo '?'))"
        INSTALLED+=("objection")
    else
        warn "Could not add objection to frida-tools' environment."
        warn "See why with: pipx inject --include-apps frida-tools objection"
        FAILED+=("objection")
    fi

    step "Dynamic: drozer"
    # The tool for exported components. Enumerates activities, services,
    # broadcast receivers and content providers, and lets you invoke them.
    pipx_install drozer drozer
    note "drozer needs its agent APK on the device. Grab drozer-agent.apk from https://github.com/WithSecureLabs/drozer-agent/releases, 'adb install' it, start the agent's embedded server, then: adb forward tcp:31415 tcp:31415 && drozer console connect"

    step "Dynamic: Medusa"
    # A library of ready-made Frida modules, grouped by what they hook.
    git_clone_or_pull "https://github.com/Ch0pin/medusa.git" \
                      "$AND_ROOT/medusa" "Medusa" || true
    if [[ -d "$AND_ROOT/medusa" && $DRY_RUN -eq 0 ]]; then
        note "Medusa is cloned to $AND_ROOT/medusa. Set it up with: cd $AND_ROOT/medusa && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt && .venv/bin/pip install \"frida==\$(frida --version)\" && .venv/bin/python medusa.py — the frida pin keeps Medusa on the same Frida as frida-tools, so one frida-server serves both."
    fi

    step "Dynamic: frida-server-up helper"
    write_wrapper "$AND_BIN/frida-server-up" "$FRIDA_PUSH_HELPER" "frida-server-up"
    note "frida-server must match your Frida version and the device's CPU. 'frida-server-up' does it in one go: downloads the matching build, pushes it, starts it as root and checks it answers. 'frida-server-up --stop' stops it."
fi

# ===========================================================================
#  GROUP: network
# ===========================================================================
if want network; then
    step "Network: mitmproxy"
    pipx_install mitmproxy mitmproxy

    step "Network: Burp Suite"
    if have burpsuite || [[ -d /opt/BurpSuiteCommunity ]]; then
        skip "already present: Burp Suite"
        ALREADY+=("burpsuite")
    else
        note "Burp Suite Community is not in Ubuntu's repos and its installer requires accepting PortSwigger's licence, so this script does not fetch it. Download from https://portswigger.net/burp/communitydownload and run the .sh installer yourself. mitmproxy is already installed and covers most of what these labs need."
        DEFERRED+=("Burp Suite — https://portswigger.net/burp/communitydownload")
    fi

    step "Network: CA certificate helper"
    # Android 7+ ignores user-store CAs for app traffic. Getting a proxy CA
    # into the SYSTEM store is the single most common setup blocker, so this
    # wrapper does the hash-rename dance correctly.
    write_wrapper "$AND_BIN/android-install-ca" "$CA_HELPER" "android-install-ca"
fi

# ===========================================================================
#  GROUP: native
# ===========================================================================
if want native; then
    step "Native: radare2 and binutils"
    # Android apps ship native code in lib/<abi>/*.so. Once the Java side
    # stops being interesting, this is where the logic lives.
    apt_install "native" radare2 binutils binutils-multiarch \
        file xxd gdb-multiarch

    step "Native: Ghidra"
    if have ghidraRun || [[ -d "$AND_ROOT/ghidra" ]] || [[ -d /opt/ghidra ]]; then
        skip "already present: Ghidra"
        ALREADY+=("ghidra")
    else
        warn "Ghidra is not packaged for Ubuntu. Its release zip is ~400 MB."
        if ask "Download Ghidra from GitHub now?" "Y"; then
            GHIDRA_URL="$(gh_latest_asset NationalSecurityAgency/ghidra 'ghidra_.*_PUBLIC_.*\.zip$')"
            if [[ -n "$GHIDRA_URL" && $DRY_RUN -eq 0 ]]; then
                info "Downloading Ghidra (this takes a while)…"
                if curl -fL# "$GHIDRA_URL" -o "$STAGE/ghidra.zip" \
                   && unzip -qo "$STAGE/ghidra.zip" -d "$AND_ROOT"; then
                    GH_DIR="$(find "$AND_ROOT" -maxdepth 1 -type d -name 'ghidra_*' | head -1)"
                    if [[ -n "$GH_DIR" ]]; then
                        ln -sfn "$GH_DIR" "$AND_ROOT/ghidra"
                        ln -sf "$AND_ROOT/ghidra/ghidraRun" "$AND_BIN/ghidra"
                        ok "Ghidra installed to $GH_DIR"
                        INSTALLED+=("ghidra")
                    fi
                    rm -f "$STAGE/ghidra.zip"
                else
                    warn "Ghidra download failed"; FAILED+=("ghidra")
                fi
            fi
        else
            DEFERRED+=("Ghidra — https://github.com/NationalSecurityAgency/ghidra/releases")
        fi
    fi

    GH_HOME=""
    for cand in "$AND_ROOT/ghidra" /opt/ghidra; do
        [[ -f "$cand/ghidraRun" ]] && { GH_HOME="$(readlink -f "$cand")"; break; }
    done
    if [[ -z "$GH_HOME" ]] && have ghidraRun; then
        GH_HOME="$(dirname "$(readlink -f "$(command -v ghidraRun)")")"
    fi
    if [[ -n "$GH_HOME" ]]; then
        step "Native: Ghidra theme (base16 Atelier Dune)"
        install_ghidra_theme "$GH_HOME"
    fi
fi

# ===========================================================================
#  GROUP: device
# ===========================================================================
if want device; then
    step "Device: hardware acceleration (KVM)"
    # Without KVM the emulator falls back to software emulation and is
    # unusably slow. Inside a VM that needs nested virtualisation; on bare
    # metal it just needs VT-x/AMD-V on in the firmware and access to /dev/kvm.
    if [[ ! -e /dev/kvm ]]; then
        warn "/dev/kvm is missing - the emulator will crawl."
        note "No /dev/kvm. On bare metal, turn on VT-x / AMD-V (SVM) in the firmware setup. In a VM, enable nested virtualisation (VMware: VM Settings > Processors > 'Virtualize Intel VT-x/EPT or AMD-V/RVI'). Check with: emulator -accel-check"
    elif [[ -r /dev/kvm && -w /dev/kvm ]]; then
        ok "KVM available and usable"
    else
        warn "/dev/kvm exists but you cannot open it."
        if getent group kvm >/dev/null && ask "Add $(id -un) to the kvm group (takes effect at next login)?" "Y"; then
            if [[ $DRY_RUN -eq 1 ]]; then
                printf '    %s[dry]%s  usermod -aG kvm %s\n' "$C_YELLOW" "$C_RESET" "$(id -un)"
            else
                $SUDO usermod -aG kvm "$(id -un)" && ok "Added to kvm - log out and back in"
            fi
        fi
    fi

    step "Device: Android SDK command-line tools"
    if have sdkmanager || [[ -x "$AND_ROOT/android-sdk/cmdline-tools/latest/bin/sdkmanager" ]]; then
        skip "already present: sdkmanager"
        ALREADY+=("cmdline-tools")
    else
        warn "The Android SDK requires accepting Google's licence terms."
        warn "This script downloads the tools but will NOT accept them for you."
        if ask "Download the SDK command-line tools?" "Y"; then
            SDK_ROOT="$AND_ROOT/android-sdk"
            SDK_URL="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"
            if [[ $DRY_RUN -eq 0 ]]; then
                mkdir -p "$SDK_ROOT/cmdline-tools"
                if curl -fL# "$SDK_URL" -o "$STAGE/cmdline-tools.zip" \
                   && unzip -qo "$STAGE/cmdline-tools.zip" -d "$SDK_ROOT/cmdline-tools"; then
                    rm -rf -- "${SDK_ROOT:?}/cmdline-tools/latest"
                    mv -f "$SDK_ROOT/cmdline-tools/cmdline-tools" \
                          "$SDK_ROOT/cmdline-tools/latest" 2>/dev/null || true
                    rm -f "$STAGE/cmdline-tools.zip"
                    ok "SDK command-line tools at $SDK_ROOT"
                    INSTALLED+=("cmdline-tools")
                    note "Add to your shell rc: export ANDROID_HOME=\"$SDK_ROOT\" and add \$ANDROID_HOME/cmdline-tools/latest/bin, \$ANDROID_HOME/platform-tools and \$ANDROID_HOME/emulator to PATH."
                    note "YOU must accept Google's SDK licences before the tools will install anything: sdkmanager --licenses. Then, for a rootable test device: sdkmanager 'platform-tools' 'emulator' 'system-images;android-34;default;x86_64' && avdmanager create avd -n test -k 'system-images;android-34;default;x86_64'. Use a 'default' image: adb root works on it out of the box. Google Play images give you no root until you patch them with rootAVD (installed below); after that android-install-ca and frida-server-up work there too. Any API level is fine: android-install-ca handles Android 14+'s APEX trust store."
                else
                    warn "SDK download failed"; FAILED+=("cmdline-tools")
                fi
            fi
        else
            DEFERRED+=("Android SDK cmdline-tools — https://developer.android.com/studio#command-tools")
        fi
    fi

    step "Device: rootAVD"
    # Roots an emulator image with Magisk by patching its ramdisk - including
    # the Google Play images, which otherwise give you no root at all. Then
    # frida-server-up and android-install-ca work there too.
    git_clone_or_pull "https://gitlab.com/newbit/rootAVD.git" \
                      "$AND_ROOT/rootAVD" "rootAVD" || true
    if [[ -d "$AND_ROOT/rootAVD" && $DRY_RUN -eq 0 ]]; then
        note "rootAVD is at $AND_ROOT/rootAVD. With the emulator running: cd $AND_ROOT/rootAVD && ./rootAVD.sh ListAllAVDs, then run the command it prints for your image (it patches that image's ramdisk.img). Cold-boot the AVD afterwards and open the Magisk app once to finish."
    fi

    step "Device: Waydroid"
    if have waydroid; then
        skip "already present: waydroid"
        ALREADY+=("waydroid")
    else
        note "Waydroid runs Android in a container on Linux — faster than the emulator, but it needs a Wayland session and getting root/Magisk into it is more work than a writable-system AVD. Only worth it if the emulator is too slow for you. See https://docs.waydro.id/"
        DEFERRED+=("Waydroid — https://docs.waydro.id/")
    fi
fi

# ===========================================================================
#  GROUP: mobsf
# ===========================================================================
if want mobsf; then
    step "MobSF: Mobile Security Framework"
    if [[ -d "$AND_ROOT/mobsf" ]]; then
        skip "already present: MobSF ($AND_ROOT/mobsf)"
        ALREADY+=("mobsf")
    else
        warn "MobSF is an automated static+dynamic analysis framework."
        warn "It is a triage and reporting tool, not a replacement for jadx."
        warn "Docker image is several GB."
        if ask "Set up MobSF via Docker?" "N"; then
            apt_install "docker" docker.io
            if [[ $DRY_RUN -eq 0 ]]; then
                $SUDO docker pull opensecurity/mobile-security-framework-mobsf:latest \
                    && { mkdir -p "$AND_ROOT/mobsf"; ok "MobSF image pulled"; } \
                    || { warn "docker pull failed"; FAILED+=("mobsf"); }
                note "Run MobSF with: sudo docker run -it --rm -p 8000:8000 opensecurity/mobile-security-framework-mobsf:latest — then open http://localhost:8000"
            fi
        else
            DEFERRED+=("MobSF — docker pull opensecurity/mobile-security-framework-mobsf")
        fi
    fi
fi

# ===========================================================================
#                          VERIFICATION
# ===========================================================================
step "Verifying installation"
printf '\n'
CHECK_FAIL=0
check() {
    local bin="$1" label="${2:-$1}"
    if have "$bin"; then
        printf '    %-18s %sok%s   %s\n' "$label" "$C_GREEN" "$C_RESET" "$(command -v "$bin")"
    else
        printf '    %-18s %sMISSING%s\n' "$label" "$C_RED" "$C_RESET"
        CHECK_FAIL=1
    fi
}

want core    && { check java "java"; check adb "adb"; check scrcpy "scrcpy"; }
want static  && { check jadx "jadx"; check apktool "apktool"; check d2j-dex2jar "dex2jar"; }
want dynamic && { check frida "frida"; check objection "objection"; check drozer "drozer"; check frida-server-up "frida-server-up"; }
want network && { check mitmproxy "mitmproxy"; check android-install-ca "ca-helper"; }
want native  && { check radare2 "radare2"; }

# ===========================================================================
#                          SUMMARY
# ===========================================================================
[[ ${#ALREADY[@]}   -gt 0 ]] && { step "Already present (skipped)"; printf '%s\n' "${ALREADY[@]}"   | sort -u | sed 's/^/    /'; }
[[ ${#INSTALLED[@]} -gt 0 ]] && { step "Installed this run";        printf '%s\n' "${INSTALLED[@]}" | sort -u | sed 's/^/    /'; }

if [[ ${#FAILED[@]} -gt 0 ]]; then
    step "Failed"
    printf '%s\n' "${FAILED[@]}" | sort -u | sed 's/^/    /'
    info "Re-run the script to retry — anything that succeeded is detected and left alone."
fi

if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    step "Packages not found in your repositories"
    printf '%s\n' "${MISSING_PKGS[@]}" | sort -u | sed 's/^/    /'
    info "Some of these live in Ubuntu's 'universe' component:"
    info "    sudo add-apt-repository universe && sudo apt update"
fi

[[ ${#DEFERRED[@]} -gt 0 ]] && { step "Declined or deferred"; printf '%s\n' "${DEFERRED[@]}" | sed 's/^/    /'; }

if [[ ${#NOTES[@]} -gt 0 ]]; then
    step "Things you should know"
    for n in "${NOTES[@]}"; do
        printf '    %s•%s %s\n\n' "$C_YELLOW" "$C_RESET" "$n"
    done
fi

cat <<FINAL

${C_ACC}============================================================${C_RESET}
${C_BOLD}  Done.${C_RESET}
${C_ACC}============================================================${C_RESET}

  ${C_BOLD}First look at an APK${C_RESET}

    jadx-gui app.apk                 read the Java, start at the manifest
    apktool d app.apk -o app_src     resources + smali, and repackaging
    apkid app.apk                    packed? obfuscated? anti-debug?
    apkleaks -f app.apk              endpoints, keys, secrets

  ${C_BOLD}On a device${C_RESET}

    adb shell pm list packages -3    third-party packages
    frida-server-up                  matching frida-server, pushed and running
    objection -n <pkg> start         runtime exploration REPL
    drozer console connect           exported component attack surface

  ${C_BOLD}Intercepting traffic${C_RESET}

    mitmproxy --mode regular
    android-install-ca ~/.mitmproxy/mitmproxy-ca-cert.pem   (re-run after a reboot)


FINAL

[[ $CHECK_FAIL -eq 1 ]] && {
    warn "Some binaries above are missing. If they were just installed, open a"
    warn "new shell (or run 'hash -r') so PATH and the command cache refresh."
}

exit 0
