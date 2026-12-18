#!/usr/bin/env bash
# ============================================================================
#  Ubuntu 24.04 LTS — XFCE "Tokyo Night" Rice Installer
#  ---------------------------------------------------------------------------
#  Target : Ubuntu 24.04 LTS (noble), inside a VM with NO GPU acceleration
#  Desktop: XFCE / Xfwm on X11 — normal mouse-driven window management
#  Look   : Tokyo Night, ported from a Hyprland dotfiles stack to X11
#
#           Waybar  -> Polybar        SwayNC  -> Dunst
#           wofi    -> Rofi           swww    -> feh / xfdesktop
#           wlogout -> Rofi powermenu Hyprland compositing -> Picom
#           Kitty, Starship, fastfetch, btop, cava carry over unchanged.
#
#  XFCE becomes your default session. GNOME is left installed and selectable
#  at the login screen unless you explicitly pass --purge-gnome.
#
#  Every file this script touches is backed up first, into a timestamped
#  directory under ~/.rice-backups/.
#
#  Usage:
#      sed -i 's/\r$//' install-ubuntu-xfce-rice.sh   # if copied from Windows
#      chmod +x install-ubuntu-xfce-rice.sh
#      ./install-ubuntu-xfce-rice.sh
#
#      -y                    assume yes to every prompt
#      --upgrade             also run apt full-upgrade
#      --no-font-download    never fetch a Nerd Font from GitHub
#      --keep-gnome-default  do not change your default login session
#      --purge-gnome         remove Ubuntu's GNOME desktop (destructive, asks)
#      --help
# ============================================================================

set -Eeuo pipefail

RICE_VERSION="1.0-ubuntu"

# ---------------------------------------------------------------------------
#  Tokyo Night palette (single source of truth — mirrored into every config)
# ---------------------------------------------------------------------------
#   bg        #1a1b26    background
#   bg-dark   #16161e    panels, float windows
#   bg-hl     #292e42    selection / highlight
#   line      #3b4261    borders, dividers
#   muted     #565f89    comments, de-emphasised text
#   fg        #c0caf5    body text
#   fg-dark   #a9b1d6    secondary text
#
#   blue      #7aa2f7    PRIMARY ACCENT
#   cyan      #7dcfff    secondary accent
#   purple    #bb9af7    tertiary accent
#   green     #9ece6a    ok / success
#   yellow    #e0af68    warning
#   orange    #ff9e64    emphasis
#   red       #f7768e    error / critical
# ---------------------------------------------------------------------------

ASSUME_YES=0
DO_FULL_UPGRADE=0
ALLOW_FONT_DOWNLOAD=1
SET_DEFAULT_SESSION=1
PURGE_GNOME=0

usage() {
    cat <<'USAGE'
Ubuntu 24.04 XFCE Tokyo Night Rice Installer

  -y, --yes                Assume "yes" for every prompt (non-interactive).
      --upgrade            Also run "apt full-upgrade" (off by default).
      --no-font-download   Never download a Nerd Font from GitHub. Icons in
                           Polybar/Starship/Kitty will then render as boxes.
      --keep-gnome-default Leave your default login session alone. XFCE is
                           still installed and selectable at the login screen.
      --purge-gnome        Remove Ubuntu's GNOME desktop after XFCE is working.
                           DESTRUCTIVE and awkward to undo. Always confirms
                           first, even with -y. Off by default.
  -h, --help               Show this help.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)             ASSUME_YES=1 ;;
        --upgrade)            DO_FULL_UPGRADE=1 ;;
        --no-font-download)   ALLOW_FONT_DOWNLOAD=0 ;;
        --keep-gnome-default) SET_DEFAULT_SESSION=0 ;;
        --purge-gnome)        PURGE_GNOME=1 ;;
        -h|--help)            usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
#  Output helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m';       C_ACC=$'\033[38;5;111m'
    C_GREEN=$'\033[38;5;150m'; C_RED=$'\033[38;5;210m'
    C_YELLOW=$'\033[38;5;180m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'
else
    C_RESET=; C_ACC=; C_GREEN=; C_RED=; C_YELLOW=; C_DIM=; C_BOLD=
fi

step() { printf '\n%s==>%s %s%s%s\n' "$C_ACC" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
ok()   { printf '    %s[ok]%s   %s\n' "$C_GREEN"  "$C_RESET" "$*"; }
info() { printf '    %s[..]%s   %s\n' "$C_DIM"    "$C_RESET" "$*"; }
warn() { printf '    %s[!!]%s   %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
err()  { printf '    %s[xx]%s   %s\n' "$C_RED"    "$C_RESET" "$*" >&2; }

NOTES=()
note() { NOTES+=("$1"); }

# Report failures with the actual source line, not just a number. Under
# "set -u" bash names the unbound variable but points at the enclosing
# construct, which is often a comment — printing the line makes it obvious.
on_err() {
    local ec=$? line="${1:-?}" src=""
    err "Failed at line ${line} (exit ${ec})"
    err "  command: ${BASH_COMMAND:-<unknown>}"
    [[ "$line" =~ ^[0-9]+$ ]] && src="$(sed -n "${line}p" "$0" 2>/dev/null || true)"
    [[ -n "$src" ]] && err "  source : ${src}"
    err "  backup : ${BACKUP_DIR:-<none created yet>}"
}
trap 'on_err "$LINENO"' ERR

# $USER is NOT guaranteed to be set — su, sudo -i, cron and non-login shells
# all leave it empty or stale, which is fatal under "set -u". id(1) always
# works, so everything below uses RUN_USER instead.
RUN_USER="$(id -un)"

ask() {
    local q="$1" default="${2:-N}" reply
    if [[ $ASSUME_YES -eq 1 ]]; then return 0; fi
    if [[ ! -t 0 ]]; then [[ "$default" == "Y" ]] && return 0 || return 1; fi
    local hint="[y/N]"; [[ "$default" == "Y" ]] && hint="[Y/n]"
    read -rp "    ${C_ACC}??${C_RESET}   $q $hint " reply || reply=""
    reply="${reply:-$default}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

# Always prompts, even under -y. For irreversible actions only.
ask_hard() {
    local q="$1" reply
    if [[ ! -t 0 ]]; then
        warn "Not interactive — refusing to do this unattended: $q"
        return 1
    fi
    read -rp "    ${C_RED}!!${C_RESET}   $q  Type exactly YES to proceed: " reply || reply=""
    [[ "$reply" == "YES" ]]
}

have() { command -v "$1" >/dev/null 2>&1; }

cat <<BANNER

${C_ACC}============================================================${C_RESET}
${C_BOLD}    UBUNTU 24.04 · XFCE · TOKYO NIGHT RICE  v${RICE_VERSION}${C_RESET}
${C_ACC}============================================================${C_RESET}

  Desktop     XFCE / Xfwm on X11 — mouse-driven, nothing keyboard-only
              Polybar, Rofi, Picom, Dunst, Feh
  Terminal    Kitty (tuned for software rendering), Zsh, Starship, tmux
  CLI         eza, vivid, bat, fzf, zoxide, ripgrep, fd, btop, cava, fastfetch,
              broot, dust
  Look        Tokyo Night, Papirus-Dark icons, JetBrainsMono Nerd Font
  VM          Guest tools matched to your hypervisor, effects kept cheap

  XFCE becomes your default session. GNOME stays installed and
  selectable at the login screen unless you passed --purge-gnome.

BANNER

# ---------------------------------------------------------------------------
#  1. Pre-flight
# ---------------------------------------------------------------------------
step "Pre-flight checks"

if [[ ${EUID} -eq 0 ]]; then
    err "Do not run this script as root or with sudo."
    err "It configures YOUR home directory. Run it as your normal user."
    exit 1
fi

[[ -r /etc/os-release ]] || { err "Cannot read /etc/os-release."; exit 1; }
# shellcheck disable=SC1091
. /etc/os-release

if [[ "${ID:-}" == "ubuntu" ]]; then
    ok "Ubuntu detected: ${PRETTY_NAME:-ubuntu}"
    if [[ "${VERSION_ID:-}" != "24.04" ]]; then
        warn "This script was written and package-checked against 24.04 LTS (noble)."
        warn "You are on ${VERSION_ID:-unknown}. Package names may differ."
        ask "Continue anyway?" "Y" || { info "Aborted."; exit 1; }
    fi
elif [[ "${ID_LIKE:-}" == *"ubuntu"* || "${ID_LIKE:-}" == *"debian"* ]]; then
    warn "Detected ${PRETTY_NAME:-unknown} — Debian-family but not Ubuntu."
    ask "Continue anyway?" "N" || { info "Aborted."; exit 1; }
else
    err "This is not an Ubuntu system (ID=${ID:-unknown})."
    exit 1
fi

have sudo    || { err "sudo is not installed."; exit 1; }
have apt-get || { err "apt-get not found."; exit 1; }

info "Requesting sudo up front…"
sudo -v

# sudo resets the environment by default (env_reset in /etc/sudoers), so
# exporting DEBIAN_FRONTEND here does NOT reach apt-get run under sudo.
# Every apt call below therefore passes it inline: sudo VAR=val apt-get ...
export DEBIAN_FRONTEND=noninteractive
APT_ENV=(DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true)

if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
    warn "No graphical session detected (no \$DISPLAY / \$WAYLAND_DISPLAY)."
    warn "Packages and dotfiles will install fine, but XFCE settings (xfconf)"
    warn "will be skipped. Re-run this script from inside a desktop session."
fi

if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    info "You are currently on a Wayland session (GNOME's default)."
    info "That is fine — XFCE is X11 and you will land in it after logging out."
fi

# --- Hypervisor detection --------------------------------------------------
VIRT="none"
have systemd-detect-virt && VIRT="$(systemd-detect-virt 2>/dev/null || true)"; VIRT="${VIRT:-none}"
case "$VIRT" in
    vmware)          ok "VMware guest detected." ;;
    oracle)          ok "VirtualBox guest detected." ;;
    kvm|qemu)        ok "QEMU/KVM guest detected." ;;
    microsoft)       ok "Hyper-V guest detected." ;;
    none)            info "No hypervisor detected — bare metal, or detection unavailable." ;;
    *)               info "Hypervisor reported as: $VIRT" ;;
esac

# No GPU in this VM: everything below assumes software rendering (llvmpipe).
GL_RENDERER=""
if have glxinfo; then
    GL_RENDERER="$(glxinfo -B 2>/dev/null | awk -F': ' '/OpenGL renderer/{print $2; exit}' || true)"
    [[ -n "$GL_RENDERER" ]] && info "OpenGL renderer: $GL_RENDERER"
fi

# ---------------------------------------------------------------------------
#  2. Backups
# ---------------------------------------------------------------------------
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$HOME/.rice-backups/$TIMESTAMP"
mkdir -p "$BACKUP_DIR"

step "Backup directory"
ok "${BACKUP_DIR/#$HOME/\~}"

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
            rm -f "$tmp"; return 0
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
    "$HOME/.zshrc" "$HOME/.zshenv" "$HOME/.zprofile" "$HOME/.bashrc" \
    "$HOME/.p10k.zsh" "$HOME/.tmux.conf" \
    "$HOME/.config/starship.toml" "$HOME/.config/zsh" \
    "$HOME/.config/polybar" "$HOME/.config/rofi" "$HOME/.config/picom" \
    "$HOME/.config/dunst" "$HOME/.config/kitty" "$HOME/.config/fastfetch" \
    "$HOME/.config/tmux" "$HOME/.config/bat" "$HOME/.config/btop" \
    "$HOME/.config/cava" "$HOME/.config/fd" "$HOME/.config/ripgrep" \
    "$HOME/.config/gtk-3.0/settings.ini" "$HOME/.config/gtk-4.0/settings.ini" \
    "$HOME/.config/autostart" "$HOME/.config/xfce4" \
    "$HOME/.config/terminator"
do
    backup_path "$p"
done

# GNOME/GTK settings live in dconf — snapshot them so this is fully reversible.
if have dconf; then
    dconf dump /org/gnome/ >"$BACKUP_DIR/gnome-dconf.ini" 2>/dev/null || true
    [[ -s "$BACKUP_DIR/gnome-dconf.ini" ]] && ok "dconf snapshot: gnome-dconf.ini"
fi
ok "Backup complete."

# ---------------------------------------------------------------------------
#  3. Package lists
# ---------------------------------------------------------------------------
step "Updating package lists"

# Ubuntu puts most of this rice in "universe".
if ! grep -rqs --include='*.list' --include='*.sources' 'universe' /etc/apt/sources.list /etc/apt/sources.list.d/; then
    warn "The 'universe' component does not appear to be enabled."
    warn "Polybar, Rofi, Picom, Kitty, eza and others all live there."
    if ask "Enable the universe repository?" "Y"; then
        sudo add-apt-repository -y universe
    else
        note "universe was not enabled — expect most packages to be reported as unavailable."
    fi
