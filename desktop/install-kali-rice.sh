#!/usr/bin/env bash
# ============================================================================
#  Kali Linux XFCE Rice Installer
#  ---------------------------------------------------------------------------
#  Target : Kali Linux Rolling, XFCE + Xfwm, X11, inside VMware
#  Goal   : Polished dark cyberpunk desktop that stays FAST in a VM.
#
#  Xfwm remains the window manager. Nothing is removed, nothing is replaced.
#  Polybar / Rofi / Picom / Dunst are layered on top of a normal XFCE session.
#
#  Every file this script touches is backed up first, into a timestamped
#  directory under ~/.rice-backups/.
#
#  Usage:
#      chmod +x install-kali-rice.sh
#      ./install-kali-rice.sh              # interactive
#      ./install-kali-rice.sh -y           # assume yes to all prompts
#      ./install-kali-rice.sh --upgrade    # also run apt full-upgrade
#      ./install-kali-rice.sh --no-font-download
#      ./install-kali-rice.sh --help
# ============================================================================

set -Eeuo pipefail

RICE_VERSION="1.0"

# ---------------------------------------------------------------------------
# Palette (single source of truth — mirrored into every config below)
# ---------------------------------------------------------------------------
#  Monochrome mint-green on near-black. Green carries the whole theme;
#  red and amber appear only for errors and warnings.
#
#   bg       #0d120f    near-black, faint green cast
#   bg-alt   #151b17    panels, input bars, selections
#   bg-sel   #1c2620    selected row
#   line     #26332c    borders, dividers
#   muted    #66786e    de-emphasised text
#   fg       #cdd6d1    body text
#
#   accent   #3ee094    PRIMARY mint green — prompts, borders, highlights
#   bright   #7ef7c0    hover / bright accent
#   green    #7ee787    secondary green
#   mint     #5ec99a    tertiary green
#
#   red      #ff7b72    errors, critical notifications
#   yellow   #e3b341    warnings, git dirty state
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Options
# ---------------------------------------------------------------------------
ASSUME_YES=0
DO_FULL_UPGRADE=0
ALLOW_FONT_DOWNLOAD=1
ALLOW_ROOT=0

usage() {
    cat <<'USAGE'
Kali XFCE Rice Installer

  -y, --yes                Assume "yes" for every prompt (non-interactive).
      --upgrade            Also run "apt full-upgrade" (off by default:
                           on Kali rolling a full upgrade is a big, slow and
                           occasionally disruptive operation — your call).
      --no-font-download   Never download a Nerd Font from GitHub. Icons in
                           Polybar/Starship/Kitty may then render as boxes.
      --allow-root         Rice the root account without asking. Only correct
                           if you actually log into the desktop AS root, which
                           is common on a throwaway Kali VM. Everything lands
                           in /root and applies to root's session only.
  -h, --help               Show this help.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)            ASSUME_YES=1 ;;
        --upgrade)           DO_FULL_UPGRADE=1 ;;
        --no-font-download)  ALLOW_FONT_DOWNLOAD=0 ;;
        --allow-root)        ALLOW_ROOT=1 ;;
        -h|--help)           usage; exit 0 ;;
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

NOTES=()
note() { NOTES+=("$1"); }

trap 'err "Failed on line ${LINENO}: ${BASH_COMMAND}"; err "Your backup (if any) is in: ${BACKUP_DIR:-<not created yet>}"' ERR

