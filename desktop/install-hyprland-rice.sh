#!/usr/bin/env bash
# ============================================================================
#  Ubuntu 26.04 LTS — Hyprland "Catppuccin Mocha" Rice Installer
#  ---------------------------------------------------------------------------
#  Target : Ubuntu 26.04 LTS (resolute), on bare metal with real GPU
#           acceleration. Built on an Intel Arc (Core Ultra H) laptop; NVIDIA
#           and AMD are detected and handled too.
#  Desktop: Hyprland 0.53 on Wayland. Eye candy turned up — animated gradient
#           borders, frosted-glass blur, shadows, bezier animations — because
#           there is a GPU to pay for it.
#  Mouse  : Hyprland is keyboard-first, so this leans hard the other way.
#           Every window gets a title bar (hyprbars) you can drag, double-click
#           and click buttons on; edges resize with a plain drag; the bar,
#           notification centre and power menu are all clickable.
#
#  Standalone. Shares nothing with the XFCE installers and touches none of
#  their files. GNOME stays installed and selectable at the login screen.
#
#  Every file this script replaces is backed up first, into a timestamped
#  folder under ~/.rice-backups/. Re-running is safe: files that already
#  match are skipped.
#
#  Usage:
#      ./install-hyprland-rice.sh                 # interactive
#      ./install-hyprland-rice.sh -y              # assume yes
#      ./install-hyprland-rice.sh --float         # windows float by default
#      ./install-hyprland-rice.sh --no-gtk-theme  # leave GTK/GNOME look alone
#      ./install-hyprland-rice.sh --no-font-download
#
#  Run as your normal user, not with sudo. It asks for sudo itself.
#  Then log out, pick "Hyprland" on the login screen (gear icon), log in.
# ============================================================================

set -Eeuo pipefail

RICE_VERSION="1.0"

# ---------------------------------------------------------------------------
#  Catppuccin Mocha (single source of truth — mirrored into every config)
# ---------------------------------------------------------------------------
#   crust     #11111b    deepest background
#   mantle    #181825    panels
#   base      #1e1e2e    background
#   surface0  #313244    raised surfaces, inactive pills
#   surface1  #45475a    borders, hover
#   overlay0  #6c7086    muted text
#   subtext0  #a6adc8    secondary text
#   text      #cdd6f4    body text
#
#   mauve     #cba6f7    PRIMARY ACCENT
#   blue      #89b4fa    secondary accent (border gradient)
#   teal      #94e2d5    tertiary accent  (border gradient)
#   pink      #f5c2e7    highlights
#   green     #a6e3a1    ok / charging
#   yellow    #f9e2af    warning
#   peach     #fab387    emphasis
#   red       #f38ba8    error / critical / close
# ---------------------------------------------------------------------------

ASSUME_YES=0
FLOAT_DEFAULT=0
GTK_THEME=1
ALLOW_FONT_DOWNLOAD=1

usage() { awk 'NR>1 && /^set -Eeuo/{exit} NR>1' "$0"; }

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes)           ASSUME_YES=1 ;;
            --float)            FLOAT_DEFAULT=1 ;;
            --no-gtk-theme)     GTK_THEME=0 ;;
            --no-font-download) ALLOW_FONT_DOWNLOAD=0 ;;
            -h|--help)          usage; exit 0 ;;
            *) echo "Unknown option: $1  (try --help)" >&2; exit 2 ;;
        esac
        shift
    done
}

# ---------------------------------------------------------------------------
#  Output helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m';          C_ACC=$'\033[38;2;203;166;247m'
    C_GREEN=$'\033[38;2;166;227;161m'; C_RED=$'\033[38;2;243;139;168m'
    C_YELLOW=$'\033[38;2;249;226;175m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'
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

on_err() {
    local ec=$? line="${1:-?}" src=""
    err "Failed at line ${line} (exit ${ec})"
    err "  command: ${BASH_COMMAND:-<unknown>}"
    [[ "$line" =~ ^[0-9]+$ ]] && src="$(sed -n "${line}p" "$0" 2>/dev/null || true)"
    [[ -n "$src" ]] && err "  source : ${src}"
    err "  backup : ${BACKUP_DIR:-<none created yet>}"
}

RUN_USER="$(id -un)"
have() { command -v "$1" >/dev/null 2>&1; }

ask() {
    local q="$1" default="${2:-N}" reply
    if [[ $ASSUME_YES -eq 1 ]]; then return 0; fi
    if [[ ! -t 0 ]]; then [[ "$default" == "Y" ]] && return 0 || return 1; fi
    local hint="[y/N]"; [[ "$default" == "Y" ]] && hint="[Y/n]"
    read -rp "    ${C_ACC}??${C_RESET}   $q $hint " reply || reply=""
    reply="${reply:-$default}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

APT_ENV=(DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true)
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$HOME/.rice-backups/${TIMESTAMP}-hyprland"

# ---------------------------------------------------------------------------
#  Backups and file writing
# ---------------------------------------------------------------------------
backup_path() {
    local path="$1" rel dest
    [[ -e "$path" ]] || return 0
    rel="${path#"$HOME"/}"
    dest="$BACKUP_DIR/$rel"
    mkdir -p "$(dirname "$dest")"
    cp -a "$path" "$dest"
    info "backed up: ${path/#$HOME/\~}"
}

# Nerd Font icons are written as \uXXXX escapes and expanded on write, so this
# script stays pure ASCII and survives any copy/paste (the icons live in the
# Private Use Area, which plenty of tools silently strip).
unescape_glyphs() {
    local f="$1"
    if have perl; then
        perl -CSD -i -pe '
            s/\\u\{([0-9a-fA-F]{1,6})\}/chr(hex($1))/ge;
            s/\\u([0-9a-fA-F]{4})/chr(hex($1))/ge;
        ' "$f" 2>/dev/null || true
    elif have python3; then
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

# write_cfg <target> [mode] < template
# Fills the @@PLACEHOLDERS@@, expands glyphs, then writes only if different.
write_cfg() {
    local target="$1" mode="${2:-644}" tmp
    tmp="$(mktemp)"
    sed -e "s|@@FONT@@|${NERD_FONT}|g" \
        -e "s|@@HOME@@|${HOME}|g" \
        -e "s|@@CURSOR@@|${CURSOR_THEME}|g" \
        -e "s|@@KB_LAYOUT@@|${KB_LAYOUT}|g" \
        -e "s|@@KB_VARIANT@@|${KB_VARIANT}|g" \
        -e "s|@@PANEL@@|${LAPTOP_PANEL:-eDP-1}|g" \
        -e "s|@@PANEL_ARG@@|${LAPTOP_PANEL:+ $LAPTOP_PANEL}|g" \
        >"$tmp"
    unescape_glyphs "$tmp"
    if [[ -e "$target" ]]; then
        if cmp -s "$tmp" "$target"; then
            info "unchanged: ${target/#$HOME/\~}"
            rm -f "$tmp"; return 0
        fi
        backup_path "$target"
    fi
    mkdir -p "$(dirname "$target")"
    cat "$tmp" >"$target"
    rm -f "$tmp"
    chmod "$mode" "$target"
    ok "wrote: ${target/#$HOME/\~}"
}

# ---------------------------------------------------------------------------
#  APT — a missing package never kills the run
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
        warn "Not in your repositories: ${missing[*]}"
        MISSING_PKGS+=("${missing[@]}")
    fi
    [[ ${#avail[@]} -eq 0 ]] && return 0
    info "$label: ${avail[*]}"
    if sudo env "${APT_ENV[@]}" apt-get install -y "${avail[@]}"; then
        return 0
    fi
    warn "apt failed on the '$label' group. Repairing, then one at a time."
    sudo env "${APT_ENV[@]}" dpkg --configure -a             || true
    sudo env "${APT_ENV[@]}" apt-get -y --fix-broken install || true
    for p in "${avail[@]}"; do
        if sudo env "${APT_ENV[@]}" apt-get install -y "$p" >/dev/null 2>&1; then
            info "  ok      $p"
        else
            err  "  FAILED  $p"
            FAILED_PKGS+=("$p")
        fi
    done
    return 0
}

# ============================================================================
#  1. PRE-FLIGHT
# ============================================================================
preflight() {
    cat <<BANNER

${C_ACC}============================================================${C_RESET}
${C_BOLD}    UBUNTU 26.04 · HYPRLAND · CATPPUCCIN MOCHA  v${RICE_VERSION}${C_RESET}
${C_ACC}============================================================${C_RESET}

  Compositor  Hyprland + hyprbars title bars, blur, animated borders
  Bar         Waybar (clickable everything) + taskbar
  Panels      SwayNC notification centre, wlogout power menu, Rofi
  Lock/idle   hyprlock, hypridle      Wallpaper  hyprpaper (rotating)
  Terminal    Kitty, Zsh, Starship    Theme      Catppuccin Mocha · mauve

BANNER

    step "Pre-flight checks"

    if [[ ${EUID} -eq 0 ]]; then
        err "Run this as your normal user, not root or sudo. It calls sudo itself."
        exit 1
    fi
    have sudo || { err "sudo is required."; exit 1; }

    # shellcheck disable=SC1091
    . /etc/os-release
    info "System: ${PRETTY_NAME:-unknown}"
    if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "26.04" ]]; then
        warn "Written for Ubuntu 26.04. Hyprland's config syntax changes between"
        warn "releases (0.53 here), so another release may reject this config."
        ask "Carry on anyway?" "N" || exit 1
    fi

    # TPM-backed encryption installs run the kernel from the pc-kernel snap,
    # whose firmware set lacks newer hardware (Intel Wi-Fi 7, SOF audio, IPU
    # cameras) and cannot be extended with linux-firmware packages; NVIDIA
    # drivers also come as kernel-snap components there. Known 26.04 issue.
    if have snap && snap list pc-kernel >/dev/null 2>&1; then
        warn "This system uses TPM-backed encryption: its kernel and firmware come"
        warn "from the pc-kernel snap. On new laptops that snap lacks Wi-Fi, audio and"
        warn "camera firmware, and apt firmware packages cannot be installed into it."
        warn "Reinstalling with passphrase (LUKS) encryption avoids all of this."
        ask "Carry on with the rice anyway?" "N" || exit 1
    fi

    VIRT="none"; have systemd-detect-virt && VIRT="$(systemd-detect-virt 2>/dev/null || true)"; VIRT="${VIRT:-none}"
    if [[ "$VIRT" != "none" ]]; then
        warn "Running in a VM (${VIRT}). Hyprland needs real GPU acceleration;"
        warn "without it, blur and animations crawl or it will not start at all."
        ask "Install anyway?" "N" || exit 1
    fi

    # A Hyprland PPA (other install scripts add ppa:cppiber/hyprland) has no
    # 26.04 build: it breaks "apt update" and leaves Hyprland libraries that
    # do not match Ubuntu's Hyprland, and hyprbars only loads into the exact
    # Hyprland it was built for.
    local ppa
    ppa="$(grep -rlisE 'ppa\.launchpad(content)?\.net/[^ ]*hypr' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null || true)"
    if [[ -n "$ppa" ]]; then
        warn "A Hyprland PPA is configured: ${ppa//$'\n'/ }"
        warn "This config targets Ubuntu's own Hyprland 0.53; PPA packages can mix"
        warn "versions and stop the title-bar plugin loading. Remove it first:"
        warn "  sudo add-apt-repository -r ppa:cppiber/hyprland && sudo apt update"
        ask "Carry on anyway?" "N" || exit 1
    fi

    info "Asking for sudo once up front…"
    sudo -v || { err "sudo authentication failed."; exit 1; }

    mkdir -p "$BACKUP_DIR"
    ok "Backups: ${BACKUP_DIR/#$HOME/\~}"
}

# ============================================================================
#  2. PACKAGES
# ============================================================================
install_packages() {
    step "Updating package lists"
    sudo env "${APT_ENV[@]}" apt-get update || warn "apt update failed — using cached lists."

    step "Installing Hyprland and its ecosystem"
    apt_install "hyprland" \
        hyprland hyprlock hypridle hyprpaper hyprpicker hyprpolkitagent \
        hyprland-qtutils hyprland-plugin-hyprbars \
        xdg-desktop-portal-hyprland xdg-desktop-portal-gtk \
        qt6-wayland qtwayland5

    step "Installing the bar, panels and launcher"
    apt_install "shell" waybar rofi sway-notification-center wlogout libnotify-bin

    step "Installing Wayland utilities"
    apt_install "wayland utils" \
        wl-clipboard cliphist grim slurp swappy brightnessctl playerctl \
        pavucontrol network-manager-applet blueman wireplumber kanshi
    # blueman and the bar's Bluetooth module need BlueZ running. Ubuntu
    # enables it, but a minimal install or an earlier tweak may not have.
    if systemctl cat bluetooth.service >/dev/null 2>&1 \
       && [[ "$(systemctl is-enabled bluetooth.service 2>/dev/null || true)" != "enabled" ]]; then
        sudo systemctl enable --now bluetooth.service >/dev/null 2>&1 \
            && ok "Enabled bluetooth.service" || warn "Could not enable bluetooth.service"
    fi

    step "Installing terminal stack"
    apt_install "terminal" kitty zsh zsh-autosuggestions zsh-syntax-highlighting starship
    apt_install "cli" eza zoxide fzf bat ripgrep fd-find btop fastfetch cava du-dust \
        tealdeer glow hexyl xh
    # tealdeer ships without pages; fetch them now so "tldr tar" works straight away.
    if have tldr; then
        tldr --update >/dev/null 2>&1 && ok "tldr pages downloaded" \
            || note "tldr has no pages yet (offline?). Run: tldr --update"
    fi

    step "Installing look-and-feel"
    apt_install "theme" \
        papirus-icon-theme bibata-cursor-theme gnome-themes-extra \
        nwg-look nwg-displays qt6ct fonts-noto-color-emoji fonts-jetbrains-mono \
        curl unzip xz-utils jq fontconfig pciutils
}

# ============================================================================
#  2b. APPS FOR THE DOCK: VS Code and Obsidian
# ============================================================================
#  Neither is in Ubuntu's archive. Both come from their vendors, checked
#  before install: VS Code against the SHA-256 Microsoft's update API
#  publishes, Obsidian against the digest GitHub publishes for the release.
install_apps() {
    step "Installing VS Code and Obsidian"
    local arch tmp json url sha
    arch="$(dpkg --print-architecture)"

    # VS Code. Microsoft's apt repository would keep it updated, but it is
    # signed with a 2015 key whose SHA-1 signatures Ubuntu 26.04's apt has
    # rejected since 2026-02-01, so on 26.04 adding it makes every
    # "apt update" fail. The repository is tested on its own after install
    # and removed if apt cannot verify it; updates then come from re-running
    # this script, which compares against Microsoft's latest version.
    local vsarch="" have_ver="" new_ver=""
    case "$arch" in amd64) vsarch="x64" ;; arm64) vsarch="arm64" ;; armhf) vsarch="armhf" ;; esac
    json="$(curl -fsSL "https://update.code.visualstudio.com/api/update/linux-deb-${vsarch:-x64}/stable/latest" 2>/dev/null || true)"
    url="$(jq -r '.url // empty' <<<"$json" 2>/dev/null || true)"
    sha="$(jq -r '.sha256hash // empty' <<<"$json" 2>/dev/null || true)"
    new_ver="$(jq -r '.productVersion // empty' <<<"$json" 2>/dev/null || true)"
    have_ver="$(dpkg-query -W -f='${Version}' code 2>/dev/null | cut -d- -f1 || true)"

    if have code && { [[ -z "$new_ver" ]] || [[ "$have_ver" == "$new_ver" ]]; }; then
        ok "VS Code ${have_ver:-} already installed and current."
    elif [[ -z "$vsarch" || -z "$url" ]]; then
        warn "Could not reach Microsoft's VS Code download service."
        have code || note "VS Code was not installed. Get the .deb from https://code.visualstudio.com/download and: sudo apt install ./code_*.deb"
    else
        tmp="$(mktemp --suffix=.deb)"
        echo "code code/add-microsoft-repo boolean true" | sudo debconf-set-selections
        if curl -fsSL --retry 3 "$url" -o "$tmp" \
           && sha_ok "$tmp" "$sha" "VS Code" \
           && sudo env "${APT_ENV[@]}" apt-get install -y "$tmp" >/dev/null; then
            if [[ -n "$have_ver" ]]; then ok "VS Code updated ${have_ver} -> ${new_ver}"
            else ok "VS Code ${new_ver} installed"; fi
        else
            warn "Could not install VS Code."
            have code || note "VS Code was not installed. Get the .deb from https://code.visualstudio.com/download and: sudo apt install ./code_*.deb"
        fi
        rm -f "$tmp"
    fi

    local vs_src
    for vs_src in /etc/apt/sources.list.d/vscode.sources /etc/apt/sources.list.d/vscode.list; do
        [[ -f "$vs_src" ]] || continue
        if sudo apt-get update -o Dir::Etc::sourcelist="$vs_src" -o Dir::Etc::sourceparts=- \
                -o APT::Get::List-Cleanup=0 -o APT::Update::Error-Mode=any >/dev/null 2>&1; then
            ok "Microsoft's apt repository verifies - VS Code updates with the system"
        else
            sudo rm -f "$vs_src"
            echo "code code/add-microsoft-repo boolean false" | sudo debconf-set-selections
            warn "Removed Microsoft's VS Code apt repository: this release's apt cannot verify its signature."
            note "VS Code's apt repository was removed because Ubuntu's apt rejects Microsoft's signing key (SHA-1, refused since 2026-02-01); left in place it makes every 'apt update' fail. To update VS Code, re-run this script."
        fi
    done

    if have obsidian; then
        ok "Obsidian already installed."
    elif [[ "$arch" != "amd64" ]]; then
        warn "Obsidian publishes its .deb for amd64 only; skipped on ${arch}."
        note "Obsidian was skipped (no ${arch} .deb). Its AppImage is at https://obsidian.md/download"
    else
        json="$(curl -fsSL https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest 2>/dev/null || true)"
        url="$(jq -r '[.assets[] | select(.name | test("_amd64\\.deb$"))][0].browser_download_url // empty' <<<"$json" 2>/dev/null || true)"
        sha="$(jq -r '[.assets[] | select(.name | test("_amd64\\.deb$"))][0].digest // empty' <<<"$json" 2>/dev/null || true)"
        sha="${sha#sha256:}"
        tmp="$(mktemp --suffix=.deb)"
        if [[ -n "$url" ]] && curl -fsSL --retry 3 "$url" -o "$tmp" \
           && sha_ok "$tmp" "$sha" "Obsidian" \
           && sudo env "${APT_ENV[@]}" apt-get install -y "$tmp" >/dev/null; then
            ok "Obsidian installed"
            note "Obsidian updates itself in-app. Now and then it asks for a newer installer: re-run this script, or install the latest .deb from obsidian.md."
        else
            warn "Could not install Obsidian."
            note "Obsidian was not installed. Get the .deb from https://obsidian.md/download and: sudo apt install ./obsidian_*.deb"
        fi
        rm -f "$tmp"
    fi
}