fi

sudo env "${APT_ENV[@]}" apt-get update

if [[ $DO_FULL_UPGRADE -eq 1 ]]; then
    step "Running full system upgrade (--upgrade)"
    sudo env "${APT_ENV[@]}" apt-get full-upgrade -y
else
    info "Skipping 'apt full-upgrade' (pass --upgrade to include it)."
fi

# ---------------------------------------------------------------------------
#  4. apt helper — a missing package never kills the run
# ---------------------------------------------------------------------------
MISSING_PKGS=()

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
        warn "Not available in your repositories: ${missing[*]}"
        MISSING_PKGS+=("${missing[@]}")
    fi
    if [[ ${#avail[@]} -gt 0 ]]; then
        info "$label: ${avail[*]}"
        sudo env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"
    fi
}

# ---------------------------------------------------------------------------
#  5. VM guest tools, matched to the hypervisor
# ---------------------------------------------------------------------------
step "Installing VM guest tools"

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
            sudo /usr/bin/vmware-uninstall-tools.pl \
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

case "$VIRT" in
    vmware)
        apt_install "vmware" open-vm-tools open-vm-tools-desktop xserver-xorg-video-vmware
        note "VMware 3D acceleration is often SLOWER than software rendering here. Measured on an Ultra 7 at 3598x1919: with 'Accelerate 3D graphics' ON the renderer is SVGA3D and Kitty lags noticeably while typing and after any command that scrolls output; with it OFF the renderer is llvmpipe and it is smooth. SVGA3D round-trips through the host, and a fast CPU rasterises quicker. Check with: glxinfo -B | grep renderer . If it says SVGA3D and the terminal feels sluggish, power the VM off and UNTICK Settings > Display > Accelerate 3D graphics."
        for unit in open-vm-tools.service vmtoolsd.service; do
            systemctl list-unit-files 2>/dev/null | grep -q "^${unit}" \
                && sudo systemctl enable --now "$unit" >/dev/null 2>&1 \
                && ok "$unit enabled"
        done
        ;;
    oracle)
        apt_install "virtualbox" virtualbox-guest-utils virtualbox-guest-x11
        note "VirtualBox: if clipboard sharing or resize does not work, install the Guest Additions ISO from the VirtualBox menu instead of the distro packages."
        ;;
    kvm|qemu)
        apt_install "qemu" spice-vdagent qemu-guest-agent xserver-xorg-video-qxl
        ;;
    microsoft)
        apt_install "hyperv" linux-tools-virtual linux-cloud-tools-virtual
        ;;
    *)
        info "No hypervisor-specific packages needed."
        ;;
esac

# ---------------------------------------------------------------------------
#  6. XFCE
# ---------------------------------------------------------------------------
step "Installing XFCE"

# Installing xfce4 can pull lightdm and then pop a blocking debconf dialog
# asking which display manager to use. Pre-answer it with whatever you have
# now so the script never stalls waiting for input.
CUR_DM_PATH="$(cat /etc/X11/default-display-manager 2>/dev/null || true)"
CUR_DM="$(basename "${CUR_DM_PATH:-gdm3}")"
info "Keeping your current display manager: $CUR_DM"
for dm in gdm3 lightdm sddm; do
    echo "${dm} shared/default-x-display-manager select ${CUR_DM}" \
        | sudo debconf-set-selections 2>/dev/null || true
done
# Mark the shared question as already answered, so debconf does not re-ask it
# at "high" priority even if a display-manager package registers late.
sudo debconf-communicate <<<"fset shared/default-x-display-manager seen true" >/dev/null 2>&1 || true

apt_install "xfce core" \
    xfce4 \
    xfce4-session \
    xfwm4 \
    xfdesktop4 \
    xfce4-settings \
    xfconf \
    thunar \
    thunar-archive-plugin \
    thunar-volman \
    tumbler \
    xfce4-whiskermenu-plugin \
    xfce4-screenshooter \
    xfce4-taskmanager \
    xfce4-power-manager \
    xfce4-screensaver \
    xfce4-clipman \
    xfce4-pulseaudio-plugin \
    galculator \
    lxappearance

# Deliberately NOT installed: xfce4-notifyd (it competes with Dunst for the
# org.freedesktop.Notifications D-Bus name). Handled further down if present.
# Deliberately NOT installed: xubuntu-desktop (pulls an entire app suite).

# ---------------------------------------------------------------------------
#  7. Rice components
# ---------------------------------------------------------------------------
step "Installing rice components"
apt_install "desktop" polybar rofi picom dunst libnotify-bin feh

step "Installing terminal stack"
apt_install "terminal" kitty zsh zsh-autosuggestions zsh-syntax-highlighting tmux ncurses-term

step "Installing modern CLI tools"
apt_install "cli" eza vivid zoxide fzf bat ripgrep fd-find btop cava

step "Installing supporting utilities"
apt_install "utils" \
    papirus-icon-theme \
    yaru-theme-gtk yaru-theme-icon \
    fonts-font-awesome fonts-noto-color-emoji fonts-jetbrains-mono \
    pavucontrol playerctl \
    network-manager-gnome \
    xclip xdotool x11-utils wmctrl \
    policykit-1-gnome \
    unzip curl wget git jq psmisc fontconfig

# ---------------------------------------------------------------------------
#  8. fastfetch — not in the 24.04 archive
# ---------------------------------------------------------------------------
step "Installing fastfetch"

if have fastfetch; then
    ok "fastfetch already installed ($(fastfetch --version 2>/dev/null | head -1))."
elif pkg_available fastfetch; then
    apt_install "fastfetch" fastfetch
else
    warn "fastfetch is NOT in Ubuntu 24.04's archive (it landed in 24.10)."
    warn "The upstream project publishes an official .deb with each release."
    if ask "Download the official fastfetch .deb from its GitHub releases?" "Y"; then
        FF_ARCH="$(dpkg --print-architecture)"
        FF_TMP="$(mktemp -d)"
        FF_URL="$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest \
                  | jq -r --arg a "$FF_ARCH" \
                    '.assets[] | select(.name | test("linux-" + $a + "\\.deb$")) | .browser_download_url' \
                  | head -1 || true)"
        if [[ -n "$FF_URL" ]] && curl -fsSL --retry 3 -o "$FF_TMP/fastfetch.deb" "$FF_URL"; then
            sudo env "${APT_ENV[@]}" apt-get install -y "$FF_TMP/fastfetch.deb" && ok "fastfetch installed from $FF_URL"
        else
            warn "Could not fetch the .deb."
            note "fastfetch was not installed. Either add the PPA:  sudo add-apt-repository ppa:zhangsongcui3371/fastfetch && sudo apt install fastfetch  — or grab the .deb from https://github.com/fastfetch-cli/fastfetch/releases"
        fi
        rm -rf "$FF_TMP"
    else
        note "fastfetch skipped. Its config is still written, so installing it later needs no extra work. PPA: ppa:zhangsongcui3371/fastfetch"
    fi
fi

# ---------------------------------------------------------------------------
#  8b. broot and dust — not in the 24.04 archive either
# ---------------------------------------------------------------------------
#  dust publishes an official .deb. broot publishes one zip holding a binary
#  per target; the musl build is static, so it runs on any glibc.
step "Installing broot and dust"

GH_ARCH="$(dpkg --print-architecture)"
if have dust; then
    ok "dust already installed."
elif pkg_available du-dust; then
    apt_install "dust" du-dust
elif ask "dust is not in Ubuntu 24.04's archive. Download its official .deb from GitHub?" "Y"; then
    DU_TMP="$(mktemp -d)"
    DU_URL="$(curl -fsSL https://api.github.com/repos/bootandy/dust/releases/latest \
              | jq -r --arg a "$GH_ARCH" \
                '.assets[] | select(.name | test("^du-dust_.*_" + $a + "\\.deb$")) | .browser_download_url' \
              | head -1 || true)"
    if [[ -n "$DU_URL" ]] && curl -fsSL --retry 3 -o "$DU_TMP/dust.deb" "$DU_URL"; then
        sudo env "${APT_ENV[@]}" apt-get install -y "$DU_TMP/dust.deb" && ok "dust installed from $DU_URL"
    else
        warn "Could not fetch the dust .deb (none published for ${GH_ARCH}?)."
        note "dust was not installed. Get it from https://github.com/bootandy/dust/releases"
    fi
    rm -rf "$DU_TMP"
fi

case "$GH_ARCH" in
    amd64) BR_TARGET="x86_64-unknown-linux-musl" ;;
    arm64) BR_TARGET="aarch64-unknown-linux-musl" ;;
    *)     BR_TARGET="" ;;
esac
if have broot; then
    ok "broot already installed."
elif pkg_available broot; then
    apt_install "broot" broot
elif [[ -z "$BR_TARGET" ]]; then
    warn "No prebuilt broot for ${GH_ARCH}. Install it with: cargo install --locked broot"
elif ask "broot is not in Ubuntu 24.04's archive. Download the official release from GitHub?" "Y"; then
    BR_TMP="$(mktemp -d)"
    BR_URL="$(curl -fsSL https://api.github.com/repos/Canop/broot/releases/latest \
              | jq -r '.assets[] | select(.name | test("^broot_.*\\.zip$")) | .browser_download_url' \
              | head -1 || true)"
    if [[ -n "$BR_URL" ]] && curl -fsSL --retry 3 -o "$BR_TMP/broot.zip" "$BR_URL" \
       && unzip -q -j "$BR_TMP/broot.zip" "${BR_TARGET}/broot" -d "$BR_TMP"; then
        sudo install -m 755 "$BR_TMP/broot" /usr/local/bin/broot && ok "broot installed to /usr/local/bin from $BR_URL"
    else
        warn "Could not fetch or unpack broot."
        note "broot was not installed. Get it from https://github.com/Canop/broot/releases"
    fi
    rm -rf "$BR_TMP"
fi

# rice.zsh defines br itself; tell broot so its first run does not offer
# to append its own launcher to .zshrc.
have broot && { broot --set-install-state installed >/dev/null 2>&1 || true; }

# ---------------------------------------------------------------------------
#  9. Nerd Font
# ---------------------------------------------------------------------------
step "Nerd Font"