ask() {
    # ask "question" "Y"|"N"  -> returns 0 for yes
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

# ---------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------
cat <<BANNER

${C_ACC}============================================================${C_RESET}
${C_BOLD}         KALI XFCE RICE INSTALLER  v${RICE_VERSION}${C_RESET}
${C_ACC}============================================================${C_RESET}

  Desktop     XFCE / Xfwm (kept as the window manager)
              Polybar, Rofi, Picom, Dunst, Feh
  Terminal    Kitty, Zsh, Starship, tmux
  CLI         eza, vivid, bat, fzf, zoxide, ripgrep, fd, btop, fastfetch,
              broot, dust
  Look        Papirus-Dark icons, dark GTK/Xfwm theme, Nerd Font
  VMware      open-vm-tools, open-vm-tools-desktop

  Xfwm stays the window manager. Mouse move/resize/minimise/maximise
  keep working exactly as they do now. Nothing is uninstalled.

BANNER

# ---------------------------------------------------------------------------
# 1. Safety checks
# ---------------------------------------------------------------------------
step "Pre-flight checks"

# ---------------------------------------------------------------------------
#  Who are we, and is that the account that will use this desktop?
#
#  Running as root is legitimate on a Kali VM where you log into XFCE as root.
#  What is NOT legitimate is `sudo ./install-kali-rice.sh` from a normal user:
#  that writes the entire rice into /root, leaves the calling user's desktop
#  untouched, and looks exactly like success. The two cases are told apart by
#  SUDO_USER, which sudo sets and a real root login does not.
# ---------------------------------------------------------------------------
RUN_USER="$(id -un)"
RUN_HOME="$HOME"

if [[ ${EUID} -eq 0 ]]; then
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        err "You ran this with sudo from the account '${SUDO_USER}'."
        err ""
        err "This script configures a home directory, not the system. Under sudo"
        err "that home is /root, so the whole rice would be installed for root"
        err "and ${SUDO_USER}'s desktop would not change at all."
        err ""
        err "Run it as yourself instead — it asks for sudo only where it needs it:"
        err "    ./install-kali-rice.sh"
        err ""
        err "If you really do log into the desktop as root, run it from a root"
        err "shell (su - / a root login), or pass --allow-root."
        exit 1
    fi

    if [[ $ALLOW_ROOT -eq 1 || $ASSUME_YES -eq 1 ]]; then
        ok "Running as root — riceing /root (--allow-root)."
    else
        warn "You are running as root."
        warn "Everything will be installed into ${RUN_HOME} and will apply only"
        warn "to root's desktop session. On a throwaway Kali VM where you log in"
        warn "as root, that is exactly right. If you log in as a normal user,"
        warn "this is not what you want — answer no and re-run as that user."
        ask "Install the rice for the root account?" "Y" || {
            info "Aborted. Re-run as the user whose desktop you actually use."
            exit 1
        }
    fi

    note "The rice was installed for root (${RUN_HOME}). Log into XFCE as root to see it. Other users on this box are unaffected — re-run the script as them to rice their accounts too."
fi

if [[ ! -r /etc/os-release ]]; then
    err "Cannot read /etc/os-release — cannot identify this system."
    exit 1
fi

# shellcheck disable=SC1091
. /etc/os-release

if [[ "${ID:-}" == "kali" ]]; then
    ok "Kali Linux detected: ${PRETTY_NAME:-kali}"
else
    warn "This script is written for Kali Linux."
    warn "Detected: ${PRETTY_NAME:-unknown} (ID=${ID:-unknown})"
    warn "It will probably work on Debian testing/sid, but package names may differ."
    ask "Continue anyway?" "N" || { info "Aborted."; exit 1; }
fi

if ! have apt-get; then
    err "apt-get not found — this is not a Debian-family system."
    exit 1
fi

# Privilege escalation: nothing when already root, sudo otherwise. A minimal
# Kali root install may not even have sudo, and root does not need it.
if [[ ${EUID} -eq 0 ]]; then
    SUDO=""
    ok "Already root — no sudo needed for package installation."
else
    if ! have sudo; then
        err "sudo is not installed, and you are not root."
        err "Install sudo and add yourself to the sudo group, or run from a root shell."
        exit 1
    fi
    SUDO="sudo"
    info "Requesting sudo up front (package installation needs it)…"
    sudo -v
fi

# sudo resets the environment by default, so exporting DEBIAN_FRONTEND is not
# enough — it has to be passed inline. 'env' works whether SUDO is set or not.
export DEBIAN_FRONTEND=noninteractive
APT_ENV=(DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true)

# ---------------------------------------------------------------------------
#  Is dpkg healthy enough to install anything?
#  A half-configured package from an earlier interrupted apt run makes every
#  later install fail with "sub-process /usr/bin/dpkg returned an error code
#  (1)". Catch it here rather than 300 lines in.
# ---------------------------------------------------------------------------
DPKG_AUDIT="$($SUDO dpkg --audit 2>/dev/null || true)"
if [[ -n "$DPKG_AUDIT" ]]; then
    warn "dpkg reports packages in a broken or half-configured state:"
    printf '%s\n' "$DPKG_AUDIT" | sed 's/^/        /' | head -20
    warn "Every package install will fail until this is repaired."
    if ask "Run 'dpkg --configure -a' and 'apt --fix-broken install' now?" "Y"; then
        $SUDO env "${APT_ENV[@]}" dpkg --configure -a             || true
        $SUDO env "${APT_ENV[@]}" apt-get -y --fix-broken install || true
        if [[ -z "$($SUDO dpkg --audit 2>/dev/null || true)" ]]; then
            ok "dpkg repaired."
        else
            warn "dpkg is still unhappy. The script will continue and install"
            warn "what it can, but expect some packages to fail."
            note "dpkg was in a broken state that automatic repair could not fix. Investigate with: sudo dpkg --audit  and  sudo apt-get -f install . Until that is resolved some packages will not install."
        fi
    else
        note "dpkg was left in its broken state by your choice — package installs are likely to fail."
    fi
else
    ok "dpkg state is clean."
fi

# Running out of space mid-install is the other classic dpkg error (1).
ROOT_FREE_MB="$(df -Pm / | awk 'NR==2{print $4}')"
if [[ -n "${ROOT_FREE_MB:-}" ]] && [[ "$ROOT_FREE_MB" -lt 3000 ]]; then
    warn "Only ${ROOT_FREE_MB} MB free on / — this rice needs roughly 2-3 GB."
    warn "dpkg fails with error code (1) when it runs out of space mid-unpack."
    ask "Continue anyway?" "N" || { info "Aborted. Free some space and re-run."; exit 1; }
else
    info "Disk space on /: ${ROOT_FREE_MB:-unknown} MB free."
fi

if [[ -z "${DISPLAY:-}" ]]; then
    warn "No \$DISPLAY set — you appear to be on a TTY or over SSH."
    warn "Package install and file configs will work, but XFCE settings"
    warn "(xfconf) will be skipped. Re-run inside the XFCE session to finish."
fi

if have systemd-detect-virt; then
    VIRT="$(systemd-detect-virt 2>/dev/null || true)"; VIRT="${VIRT:-none}"
    if [[ "$VIRT" == "vmware" ]]; then
        ok "Running inside VMware — VM-friendly defaults will be used."
    else
        info "Virtualisation reported as: $VIRT (VM-friendly defaults used anyway)."
    fi
fi

# ---------------------------------------------------------------------------
# 2. Backup infrastructure
# ---------------------------------------------------------------------------
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_ROOT="$HOME/.rice-backups"
BACKUP_DIR="$BACKUP_ROOT/$TIMESTAMP"
mkdir -p "$BACKUP_DIR"

step "Backup directory"
ok "${BACKUP_DIR/#$HOME/\~}"

# Copy a path into the backup tree, preserving its relative layout.
# Only the FIRST version seen during this run is kept (i.e. the pristine one).
backup_path() {
    local path="$1" rel dest
    [[ -e "$path" ]] || return 0
    rel="${path#"$HOME"/}"
    dest="$BACKUP_DIR/$rel"
    [[ -e "$dest" ]] && return 0
    mkdir -p "$(dirname "$dest")"
    cp -a "$path" "$dest"
    info "backed up: ${path/#$HOME/\~}"
}

# Write stdin to a file, backing up any existing version first.
# Skips the write entirely if the content is already identical (idempotency).
# ---------------------------------------------------------------------------
#  Nerd Font icons are written throughout this script as \uXXXX escapes, not
#  as literal characters, and expanded here when a config is written.
#
#  The reason: the icons live in the Unicode Private Use Area (U+E000-U+F8FF).
#  Plenty of things silently eat that range — web forms, chat clients, some
#  editors and pastebins, clipboard round-trips between OSes. When that
#  happens the script still runs perfectly and every config comes out with the
#  icons simply absent, which looks exactly like a missing font. Keeping the
#  script pure ASCII makes it survive any transport.
#
#  Supports \uXXXX (4 hex) and \u{XXXXX} (braced, for codepoints above FFFF).
# ---------------------------------------------------------------------------
unescape_glyphs() {
    local f="$1"
    if command -v perl >/dev/null 2>&1; then
        perl -CSD -i -pe '
            s/\\u\{([0-9a-fA-F]{1,6})\}/chr(hex($1))/ge;
            s/\\u([0-9a-fA-F]{4})/chr(hex($1))/ge;
        ' "$f" 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c '
import re, sys, io
p = sys.argv[1]
s = io.open(p, encoding="utf-8").read()
s = re.sub(r"\\u\{([0-9a-fA-F]{1,6})\}", lambda m: chr(int(m.group(1), 16)), s)
s = re.sub(r"\\u([0-9a-fA-F]{4})",       lambda m: chr(int(m.group(1), 16)), s)
io.open(p, "w", encoding="utf-8").write(s)
' "$f" 2>/dev/null || true
    fi
}

# ---------------------------------------------------------------------------
#  Undo support. The backup directory only holds files that were REPLACED, so
#  copying it back leaves behind everything the rice created from nothing
#  (autostart entries, the Dunst D-Bus override, helper scripts) and the login
#  shell change. These record what a plain copy cannot know, and undo-rice.sh
#  uses them.
# ---------------------------------------------------------------------------
RICE_STATE_DIR="$HOME/.config/rice"
CREATED_LIST="$RICE_STATE_DIR/created-files.txt"
record_created() {
    mkdir -p "$RICE_STATE_DIR"
    grep -qxF "$1" "$CREATED_LIST" 2>/dev/null || printf '%s\n' "$1" >>"$CREATED_LIST"
}
mkdir -p "$RICE_STATE_DIR/bin"
# The first run's backup is the pre-rice state; later runs back up the rice.
[[ -s "$RICE_STATE_DIR/first-backup" ]] || printf '%s\n' "$BACKUP_DIR" >"$RICE_STATE_DIR/first-backup"
UNDO_SCRIPT="$RICE_STATE_DIR/bin/undo-rice.sh"
cat >"$UNDO_SCRIPT" <<'UNDORICE'
#!/usr/bin/env bash
# Put the desktop back as it was before the rice installer ran.
#   undo-rice.sh              restore from the first run's backup
#   undo-rice.sh <backup-dir> restore from another one in the backups folder
set -u
STATE="$HOME/.config/rice"
BACKUP="${1:-$(cat "$STATE/first-backup" 2>/dev/null || true)}"

# 1. Files the rice created where nothing existed (the backup cannot hold these).
if [ -f "$STATE/created-files.txt" ]; then
    while IFS= read -r f; do
        case "$f" in
            "$HOME"/*) if [ -f "$f" ] || [ -L "$f" ]; then rm -f -- "$f" && echo "removed   ${f#"$HOME"/}"; fi ;;
        esac
    done <"$STATE/created-files.txt"
    rm -f "$STATE/created-files.txt"
fi

# 2. Files the rice replaced.
if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
    (cd "$BACKUP" && find . -mindepth 1 -maxdepth 1 ! -name gnome-dconf.ini \
        -exec cp -a {} "$HOME"/ \;)
    echo "restored  files from $BACKUP"
    [ -f "$BACKUP/gnome-dconf.ini" ] && \
        echo "GNOME/GTK settings: dconf load /org/gnome/ < $BACKUP/gnome-dconf.ini"
else
    echo "No backup directory (${BACKUP:-none recorded}): nothing had to be replaced, or pass one as an argument."
fi

# 3. Notifications back to XFCE's own daemon.
systemctl --user unmask xfce4-notifyd.service >/dev/null 2>&1 || true

# 4. Login shell.
if [ -s "$STATE/original-shell" ]; then
    want="$(cat "$STATE/original-shell")"
    have="$(getent passwd "$(id -un)" | cut -d: -f7)"
    if [ -n "$want" ] && [ "$want" != "$have" ]; then
        echo "Setting your login shell back to $want (may ask for your password)"
        chsh -s "$want" || echo "  that failed - run: chsh -s $want"
    fi
    rm -f "$STATE/original-shell"
fi
rm -f "$STATE/first-backup"
echo "Done. Log out and back in (or reboot) so the session picks it up."
UNDORICE
chmod 755 "$UNDO_SCRIPT"

backup_and_write() {
    local target="$1" mode="${2:-644}" tmp
    tmp="$(mktemp)"
    cat >"$tmp"
    unescape_glyphs "$tmp"
    if [[ -e "$target" ]]; then
        if cmp -s "$tmp" "$target"; then
            info "unchanged: ${target/#$HOME/\~}"
            rm -f "$tmp"
            return 0
        fi
        backup_path "$target"
        warn "replacing existing file (backup taken): ${target/#$HOME/\~}"
    else
        record_created "$target"
    fi
    mkdir -p "$(dirname "$target")"
    cat "$tmp" >"$target"
    rm -f "$tmp"
    chmod "$mode" "$target"
    ok "wrote: ${target/#$HOME/\~}"
}

step "Backing up existing configuration"
for p in \
    "$HOME/.zshrc" \
    "$HOME/.zshenv" \
    "$HOME/.zprofile" \
    "$HOME/.p10k.zsh" \
    "$HOME/.tmux.conf" \
    "$HOME/.config/starship.toml" \
    "$HOME/.config/zsh" \
    "$HOME/.config/polybar" \
    "$HOME/.config/rofi" \
    "$HOME/.config/picom" \
    "$HOME/.config/dunst" \
    "$HOME/.config/kitty" \
    "$HOME/.config/fastfetch" \
    "$HOME/.config/tmux" \
    "$HOME/.config/bat" \
    "$HOME/.config/btop" \
    "$HOME/.config/fd" \
    "$HOME/.config/ripgrep" \
    "$HOME/.config/vivid" \
    "$HOME/.config/gtk-3.0/settings.ini" \
    "$HOME/.config/autostart" \
    "$HOME/.config/xfce4/xfconf"
do
    backup_path "$p"
done
ok "Backup complete."

# ---------------------------------------------------------------------------
# 3. Package lists
# ---------------------------------------------------------------------------
step "Updating package lists"
$SUDO env "${APT_ENV[@]}" apt-get update

# ---------------------------------------------------------------------------
#  Kali is a ROLLING release, and that changes the arithmetic here.
#
#  On Debian stable you can install a new package onto a months-old system and
#  apt resolves it happily. On Kali you frequently cannot: the new package is
#  built against the archive's current libraries, yours are older, and apt
#  stops with unmet dependencies. "apt-get -f install" then ALSO fails, because
#  there is no solution that satisfies the new package while keeping the old
#  libraries in place. The only real fix is to catch the system up first.
#
#  Making --upgrade opt-out rather than opt-in on Kali was the wrong call.
# ---------------------------------------------------------------------------
UPGRADABLE="$(apt-get -s -o Debug::NoLocking=1 full-upgrade 2>/dev/null | grep -c '^Inst ' || true)"
UPGRADABLE="${UPGRADABLE:-0}"

if [[ $DO_FULL_UPGRADE -eq 1 ]]; then
    step "Running full system upgrade (--upgrade was given)"
    $SUDO env "${APT_ENV[@]}" apt-get full-upgrade -y
elif [[ "$UPGRADABLE" -gt 0 ]]; then
    step "This system is behind the Kali rolling archive"
    warn "${UPGRADABLE} package(s) are out of date."
    warn ""
    warn "Kali is a rolling release. Installing new packages onto a system that"
    warn "has not been fully upgraded is the most common cause of 'unmet"
    warn "dependencies', and of 'sudo apt-get -f install' being unable to fix"
    warn "them: the new package wants current libraries and yours are older."
    warn ""
    warn "A full-upgrade is slow, but here it is the fix rather than a detour."
    if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then
        # A full system upgrade is not something -y (or an unattended run)
        # agrees to: it is only run when asked for by name.
        warn "Not upgrading: -y does not cover a full system upgrade. Pass --upgrade to include it."
        note "The system is ${UPGRADABLE} package(s) behind and was not upgraded (-y does not run a full-upgrade). If packages failed with unmet dependencies: re-run with --upgrade."
    elif ask "Run 'apt full-upgrade' now? (strongly recommended)" "Y"; then
        $SUDO env "${APT_ENV[@]}" apt-get full-upgrade -y
        ok "System upgraded."
    else
        warn "Continuing without upgrading — expect dependency failures."
        note "You declined the full-upgrade. On Kali rolling that is the usual reason packages fail with unmet dependencies. If you hit it: sudo apt update && sudo apt full-upgrade , then re-run this script."
    fi
else
    ok "System is level with the archive — no upgrade needed."
fi

# ---------------------------------------------------------------------------
# 4. APT install helper — never fails the script on a missing package
# ---------------------------------------------------------------------------
MISSING_PKGS=()
FAILED_PKGS=()

pkg_available() {
    local cand
    cand="$(apt-cache policy "$1" 2>/dev/null | awk -F': ' '/Candidate:/{print $2; exit}')"
    [[ -n "$cand" && "$cand" != "(none)" ]]
}

apt_install() {
    local label="$1"; shift
    local p avail=() missing=()
    for p in "$@"; do
        if pkg_available "$p"; then avail+=("$p"); else missing+=("$p"); fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        warn "Not available in this system's repositories: ${missing[*]}"
        MISSING_PKGS+=("${missing[@]}")
    fi
    [[ ${#avail[@]} -eq 0 ]] && return 0

    info "$label: ${avail[*]}"

    # A dpkg failure must never abort the whole rice. Three escalating tries:
    #   1. the batch, as normal
    #   2. the standard dpkg repair, then the batch again
    #   3. one package at a time, so one broken package cannot take the
    #      other fifteen down with it
    # Anything still failing is recorded and reported at the end.
    if $SUDO env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"; then
        return 0
    fi

    warn "apt returned an error installing the '$label' group."
    warn "Running the standard dpkg repair, then retrying…"
    $SUDO env "${APT_ENV[@]}" dpkg --configure -a             || true
    $SUDO env "${APT_ENV[@]}" apt-get -y --fix-broken install || true

    if $SUDO env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"; then
        ok "Repair succeeded — '$label' installed."
        return 0
    fi

    warn "Still failing. Falling back to one package at a time."
    for p in "${avail[@]}"; do
        if $SUDO env "${APT_ENV[@]}" apt-get install -y "$p" >/dev/null 2>&1; then
            info "  ok      $p"
        else
            err  "  FAILED  $p"
            FAILED_PKGS+=("$p")
        fi
    done
    return 0
}

# ---------------------------------------------------------------------------
# 5. VMware guest tools
# ---------------------------------------------------------------------------
step "Installing VMware guest tools"

# ---------------------------------------------------------------------------
#  VMware Tools installed from the ISO (vmware-install.pl) provides the same
#  guest agents as open-vm-tools, and the two conflict. Two confirmed symptoms:
#
#    1. apt fails to configure open-vm-tools-desktop, which surfaces as the
#       useless "sub-process /usr/bin/dpkg returned an error code (1)".
#    2. Even when it installs, the host<->guest clipboard bridge dies partway
#       through a session and only comes back after a reboot, because both
#       implementations are trying to own it.
#
#  Catch it before installing on top of it.
# ---------------------------------------------------------------------------
VMWARE_ISO_TOOLS=0
for _p in /usr/lib/vmware-tools /usr/bin/vmware-uninstall-tools.pl; do
    [[ -e "$_p" ]] && VMWARE_ISO_TOOLS=1
done
unset _p

if [[ $VMWARE_ISO_TOOLS -eq 1 ]]; then
    warn "VMware Tools from the ISO installer is present on this system."
    warn "It provides the same agents as open-vm-tools and the two conflict:"
    warn "apt can fail to configure open-vm-tools-desktop, and host/guest"
    warn "copy-paste stops working mid-session until you reboot."
    if ask "Remove the ISO-installed VMware Tools first? (recommended)" "Y"; then
        if [[ -x /usr/bin/vmware-uninstall-tools.pl ]]; then
            $SUDO /usr/bin/vmware-uninstall-tools.pl \
                && ok "ISO-installed VMware Tools removed." \
                || warn "The uninstaller reported an error - check its output above."
        else
            warn "No uninstaller found at /usr/bin/vmware-uninstall-tools.pl."
            note "ISO-installed VMware Tools was detected but its uninstaller is missing. Remove /usr/lib/vmware-tools by hand (leave /etc/vmware-tools: open-vm-tools uses it too), then run: sudo apt install --reinstall open-vm-tools open-vm-tools-desktop"
        fi
    else
        note "ISO-installed VMware Tools was left in place. Expect open-vm-tools to fail to configure, and host/guest copy-paste to stop working mid-session. Remove it later with: sudo /usr/bin/vmware-uninstall-tools.pl"
    fi
fi

apt_install "vmware" open-vm-tools open-vm-tools-desktop
note "VMware 3D acceleration is often SLOWER than software rendering here. With 'Accelerate 3D graphics' ON the renderer is SVGA3D and Kitty lags while typing and after commands that scroll output; with it OFF it is llvmpipe and smooth, because SVGA3D round-trips through the host. Check with: glxinfo -B | grep renderer"

for unit in open-vm-tools.service vmtoolsd.service; do
    if systemctl list-unit-files 2>/dev/null | grep -q "^${unit}"; then
        $SUDO systemctl enable --now "$unit" >/dev/null 2>&1 \
            && ok "$unit enabled" \
            || warn "Could not enable $unit (harmless if you are not in VMware)."
    fi
done

# ---------------------------------------------------------------------------
# 6. XFCE (only what is needed — Kali XFCE already has most of this)
# ---------------------------------------------------------------------------
step "Ensuring XFCE / Xfwm is present"

if have xfwm4 && have xfce4-session; then
    ok "XFCE and Xfwm already installed — not touching the meta-package."
else
    warn "XFCE not fully present; installing the xfce4 meta-package."
    apt_install "xfce4" xfce4 xfce4-session xfwm4 xfdesktop4 xfce4-settings
fi

apt_install "xfce extras" \
    xfconf \
    thunar \
    thunar-archive-plugin \
    thunar-volman \
    tumbler \
    xfce4-screenshooter \
    xfce4-taskmanager \
    xfce4-power-manager \
    xfce4-screensaver \
    xfce4-clipman \
    lxappearance

# Deliberately NOT installed: xfce4-notifyd (it fights Dunst for the
# org.freedesktop.Notifications D-Bus name). If it is already installed we
# override it further down rather than removing it.

# ---------------------------------------------------------------------------
# 7. Rice components
# ---------------------------------------------------------------------------
step "Installing desktop rice components"
apt_install "desktop" polybar rofi picom dunst libnotify-bin feh

step "Installing terminal stack"
apt_install "terminal" kitty zsh zsh-autosuggestions zsh-syntax-highlighting tmux ncurses-term

step "Installing modern CLI tools"
apt_install "cli" eza vivid zoxide fzf bat ripgrep fd-find fastfetch btop broot du-dust

step "Installing supporting utilities"
apt_install "utils" \
    papirus-icon-theme \
    fonts-font-awesome \
    fonts-noto-color-emoji \
    pavucontrol \
    playerctl \
    network-manager-gnome \
    xclip \
    xdotool \
    policykit-1-gnome \
    unzip curl wget git jq psmisc fontconfig

# Optional dark cursor theme
for cursor_pkg in breeze-cursor-theme dmz-cursor-theme; do
    if pkg_available "$cursor_pkg"; then
        apt_install "cursor" "$cursor_pkg"
        break
    fi
done

# rice.zsh defines br itself; tell broot so its first run does not offer
# to append its own launcher to .zshrc.
have broot && { broot --set-install-state installed >/dev/null 2>&1 || true; }

# ---------------------------------------------------------------------------
# 8. Nerd Font
# ---------------------------------------------------------------------------
step "Nerd Font"

NERD_FONT=""
detect_nerd_font() {
    local f found
    for f in "JetBrainsMono Nerd Font" "JetBrainsMonoNL Nerd Font" \
             "FiraCode Nerd Font" "MesloLGS Nerd Font" "MesloLGS NF" \
             "Hack Nerd Font" "CaskaydiaCove Nerd Font" "DejaVuSansM Nerd Font"
    do
        if grep -qi "${f}" <<<"$(fc-list 2>/dev/null || true)"; then NERD_FONT="$f"; return 0; fi
    done

    # Nothing from the known list. Fall back to whatever Nerd Font fontconfig
    # actually reports, whatever it is called — the family naming changes
    # between nerd-fonts releases, so a hardcoded list will always go stale.
    # "Propo" (proportional) variants are skipped: a terminal needs monospace.
    found="$(fc-list : family 2>/dev/null | tr ',' '\n' \
             | grep -i 'nerd font' | grep -vi 'propo' \
             | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | sort -u | head -1 || true)"
    if [[ -n "$found" ]]; then
        NERD_FONT="$found"
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
#  Install a Nerd Font, without asking.
#
#  Neither Kali nor Debian packages one: fonts-jetbrains-mono is the UNPATCHED
#  upstream font - same letters, no icons - so the upstream release archive is
#  the only route.
#
#  This deliberately does not prompt. Every icon in the bar, the prompt, the
#  launcher and the notifications depends on it, so a "no" here produces a rice
#  that looks broken rather than merely plainer, and the damage only shows up
#  much later as blank gaps that look like a config bug. Opt out with
#  --no-font-download if you want to supply your own font.
# ---------------------------------------------------------------------------
install_nerd_font() {
    local ver="v3.2.1" name="JetBrainsMono"
    local dir="$HOME/.local/share/fonts/${name}NerdFont"
    local tmp url sample fam=""

    if ! have curl || ! have unzip; then
        warn "curl and unzip are required to fetch the font."
        return 1
    fi

    url="https://github.com/ryanoasis/nerd-fonts/releases/download/${ver}/${name}.zip"
    tmp="$(mktemp -d)"
    info "Fetching ${name} Nerd Font ${ver} from the official nerd-fonts release..."
    if ! curl -fsSL --retry 3 -o "$tmp/f.zip" "$url"; then
        warn "Download failed - no network, or the release moved."
        rm -rf -- "$tmp"
        return 1
    fi

    mkdir -p "$dir"
    if ! unzip -oq "$tmp/f.zip" -d "$dir" -x 'LICENSE*' 'README*' 'OFL*' 'LICENCE*'; then
        warn "Could not extract the font archive."
        rm -rf -- "$tmp"
        return 1
    fi
    rm -rf -- "$tmp"

    fc-cache -f "$dir" >/dev/null 2>&1 || true
    fc-cache -f        >/dev/null 2>&1 || true

    # Ask a font FILE which family it belongs to. That answer is authoritative
    # and works even when the fontconfig cache is stale - unlike grepping
    # fc-list for a name we guessed, which is how this used to go wrong.
    sample="$(find "$dir" -type f -iname '*.ttf' 2>/dev/null | sort | head -1)"
    if [[ -n "$sample" ]] && have fc-scan; then
        fam="$(fc-scan --format '%{family[0]}\n' "$sample" 2>/dev/null | head -1)"
    fi

    if [[ -n "$fam" ]] && grep -qF "$fam" <<<"$(fc-list 2>/dev/null || true)"; then
        NERD_FONT="$fam"
        ok "Installed: $NERD_FONT"
        return 0
    fi

    # Extracted but invisible: fontconfig is most likely not scanning the XDG
    # font directory. ~/.fonts is the legacy path and is always scanned.
    warn "Font extracted but fontconfig did not see it - retrying via ~/.fonts"
    mkdir -p "$HOME/.fonts"
    find "$dir" -type f \( -iname '*.ttf' -o -iname '*.otf' \) \
        -exec cp -n {} "$HOME/.fonts/" \; 2>/dev/null || true
    fc-cache -f >/dev/null 2>&1 || true

    if [[ -n "$fam" ]] && grep -qF "$fam" <<<"$(fc-list 2>/dev/null || true)"; then
        NERD_FONT="$fam"
        ok "Installed via ~/.fonts: $NERD_FONT"
        return 0
    fi

    detect_nerd_font && { ok "Detected: $NERD_FONT"; return 0; }
    return 1
}

if detect_nerd_font; then
    ok "Nerd Font already installed: $NERD_FONT"
elif [[ $ALLOW_FONT_DOWNLOAD -eq 0 ]]; then
    warn "--no-font-download given - skipping the Nerd Font."
else
    # Kali/Debian occasionally ship a pre-patched font; prefer it if present.
    APT_NERD=""
    for p in fonts-jetbrains-mono-nerd fonts-nerd-font-jetbrainsmono \
             fonts-hack-nerd fonts-firacode-nerd; do
        if pkg_available "$p"; then APT_NERD="$p"; break; fi
    done
    if [[ -n "$APT_NERD" ]]; then
        apt_install "font" "$APT_NERD"
        fc-cache -f >/dev/null 2>&1 || true
        detect_nerd_font || true
    fi
    [[ -z "$NERD_FONT" ]] && { install_nerd_font || warn "Could not install a Nerd Font automatically."; }
fi

if [[ -z "$NERD_FONT" ]]; then
    # Fall back to any decent packaged mono font so configs stay valid.
    apt_install "font fallback" fonts-dejavu-core fonts-firacode
    for f in "FiraCode Nerd Font" "Fira Code" "DejaVu Sans Mono" "monospace"; do
        if [[ "$f" == "monospace" ]] || grep -qi "$f" <<<"$(fc-list 2>/dev/null || true)"; then
            NERD_FONT="$f"; break
        fi
    done
    warn "Using '$NERD_FONT' — glyph icons will show as boxes until you install a Nerd Font."
    note "No Nerd Font installed: icons in Polybar/Starship/Kitty will be boxes. Install one from https://www.nerdfonts.com and set the font name in ~/.config/kitty/kitty.conf, ~/.config/polybar/config.ini and ~/.config/rofi/kali-rice.rasi."
fi
info "Font in use: $NERD_FONT"

# ---------------------------------------------------------------------------
#  Does that name actually RESOLVE to that font?
#
#  fc-match always returns something: ask it for a font that does not exist
#  and it hands back the system default. So a name that looks right in the
#  config can silently resolve to DejaVu, and then Polybar renders boxes.
#
#  This matters more for Polybar than for anything else: Kitty falls back
#  across every installed font via fontconfig and will find the glyphs on its
#  own, but Polybar only falls back among the fonts listed in its config. That
#  is why icons can work in the terminal and fail on the bar at the same time.
# ---------------------------------------------------------------------------
if have fc-match; then
    FONT_RESOLVED="$(fc-match --format='%{family[0]}' "$NERD_FONT" 2>/dev/null || true)"
    if [[ -n "$FONT_RESOLVED" && "${FONT_RESOLVED,,}" != "${NERD_FONT,,}" ]]; then
        warn "'$NERD_FONT' does not resolve — fontconfig substitutes '$FONT_RESOLVED'."
        warn "Polybar cannot fall back beyond the fonts named in its config, so"
        warn "its icons would be blank even though other apps look fine."
        AVAILABLE_NERD="$(fc-list : family 2>/dev/null | tr ',' '\n' \
                          | grep -i 'nerd font' | grep -vi 'propo' \
                          | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | sort -u | head -1 || true)"
        if [[ -n "$AVAILABLE_NERD" ]]; then
            warn "Using '$AVAILABLE_NERD' instead."
            NERD_FONT="$AVAILABLE_NERD"
        else
            note "The font name '$NERD_FONT' does not resolve and no Nerd Font is installed, so Polybar's icons will be blank. Run desktop/install-nerd-font.sh (from this repository) then re-run this script."
        fi
    else
        ok "Font name resolves correctly."
    fi
fi

# A symbols-only Nerd Font, if present, is listed as an extra Polybar fallback.
SYMBOL_FONT=""
if grep -qi 'Symbols Nerd Font Mono' <<<"$(fc-list 2>/dev/null || true)"; then
    SYMBOL_FONT="Symbols Nerd Font Mono"
elif grep -qi 'Symbols Nerd Font' <<<"$(fc-list 2>/dev/null || true)"; then
    SYMBOL_FONT="Symbols Nerd Font"
fi
[[ -n "$SYMBOL_FONT" ]] && info "Extra symbol font available: $SYMBOL_FONT"

# ---------------------------------------------------------------------------
# 9. Starship (not packaged in Debian/Kali)
# ---------------------------------------------------------------------------
step "Starship prompt"

mkdir -p "$HOME/.local/bin"

# Starship lands in ~/.local/bin, which is not on PATH until the next login:
# without this, the checks below and at the end report it missing.
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac

if have starship; then
    ok "Starship already installed ($(starship --version | head -1))."
elif pkg_available starship; then
    apt_install "starship" starship
else
    warn "Starship is NOT packaged in Kali/Debian repositories."
    warn "The only supported install route is the official installer from starship.rs."
    if ask "Install Starship into ~/.local/bin from starship.rs?" "Y"; then
        STARSHIP_SH="$(mktemp)"
        warn "starship.rs publishes no checksum for its installer: it runs unverified (HTTPS only)."
        if { curl -fsSL https://starship.rs/install.sh -o "$STARSHIP_SH" \
               && sh "$STARSHIP_SH" --yes --bin-dir "$HOME/.local/bin" >/dev/null; rc=$?
             rm -f "$STARSHIP_SH"; [[ $rc -eq 0 ]]; }; then
            ok "Starship installed to ~/.local/bin/starship"
        else
            err "Starship install failed."
            note "Starship was not installed. Your prompt will fall back to Zsh's default. Retry with: curl -sS https://starship.rs/install.sh | sh"
        fi
    else
        note "Starship skipped by choice — ~/.config/starship.toml was still written, so installing it later needs no extra work."
    fi
fi

# ---------------------------------------------------------------------------
# 10. ~/.local/bin shims for Debian's renamed binaries
# ---------------------------------------------------------------------------
step "Creating bat / fd shims in ~/.local/bin"

if have batcat && ! have bat; then
    ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat"
    ok "~/.local/bin/bat -> batcat"
fi
if have fdfind && ! have fd; then
    ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"
    ok "~/.local/bin/fd -> fdfind"
fi

# ---------------------------------------------------------------------------
# 11. Config directories
# ---------------------------------------------------------------------------
step "Creating ~/.config directories"
for d in zsh kitty polybar rofi picom dunst fastfetch tmux bat btop/themes \
         fd ripgrep autostart rice/bin; do
    mkdir -p "$HOME/.config/$d"
done
mkdir -p "$HOME/Pictures/Wallpapers"
ok "Directories ready (including ~/Pictures/Wallpapers)."

# ===========================================================================
#                              SHELL
# ===========================================================================
step "Configuring Zsh"

# Kali's default .zshrc is good; we source an additive file from it rather
# than rewriting it. The marker block makes re-runs a no-op.
[[ -f "$HOME/.zshrc" ]] || { touch "$HOME/.zshrc"; ok "Created empty ~/.zshrc"; }
backup_path "$HOME/.zshrc"

# Powerlevel10k and Starship both take over the prompt. If p10k is configured,
# comment it out (never delete) so Starship wins cleanly and there is no
# "instant prompt" warning. Fully reversible from the backup.
if grep -qiE '^[[:space:]]*[^#[:space:]].*(powerlevel10k|p10k)' "$HOME/.zshrc" 2>/dev/null; then
    warn "Powerlevel10k references found in ~/.zshrc — commenting them out."
    warn "Original preserved in the backup directory."
    # A whole "if ...p10k...; then ... fi" block (p10k's instant prompt) is
    # commented out together: commenting only the lines that name p10k would
    # leave its "fi" behind, and zsh would then fail to parse the file.
    P10K_TMP="$(mktemp)"
    awk -v tag='# [kali-rice disabled] ' '
        inblk { print tag $0; if ($0 ~ /^[[:space:]]*fi([[:space:];]|$)/) inblk = 0; next }
        /^[[:space:]]*#/ { print; next }
        tolower($0) ~ /powerlevel10k|p10k/ {
            if ($0 ~ /^[[:space:]]*if[[:space:]]/ && $0 !~ /(^|[[:space:];])fi[[:space:]]*$/) inblk = 1
            print tag $0; next
        }
        { print }' "$HOME/.zshrc" >"$P10K_TMP" && cat "$P10K_TMP" >"$HOME/.zshrc"
    rm -f "$P10K_TMP"
    note "Powerlevel10k lines in ~/.zshrc were commented out so Starship can own the prompt. Restore them from the backup if you prefer p10k."
fi

RICE_ZSH="$HOME/.config/zsh/rice.zsh"

backup_and_write "$RICE_ZSH" <<'ZSHRICE'
# ===========================================================================
#  Kali Rice — interactive Zsh configuration
#  Sourced from ~/.zshrc. Edit freely; re-running the installer will
#  back this file up before replacing it.
# ===========================================================================

# --- PATH ------------------------------------------------------------------
[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"

# Everything below is interactive-only. Guard so scripts that source this
# file (or non-interactive shells) are unaffected.
[[ $- != *i* ]] && return

# --- History ---------------------------------------------------------------
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=50000
setopt HIST_IGNORE_ALL_DUPS HIST_IGNORE_SPACE HIST_REDUCE_BLANKS
setopt SHARE_HISTORY INC_APPEND_HISTORY EXTENDED_HISTORY
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS INTERACTIVE_COMMENTS

# --- Colours / pagers ------------------------------------------------------
export COLORTERM=truecolor
export LESS='-R --use-color'

# Vivid generates a rich LS_COLORS used by ls, eza, fzf and friends.
# Themes are tried in order; the first one this vivid build knows about wins.
if command -v vivid >/dev/null 2>&1; then
  for _vivid_theme in one-dark snazzy molokai ayu gruvbox-dark nord; do
    if _vivid_out="$(vivid generate "$_vivid_theme" 2>/dev/null)"; then
      export LS_COLORS="$_vivid_out"
      export EZA_COLORS="reset"      # let LS_COLORS drive eza's palette
      break
    fi
  done
  unset _vivid_theme _vivid_out
fi

# --- bat -------------------------------------------------------------------
# Debian ships the binary as "batcat"; ~/.local/bin/bat symlinks to it.
if command -v bat >/dev/null 2>&1; then
  _BAT=bat
elif command -v batcat >/dev/null 2>&1; then
  _BAT=batcat
fi
if [[ -n "${_BAT:-}" ]]; then
  export BAT_THEME="TwoDark"
  # bat as the man pager — colourised man pages, no behaviour change elsewhere.
  export MANPAGER="sh -c 'col -bx | $_BAT -l man -p'"
  export MANROFFOPT='-c'
fi

# --- ripgrep ---------------------------------------------------------------
[[ -f "$HOME/.config/ripgrep/ripgreprc" ]] && \
  export RIPGREP_CONFIG_PATH="$HOME/.config/ripgrep/ripgreprc"

# --- fzf -------------------------------------------------------------------
export FZF_DEFAULT_OPTS="
  --height=45% --layout=reverse --border=rounded --info=inline
  --prompt='\uf002  ' --pointer='▶' --marker='✚'
  --color=bg+:#151b17,bg:-1,spinner:#3ee094,hl:#ff7b72
  --color=fg:#cdd6d1,header:#ff7b72,info:#5ec99a,pointer:#3ee094
  --color=marker:#7ee787,fg+:#cdd6d1,prompt:#3ee094,hl+:#ff7b72
  --color=border:#26332c"

if command -v fdfind >/dev/null 2>&1 || command -v fd >/dev/null 2>&1; then
  _FD="$(command -v fd || command -v fdfind)"
  export FZF_DEFAULT_COMMAND="$_FD --type f --hidden --follow --exclude .git"
  export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
  export FZF_ALT_C_COMMAND="$_FD --type d --hidden --follow --exclude .git"
  unset _FD
fi
if [[ -n "${_BAT:-}" ]]; then
  export FZF_CTRL_T_OPTS="--preview '$_BAT -n --color=always --line-range :300 {}'"
fi
export FZF_ALT_C_OPTS="--preview 'command -v eza >/dev/null && eza --tree --level=2 --color=always {} || ls -la {}'"

# fzf key bindings: prefer the shell integration in newer fzf, fall back to
# Debian's /usr/share/doc/fzf/examples/ files.
if command -v fzf >/dev/null 2>&1; then
  if fzf --zsh >/dev/null 2>&1; then
    source <(fzf --zsh)
  else
    [[ -f /usr/share/doc/fzf/examples/key-bindings.zsh ]] && \
      source /usr/share/doc/fzf/examples/key-bindings.zsh
    [[ -f /usr/share/doc/fzf/examples/completion.zsh ]] && \
      source /usr/share/doc/fzf/examples/completion.zsh
  fi
fi

# --- zoxide ----------------------------------------------------------------
# Provides "z <fuzzy dir>" and "zi" (interactive, via fzf).
# "cd" itself is left completely alone.
if command -v zoxide >/dev/null 2>&1; then
  eval "$(zoxide init zsh)"
fi

# --- broot ----------------------------------------------------------------
# "br" opens an interactive tree you fuzzy-search; Alt+Enter cds there.
# It has to be a shell function, because a child process cannot change the
# parent shell's directory.
command -v broot >/dev/null 2>&1 && eval "$(broot --print-shell-function zsh)"

# --- Completion ------------------------------------------------------------
autoload -Uz compinit
if [[ -n "$HOME/.zcompdump"(#qN.mh+24) ]]; then compinit; else compinit -C; fi
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
zstyle ':completion:*:descriptions' format '%F{#3ee094}-- %d --%f'

# --- Plugins (Debian packages, optional) -----------------------------------
[[ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && \
  source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#66786e'

# Syntax highlighting must be sourced LAST of the plugins.
[[ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && \
  source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

# --- Key bindings ----------------------------------------------------------
bindkey -e
bindkey '^[[A'  history-search-backward
bindkey '^[[B'  history-search-forward
bindkey '^[[1;5C' forward-word
bindkey '^[[1;5D' backward-word
bindkey '^[[3~' delete-char
bindkey '^[[H'  beginning-of-line
bindkey '^[[F'  end-of-line

# ===========================================================================
#  Aliases
#  Aliases are interactive-only in Zsh: scripts run with #!/bin/sh or
#  #!/bin/bash never see them, and even zsh scripts do not expand aliases
#  unless they opt in. Prefix any command with \ or use `command <name>`
#  to bypass an alias.
# ===========================================================================

if command -v eza >/dev/null 2>&1; then
  alias ls='eza --group-directories-first --icons=auto'
  alias ll='eza -lah --group-directories-first --icons=auto --git --time-style=long-iso'
  alias la='eza -A  --group-directories-first --icons=auto'
  alias lt='eza --tree --level=2 --group-directories-first --icons=auto'
  alias lta='eza --tree --level=3 -a --group-directories-first --icons=auto'
  alias ltd='eza --tree --level=2 -D --icons=auto'                 # directories only
  alias ltg='eza --tree --level=2 --git-ignore --group-directories-first --icons=auto'  # skip .gitignored
  alias l='eza -1 --group-directories-first --icons=auto'
  # The real ls is always one backslash away:  \ls
fi

if [[ -n "${_BAT:-}" ]]; then
  # --style=plain --paging=never makes this behave like cat when piped or
  # redirected, so `cat file > out` and `cat f | grep x` still work normally.
  alias cat="$_BAT --style=plain --paging=never"
  alias bat="$_BAT"          # normal bat (line numbers, pager) on demand
  alias catp="$_BAT --style=plain --paging=never"
  # Use `command cat` or `\cat` for the untouched coreutils cat.
fi

command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1 && alias fd='fdfind'
command -v rg     >/dev/null 2>&1 && alias grepr='rg'
command -v btop   >/dev/null 2>&1 && alias top='btop'

alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias c='clear'
alias mkdir='mkdir -p'
alias df='df -h'
alias free='free -h'
alias ip='ip -color=auto'
alias ports='ss -tulpn'
alias myip='curl -s https://ifconfig.me; echo'
alias update='sudo apt update && sudo apt full-upgrade'
alias reload='exec zsh'
alias fetch='fastfetch'
alias t='tmux'
alias ta='tmux attach || tmux new'
alias rice-edit='${EDITOR:-nano} ~/.config/zsh/rice.zsh'

# Interactive-safe guards for destructive coreutils.
alias rm='rm -I --preserve-root'
alias cp='cp -i'
alias mv='mv -i'

# --- Small functions -------------------------------------------------------
# mkcd: make a directory and enter it.
mkcd() { mkdir -p -- "$1" && cd -- "$1" || return; }

# extract: one command for every archive type.
extract() {
  [[ -f "$1" ]] || { print -u2 "extract: '$1' is not a file"; return 1; }
  case "$1" in
    *.tar.bz2|*.tbz2) tar xjf   "$1" ;;
    *.tar.gz|*.tgz)   tar xzf   "$1" ;;
    *.tar.xz)         tar xJf   "$1" ;;
    *.tar.zst)        tar --zstd -xf "$1" ;;
    *.tar)            tar xf    "$1" ;;
    *.bz2)            bunzip2   "$1" ;;
    *.gz)             gunzip    "$1" ;;
    *.zip)            unzip     "$1" ;;
    *.7z)             7z x      "$1" ;;
    *.rar)            unrar x   "$1" ;;
    *)  print -u2 "extract: unknown archive type '$1'"; return 1 ;;
  esac
}

# fcd: fuzzy-jump to any directory under $PWD.
fcd() {
  local dir
  dir="$( { command -v fd >/dev/null && fd --type d --hidden --exclude .git . "${1:-.}" \
            || find "${1:-.}" -type d -not -path '*/.git/*' 2>/dev/null; } | fzf )" \
    && cd "$dir" || return
}

# --- Starship prompt (must be last) ---------------------------------------
if command -v starship >/dev/null 2>&1; then
  export STARSHIP_CONFIG="$HOME/.config/starship.toml"
  eval "$(starship init zsh)"
fi

# --- Login banner ----------------------------------------------------------
# Only for the outermost interactive shell, never inside tmux, and never
# when RICE_NO_FETCH is set — so nested shells and scripts stay quiet.
if command -v fastfetch >/dev/null 2>&1 \
   && [[ -z "$TMUX" && -z "$RICE_NO_FETCH" && ${SHLVL:-1} -le 1 && -o interactive ]]; then
  fastfetch
fi
ZSHRICE

# Hook it into ~/.zshrc exactly once.
RICE_MARKER_START="# >>> kali-rice >>>"
RICE_MARKER_END="# <<< kali-rice <<<"
if grep -qF "$RICE_MARKER_START" "$HOME/.zshrc"; then
    ok "~/.zshrc already sources the rice config (no duplicate added)."
else
    cat >>"$HOME/.zshrc" <<ZSHHOOK

$RICE_MARKER_START
# Added by the Kali XFCE rice installer. Delete this block to opt out.
[[ -f "\$HOME/.config/zsh/rice.zsh" ]] && source "\$HOME/.config/zsh/rice.zsh"
$RICE_MARKER_END
ZSHHOOK
    ok "Added rice hook to ~/.zshrc"
fi

# ---------------------------------------------------------------------------
# Starship config
# ---------------------------------------------------------------------------
step "Configuring Starship"

backup_and_write "$HOME/.config/starship.toml" <<'STARSHIP'
# ===========================================================================
#  Kali Rice — Starship prompt
#  Palette: bg #0d120f / fg #cdd6d1 / accent #3ee094 / green #7ee787
#           mint #5ec99a / red #ff7b72 / yellow #e3b341
# ===========================================================================
"$schema" = 'https://starship.rs/config-schema.json'

add_newline = true
# Generous timeout: a VM with a cold page cache can be slow on the first git call.
command_timeout = 2000
scan_timeout = 60

format = """
[╭─](bold #3ee094)$username$hostname$directory$git_branch$git_state$git_status$fill$python$nodejs$rust$golang$java$c$php$ruby$lua$dotnet$package$docker_context$cmd_duration
[╰─](bold #3ee094)$status$character"""

[fill]
symbol = " "

[character]
success_symbol = "[❯](bold #3ee094)"
error_symbol   = "[❯](bold #ff7b72)"
vimcmd_symbol  = "[❮](bold #e3b341)"

[status]
disabled = false
symbol = "✘ "
format = "[$symbol$status]($style) "
style = "bold #ff7b72"
map_symbol = true
pipestatus = true

[directory]
style = "bold #3ee094"
truncation_length = 4
truncate_to_repo = true
truncation_symbol = "…/"
read_only = " \u{f033e}"
read_only_style = "bold #ff7b72"
home_symbol = "~"
format = "[$path]($style)[$read_only]($read_only_style) "

# Substitutions REPLACE the matched text, they do not prefix it - so a value
# of just an icon loses the folder name entirely and the prompt reads "~/<icon>".
# The name has to be repeated in the replacement.
[directory.substitutions]
"Documents" = "\u{f0219} Documents"
"Downloads" = "\uf019 Downloads"
"Pictures"  = "\uf03e Pictures"

[username]
show_always = false
style_user = "bold #5ec99a"
style_root = "bold #ff7b72"
format = "[$user]($style)[@](#66786e)"

[hostname]
ssh_only = true
style = "bold #5ec99a"
format = "[$hostname]($style) "

[git_branch]
symbol = "\ue0a0 "
style = "bold #5ec99a"
truncation_length = 24
format = "[$symbol$branch]($style) "

[git_state]
style = "bold #e3b341"
format = '\([$state( $progress_current/$progress_total)]($style)\) '

[git_status]
style = "bold #e3b341"
format = '([$all_status$ahead_behind]($style) )'
conflicted = "≠${count} "
ahead      = "⇡${count} "
behind     = "⇣${count} "
diverged   = "⇕⇡${ahead_count}⇣${behind_count} "
untracked  = "?${count} "
stashed    = "\\$${count} "
modified   = "!${count} "
staged     = "+${count} "
renamed    = "»${count} "
deleted    = "✘${count} "

[cmd_duration]
min_time = 2000
style = "#66786e"
format = "[ $duration]($style) "

# --- Languages / runtimes: shown only when relevant to the directory -------
[python]
symbol = "\ue235 "
style = "bold #e3b341"
format = '[$symbol$pyenv_prefix($version)( \($virtualenv\))]($style) '

[nodejs]
symbol = "\ue718 "
style = "bold #7ee787"
format = "[$symbol($version)]($style) "

[rust]
symbol = "\ue7a8 "
style = "bold #ff7b72"
format = "[$symbol($version)]($style) "

[golang]
symbol = "\ue627 "
style = "bold #3ee094"
format = "[$symbol($version)]($style) "

[java]
symbol = "\ue256 "
style = "bold #ff7b72"
format = "[$symbol($version)]($style) "

[c]
symbol = "\ue61e "
style = "bold #9fe8c4"
format = "[$symbol($name $version)]($style) "

[php]
symbol = "\ue73d "
style = "bold #5ec99a"
format = "[$symbol($version)]($style) "

[ruby]
symbol = "\ue791 "
style = "bold #ff7b72"
format = "[$symbol($version)]($style) "

[lua]
symbol = "\ue620 "
style = "bold #9fe8c4"
format = "[$symbol($version)]($style) "

[dotnet]
symbol = "\ue77f "
style = "bold #5ec99a"

[package]
symbol = "\u{f03d7} "
style = "#66786e"
format = "[$symbol$version]($style) "

[docker_context]
symbol = "\uf308 "
style = "bold #9fe8c4"
format = "[$symbol$context]($style) "
only_with_files = true

# Noisy modules we do not want in the prompt
[aws]
disabled = true
[gcloud]
disabled = true
[battery]
disabled = true
STARSHIP

# ---------------------------------------------------------------------------
# bat / ripgrep / fd configs
# ---------------------------------------------------------------------------
step "Configuring bat, ripgrep and fd"

backup_and_write "$HOME/.config/bat/config" <<'BATCFG'
# Kali Rice — bat
--theme="TwoDark"
--style="numbers,changes,header"
--italic-text=always
--paging=auto
--map-syntax=".ignore:Git Ignore"
--map-syntax="*.conf:INI"
--map-syntax="*.rasi:CSS"
BATCFG

backup_and_write "$HOME/.config/ripgrep/ripgreprc" <<'RGCFG'
# Kali Rice — ripgrep
# Active because RIPGREP_CONFIG_PATH points here (set in ~/.config/zsh/rice.zsh).
--smart-case
--hidden
--follow
--max-columns=200
--max-columns-preview
--colors=line:style:bold
--colors=line:fg:yellow
--colors=path:fg:cyan
--colors=path:style:bold
--colors=match:fg:red
--colors=match:style:bold
--glob=!.git/*
--glob=!node_modules/*
--glob=!.cache/*
--glob=!*.min.js
RGCFG

backup_and_write "$HOME/.config/fd/ignore" <<'FDIGN'
# Kali Rice — global fd ignore list
.git/
node_modules/
.cache/
__pycache__/
*.pyc
.venv/
target/
FDIGN

if have vivid; then
    ok "vivid present — LS_COLORS generated at shell start (theme chain in rice.zsh)."
else
    note "vivid is not installed; eza/ls will use default colours. Install with: sudo apt install vivid"
fi

# ---------------------------------------------------------------------------
# btop theme
# ---------------------------------------------------------------------------
step "Configuring btop"

if have btop; then
    backup_and_write "$HOME/.config/btop/themes/kali-rice.theme" <<'BTOPTHEME'
# Kali Rice theme for btop
theme[main_bg]="#0d120f"
theme[main_fg]="#cdd6d1"
theme[title]="#cdd6d1"
theme[hi_fg]="#3ee094"
theme[selected_bg]="#151b17"
theme[selected_fg]="#3ee094"
theme[inactive_fg]="#66786e"
theme[graph_text]="#cdd6d1"
theme[meter_bg]="#151b17"
theme[proc_misc]="#7ee787"
theme[cpu_box]="#3ee094"
theme[mem_box]="#7ee787"
theme[net_box]="#5ec99a"
theme[proc_box]="#e3b341"
theme[div_line]="#26332c"
theme[temp_start]="#7ee787"
theme[temp_mid]="#e3b341"
theme[temp_end]="#ff7b72"
theme[cpu_start]="#3ee094"
theme[cpu_mid]="#5ec99a"
theme[cpu_end]="#ff7b72"
theme[free_start]="#5ec99a"
theme[free_mid]="#7ee787"
theme[free_end]="#3ee094"
theme[cached_start]="#3ee094"
theme[cached_mid]="#7ee787"
theme[cached_end]="#5ec99a"
theme[available_start]="#e3b341"
theme[available_mid]="#ffa657"
theme[available_end]="#ff7b72"
theme[used_start]="#7ee787"
theme[used_mid]="#e3b341"
theme[used_end]="#ff7b72"
theme[download_start]="#7ee787"
theme[download_mid]="#5ec99a"
theme[download_end]="#5ec99a"
theme[upload_start]="#e3b341"
theme[upload_mid]="#ffa657"
theme[upload_end]="#ff7b72"
theme[process_start]="#3ee094"
theme[process_mid]="#5ec99a"
theme[process_end]="#ff7b72"
BTOPTHEME

    # btop rewrites btop.conf on exit, so only steer the few keys we care
    # about instead of replacing the whole file.
    BTOP_CONF="$HOME/.config/btop/btop.conf"
    if [[ -f "$BTOP_CONF" ]]; then
        backup_path "$BTOP_CONF"
        sed -i 's|^color_theme *=.*|color_theme = "kali-rice"|;
                s|^theme_background *=.*|theme_background = False|;
                s|^vim_keys *=.*|vim_keys = False|' "$BTOP_CONF"
        grep -q '^color_theme' "$BTOP_CONF" || echo 'color_theme = "kali-rice"' >>"$BTOP_CONF"
        ok "Updated existing btop.conf (theme only)."
    else
        backup_and_write "$BTOP_CONF" <<'BTOPCONF'
#? Kali Rice — btop
color_theme = "kali-rice"
theme_background = False
truecolor = True
vim_keys = False
rounded_corners = True
graph_symbol = "braille"
update_ms = 1500
proc_sorting = "cpu lazy"
proc_tree = False
show_battery = True
check_temp = True
BTOPCONF
    fi
else
    warn "btop not installed — skipping its theme."
fi

# ===========================================================================
#                              KITTY
# ===========================================================================
step "Configuring Kitty"

KITTY_TMP="$(mktemp)"
cat >"$KITTY_TMP" <<'KITTYCFG'
# ===========================================================================
#  Kali Rice — Kitty
# ===========================================================================

# --- Font ------------------------------------------------------------------
font_family              @@FONT@@
bold_font                auto
italic_font              auto
bold_italic_font         auto
font_size                11.0
adjust_line_height       105%
disable_ligatures        cursor
symbol_map               U+E000-U+F8FF,U+F0000-U+FFFFD @@FONT@@

# --- Window ----------------------------------------------------------------
window_padding_width     10
window_border_width      1pt
active_border_color      #3ee094
inactive_border_color    #26332c
hide_window_decorations  no
confirm_os_window_close  0
remember_window_size     yes
initial_window_width     1100
initial_window_height    680

# --- Performance (VMware friendly) ----------------------------------------
# Kitty uses the GPU; under VMware's virtual GPU a modest repaint rate keeps
# things smooth. sync_to_monitor avoids tearing without costing much.
repaint_delay            12
input_delay              3
sync_to_monitor          yes
wayland_titlebar_color   background

# Subtle transparency only — no heavy blur (see picom.conf).
background_opacity       0.94
dynamic_background_opacity yes

# --- Behaviour -------------------------------------------------------------
scrollback_lines         20000
enable_audio_bell        no
visual_bell_duration     0.0
copy_on_select           no
strip_trailing_spaces    smart
url_style                curly
cursor_shape             beam
cursor_blink_interval    0.6
shell_integration        enabled
term                     xterm-kitty

# --- Tabs ------------------------------------------------------------------
tab_bar_edge             top
tab_bar_style            powerline
tab_powerline_style      slanted
active_tab_foreground    #0d120f
active_tab_background    #3ee094
active_tab_font_style    bold
inactive_tab_foreground  #66786e
inactive_tab_background  #151b17

# ===========================================================================
#  Colours — Kali cyberpunk
# ===========================================================================
background               #0d120f
foreground               #cdd6d1
selection_background     #1f4d3a
selection_foreground     #ffffff
cursor                   #3ee094
cursor_text_color        #0d120f
url_color                #3ee094

# black
color0   #0d120f
color8   #66786e
# red
color1   #ff7b72
color9   #ffa198
# green
color2   #7ee787
color10  #56d364
# yellow
color3   #e3b341
color11  #ffa657
# blue (kept blue so ANSI-coloured output stays readable)
color4   #79c0ff
color12  #a5d6ff
# magenta
color5   #d2a8ff
color13  #e2c5ff
# cyan -> mint green, so cyan-coloured CLI output matches the theme
color6   #3ee094
color14  #7ef7c0
# white
color7   #cdd6d1
color15  #ffffff

# ===========================================================================
#  Key bindings (additions only — defaults are untouched)
# ===========================================================================
map ctrl+shift+enter     new_window
map ctrl+shift+t         new_tab
map ctrl+shift+w         close_window
map ctrl+shift+equal     change_font_size all +1.0
map ctrl+shift+minus     change_font_size all -1.0
map ctrl+shift+0         change_font_size all 0
map ctrl+shift+u         kitten unicode_input
map ctrl+shift+f         show_scrollback
map ctrl+shift+o         set_background_opacity +0.02
map ctrl+shift+i         set_background_opacity -0.02
KITTYCFG
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$KITTY_TMP"
backup_and_write "$HOME/.config/kitty/kitty.conf" <"$KITTY_TMP"
rm -f "$KITTY_TMP"

# ===========================================================================
#                              PICOM
# ===========================================================================
step "Configuring Picom (conservative, VMware-safe)"

backup_and_write "$HOME/.config/picom/picom.conf" <<'PICOMCFG'
# ===========================================================================
#  Kali Rice — Picom
#  Tuned for a VMware guest: xrender backend, shadows + fading + a little
#  transparency. NO blur, NO animations, NO GLX tricks — those are what make
#  a VM feel sluggish.
# ===========================================================================

# --- Backend ---------------------------------------------------------------
# xrender is the right choice under VMware's virtual GPU: glx/egl fall back to
# llvmpipe (software GL) and burn CPU for no visual gain.
backend = "xrender";

# Tearing is very visible in a VM; xrender vsync is cheap.
# If you see stutter or input lag, set this to false.
vsync = true;

# --- Shadows ---------------------------------------------------------------
shadow = true;
shadow-radius = 12;
shadow-opacity = 0.35;
shadow-offset-x = -12;
shadow-offset-y = -8;
shadow-color = "#000000";

shadow-exclude = [
  "name = 'Notification'",
  "class_g = 'Conky'",
  "class_g ?= 'Notify-osd'",
  "class_g = 'Cairo-clock'",
  "class_g = 'Polybar'",
  "class_g = 'Xfdesktop'",
  "class_g = 'firefox' && argb",
  "_GTK_FRAME_EXTENTS@:c",
  "_NET_WM_STATE@:32a *= '_NET_WM_STATE_HIDDEN'",
  "window_type = 'dock'",
  "window_type = 'desktop'",
  "window_type = 'dnd'"
];

# --- Fading ----------------------------------------------------------------
fading = true;
fade-in-step = 0.06;
fade-out-step = 0.06;
fade-delta = 6;
no-fading-openclose = false;

fade-exclude = [
  "class_g = 'slop'"
];

# --- Transparency ----------------------------------------------------------
# Deliberately subtle. Terminals get their own opacity in kitty.conf; these
# rules cover everything else.
inactive-opacity = 1.0;
active-opacity = 1.0;
frame-opacity = 1.0;
inactive-opacity-override = false;

# No blur. Blur is the single most expensive compositor feature in a VM.
blur-background = false;

opacity-rule = [
  "94:class_g = 'kitty' && focused",
  "90:class_g = 'kitty' && !focused",
  "95:class_g = 'Rofi'",
  "95:class_g = 'Polybar'",
  "100:class_g = 'firefox'",
  "100:class_g = 'Chromium'",
  "100:fullscreen"
];

# --- General ---------------------------------------------------------------
mark-wmwin-focused = true;
mark-ovredir-focused = true;
detect-rounded-corners = true;
detect-client-opacity = true;
detect-transient = true;
detect-client-leader = true;
use-damage = true;
log-level = "warn";

# --- Window types ----------------------------------------------------------
wintypes:
{
  tooltip      = { fade = true;  shadow = false; opacity = 0.95; focus = true; };
  dock         = { shadow = false; };
  dnd          = { shadow = false; };
  popup_menu   = { opacity = 0.97; shadow = true;  };
  dropdown_menu= { opacity = 0.97; shadow = true;  };
  menu         = { opacity = 0.97; shadow = true;  };
  utility      = { shadow = true;  };
  notification = { shadow = true;  };
  desktop      = { shadow = false; };
};
PICOMCFG

backup_and_write "$HOME/.config/picom/launch.sh" 755 <<'PICOMLAUNCH'
#!/usr/bin/env bash
# Kali Rice — start Picom, replacing any running instance.
set -u

# Do not fight XFCE's own compositor.
if command -v xfconf-query >/dev/null 2>&1; then
    if [[ "$(xfconf-query -c xfwm4 -p /general/use_compositing 2>/dev/null)" == "true" ]]; then
        xfconf-query -c xfwm4 -p /general/use_compositing -s false 2>/dev/null || true
        sleep 1
    fi
fi

pkill -x picom 2>/dev/null || true
sleep 1

exec picom --config "$HOME/.config/picom/picom.conf"
PICOMLAUNCH

# ===========================================================================
#                              ROFI
# ===========================================================================
step "Configuring Rofi"

ROFI_CFG_TMP="$(mktemp)"
cat >"$ROFI_CFG_TMP" <<'ROFICFG'
/* ==========================================================================
 *  Kali Rice — Rofi
 *  Modes: drun (app launcher), run (command runner), window (switcher)
 * ========================================================================== */
configuration {
    modi:                        "drun,run,window";
    show-icons:                  true;
    icon-theme:                  "Papirus-Dark";
    terminal:                    "kitty";
    drun-display-format:         "{name}";
    display-drun:                "\u{f003b}  Apps";
    display-run:                 "\uf120  Run";
    display-window:              "\uf2d2  Windows";
    window-format:               "{w} · {c} · {t}";
    sidebar-mode:                true;
    hover-select:                true;
    me-select-entry:             "";
    me-accept-entry:             "MousePrimary";
    sort:                        true;
    matching:                    "fuzzy";
    scroll-method:               1;
    disable-history:             false;
    /* No kb-* overrides here on purpose.
     *
     * Rofi refuses to start if a binding collides with an existing one, and
     * Control+k / Control+j are taken by default (kb-remove-to-eol and
     * kb-accept-entry). Rebinding them to row navigation needs those cleared
     * FIRST, which costs you "delete to end of line" and one of the ways to
     * accept an entry — a poor trade for vim keys you did not ask for.
     *
     * Arrow keys navigate, Enter accepts, Escape cancels, and the mouse
     * bindings above make a single click launch. If you do want Ctrl+j/k:
     *     kb-remove-to-eol: "";
     *     kb-accept-entry:  "Control+m,Return,KP_Enter";
     *     kb-row-up:        "Up,Control+k";
     *     kb-row-down:      "Down,Control+j";
     */
}

@theme "kali-rice"
ROFICFG
backup_and_write "$HOME/.config/rofi/config.rasi" <"$ROFI_CFG_TMP"
rm -f "$ROFI_CFG_TMP"

ROFI_THEME_TMP="$(mktemp)"
cat >"$ROFI_THEME_TMP" <<'ROFITHEME'
/* ==========================================================================
 *  Kali Rice — Rofi theme
 * ========================================================================== */
* {
    bg:          #0d120f;
    bg-alt:      #151b17;
    bg-sel:      #1c2620;
    fg:          #cdd6d1;
    muted:       #66786e;
    line:        #26332c;
    accent:      #3ee094;
    green:       #7ee787;
    red:         #ff7b72;
    mint:        #5ec99a;
    yellow:      #e3b341;

    background-color:  transparent;
    text-color:        @fg;
    font:              "@@FONT@@ 12";
    spacing:           0;
}

window {
    transparency:      "real";
    background-color:  @bg;
    border:            2px;
    border-color:      @accent;
    border-radius:     12px;
    width:             46%;
    padding:           0;
    location:          center;
    anchor:            center;
    x-offset:          0;
    y-offset:          0;
}

mainbox {
    children:          [ inputbar, message, listview, mode-switcher ];
    padding:           14px;
    spacing:           12px;
    background-color:  transparent;
}

inputbar {
    children:          [ prompt, entry ];
    background-color:  @bg-alt;
    border:            1px;
    border-color:      @line;
    border-radius:     9px;
    padding:           10px 14px;
    spacing:           10px;
}

prompt {
    text-color:        @accent;
    vertical-align:    0.5;
}

entry {
    placeholder:       "Type to search…";
    placeholder-color: @muted;
    text-color:        @fg;
    cursor:            text;
    vertical-align:    0.5;
}

message {
    padding:           8px 12px;
    border-radius:     9px;
    background-color:  @bg-alt;
}

textbox {
    text-color:        @fg;
    vertical-align:    0.5;
}

listview {
    lines:             9;
    columns:           1;
    fixed-height:      false;
    cycle:             true;
    dynamic:           true;
    scrollbar:         true;
    spacing:           4px;
    background-color:  transparent;
}

scrollbar {
    width:             4px;
    handle-width:      4px;
    handle-color:      @accent;
    border-radius:     4px;
    background-color:  @bg-alt;
}

element {
    padding:           9px 12px;
    spacing:           12px;
    border-radius:     9px;
    cursor:            pointer;
    background-color:  transparent;
}

element normal    normal { text-color: @fg;     }
element alternate normal { text-color: @fg;     }
element normal    urgent { text-color: @red;    }
element alternate urgent { text-color: @red;    }
element normal    active { text-color: @green;  }
element alternate active { text-color: @green;  }

element selected normal {
    background-color:  @bg-sel;
    text-color:        @accent;
    border:            0 0 0 2px;
    border-color:      @accent;
}
element selected urgent { background-color: @bg-sel; text-color: @red;   }
element selected active { background-color: @bg-sel; text-color: @green; }

element-icon {
    size:              1.25em;
    vertical-align:    0.5;
    background-color:  transparent;
}

element-text {
    text-color:        inherit;
    vertical-align:    0.5;
    background-color:  transparent;
}

mode-switcher {
    spacing:           8px;
    background-color:  transparent;
}

button {
    padding:           7px;
    border-radius:     9px;
    background-color:  @bg-alt;
    text-color:        @muted;
    cursor:            pointer;
}

button selected {
    background-color:  @bg-sel;
    text-color:        @accent;
}
ROFITHEME
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$ROFI_THEME_TMP"
backup_and_write "$HOME/.config/rofi/kali-rice.rasi" <"$ROFI_THEME_TMP"
rm -f "$ROFI_THEME_TMP"

# A mouse-clickable Rofi power menu. XFCE's own logout dialog has no Lock.
backup_and_write "$HOME/.config/rice/bin/powermenu.sh" 755 <<'POWERMENU'
#!/usr/bin/env bash
# Kali Rice — Rofi power menu.
# Click an entry with the mouse, or type and press Enter.
set -u

LOCK="\uf023  Lock"
LOGOUT="\uf08b  Log out"
SUSPEND="\uf186  Suspend"
REBOOT="\uf021  Reboot"
SHUTDOWN="\uf011  Shut down"

CHOICE="$(printf '%s\n%s\n%s\n%s\n%s\n' \
            "$LOCK" "$LOGOUT" "$SUSPEND" "$REBOOT" "$SHUTDOWN" \
          | rofi -dmenu -i -p "Power" -theme-str 'listview { lines: 5; }')"

case "$CHOICE" in
    "$LOCK")
        if command -v xflock4 >/dev/null 2>&1; then xflock4
        elif command -v xfce4-screensaver-command >/dev/null 2>&1; then xfce4-screensaver-command --lock
        elif command -v xdg-screensaver >/dev/null 2>&1; then xdg-screensaver lock
        else notify-send "Power menu" "No screen locker found. Try: sudo apt install xfce4-screensaver"
        fi ;;
    "$LOGOUT")   xfce4-session-logout --logout --fast ;;
    "$SUSPEND")  systemctl suspend ;;
    "$REBOOT")   systemctl reboot ;;
    "$SHUTDOWN") systemctl poweroff ;;