# ============================================================================
#  3. GPU
# ============================================================================
#  Intel (Arc, incl. the Arc Pro 140T in Core Ultra H) and AMD use Mesa, which
#  Hyprland supports out of the box: only a video-decode driver is added.
#  NVIDIA needs the proprietary driver, kernel modesetting and, when it is the
#  only GPU, a few environment variables. On a hybrid laptop Hyprland renders
#  on the integrated GPU (better battery, no visible difference) and the
#  NVIDIA card still runs games and offloaded apps.
#
#  Every display port is wired to one GPU. A screen on the other GPU's port
#  gets each frame copied across, and NVIDIA's driver does that copy slowly:
#  one CPU core pinned at 100% by Hyprland is the symptom. gpu.conf explains
#  how to pick the render GPU; the udev rule below gives the two GPUs fixed
#  names to pick them by, since card1/card2 can swap between boots.
GPU_ENV=()
HAS_NVIDIA=0
IGPU_PCI=""
DGPU_PCI=""
setup_gpu() {
    step "Detecting graphics"
    local gpus has_intel=0 has_amd=0 has_nvidia=0 count=0
    gpus="$(lspci -D -nn 2>/dev/null | grep -Ei 'vga|3d controller|display controller' || true)"
    if [[ -z "$gpus" ]]; then
        warn "lspci found no GPU (is pciutils installed?). Skipping GPU setup."
        return 0
    fi
    while IFS= read -r line; do
        info "${line#*: }"
        count=$((count + 1))
        grep -qi 'intel'          <<<"$line" && has_intel=1
        grep -qiE 'advanced micro devices|\[amd|radeon' <<<"$line" && has_amd=1
        if grep -qi 'nvidia' <<<"$line"; then
            has_nvidia=1; DGPU_PCI="${DGPU_PCI:-${line%% *}}"
        else
            IGPU_PCI="${IGPU_PCI:-${line%% *}}"
        fi
    done <<<"$gpus"

    if [[ $has_intel -eq 1 ]]; then
        apt_install "intel video" intel-media-va-driver vainfo
        ok "Intel: Mesa drives it — nothing else needed."
    fi
    [[ $has_amd -eq 1 ]] && apt_install "amd video" mesa-va-drivers vainfo

    [[ $has_nvidia -eq 1 ]] || return 0
    HAS_NVIDIA=1

    if ! have nvidia-smi && ! lsmod 2>/dev/null | grep -q '^nvidia'; then
        warn "NVIDIA GPU found but no NVIDIA driver is loaded."
        if have ubuntu-drivers && ask "Install Ubuntu's recommended NVIDIA driver (ubuntu-drivers install)?" "Y"; then
            sudo ubuntu-drivers install && ok "Driver installed — it loads after the reboot."
        else
            note "No NVIDIA driver installed. Hyprland will run on the other GPU; to add it later: sudo ubuntu-drivers install"
        fi
    fi

    # These parameter files are readable by root only, so read them with sudo.
    # modeset: Hyprland needs it. fbdev: the text consoles and boot screens on
    # screens NVIDIA drives (all of them once Hybrid Graphics is off in the
    # BIOS) stay blank or low-res without it.
    local modeset fbdev
    modeset="$(sudo cat /sys/module/nvidia_drm/parameters/modeset 2>/dev/null || echo "?")"
    fbdev="$(sudo cat /sys/module/nvidia_drm/parameters/fbdev 2>/dev/null || echo "?")"
    if [[ "$modeset" == "?" ]]; then
        info "nvidia_drm not loaded yet; modeset/fbdev checked on the next run."
    elif [[ "$modeset" == "N" || "$fbdev" == "N" ]]; then
        warn "nvidia_drm: modeset=${modeset} fbdev=${fbdev}; Hyprland needs modeset, consoles need fbdev."
        if ask "Enable both (writes /etc/modprobe.d/rice-nvidia-drm.conf, rebuilds initramfs)?" "Y"; then
            echo "options nvidia_drm modeset=1 fbdev=1" | sudo tee /etc/modprobe.d/rice-nvidia-drm.conf >/dev/null
            sudo update-initramfs -u && ok "modeset and fbdev enabled — take effect after reboot."
        fi
    else
        ok "nvidia_drm: modeset and fbdev on."
    fi

    # Without these the screen can stay frozen after sleep: the driver needs
    # them to save video memory before suspend and restore it on wake.
    # Ubuntu's driver packages normally enable them; check anyway.
    local s
    for s in nvidia-suspend nvidia-resume nvidia-hibernate; do
        systemctl cat "$s.service" >/dev/null 2>&1 || continue
        if [[ "$(systemctl is-enabled "$s.service" 2>/dev/null || true)" != "enabled" ]]; then
            sudo systemctl enable "$s.service" >/dev/null 2>&1 \
                && ok "Enabled $s.service" || warn "Could not enable $s.service"
        fi
    done
    if grep -q 'PreserveVideoMemoryAllocations: 0' /proc/driver/nvidia/params 2>/dev/null; then
        warn "NVIDIA does not keep video memory across sleep; screens may freeze on wake."
        note "NVIDIA: add 'options nvidia NVreg_PreserveVideoMemoryAllocations=1' to /etc/modprobe.d/, run 'sudo update-initramfs -u' and reboot, so the desktop survives sleep."
    fi

    if [[ $count -eq 1 ]]; then
        GPU_ENV+=("LIBVA_DRIVER_NAME,nvidia" "__GLX_VENDOR_LIBRARY_NAME,nvidia" "NVD_BACKEND,direct")
        apt_install "nvidia video" nvidia-vaapi-driver
        ok "NVIDIA is the only GPU — Hyprland's NVIDIA variables will be set."
    elif nvidia_drives_panel; then
        # Hybrid Graphics off in the BIOS (Dell and others): NVIDIA drives
        # every screen, but the integrated GPU is still listed, with no
        # outputs. Left to choose, Hyprland picks it and fails to start, so
        # name NVIDIA first. The integrated GPU stays in the list so the
        # laptop screen still lights (via a copy) if Hybrid Graphics goes back on.
        name_gpus
        GPU_ENV+=("AQ_DRM_DEVICES,/dev/dri/dgpu:/dev/dri/igpu"
                  "LIBVA_DRIVER_NAME,nvidia" "__GLX_VENDOR_LIBRARY_NAME,nvidia" "NVD_BACKEND,direct")
        apt_install "nvidia video" nvidia-vaapi-driver
        ok "NVIDIA drives the laptop screen (Hybrid Graphics off) — Hyprland renders on NVIDIA."
        note "Hybrid Graphics is off, so gpu.conf makes Hyprland render on NVIDIA. If you turn it back on, re-run this script: until then every frame for the laptop screen is copied across from NVIDIA, which costs CPU."
    else
        ok "Hybrid graphics — Hyprland renders on the integrated GPU (see ~/.config/hypr/gpu.conf)."
        name_gpus
        # Dell (and some other) firmware can wire every port to NVIDIA, so
        # nothing is ever copied between GPUs. Worth it on a machine that
        # lives on the charger; costs battery otherwise.
        if compgen -G "/sys/class/firmware-attributes/*/attributes/HybridGraphics" >/dev/null; then
            note "Always on the charger? This firmware has a 'Hybrid Graphics' setting. Turning it off in the BIOS wires every port to NVIDIA, so frames are not copied between GPUs (the usual cause of Hyprland pinning a CPU core). Battery life drops. The integrated GPU still shows up with no screens, so Hyprland must be told to render on NVIDIA: re-run this script after the change, before logging in to Hyprland (do it from GNOME or a text console, Ctrl+Alt+F3)."
        fi
    fi
}

# True when the laptop panel is lit by the NVIDIA card: the NVIDIA card has
# an eDP connector even in hybrid mode, so look at which one is connected.
nvidia_drives_panel() {
    local c
    [[ -n "$DGPU_PCI" ]] || return 1
    for c in /sys/class/drm/card*-eDP-*; do
        [[ -e "$c/status" ]] || continue
        [[ "$(cat "$c/status" 2>/dev/null)" == "connected" ]] || continue
        [[ "$(basename "$(readlink -f "$c/device/device")")" == "$DGPU_PCI" ]] && return 0
    done
    return 1
}

# Fixed names for the two GPUs: /dev/dri/igpu and /dev/dri/dgpu. Hyprland's
# AQ_DRM_DEVICES splits on ':', so the /dev/dri/by-path names (which contain
# colons) cannot be used there, and cardN numbers are not stable.
name_gpus() {
    [[ -n "$IGPU_PCI" && -n "$DGPU_PCI" ]] || return 0
    local rule=/etc/udev/rules.d/61-rice-gpu-names.rules tmp
    tmp="$(mktemp)"
    cat >"$tmp" <<RULES
# Written by install-hyprland-rice.sh: stable names for AQ_DRM_DEVICES.
KERNEL=="card*", SUBSYSTEM=="drm", KERNELS=="${IGPU_PCI}", SYMLINK+="dri/igpu"
KERNEL=="card*", SUBSYSTEM=="drm", KERNELS=="${DGPU_PCI}", SYMLINK+="dri/dgpu"
RULES
    if cmp -s "$tmp" "$rule" 2>/dev/null; then
        info "unchanged: $rule"
    else
        sudo install -m 644 "$tmp" "$rule"
        sudo udevadm control --reload 2>/dev/null || true
        sudo udevadm trigger --subsystem-match=drm 2>/dev/null || true
        ok "GPU names: /dev/dri/igpu (${IGPU_PCI}), /dev/dri/dgpu (${DGPU_PCI})"
    fi
    rm -f "$tmp"
}