NERD_FONT=""
detect_nerd_font() {
    local f found
    for f in "JetBrainsMono Nerd Font" "JetBrainsMonoNL Nerd Font" \
             "FiraCode Nerd Font" "MesloLGS Nerd Font" "MesloLGS NF" \
             "Hack Nerd Font" "CaskaydiaCove Nerd Font"; do
        if grep -qi "$f" <<<"$(fc-list 2>/dev/null || true)"; then NERD_FONT="$f"; return 0; fi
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
#  Neither Ubuntu nor Kali packages one: fonts-jetbrains-mono is the UNPATCHED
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
    install_nerd_font || warn "Could not install a Nerd Font automatically."
fi

if [[ -z "$NERD_FONT" ]]; then
    for f in "JetBrains Mono" "Ubuntu Mono" "DejaVu Sans Mono" "monospace"; do
        if [[ "$f" == "monospace" ]] || grep -qi "$f" <<<"$(fc-list 2>/dev/null || true)"; then
            NERD_FONT="$f"; break
        fi
    done
    warn "Falling back to '$NERD_FONT' — glyph icons will be boxes."
    note "No Nerd Font installed: icons in Polybar/Starship/Kitty show as boxes. Get one from https://www.nerdfonts.com, unzip into ~/.local/share/fonts, run 'fc-cache -f', then change the font name in ~/.config/kitty/kitty.conf, ~/.config/polybar/config.ini, ~/.config/rofi/tokyonight.rasi and ~/.config/dunst/dunstrc."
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
# 10. Starship
# ---------------------------------------------------------------------------
step "Starship prompt"
mkdir -p "$HOME/.local/bin"

# Starship lands in ~/.local/bin, which is not on PATH until the next login:
# without this, the checks below and at the end report it missing.
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac

if have starship; then
    ok "Starship already installed."
elif pkg_available starship; then
    apt_install "starship" starship
else
    warn "Starship is not packaged by Ubuntu. Official installer is the only route."
    if ask "Install Starship into ~/.local/bin from starship.rs?" "Y"; then
        STARSHIP_SH="$(mktemp)"
        warn "starship.rs publishes no checksum for its installer: it runs unverified (HTTPS only)."
        if { curl -fsSL https://starship.rs/install.sh -o "$STARSHIP_SH" \
               && sh "$STARSHIP_SH" --yes --bin-dir "$HOME/.local/bin" >/dev/null; rc=$?
             rm -f "$STARSHIP_SH"; [[ $rc -eq 0 ]]; }; then
            ok "Starship installed to ~/.local/bin/starship"
        else
            note "Starship install failed. Retry: curl -sS https://starship.rs/install.sh | sh"
        fi
    else
        note "Starship skipped — ~/.config/starship.toml is still written, so installing it later needs no extra work."
    fi
fi

# ---------------------------------------------------------------------------
# 11. Debian-renamed binaries
# ---------------------------------------------------------------------------
step "Creating bat / fd shims in ~/.local/bin"
have batcat && ! have bat && ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat" && ok "~/.local/bin/bat -> batcat"
have fdfind && ! have fd  && ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"  && ok "~/.local/bin/fd  -> fdfind"

# ---------------------------------------------------------------------------
# 12. Config directories
# ---------------------------------------------------------------------------
step "Creating ~/.config directories"
for d in zsh kitty polybar rofi picom dunst fastfetch tmux bat cava \
         btop/themes fd ripgrep autostart rice/bin; do
    mkdir -p "$HOME/.config/$d"
done
mkdir -p "$HOME/Pictures/Wallpapers"
ok "Directories ready (including ~/Pictures/Wallpapers)."

# ===========================================================================
#                                 ZSH
# ===========================================================================
step "Configuring Zsh"

[[ -f "$HOME/.zshrc" ]] || { touch "$HOME/.zshrc"; ok "Created empty ~/.zshrc"; }
backup_path "$HOME/.zshrc"

if grep -qiE '^[[:space:]]*[^#[:space:]].*(powerlevel10k|p10k)' "$HOME/.zshrc" 2>/dev/null; then
    warn "Powerlevel10k found in ~/.zshrc — commenting it out so Starship owns the prompt."
    # A whole "if ...p10k...; then ... fi" block (p10k's instant prompt) is
    # commented out together: commenting only the lines that name p10k would
    # leave its "fi" behind, and zsh would then fail to parse the file.
    P10K_TMP="$(mktemp)"
    awk -v tag='# [rice disabled] ' '
        inblk { print tag $0; if ($0 ~ /^[[:space:]]*fi([[:space:];]|$)/) inblk = 0; next }
        /^[[:space:]]*#/ { print; next }
        tolower($0) ~ /powerlevel10k|p10k/ {
            if ($0 ~ /^[[:space:]]*if[[:space:]]/ && $0 !~ /(^|[[:space:];])fi[[:space:]]*$/) inblk = 1
            print tag $0; next
        }
        { print }' "$HOME/.zshrc" >"$P10K_TMP" && cat "$P10K_TMP" >"$HOME/.zshrc"
    rm -f "$P10K_TMP"
    note "Powerlevel10k lines in ~/.zshrc were commented out. Restore from the backup if you prefer p10k."
fi

backup_and_write "$HOME/.config/zsh/rice.zsh" <<'ZSHRICE'
# ===========================================================================
#  Tokyo Night rice — interactive Zsh configuration
#  Sourced from ~/.zshrc. Edit freely; the installer backs this up before
#  ever replacing it.
# ===========================================================================

[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"

# Interactive-only below this line. Scripts sourcing this file are unaffected.
[[ $- != *i* ]] && return

# --- History ---------------------------------------------------------------
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=50000
setopt HIST_IGNORE_ALL_DUPS HIST_IGNORE_SPACE HIST_REDUCE_BLANKS
setopt SHARE_HISTORY INC_APPEND_HISTORY EXTENDED_HISTORY
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS INTERACTIVE_COMMENTS

export COLORTERM=truecolor
export LESS='-R --use-color'

# --- vivid -> LS_COLORS ----------------------------------------------------
# Tokyo Night is not one of vivid's built-in themes; these are the closest
# in tone. First theme this vivid build recognises wins.
if command -v vivid >/dev/null 2>&1; then
  for _vt in one-dark nord snazzy molokai ayu; do
    if _vo="$(vivid generate "$_vt" 2>/dev/null)"; then
      export LS_COLORS="$_vo"
      export EZA_COLORS="reset"
      break
    fi
  done
  unset _vt _vo
fi

# --- bat -------------------------------------------------------------------
if command -v bat >/dev/null 2>&1;    then _BAT=bat
elif command -v batcat >/dev/null 2>&1; then _BAT=batcat; fi
if [[ -n "${_BAT:-}" ]]; then
  export BAT_THEME="Coldark-Dark"      # closest bundled match to Tokyo Night
  export MANPAGER="sh -c 'col -bx | $_BAT -l man -p'"
  export MANROFFOPT='-c'
fi

# --- ripgrep ---------------------------------------------------------------
[[ -f "$HOME/.config/ripgrep/ripgreprc" ]] && \
  export RIPGREP_CONFIG_PATH="$HOME/.config/ripgrep/ripgreprc"

# --- fzf (Tokyo Night) -----------------------------------------------------
export FZF_DEFAULT_OPTS="
  --height=45% --layout=reverse --border=rounded --info=inline
  --prompt='\uf002  ' --pointer='▶' --marker='✚'
  --color=bg+:#292e42,bg:-1,spinner:#bb9af7,hl:#7aa2f7
  --color=fg:#c0caf5,header:#7aa2f7,info:#7dcfff,pointer:#bb9af7
  --color=marker:#9ece6a,fg+:#c0caf5,prompt:#7aa2f7,hl+:#7dcfff
  --color=border:#3b4261"

if command -v fd >/dev/null 2>&1 || command -v fdfind >/dev/null 2>&1; then
  _FD="$(command -v fd || command -v fdfind)"
  export FZF_DEFAULT_COMMAND="$_FD --type f --hidden --follow --exclude .git"
  export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
  export FZF_ALT_C_COMMAND="$_FD --type d --hidden --follow --exclude .git"
  unset _FD
fi
[[ -n "${_BAT:-}" ]] && \
  export FZF_CTRL_T_OPTS="--preview '$_BAT -n --color=always --line-range :300 {}'"
export FZF_ALT_C_OPTS="--preview 'command -v eza >/dev/null && eza --tree --level=2 --color=always {} || ls -la {}'"

if command -v fzf >/dev/null 2>&1; then
  if fzf --zsh >/dev/null 2>&1; then
    source <(fzf --zsh)
  else
    [[ -f /usr/share/doc/fzf/examples/key-bindings.zsh ]] && source /usr/share/doc/fzf/examples/key-bindings.zsh
    [[ -f /usr/share/doc/fzf/examples/completion.zsh   ]] && source /usr/share/doc/fzf/examples/completion.zsh
  fi
fi

# --- zoxide ----------------------------------------------------------------
# Adds "z <fuzzy dir>" and "zi". Plain "cd" is left completely alone.
command -v zoxide >/dev/null 2>&1 && eval "$(zoxide init zsh)"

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
zstyle ':completion:*:descriptions' format '%F{#7aa2f7}-- %d --%f'

# --- Plugins ---------------------------------------------------------------
[[ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && \
  source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#565f89'
# Syntax highlighting must come last of the plugins.
[[ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && \
  source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

# --- Keys ------------------------------------------------------------------
bindkey -e
bindkey '^[[A' history-search-backward
bindkey '^[[B' history-search-forward
bindkey '^[[1;5C' forward-word
bindkey '^[[1;5D' backward-word
bindkey '^[[3~' delete-char
bindkey '^[[H'  beginning-of-line
bindkey '^[[F'  end-of-line

# ===========================================================================
#  Aliases
#  Zsh only expands aliases in interactive shells — scripts with #!/bin/sh
#  or #!/bin/bash never see them. Bypass any of these with a leading
#  backslash (\ls) or with `command <name>`.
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
fi

if [[ -n "${_BAT:-}" ]]; then
  # --style=plain --paging=never behaves exactly like cat when piped or
  # redirected, so `cat f > out` and `cat f | grep x` are unaffected.
  alias cat="$_BAT --style=plain --paging=never"
  alias bat="$_BAT"
  # `command cat` / `\cat` still gets you coreutils cat.
fi

command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1 && alias fd='fdfind'
command -v btop >/dev/null 2>&1 && alias top='btop'

alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias c='clear'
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

# Interactive guards on destructive coreutils.
alias rm='rm -I --preserve-root'
alias cp='cp -i'
alias mv='mv -i'

# --- Functions -------------------------------------------------------------
mkcd() { mkdir -p -- "$1" && cd -- "$1" || return; }

extract() {
  [[ -f "$1" ]] || { print -u2 "extract: '$1' is not a file"; return 1; }
  case "$1" in
    *.tar.bz2|*.tbz2) tar xjf "$1" ;;
    *.tar.gz|*.tgz)   tar xzf "$1" ;;
    *.tar.xz)         tar xJf "$1" ;;
    *.tar.zst)        tar --zstd -xf "$1" ;;
    *.tar)            tar xf  "$1" ;;
    *.bz2)            bunzip2 "$1" ;;
    *.gz)             gunzip  "$1" ;;
    *.zip)            unzip   "$1" ;;
    *.7z)             7z x    "$1" ;;
    *.rar)            unrar x "$1" ;;
    *) print -u2 "extract: unknown archive type '$1'"; return 1 ;;
  esac
}

fcd() {
  local dir
  dir="$( { command -v fd >/dev/null && fd --type d --hidden --exclude .git . "${1:-.}" \
            || find "${1:-.}" -type d -not -path '*/.git/*' 2>/dev/null; } | fzf )" \
    && cd "$dir" || return
}

# --- Starship (must be last) ----------------------------------------------
if command -v starship >/dev/null 2>&1; then
  export STARSHIP_CONFIG="$HOME/.config/starship.toml"
  eval "$(starship init zsh)"
fi

# --- Login banner ----------------------------------------------------------
# Outermost interactive shell only. Never in tmux, never in nested shells.
if command -v fastfetch >/dev/null 2>&1 \
   && [[ -z "$TMUX" && -z "$RICE_NO_FETCH" && ${SHLVL:-1} -le 1 && -o interactive ]]; then
  fastfetch
fi
ZSHRICE

RICE_MARK="# >>> tokyonight-rice >>>"
if grep -qF "$RICE_MARK" "$HOME/.zshrc"; then
    ok "~/.zshrc already sources the rice config (no duplicate added)."
else
    cat >>"$HOME/.zshrc" <<ZSHHOOK

$RICE_MARK
# Added by the Ubuntu XFCE Tokyo Night rice installer. Delete to opt out.
[[ -f "\$HOME/.config/zsh/rice.zsh" ]] && source "\$HOME/.config/zsh/rice.zsh"
# <<< tokyonight-rice <<<
ZSHHOOK
    ok "Added rice hook to ~/.zshrc"
fi

# ---------------------------------------------------------------------------
#  Starship config
# ---------------------------------------------------------------------------
step "Configuring Starship"

backup_and_write "$HOME/.config/starship.toml" <<'STARSHIP'
# ===========================================================================
#  Tokyo Night — Starship
#  bg #1a1b26 · fg #c0caf5 · blue #7aa2f7 · cyan #7dcfff · purple #bb9af7
#  green #9ece6a · yellow #e0af68 · orange #ff9e64 · red #f7768e
# ===========================================================================
"$schema" = 'https://starship.rs/config-schema.json'

add_newline = true
# A VM with a cold page cache can be slow on the first git call.
command_timeout = 2000
scan_timeout = 60

format = """
[╭─](bold #7aa2f7)$username$hostname$directory$git_branch$git_state$git_status$fill$python$nodejs$rust$golang$java$c$php$ruby$lua$dotnet$package$docker_context$cmd_duration
[╰─](bold #7aa2f7)$status$character"""

[fill]
symbol = " "

[character]
success_symbol = "[❯](bold #7aa2f7)"
error_symbol   = "[❯](bold #f7768e)"
vimcmd_symbol  = "[❮](bold #e0af68)"

[status]
disabled = false
symbol = "✘ "
format = "[$symbol$status]($style) "
style = "bold #f7768e"
map_symbol = true
pipestatus = true

[directory]
style = "bold #7aa2f7"
truncation_length = 4
truncate_to_repo = true
truncation_symbol = "…/"
read_only = " \u{f033e}"
read_only_style = "bold #f7768e"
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
style_user = "bold #bb9af7"
style_root = "bold #f7768e"
format = "[$user]($style)[@](#565f89)"

[hostname]
ssh_only = true
style = "bold #bb9af7"
format = "[$hostname]($style) "

[git_branch]
symbol = "\ue0a0 "
style = "bold #bb9af7"
truncation_length = 24
format = "[$symbol$branch]($style) "

[git_state]
style = "bold #e0af68"
format = '\([$state( $progress_current/$progress_total)]($style)\) '

[git_status]
style = "bold #e0af68"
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
style = "#565f89"
format = "[ $duration]($style) "