esac
POWERMENU

# ===========================================================================
#                              DUNST
# ===========================================================================
step "Configuring Dunst"

DUNST_TMP="$(mktemp)"
cat >"$DUNST_TMP" <<'DUNSTCFG'
# ===========================================================================
#  Kali Rice — Dunst notifications
# ===========================================================================
[global]
    monitor = 0
    follow = mouse

    width = (280, 420)
    height = (0, 200)
    origin = top-right
    offset = (18, 18)
    scale = 0
    notification_limit = 5

    progress_bar = true
    progress_bar_height = 8
    progress_bar_frame_width = 1
    progress_bar_min_width = 180
    progress_bar_max_width = 380

    indicate_hidden = yes
    transparency = 6
    separator_height = 2
    padding = 12
    horizontal_padding = 14
    text_icon_padding = 10
    frame_width = 2
    frame_color = "#3ee094"
    separator_color = frame
    corner_radius = 10
    gap_size = 6

    sort = yes
    idle_threshold = 120

    font = @@FONT@@ 10
    line_height = 0
    markup = full
    format = "<b>%s</b>\n%b"
    alignment = left
    vertical_alignment = center
    show_age_threshold = 60
    ellipsize = middle
    ignore_newline = no
    stack_duplicates = true
    hide_duplicate_count = false
    show_indicators = yes

    enable_recursive_icon_lookup = true
    icon_theme = "Papirus-Dark"
    icon_position = left
    min_icon_size = 24
    max_icon_size = 48

    sticky_history = yes
    history_length = 30

    dmenu = /usr/bin/rofi -dmenu -p dunst
    browser = /usr/bin/xdg-open
    always_run_script = true
    title = Dunst
    class = Dunst
    ignore_dbusclose = false

    mouse_left_click = do_action, close_current
    mouse_middle_click = close_all
    mouse_right_click = close_current