# ============================================================================
#  4. NERD FONT
# ============================================================================
NERD_FONT="JetBrainsMono Nerd Font"
setup_font() {
    step "Nerd Font"
    if grep -qi "JetBrainsMono Nerd Font" <<<"$(fc-list : family 2>/dev/null || true)"; then
        ok "JetBrainsMono Nerd Font already installed."
        return 0
    fi
    if [[ $ALLOW_FONT_DOWNLOAD -eq 0 ]]; then
        warn "No Nerd Font, and downloads are off. Bar icons will show as boxes."
        note "Install a Nerd Font and name it 'JetBrainsMono Nerd Font', or edit the configs."
        return 0
    fi
    local dir="$HOME/.local/share/fonts/JetBrainsMonoNerd" tmp
    tmp="$(mktemp -d)"
    info "Downloading JetBrainsMono Nerd Font from the nerd-fonts releases…"
    if curl -fsSL --retry 3 -o "$tmp/f.tar.xz" \
         https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz \
       && mkdir -p "$dir" && tar -xJf "$tmp/f.tar.xz" -C "$dir"; then
        fc-cache -f "$dir" >/dev/null 2>&1 || true
        ok "Installed to ${dir/#$HOME/\~}"
    else
        warn "Download failed. Icons will be boxes until a Nerd Font is installed."
        note "Get JetBrainsMono from https://github.com/ryanoasis/nerd-fonts/releases and re-run."
    fi
    rm -rf "$tmp"
}

# ============================================================================
#  5. CONFIGS
# ============================================================================
CURSOR_THEME="Bibata-Modern-Ice"
HYPRBARS_SO=""
# Keyboard layout: the one the Ubuntu installer recorded, so a UK keyboard
# stays UK in Hyprland. user.conf can still override it.
KB_LAYOUT="$(sed -n 's/^XKBLAYOUT="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/default/keyboard 2>/dev/null || true)"
KB_VARIANT="$(sed -n 's/^XKBVARIANT="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/default/keyboard 2>/dev/null || true)"
if [[ -z "$KB_LAYOUT" ]] && have localectl; then
    KB_LAYOUT="$(localectl status 2>/dev/null | sed -n 's/.*X11 Layout: *//p' || true)"
fi
KB_LAYOUT="${KB_LAYOUT:-gb}"

# The laptop's built-in screen (eDP-1 on most laptops), as Hyprland names it.
# Hybrid-graphics laptops list an eDP connector on each GPU; the connected one
# is the panel. Empty on a desktop.
LAPTOP_PANEL=""
for _c in /sys/class/drm/card*-eDP-*; do
    [[ -e "$_c" ]] || continue
    if [[ -z "$LAPTOP_PANEL" || "$(cat "$_c/status" 2>/dev/null || true)" == "connected" ]]; then
        LAPTOP_PANEL="${_c##*/}"; LAPTOP_PANEL="${LAPTOP_PANEL#card*-}"
    fi
done
unset _c

write_configs() {
    local multiarch
    multiarch="$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || echo x86_64-linux-gnu)"
    HYPRBARS_SO="/usr/lib/${multiarch}/hyprland/plugins/libhyprbars.so"
    [[ -d /usr/share/icons/$CURSOR_THEME ]] || [[ ! -d /usr/share/icons ]] \
        || CURSOR_THEME="$(ls /usr/share/icons | grep -m1 -E '^Bibata' || echo Adwaita)"

    write_hyprland
    write_hypr_extras
    write_waybar
    write_rofi
    write_swaync
    write_wlogout
    write_kitty
    write_shell
    write_helpers
    seed_wallpapers
}