[python]
symbol = "\ue235 "
style = "bold #e0af68"
format = '[$symbol$pyenv_prefix($version)( \($virtualenv\))]($style) '

[nodejs]
symbol = "\ue718 "
style = "bold #9ece6a"
format = "[$symbol($version)]($style) "

[rust]
symbol = "\ue7a8 "
style = "bold #ff9e64"
format = "[$symbol($version)]($style) "

[golang]
symbol = "\ue627 "
style = "bold #7dcfff"
format = "[$symbol($version)]($style) "

[java]
symbol = "\ue256 "
style = "bold #f7768e"
format = "[$symbol($version)]($style) "

[c]
symbol = "\ue61e "
style = "bold #7dcfff"
format = "[$symbol($name $version)]($style) "

[php]
symbol = "\ue73d "
style = "bold #bb9af7"
format = "[$symbol($version)]($style) "

[ruby]
symbol = "\ue791 "
style = "bold #f7768e"
format = "[$symbol($version)]($style) "

[lua]
symbol = "\ue620 "
style = "bold #7aa2f7"
format = "[$symbol($version)]($style) "

[dotnet]
symbol = "\ue77f "
style = "bold #bb9af7"

[package]
symbol = "\u{f03d7} "
style = "#565f89"
format = "[$symbol$version]($style) "

[docker_context]
symbol = "\uf308 "
style = "bold #7dcfff"
format = "[$symbol$context]($style) "
only_with_files = true

[aws]
disabled = true
[gcloud]
disabled = true
[battery]
disabled = true
STARSHIP

# ---------------------------------------------------------------------------
#  bat / ripgrep / fd
# ---------------------------------------------------------------------------
step "Configuring bat, ripgrep and fd"

backup_and_write "$HOME/.config/bat/config" <<'BATCFG'
# Tokyo Night rice — bat
# bat has no bundled Tokyo Night theme; Coldark-Dark is the closest match.
# To add the real thing:
#   mkdir -p "$(batcat --config-dir)/themes" && cd "$_"
#   curl -fLO https://raw.githubusercontent.com/folke/tokyonight.nvim/main/extras/sublime/tokyonight_night.tmTheme
#   batcat cache --build   # then set --theme="tokyonight_night" below
--theme="Coldark-Dark"
--style="numbers,changes,header"
--italic-text=always
--paging=auto
--map-syntax=".ignore:Git Ignore"
--map-syntax="*.conf:INI"
--map-syntax="*.rasi:CSS"
BATCFG

backup_and_write "$HOME/.config/ripgrep/ripgreprc" <<'RGCFG'
# Tokyo Night rice — ripgrep
# Active because RIPGREP_CONFIG_PATH points here (set in ~/.config/zsh/rice.zsh).
--smart-case
--hidden
--follow
--max-columns=200
--max-columns-preview
--colors=line:style:bold
--colors=line:fg:yellow
--colors=path:fg:blue
--colors=path:style:bold
--colors=match:fg:magenta
--colors=match:style:bold
--glob=!.git/*
--glob=!node_modules/*
--glob=!.cache/*
--glob=!*.min.js
RGCFG

backup_and_write "$HOME/.config/fd/ignore" <<'FDIGN'
# Tokyo Night rice — global fd ignore list
.git/
node_modules/
.cache/
__pycache__/
*.pyc
.venv/
target/
FDIGN

# ---------------------------------------------------------------------------
#  btop
# ---------------------------------------------------------------------------
step "Configuring btop"

if have btop; then
    backup_and_write "$HOME/.config/btop/themes/tokyonight.theme" <<'BTOPTHEME'
# Tokyo Night theme for btop
theme[main_bg]="#1a1b26"
theme[main_fg]="#c0caf5"
theme[title]="#c0caf5"
theme[hi_fg]="#7aa2f7"
theme[selected_bg]="#292e42"
theme[selected_fg]="#7aa2f7"
theme[inactive_fg]="#565f89"
theme[graph_text]="#c0caf5"
theme[meter_bg]="#292e42"
theme[proc_misc]="#9ece6a"
theme[cpu_box]="#7aa2f7"
theme[mem_box]="#9ece6a"
theme[net_box]="#bb9af7"
theme[proc_box]="#e0af68"
theme[div_line]="#3b4261"
theme[temp_start]="#9ece6a"
theme[temp_mid]="#e0af68"
theme[temp_end]="#f7768e"
theme[cpu_start]="#7dcfff"
theme[cpu_mid]="#7aa2f7"
theme[cpu_end]="#bb9af7"
theme[free_start]="#bb9af7"
theme[free_mid]="#7aa2f7"
theme[free_end]="#7dcfff"
theme[cached_start]="#7dcfff"
theme[cached_mid]="#7aa2f7"
theme[cached_end]="#bb9af7"
theme[available_start]="#e0af68"
theme[available_mid]="#ff9e64"
theme[available_end]="#f7768e"
theme[used_start]="#9ece6a"
theme[used_mid]="#e0af68"
theme[used_end]="#f7768e"
theme[download_start]="#9ece6a"
theme[download_mid]="#7dcfff"
theme[download_end]="#7aa2f7"
theme[upload_start]="#e0af68"
theme[upload_mid]="#ff9e64"
theme[upload_end]="#f7768e"
theme[process_start]="#7aa2f7"
theme[process_mid]="#bb9af7"
theme[process_end]="#f7768e"
BTOPTHEME

    BTOP_CONF="$HOME/.config/btop/btop.conf"
    if [[ -f "$BTOP_CONF" ]]; then
        backup_path "$BTOP_CONF"
        sed -i 's|^color_theme *=.*|color_theme = "tokyonight"|;
                s|^theme_background *=.*|theme_background = False|;
                s|^vim_keys *=.*|vim_keys = False|' "$BTOP_CONF"
        grep -q '^color_theme' "$BTOP_CONF" || echo 'color_theme = "tokyonight"' >>"$BTOP_CONF"
        ok "Updated existing btop.conf (theme only)."
    else
        backup_and_write "$BTOP_CONF" <<'BTOPCONF'
#? Tokyo Night rice — btop
color_theme = "tokyonight"
theme_background = False
truecolor = True
vim_keys = False
rounded_corners = True
graph_symbol = "braille"
update_ms = 2000
proc_sorting = "cpu lazy"
proc_tree = False
show_battery = True
check_temp = True
BTOPCONF
    fi
else
    warn "btop not installed — skipping its theme."
fi

# ---------------------------------------------------------------------------
#  cava (carried over from the Hyprland dots)
# ---------------------------------------------------------------------------
step "Configuring cava"

if have cava; then
    backup_and_write "$HOME/.config/cava/config" <<'CAVACFG'
# ===========================================================================
#  Tokyo Night rice — cava
#  Frame rate kept low on purpose: this VM has no GPU and cava redraws the
#  whole terminal every frame. Raise 'framerate' if you have headroom.
# ===========================================================================
[general]
framerate = 30
autosens = 1
bars = 0
bar_width = 2
bar_spacing = 1

[input]
method = pulse
source = auto

[output]
method = ncurses
channels = stereo
mono_option = average

[color]
gradient = 1
gradient_count = 6
gradient_color_1 = '#7dcfff'
gradient_color_2 = '#7aa2f7'
gradient_color_3 = '#bb9af7'
gradient_color_4 = '#9ece6a'
gradient_color_5 = '#e0af68'
gradient_color_6 = '#f7768e'

[smoothing]
noise_reduction = 55
CAVACFG
else
    warn "cava not installed — skipping its config."
fi

# ===========================================================================
#                                KITTY
#  Tuned for software rendering: this VM has no GPU, so every pixel Kitty
#  draws goes through llvmpipe on the CPU.
# ===========================================================================
step "Configuring Kitty (software-rendering profile)"

KTMP="$(mktemp)"
cat >"$KTMP" <<'KITTYCFG'
# ===========================================================================
#  Tokyo Night rice — Kitty
# ===========================================================================

# --- Font ------------------------------------------------------------------
font_family              @@FONT@@
bold_font                auto
italic_font              auto
bold_italic_font         auto
font_size                11.0
# Ligature shaping is done on the CPU on every redraw. Off everywhere except
# under the cursor costs nothing visually and saves real time on llvmpipe.
disable_ligatures        always
symbol_map               U+E000-U+F8FF,U+F0000-U+FFFFD @@FONT@@

# ===========================================================================
#  NO-GPU TUNING
#  This VM has no graphics acceleration. Kitty is an OpenGL application, so
#  it falls back to llvmpipe (software GL). These settings cut the amount of
#  work it does per frame. If you ever give this VM real 3D acceleration,
#  the sensible values are repaint_delay 10 / input_delay 3 / sync yes.
# ===========================================================================
repaint_delay            24
input_delay              6
sync_to_monitor          no

# Kitty's own transparency is alpha-blended on the CPU here, which is
# expensive. Left fully opaque; Picom applies a cheaper XRender transparency
# to the window instead (see ~/.config/picom/picom.conf).
background_opacity       1.0
dynamic_background_opacity no

# Smaller scrollback = less memory churn in a RAM-limited VM.
scrollback_lines         8000

# --- Window ----------------------------------------------------------------
window_padding_width     10
window_border_width      1pt
active_border_color      #7aa2f7
inactive_border_color    #3b4261
hide_window_decorations  no
confirm_os_window_close  0
remember_window_size     yes
initial_window_width     1100
initial_window_height    680

# --- Behaviour -------------------------------------------------------------
enable_audio_bell        no
visual_bell_duration     0.0
copy_on_select           no
strip_trailing_spaces    smart
url_style                curly
cursor_shape             beam
cursor_blink_interval    0
shell_integration        enabled
term                     xterm-kitty

# --- Tabs ------------------------------------------------------------------
tab_bar_edge             top
tab_bar_style            powerline
tab_powerline_style      slanted
active_tab_foreground    #1a1b26
active_tab_background    #7aa2f7
active_tab_font_style    bold
inactive_tab_foreground  #565f89
inactive_tab_background  #16161e

# ===========================================================================
#  Colours — Tokyo Night
# ===========================================================================
background               #1a1b26
foreground               #c0caf5
selection_background     #283457
selection_foreground     #c0caf5
cursor                   #c0caf5
cursor_text_color        #1a1b26
url_color                #7dcfff

# black
color0   #15161e
color8   #414868
# red
color1   #f7768e
color9   #f7768e
# green
color2   #9ece6a
color10  #9ece6a
# yellow
color3   #e0af68
color11  #e0af68
# blue
color4   #7aa2f7
color12  #7aa2f7
# magenta
color5   #bb9af7
color13  #bb9af7
# cyan
color6   #7dcfff
color14  #7dcfff
# white
color7   #a9b1d6
color15  #c0caf5

# ===========================================================================
#  Key bindings (additions only)
# ===========================================================================
map ctrl+shift+enter     new_window
map ctrl+shift+t         new_tab
map ctrl+shift+w         close_window
map ctrl+shift+equal     change_font_size all +1.0
map ctrl+shift+minus     change_font_size all -1.0
map ctrl+shift+0         change_font_size all 0
map ctrl+shift+u         kitten unicode_input
map ctrl+shift+f         show_scrollback
KITTYCFG
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$KTMP"
backup_and_write "$HOME/.config/kitty/kitty.conf" <"$KTMP"
rm -f "$KTMP"

# Kitty needs working OpenGL. On a GPU-less VM that is llvmpipe, which is
# usually fine. This is a smoke test, not a verdict: it can fail for reasons
# that have nothing to do with GL (no X access from where the script was run,
# a slow VM exceeding the timeout, a stale XDG_RUNTIME_DIR). So capture what
# kitty actually said and hand that to the user rather than a guess.
if have kitty && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    # One run only, and a generous timeout: kitty's FIRST start builds a font
    # cache, which under llvmpipe on a cold VM can take longer than you expect.
    KITTY_LOG="$(mktemp)"
    KITTY_RC=0
    timeout 45 kitty --start-as=hidden -o confirm_os_window_close=0 \
        sh -c 'exit 0' >"$KITTY_LOG" 2>&1 || KITTY_RC=$?
    KITTY_ERR="$(head -5 "$KITTY_LOG" 2>/dev/null || true)"
    rm -f "$KITTY_LOG"

    if [[ $KITTY_RC -eq 124 ]]; then
        warn "Kitty's test start timed out after 45s."
        note "Kitty did not finish starting within 45 seconds during the test. On a GPU-less VM the very first launch builds a font cache and can be slow, so this is most likely just slowness rather than a fault. Run 'kitty' from your desktop and give it a minute — if a window opens, ignore this. Subsequent launches are fast."
    elif [[ $KITTY_RC -eq 0 ]]; then
        ok "Kitty starts correctly here."
    else
        warn "Kitty did not complete a test start (exit ${KITTY_RC})."
        if [[ -n "$KITTY_ERR" ]]; then
            warn "It said:"
            printf '%s\n' "$KITTY_ERR" | head -5 | sed 's/^/        /'
        fi
        # Does it look like a genuine GL problem, or something else?
        if printf '%s' "$KITTY_ERR" | grep -qiE 'opengl|glx|egl|gl_|libgl|context|driver'; then
            note "Kitty reported an OpenGL problem: $(printf '%s' "$KITTY_ERR" | head -1). Try: LIBGL_ALWAYS_SOFTWARE=1 kitty . If that works, add 'export LIBGL_ALWAYS_SOFTWARE=1' to the top of ~/.config/zsh/rice.zsh. If it still fails: sudo apt install xfce4-terminal && sudo update-alternatives --set x-terminal-emulator /usr/bin/xfce4-terminal , and set TerminalEmulator=xfce4-terminal in ~/.config/xfce4/helpers.rc"
        else
            note "Kitty's test start did not succeed, but the error does not look like OpenGL — this is most likely because the script was run from somewhere without proper access to your display (a TTY, SSH, or before logging into XFCE). Just run 'kitty' from your desktop session: if a window opens, ignore this entirely. Only if it fails to open is the fallback needed: LIBGL_ALWAYS_SOFTWARE=1 kitty"
        fi
    fi
fi

# ===========================================================================
#                                PICOM
# ===========================================================================
step "Configuring Picom (XRender, no-GPU profile)"

backup_and_write "$HOME/.config/picom/picom.conf" <<'PICOMCFG'
# ===========================================================================
#  Tokyo Night rice — Picom
#  Profile for a VM with NO GPU. XRender only. Shadows and fading are cheap;
#  blur and GLX are not, and are deliberately absent.
# ===========================================================================

# --- Backend ---------------------------------------------------------------
# XRender is the correct choice without acceleration. The glx/egl backends
# fall back to llvmpipe and burn CPU for no visual gain.
backend = "xrender";

# Without a GPU there is no hardware vblank to sync to, and asking XRender to
# wait for one adds latency. Tearing is rare under XRender compositing anyway.
# Set to true if you see tearing while dragging windows.
vsync = false;

# --- Shadows ---------------------------------------------------------------
shadow = true;
shadow-radius = 12;
shadow-opacity = 0.40;
shadow-offset-x = -12;
shadow-offset-y = -8;
shadow-color = "#0b0c14";

shadow-exclude = [
  "name = 'Notification'",
  "class_g = 'Conky'",
  "class_g ?= 'Notify-osd'",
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
fade-in-step = 0.08;
fade-out-step = 0.08;
fade-delta = 8;
no-fading-openclose = false;
fade-exclude = [ "class_g = 'slop'" ];

# --- Transparency ----------------------------------------------------------
# XRender alpha is much cheaper than Kitty's own GL blending, so the terminal
# is opaque in kitty.conf and gets its transparency from here instead.
inactive-opacity = 1.0;
active-opacity = 1.0;
frame-opacity = 1.0;
inactive-opacity-override = false;

# Blur is the single most expensive compositor feature without a GPU.
blur-background = false;

opacity-rule = [
  "96:class_g = 'kitty' && focused",
  "92:class_g = 'kitty' && !focused",
  "95:class_g = 'Rofi'",
  "96:class_g = 'Polybar'",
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

wintypes:
{
  tooltip       = { fade = true; shadow = false; opacity = 0.95; focus = true; };
  dock          = { shadow = false; };
  dnd           = { shadow = false; };
  popup_menu    = { opacity = 0.97; shadow = true; };
  dropdown_menu = { opacity = 0.97; shadow = true; };
  menu          = { opacity = 0.97; shadow = true; };
  utility       = { shadow = true; };
  notification  = { shadow = true; };
  desktop       = { shadow = false; };
};
PICOMCFG

backup_and_write "$HOME/.config/picom/launch.sh" 755 <<'PICOMLAUNCH'
#!/usr/bin/env bash
# Tokyo Night rice — start Picom, replacing any running instance.
set -u

# Never fight XFCE's own compositor.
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
#                                 ROFI
# ===========================================================================
step "Configuring Rofi"

RTMP="$(mktemp)"
cat >"$RTMP" <<'ROFICFG'
/* ==========================================================================
 *  Tokyo Night rice — Rofi
 *  Replaces wofi/wlogout from the Hyprland stack.
 *  Modes: drun (launcher), run (command runner), window (switcher).
 * ========================================================================== */