[urgency_low]
    background = "#0d120f"
    foreground = "#66786e"
    frame_color = "#26332c"
    timeout = 5

[urgency_normal]
    background = "#0d120f"
    foreground = "#cdd6d1"
    frame_color = "#3ee094"
    timeout = 8

[urgency_critical]
    background = "#151b17"
    foreground = "#ff7b72"
    frame_color = "#ff7b72"
    timeout = 0

# --- Rules -----------------------------------------------------------------
[volume]
    appname = "volume"
    format = "<b>%s</b>"
    timeout = 2

[low-battery]
    appname = "*[Pp]ower*"
    urgency = critical
DUNSTCFG
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$DUNST_TMP"
backup_and_write "$HOME/.config/dunst/dunstrc" <"$DUNST_TMP"
rm -f "$DUNST_TMP"

# XFCE ships xfce4-notifyd, which claims the same D-Bus name as Dunst.
# We never uninstall it — we shadow it with a user-level D-Bus service file
# (user services take precedence over /usr/share/dbus-1/services).
if [[ -f /usr/share/dbus-1/services/org.xfce.xfce4-notifyd.service ]] || have xfce4-notifyd-config; then
    warn "xfce4-notifyd is installed and competes with Dunst for notifications."
    if ask "Shadow xfce4-notifyd so Dunst handles notifications? (reversible, nothing is uninstalled)" "Y"; then
        DUNST_BIN="$(command -v dunst || echo /usr/bin/dunst)"
        mkdir -p "$HOME/.local/share/dbus-1/services"
        backup_and_write "$HOME/.local/share/dbus-1/services/org.freedesktop.Notifications.service" <<DBUSSVC