# --- Hyprland ---------------------------------------------------------------
write_hyprland() {
    step "Hyprland"

    # GPU environment: regenerated every run from what was detected.
    {
        echo "# Written by install-hyprland-rice.sh from the GPUs it found."
        echo "# Regenerated on every run - put your own settings in user.conf."
        if [[ ${#GPU_ENV[@]} -gt 0 ]]; then
            local e; for e in "${GPU_ENV[@]}"; do echo "env = $e"; done
        elif [[ $HAS_NVIDIA -eq 0 ]]; then
            echo "# Nothing needed for this hardware."
        fi
        if [[ $HAS_NVIDIA -eq 1 ]]; then
            # With NVIDIA in the mix (on hybrid laptops it usually drives the
            # USB-C/Thunderbolt outputs), hardware cursors leave a frozen copy
            # of the pointer behind when a monitor is plugged in. Hyprland's
            # default (2) only falls back to software cursors when tearing.
            echo "cursor {"
            echo "    no_hardware_cursors = 1"
            echo "}"
        fi
        if [[ -n "$IGPU_PCI" && -n "$DGPU_PCI" ]]; then
            echo "#"
            echo "# Hybrid graphics. Each port is wired to one GPU, and a screen on the"
            echo "# GPU Hyprland does not render on has every frame copied across to it."
            echo "# That copy is slow with NVIDIA: Hyprland pinning one CPU core is the sign."
            echo "# See which GPU owns each screen:"
            echo "#   for c in /sys/class/drm/card*-*; do echo \"\$c \$(cat \$c/status)\"; done"
            echo "#   ls -l /dev/dri/igpu /dev/dri/dgpu"
            echo "#"
            echo "# The first GPU listed renders. Pick the one most of your pixels are on, in"
            echo "# user.conf, then log out and in (it is only read at startup):"
            echo "#   env = AQ_DRM_DEVICES,/dev/dri/dgpu:/dev/dri/igpu   # most screens on NVIDIA ports"
            echo "#   env = AQ_DRM_DEVICES,/dev/dri/igpu:/dev/dri/dgpu   # most on the integrated GPU"
            echo "# A fixed choice is wrong whenever the screens move ports. Turning Hybrid"
            echo "# Graphics off in the BIOS (where offered) wires every port to NVIDIA, but"
            echo "# the integrated GPU still shows up with no screens and Hyprland will not"
            echo "# start on it: re-run the installer after switching, either way, from"
            echo "# GNOME or a text console (Ctrl+Alt+F3)."
        fi
    } | write_cfg "$HOME/.config/hypr/gpu.conf"

    # nwg-displays owns these two; Hyprland refuses to start if a sourced
    # file is missing, so make sure they exist (empty) until it writes them.
    local f
    for f in monitors.conf workspaces.conf; do
        [[ -f "$HOME/.config/hypr/$f" ]] || printf '# Written by nwg-displays.\n' | write_cfg "$HOME/.config/hypr/$f"
    done

    # Yours. Created once, never overwritten.
    if [[ ! -f "$HOME/.config/hypr/user.conf" ]]; then
        cat <<'USERCONF' | write_cfg "$HOME/.config/hypr/user.conf"
# Your own Hyprland settings. Sourced last, so anything here wins, and the
# installer never touches this file. Examples:
#
# monitor = eDP-1, 2880x1800@120, 0x0, 1.6
# input { kb_layout = gb }
# bind = SUPER, B, exec, firefox
USERCONF
    fi
    # Super+1-9, Super+B and kanshi used to be set up in user.conf by hand;
    # they're in hyprland.conf now. A second "exec-once = kanshi" would start
    # two copies fighting over the layout.
    if grep -qE '^[[:space:]]*exec(-once)?[[:space:]]*=.*(kanshi|rice-kanshi)' "$HOME/.config/hypr/user.conf" 2>/dev/null; then
        note "~/.config/hypr/user.conf also starts kanshi, and hyprland.conf now does too. Delete the kanshi lines from user.conf (and any Super+1-9 / Super+B / Super+/ binds there: hyprland.conf has them now)."
    fi

    # kanshi: one profile per desk, written once and then yours (like user.conf).
    # Screens differ per desk, so only the laptop-alone profile is filled in.
    if [[ ! -f "$HOME/.config/hypr/kanshi.conf" ]]; then
        cat <<'KANSHI' | write_cfg "$HOME/.config/hypr/kanshi.conf"
# kanshi: one profile per desk. kanshi picks the profile whose screens are all
# plugged in and applies it, again on every plug/unplug. Screens are matched by
# description (hyprctl monitors shows it), so port names don't matter - a dock
# that hands a screen a new port name each time is fine.
# Positions are in logical pixels (after scaling). Keep the laptop screen on
# in every profile: with no screen left, Electron apps and Firefox crash.
#
# Waybar loses its bars when monitors are rearranged, so every profile ends
# with after-layout.sh: it restarts Waybar (one bar, however many restarts
# overlap) and restarts hyprpaper if a screen came back without its wallpaper.
#
# A set of screens with no profile here is left to Hyprland (monitors.conf,
# which nwg-displays writes). To make a profile: arrange the screens in
# nwg-displays, read "hyprctl monitors" (description, mode, position, scale),
# copy them into a profile like the example, then: pkill -HUP -x kanshi
# The installer writes this file once and never touches it again.

# Laptop on its own.
profile laptop {
    output @@PANEL@@ enable
    exec ~/.config/hypr/scripts/after-layout.sh
}

# Example desk: two 4K screens side by side (scaled 1.5x = 2560x1440 each),
# laptop centred under the left one. Descriptions come from hyprctl monitors.
#profile desk {
#    output "Dell Inc. DELL S2721QSA XXXXXXX" mode 3840x2160 position 0,0 scale 1.5
#    output "Dell Inc. DELL S2721QSA YYYYYYY" mode 3840x2160 position 2560,0 scale 1.5
#    output @@PANEL@@ position 320,1440 scale 1
#    exec ~/.config/hypr/scripts/after-layout.sh
#}
KANSHI
    fi

    local plugin_line="# hyprbars not installed - windows have no title bars"
    [[ -f "$HYPRBARS_SO" ]] && plugin_line="plugin = ${HYPRBARS_SO}"
    [[ -f "$HYPRBARS_SO" ]] || warn "hyprbars plugin missing — no title bars. Install: sudo apt install hyprland-plugin-hyprbars"

    local float_rule="# Tiling by default. Re-run with --float to make every window float."
    [[ $FLOAT_DEFAULT -eq 1 ]] && float_rule="windowrule = float on, match:class .*"

    {
        cat <<'HYPRHEAD'
# ===========================================================================
#  Hyprland - Catppuccin Mocha rice (Hyprland 0.53 syntax)
#  Written by install-hyprland-rice.sh. Re-running it replaces this file
#  (with a backup); put your own changes in user.conf instead.
# ===========================================================================

monitor = , preferred, auto, auto
# Written by nwg-displays (arrange monitors by dragging them). Sourced after
# the line above, so whatever you set there wins.
source = ~/.config/hypr/monitors.conf
source = ~/.config/hypr/workspaces.conf

source = ~/.config/hypr/gpu.conf

$terminal    = kitty
$fileManager = nautilus
$menu        = rofi -show drun
$scripts     = ~/.config/hypr/scripts

# --- Environment -------------------------------------------------------------
env = XCURSOR_THEME,@@CURSOR@@
env = XCURSOR_SIZE,24
env = HYPRCURSOR_SIZE,24
env = QT_QPA_PLATFORMTHEME,qt6ct
env = QT_WAYLAND_DISABLE_WINDOWDECORATION,1
env = ELECTRON_OZONE_PLATFORM_HINT,auto
# Java GUIs (Ghidra, jadx, Burp) open as blank grey windows without this.
env = _JAVA_AWT_WM_NONREPARENTING,1
# Where launchers look for apps. Snaps (Firefox on Ubuntu is one) and flatpaks
# keep theirs outside /usr/share, and a zsh login started by SDDM never adds
# them, so without this they vanish from the app menu.
env = XDG_DATA_DIRS,@@HOME@@/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:/usr/local/share:/usr/share:/var/lib/snapd/desktop

HYPRHEAD
        echo "# --- Title bars (hyprbars) ---------------------------------------------------"
        echo "$plugin_line"
        cat <<'HYPRBODY'

# --- Autostart ---------------------------------------------------------------
# Hand the session details to systemd/D-Bus first. GNOME does this itself;
# without XDG_SESSION_CLASS the file indexer (localsearch) never starts, and
# Nautilus, file dialogs and "Show in folder" hang until they time out.
exec-once = dbus-update-activation-environment --systemd XDG_SESSION_CLASS XDG_SESSION_TYPE XDG_SESSION_DESKTOP XDG_SESSION_ID
exec-once = systemctl --user start hyprpolkitagent
exec-once = waybar
exec-once = swaync
exec-once = hyprpaper
exec-once = hypridle
exec-once = nm-applet --indicator
exec-once = blueman-applet
exec-once = $scripts/clipboard.sh --restart
exec-once = hyprctl setcursor @@CURSOR@@ 24
# Monitor layouts per desk: kanshi applies the profile in kanshi.conf whose
# screens are all plugged in, on every plug/unplug. It runs as a user service
# (rice-kanshi.service): restarted if it exits, messages in
# journalctl --user -u rice-kanshi. Reloading Hyprland resets the layout, so
# kanshi re-applies it after each reload (SIGHUP).
# kanshi restarts Waybar after each layout change, so the bar (and every app
# opened from it or the dock) gets the user manager's environment, not
# Hyprland's. The "env =" variables above are handed over first, or Java apps
# opened from the bar come up grey and Electron ones run under XWayland.
# If you add an "env =" line of your own that apps need, add its name here.
exec-once = dbus-update-activation-environment --systemd XCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_SIZE QT_QPA_PLATFORMTHEME QT_WAYLAND_DISABLE_WINDOWDECORATION ELECTRON_OZONE_PLATFORM_HINT _JAVA_AWT_WM_NONREPARENTING XDG_DATA_DIRS XDG_CURRENT_DESKTOP; systemctl --user import-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE && systemctl --user restart rice-kanshi.service
exec = sleep 1; systemctl --user reload rice-kanshi.service

# --- Look --------------------------------------------------------------------
general {
    gaps_in  = 6
    gaps_out = 14
    border_size = 3
    # Mauve -> blue -> teal, slowly rotating (see borderangle below).
    col.active_border   = rgba(cba6f7ff) rgba(89b4faff) rgba(94e2d5ff) 45deg
    col.inactive_border = rgba(45475aaa)
    layout = dwindle

    # Mouse: drag any window edge to resize - no modifier key needed.
    resize_on_border = true
    extend_border_grab_area = 15
    hover_icon_on_border = true
    allow_tearing = false
}

decoration {
    rounding = 14
    rounding_power = 2.5
    active_opacity   = 1.0
    inactive_opacity = 0.92
    dim_inactive = true
    dim_strength = 0.06

    shadow {
        enabled = true
        range = 24
        render_power = 3
        offset = 0 6
        color = rgba(11111bcc)
        color_inactive = rgba(11111b88)
    }

    # Frosted glass behind translucent windows, the bar and the panels.
    blur {
        enabled = true
        size = 8
        passes = 3
        noise = 0.015
        contrast = 1.0
        brightness = 0.9
        vibrancy = 0.25
        vibrancy_darkness = 0.2
        popups = true
        new_optimizations = true
        xray = false
    }
}

animations {
    enabled = true

    bezier = overshot,    0.05, 0.9, 0.1, 1.08
    bezier = smoothOut,   0.36, 0,   0.66, -0.56
    bezier = smoothIn,    0.25, 1,   0.5,  1
    bezier = easeOutQuint, 0.23, 1,  0.32, 1
    bezier = linear,      0,    0,   1,    1

    animation = windowsIn,   1, 5,  overshot, popin 80%
    animation = windowsOut,  1, 4,  smoothOut, popin 80%
    animation = windowsMove, 1, 5,  easeOutQuint
    animation = border,      1, 10, default
    animation = borderangle, 1, 80, linear, loop
    animation = fade,        1, 6,  smoothIn
    animation = fadeDim,     1, 6,  smoothIn
    animation = layersIn,    1, 4,  easeOutQuint, slide
    animation = layersOut,   1, 3,  smoothOut, fade
    animation = workspaces,  1, 6,  easeOutQuint, slidefade 20%
    animation = specialWorkspace, 1, 5, easeOutQuint, slidevert
}

dwindle {
    pseudotile = true
    preserve_split = true
}

# Hyprland 0.53.3 (Ubuntu 26.04) can crash in its colour-management code when
# an app asks for a screen's colour description. Off: SDR screens don't need it.
render {
    cm_enabled = false
}

misc {
    disable_hyprland_logo = true
    force_default_wallpaper = 0
    vfr = true
    mouse_move_enables_dpms = true
    key_press_enables_dpms = true
    animate_manual_resizes = true
    animate_mouse_windowdragging = true
}

# --- Input -------------------------------------------------------------------
input {
    kb_layout = @@KB_LAYOUT@@
    kb_variant = @@KB_VARIANT@@
    follow_mouse = 1
    sensitivity = 0
    touchpad {
        natural_scroll = true
        tap-to-click = true
        disable_while_typing = true
    }
}

# Touchpad: three fingers sideways switches workspace, four up opens apps.
gesture = 3, horizontal, workspace
gesture = 4, up, dispatcher, exec, rofi -show drun

# --- Title bars ----------------------------------------------------------------
# Drag the bar to move a window, double-click it to maximise. Buttons from the
# right: close, maximise, float/tile.
plugin {
    hyprbars {
        enabled = true
        bar_height = 26
        bar_color = rgba(181825e6)
        col.text = rgba(cdd6f4ff)
        bar_text_font = @@FONT@@
        bar_text_size = 10
        bar_text_align = center
        bar_buttons_alignment = right
        bar_part_of_window = true
        bar_precedence_over_border = true
        bar_blur = true
        bar_padding = 10
        bar_button_padding = 8
        icon_on_hover = true
        inactive_button_color = rgba(45475aff)
        on_double_click = hyprctl dispatch fullscreen 1

        hyprbars-button = rgba(f38ba8ff), 14, \uf00d, hyprctl dispatch killactive, rgba(11111bff)
        hyprbars-button = rgba(a6e3a1ff), 14, \uf2d0, hyprctl dispatch fullscreen 1, rgba(11111bff)
        hyprbars-button = rgba(f9e2afff), 14, \uf2d2, hyprctl dispatch togglefloating, rgba(11111bff)
    }
}

# --- Window rules ---------------------------------------------------------------
windowrule {
    name = suppress-maximize-events
    match:class = .*
    suppress_event = maximize
}

windowrule {
    name = fix-xwayland-drags
    match:class = ^$
    match:title = ^$
    match:xwayland = true
    match:float = true
    match:fullscreen = false
    match:pin = false
    no_focus = true
}

# Small utility windows float, centred, at a sensible size.
windowrule {
    name = float-utilities
    match:class = ^(org\.pulseaudio\.pavucontrol|nm-connection-editor|\.?blueman-manager(-wrapped)?|nwg-look|qt6ct|org\.gnome\.Calculator|swappy)$
    float = on
    size = 900 600
    center = on
}

windowrule {
    name = float-dialogs
    match:title = ^(Open File|Save File|Open Folder|Save As|File Upload|Choose Files)(.*)$
    float = on
    center = on
}

windowrule = opacity 0.97 0.92, match:class ^(org\.gnome\.Nautilus)$

# Ghidra's windows ask to float, and floating windows always sit above tiled
# ones, so Alt+Tab could focus a window but never bring it in front. Tile the
# main windows; its dialogs share the class but not these titles, and still
# float.
windowrule {
    name = tile-ghidra
    match:class = ^ghidra-Ghidra$
    match:title = ^(Ghidra:|CodeBrowser|Debugger|Emulator|Version Tracking|Function Graph).*$
    tile = on
}

HYPRBODY
        echo "$float_rule"
        cat <<'HYPRTAIL'

# --- Layer rules: blur behind the bar and panels ---------------------------------
layerrule = blur on, match:namespace waybar
layerrule = ignore_alpha 0.2, match:namespace waybar
layerrule = blur on, match:namespace rofi
layerrule = ignore_alpha 0.2, match:namespace rofi
layerrule = blur on, match:namespace swaync-control-center
layerrule = ignore_alpha 0.2, match:namespace swaync-control-center
layerrule = blur on, match:namespace swaync-notification-window
layerrule = ignore_alpha 0.2, match:namespace swaync-notification-window
layerrule = blur on, match:namespace logout_dialog

# --- Keys (every one of these also has a mouse route - see README) -------------
$mod = SUPER

bind = $mod, Return, exec, $terminal
bind = $mod, Space,  exec, $menu
bind = $mod, E,      exec, $fileManager
bind = $mod, Q,      killactive,
bind = $mod, F,      fullscreen, 1
bind = $mod SHIFT, F, fullscreen, 0
bind = $mod, T,      togglefloating,
bind = $mod, P,      pseudo,
bind = $mod, J,      togglesplit,
bind = $mod, V,      exec, $scripts/clipboard.sh
bind = $mod, N,      exec, swaync-client -t -sw
bind = $mod, X,      exec, $scripts/powermenu.sh
bind = $mod, L,      exec, loginctl lock-session
bind = $mod SHIFT, C, exec, hyprpicker -a
bind = , Print,      exec, $scripts/screenshot.sh area
bind = SHIFT, Print, exec, $scripts/screenshot.sh screen
bind = $mod SHIFT, E, exit,

# Super+/ lists every shortcut (read live from Hyprland); pick one to run it.
bind = $mod, slash, exec, $scripts/keybinds.sh
# Web browser: whichever is the default, so this follows a change of browser.
bind = $mod, B, exec, gtk-launch "$(xdg-settings get default-web-browser)"

# Switching windows. Alt+Tab steps through this workspace's windows and raises
# each one (Shift goes backwards); Super+Tab flips between the last two;
# Super+W is a clickable list of every window. Or click it in the dock.
bind = ALT, Tab, cyclenext,
bind = ALT, Tab, alterzorder, top
bind = ALT SHIFT, Tab, cyclenext, prev
bind = ALT SHIFT, Tab, alterzorder, top
bind = $mod, Tab, focuscurrentorlast,
bind = $mod, W, exec, rofi -show window

# Bars gone or frozen? Super+Shift+B restarts Waybar (top bar and dock).
bind = $mod SHIFT, B, exec, $scripts/restart-waybar.sh
# A screen stuck on an old picture after the dock reconnects? Super+Shift+R
# turns the screens off and on, and kanshi re-applies the layout.
bind = $mod SHIFT, R, exec, $scripts/redraw-screens.sh

bind = $mod, left,  movefocus, l
bind = $mod, right, movefocus, r
bind = $mod, up,    movefocus, u
bind = $mod, down,  movefocus, d
bind = $mod SHIFT, left,  movewindow, l
bind = $mod SHIFT, right, movewindow, r
bind = $mod SHIFT, up,    movewindow, u
bind = $mod SHIFT, down,  movewindow, d

# Workspaces open on the screen you're on. Plain "workspace N" jumps to
# whichever monitor first opened N (and warps the cursor there); this brings
# N to the current screen instead, swapping if another screen is showing it.
bind = $mod, 1, focusworkspaceoncurrentmonitor, 1
bind = $mod, 2, focusworkspaceoncurrentmonitor, 2
bind = $mod, 3, focusworkspaceoncurrentmonitor, 3
bind = $mod, 4, focusworkspaceoncurrentmonitor, 4
bind = $mod, 5, focusworkspaceoncurrentmonitor, 5
bind = $mod, 6, focusworkspaceoncurrentmonitor, 6
bind = $mod, 7, focusworkspaceoncurrentmonitor, 7
bind = $mod, 8, focusworkspaceoncurrentmonitor, 8
bind = $mod, 9, focusworkspaceoncurrentmonitor, 9
bind = $mod SHIFT, 1, movetoworkspace, 1
bind = $mod SHIFT, 2, movetoworkspace, 2
bind = $mod SHIFT, 3, movetoworkspace, 3
bind = $mod SHIFT, 4, movetoworkspace, 4
bind = $mod SHIFT, 5, movetoworkspace, 5
bind = $mod SHIFT, 6, movetoworkspace, 6
bind = $mod SHIFT, 7, movetoworkspace, 7
bind = $mod SHIFT, 8, movetoworkspace, 8
bind = $mod SHIFT, 9, movetoworkspace, 9

bind = $mod, S, togglespecialworkspace, scratch
bind = $mod SHIFT, S, movetoworkspace, special:scratch

# Mouse: Super + wheel steps through this screen's workspaces, Super + drag
# moves / resizes, Super + middle-click closes the window under the pointer.
bind  = $mod, mouse_down, workspace, m+1
bind  = $mod, mouse_up,   workspace, m-1
bindm = $mod, mouse:272,  movewindow
bindm = $mod, mouse:273,  resizewindow
bind  = $mod, mouse:274,  killactive,

bindel = , XF86AudioRaiseVolume,  exec, wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+
bindel = , XF86AudioLowerVolume,  exec, wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-
bindel = , XF86AudioMute,         exec, wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
bindel = , XF86AudioMicMute,      exec, wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle
bindel = , XF86MonBrightnessUp,   exec, brightnessctl -e4 -n2 set 5%+
bindel = , XF86MonBrightnessDown, exec, brightnessctl -e4 -n2 set 5%-
bindl  = , XF86AudioNext,  exec, playerctl next
bindl  = , XF86AudioPrev,  exec, playerctl previous
bindl  = , XF86AudioPlay,  exec, playerctl play-pause
bindl  = , XF86AudioPause, exec, playerctl play-pause

# --- Yours ---------------------------------------------------------------------
source = ~/.config/hypr/user.conf
HYPRTAIL
    } | write_cfg "$HOME/.config/hypr/hyprland.conf"
}

# --- hyprpaper, hyprlock, hypridle --------------------------------------------
write_hypr_extras() {
    # GNOME Settings marks itself OnlyShowIn=GNOME, so the app menu hides it
    # here, and it refuses to open unless it thinks it is in GNOME. This entry
    # shows only in Hyprland and tells it that it is.
    if have gnome-control-center; then
        cat <<'SETTINGS' | write_cfg "$HOME/.local/share/applications/rice-gnome-settings.desktop"
[Desktop Entry]
Type=Application
Name=Settings
Comment=Wi-Fi, Bluetooth, sound, displays, users and more
Exec=env XDG_CURRENT_DESKTOP=GNOME gnome-control-center
Icon=org.gnome.Settings
Categories=Settings;
OnlyShowIn=Hyprland;
SETTINGS
    fi

    cat <<'PAPER' | write_cfg "$HOME/.config/hypr/hyprpaper.conf"
# Rotates through ~/Pictures/Wallpapers every 15 minutes.
# Drop images in there; one file instead of the folder pins a single wallpaper.
splash = false

wallpaper {
    monitor =
    path = @@HOME@@/Pictures/Wallpapers
    fit_mode = cover
    timeout = 900
}
PAPER

    cat <<'LOCK' | write_cfg "$HOME/.config/hypr/hyprlock.conf"
# Catppuccin Mocha lock screen: your blurred desktop, a big clock, and a
# gradient password field.
$font = @@FONT@@

general {
    hide_cursor = false
}

animations {
    enabled = true
    bezier = linear, 1, 1, 0, 0
    animation = fadeIn, 1, 5, linear
    animation = fadeOut, 1, 5, linear
    animation = inputFieldDots, 1, 2, linear
}

background {
    monitor =
    path = screenshot
    blur_passes = 4
    blur_size = 8
    brightness = 0.6
    vibrancy = 0.2
}

label {
    monitor =
    text = $TIME
    color = rgba(cba6f7ff)
    font_size = 110
    font_family = $font
    position = 0, 220
    halign = center
    valign = center
}

label {
    monitor =
    text = cmd[update:60000] date +"%A, %d %B"
    color = rgba(cdd6f4ff)
    font_size = 22
    font_family = $font
    position = 0, 110
    halign = center
    valign = center
}

input-field {
    monitor =
    size = 22%, 6%
    outline_thickness = 3
    inner_color = rgba(1e1e2ecc)
    outer_color = rgba(cba6f7ff) rgba(89b4faff) 45deg
    check_color = rgba(a6e3a1ff) rgba(94e2d5ff) 120deg
    fail_color  = rgba(f38ba8ff) rgba(fab387ff) 40deg
    font_color  = rgba(cdd6f4ff)
    fade_on_empty = false
    rounding = 18
    font_family = $font
    placeholder_text = <i>Password...</i>
    fail_text = $PAMFAIL
    dots_spacing = 0.3
    position = 0, -20
    halign = center
    valign = center
}

label {
    monitor =
    text = \uf023  $USER
    color = rgba(a6adc8ff)
    font_size = 14
    font_family = $font
    position = 0, -110
    halign = center
    valign = center
}
LOCK

    cat <<'IDLE' | write_cfg "$HOME/.config/hypr/hypridle.conf"
# Laptop idle: dim at 4 min, lock at 5, screen off at 6, suspend at 30 on
# battery only. On mains it stays awake: waking from sleep is where hybrid
# NVIDIA graphics most often freezes the screen, and a laptop on the charger
# gains little from sleeping.
# The coffee-cup button in Waybar pauses all of this.
general {
    lock_cmd = pidof hyprlock || hyprlock
    before_sleep_cmd = loginctl lock-session
    after_sleep_cmd = hyprctl dispatch dpms on
}

listener {
    timeout = 240
    on-timeout = brightnessctl -s set 15%
    on-resume = brightnessctl -r
}

listener {
    timeout = 300
    on-timeout = loginctl lock-session
}

# Only the laptop screen goes off. A monitor that loses its signal goes into
# standby and disconnects, then comes back as a "new" screen when you return,
# and apps with windows on it can crash during that swap. Monitors keep
# showing the lock screen; switch them off by their own button. (A desktop
# with no laptop screen turns every screen off.)
listener {
    timeout = 360
    on-timeout = hyprctl dispatch dpms off@@PANEL_ARG@@
    on-resume = hyprctl dispatch dpms on
}

listener {
    timeout = 1800
    on-timeout = systemd-ac-power || systemctl suspend
}
IDLE
}

# --- Waybar -------------------------------------------------------------------
# dock_icon <name...>  ->  path of the first icon found for those names
dock_icon() {
    local n d e
    for n in "$@"; do
        for d in /usr/share/icons/Papirus/64x64/apps /usr/share/icons/hicolor/scalable/apps \
                 /usr/share/icons/hicolor/256x256/apps /usr/share/icons/hicolor/128x128/apps \
                 /usr/share/pixmaps; do
            for e in svg png; do
                [[ -f "$d/$n.$e" ]] && { echo "$d/$n.$e"; return 0; }
            done
        done
    done
    echo "/usr/share/icons/Papirus/64x64/apps/application-x-executable.svg"
}

write_waybar() {
    step "Waybar"
    # Every dock image module needs "interval": "once". Waybar 0.15 turns a
    # missing interval into 1 ms (its docs say "once"), so the module re-ran
    # its command ~1000 times a second and Waybar never drew a single bar.
    # Dock icons: the Papirus icon if there is one, else the app's own.
    local i_files i_code i_term i_obs
    i_files="$(dock_icon org.gnome.Nautilus system-file-manager)"
    i_code="$(dock_icon visual-studio-code code com.visualstudio.code)"
    i_term="$(dock_icon kitty utilities-terminal)"
    i_obs="$(dock_icon obsidian md.obsidian.Obsidian)"

    sed -e "s|@@ICON_FILES@@|${i_files}|" -e "s|@@ICON_CODE@@|${i_code}|" \
        -e "s|@@ICON_TERM@@|${i_term}|"   -e "s|@@ICON_OBS@@|${i_obs}|" \
        <<'WAYCONF' | write_cfg "$HOME/.config/waybar/config.jsonc"
[
{
    "name": "top",
    "layer": "top",
    "position": "top",
    "height": 38,
    "margin-top": 8,
    "margin-left": 12,
    "margin-right": 12,
    "spacing": 6,

    "modules-left":   ["custom/launcher", "hyprland/workspaces"],
    "modules-center": ["clock"],
    "modules-right":  ["idle_inhibitor", "custom/clipboard", "cpu", "wireplumber",
                       "network", "bluetooth", "battery", "tray",
                       "custom/notification", "custom/power"],

    "custom/launcher": {
        "format": "\uf31b",
        "tooltip-format": "Apps (right-click: windows)",
        "on-click": "rofi -show drun",
        "on-click-right": "rofi -show window"
    },

    "hyprland/workspaces": {
        "format": "{icon}",
        "format-icons": { "active": "\uf111", "default": "\uf10c", "empty": "\uf10c" },
        "persistent-workspaces": { "*": 5 },
        "on-click": "activate",
        "on-scroll-up": "hyprctl dispatch workspace e-1",
        "on-scroll-down": "hyprctl dispatch workspace e+1"
    },

    "clock": {
        "format": "{:%H:%M}",
        "format-alt": "{:%A %d %B  %H:%M}",
        "tooltip-format": "<tt>{calendar}</tt>",
        "calendar": {
            "mode": "month",
            "on-scroll": 1,
            "format": {
                "months":   "<span color='#cba6f7'><b>{}</b></span>",
                "weekdays": "<span color='#89b4fa'><b>{}</b></span>",
                "today":    "<span color='#f5c2e7'><b><u>{}</u></b></span>"
            }
        },
        "actions": { "on-scroll-up": "shift_up", "on-scroll-down": "shift_down" }
    },

    "idle_inhibitor": {
        "format": "{icon}",
        "format-icons": { "activated": "\uf0f4", "deactivated": "\uf0f4" },
        "tooltip-format-activated": "Staying awake - click to allow sleep",
        "tooltip-format-deactivated": "Click to keep the screen on"
    },

    "custom/clipboard": {
        "format": "\uf0ea",
        "tooltip-format": "Clipboard history (right-click: clear)",
        "on-click": "@@HOME@@/.config/hypr/scripts/clipboard.sh",
        "on-click-right": "cliphist wipe && notify-send 'Clipboard' 'History cleared'"
    },

    "cpu": {
        "interval": 2,
        "format": "\uf2db {usage}%",
        "tooltip-format": "CPU {usage}%  load {load}  (click: btop)",
        "states": { "warning": 70, "critical": 90 },
        "on-click": "kitty -e btop"
    },

    // wireplumber, not pulseaudio: the PulseAudio layer misses volume changes
    // on Bluetooth outputs, so the bar showed stale percentages.
    "wireplumber": {
        "format": "{icon} {volume}%",
        "format-muted": "\uf026 muted",
        "format-icons": ["\uf026", "\uf027", "\uf028"],
        "scroll-step": 5,
        "on-click": "pavucontrol",
        "on-click-right": "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"
    },

    "network": {
        "format-wifi": "\uf1eb {ipaddr}",
        "format-ethernet": "\uf0e8 {ipaddr}",
        "format-disconnected": "\uf071 offline",
        "tooltip-format-wifi": "{essid} ({signalStrength}%)  {ifname}  {ipaddr}/{cidr}  via {gwaddr}",
        "tooltip-format-ethernet": "{ifname}  {ipaddr}/{cidr}  via {gwaddr}",
        "on-click": "nm-connection-editor",
        "on-click-right": "sh -c 'hostname -I | cut -d\" \" -f1 | wl-copy && notify-send Network \"IP address copied\"'"
    },

    "bluetooth": {
        "format": "\uf294",
        "format-connected": "\uf294 {num_connections}",
        "format-disabled": "",
        "tooltip-format": "{controller_alias}  {status}",
        "on-click": "blueman-manager"
    },

    "battery": {
        "states": { "warning": 25, "critical": 12 },
        "format": "{icon} {capacity}%",
        "format-charging": "\uf0e7 {capacity}%",
        "format-icons": ["\uf244", "\uf243", "\uf242", "\uf241", "\uf240"],
        "tooltip-format": "{timeTo}"
    },

    "tray": { "icon-size": 16, "spacing": 8 },

    "custom/notification": {
        "format": "{icon}",
        "format-icons": {
            "notification": "\uf0f3<sup> \uf111</sup>",
            "none": "\uf0f3",
            "dnd-notification": "\uf1f6<sup> \uf111</sup>",
            "dnd-none": "\uf1f6",
            "inhibited-notification": "\uf0f3<sup> \uf111</sup>",
            "inhibited-none": "\uf0f3",
            "dnd-inhibited-notification": "\uf1f6<sup> \uf111</sup>",
            "dnd-inhibited-none": "\uf1f6"
        },
        "return-type": "json",
        "exec-if": "which swaync-client",
        "exec": "swaync-client -swb",
        "tooltip-format": "Notifications (right-click: do not disturb)",
        "on-click": "swaync-client -t -sw",
        "on-click-right": "swaync-client -d -sw",
        "escape": true
    },

    "custom/power": {
        "format": "\uf011",
        "tooltip-format": "Power menu (right-click: lock)",
        "on-click": "@@HOME@@/.config/hypr/scripts/powermenu.sh",
        "on-click-right": "loginctl lock-session"
    }
},
{
    "name": "dock",
    "layer": "top",
    "position": "bottom",
    "height": 56,
    "margin-bottom": 8,
    "spacing": 4,

    "modules-center": ["image#files", "image#code", "image#terminal", "image#obsidian", "wlr/taskbar"],

    "image#files": {
        "exec": "printf '%s\\n%s' '@@ICON_FILES@@' 'Files'",
        "size": 32,
        "interval": "once",
        "on-click": "nautilus --new-window"
    },
    "image#code": {
        "exec": "printf '%s\\n%s' '@@ICON_CODE@@' 'VS Code'",
        "size": 32,
        "interval": "once",
        "on-click": "code"
    },
    "image#terminal": {
        "exec": "printf '%s\\n%s' '@@ICON_TERM@@' 'Terminal'",
        "size": 32,
        "interval": "once",
        "on-click": "kitty"
    },
    "image#obsidian": {
        "exec": "printf '%s\\n%s' '@@ICON_OBS@@' 'Obsidian'",
        "size": 32,
        "interval": "once",
        "on-click": "obsidian"
    },

    "wlr/taskbar": {
        "format": "{icon}",
        "icon-size": 28,
        "icon-theme": "Papirus-Dark",
        "tooltip-format": "{title}  (middle-click: close)",
        "on-click": "activate",
        "on-click-middle": "close",
        "on-click-right": "fullscreen"
    }
}
]
WAYCONF

    cat <<'WAYCSS' | write_cfg "$HOME/.config/waybar/style.css"
/* Catppuccin Mocha - floating pills on a frosted, transparent bar, and a
   matching dock at the bottom. */
* {
    font-family: "@@FONT@@";
    font-size: 13px;
    min-height: 0;
    border: none;
    border-radius: 0;
}

window#waybar {
    background: transparent;
    color: #cdd6f4;
}

tooltip {
    background: rgba(30, 30, 46, 0.95);
    border: 1px solid #cba6f7;
    border-radius: 12px;
}
tooltip label { color: #cdd6f4; }

window#waybar.top .modules-left,
window#waybar.top .modules-center,
window#waybar.top .modules-right {
    background: rgba(24, 24, 37, 0.72);
    border: 1px solid rgba(203, 166, 247, 0.25);
    border-radius: 16px;
    padding: 0 6px;
}

#custom-launcher, #workspaces, #clock, #idle_inhibitor,
#custom-clipboard, #cpu, #wireplumber, #network, #bluetooth,
#battery, #tray, #custom-notification, #custom-power {
    padding: 0 10px;
    margin: 5px 0;
    border-radius: 12px;
    transition: background 200ms ease, color 200ms ease;
}

#custom-launcher:hover, #idle_inhibitor:hover, #custom-clipboard:hover,
#cpu:hover, #wireplumber:hover, #network:hover, #bluetooth:hover,
#battery:hover, #custom-notification:hover, #custom-power:hover,
#clock:hover {
    background: rgba(69, 71, 90, 0.8);
}

#custom-launcher { color: #cba6f7; font-size: 17px; padding: 0 12px 0 10px; }

#workspaces button, #taskbar button {
    background: transparent;
    box-shadow: none;
    text-shadow: none;
}