configuration {
    modi:                "drun,run,window";
    show-icons:          true;
    icon-theme:          "Papirus-Dark";
    terminal:            "kitty";
    drun-display-format: "{name}";
    display-drun:        "\u{f003b}  Apps";
    display-run:         "\uf120  Run";
    display-window:      "\uf2d2  Windows";
    window-format:       "{w} · {c} · {t}";
    sidebar-mode:        true;
    hover-select:        true;
    me-select-entry:     "";
    me-accept-entry:     "MousePrimary";
    sort:                true;
    matching:            "fuzzy";
    scroll-method:       1;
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

@theme "tokyonight"
ROFICFG
backup_and_write "$HOME/.config/rofi/config.rasi" <"$RTMP"
rm -f "$RTMP"

RTTMP="$(mktemp)"
cat >"$RTTMP" <<'ROFITHEME'
/* ==========================================================================
 *  Tokyo Night rice — Rofi theme
 * ========================================================================== */
* {
    bg:        #1a1b26;
    bg-dark:   #16161e;
    bg-hl:     #292e42;
    fg:        #c0caf5;
    fg-dark:   #a9b1d6;
    muted:     #565f89;
    line:      #3b4261;
    blue:      #7aa2f7;
    cyan:      #7dcfff;
    purple:    #bb9af7;
    green:     #9ece6a;
    red:       #f7768e;

    background-color: transparent;
    text-color:       @fg;
    font:             "@@FONT@@ 12";
    spacing:          0;
}

window {
    transparency:     "real";
    background-color: @bg;
    border:           2px;
    border-color:     @blue;
    border-radius:    12px;
    width:            46%;
    padding:          0;
    location:         center;
    anchor:           center;
}

mainbox {
    children:         [ inputbar, message, listview, mode-switcher ];
    padding:          14px;
    spacing:          12px;
}

inputbar {
    children:         [ prompt, entry ];
    background-color: @bg-dark;
    border:           1px;
    border-color:     @line;
    border-radius:    9px;
    padding:          10px 14px;
    spacing:          10px;
}

prompt { text-color: @blue;  vertical-align: 0.5; }

entry {
    placeholder:       "Type to search…";
    placeholder-color: @muted;
    text-color:        @fg;
    cursor:            text;
    vertical-align:    0.5;
}

message { padding: 8px 12px; border-radius: 9px; background-color: @bg-dark; }
textbox { text-color: @fg; vertical-align: 0.5; }

listview {
    lines:        9;
    columns:      1;
    fixed-height: false;
    cycle:        true;
    dynamic:      true;
    scrollbar:    true;
    spacing:      4px;
}

scrollbar {
    width:            4px;
    handle-width:     4px;
    handle-color:     @blue;
    border-radius:    4px;
    background-color: @bg-dark;
}

element {
    padding:       9px 12px;
    spacing:       12px;
    border-radius: 9px;
    cursor:        pointer;
}

element normal    normal { text-color: @fg;     }
element alternate normal { text-color: @fg;     }
element normal    urgent { text-color: @red;    }
element alternate urgent { text-color: @red;    }
element normal    active { text-color: @green;  }
element alternate active { text-color: @green;  }

element selected normal {
    background-color: @bg-hl;
    text-color:       @cyan;
    border:           0 0 0 2px;
    border-color:     @blue;
}
element selected urgent { background-color: @bg-hl; text-color: @red;   }
element selected active { background-color: @bg-hl; text-color: @green; }

element-icon { size: 1.25em; vertical-align: 0.5; }
element-text { text-color: inherit; vertical-align: 0.5; }

mode-switcher { spacing: 8px; }

button {
    padding:          7px;
    border-radius:    9px;
    background-color: @bg-dark;
    text-color:       @muted;
    cursor:           pointer;
}
button selected { background-color: @bg-hl; text-color: @blue; }
ROFITHEME
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$RTTMP"
backup_and_write "$HOME/.config/rofi/tokyonight.rasi" <"$RTTMP"
rm -f "$RTTMP"

# wlogout equivalent: a mouse-clickable Rofi power menu.
backup_and_write "$HOME/.config/rice/bin/powermenu.sh" 755 <<'POWERMENU'
#!/usr/bin/env bash
# Tokyo Night rice — Rofi power menu (the wlogout equivalent).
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
        elif command -v light-locker-command >/dev/null 2>&1; then light-locker-command -l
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
#                                DUNST
# ===========================================================================
step "Configuring Dunst"

DTMP="$(mktemp)"
cat >"$DTMP" <<'DUNSTCFG'
# ===========================================================================
#  Tokyo Night rice — Dunst (the SwayNC equivalent)
# ===========================================================================
[global]
    monitor = 0
    follow = mouse

    width  = (280, 420)
    height = (0, 200)
    origin = top-right
    offset = (18, 18)
    scale  = 0
    notification_limit = 5

    progress_bar = true
    progress_bar_height = 8
    progress_bar_frame_width = 1
    progress_bar_min_width = 180
    progress_bar_max_width = 380

    indicate_hidden = yes
    transparency = 5
    separator_height = 2
    padding = 12
    horizontal_padding = 14
    text_icon_padding = 10
    frame_width = 2
    frame_color = "#7aa2f7"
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

    mouse_left_click = do_action, close_current
    mouse_middle_click = close_all
    mouse_right_click = close_current

[urgency_low]
    background = "#16161e"
    foreground = "#565f89"
    frame_color = "#3b4261"
    timeout = 5

[urgency_normal]
    background = "#1a1b26"
    foreground = "#c0caf5"
    frame_color = "#7aa2f7"
    timeout = 8

[urgency_critical]
    background = "#1a1b26"
    foreground = "#f7768e"
    frame_color = "#f7768e"
    timeout = 0

[volume]
    appname = "volume"
    format = "<b>%s</b>"
    timeout = 2

[low-battery]
    appname = "*[Pp]ower*"
    urgency = critical
DUNSTCFG
sed -i "s|@@FONT@@|${NERD_FONT}|g" "$DTMP"
backup_and_write "$HOME/.config/dunst/dunstrc" <"$DTMP"
rm -f "$DTMP"

# xfce4-notifyd claims the same D-Bus name as Dunst. Never uninstalled — just
# shadowed by a user-level D-Bus service file, which takes precedence over
# /usr/share/dbus-1/services.
if [[ -f /usr/share/dbus-1/services/org.xfce.xfce4-notifyd.service ]] || have xfce4-notifyd-config; then
    warn "xfce4-notifyd is installed and competes with Dunst for notifications."
    if ask "Shadow xfce4-notifyd so Dunst handles notifications? (reversible, nothing uninstalled)" "Y"; then
        DUNST_BIN="$(command -v dunst || echo /usr/bin/dunst)"
        mkdir -p "$HOME/.local/share/dbus-1/services"
        backup_and_write "$HOME/.local/share/dbus-1/services/org.freedesktop.Notifications.service" <<DBUSSVC
[D-BUS Service]
Name=org.freedesktop.Notifications
Exec=$DUNST_BIN
DBUSSVC
        systemctl --user mask xfce4-notifyd.service >/dev/null 2>&1 \
            && ok "xfce4-notifyd.service masked (user scope)." \
            || info "No xfce4-notifyd systemd user unit — the D-Bus override is enough."
        note "To restore XFCE notifications: rm ~/.local/share/dbus-1/services/org.freedesktop.Notifications.service && systemctl --user unmask xfce4-notifyd.service, then log out and back in."
    fi
fi

# ===========================================================================
#                               POLYBAR
# ===========================================================================
step "Configuring Polybar (the Waybar replacement)"

BAT_NAME=""; ADP_NAME=""
if [[ -d /sys/class/power_supply ]]; then
    for b in /sys/class/power_supply/BAT*;  do [[ -e "$b" ]] && { BAT_NAME="$(basename "$b")"; break; }; done
    for a in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
        [[ -e "$a" ]] && { ADP_NAME="$(basename "$a")"; break; }
    done
fi

NET_IFACE="$(ip route show default 2>/dev/null | awk '/^default/{print $5; exit}' || true)"
[[ -z "$NET_IFACE" ]] && NET_IFACE="$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -n1 || true)"
[[ -z "$NET_IFACE" ]] && NET_IFACE="ens33"
NET_TYPE="wired"
[[ -d "/sys/class/net/$NET_IFACE/wireless" ]] && NET_TYPE="wireless"

MODULES_RIGHT="cpu memory filesystem network"
if have pactl || have pulseaudio || have pipewire; then
    MODULES_RIGHT="$MODULES_RIGHT pulseaudio"
else
    warn "No PulseAudio/PipeWire detected — volume module omitted."
fi
if [[ -n "$BAT_NAME" ]]; then
    MODULES_RIGHT="$MODULES_RIGHT battery"
    ok "Battery detected ($BAT_NAME) — battery module enabled."
else
    info "No battery present — battery module omitted (normal in a VM)."
fi
MODULES_RIGHT="$MODULES_RIGHT tray-pad powermenu"
info "Network interface: $NET_IFACE ($NET_TYPE)"

PTMP="$(mktemp)"
cat >"$PTMP" <<'POLYSTATIC'
; ===========================================================================
;  Tokyo Night rice — Polybar
;  Layered on a normal XFCE session. Xfwm is still the window manager.
; ===========================================================================

[colors]
background     = #ee1a1b26
background-alt = #16161e
foreground     = #c0caf5
muted          = #565f89
line           = #3b4261
blue           = #7aa2f7
cyan           = #7dcfff
purple         = #bb9af7
green          = #9ece6a
yellow         = #e0af68
orange         = #ff9e64
red            = #f7768e

[bar/main]
monitor      = ${env:MONITOR:}
width        = 100%
height       = 30
offset-x     = 0
offset-y     = 0
radius       = 0
fixed-center = true
bottom       = false

background = ${colors.background}
foreground = ${colors.foreground}

line-size    = 2
line-color   = ${colors.blue}
border-size  = 0
border-color = ${colors.line}

padding-left  = 1
padding-right = 1
module-margin = 1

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

tray-position   = right
tray-padding    = 4
tray-maxsize    = 20
tray-background = ${colors.background}

cursor-click  = pointer
cursor-scroll = ns-resize

enable-ipc = true
; Xfwm is a plain EWMH window manager — no wm-restack workaround needed.
override-redirect = false

[settings]
screenchange-reload = true
pseudo-transparency = false
compositing-background = source
compositing-foreground = over
compositing-over       = over
format-padding         = 0

; ---------------------------------------------------------------------------

[module/menu]
; Application launcher button. XFCE's Whisker menu lives on panel-1,
; which this rice hides so it does not overlap Polybar - so the bar
; carries its own launcher instead.
type = custom/text
content = " \uf17c "
content-foreground = ${colors.blue}
content-padding = 1
click-left = rofi -show drun
click-right = xfce4-popup-whiskermenu

[module/xworkspaces]
type = internal/xworkspaces
enable-click   = true
enable-scroll  = true
pin-workspaces = true

label-active            = %name%
label-active-foreground = ${colors.blue}
label-active-underline  = ${colors.blue}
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
; 3s rather than 1s: polling is not free when the CPU is also doing all the
; drawing for a GPU-less desktop.
interval = 3
format = <label>
format-prefix = "\uf2db "
format-prefix-foreground = ${colors.blue}
label = "%percentage:2%%"

[module/memory]
type = internal/memory
interval = 4
format = <label>
format-prefix = "\uf1c0 "
format-prefix-foreground = ${colors.green}
label = "%percentage_used:2%%"

[module/filesystem]
type = internal/fs
mount-0 = /
interval = 120
fixed-values = true
format-mounted = <label-mounted>
format-mounted-prefix = "\uf0a0 "
format-mounted-prefix-foreground = ${colors.purple}
label-mounted = "%percentage_used%%"
; Shown instead of crashing if the mount ever disappears.
label-unmounted = "%mountpoint%: n/a"
label-unmounted-foreground = ${colors.muted}

[module/pulseaudio]
type = internal/pulseaudio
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
label = "%{F#565f89}\uf073%{F-} %date%  %{F#7aa2f7}\uf017%{F-} %time%"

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

if [[ "$NET_TYPE" == "wireless" ]]; then
    cat >>"$PTMP" <<'POLYNETW'

[module/network]
type = internal/network
interface = @@IFACE@@
interface-type = wireless
interval = 6
format-connected = <label-connected>
format-connected-prefix = "\uf1eb "
format-connected-prefix-foreground = ${colors.cyan}
label-connected = "%essid% %local_ip%"
format-disconnected = <label-disconnected>
label-disconnected = "\uf127 offline"
label-disconnected-foreground = ${colors.red}
POLYNETW
else
    cat >>"$PTMP" <<'POLYNETE'

[module/network]
type = internal/network
interface = @@IFACE@@
interface-type = wired
interval = 6
format-connected = <label-connected>
format-connected-prefix = "\uf0ac "
format-connected-prefix-foreground = ${colors.cyan}
label-connected = "%local_ip%"
format-disconnected = <label-disconnected>
label-disconnected = "\uf127 offline"
label-disconnected-foreground = ${colors.red}
POLYNETE
fi

if [[ -n "$BAT_NAME" ]]; then
    cat >>"$PTMP" <<'POLYBAT'

[module/battery]
type = internal/battery
battery = @@BAT@@
adapter = @@ADP@@
full-at = 98
low-at  = 15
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
    "$PTMP"

backup_and_write "$HOME/.config/polybar/config.ini" <"$PTMP"
rm -f "$PTMP"

backup_and_write "$HOME/.config/polybar/launch.sh" 755 <<'POLYLAUNCH'
#!/usr/bin/env bash
# Tokyo Night rice — start Polybar on every connected monitor.
# Safe to run repeatedly; replaces any running instance.
set -u

LOG="${XDG_CACHE_HOME:-$HOME/.cache}/polybar.log"
mkdir -p "$(dirname "$LOG")"

command -v polybar >/dev/null 2>&1 || { echo "polybar is not installed" >&2; exit 1; }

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
//  Tokyo Night rice — Fastfetch
//  Compact on purpose: a header, the facts that matter, a colour strip.
// ==========================================================================
{
    "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",

    "logo": {
        "source": "ubuntu_small",
        "padding": { "top": 1, "left": 2, "right": 3 }
    },

    "display": {
        "separator": "  ",
        "color": { "keys": "34", "title": "34" },
        "key": { "width": 10 }
    },

    "modules": [
        "break",
        {
            "type": "title",
            "color": { "user": "34", "host": "35" },
            "format": "{user-name}@{host-name}"
        },
        { "type": "separator", "string": "─" },
        { "type": "os",       "key": "\uf17c  OS",     "keyColor": "blue"    },
        { "type": "kernel",   "key": "\uf013  Kernel", "keyColor": "blue"    },
        { "type": "uptime",   "key": "\uf017  Uptime", "keyColor": "blue"    },
        { "type": "packages", "key": "\uf187  Pkgs",   "keyColor": "green"   },
        { "type": "shell",    "key": "\uf120  Shell",  "keyColor": "green"   },
        { "type": "de",       "key": "\uf108  DE",     "keyColor": "magenta" },
        { "type": "wm",       "key": "\uf2d2  WM",     "keyColor": "magenta" },
        { "type": "terminal", "key": "\uf489  Term",   "keyColor": "magenta" },
        { "type": "cpu",      "key": "\uf2db  CPU",    "keyColor": "yellow",
          "showPeCoreCount": false, "temp": false },
        { "type": "gpu",      "key": "\uf26c  GPU",    "keyColor": "yellow" },
        { "type": "memory",   "key": "\uf1c0  RAM",    "keyColor": "yellow",
          "format": "{used} / {total} ({percentage})" },
        { "type": "disk",     "key": "\uf0a0  Disk",   "keyColor": "yellow", "folders": "/" },
        { "type": "display",  "key": "\uf108  Res",    "keyColor": "cyan", "compactType": "original" },
        "break",
        { "type": "colors", "paddingLeft": 2, "symbol": "circle" },
        "break"
    ]
}
FFCFG

# ===========================================================================
#                                 TMUX
# ===========================================================================
step "Configuring tmux"

TTMP="$(mktemp)"
cat >"$TTMP" <<'TMUXCFG'
# ===========================================================================
#  Tokyo Night rice — tmux
#  Entirely optional: nothing here makes tmux mandatory. Start it with
#  `tmux`, attach with `ta`. Your shell is identical outside tmux.
#  Prefix stays the default C-b so existing muscle memory keeps working.
# ===========================================================================

set -g  default-terminal "tmux-256color"
set -ga terminal-overrides ",*256col*:Tc"
set -ga terminal-overrides ",xterm-kitty:Tc"
set -ga terminal-overrides ",xterm-256color:Tc"
set -as terminal-features ",xterm-kitty:RGB"

set -g  mouse on
set -g  base-index 1
setw -g pane-base-index 1
set -g  renumber-windows on
set -g  history-limit 20000
set -sg escape-time 10
set -g  focus-events on
set -g  display-time 2500
set -g  set-titles on
set -g  set-titles-string "#S · #W"
setw -g mode-keys vi
setw -g automatic-rename on
set -g  allow-rename off

bind r source-file ~/.config/tmux/tmux.conf \; display-message "\uf021  config reloaded"

bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"
bind c new-window      -c "#{pane_current_path}"
unbind '"'
unbind %

bind -n M-Left  select-pane -L
bind -n M-Right select-pane -R
bind -n M-Up    select-pane -U
bind -n M-Down  select-pane -D

bind -r H resize-pane -L 5
bind -r J resize-pane -D 5
bind -r K resize-pane -U 5
bind -r L resize-pane -R 5

bind -T copy-mode-vi v send -X begin-selection
bind -T copy-mode-vi y send -X copy-pipe-and-cancel "xclip -selection clipboard -in"
bind -T copy-mode-vi MouseDragEnd1Pane send -X copy-pipe-and-cancel "xclip -selection clipboard -in"

# ===========================================================================
#  Tokyo Night theme
# ===========================================================================
set -g status on
set -g status-position top
set -g status-interval 5
set -g status-justify left
set -g status-style "bg=#1a1b26,fg=#c0caf5"

set -g status-left-length 40
set -g status-right-length 80

set -g status-left "#[fg=#1a1b26,bg=#7aa2f7,bold] \uf120 #S #[fg=#7aa2f7,bg=#1a1b26,nobold]▓▒░ "
set -g status-right "#[fg=#565f89]░▒▓#[fg=#c0caf5,bg=#292e42] \uf007 #(whoami)@#h #[fg=#1a1b26,bg=#7aa2f7,bold] \uf017 %H:%M "

setw -g window-status-format         "#[fg=#565f89,bg=#1a1b26]  #I·#W  "
setw -g window-status-current-format "#[fg=#7dcfff,bg=#292e42,bold]  #I·#W  "
setw -g window-status-separator ""
setw -g window-status-activity-style "fg=#e0af68,bg=#1a1b26"
setw -g window-status-bell-style     "fg=#f7768e,bg=#1a1b26,bold"

set -g pane-border-style        "fg=#3b4261"
set -g pane-active-border-style "fg=#7aa2f7"
set -g pane-border-lines single

set -g message-style         "bg=#292e42,fg=#7aa2f7,bold"
set -g message-command-style "bg=#292e42,fg=#9ece6a"

setw -g mode-style "bg=#283457,fg=#7dcfff,bold"

set -g clock-mode-colour "#7aa2f7"
set -g clock-mode-style 24
TMUXCFG
backup_and_write "$HOME/.config/tmux/tmux.conf" <"$TTMP"
rm -f "$TTMP"

# ===========================================================================
#                              WALLPAPER
# ===========================================================================
step "Wallpaper directory"

WALLDIR="$HOME/Pictures/Wallpapers"
mkdir -p "$WALLDIR"
ok "${WALLDIR/#$HOME/\~} ready."

(
  shopt -s nullglob
  existing=("$WALLDIR"/*.{png,jpg,jpeg,webp,PNG,JPG,JPEG})
  if [[ ${#existing[@]} -gt 0 ]]; then
      info "Wallpapers already present — leaving the directory alone."
  else
      for src in /usr/share/backgrounds/*.{png,jpg,jpeg} \
                 /usr/share/backgrounds/xfce/*.{png,jpg,jpeg}; do
          [[ -f "$src" ]] && cp -n "$src" "$WALLDIR/" 2>/dev/null || true
      done
      echo "    seeded with Ubuntu/XFCE stock wallpapers — drop your own in here."
  fi
)

backup_and_write "$HOME/.config/rice/bin/set-wallpaper.sh" 755 <<'SETWALL'
#!/usr/bin/env bash
# Tokyo Night rice — set the desktop wallpaper (the swww equivalent).
#   set-wallpaper.sh [/path/to/image]
# No argument: picks a random image from ~/Pictures/Wallpapers.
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
        xfconf-query -c xfce4-desktop -p "${prop%/last-image}/image-style" -n -t int -s 5 2>/dev/null || true
    done < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$' || true)
    if [[ $applied -eq 1 ]]; then echo "Wallpaper set via xfdesktop: $IMG"; exit 0; fi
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
#                           XFCE SETTINGS
# ===========================================================================
step "Applying XFCE settings"

xq() {
    local ch="$1" prop="$2" type="$3" val="$4"
    xfconf-query -c "$ch" -p "$prop" -n -t "$type" -s "$val" >/dev/null 2>&1 \
        || xfconf-query -c "$ch" -p "$prop" -t "$type" -s "$val" >/dev/null 2>&1 \
        || { warn "Could not set $ch$prop"; return 0; }
    ok "$ch$prop = $val"
}

pick_theme() {
    local sub="$1"; shift
    local t d
    for t in "$@"; do
        for d in "$HOME/.themes/$t" "/usr/share/themes/$t"; do
            [[ -d "$d/$sub" ]] && { echo "$t"; return 0; }
        done
    done
    return 1
}

if ! have xfconf-query; then
    warn "xfconf-query not found — skipping XFCE settings."
    note "xfconf is missing, so XFCE appearance/compositor settings were not applied. Install it and re-run."
elif [[ -z "${DISPLAY:-}" ]]; then
    warn "No \$DISPLAY — skipping XFCE settings."
    note "XFCE settings were skipped because there was no X session. Log into XFCE and re-run this script to finish them (it is safe to run twice)."
else
    backup_path "$HOME/.config/xfce4/xfconf"

    GTK_THEME="$(pick_theme gtk-3.0 Tokyonight-Dark Tokyo-Night-Dark Yaru-dark Adwaita-dark Greybird-dark 2>/dev/null || echo "")"
    if [[ -n "$GTK_THEME" ]]; then
        xq xsettings /Net/ThemeName string "$GTK_THEME"
    else
        warn "No dark GTK theme found — leaving the current one."
        note "No dark GTK theme was available. 'sudo apt install yaru-theme-gtk' then pick Yaru-dark in Settings > Appearance. For a real Tokyo Night GTK theme see https://github.com/Fausto-Korpsvart/Tokyo-Night-GTK-Theme (extract into ~/.themes)."
    fi

    XFWM_THEME="$(pick_theme xfwm4 Tokyonight-Dark Yaru-dark Adwaita-dark Greybird-dark Default 2>/dev/null || echo "")"
    [[ -n "$XFWM_THEME" ]] && xq xfwm4 /general/theme string "$XFWM_THEME"

    if [[ -d /usr/share/icons/Papirus-Dark ]]; then
        xq xsettings /Net/IconThemeName string "Papirus-Dark"
    else
        warn "Papirus-Dark not found — icon theme unchanged."
    fi

    for cur in Yaru DMZ-Black Adwaita; do
        if [[ -d "/usr/share/icons/$cur" ]]; then
            xq xsettings /Gtk/CursorThemeName string "$cur"
            xq xsettings /Gtk/CursorThemeSize  int    24
            break
        fi
    done

    xq xsettings /Gtk/FontName          string "Ubuntu 10"
    xq xsettings /Gtk/MonospaceFontName string "${NERD_FONT} 10"
    xq xsettings /Xft/Antialias int 1
    xq xsettings /Xft/Hinting   int 1
    xq xsettings /Xft/HintStyle string "hintslight"
    xq xsettings /Xft/RGBA      string "rgb"

    # --- Compositor: hand it to Picom -------------------------------------
    # XFCE's built-in compositor and Picom cannot both own the X composite
    # overlay. Disabling xfwm4's is what makes Picom work at all.
    xq xfwm4 /general/use_compositing bool false
    ok "XFCE's built-in compositor disabled (Picom takes over)."

    # --- Mouse-driven window management, explicitly ------------------------
    xq xfwm4 /general/click_to_focus  bool   true
    xq xfwm4 /general/focus_delay     int    0
    xq xfwm4 /general/raise_on_click  bool   true
    xq xfwm4 /general/snap_to_border  bool   true
    xq xfwm4 /general/snap_to_windows bool   true
    xq xfwm4 /general/snap_width      int    10
    xq xfwm4 /general/wrap_workspaces bool   false
    xq xfwm4 /general/workspace_count int    4
    xq xfwm4 /general/title_alignment string "center"
    # Outline-only move/resize is *faster* without a GPU, but feels dated.
    # Set these to true if dragging large windows stutters.
    xq xfwm4 /general/box_move   bool false
    xq xfwm4 /general/box_resize bool false

    # --- Cheap visuals for a GPU-less VM -----------------------------------
    xq xfwm4 /general/show_dock_shadow   bool true
    xq xfce4-desktop /desktop-icons/style int 2

    # --- Default terminal: Kitty, not Terminator ---------------------------
    if have kitty; then
        xq xfce4-session /general/TerminalEmulator string "kitty" 2>/dev/null || true
    fi

    # --- Shortcuts: create only, never clobber an existing binding ---------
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
                >/dev/null 2>&1 && ok "shortcut $key -> $cmd" || warn "could not bind $key"
        fi
    }
    if have rofi; then
        set_shortcut "<Super>space" "rofi -show drun"
        set_shortcut "<Super>r"     "rofi -show run"
        set_shortcut "<Super>w"     "rofi -show window"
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

    # --- XFCE panel vs Polybar ---------------------------------------------
    if xfconf-query -c xfce4-panel -p /panels >/dev/null 2>&1; then
        CUR_AH="$(xfconf-query -c xfce4-panel -p /panels/panel-1/autohide-behavior 2>/dev/null || echo 0)"
        if [[ "$CUR_AH" == "2" ]]; then
            ok "XFCE panel-1 already set to always hide."
        else
            warn "Polybar sits at the top of the screen, where XFCE's panel-1 lives."
            warn "They will overlap unless panel-1 is hidden or moved."
            if ask "Set XFCE panel-1 to 'always hide' so Polybar is visible? (reversible)" "Y"; then
                xq xfce4-panel /panels/panel-1/autohide-behavior int 2
                have xfce4-panel && (xfce4-panel -r >/dev/null 2>&1 &) || true
                note "XFCE panel-1 set to always hide. Restore with: xfconf-query -c xfce4-panel -p /panels/panel-1/autohide-behavior -s 0"
            else
                note "XFCE panel-1 left visible; it will overlap Polybar. Either hide panel-1, move it to the bottom, or set 'bottom = true' in ~/.config/polybar/config.ini."
            fi
        fi
    fi
fi

# --- GTK dark preference ----------------------------------------------------
for GTKDIR in gtk-3.0 gtk-4.0; do
    GTK_INI="$HOME/.config/$GTKDIR/settings.ini"
    mkdir -p "$(dirname "$GTK_INI")"
    if [[ -f "$GTK_INI" ]]; then
        backup_path "$GTK_INI"
        if grep -q '^gtk-application-prefer-dark-theme' "$GTK_INI"; then
            sed -i 's|^gtk-application-prefer-dark-theme.*|gtk-application-prefer-dark-theme=1|' "$GTK_INI"
        elif grep -q '^\[Settings\]' "$GTK_INI"; then
            sed -i '0,/^\[Settings\]/s//[Settings]\ngtk-application-prefer-dark-theme=1/' "$GTK_INI"
        else
            printf '\n[Settings]\ngtk-application-prefer-dark-theme=1\n' >>"$GTK_INI"
        fi
        ok "Updated ${GTK_INI/#$HOME/\~}"
    else
        backup_and_write "$GTK_INI" <<'GTKINI'
[Settings]
gtk-application-prefer-dark-theme=1
gtk-enable-animations=false
GTKINI
    fi
done

# ===========================================================================
#                      DEFAULT TERMINAL (not Terminator)
# ===========================================================================
step "Making Kitty the default terminal"

if have kitty; then
    # 1. Debian/Ubuntu alternatives system — covers x-terminal-emulator.
    if sudo update-alternatives --set x-terminal-emulator /usr/bin/kitty >/dev/null 2>&1; then
        ok "x-terminal-emulator -> kitty"
    else
        warn "Could not set the x-terminal-emulator alternative."
        note "Run manually: sudo update-alternatives --config x-terminal-emulator"
    fi

    # 2. XFCE/exo helper — this is what Thunar's "Open Terminal Here" uses.
    #    Only the terminal line changes: the file also holds your preferred
    #    browser, file manager and mail reader.
    HELPERS_RC="$HOME/.config/xfce4/helpers.rc"
    {
        if [[ -f "$HELPERS_RC" ]]; then grep -v '^TerminalEmulator=' "$HELPERS_RC" || true; fi
        echo 'TerminalEmulator=kitty'
    } | backup_and_write "$HELPERS_RC"

    # 3. Anything that asks xdg for a terminal.
    have xdg-mime && xdg-mime default kitty.desktop x-scheme-handler/terminal 2>/dev/null || true

    if have terminator; then
        warn "Terminator is still installed but is no longer the default anywhere."
        note "Terminator was left installed on purpose (removing packages is your call). Its config is untouched at ~/.config/terminator. To remove it: sudo apt remove terminator"
    fi
else
    warn "kitty is not installed — default terminal unchanged."
fi

# ===========================================================================
#                             AUTOSTART
# ===========================================================================
step "Configuring XFCE autostart"

# Fixed filenames, so re-running can never create duplicates.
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
DESKTOP
}

have picom   && write_autostart "rice-picom"   "Picom (rice)"   "X11 compositor"     "$HOME/.config/picom/launch.sh"   2 \
             || warn "picom not installed — no autostart entry."
have polybar && write_autostart "rice-polybar" "Polybar (rice)" "Status bar"          "$HOME/.config/polybar/launch.sh" 3 \
             || warn "polybar not installed — no autostart entry."
have dunst   && write_autostart "rice-dunst"   "Dunst (rice)"   "Notification daemon" "$(command -v dunst)"             1 \
             || warn "dunst not installed — no autostart entry."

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

# ===========================================================================
#                     DEFAULT SESSION AND SHELL
# ===========================================================================
step "Default login session"

XSESSION_ID=""
for cand in /usr/share/xsessions/xfce.desktop /usr/share/xsessions/xfce4.desktop \
            /usr/share/xsessions/xubuntu.desktop; do
    [[ -f "$cand" ]] && { XSESSION_ID="$(basename "$cand" .desktop)"; break; }
done

if [[ -z "$XSESSION_ID" ]]; then
    warn "No XFCE session file found in /usr/share/xsessions."
    note "XFCE's session file is missing, so the default session was not changed. Pick 'Xfce Session' from the gear icon on the login screen instead."
elif [[ $SET_DEFAULT_SESSION -eq 0 ]]; then
    info "Leaving your default session alone (--keep-gnome-default)."
    note "Your default session was not changed. Pick 'Xfce Session' from the gear/cog icon on the login screen."
else
    ACCT_FILE="/var/lib/AccountsService/users/$RUN_USER"
    if ask "Make XFCE ('$XSESSION_ID') your default session at login?" "Y"; then
        sudo mkdir -p /var/lib/AccountsService/users
        if [[ -f "$ACCT_FILE" ]]; then
            sudo cp -a "$ACCT_FILE" "$ACCT_FILE.rice-backup-$TIMESTAMP"
            info "Backed up $ACCT_FILE"
            sudo sed -i -E "/^(X?Session)=/d" "$ACCT_FILE"
            # The keys belong in [User]. Appended at the end of the file they
            # land in whichever section comes last (Ubuntu writes
            # [InputSource0] after [User]) and are ignored.
            if sudo grep -q '^\[User\]' "$ACCT_FILE"; then
                sudo sed -i "0,/^\[User\]/s//[User]\nSession=${XSESSION_ID}\nXSession=${XSESSION_ID}/" "$ACCT_FILE"
            else
                printf '\n[User]\nSession=%s\nXSession=%s\n' "$XSESSION_ID" "$XSESSION_ID" \
                    | sudo tee -a "$ACCT_FILE" >/dev/null
            fi
        else
            printf '[User]\nSession=%s\nXSession=%s\nSystemAccount=false\n' \
                "$XSESSION_ID" "$XSESSION_ID" | sudo tee "$ACCT_FILE" >/dev/null
        fi
        ok "Default session set to $XSESSION_ID"
        note "GNOME is still installed and selectable: click the gear/cog icon on the login screen and choose 'Ubuntu' to go back for one session. To make GNOME default again, edit $ACCT_FILE (a backup is beside it)."
    else
        note "Default session unchanged. Pick 'Xfce Session' from the gear/cog icon on the login screen each time."
    fi
fi

step "Default shell"
ZSH_PATH="$(command -v zsh || true)"
if [[ -z "$ZSH_PATH" ]]; then
    warn "zsh is not installed — cannot set it as your shell."
elif [[ "$(getent passwd "$RUN_USER" | cut -d: -f7)" == "$ZSH_PATH" ]]; then
    ok "Zsh is already your login shell."
elif ask "Set Zsh as your login shell?" "Y"; then
    grep -qxF "$ZSH_PATH" /etc/shells || echo "$ZSH_PATH" | sudo tee -a /etc/shells >/dev/null
    [[ -s "$RICE_STATE_DIR/original-shell" ]] || getent passwd "$RUN_USER" | cut -d: -f7 >"$RICE_STATE_DIR/original-shell" || true
    sudo chsh -s "$ZSH_PATH" "$RUN_USER" 2>/dev/null \
        && ok "Login shell set to $ZSH_PATH (effective at next login)." \
        || note "Could not change your login shell automatically. Run: chsh -s $ZSH_PATH"
else
    note "Login shell unchanged. Run 'zsh' manually, or: chsh -s $ZSH_PATH"
fi

# ===========================================================================
#                   OPTIONAL: REMOVE GNOME  (--purge-gnome)
# ===========================================================================
if [[ $PURGE_GNOME -eq 1 ]]; then
    step "Removing Ubuntu's GNOME desktop (--purge-gnome)"

    cat <<'PURGEWARN'

    Read this before answering.

    Removing GNOME on Ubuntu is messy and awkward to undo:

      * ubuntu-desktop is a metapackage. Removing it also detaches a pile of
        things you probably still want (software store, printing config,
        some codecs) that get pulled back in by name, not automatically.
      * GDM is GNOME's login screen. If it is removed without a working
        replacement first, you get a text console at boot, not a desktop.
      * "apt autoremove" after this step is where people lose their system.
        Read what it proposes. Do not accept it blind.

    A far safer option is to do nothing here: XFCE is already your default
    session, GNOME just sits on disk costing you a couple of GB.

PURGEWARN

    if ! have xfwm4 || ! have xfce4-session; then
        err "XFCE is not fully installed — refusing to remove GNOME."
        note "GNOME was NOT removed because the XFCE install did not complete. Fix that first."
    elif ask_hard "Remove GNOME Shell and ubuntu-desktop?"; then
        # Install a display manager that does not belong to GNOME first, so
        # there is always a working login screen.
        apt_install "display manager" lightdm lightdm-gtk-greeter
        if [[ -x /usr/sbin/lightdm ]]; then
            echo "/usr/sbin/lightdm" | sudo tee /etc/X11/default-display-manager >/dev/null
            sudo dpkg-reconfigure -f noninteractive lightdm >/dev/null 2>&1 || true
            sudo systemctl disable gdm3 >/dev/null 2>&1 || true
            sudo systemctl enable lightdm >/dev/null 2>&1 || true
            ok "LightDM installed and enabled as the login screen."
        else
            err "LightDM did not install — refusing to go further."
            note "GNOME was NOT removed: no replacement login screen could be installed."
            PURGE_GNOME=0
        fi

        if [[ $PURGE_GNOME -eq 1 ]]; then
            sudo env "${APT_ENV[@]}" apt-get remove -y ubuntu-desktop ubuntu-desktop-minimal gnome-shell gdm3 || \
                warn "Some GNOME packages could not be removed — see the output above."
            ok "GNOME desktop packages removed."
            warn "NOT running 'apt autoremove' for you — that is the step that breaks systems."
            note "GNOME was removed and LightDM is now your login screen. Orphaned packages were deliberately left behind. If you want to clean them up, run 'sudo apt autoremove' and READ the list before confirming — if it proposes removing xfce4, xfwm4 or lightdm, answer no."
        fi
    else
        info "GNOME left installed."
        note "GNOME was left installed (you did not confirm removal). XFCE is still your default session."
    fi
fi

# ===========================================================================
#                          LIVE APPLY (best effort)
# ===========================================================================
if [[ -n "${DISPLAY:-}" ]] && [[ "${XDG_CURRENT_DESKTOP:-}" == *"XFCE"* ]]; then
    step "Starting the new session components"
    if have dunst; then
        pkill -x dunst 2>/dev/null || true; sleep 0.5
        (setsid dunst >/dev/null 2>&1 &) && ok "Dunst restarted."
    fi
    have picom   && ("$HOME/.config/picom/launch.sh"   >/dev/null 2>&1 &) && ok "Picom starting…"
    have polybar && { sleep 1; ("$HOME/.config/polybar/launch.sh" >/dev/null 2>&1 &) && ok "Polybar starting…"; }
    have notify-send && { sleep 1; notify-send -u normal "Tokyo Night rice" "Installation finished." 2>/dev/null || true; }
elif [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    info "You are not in an XFCE session yet — Polybar/Picom/Dunst will start when you log into XFCE."
fi

# ===========================================================================
#                            VERIFICATION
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
for b in xfwm4 xfce4-session xfdesktop polybar rofi picom dunst feh xfce4-screensaver xfce4-clipman; do check "$b"; done
echo
echo "  Terminal"
for b in kitty zsh tmux starship; do check "$b"; done
echo
echo "  CLI"
check eza; check vivid; check zoxide; check fzf
check "$(have bat && echo bat || echo batcat)" "bat"
check rg "ripgrep"
check "$(have fd && echo fd || echo fdfind)" "fd"
check btop; check cava; check fastfetch; check broot; check dust

echo
echo "  Config files"
for f in \
    "$HOME/.zshrc" "$HOME/.config/zsh/rice.zsh" "$HOME/.config/starship.toml" \
    "$HOME/.config/kitty/kitty.conf" "$HOME/.config/polybar/config.ini" \
    "$HOME/.config/polybar/launch.sh" "$HOME/.config/rofi/config.rasi" \
    "$HOME/.config/rofi/tokyonight.rasi" "$HOME/.config/picom/picom.conf" \
    "$HOME/.config/dunst/dunstrc" "$HOME/.config/fastfetch/config.jsonc" \
    "$HOME/.config/tmux/tmux.conf" "$HOME/.config/bat/config" \
    "$HOME/.config/ripgrep/ripgreprc" "$HOME/.config/rice/bin/powermenu.sh"
do
    if [[ -f "$f" ]]; then printf '    %s✓%s %s\n' "$C_GREEN" "$C_RESET" "${f/#$HOME/\~}"
    else printf '    %s✗%s %s\n' "$C_RED" "$C_RESET" "${f/#$HOME/\~}"; CHECK_FAIL=1; fi
done

echo
if have polybar; then
    polybar --config="$HOME/.config/polybar/config.ini" --dump=width main >/dev/null 2>&1 \
        && ok "Polybar config parses." \
        || warn "Polybar could not parse its config — check ~/.cache/polybar.log after login."
fi
if have picom; then
    timeout 3 picom --config "$HOME/.config/picom/picom.conf" --diagnostics >/dev/null 2>&1 \
        && ok "Picom config parses." \
        || info "Picom diagnostics unavailable — not a problem."
fi

# ===========================================================================
#                               SUMMARY
# ===========================================================================
if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    step "Packages not found in your repositories"
    printf '%s\n' "${MISSING_PKGS[@]}" | sort -u | sed 's/^/    /'
    cat <<'MISSINGHELP'

    These were skipped rather than failing the install. Likely causes:

      * The 'universe' component is not enabled. Most of this rice lives
        there:   sudo add-apt-repository universe && sudo apt update

      * The name differs on your release:
                 apt-cache search <keyword>

      * It is genuinely not packaged for Ubuntu 24.04. fastfetch, Starship
        and Nerd Fonts are the known cases, and each is handled separately
        by this script.
MISSINGHELP
fi

if [[ ${#NOTES[@]} -gt 0 ]]; then
    step "Things you should know"
    for n in "${NOTES[@]}"; do printf '    %s•%s %s\n\n' "$C_YELLOW" "$C_RESET" "$n"; done
fi

cat <<FINAL

${C_ACC}============================================================${C_RESET}
${C_BOLD}                 INSTALLATION COMPLETE${C_RESET}
${C_ACC}============================================================${C_RESET}

  Backup of everything this script touched:
      ${BACKUP_DIR/#$HOME/\~}

  Undo one file:      cp ${BACKUP_DIR/#$HOME/\~}/.zshrc ~/.zshrc
  Undo everything:    ~/.config/rice/bin/undo-rice.sh
                      (restores replaced files, removes the ones the rice
                      added, puts your login shell and notifications back)
  Undo GNOME/GTK settings:
                      dconf load /org/gnome/ < ${BACKUP_DIR/#$HOME/\~}/gnome-dconf.ini

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}NEXT STEP${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

      sudo reboot

  A reboot rather than a logout: it picks up the guest tools, your new
  login shell, the session change and the masked notification daemon
  in one go.

  At the login screen, confirm the session says ${C_BOLD}Xfce Session${C_RESET}.
  If it does not, click the gear/cog icon next to the password box and
  pick it. GNOME is still in that same menu if you want it back.

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}AFTER LOGIN — what you should see${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  1. Polybar along the top of the screen.
  2. Soft shadows and fade in/out on windows (Picom).
  3. A terminal with the Starship prompt and a compact Fastfetch banner.

  Xfwm is the window manager. Drag titlebars, drag edges to resize,
  minimise, maximise, snap to screen edges — all with the mouse,
  exactly as you would expect. Nothing here is keyboard-only.

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}TESTING${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  Terminal
      kitty                  # the new default terminal
      exec zsh               # reload the shell in place
      ll                     # eza: long, hidden, git status
      lt                     # eza tree
      cat ~/.zshrc           # bat, syntax highlighted
      rg TODO ~/.config      # ripgrep
      fd -e conf             # fd
      z <partial-dir>        # zoxide jump
      Ctrl+R / Ctrl+T / Alt+C  # fzf history, files, directories
      btop                   # themed system monitor
      cava                   # audio visualiser
      fastfetch              # system info
      tmux                   # Ctrl+b then d to detach

  Desktop (all clickable, shortcuts are a convenience only)
      Super + Space          # Rofi launcher
      Super + R              # Rofi run
      Super + W              # Rofi window switcher
      Super + Return         # new Kitty window
      Super + X              # power menu (or click the  in Polybar)
      notify-send "Test" "Dunst is alive"

  Restart a piece without logging out
      ~/.config/polybar/launch.sh
      ~/.config/picom/launch.sh
      pkill dunst && dunst &

  Wallpaper
      cp yourimage.png ~/Pictures/Wallpapers/
      ~/.config/rice/bin/set-wallpaper.sh
      ~/.config/rice/bin/set-wallpaper.sh ~/Pictures/Wallpapers/yourimage.png

${C_ACC}------------------------------------------------------------${C_RESET}
  ${C_BOLD}TROUBLESHOOTING — GPU-less VM edition${C_RESET}
${C_ACC}------------------------------------------------------------${C_RESET}

  Everything feels heavy
      Picom is the first thing to try turning off, since it composites
      every frame on the CPU:
          rm ~/.config/autostart/rice-picom.desktop
          pkill picom
      You keep the whole rice and lose only shadows and fading.

  Dragging large windows stutters
      Switch Xfwm to outline move/resize — much cheaper without a GPU:
          xfconf-query -c xfwm4 -p /general/box_move   -s true
          xfconf-query -c xfwm4 -p /general/box_resize -s true

  Kitty will not start / complains about OpenGL
      LIBGL_ALWAYS_SOFTWARE=1 kitty
      If that works, add it to ~/.config/zsh/rice.zsh. If it does not:
          sudo apt install xfce4-terminal
          sudo update-alternatives --config x-terminal-emulator

  Screen tearing while scrolling
      Set  vsync = true  in ~/.config/picom/picom.conf, then
          ~/.config/picom/launch.sh

  Polybar missing, or overlapping the XFCE panel
      cat ~/.cache/polybar.log
      Settings > Panel > Panel 1 > "Automatically hide the panel",
      or set  bottom = true  in ~/.config/polybar/config.ini.

  No shadows
      pgrep -a picom
      xfconf-query -c xfwm4 -p /general/use_compositing    # must be false
      ~/.config/picom/launch.sh

  Boxes instead of icons
      No Nerd Font. Get one from nerdfonts.com, unzip into
      ~/.local/share/fonts, run fc-cache -f, then update the font name in
      kitty.conf, polybar/config.ini, rofi/tokyonight.rasi, dunst/dunstrc.

  Notifications not appearing
      pgrep -a dunst
      ls ~/.local/share/dbus-1/services/

  Want the old setup back
      ~/.config/rice/bin/undo-rice.sh
      Then pick "Ubuntu" from the gear icon at the login screen.

${C_ACC}============================================================${C_RESET}

FINAL

[[ $CHECK_FAIL -eq 1 ]] && warn "Some components are missing — see the verification section above."

exit 0