[D-BUS Service]
Name=org.freedesktop.Notifications
Exec=$DUNST_BIN
DBUSSVC
        systemctl --user mask xfce4-notifyd.service >/dev/null 2>&1 \
            && ok "xfce4-notifyd.service masked (user scope)." \
            || info "xfce4-notifyd has no systemd user unit — D-Bus override alone is enough."
        note "To go back to XFCE notifications: rm ~/.local/share/dbus-1/services/org.freedesktop.Notifications.service && systemctl --user unmask xfce4-notifyd.service, then log out and back in."
    else
        warn "Leaving xfce4-notifyd in charge — Dunst may not receive notifications."
    fi
fi

# ===========================================================================
#                              POLYBAR
# ===========================================================================
step "Configuring Polybar"

# --- Hardware detection so modules never reference something that is absent
BAT_NAME=""
ADP_NAME=""
if [[ -d /sys/class/power_supply ]]; then
    for b in /sys/class/power_supply/BAT*; do
        [[ -e "$b" ]] || continue
        BAT_NAME="$(basename "$b")"; break
    done
    for a in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
        [[ -e "$a" ]] || continue
        ADP_NAME="$(basename "$a")"; break
    done
fi

NET_IFACE="$(ip route show default 2>/dev/null | awk '/^default/{print $5; exit}' || true)"
if [[ -z "$NET_IFACE" ]]; then
    NET_IFACE="$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -n1 || true)"