#workspaces button {
    color: #6c7086;
    padding: 0 6px;
    border-radius: 10px;
    transition: all 250ms ease;
}
#workspaces button.active   { color: #cba6f7; }
#workspaces button.urgent   { color: #f38ba8; }
#workspaces button:hover    { background: rgba(69, 71, 90, 0.8); color: #f5c2e7; }

#clock { color: #cdd6f4; font-weight: bold; }

#idle_inhibitor             { color: #6c7086; }
#idle_inhibitor.activated   { color: #f9e2af; }
#custom-clipboard           { color: #94e2d5; }
#cpu                        { color: #fab387; }
#cpu.warning                { color: #f9e2af; }
#cpu.critical               { color: #f38ba8; }
#wireplumber                 { color: #89b4fa; }
#wireplumber.muted           { color: #6c7086; }
#network                    { color: #a6e3a1; }
#network.disconnected       { color: #f38ba8; }
#bluetooth                  { color: #89b4fa; }
#battery                    { color: #a6e3a1; }
#battery.charging           { color: #94e2d5; }
#battery.warning:not(.charging)  { color: #fab387; }
#battery.critical:not(.charging) { color: #f38ba8; }
#custom-notification        { color: #f5c2e7; }
#custom-power               { color: #f38ba8; padding: 0 12px 0 10px; }

/* --- Dock ---------------------------------------------------------------- */
window#waybar.dock .modules-center {
    background: rgba(24, 24, 37, 0.75);
    border: 1px solid rgba(203, 166, 247, 0.25);
    border-radius: 20px;
    padding: 4px 10px;
}

window#waybar.dock #image {
    padding: 4px 8px;
    margin: 2px 0;
    border-radius: 14px;
    transition: background 200ms ease;
}
window#waybar.dock #image:hover { background: rgba(69, 71, 90, 0.8); }