fi
[[ -z "$NET_IFACE" ]] && NET_IFACE="eth0"

NET_TYPE="wired"
[[ -d "/sys/class/net/$NET_IFACE/wireless" ]] && NET_TYPE="wireless"

MODULES_RIGHT="cpu memory filesystem network"
if have pactl || have pulseaudio || have pipewire; then
    MODULES_RIGHT="$MODULES_RIGHT pulseaudio"
else
    warn "No PulseAudio/PipeWire detected — leaving the volume module out."
fi
if [[ -n "$BAT_NAME" ]]; then
    MODULES_RIGHT="$MODULES_RIGHT battery"
    ok "Battery detected ($BAT_NAME) — battery module enabled."
else
    info "No battery in this machine — battery module omitted (this is normal in a VM)."
fi
MODULES_RIGHT="$MODULES_RIGHT tray-pad powermenu"

info "Network interface for Polybar: $NET_IFACE ($NET_TYPE)"

POLY_TMP="$(mktemp)"
cat >"$POLY_TMP" <<'POLYSTATIC'
; ===========================================================================
;  Kali Rice — Polybar
;  Sits on top of a normal XFCE session. Xfwm is still the window manager.
; ===========================================================================

[colors]
background     = #dd0d120f
background-alt = #151b17
foreground     = #cdd6d1
muted          = #66786e
line           = #26332c
accent         = #3ee094
green          = #7ee787
red            = #ff7b72
mint           = #5ec99a
yellow         = #e3b341
bright         = #7ef7c0

[bar/main]
monitor         = ${env:MONITOR:}
width           = 100%
height          = 30
offset-x        = 0
offset-y        = 0
radius          = 0
fixed-center    = true
bottom          = false

background      = ${colors.background}
foreground      = ${colors.foreground}

line-size       = 2
line-color      = ${colors.accent}
border-size     = 0
border-color    = ${colors.line}

padding-left    = 1
padding-right   = 1
module-margin   = 1

separator            = |
separator-foreground = ${colors.line}

; Polybar falls back ONLY across the fonts listed here - unlike Kitty, it does
; not search the whole system via fontconfig. So the icon font is named twice
; (text size, then a larger size for glyph alignment), a symbols-only Nerd Font
; is listed as a safety net, and emoji last.
font-0 = @@FONT@@:size=10;2
font-1 = @@FONT@@:size=13;3
font-2 = @@SYMFONT@@:size=13;3
font-3 = Noto Color Emoji:scale=10;2

modules-left   = menu xworkspaces xwindow
modules-center = date
modules-right  = @@MODULES_RIGHT@@

tray-position  = right
tray-padding   = 4
tray-maxsize   = 20
tray-background = ${colors.background}

cursor-click  = pointer
cursor-scroll = ns-resize

enable-ipc = true
; Xfwm is a plain EWMH WM: no wm-restack quirks needed.
override-redirect = false

[settings]
screenchange-reload = true
pseudo-transparency = false
compositing-background = source
compositing-foreground = over
compositing-over       = over
format-padding         = 0

; ---------------------------------------------------------------------------
;  Modules
; ---------------------------------------------------------------------------

[module/menu]
; Application launcher button. XFCE's Whisker menu lives on panel-1,
; which this rice hides so it does not overlap Polybar - so the bar
; carries its own launcher instead.
type = custom/text
content = " \uf17c "
content-foreground = ${colors.accent}
content-padding = 1
click-left = rofi -show drun
click-right = xfce4-popup-whiskermenu

[module/xworkspaces]
type = internal/xworkspaces
enable-click  = true
enable-scroll = true
pin-workspaces = true

label-active            = %name%
label-active-foreground = ${colors.accent}
label-active-underline  = ${colors.accent}
label-active-padding    = 2

label-occupied            = %name%
label-occupied-foreground = ${colors.foreground}
label-occupied-padding    = 2

label-urgent            = %name%
label-urgent-foreground = ${colors.red}
label-urgent-padding    = 2

label-empty            = %name%
label-empty-foreground = ${colors.muted}
label-empty-padding    = 2

[module/xwindow]
type = internal/xwindow
label = %title:0:70:…%
label-foreground = ${colors.muted}
label-padding = 2

[module/cpu]
type = internal/cpu
interval = 2
format = <label>
format-prefix = "\uf2db "
format-prefix-foreground = ${colors.accent}
label = "%percentage:2%%"

[module/memory]
type = internal/memory
interval = 3
format = <label>
format-prefix = "\uf1c0 "
format-prefix-foreground = ${colors.green}
label = "%percentage_used:2%%"

[module/filesystem]
type = internal/fs
mount-0 = /
interval = 60
fixed-values = true
format-mounted = <label-mounted>
format-mounted-prefix = "\uf0a0 "
format-mounted-prefix-foreground = ${colors.mint}
label-mounted = "%percentage_used%%"
; If the mount ever disappears Polybar shows this instead of dying.
label-unmounted = "%mountpoint%: n/a"
label-unmounted-foreground = ${colors.muted}

[module/pulseaudio]
type = internal/pulseaudio
; Works with PipeWire via pipewire-pulse as well.
use-ui-max = false
interval = 5
format-volume = <ramp-volume> <label-volume>
label-volume  = "%percentage%%"
label-muted   = "\uf026 muted"
label-muted-foreground = ${colors.muted}
ramp-volume-0 = "\uf026"
ramp-volume-1 = "\uf027"
ramp-volume-2 = "\uf028"
ramp-volume-foreground = ${colors.yellow}
click-right = pavucontrol

[module/date]
type = internal/date
interval = 5
date  = "%a %d %b"
time  = "%H:%M"
label = "%{F#66786e}\uf073%{F-} %date%  %{F#3ee094}\uf017%{F-} %time%"

[module/tray-pad]
type = custom/text
content = " "

[module/powermenu]
type = custom/text
content = "\uf011 "
content-foreground = ${colors.red}
content-padding = 1
click-left = @@HOME@@/.config/rice/bin/powermenu.sh
POLYSTATIC

# --- Conditional modules ---------------------------------------------------
if [[ "$NET_TYPE" == "wireless" ]]; then
    cat >>"$POLY_TMP" <<'POLYNETW'

[module/network]
type = internal/network
interface = @@IFACE@@
interface-type = wireless
interval = 5
format-connected = <label-connected>
format-connected-prefix = "\uf1eb "
format-connected-prefix-foreground = ${colors.accent}
label-connected = "%essid% %local_ip%"
format-disconnected = <label-disconnected>
label-disconnected = "\uf127 offline"
label-disconnected-foreground = ${colors.red}
POLYNETW
else
    cat >>"$POLY_TMP" <<'POLYNETE'

[module/network]
type = internal/network
interface = @@IFACE@@
interface-type = wired
interval = 5
format-connected = <label-connected>
format-connected-prefix = "\uf0ac "
format-connected-prefix-foreground = ${colors.accent}
label-connected = "%local_ip%"
format-disconnected = <label-disconnected>
label-disconnected = "\uf127 offline"
label-disconnected-foreground = ${colors.red}
POLYNETE
fi

if [[ -n "$BAT_NAME" ]]; then
    cat >>"$POLY_TMP" <<'POLYBAT'

[module/battery]
type = internal/battery
battery = @@BAT@@
adapter = @@ADP@@
full-at = 98
low-at = 15
poll-interval = 10

format-charging    = <animation-charging> <label-charging>
format-discharging = <ramp-capacity> <label-discharging>
format-full        = <label-full>
format-low         = <label-low>

label-charging    = "%percentage%%"
label-discharging = "%percentage%%"
label-full        = "\uf240 %percentage%%"
label-low         = "\uf244 %percentage%%"
label-full-foreground = ${colors.green}
label-low-foreground  = ${colors.red}

ramp-capacity-0 = "\uf244"
ramp-capacity-1 = "\uf243"
ramp-capacity-2 = "\uf242"
ramp-capacity-3 = "\uf241"
ramp-capacity-4 = "\uf240"
ramp-capacity-foreground = ${colors.green}

animation-charging-0 = "\uf244"
animation-charging-1 = "\uf243"
animation-charging-2 = "\uf242"
animation-charging-framerate = 750
animation-charging-foreground = ${colors.yellow}
POLYBAT
fi

sed -i \
    -e "s|@@FONT@@|${NERD_FONT}|g" \
    -e "s|@@SYMFONT@@|${SYMBOL_FONT:-$NERD_FONT}|g" \
    -e "s|@@MODULES_RIGHT@@|${MODULES_RIGHT}|g" \
    -e "s|@@IFACE@@|${NET_IFACE}|g" \
    -e "s|@@BAT@@|${BAT_NAME}|g" \
    -e "s|@@ADP@@|${ADP_NAME}|g" \
    -e "s|@@HOME@@|${HOME}|g" \
    "$POLY_TMP"

backup_and_write "$HOME/.config/polybar/config.ini" <"$POLY_TMP"
rm -f "$POLY_TMP"

backup_and_write "$HOME/.config/polybar/launch.sh" 755 <<'POLYLAUNCH'
#!/usr/bin/env bash
# Kali Rice — start Polybar on every connected monitor, replacing any
# running instance. Safe to run repeatedly.
set -u

CONFIG="$HOME/.config/polybar/config.ini"
LOG="${XDG_CACHE_HOME:-$HOME/.cache}/polybar.log"
mkdir -p "$(dirname "$LOG")"

if ! command -v polybar >/dev/null 2>&1; then
    echo "polybar is not installed" >&2
    exit 1
fi

# Terminate any running instance and wait for it to actually exit.
pkill -x polybar 2>/dev/null || true
for _ in {1..20}; do
    pgrep -u "$UID" -x polybar >/dev/null || break
    sleep 0.25
done

: >"$LOG"

if command -v xrandr >/dev/null 2>&1; then
    mapfile -t MONITORS < <(xrandr --query | awk '/ connected/{print $1}')
else
    MONITORS=()
fi

if [[ ${#MONITORS[@]} -eq 0 ]]; then
    polybar main >>"$LOG" 2>&1 &
    disown
else
    for m in "${MONITORS[@]}"; do
        MONITOR="$m" polybar --reload main >>"$LOG" 2>&1 &
        disown
    done
fi

echo "Polybar launched. Log: $LOG"
POLYLAUNCH

# ===========================================================================
#                              FASTFETCH
# ===========================================================================
step "Configuring Fastfetch"

backup_and_write "$HOME/.config/fastfetch/config.jsonc" <<'FFCFG'
// ==========================================================================
//  Kali Rice — Fastfetch
//  Deliberately compact: a header, the facts that matter, a colour strip.
// ==========================================================================
{
    "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",

    "logo": {
        "source": "kali_small",
        "padding": { "top": 1, "left": 2, "right": 3 }
    },

    "display": {
        "separator": "  ",
        "color": { "keys": "36", "title": "36" },
        "key": { "width": 10 }
    },

    "modules": [
        "break",
        {
            "type": "title",
            "color": { "user": "36", "host": "35" },
            "format": "{user-name}@{host-name}"
        },
        {
            "type": "separator",
            "string": "─"
        },
        { "type": "os",      "key": "\uf17c  OS",     "keyColor": "cyan"    },
        { "type": "kernel",  "key": "\uf013  Kernel", "keyColor": "cyan"    },
        { "type": "uptime",  "key": "\uf017  Uptime", "keyColor": "cyan"    },
        { "type": "packages","key": "\uf187  Pkgs",   "keyColor": "green"   },
        { "type": "shell",   "key": "\uf120  Shell",  "keyColor": "green"   },
        { "type": "de",      "key": "\uf108  DE",     "keyColor": "magenta" },
        { "type": "wm",      "key": "\uf2d2  WM",     "keyColor": "magenta" },
        { "type": "terminal","key": "\uf489  Term",   "keyColor": "magenta" },
        {
            "type": "cpu",
            "key": "\uf2db  CPU",
            "keyColor": "yellow",
            "showPeCoreCount": false,
            "temp": false
        },
        {
            "type": "memory",
            "key": "\uf1c0  RAM",
            "keyColor": "yellow",
            "format": "{used} / {total} ({percentage})"
        },
        {
            "type": "disk",
            "key": "\uf0a0  Disk",
            "keyColor": "yellow",
            "folders": "/"
        },
        {
            "type": "display",
            "key": "\uf108  Res",
            "keyColor": "green",
            "compactType": "original"
        },
        "break",
        {
            "type": "colors",
            "paddingLeft": 2,
            "symbol": "circle"
        },
        "break"
    ]
}
FFCFG

# ===========================================================================
#                              TMUX
# ===========================================================================
step "Configuring tmux"

TMUX_TMP="$(mktemp)"
cat >"$TMUX_TMP" <<'TMUXCFG'
# ===========================================================================
#  Kali Rice — tmux
#  Optional: nothing here makes tmux mandatory. Start it with `tmux`,
#  attach with `ta`. Your shell works exactly the same outside tmux.
#  Prefix is left at the default C-b so muscle memory keeps working.
# ===========================================================================

# --- Terminal / colour -----------------------------------------------------
set -g  default-terminal "tmux-256color"
set -ga terminal-overrides ",*256col*:Tc"
set -ga terminal-overrides ",xterm-kitty:Tc"
set -ga terminal-overrides ",xterm-256color:Tc"
set -as terminal-features ",xterm-kitty:RGB"

# --- Behaviour -------------------------------------------------------------
set -g  mouse on
set -g  base-index 1
setw -g pane-base-index 1
set -g  renumber-windows on
set -g  history-limit 50000
set -sg escape-time 10
set -g  focus-events on
set -g  display-time 2500
set -g  display-panes-time 2000
set -g  set-titles on
set -g  set-titles-string "#S · #W"
setw -g mode-keys vi
setw -g automatic-rename on
set -g  allow-rename off

# --- Key bindings ----------------------------------------------------------
bind r source-file ~/.config/tmux/tmux.conf \; display-message "\uf021  config reloaded"

# Splits that keep the current directory
bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"
bind c new-window      -c "#{pane_current_path}"
unbind '"'
unbind %

# Alt+arrows: move between panes without the prefix
bind -n M-Left  select-pane -L
bind -n M-Right select-pane -R
bind -n M-Up    select-pane -U
bind -n M-Down  select-pane -D

# Prefix + HJKL: resize
bind -r H resize-pane -L 5
bind -r J resize-pane -D 5
bind -r K resize-pane -U 5
bind -r L resize-pane -R 5

# vi-style copy mode, piping to the X clipboard
bind -T copy-mode-vi v send -X begin-selection
bind -T copy-mode-vi y send -X copy-pipe-and-cancel "xclip -selection clipboard -in"
bind -T copy-mode-vi MouseDragEnd1Pane send -X copy-pipe-and-cancel "xclip -selection clipboard -in"

# ===========================================================================
#  Theme — matches the desktop palette
#  bg #0d120f · bg-alt #151b17 · fg #cdd6d1 · accent #3ee094
#  green #7ee787 · mint #5ec99a · red #ff7b72 · muted #66786e
# ===========================================================================
set -g status on
set -g status-position top
set -g status-interval 5
set -g status-justify left
set -g status-style "bg=#0d120f,fg=#cdd6d1"

set -g status-left-length 40
set -g status-right-length 80

set -g status-left "#[fg=#0d120f,bg=#3ee094,bold] \uf120 #S #[fg=#3ee094,bg=#0d120f,nobold]▓▒░ "
set -g status-right "#[fg=#66786e]░▒▓#[fg=#cdd6d1,bg=#151b17] \uf007 #(whoami)@#h #[fg=#0d120f,bg=#3ee094,bold] \uf017 %H:%M "

setw -g window-status-format         "#[fg=#66786e,bg=#0d120f]  #I·#W  "
setw -g window-status-current-format "#[fg=#3ee094,bg=#151b17,bold]  #I·#W  "
setw -g window-status-separator ""
setw -g window-status-activity-style "fg=#e3b341,bg=#0d120f"
setw -g window-status-bell-style     "fg=#ff7b72,bg=#0d120f,bold"

set -g pane-border-style        "fg=#26332c"
set -g pane-active-border-style "fg=#3ee094"
set -g pane-border-lines single

set -g message-style         "bg=#151b17,fg=#3ee094,bold"
set -g message-command-style "bg=#151b17,fg=#7ee787"

setw -g mode-style "bg=#1c2620,fg=#3ee094,bold"

set -g clock-mode-colour "#3ee094"
set -g clock-mode-style 24
TMUXCFG
backup_and_write "$HOME/.config/tmux/tmux.conf" <"$TMUX_TMP"
rm -f "$TMUX_TMP"

# Older tmux (< 3.1) only reads ~/.tmux.conf.
TMUX_MAJOR_MINOR="$(tmux -V 2>/dev/null | sed -E 's/[^0-9.]*([0-9]+\.[0-9]+).*/\1/' || echo 0)"
if have tmux && awk "BEGIN{exit !(${TMUX_MAJOR_MINOR:-0} < 3.1)}"; then
    warn "tmux ${TMUX_MAJOR_MINOR} does not read ~/.config/tmux — adding a ~/.tmux.conf shim."
    backup_and_write "$HOME/.tmux.conf" <<'TMUXSHIM'
# Kali Rice — shim for tmux < 3.1
source-file ~/.config/tmux/tmux.conf
TMUXSHIM
fi

# ===========================================================================
#                          WALLPAPER
# ===========================================================================
step "Wallpaper directory"

WALLDIR="$HOME/Pictures/Wallpapers"
mkdir -p "$WALLDIR"
ok "${WALLDIR/#$HOME/\~} ready."

seed_wallpapers() {
    local found=0 src
    shopt -s nullglob
    for src in "$WALLDIR"/*.{png,jpg,jpeg,webp,PNG,JPG,JPEG}; do found=1; break; done
    if [[ $found -eq 1 ]]; then
        shopt -u nullglob
        info "Wallpapers already present — leaving the directory alone."
        return 0
    fi
    for src in /usr/share/backgrounds/kali/*.{png,jpg,jpeg} \
               /usr/share/backgrounds/kali-16x9/*.{png,jpg,jpeg} \
               /usr/share/desktop-base/active-theme/wallpaper/contents/images/*.{png,jpg,svg}
    do
        [[ -f "$src" ]] || continue
        cp -n "$src" "$WALLDIR/" 2>/dev/null || true
    done
    shopt -u nullglob
    ok "Seeded with Kali's stock wallpapers — drop your own in here."
}
seed_wallpapers

backup_and_write "$HOME/.config/rice/bin/set-wallpaper.sh" 755 <<'SETWALL'
#!/usr/bin/env bash
# Kali Rice — set the desktop wallpaper.
#   set-wallpaper.sh [/path/to/image]
# With no argument, picks a random image from ~/Pictures/Wallpapers.
# Prefers xfdesktop (the XFCE way); falls back to feh.
set -euo pipefail

WALLDIR="$HOME/Pictures/Wallpapers"
IMG="${1:-}"

if [[ -z "$IMG" ]]; then
    IMG="$(find "$WALLDIR" -maxdepth 1 -type f \
             \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' \) \
           | shuf -n1 || true)"
fi

[[ -n "$IMG" && -f "$IMG" ]] || { echo "No wallpaper found in $WALLDIR" >&2; exit 1; }

if command -v xfconf-query >/dev/null 2>&1 && pgrep -x xfdesktop >/dev/null 2>&1; then
    applied=0
    while IFS= read -r prop; do
        xfconf-query -c xfce4-desktop -p "$prop" -s "$IMG" 2>/dev/null && applied=1
        # image-style 5 = "zoomed"
        xfconf-query -c xfce4-desktop -p "${prop%/last-image}/image-style" \
            -n -t int -s 5 2>/dev/null || true
    done < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$' || true)
    if [[ $applied -eq 1 ]]; then
        echo "Wallpaper set via xfdesktop: $IMG"
        exit 0
    fi
fi

if command -v feh >/dev/null 2>&1; then
    feh --no-fehbg --bg-fill "$IMG"
    echo "Wallpaper set via feh: $IMG"
else
    echo "Neither xfdesktop nor feh could set the wallpaper." >&2
    exit 1
fi
SETWALL

# ===========================================================================
#                          XFCE SETTINGS
# ===========================================================================
step "Applying XFCE settings"

xq() {  # xq <channel> <property> <type> <value>   — create if missing, set if present
    local ch="$1" prop="$2" type="$3" val="$4"
    xfconf-query -c "$ch" -p "$prop" -n -t "$type" -s "$val" >/dev/null 2>&1 \
        || xfconf-query -c "$ch" -p "$prop" -t "$type" -s "$val" >/dev/null 2>&1 \
        || { warn "Could not set $ch$prop"; return 0; }
    ok "$ch$prop = $val"
}

pick_theme() {  # pick_theme <subdir> <candidates...>
    local sub="$1"; shift
    local t d
    for t in "$@"; do
        for d in "$HOME/.themes/$t" "/usr/share/themes/$t"; do
            if [[ -d "$d/$sub" ]]; then echo "$t"; return 0; fi
        done
    done
    return 1
}

if ! have xfconf-query; then
    warn "xfconf-query not found — skipping all XFCE settings."
    note "xfconf-query is missing; XFCE appearance/compositor settings were not applied. Install 'xfconf' and re-run."
elif [[ -z "${DISPLAY:-}" ]]; then
    warn "No \$DISPLAY — skipping XFCE settings. Re-run this script inside your XFCE session."
    note "XFCE settings (dark theme, compositor off, shortcuts) were skipped because there was no X session. Re-run the script from a terminal inside XFCE."
else
    backup_path "$HOME/.config/xfce4/xfconf"

    # --- GTK theme ---------------------------------------------------------
    GTK_THEME="$(pick_theme gtk-3.0 Kali-Dark Adwaita-dark Greybird-dark Arc-Dark Materia-dark 2>/dev/null || echo "")"
    if [[ -n "$GTK_THEME" ]]; then
        xq xsettings /Net/ThemeName string "$GTK_THEME"
    else
        warn "No dark GTK theme found in /usr/share/themes — leaving the current theme."
        note "No dark GTK theme was available. Install one (e.g. 'sudo apt install arc-theme') and pick it in Settings > Appearance."
    fi

    # --- Xfwm window-decoration theme --------------------------------------
    XFWM_THEME="$(pick_theme xfwm4 Kali-Dark Adwaita-dark Greybird-dark Arc-Dark Default 2>/dev/null || echo "")"
    [[ -n "$XFWM_THEME" ]] && xq xfwm4 /general/theme string "$XFWM_THEME"

    # --- Icons -------------------------------------------------------------
    if [[ -d /usr/share/icons/Papirus-Dark ]]; then
        xq xsettings /Net/IconThemeName string "Papirus-Dark"
    else
        warn "Papirus-Dark not found — icon theme unchanged."
    fi

    # --- Cursor ------------------------------------------------------------
    for cur in Breeze_Snow Breeze DMZ-Black Adwaita; do
        if [[ -d "/usr/share/icons/$cur" ]]; then
            xq xsettings /Gtk/CursorThemeName string "$cur"
            xq xsettings /Gtk/CursorThemeSize  int    24
            break
        fi
    done

    # --- Fonts -------------------------------------------------------------
    xq xsettings /Gtk/FontName        string "Cantarell 10"
    xq xsettings /Gtk/MonospaceFontName string "${NERD_FONT} 10"
    xq xsettings /Xft/Antialias int 1
    xq xsettings /Xft/Hinting   int 1
    xq xsettings /Xft/HintStyle string "hintslight"
    xq xsettings /Xft/RGBA      string "rgb"

    # --- Compositor: hand it to Picom --------------------------------------
    # XFCE's built-in compositor and Picom cannot both own the X composite
    # overlay. Disabling xfwm4's is what makes Picom work at all.
    xq xfwm4 /general/use_compositing bool false
    ok "XFCE's built-in compositor disabled (Picom takes over)."

    # --- Xfwm: keep normal mouse-driven window management ------------------
    xq xfwm4 /general/click_to_focus            bool   true
    xq xfwm4 /general/focus_delay               int    0
    xq xfwm4 /general/raise_on_click            bool   true
    xq xfwm4 /general/box_move                  bool   false
    xq xfwm4 /general/box_resize                bool   false
    xq xfwm4 /general/snap_to_border            bool   true
    xq xfwm4 /general/snap_to_windows           bool   true
    xq xfwm4 /general/snap_width                int    10
    xq xfwm4 /general/wrap_workspaces           bool   false
    xq xfwm4 /general/workspace_count           int    4
    xq xfwm4 /general/title_alignment           string "center"

    # --- VM-friendly desktop behaviour -------------------------------------
    xq xfwm4 /general/use_compositing bool false

    # --- Terminal default --------------------------------------------------
    if have kitty; then
        xq xfce4-session /general/TerminalEmulator string "kitty" 2>/dev/null || true
    fi

    # --- Keyboard shortcuts: only create, never clobber --------------------
    set_shortcut() {
        # Two statements on purpose: bash expands every word of a `local`
        # command before any of its assignments take effect, so referencing
        # $key on the same line that declares it is an unbound variable
        # under `set -u`.
        local key="$1" cmd="$2"
        local prop="/commands/custom/$key"
        if xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" >/dev/null 2>&1; then
            info "shortcut already bound, left alone: $key"
        else
            xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" -n -t string -s "$cmd" \
                >/dev/null 2>&1 && ok "shortcut $key -> $cmd" \
                || warn "could not bind $key"
        fi
    }
    if have rofi; then
        set_shortcut "<Super>space"  "rofi -show drun"
        set_shortcut "<Super>r"      "rofi -show run"
        set_shortcut "<Super>w"      "rofi -show window"
    fi
    have kitty && set_shortcut "<Super>Return" "kitty"
    set_shortcut "<Super>x" "$HOME/.config/rice/bin/powermenu.sh"

    # --- Screen lock -------------------------------------------------------
    # xflock4 is only a dispatcher: it runs xfce4-session's LockCommand, or
    # failing that the first locker it can find. Pin it to xfce4-screensaver.
    # light-locker, the usual alternative, works only under LightDM, so Lock
    # would silently stop working the moment the login screen moves to SDDM.
    if have xfce4-screensaver-command; then
        xq xfce4-session /general/LockCommand string "xfce4-screensaver-command --lock"
    else
        warn "xfce4-screensaver is missing; the power menu's Lock may do nothing."
    fi

    # --- Clipboard history -------------------------------------------------
    # An X11 selection dies with the app that owns it. Clipman keeps a copy.
    # Its icon sits in Polybar's tray; Super+V pops the history at the cursor.
    have xfce4-clipman-history && set_shortcut "<Super>v" "xfce4-clipman-history"

    # --- XFCE panel vs Polybar --------------------------------------------
    if xfconf-query -c xfce4-panel -p /panels >/dev/null 2>&1; then
        CUR_AUTOHIDE="$(xfconf-query -c xfce4-panel -p /panels/panel-1/autohide-behavior 2>/dev/null || echo 0)"
        if [[ "$CUR_AUTOHIDE" == "2" ]]; then
            ok "XFCE panel-1 is already set to always hide."
        else
            warn "Polybar sits at the top of the screen, where XFCE's panel-1 usually lives."
            warn "They will overlap unless panel-1 is hidden or moved."
            if ask "Set XFCE panel-1 to 'always hide' so Polybar is visible? (reversible in Panel Preferences)" "Y"; then
                xq xfce4-panel /panels/panel-1/autohide-behavior int 2
                have xfce4-panel && (xfce4-panel -r >/dev/null 2>&1 &) || true
                note "XFCE panel-1 was set to always hide. To bring it back: Settings > Panel > Panel 1 > Automatically hide the panel = Never (or run: xfconf-query -c xfce4-panel -p /panels/panel-1/autohide-behavior -s 0)."
            else
                note "XFCE panel-1 was left visible; it will overlap Polybar. Either hide panel-1, move it to the bottom, or set 'bottom = true' in ~/.config/polybar/config.ini."
            fi
        fi
    fi
fi

# --- GTK 3 dark preference (applies to apps that honour it) ----------------
GTK3_INI="$HOME/.config/gtk-3.0/settings.ini"
mkdir -p "$(dirname "$GTK3_INI")"
if [[ -f "$GTK3_INI" ]]; then
    backup_path "$GTK3_INI"
    if grep -q '^gtk-application-prefer-dark-theme' "$GTK3_INI"; then
        sed -i 's|^gtk-application-prefer-dark-theme.*|gtk-application-prefer-dark-theme=1|' "$GTK3_INI"
    else
        # Insert under [Settings] if present, otherwise append the section.
        if grep -q '^\[Settings\]' "$GTK3_INI"; then
            sed -i '0,/^\[Settings\]/s//[Settings]\ngtk-application-prefer-dark-theme=1/' "$GTK3_INI"
        else
            printf '\n[Settings]\ngtk-application-prefer-dark-theme=1\n' >>"$GTK3_INI"
        fi
    fi
    ok "Updated ${GTK3_INI/#$HOME/\~} (dark preference)."
else
    backup_and_write "$GTK3_INI" <<'GTK3'
[Settings]
gtk-application-prefer-dark-theme=1
gtk-enable-animations=false
GTK3
fi

# ===========================================================================
#                          AUTOSTART
# ===========================================================================
step "Configuring XFCE autostart"

# Fixed filenames mean re-running this script can never create duplicates.
write_autostart() {
    local name="$1" title="$2" comment="$3" exec_line="$4" delay="${5:-0}"
    backup_and_write "$HOME/.config/autostart/${name}.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Version=1.0
Name=${title}
Comment=${comment}
Exec=${exec_line}
Terminal=false
NoDisplay=false
StartupNotify=false
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=${delay}
X-KDE-autostart-after=panel
DESKTOP
}

if have picom; then
    write_autostart "rice-picom" "Picom (rice)" \
        "X11 compositor — replaces XFCE's built-in compositor" \
        "$HOME/.config/picom/launch.sh" 2
else
    warn "picom not installed — no autostart entry created."
fi

if have polybar; then
    write_autostart "rice-polybar" "Polybar (rice)" \
        "Status bar" \
        "$HOME/.config/polybar/launch.sh" 3
else
    warn "polybar not installed — no autostart entry created."
fi

if have dunst; then
    write_autostart "rice-dunst" "Dunst (rice)" \
        "Notification daemon" \
        "$(command -v dunst)" 1
else
    warn "dunst not installed — no autostart entry created."
fi

# Two lockers would both react to idle and to xflock4. When xfce4-screensaver
# is present, hide light-locker's system-wide autostart for this user only.
if have xfce4-screensaver && [[ -f /etc/xdg/autostart/light-locker.desktop ]]; then
    backup_and_write "$HOME/.config/autostart/light-locker.desktop" <<'LLOFF'
[Desktop Entry]
Type=Application
Name=Screen Locker
Hidden=true
LLOFF
    note "light-locker's autostart is hidden in favour of xfce4-screensaver. Undo: rm ~/.config/autostart/light-locker.desktop"
fi

# Clean up entries from earlier hand-rolled versions of this rice, which used
# %h in Exec= (not a valid desktop-entry field code).
for stale in picom polybar dunst; do
    f="$HOME/.config/autostart/${stale}.desktop"
    if [[ -f "$f" ]] && grep -q '%h/' "$f" 2>/dev/null; then
        backup_path "$f"
        rm -f "$f"
        warn "Removed broken legacy autostart entry: ${stale}.desktop (backed up)"
    fi
done

# ===========================================================================
#                          DEFAULT SHELL
# ===========================================================================
step "Default shell"

ZSH_PATH="$(command -v zsh || true)"
if [[ -z "$ZSH_PATH" ]]; then
    warn "zsh is not installed — cannot set it as your shell."
elif [[ "$(getent passwd "$RUN_USER" | cut -d: -f7)" == "$ZSH_PATH" ]]; then
    ok "Zsh is already your login shell."
else
    if ask "Set Zsh as your login shell?" "Y"; then
        grep -qxF "$ZSH_PATH" /etc/shells || echo "$ZSH_PATH" | $SUDO tee -a /etc/shells >/dev/null
        [[ -s "$RICE_STATE_DIR/original-shell" ]] || getent passwd "$RUN_USER" | cut -d: -f7 >"$RICE_STATE_DIR/original-shell" || true
        if $SUDO chsh -s "$ZSH_PATH" "$RUN_USER" 2>/dev/null; then
            ok "Login shell set to $ZSH_PATH (takes effect at next login)."
        else
            warn "chsh failed. Run manually:  chsh -s $ZSH_PATH"
            note "Could not change your login shell automatically. Run: chsh -s $ZSH_PATH"
        fi
    else
        note "Login shell unchanged. Start zsh manually, or run: chsh -s $ZSH_PATH"
    fi
fi

# ===========================================================================
#                          LIVE APPLY (best effort)
# ===========================================================================
if [[ -n "${DISPLAY:-}" ]]; then
    step "Starting the new session components"
    if have dunst; then
        pkill -x dunst 2>/dev/null || true
        sleep 0.5
        (setsid dunst >/dev/null 2>&1 &) && ok "Dunst restarted."
    fi
    if have picom; then
        ("$HOME/.config/picom/launch.sh" >/dev/null 2>&1 &) && ok "Picom starting…"
    fi
    if have polybar; then
        sleep 1
        ("$HOME/.config/polybar/launch.sh" >/dev/null 2>&1 &) && ok "Polybar starting…"
    fi
    if have notify-send; then
        sleep 1
        notify-send -u normal "Kali Rice" "Installation finished — welcome back." 2>/dev/null || true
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
        printf '    %-14s %sok%s   %s\n' "$label" "$C_GREEN" "$C_RESET" "$(command -v "$bin")"
    else
        printf '    %-14s %sMISSING%s\n' "$label" "$C_RED" "$C_RESET"
        CHECK_FAIL=1
    fi
}

echo "  Desktop"
for b in xfwm4 xfce4-session polybar rofi picom dunst feh xfce4-screensaver xfce4-clipman; do check "$b"; done
echo
echo "  Terminal"
for b in kitty zsh tmux starship; do check "$b"; done
echo
echo "  CLI"
check eza; check vivid; check zoxide; check fzf
check "$(have bat && echo bat || echo batcat)" "bat"
check rg "ripgrep"
check "$(have fd && echo fd || echo fdfind)" "fd"
check btop; check fastfetch; check broot; check dust
echo
echo "  VMware"
for b in vmtoolsd vmware-user; do
    have "$b" && printf '    %-14s %sok%s\n' "$b" "$C_GREEN" "$C_RESET" \
              || printf '    %-14s %s--%s   (only present inside VMware)\n' "$b" "$C_DIM" "$C_RESET"
done

echo
echo "  Config files"
for f in \
    "$HOME/.zshrc" \
    "$HOME/.config/zsh/rice.zsh" \
    "$HOME/.config/starship.toml" \
    "$HOME/.config/kitty/kitty.conf" \
    "$HOME/.config/polybar/config.ini" \
    "$HOME/.config/polybar/launch.sh" \
    "$HOME/.config/rofi/config.rasi" \
    "$HOME/.config/rofi/kali-rice.rasi" \
    "$HOME/.config/picom/picom.conf" \
    "$HOME/.config/dunst/dunstrc" \
    "$HOME/.config/fastfetch/config.jsonc" \
    "$HOME/.config/tmux/tmux.conf" \
    "$HOME/.config/bat/config" \
    "$HOME/.config/ripgrep/ripgreprc" \
    "$HOME/.config/rice/bin/powermenu.sh"
do
    if [[ -f "$f" ]]; then
        printf '    %s✓%s %s\n' "$C_GREEN" "$C_RESET" "${f/#$HOME/\~}"
    else
        printf '    %s✗%s %s\n' "$C_RED" "$C_RESET" "${f/#$HOME/\~}"
        CHECK_FAIL=1
    fi
done

# Config syntax sanity checks
echo
if have polybar; then
    if polybar --config="$HOME/.config/polybar/config.ini" --dump=width main >/dev/null 2>&1; then
        ok "Polybar config parses."
    else
        warn "Polybar could not parse its config — check ~/.cache/polybar.log after login."
    fi
fi
if have picom; then
    if timeout 3 picom --config "$HOME/.config/picom/picom.conf" --diagnostics >/dev/null 2>&1; then
        ok "Picom config parses."
    else
        info "Picom diagnostics unavailable (older build) — not a problem."
    fi
fi
if have dunst; then
    dunst --help >/dev/null 2>&1 && ok "Dunst present."
fi

# ===========================================================================
#                          SUMMARY
# ===========================================================================
if [[ ${#FAILED_PKGS[@]} -gt 0 ]]; then
    step "Packages that FAILED to install"
    printf '%s\n' "${FAILED_PKGS[@]}" | sort -u | sed 's/^/    /'
    cat <<'FAILEDHELP'

    These exist in the repositories but dpkg refused to install them, so the
    script carried on without them. Everything else was installed and
    configured normally — re-running the script after fixing these is safe.

    Diagnose one at a time; the real error is in apt's output, not in the
    "sub-process /usr/bin/dpkg returned an error code (1)" summary line:

        sudo apt-get install <package>

    The usual causes, in order of likelihood:

      * A previous apt run was interrupted:
            sudo dpkg --configure -a
            sudo apt-get -f install

      * Out of disk space:
            df -h /
            sudo apt-get clean

      * Stale package lists after a Kali mirror sync:
            sudo apt-get update && sudo apt-get full-upgrade

      * A package's post-install script genuinely failing. Read the last
        20 lines of the apt output — it names the package and the reason.

FAILEDHELP
fi

if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    step "Packages not found in your repositories"
    printf '    %s\n' "${MISSING_PKGS[@]}" | sort -u | sed 's/^/    /'
    cat <<'MISSINGHELP'

    These were skipped rather than failing the install. Most likely causes:

      * Kali rolling had not yet synced the package when you ran apt update.
        Try:   sudo apt update && sudo apt install <name>

      * The name differs on your release. Search for it:
               apt-cache search <keyword>

      * It is genuinely not packaged for Debian/Kali (starship and Nerd Fonts
        are the usual examples). Those are handled separately by this script.
MISSINGHELP
fi

if [[ ${#NOTES[@]} -gt 0 ]]; then
    step "Things you should know"
    for n in "${NOTES[@]}"; do
        printf '    %s•%s %s\n\n' "$C_YELLOW" "$C_RESET" "$n"
    done
fi

cat <<FINAL

${C_ACC}============================================================${C_RESET}
${C_BOLD}                 INSTALLATION COMPLETE${C_RESET}
${C_ACC}============================================================${C_RESET}

  Backup of everything this script touched:
      ${BACKUP_DIR/#$HOME/\~}

  To undo a single file:
      cp ${BACKUP_DIR/#$HOME/\~}/.zshrc ~/.zshrc
  To undo everything (restores replaced files, removes the ones the rice
  added, and puts your login shell and notifications back):
      ~/.config/rice/bin/undo-rice.sh

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}NEXT STEP — reboot${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

      sudo reboot

  A full reboot (not just a logout) is worth it here: it picks up the
  VMware tools services, your new login shell, the masked notification
  daemon and the autostart entries in one go.

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}AFTER REBOOT — what you should see${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  1. Log in to the XFCE session (the default — do not pick anything else).
  2. Polybar appears along the top of the screen.
  3. Windows have soft shadows and fade in/out (that is Picom).
  4. Open a terminal: you get Zsh with the Starship prompt and a
     compact Fastfetch banner.

  Xfwm is still your window manager. Drag titlebars, resize edges,
  minimise, maximise, snap to screen edges — all unchanged.

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}TESTING — run these one at a time${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  Terminal / shell
      kitty                      # the themed terminal
      exec zsh                   # reload the shell in place
      ll                         # eza, long + hidden + git status
      lt                         # eza tree view
      cat ~/.zshrc               # bat, syntax highlighted
      rg TODO ~/.config          # ripgrep with the rice config
      fd -e conf                 # fd (Debian's fdfind)
      z <partial-dir-name>       # zoxide jump
      Ctrl+R / Ctrl+T / Alt+C    # fzf history, files, directories
      btop                       # themed system monitor
      fastfetch                  # system info panel
      tmux                       # themed multiplexer (Ctrl+b then d to detach)

  Desktop
      Super + Space              # Rofi application launcher
      Super + R                  # Rofi command runner
      Super + W                  # Rofi window switcher
      Super + Return             # new Kitty window
      notify-send "Test" "Dunst is alive"

  Restart a component without logging out
      ~/.config/polybar/launch.sh
      ~/.config/picom/launch.sh
      pkill dunst && dunst &

  Wallpaper
      cp yourimage.png ~/Pictures/Wallpapers/
      ~/.config/rice/bin/set-wallpaper.sh                 # random
      ~/.config/rice/bin/set-wallpaper.sh ~/Pictures/Wallpapers/yourimage.png

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}TROUBLESHOOTING${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  Polybar missing or overlapping the XFCE panel
      cat ~/.cache/polybar.log
      Settings > Panel > Panel 1 > set "Automatically hide" or move it
      to the bottom. Or set "bottom = true" in
      ~/.config/polybar/config.ini.

  No shadows / Picom not running
      pgrep -a picom
      xfconf-query -c xfwm4 -p /general/use_compositing      # must be false
      ~/.config/picom/launch.sh                              # watch for errors

  Sluggish or tearing inside VMware
      Set  vsync = false  in ~/.config/picom/picom.conf, or disable Picom
      entirely:  rm ~/.config/autostart/rice-picom.desktop
      Confirm 3D acceleration is enabled in the VM's display settings.

  Boxes instead of icons
      A Nerd Font is not installed. Get one from nerdfonts.com, unzip into
      ~/.local/share/fonts, run  fc-cache -f , then update the font name in
      kitty.conf, polybar/config.ini, rofi/kali-rice.rasi and dunst/dunstrc.

  Notifications not appearing
      pgrep -a dunst
      ls ~/.local/share/dbus-1/services/          # the Dunst override

  Want the old setup back
      ~/.config/rice/bin/undo-rice.sh   &&  sudo reboot

${C_ACC}============================================================${C_RESET}

FINAL

if [[ $CHECK_FAIL -eq 1 ]]; then
    warn "Some components are missing — see the verification section above."
fi

exit 0