/* Running windows, after a divider from the pinned apps. */
window#waybar.dock #taskbar {
    margin-left: 8px;
    padding-left: 10px;
    border-left: 1px solid rgba(203, 166, 247, 0.35);
}
window#waybar.dock #taskbar button {
    padding: 4px 8px;
    margin: 2px 0;
    border-radius: 14px;
    border-bottom: 2px solid transparent;
}
window#waybar.dock #taskbar button.active {
    background: rgba(203, 166, 247, 0.18);
    border-bottom: 2px solid #cba6f7;
}
window#waybar.dock #taskbar button:hover { background: rgba(69, 71, 90, 0.8); }
window#waybar.dock #taskbar.empty { border: none; margin: 0; padding: 0; }
WAYCSS
}

# --- Rofi ---------------------------------------------------------------------
write_rofi() {
    step "Rofi"
    cat <<'ROFICONF' | write_cfg "$HOME/.config/rofi/config.rasi"
configuration {
    modi: "drun,run,window";
    show-icons: true;
    icon-theme: "Papirus-Dark";
    font: "@@FONT@@ 12";
    drun-display-format: "{name}";
    display-drun: "\uf135 Apps";
    display-run: "\uf120 Run";
    display-window: "\uf2d0 Windows";
    hover-select: true;
    me-select-entry: "";
    me-accept-entry: "MousePrimary";
}
@theme "catppuccin-mocha"
ROFICONF

    cat <<'ROFITHEME' | write_cfg "$HOME/.local/share/rofi/themes/catppuccin-mocha.rasi"
/* Catppuccin Mocha, translucent so Hyprland's blur shows through. */
* {
    base:     rgba(30, 30, 46, 0.82);
    mantle:   rgba(24, 24, 37, 0.9);
    surface0: #313244;
    surface1: #45475a;
    text:     #cdd6f4;
    subtext:  #a6adc8;
    mauve:    #cba6f7;
    pink:     #f5c2e7;
    red:      #f38ba8;

    background-color: transparent;
    text-color:       @text;
}

window {
    width:            640px;
    border:           2px;
    border-color:     @mauve;
    border-radius:    18px;
    background-color: @base;
    padding:          18px;
}

mainbox { spacing: 14px; children: [ inputbar, listview, mode-switcher ]; }

inputbar {
    children:         [ prompt, entry ];
    spacing:          12px;
    padding:          12px 16px;
    border-radius:    14px;
    background-color: @mantle;
}
prompt { text-color: @mauve; }
entry  { placeholder: "Search..."; placeholder-color: @subtext; cursor: text; }

listview { lines: 8; columns: 1; spacing: 6px; scrollbar: false; fixed-height: true; }

element {
    padding:       10px 14px;
    spacing:       14px;
    border-radius: 12px;
    cursor:        pointer;
}
element normal.normal, element alternate.normal { text-color: @text; }
element selected.normal {
    background-color: rgba(203, 166, 247, 0.22);
    text-color:       @pink;
}
element-icon { size: 1.6em; vertical-align: 0.5; }
element-text { vertical-align: 0.5; text-color: inherit; }

mode-switcher { spacing: 8px; }
button {
    padding:          8px;
    border-radius:    12px;
    background-color: @mantle;
    text-color:       @subtext;
    cursor:           pointer;
}
button selected { background-color: @surface1; text-color: @mauve; }
ROFITHEME
}

# --- SwayNC -------------------------------------------------------------------
write_swaync() {
    step "Notification centre (SwayNC)"
    cat <<'SNCCONF' | write_cfg "$HOME/.config/swaync/config.json"
{
    "positionX": "right",
    "positionY": "top",
    "layer": "overlay",
    "control-center-layer": "top",
    "layer-shell": true,
    "cssPriority": "user",
    "control-center-margin-top": 8,
    "control-center-margin-bottom": 8,
    "control-center-margin-right": 12,
    "control-center-width": 440,
    "notification-window-width": 420,
    "notification-icon-size": 48,
    "timeout": 8,
    "timeout-low": 4,
    "timeout-critical": 0,
    "fit-to-screen": true,
    "hide-on-clear": false,
    "hide-on-action": true,
    "transition-time": 250,
    "text-empty": "All caught up",
    "widgets": ["title", "dnd", "buttons-grid", "volume", "backlight", "mpris", "notifications"],
    "widget-config": {
        "title":  { "text": "Notifications", "clear-all-button": true, "button-text": "Clear all" },
        "dnd":    { "text": "Do not disturb" },
        "volume": { "label": "\uf028" },
        "backlight": { "label": "\uf185" },
        "mpris":  { "show-album-art": "always", "autohide": true },
        "buttons-grid": {
            "buttons-per-row": 6,
            "actions": [
                { "label": "\uf1eb", "type": "toggle", "active": true,
                  "command": "bash -c '[[ $SWAYNC_TOGGLE_STATE == true ]] && nmcli radio wifi on || nmcli radio wifi off'",
                  "update-command": "bash -c '[[ $(nmcli radio wifi) == enabled ]] && echo true || echo false'" },
                { "label": "\uf294", "command": "blueman-manager" },
                { "label": "\uf108", "command": "bash -c 'swaync-client -cp; nwg-displays'" },
                { "label": "\uf030", "command": "bash -c 'swaync-client -cp; sleep 0.4; @@HOME@@/.config/hypr/scripts/screenshot.sh area'" },
                { "label": "\uf023", "command": "bash -c 'swaync-client -cp; loginctl lock-session'" },
                { "label": "\uf011", "command": "bash -c 'swaync-client -cp; @@HOME@@/.config/hypr/scripts/powermenu.sh'" }
            ]
        }
    }
}
SNCCONF

    cat <<'SNCCSS' | write_cfg "$HOME/.config/swaync/style.css"
/* Catppuccin Mocha for SwayNC. Translucent so Hyprland's blur shows through. */
* { font-family: "@@FONT@@"; }

.control-center {
    background: rgba(30, 30, 46, 0.85);
    border: 2px solid #cba6f7;
    border-radius: 18px;
    color: #cdd6f4;
    padding: 8px;
}

.notification-row .notification-background .notification,
.floating-notifications .notification {
    background: rgba(24, 24, 37, 0.92);
    border: 1px solid rgba(203, 166, 247, 0.35);
    border-radius: 14px;
    color: #cdd6f4;
    margin: 4px;
}
.notification.critical { border-color: #f38ba8; }
.summary { color: #cba6f7; font-weight: bold; }
.body, .time { color: #a6adc8; }

.close-button {
    background: #f38ba8;
    color: #11111b;
    border-radius: 999px;
}

.widget-title button,
.widget-buttons-grid button,
.notification-action {
    background: #313244;
    color: #cdd6f4;
    border-radius: 12px;
    border: none;
}
.widget-title button:hover,
.widget-buttons-grid button:hover,
.notification-action:hover { background: #45475a; }
.widget-buttons-grid button.toggle:checked { background: #cba6f7; color: #11111b; }

.widget-mpris .widget-mpris-player { background: rgba(49, 50, 68, 0.8); border-radius: 14px; }
.widget-volume, .widget-backlight { background: rgba(49, 50, 68, 0.6); border-radius: 12px; padding: 6px; }
SNCCSS
}

# --- wlogout ------------------------------------------------------------------
write_wlogout() {
    step "Power menu (wlogout)"
    cat <<'WLAYOUT' | write_cfg "$HOME/.config/wlogout/layout"
{
    "label" : "lock",
    "action" : "loginctl lock-session",
    "text" : "Lock",
    "keybind" : "l"
}
{
    "label" : "logout",
    "action" : "hyprctl dispatch exit",
    "text" : "Log out",
    "keybind" : "e"
}
{
    "label" : "suspend",
    "action" : "systemctl suspend",
    "text" : "Suspend",
    "keybind" : "u"
}
{
    "label" : "reboot",
    "action" : "systemctl reboot",
    "text" : "Reboot",
    "keybind" : "r"
}
{
    "label" : "shutdown",
    "action" : "systemctl poweroff",
    "text" : "Shut down",
    "keybind" : "s"
}
WLAYOUT

    cat <<'WSTYLE' | write_cfg "$HOME/.config/wlogout/style.css"
/* Big clickable tiles on a dimmed, blurred desktop. */
* { font-family: "@@FONT@@"; background-image: none; transition: 200ms; }

window { background-color: rgba(17, 17, 27, 0.55); }

button {
    color: #cdd6f4;
    font-size: 18px;
    background-color: rgba(30, 30, 46, 0.85);
    border: 2px solid rgba(203, 166, 247, 0.3);
    border-radius: 24px;
    margin: 14px;
    background-repeat: no-repeat;
    background-position: center 40%;
    background-size: 30%;
}
button:hover, button:focus {
    background-color: rgba(203, 166, 247, 0.25);
    border-color: #cba6f7;
    color: #f5c2e7;
}

#lock     { background-image: image(url("/usr/share/wlogout/icons/lock.png")); }
#logout   { background-image: image(url("/usr/share/wlogout/icons/logout.png")); }
#suspend  { background-image: image(url("/usr/share/wlogout/icons/suspend.png")); }
#reboot   { background-image: image(url("/usr/share/wlogout/icons/reboot.png")); }
#shutdown { background-image: image(url("/usr/share/wlogout/icons/shutdown.png")); }
#shutdown:hover { border-color: #f38ba8; }
WSTYLE
}

# --- Kitty --------------------------------------------------------------------
write_kitty() {
    step "Kitty"
    cat <<'KITTY' | write_cfg "$HOME/.config/kitty/kitty.conf"
# Catppuccin Mocha - translucent so Hyprland's blur frosts what's behind.
font_family      @@FONT@@
font_size        11.5
background_opacity 0.86
window_padding_width 12
confirm_os_window_close 0
cursor_shape beam
cursor_trail 3
enable_audio_bell no
tab_bar_style powerline
tab_powerline_style round
copy_on_select clipboard
mouse_map right press ungrabbed paste_from_clipboard

foreground              #cdd6f4
background              #1e1e2e
selection_foreground    #1e1e2e
selection_background    #f5e0dc
cursor                  #f5e0dc
cursor_text_color       #1e1e2e
url_color               #f5e0dc
active_border_color     #cba6f7
inactive_border_color   #6c7086
active_tab_foreground   #11111b
active_tab_background   #cba6f7
inactive_tab_foreground #cdd6f4
inactive_tab_background #181825
tab_bar_background      #11111b

color0  #45475a
color8  #585b70
color1  #f38ba8
color9  #f38ba8
color2  #a6e3a1
color10 #a6e3a1
color3  #f9e2af
color11 #f9e2af
color4  #89b4fa
color12 #89b4fa
color5  #f5c2e7
color13 #f5c2e7
color6  #94e2d5
color14 #94e2d5
color7  #bac2de
color15 #a6adc8
KITTY
}

# --- Zsh + Starship -------------------------------------------------------------
write_shell() {
    step "Shell"
    cat <<'STARSHIP' | write_cfg "$HOME/.config/starship.toml"
# Catppuccin Mocha prompt.
palette = "mocha"
add_newline = true
format = "$directory$git_branch$git_status$python$nodejs$rust$cmd_duration$line_break$character"

[palettes.mocha]
mauve = "#cba6f7"
pink = "#f5c2e7"
blue = "#89b4fa"
teal = "#94e2d5"
green = "#a6e3a1"
yellow = "#f9e2af"
red = "#f38ba8"
overlay0 = "#6c7086"

[directory]
style = "bold mauve"
truncation_length = 4
truncate_to_repo = true

[git_branch]
symbol = "\ue725 "
style = "pink"

[git_status]
style = "yellow"

[cmd_duration]
min_time = 2000
style = "overlay0"
format = "[ $duration]($style) "

[character]
success_symbol = "[❯](bold mauve)"
error_symbol = "[❯](bold red)"
STARSHIP

    cat <<'ZSHRICE' | write_cfg "$HOME/.config/zsh/hypr-rice.zsh"
# Hyprland rice - interactive Zsh. Sourced from ~/.zshrc.
# ~/.local/bin holds pipx apps and the RE toolkits' wrappers (jadx, apktool,
# ghidra-py...). Ubuntu adds it in ~/.profile, which zsh never reads.
[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"
HISTFILE=~/.zsh_history; HISTSIZE=50000; SAVEHIST=50000
setopt share_history hist_ignore_dups autocd interactive_comments

autoload -Uz compinit && compinit -d "${XDG_CACHE_HOME:-$HOME/.cache}/zcompdump"
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}'

for p in /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh \
         /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh; do
  [[ -r $p ]] && source "$p"
done
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#6c7086'

command -v zoxide   >/dev/null && eval "$(zoxide init zsh)"
command -v starship >/dev/null && eval "$(starship init zsh)"
[[ -r /usr/share/doc/fzf/examples/key-bindings.zsh ]] && source /usr/share/doc/fzf/examples/key-bindings.zsh
export FZF_DEFAULT_OPTS="--color=bg+:#313244,spinner:#f5e0dc,hl:#f38ba8,fg:#cdd6f4,header:#f38ba8,info:#cba6f7,pointer:#f5e0dc,marker:#b4befe,fg+:#cdd6f4,prompt:#cba6f7,hl+:#f38ba8 --border=rounded"

if command -v eza >/dev/null; then
  alias ls='eza --group-directories-first --icons=auto'
  alias ll='eza -lah --group-directories-first --icons=auto --git'
  alias lt='eza --tree --level=2 --group-directories-first --icons=auto'
  alias ltd='eza --tree --level=2 -D --icons=auto'
fi
command -v batcat >/dev/null && alias bat=batcat
command -v fdfind >/dev/null && alias fd=fdfind
command -v batcat >/dev/null && alias cat='batcat --style=plain --paging=never'
alias reload='exec zsh'
alias hypr-edit='${EDITOR:-nano} ~/.config/hypr/user.conf'

# System info once per terminal window. The exported marker stops nested
# shells repeating it; VS Code's built-in terminal is skipped.
if [[ -o interactive && -z "${RICE_FASTFETCH_SHOWN:-}" && "${TERM_PROGRAM:-}" != "vscode" ]] \
   && command -v fastfetch >/dev/null; then
  export RICE_FASTFETCH_SHOWN=1
  fastfetch
fi
ZSHRICE

    local hook='[[ -r ~/.config/zsh/hypr-rice.zsh ]] && source ~/.config/zsh/hypr-rice.zsh  # hyprland rice'
    touch "$HOME/.zshrc"
    if ! grep -qF 'hypr-rice.zsh' "$HOME/.zshrc"; then
        backup_path "$HOME/.zshrc"
        printf '\n%s\n' "$hook" >>"$HOME/.zshrc"
        ok "~/.zshrc now sources hypr-rice.zsh"
    fi

    # Compare names, not paths: passwd may say /bin/zsh while PATH finds /usr/bin/zsh.
    if have zsh && [[ "$(basename "$(getent passwd "$RUN_USER" | cut -d: -f7)")" != "zsh" ]]; then
        if ask "Make zsh your login shell?" "Y"; then
            sudo chsh -s "$(command -v zsh)" "$RUN_USER" && ok "Login shell is now zsh."
        fi
    fi
}

# --- Helper scripts -------------------------------------------------------------
write_helpers() {
    step "Helper scripts"
    cat <<'CLIPUNIT' | write_cfg "$HOME/.config/systemd/user/rice-clipboard@.service"
[Unit]
Description=Hyprland %i clipboard history watcher
PartOf=graphical-session.target

[Service]
# Only while this session's compositor is there. Without this, after Hyprland
# exits with the user manager still alive (lingering, an SSH or tty login),
# Restart=always would start it every 2 seconds for ever. A failed condition
# skips the start and ends the restart loop; the next login starts it again.
ExecCondition=/bin/sh -c 'test -S "$$XDG_RUNTIME_DIR/$$WAYLAND_DISPLAY"'
ExecStart=/usr/bin/wl-paste --type %i --watch /usr/bin/timeout --kill-after=2s 10s /usr/bin/cliphist store
# wl-paste exits when its Wayland connection drops; come back instead of
# leaving the history dead until the next login.
Restart=always
RestartSec=2
CLIPUNIT

    cat <<'KANSHIUNIT' | write_cfg "$HOME/.config/systemd/user/rice-kanshi.service"
[Unit]
Description=kanshi: screen layout per desk (~/.config/hypr/kanshi.conf)
PartOf=graphical-session.target

[Service]
# Only while this session's compositor is there. Without this, after Hyprland
# exits with the user manager still alive (lingering, an SSH or tty login),
# Restart=always would start it every 2 seconds for ever. A failed condition
# skips the start and ends the restart loop; the next login starts it again.
ExecCondition=/bin/sh -c 'test -S "$$XDG_RUNTIME_DIR/$$WAYLAND_DISPLAY"'
ExecStart=/usr/bin/kanshi -c %h/.config/hypr/kanshi.conf
ExecReload=/bin/kill -HUP $MAINPID
# Started by Hyprland; if it ever exits, it comes back.
Restart=always
RestartSec=2
KANSHIUNIT

    cat <<'BTUNIT' | write_cfg "$HOME/.config/systemd/user/rice-bt-audio.service"
[Unit]
Description=Bluetooth headphones: connect the music channel (A2DP) if it fails
After=pipewire.service wireplumber.service

[Service]
ExecStart=%h/.config/hypr/scripts/bt-audio-fix.sh
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
BTUNIT

    cat <<'BTAUDIO' | write_cfg "$HOME/.config/hypr/scripts/bt-audio-fix.sh" 755
#!/usr/bin/env bash
# Bluetooth headphones sometimes connect with only their call channel
# (HSP/HFP): BlueZ's attempt to open the music channel (A2DP) loses a race
# with the headphones ("Device or resource busy"), and everything then plays
# as mono, phone-call quality sound. This watches for audio devices
# connecting. When one comes up without A2DP it connects A2DP, then puts back
# the codec profile WirePlumber saved for that device (e.g. SBC-XQ).
# Runs as rice-bt-audio.service; journalctl --user -u rice-bt-audio.

A2DP_SINK=0000110b-0000-1000-8000-00805f9b34fb
SAVED="${XDG_STATE_HOME:-$HOME/.local/state}/wireplumber/default-profile"
LOCKS="${XDG_RUNTIME_DIR:-/tmp}"

# PipeWire replaces the device object while the channels come up, so it is
# looked up afresh each time, by name (bluez_card.XX_XX_...).
card() {
    pw-dump 2>/dev/null | jq -c --arg n "$1" \
        'first(.[] | select(.info.props["device.name"]? == $n))'
}
card_id()  { card "$1" | jq -r '.id // empty'; }
profiles() { card "$1" | jq -r '.info.params.EnumProfile[]? | "\(.index) \(.name)"'; }
current()  { card "$1" | jq -r '.info.params.Profile[0].name // empty'; }
has_a2dp() { profiles "$1" | grep -q ' a2dp-sink'; }

fix() {
    local mac="$1" card="bluez_card.${1//:/_}" want idx id i connected=0
    bluetoothctl info "$mac" 2>/dev/null | grep -qi "$A2DP_SINK" || return 0
    sleep 4   # let BlueZ finish its own attempt first
    for i in {1..10}; do
        [[ -n "$(card_id "$card")" ]] && break; sleep 1
    done
    [[ -n "$(card_id "$card")" ]] || return 0
    if ! has_a2dp "$card"; then
        echo "$mac connected without A2DP (music); connecting it"
        for i in 1 2 3; do
            bluetoothctl connect "$mac" "$A2DP_SINK" >/dev/null 2>&1
            sleep 3
            has_a2dp "$card" && break
        done
        if ! has_a2dp "$card"; then
            echo "$mac: A2DP still missing after 3 tries"; return 1
        fi
        echo "$mac: A2DP connected"; connected=1
    fi
    # Back to the saved codec, but leave a call profile an app asked for alone.
    want="$(sed -n "s/^$card=//p" "$SAVED" 2>/dev/null)"
    [[ "$want" == a2dp-sink* ]] || return 0
    [[ "$(current "$card")" == "$want" ]] && return 0
    [[ $connected == 1 || "$(current "$card")" == a2dp-sink* ]] || return 0
    id="$(card_id "$card")"
    idx="$(profiles "$card" | awk -v w="$want" '$2 == w { print $1 }')"
    [[ -n "$id" && -n "$idx" ]] && wpctl set-profile "$id" "$idx" && echo "$mac: profile set to $want"
}

locked_fix() { flock -n "$LOCKS/rice-bt-audio-${1//:/_}.lock" "$0" --fix "$1"; }

if [[ "${1:-}" == --fix ]]; then
    fix "$2"; exit
fi

# Devices already connected (login, or this service restarting).
for mac in $(bluetoothctl devices Connected 2>/dev/null | awk '{ print $2 }'); do
    locked_fix "$mac" &
done

# One line per signal, e.g.
# /org/bluez/hci0/dev_AA_BB_..: org.freedesktop.DBus.Properties.PropertiesChanged ('org.bluez.Device1', {'Connected': <true>}, @as [])
gdbus monitor --system --dest org.bluez | while read -r path rest; do
    [[ "$rest" == *"'org.bluez.Device1'"*"'Connected': <true>"* ]] || continue
    path="${path%:}"; mac="${path##*/dev_}"
    locked_fix "${mac//_/:}" &
done
BTAUDIO
    # Changed unit files are only read after a reload.
    systemctl --user daemon-reload 2>/dev/null || true
    if systemctl --user enable rice-bt-audio.service >/dev/null 2>&1 \
       && systemctl --user restart rice-bt-audio.service >/dev/null 2>&1; then
        ok "Bluetooth headphone repair running (rice-bt-audio.service)"
    else
        warn "Could not start rice-bt-audio.service"
    fi

    cat <<'REDRAW' | write_cfg "$HOME/.config/hypr/scripts/redraw-screens.sh" 755
#!/bin/sh
# Super+Shift+R: redraw every screen. After the dock reconnects, a screen can
# be left showing its last picture: a page flip that never completed, so
# Hyprland stops sending it frames. Turning the screens off and on sets them
# up afresh; kanshi then re-applies the layout (and restarts Waybar).
hyprctl dispatch dpms off >/dev/null
sleep 1
hyprctl dispatch dpms on >/dev/null
sleep 1
systemctl --user reload rice-kanshi.service 2>/dev/null || pkill -HUP -x kanshi
REDRAW

    cat <<'CLIP' | write_cfg "$HOME/.config/hypr/scripts/clipboard.sh" 755
#!/usr/bin/env bash
restart_watchers() {
    systemctl --user import-environment WAYLAND_DISPLAY &&
        systemctl --user restart rice-clipboard@{text,image}.service
}

if [[ ${1:-} == --restart ]]; then
    restart_watchers
    exit $?
fi

action=$'action\tRestart clipboard watchers'
selection="$( { cliphist list; printf '%s\n' "$action"; } |
    rofi -dmenu -i -no-custom -p "Clipboard" -display-columns 2 )" || exit 0
[[ -n "$selection" ]] || exit 0
if [[ "$selection" == "$action" ]]; then
    if restart_watchers; then
        notify-send Clipboard "Clipboard watchers restarted"
    else
        notify-send -u critical Clipboard "Could not restart clipboard watchers"
        exit 1
    fi
else
    printf '%s\n' "$selection" | cliphist decode | wl-copy
fi
CLIP

    cat <<'SHOT' | write_cfg "$HOME/.config/hypr/scripts/screenshot.sh" 755
#!/usr/bin/env bash
# screenshot.sh area|screen - then opens swappy to annotate, copy or save.
set -u
case "${1:-area}" in
    screen) grim - | swappy -f - ;;
    *)      g="$(slurp -b 1e1e2e88 -c cba6f7ff -w 2)" || exit 0
            grim -g "$g" - | swappy -f - ;;
esac
SHOT

    cat <<'POWER' | write_cfg "$HOME/.config/hypr/scripts/powermenu.sh" 755
#!/usr/bin/env bash
# Big-tile power menu. Click a tile, or press its letter.
pkill -x wlogout && exit 0
exec wlogout -b 5 -T 380 -B 380 -c 0 -r 0 --protocol layer-shell
POWER

    cat <<'KEYS' | write_cfg "$HOME/.config/hypr/scripts/keybinds.sh" 755
#!/usr/bin/env bash
# Shortcut cheat sheet in Rofi (Super+/). Read live from Hyprland, so it always
# matches the config. Pick an entry to run it.
set -euo pipefail

# One line per bind: keys <TAB> what it does <TAB> dispatcher <TAB> argument.
hyprctl binds -j | jq -r '
  def mods:
    [ (if .modmask / 64 | floor % 2 == 1 then "Super" else empty end),
      (if .modmask / 4  | floor % 2 == 1 then "Ctrl"  else empty end),
      (if .modmask / 8  | floor % 2 == 1 then "Alt"   else empty end),
      (if .modmask      % 2 == 1         then "Shift" else empty end) ];
  def keyname:
    { "Return": "Enter", "slash": "/", "left": "\u2190", "right": "\u2192", "up": "\u2191",
      "down": "\u2193", "mouse_down": "Wheel down", "mouse_up": "Wheel up",
      "mouse:274": "Middle click", "Print": "PrtSc" }[.key] // .key
    | sub("^XF86Audio"; "") | sub("^XF86MonBrightness"; "Brightness ")
    | ({ "RaiseVolume": "Volume +", "LowerVolume": "Volume \u2212", "MicMute": "Mic mute" }[.] // .);
  def action:
    if .description != "" then .description
    elif .dispatcher == "exec" then
      ( .arg as $a
        | if   ($a | test("keybinds\\.sh"))       then "This cheat sheet"
          elif ($a | test("default-web-browser")) then "Web browser"
          elif ($a | test("clipboard\\.sh"))      then "Clipboard history"
          elif ($a | test("powermenu\\.sh"))      then "Power menu"
          elif ($a | test("screenshot\\.sh area"))   then "Screenshot an area"
          elif ($a | test("screenshot\\.sh screen")) then "Screenshot the screen"
          elif ($a | test("rofi -show drun"))     then "App launcher"
          elif ($a | test("rofi -show window"))   then "Window list"
          elif ($a | test("swaync"))              then "Notification centre"
          elif ($a | test("lock-session"))        then "Lock the screen"
          elif ($a | test("hyprpicker"))          then "Colour picker"
          elif ($a | test("waybar"))              then "Restart the bar"
          elif ($a | test("set-volume .*%\\+"))   then "Volume up"
          elif ($a | test("set-volume .*%-"))     then "Volume down"
          elif ($a | test("SINK@ toggle"))        then "Mute"
          elif ($a | test("SOURCE@ toggle"))      then "Mute microphone"
          elif ($a | test("brightnessctl.*\\+"))  then "Brightness up"
          elif ($a | test("brightnessctl.*-"))    then "Brightness down"
          elif ($a | test("playerctl"))           then "Media: " + ($a | split(" ") | last)
          elif ($a | test("^kitty"))              then "Terminal"
          elif ($a | test("nautilus"))            then "File manager"
          else "Run " + ($a | split(" ") | .[0] | split("/") | last) end )
    elif .dispatcher == "killactive" then "Close window"
    elif .dispatcher == "fullscreen" then (if .arg == "1" then "Maximise" else "Fullscreen" end)
    elif .dispatcher == "togglefloating" then "Float / tile"
    elif .dispatcher == "pseudo" then "Pseudo-tile"
    elif .dispatcher == "togglesplit" then "Flip split"
    elif .dispatcher == "exit" then "Log out of Hyprland"
    elif .dispatcher == "focuscurrentorlast" then "Last window"
    elif .dispatcher == "cyclenext" then (if .arg == "prev" then "Previous window" else "Next window" end)
    elif .dispatcher == "alterzorder" then empty
    elif .dispatcher == "movefocus" then "Focus " + ({l:"left",r:"right",u:"up",d:"down"}[.arg])
    elif .dispatcher == "movewindow" then "Move window " + ({l:"left",r:"right",u:"up",d:"down"}[.arg] // .arg)
    elif (.dispatcher | test("^(workspace|focusworkspaceoncurrentmonitor)$")) then
      (if (.arg | test("^[em]?[+-]")) then (if (.arg | test("\\+")) then "Next workspace" else "Previous workspace" end)
       else "Workspace " + .arg end)
    elif .dispatcher == "movetoworkspace" then
      (if (.arg | startswith("special")) then "Send window to scratchpad" else "Send window to workspace " + .arg end)
    elif .dispatcher == "togglespecialworkspace" then "Show / hide scratchpad"
    else .dispatcher + " " + .arg end;

  [ .[] | select(.mouse | not) | select(.submap == "")
        | (action) as $what
        | { sup: (.modmask / 64 | floor % 2), keys: ((mods + [keyname]) | join(" + ")),
            what: $what, d: .dispatcher, a: .arg } ]
  | sort_by(-.sup, .keys)
  | .[] | [.keys, .what, .d, .a] | @tsv' \
| rofi -dmenu -i -p "\uf11c Shortcuts" -display-columns 1,2 -display-column-separator $'\t' \
       -theme-str 'window { width: 46em; } listview { lines: 14; }' \
| { IFS=$'\t' read -r _ _ dispatcher arg || exit 0
    [[ -n "${dispatcher:-}" ]] && hyprctl dispatch "$dispatcher" "$arg" >/dev/null; }
KEYS

    cat <<'BARS' | write_cfg "$HOME/.config/hypr/scripts/restart-waybar.sh" 755
#!/bin/sh
# Restart Waybar, leaving exactly one running however many times this is
# called at once (kanshi applies a layout more than once while docking, and
# a Hyprland reload re-applies it too). Calls queue on a lock; each kills
# every bar and waits for it to exit before starting one.
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/rice-waybar.lock"
flock 9
pkill -x waybar
i=0
while pgrep -x waybar >/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
pkill -9 -x waybar 2>/dev/null
sleep 0.5                 # let Hyprland finish laying out the screens
# Started from here (not via hyprctl) so the process exists before the lock
# is released; 9>&- keeps the bar from holding the lock. Its own scope keeps
# it, and the apps opened from it, out of whichever service ran this (kanshi):
# systemd stops everything in a service when that service restarts.
# If a scope cannot be made (no user bus), start the bar directly: a bar in
# the caller's group beats no bar.
scope="systemd-run --user --scope --quiet --collect --"
$scope true >/dev/null 2>&1 9>&- || scope=""
setsid $scope waybar >/dev/null 2>&1 9>&- &
# Hold the lock until the bar exists under its own name, or a queued call
# would find nothing to kill and start a second one.
i=0
while ! pgrep -x waybar >/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
BARS

    cat <<'LAYOUT' | write_cfg "$HOME/.config/hypr/scripts/after-layout.sh" 755
#!/bin/sh
# Run by kanshi after it applies a screen layout (on dock/undock, monitors
# waking, and Hyprland reloads).
#  - Waybar loses its bars when screens are rearranged: restart it (one bar).
#  - hyprpaper can lose its wallpaper on a screen that disconnects and comes
#    back (monitors waking up through the dock): if any screen has no
#    wallpaper, restart hyprpaper.
"$(dirname "$0")/restart-waybar.sh"

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/rice-hyprpaper.lock"
flock -n 9 || exit 0       # a check is already running
sleep 2                    # give hyprpaper time to cover new screens itself
missing=$(hyprctl -j monitors | jq -r '.[].name' | while read -r m; do
    hyprctl -j layers | jq -e --arg m "$m" \
        '.[$m].levels["0"] // [] | any(.namespace == "hyprpaper")' >/dev/null || echo "$m"
done)
[ -z "$missing" ] && exit 0
pkill -x hyprpaper
i=0
while pgrep -x hyprpaper >/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
scope="systemd-run --user --scope --quiet --collect --"
$scope true >/dev/null 2>&1 9>&- || scope=""
setsid $scope hyprpaper >/dev/null 2>&1 9>&- &
LAYOUT

    mkdir -p "$HOME/.config/swappy"
    printf '[Default]\nsave_dir=%s/Pictures/Screenshots\nsave_filename_format=shot-%%Y%%m%%d-%%H%%M%%S.png\n' "$HOME" \
        | write_cfg "$HOME/.config/swappy/config"
    mkdir -p "$HOME/Pictures/Screenshots"
}

# --- Wallpapers -------------------------------------------------------------------
seed_wallpapers() {
    local dir="$HOME/Pictures/Wallpapers"
    mkdir -p "$dir"
    if [[ -z "$(find "$dir" -maxdepth 1 -type f 2>/dev/null | head -1)" ]]; then
        local n=0 f
        for f in /usr/share/backgrounds/*.{jpg,jpeg,png}; do
            [[ -f "$f" ]] || continue
            [[ -e "$dir/${f##*/}" ]] || { cp "$f" "$dir/"; n=$((n + 1)); }
        done
        if [[ $n -gt 0 ]]; then
            ok "Seeded ${dir/#$HOME/\~} with $n of Ubuntu's wallpapers — add your own."
        else
            warn "No wallpapers found to seed. Put images in ${dir/#$HOME/\~}."
        fi
    fi
}

# --- User services ------------------------------------------------------------
# SwayNC's package enables a systemd user unit for every user, and the
# autostart above starts it too. The second copy fails ("already running")
# and leaves a failed unit behind at every login. Mask it for this user only;
# the autostart copy is the one that runs.
fix_user_services() {
    systemctl --user cat swaync.service >/dev/null 2>&1 || return 0
    if [[ "$(systemctl --user is-enabled swaync.service 2>/dev/null || true)" == "masked" ]]; then
        info "unchanged: swaync.service (masked; the autostart starts it)"
    elif systemctl --user mask swaync.service >/dev/null 2>&1; then
        systemctl --user reset-failed swaync.service >/dev/null 2>&1 || true
        ok "Masked the duplicate swaync.service (the autostart starts SwayNC)"
    else
        warn "Could not mask swaync.service; expect a harmless failed unit at login."
    fi
}

# ============================================================================
#  5b. STORAGE CHECK
# ============================================================================
#  Intel VMD ("RAID On" / RST in the BIOS) puts the NVMe drive behind a
#  controller whose interrupts Linux sometimes loses. Each lost one stalls
#  that disk request for 30 s ("I/O tag ... timeout, completion polled"):
#  slow boots, apps that hang on launch. Only the BIOS can change it.
check_storage() {
    local d vmd=0 timeouts=0
    for d in /sys/class/nvme/nvme*; do
        [[ -e "$d/device" ]] || continue
        [[ "$(readlink -f "$d/device")" == */pci10000:* ]] && vmd=1
    done
    [[ $vmd -eq 1 ]] || return 0
    step "Storage"
    timeouts="$(journalctl -k -b 0 --no-pager -q 2>/dev/null | grep -c 'nvme.*timeout' || true)"
    warn "The NVMe drive is behind Intel VMD (BIOS storage mode 'RAID On' / RST)."
    if [[ "${timeouts:-0}" -gt 0 ]]; then
        warn "This boot already logged ${timeouts} NVMe timeouts of 30 s each."
    fi
    note "Storage: the NVMe drive sits behind Intel VMD ('RAID On'). Linux can lose its interrupts, stalling disk requests for 30 s (slow boot, apps hanging). The fix is BIOS storage mode 'AHCI/NVMe' (on a Dell Pro Max 16: boot 7.5 min -> 40 s). First make sure Secure Boot trusts the Microsoft UEFI CA (see the Secure Boot note, or README section 16): a BIOS change that switched 'Enable Microsoft UEFI CA' off is what stopped that machine booting the first time. Setting storage back to 'RAID On' undoes the switch. A Windows install on the same disk needs preparing first. Check afterwards: journalctl -b -k | grep 'nvme.*timeout' should print nothing."
}

# Secure Boot off is easy to leave behind after BIOS changes. Ubuntu's shim is
# signed with Microsoft's third-party UEFI CA; Dell's "Enable Microsoft UEFI
# CA" setting (which other BIOS changes can flip) removes it, and Secure Boot
# then refuses to start Ubuntu, so check for it before suggesting Secure Boot.
check_secure_boot() {
    have mokutil || return 0
    local state ca=0
    state="$(mokutil --sb-state 2>/dev/null || true)"
    grep -qiE 'Microsoft Corporation UEFI CA|Microsoft UEFI CA 2023' \
        <<<"$(mokutil --db 2>/dev/null || true)" && ca=1
    grep -qi 'SecureBoot disabled' <<<"$state" || return 0
    step "Secure Boot"
    warn "Secure Boot is off."
    if [[ $ca -eq 0 ]]; then
        warn "The firmware does not trust Microsoft's UEFI CA, which signs Ubuntu's bootloader."
        note "Secure Boot is off, and the firmware does not trust the Microsoft UEFI CA that signs Ubuntu's bootloader, so turning Secure Boot on as things stand stops Ubuntu booting. In the BIOS (F2, Secure Boot): turn 'Enable Microsoft UEFI CA' on, then Secure Boot on. Check: mokutil --db | grep Subject shows a 'Microsoft Corporation UEFI CA' line."
    else
        note "Secure Boot is off. The firmware trusts the Microsoft UEFI CA that signs Ubuntu's bootloader, so it is safe to turn Secure Boot back on in the BIOS."
    fi
}

# ============================================================================
#  6. GTK / QT LOOK
# ============================================================================
apply_gtk_theme() {
    [[ $GTK_THEME -eq 1 ]] || { info "Leaving GTK/GNOME theme alone (--no-gtk-theme)."; return 0; }
    step "GTK and Qt theme"

    # These are the same dconf keys GNOME uses, so GNOME goes dark too.
    if have gsettings; then
        if have dconf; then
            dconf dump /org/gnome/desktop/interface/ >"$BACKUP_DIR/gnome-interface.dconf" 2>/dev/null || true
        fi
        gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'      2>/dev/null || true
        gsettings set org.gnome.desktop.interface gtk-theme    'Adwaita-dark'     2>/dev/null || true
        gsettings set org.gnome.desktop.interface icon-theme   'Papirus-Dark'     2>/dev/null || true
        gsettings set org.gnome.desktop.interface cursor-theme "$CURSOR_THEME"    2>/dev/null || true
        gsettings set org.gnome.desktop.interface cursor-size  24                 2>/dev/null || true
        ok "GTK: dark, Papirus-Dark icons, ${CURSOR_THEME} cursor"
        note "GNOME shares these settings, so it went dark too. The old values are in ${BACKUP_DIR/#$HOME/\~}/gnome-interface.dconf (dconf load /org/gnome/desktop/interface/ < that file)."
    fi

    printf '[Settings]\ngtk-application-prefer-dark-theme=1\ngtk-theme-name=Adwaita-dark\ngtk-icon-theme-name=Papirus-Dark\ngtk-cursor-theme-name=%s\ngtk-cursor-theme-size=24\ngtk-font-name=Sans 10\n' \
        "$CURSOR_THEME" | write_cfg "$HOME/.config/gtk-3.0/settings.ini"

    if [[ -f /usr/share/qt6ct/colors/darker.conf ]]; then
        printf '[Appearance]\ncolor_scheme_path=/usr/share/qt6ct/colors/darker.conf\ncustom_palette=true\nicon_theme=Papirus-Dark\nstyle=Fusion\n' \
            | write_cfg "$HOME/.config/qt6ct/qt6ct.conf"
    fi
}

# ============================================================================
#  7. SUMMARY
# ============================================================================
summary() {
    step "Checking the result"
    local b miss=0
    for b in Hyprland hyprlock hypridle hyprpaper waybar rofi swaync wlogout kitty cliphist grim slurp fastfetch code obsidian; do
        if have "$b"; then printf '    %-12s %sok%s\n' "$b" "$C_GREEN" "$C_RESET"
        else printf '    %-12s %sMISSING%s\n' "$b" "$C_RED" "$C_RESET"; miss=1; fi
    done
    [[ -f "$HYPRBARS_SO" ]] && printf '    %-12s %sok%s\n' "hyprbars" "$C_GREEN" "$C_RESET" \
                            || printf '    %-12s %sMISSING%s (no title bars)\n' "hyprbars" "$C_RED" "$C_RESET"

    [[ ${#MISSING_PKGS[@]} -gt 0 ]] && warn "Not in the archive: ${MISSING_PKGS[*]}"
    [[ ${#FAILED_PKGS[@]}  -gt 0 ]] && err  "Failed to install: ${FAILED_PKGS[*]}"

    if [[ ${#NOTES[@]} -gt 0 ]]; then
        echo; echo "  ${C_BOLD}Notes${C_RESET}"
        local n; for n in "${NOTES[@]}"; do echo "    - $n"; done
    fi

    cat <<FINAL

${C_ACC}------------------------------------------------------------${C_RESET}
  Done$([[ $miss -eq 1 ]] && echo " (with missing pieces - see above)")
${C_ACC}------------------------------------------------------------${C_RESET}

  Log out, click the gear on the login screen, choose ${C_BOLD}Hyprland${C_RESET}.

  Mouse                                Keys
  drag a title bar     move            Super+Space     apps
  double-click bar     maximise        Super+Return    terminal
  drag any edge        resize          Super+Q         close
  dock (bottom)        apps, windows   Alt+Tab         next window
  Ubuntu logo (bar)    apps            Super+Tab       last window
  bell (bar)           notifications   Super+W         pick a window
  power icon (bar)     power menu      Super+T         float/tile
  scroll workspaces    switch          Super+V         clipboard
  3-finger swipe       switch          Super+X / L     power / lock
                                       Super+/         every shortcut

  Monitors:         nwg-displays (drag screens around; also in the bell panel)
  Your own tweaks:  ~/.config/hypr/user.conf   (never overwritten)
  Backups:          ${BACKUP_DIR/#$HOME/\~}

FINAL
}

main() {
    parse_args "$@"
    trap 'on_err "$LINENO"' ERR
    preflight
    install_packages
    install_apps
    setup_gpu
    check_storage
    check_secure_boot
    setup_font
    write_configs
    fix_user_services
    apply_gtk_theme
    summary
}

# Sourcing the file (for testing) defines everything without running it.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
