#!/usr/bin/env bash
# ============================================================================
#  Embedded Reverse-Engineering Toolkit Installer
#  ---------------------------------------------------------------------------
#  Target : Kali Linux Rolling, or Ubuntu 26.04 LTS. Kali packages nearly all
#           of it; on Ubuntu the few tools it lacks (rizin, Cutter, ImHex,
#           Detect It Easy, ropper) come from upstream builds instead.
#           Shares Ghidra and pipx tools with install-android-re.sh.
#  Goal   : A complete embedded/firmware RE workstation, installed idempotently
#           on top of whatever you already have.
#
#  Nothing is uninstalled. Nothing already present is reinstalled. Every item
#  is detected first and reported as "already present" or "installed now".
#  Re-running this script is always safe and is the intended way to top up
#  after a Kali upgrade.
#
#  Your ~/.gdbinit is NOT modified unless you pass --set-default. GEF and
#  pwndbg are installed side by side and exposed as `gdb-gef` / `gdb-pwndbg`
#  wrappers, so they can never fight over one init file.
#
#  Usage:
#      chmod +x install-re-tools.sh
#      ./install-re-tools.sh --check          # report state, change nothing
#      ./install-re-tools.sh                  # default groups, interactive
#      ./install-re-tools.sh -y               # assume yes to all prompts
#      ./install-re-tools.sh --all            # everything incl. heavy extras
#      ./install-re-tools.sh --only firmware,emulation
#      ./install-re-tools.sh --skip hardware
#      ./install-re-tools.sh --set-default gef
#      ./install-re-tools.sh --help
# ============================================================================

set -Eeuo pipefail

RETOOLS_VERSION="1.0"

# Where everything that is not an apt package lives. One directory, so the
# whole toolkit can be removed with a single rm -rf if you ever want it gone.
RE_ROOT="${RE_ROOT:-$HOME/.re-tools}"
RE_VENV="$RE_ROOT/venv"              # angr / qiling / lief / capstone / ...
RE_BIN="$HOME/.local/bin"            # wrapper scripts land here

# Wrappers and pipx apps land in $RE_BIN. Put it on this run's PATH up front so
# every "is it installed?" check - including --check - can see them, even when
# the calling shell does not have it (zsh never reads ~/.profile, which is
# where Ubuntu adds it). ORIG_PATH keeps the caller's PATH for the warning.
ORIG_PATH="$PATH"
case ":$PATH:" in *":$RE_BIN:"*) ;; *) export PATH="$RE_BIN:$PATH" ;; esac
GHIDRA_SCRIPTS="$HOME/ghidra_scripts" # Ghidra auto-loads this path
STAGE="$RE_ROOT/staged"              # downloads that need manual install steps

# ---------------------------------------------------------------------------
# Groups
# ---------------------------------------------------------------------------
#   core       gdb-multiarch, GEF, pwndbg, rr, binutils, QEMU user-mode,
#              gdbserver-up (static gdbserver onto a device)
#   firmware   binwalk, unblob, sasquatch, jefferson, ubi_reader, fs tools,
#              clang + lld, re-emu (one binary under QEMU, contained, NVRAM faked)
#   emulation  QEMU system, Qiling, (FirmAE staged)
#   exploit    pwntools, ropper, ROPgadget, checksec, angr, pwninit, seccomp-tools
#   ghidra     ret-sync, SVD-Loader, PyGhidra launcher, BinDiff (staged)
#   extras     frida, floss, rizin/cutter, afl++, LIEF, yara, ImHex, Detect It Easy
#   hardware   flashrom, openocd, minicom, picocom, sigrok, esptool,
#              uart-up (console speed + log), flash-dump (SPI read x2, compared)
#   emba       EMBA firmware analyser (Docker, several GB) — opt-in only
#
# Default = core,firmware,emulation,exploit,ghidra
# --all     = every group above, including hardware and emba
# ---------------------------------------------------------------------------
ALL_GROUPS=(core firmware emulation exploit ghidra extras hardware emba)
DEFAULT_GROUPS=(core firmware emulation exploit ghidra)

ASSUME_YES=0
DRY_RUN=0
CHECK_ONLY=0
SET_DEFAULT_GDB=""
ONLY_GROUPS=""
SKIP_GROUPS=""

usage() {
    cat <<'USAGE'
Embedded RE Toolkit Installer

  -y, --yes               Assume "yes" for every prompt (non-interactive).
      --check             Detect and report what is present. Changes nothing.
                          Run this first if you already have tools installed.
      --dry-run           Show every action without performing it.
      --all               Install every group, including hardware and EMBA.
      --only  <a,b,c>     Install only these groups.
      --skip  <a,b,c>     Install the defaults except these groups.
      --python <exe>      Interpreter for the RE venv and as the pipx default.
                          Defaults to "python3". Use this when Kali's default
                          Python is newer than the wheels for angr, qiling or
                          ropper — e.g. --python python3.13.
      --set-default <x>   Point ~/.gdbinit at "gef", "pwndbg" or "none".
                          Backed up first. Omitted = ~/.gdbinit left alone and
                          you use the gdb-gef / gdb-pwndbg wrappers instead.
  -h, --help              Show this help.

Groups:
  core       gdb-multiarch, GEF, pwndbg, rr, binutils-multiarch, QEMU user-mode
  firmware   binwalk, unblob, sasquatch, jefferson, ubi_reader, squashfs, mtd
  emulation  QEMU system emulators, Qiling, FirmAE (staged, not auto-run)
  exploit    pwntools, ropper, ROPgadget, checksec, angr, one_gadget, pwninit,
             seccomp-tools
  ghidra     ret-sync, SVD-Loader, PyGhidra launcher, BinDiff (staged)
  extras     frida-tools, FLOSS, rizin, cutter, afl++, LIEF, yara, ImHex,
             Detect It Easy
  hardware   flashrom, openocd, minicom, picocom, sigrok, esptool, stm32flash
  emba       EMBA automated firmware analyser (Docker-based, large)

Examples:
  ./install-re-tools.sh --check
  ./install-re-tools.sh --only core,ghidra
  ./install-re-tools.sh --all -y
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)        ASSUME_YES=1 ;;
        --check)         CHECK_ONLY=1 ;;
        --dry-run)       DRY_RUN=1 ;;
        --all)           ONLY_GROUPS="$(IFS=,; echo "${ALL_GROUPS[*]}")" ;;
        --only)          [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; ONLY_GROUPS="$2"; shift ;;
        --only=*)        ONLY_GROUPS="${1#*=}" ;;
        --skip)          [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; SKIP_GROUPS="$2"; shift ;;
        --skip=*)        SKIP_GROUPS="${1#*=}" ;;
        --set-default)   [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; SET_DEFAULT_GDB="$2"; shift ;;
        --set-default=*) SET_DEFAULT_GDB="${1#*=}" ;;
        --python)        [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; RE_PYTHON="$2"; shift ;;
        --python=*)      RE_PYTHON="${1#*=}" ;;
        -h|--help)       usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Output helpers  (same palette as install-kali-rice.sh)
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

INSTALLED=(); ALREADY=(); FAILED=(); MISSING_PKGS=(); DEFERRED=()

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

# ---------------------------------------------------------------------------
#  Python interpreter selection
# ---------------------------------------------------------------------------
#  Kali rolling moves its default python3 to new releases very early — 3.14
#  landed while large parts of the RE ecosystem still had no wheels for it.
#  Packages with compiled extensions (ropper's keystone/capstone chain,
#  qiling's whole dependency tree) then fail to build, and the error looks
#  like a broken package rather than a missing wheel.
#
#  So: use the system python3 by default, but keep the newest OLDER minor
#  version as a fallback and retry there automatically. --python overrides.
# ---------------------------------------------------------------------------
RE_PYTHON="${RE_PYTHON:-python3}"
RE_PYTHON_FALLBACK=""

pick_python_fallback() {
    local cur_minor v
    cur_minor="$("$RE_PYTHON" -c 'import sys; print(sys.version_info[1])' 2>/dev/null || echo 99)"
    # Newest first, so we fall back as little as necessary.
    for v in 13 12 11 10; do
        [[ "$v" -ge "$cur_minor" ]] && continue
        if have "python3.$v"; then
            RE_PYTHON_FALLBACK="python3.$v"
            return 0
        fi
    done
    return 0
}

# Validate --set-default here rather than deep inside the core group, so a
# typo fails immediately instead of after twenty minutes of apt.
if [[ -n "$SET_DEFAULT_GDB" ]]; then
    case "$SET_DEFAULT_GDB" in
        gef|pwndbg|none) ;;
        *) err "--set-default takes gef, pwndbg or none (got '$SET_DEFAULT_GDB')"; exit 2 ;;
    esac
fi

run() {
    # run <command...>  — honours --dry-run
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  %s\n' "$C_YELLOW" "$C_RESET" "$*"
        return 0
    fi
    "$@"
}

# ---------------------------------------------------------------------------
# Detection helpers — the reason this script is safe to re-run
# ---------------------------------------------------------------------------
dpkg_have() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "^install ok installed$"
}

pipx_have() {
    [[ -d "$HOME/.local/share/pipx/venvs/$1" ]] || \
    [[ -d "$HOME/.local/pipx/venvs/$1" ]]
}

venv_have() {
    [[ -x "$RE_VENV/bin/python" ]] && \
        "$RE_VENV/bin/python" -c "import $1" >/dev/null 2>&1
}

git_repo_have() { [[ -d "$1/.git" ]]; }

# ---------------------------------------------------------------------------
# Group selection
# ---------------------------------------------------------------------------
in_list() {
    local needle="$1" hay="$2"
    [[ ",$hay," == *",$needle,"* ]]
}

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

# Validate group names early — a typo should not silently install nothing.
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

# ---------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------
cat <<BANNER

${C_ACC}============================================================${C_RESET}
${C_BOLD}    EMBEDDED RE TOOLKIT INSTALLER  v${RETOOLS_VERSION}${C_RESET}
${C_ACC}============================================================${C_RESET}

  Groups      ${SELECTED_CSV}
  Toolkit     ${RE_ROOT}
  Python env  ${RE_VENV}
  Wrappers    ${RE_BIN}

  Idempotent: everything already installed is detected and skipped.
  Nothing is uninstalled. ~/.gdbinit is untouched unless --set-default.

BANNER

# ===========================================================================
#                          PRE-FLIGHT
# ===========================================================================
step "Pre-flight checks"

if [[ ${EUID} -eq 0 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    err "You ran this with sudo from the account '${SUDO_USER}'."
    err ""
    err "This installs per-user tooling (a venv, GEF, pwndbg, Ghidra scripts)."
    err "Under sudo all of that lands in /root and your own account gets"
    err "nothing. Run it as yourself — it calls sudo only where it needs to:"
    err "    ./install-re-tools.sh"
    exit 1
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
    warn "Debian testing/sid will mostly work; some package names differ."
    [[ $CHECK_ONLY -eq 1 ]] || ask "Continue anyway?" "N" || { info "Aborted."; exit 1; }
fi

if ! have apt-get; then
    err "apt-get not found — this is not a Debian-family system."
    exit 1
fi

ARCH="$(dpkg --print-architecture 2>/dev/null || echo unknown)"
info "Host architecture: ${ARCH}"

pick_python_fallback
info "Python: $("$RE_PYTHON" -V 2>&1)${RE_PYTHON_FALLBACK:+  (fallback: $RE_PYTHON_FALLBACK)}"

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
#                          --check  (report and exit)
# ===========================================================================
report_line() {
    local label="$1" present="$2" detail="${3:-}"
    if [[ "$present" == "yes" ]]; then
        printf '    %-22s %sinstalled%s  %s\n' "$label" "$C_GREEN" "$C_RESET" "$detail"
    else
        printf '    %-22s %smissing%s    %s\n' "$label" "$C_YELLOW" "$C_RESET" "$detail"
    fi
}

check_bin()  { if have "$1";       then report_line "$2" yes "$(command -v "$1")"; else report_line "$2" no  "${3:-}"; fi; }
check_pkg()  { if dpkg_have "$1";  then report_line "$2" yes "apt: $1";            else report_line "$2" no  "apt: $1"; fi; }
check_dir()  { if [[ -e "$1" ]];   then report_line "$2" yes "$1";                 else report_line "$2" no  "$1"; fi; }
check_pipx() { if pipx_have "$1";  then report_line "$2" yes "pipx: $1";           else report_line "$2" no  "pipx: $1"; fi; }
check_mod()  { if venv_have "$1";  then report_line "$2" yes "venv: $1";           else report_line "$2" no  "venv: $1"; fi; }

if [[ $CHECK_ONLY -eq 1 ]]; then
    step "Current state of your RE toolchain"

    printf '\n  %sCore debugging%s\n' "$C_BOLD" "$C_RESET"
    check_bin  gdb              "gdb"
    check_bin  gdb-multiarch    "gdb-multiarch"
    check_dir  "$RE_ROOT/gef"   "GEF"
    check_dir  "$RE_ROOT/pwndbg" "pwndbg"
    check_bin  objdump          "binutils"
    check_pkg  binutils-multiarch "binutils-multiarch"
    check_bin  qemu-arm         "qemu-user"
    check_bin  gdbserver-up     "gdbserver-up"

    printf '\n  %sFirmware unpacking%s\n' "$C_BOLD" "$C_RESET"
    check_bin  binwalk          "binwalk"
    check_pipx unblob           "unblob"
    check_bin  sasquatch        "sasquatch"
    check_pipx jefferson        "jefferson"
    check_pipx ubi-reader       "ubi_reader"
    check_bin  unsquashfs       "squashfs-tools"
    check_bin  mkimage          "u-boot-tools"
    check_bin  upx              "upx (UPX unpacker)"

    printf '\n  %sEmulation%s\n' "$C_BOLD" "$C_RESET"
    check_bin  qemu-system-arm  "qemu-system-arm"
    check_bin  qemu-system-mips "qemu-system-mips"
    check_mod  qiling           "Qiling"
    check_dir  "$RE_ROOT/FirmAE" "FirmAE"
    check_bin  re-emu           "re-emu"

    printf '\n  %sExploitation%s\n' "$C_BOLD" "$C_RESET"
    check_bin  pwn              "pwntools"
    check_bin  ropper           "ropper"
    check_bin  ROPgadget        "ROPgadget"
    check_bin  checksec         "checksec"
    check_bin  pwninit          "pwninit"
    check_bin  seccomp-tools    "seccomp-tools"
    check_mod  angr             "angr"

    printf '\n  %sGhidra%s\n' "$C_BOLD" "$C_RESET"
    # install-android-re.sh puts Ghidra in ~/.android-re/ghidra (Ubuntu has no
    # package for it); this script uses that copy too.
    if ! have ghidraRun && [[ -x "$HOME/.android-re/ghidra/ghidraRun" ]]; then
        check_dir  "$HOME/.android-re/ghidra" "Ghidra"
    else
        check_bin  ghidraRun        "Ghidra"
    fi
    check_dir  "$GHIDRA_SCRIPTS" "ghidra_scripts dir"
    check_dir  "$GHIDRA_SCRIPTS/SVD-Loader" "SVD-Loader"
    check_dir  "$RE_ROOT/ret-sync" "ret-sync"
    check_bin  ghidra-py        "PyGhidra launcher"

    printf '\n  %sExtras%s\n' "$C_BOLD" "$C_RESET"
    check_pipx frida-tools      "frida-tools"
    check_pipx flare-floss      "FLOSS"
    check_bin  rizin            "rizin"
    check_bin  cutter           "Cutter"
    check_bin  afl-fuzz         "AFL++"
    check_bin  yara             "yara"
    check_bin  imhex            "ImHex"
    check_bin  diec             "Detect It Easy"
    check_mod  lief             "LIEF"

    printf '\n  %sHardware%s\n' "$C_BOLD" "$C_RESET"
    check_bin  flashrom         "flashrom"
    check_bin  openocd          "openocd"
    check_bin  picocom          "picocom"
    check_bin  uart-up          "uart-up"
    check_bin  flash-dump       "flash-dump"
    check_bin  sigrok-cli       "sigrok-cli"
    check_pipx esptool          "esptool"

    printf '\n  %sAutomated analysis%s\n' "$C_BOLD" "$C_RESET"
    check_dir  "$RE_ROOT/emba"  "EMBA"
    check_bin  docker           "Docker"

    printf '\n'
    info "Nothing was changed. Drop --check to install what is missing."
    exit 0
fi

# ===========================================================================
#                          APT PLUMBING
# ===========================================================================
pkg_available() {
    local cand
    # No "exit" in the awk: under pipefail it would close the pipe early,
    # SIGPIPE apt-cache, and fail the assignment. There is only ever one
    # Candidate line, so reading to EOF costs nothing and cannot race.
    cand="$(apt-cache policy "$1" 2>/dev/null | awk -F': ' '/Candidate:/{print $2}')"
    [[ -n "$cand" && "$cand" != "(none)" ]]
}

apt_install() {
    # apt_install <label> <pkg...>  — skips anything already installed
    local label="$1"; shift
    local p avail=() missing=() present=()

    for p in "$@"; do
        if dpkg_have "$p"; then
            present+=("$p")
        elif pkg_available "$p"; then
            avail+=("$p")
        else
            missing+=("$p")
        fi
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

    warn "apt returned an error installing the '$label' group."
    warn "Running the standard dpkg repair, then retrying…"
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
            info "  ok      $p"
            INSTALLED+=("$p")
        else
            err  "  FAILED  $p"
            FAILED+=("$p")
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
# Build prerequisites and directories
# ---------------------------------------------------------------------------
step "Base build environment"
apt_install "build" build-essential git curl wget jq pkg-config \
    python3 python3-dev python3-venv python3-pip pipx \
    zlib1g-dev liblzma-dev liblzo2-dev libbz2-dev libssl-dev libffi-dev

run mkdir -p "$RE_ROOT" "$RE_BIN" "$STAGE" "$GHIDRA_SCRIPTS"

# PATH sanity — the wrappers and pipx shims both live in ~/.local/bin
if ! printf '%s' ":$ORIG_PATH:" | grep -q ":$RE_BIN:"; then
    warn "$RE_BIN is not on your shell's PATH - adding it to your shell startup files."
    for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
        [[ -f "$rc" ]] || continue
        grep -q '\.local/bin' "$rc" && continue
        if [[ $DRY_RUN -eq 0 ]]; then
            printf '\n# Added by install-re-tools.sh: pipx apps and the RE wrappers live here.\nexport PATH="$HOME/.local/bin:$PATH"\n' >>"$rc"
            info "added ~/.local/bin to PATH in ${rc/#$HOME/\~}"
        fi
    done
    note "~/.local/bin was not on your PATH; it has been added to your shell startup files. Open a new terminal (or run: exec \$SHELL) for gdb-gef, pwninit, ghidra-py and the other tools to be found."
fi

if have pipx; then
    run pipx ensurepath >/dev/null 2>&1 || true
fi

# pipx_install <pipx-name> <spec> [extra args...]
pipx_install() {
    local name="$1" spec="$2"; shift 2
    if pipx_have "$name"; then
        skip "already present: $name (pipx)"
        ALREADY+=("$name")
        return 0
    fi
    if ! have pipx; then
        warn "pipx unavailable — skipping $name"
        FAILED+=("$name")
        return 0
    fi
    info "pipx install $spec"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  pipx install %s %s\n' "$C_YELLOW" "$C_RESET" "$spec" "$*"
        return 0
    fi
    if pipx install "$spec" "$@" >/dev/null 2>&1; then
        ok "$name installed"
        INSTALLED+=("$name")
        return 0
    fi

    # Most failures here are a missing wheel for a very new interpreter, not
    # a broken package. Retry once on the newest older Python before giving up.
    if [[ -n "$RE_PYTHON_FALLBACK" ]]; then
        warn "$name failed on $($RE_PYTHON -V 2>&1) — retrying on $RE_PYTHON_FALLBACK"
        if pipx install --python "$RE_PYTHON_FALLBACK" "$spec" "$@" >/dev/null 2>&1; then
            ok "$name installed (on $RE_PYTHON_FALLBACK)"
            INSTALLED+=("$name")
            note "$name was built against $RE_PYTHON_FALLBACK because the default Python has no wheel for it yet. Do not purge that interpreter — it is load-bearing for this tool."
            return 0
        fi
    fi

    # No older Python installed (Ubuntu 26.04 ships only 3.14): pipx 1.5+ can
    # fetch a standalone Python 3.13 just for this tool. Nothing system-wide
    # changes; it lives under pipx's own directory.
    if pipx install --help 2>/dev/null | grep -q -- '--fetch-missing-python'; then
        warn "$name failed on $($RE_PYTHON -V 2>&1) — retrying on a standalone Python 3.13"
        if pipx install --python 3.13 --fetch-missing-python "$spec" "$@" >/dev/null 2>&1; then
            ok "$name installed (on a pipx-managed Python 3.13)"
            INSTALLED+=("$name")
            return 0
        fi
    fi

    warn "pipx could not install $name. Run it by hand to see the error:"
    warn "    pipx install $spec"
    [[ -n "$RE_PYTHON_FALLBACK" ]] && \
        warn "    pipx install --python $RE_PYTHON_FALLBACK $spec"
    FAILED+=("$name")
}

# venv_pip <import-name> <pip-spec...>
venv_pip() {
    local mod="$1"; shift
    if venv_have "$mod"; then
        skip "already present: $mod (venv)"
        ALREADY+=("$mod")
        return 0
    fi
    info "venv: installing $*"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  %s/bin/pip install %s\n' "$C_YELLOW" "$C_RESET" "$RE_VENV" "$*"
        return 0
    fi
    if "$RE_VENV/bin/pip" install --upgrade "$@" >/dev/null 2>&1; then
        ok "$mod installed into the RE venv"
        INSTALLED+=("$mod")
        return 0
    fi

    warn "Could not install $mod into the venv."
    if [[ -n "$RE_PYTHON_FALLBACK" ]]; then
        warn "The venv uses $("$RE_VENV/bin/python" -V 2>&1). If this is a"
        warn "missing-wheel problem, rebuild the venv on an older interpreter:"
        warn "    rm -rf $RE_VENV"
        warn "    RE_PYTHON=$RE_PYTHON_FALLBACK ./install-re-tools.sh --only exploit"
    fi
    FAILED+=("$mod")
}

ensure_venv() {
    [[ -x "$RE_VENV/bin/python" ]] && return 0
    info "Creating the RE Python environment at $RE_VENV ($RE_PYTHON)"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  %s -m venv %s\n' "$C_YELLOW" "$C_RESET" "$RE_PYTHON" "$RE_VENV"
        return 0
    fi
    # --system-site-packages: on Kali's newest Python, some compiled packages
    # (pwntools' dependencies among them) have no wheels yet and fail to build
    # with pip, while Kali packages them for apt. This lets the venv see those
    # apt builds; anything pip-installed here still takes precedence.
    "$RE_PYTHON" -m venv --system-site-packages "$RE_VENV"
    "$RE_VENV/bin/pip" install --upgrade pip wheel setuptools >/dev/null 2>&1 || true
    ok "RE venv created"
}
# Venvs from earlier runs were made without system packages; open them up so
# they also see Kali's apt-installed Python modules.
if [[ -f "$RE_VENV/pyvenv.cfg" ]] && grep -q '^include-system-site-packages = false' "$RE_VENV/pyvenv.cfg" \
   && [[ $DRY_RUN -eq 0 ]]; then
    sed -i 's/^include-system-site-packages = false/include-system-site-packages = true/' "$RE_VENV/pyvenv.cfg"
fi

# git_clone_or_pull <url> <dest> <label>
git_clone_or_pull() {
    local url="$1" dest="$2" label="$3"
    if git_repo_have "$dest"; then
        skip "already present: $label — updating"
        ALREADY+=("$label")
        if [[ $DRY_RUN -eq 0 ]]; then
            git -C "$dest" pull --ff-only >/dev/null 2>&1 \
                || warn "$label: could not fast-forward (local changes?). Left as-is."
        fi
        return 0
    fi
    info "Cloning $label"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  git clone %s %s\n' "$C_YELLOW" "$C_RESET" "$url" "$dest"
        return 0
    fi
    if git clone --depth 1 "$url" "$dest" >/dev/null 2>&1; then
        ok "$label cloned to $dest"
        INSTALLED+=("$label")
    else
        warn "Could not clone $label from $url"
        FAILED+=("$label")
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Upstream-release fallbacks, for tools Kali packages but Ubuntu and Debian do
# not. Every download is checked against the SHA-256 GitHub publishes for it;
# if GitHub publishes none, it is used anyway with a warning (see sha_ok).
# ---------------------------------------------------------------------------
# gh_asset <owner/repo> <regex>  ->  "<url> <sha256>" from the latest release
gh_asset() {
    local json
    json="$(curl -fsSL "https://api.github.com/repos/$1/releases/latest" 2>/dev/null || true)"
    jq -r --arg re "$2" '[.assets[] | select(.name | test($re))][0]
        | select(. != null) | .browser_download_url + " " + ((.digest // "") | sub("^sha256:"; ""))' \
        <<<"$json" 2>/dev/null || true
}

# fetch_asset <owner/repo> <regex> <dest>  -> 0 when downloaded and verified
fetch_asset() {
    local url="" sha=""
    read -r url sha <<<"$(gh_asset "$1" "$2")"
    [[ -n "$url" ]] || return 1
    curl -fsSL --retry 3 "$url" -o "$3" || return 1
    if ! sha_ok "$3" "$sha" "${1##*/}"; then
        rm -f "$3"; return 1
    fi
}

# install_appimage <owner/repo> <regex> <command>
install_appimage() {
    local repo="$1" re="$2" cmd="$3" img="$RE_ROOT/appimages/$3.AppImage"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  fetch %s AppImage -> %s\n' "$C_YELLOW" "$C_RESET" "$cmd" "$img"
        return 0
    fi
    if [[ "$(uname -m)" != "x86_64" ]]; then
        warn "No $cmd AppImage for $(uname -m) - skipped"; FAILED+=("$cmd"); return 0
    fi
    # AppImages mount themselves through FUSE 2.
    if pkg_available libfuse2t64; then apt_install "appimage" libfuse2t64
    else apt_install "appimage" libfuse2; fi
    mkdir -p "$(dirname "$img")" "$RE_BIN"
    if fetch_asset "$repo" "$re" "$img.part"; then
        mv -f "$img.part" "$img"
        chmod 755 "$img"
        printf '#!/usr/bin/env bash\n# re-tools-wrapper: %s (upstream AppImage)\nexec %q "$@"\n' \
            "$cmd" "$img" >"$RE_BIN/$cmd"
        chmod 755 "$RE_BIN/$cmd"
        ok "$cmd -> $img"
        INSTALLED+=("$cmd")
    else
        rm -f "$img.part"
        warn "Could not fetch $cmd from $repo (or its checksum did not match)"
        FAILED+=("$cmd")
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
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  set Theme=File:%s in %s\n' "$C_YELLOW" "$C_RESET" "$target" "$prefs"
        return 0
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

# re-emu, gdbserver-up, uart-up and flash-dump live in their own repository,
# github.com/BinaryWraith/re-emu. It's cloned once into $RE_ROOT/re-emu-src
# (and updated on re-runs); each group installs its helper with the repo's
# own install.sh. That leaves identical copies alone, updates older ones and
# never touches a file of the same name that isn't its own.
RE_EMU_URL="https://github.com/BinaryWraith/re-emu.git"
RE_EMU_SRC="$RE_ROOT/re-emu-src"
RE_EMU_READY=""
install_re_emu_helper() {
    local helper="$1"
    if [[ -z "$RE_EMU_READY" ]]; then
        if git_clone_or_pull "$RE_EMU_URL" "$RE_EMU_SRC" "re-emu repository"; then
            RE_EMU_READY=yes
        else
            RE_EMU_READY=no
            warn "The re-emu repository is private: log in first with 'gh auth login'"
            warn "(git then uses that login), and re-run this script."
        fi
    fi
    [[ "$RE_EMU_READY" == yes ]] || { FAILED+=("$helper"); return 0; }
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  %s/install.sh %s\n' "$C_YELLOW" "$C_RESET" "$RE_EMU_SRC" "$helper"
        return 0
    fi
    if RE_BIN="$RE_BIN" RE_ROOT="$RE_ROOT" "$RE_EMU_SRC/install.sh" "$helper"; then
        INSTALLED+=("$helper")
    else
        FAILED+=("$helper")
    fi
}

# ===========================================================================
#  GROUP: core — the debugging stack
# ===========================================================================
if want core; then
    step "Core: multi-architecture debugging"

    apt_install "gdb" gdb gdb-multiarch binutils binutils-multiarch \
        ltrace strace patchelf file xxd bsdmainutils

    # QEMU user-mode: run a single ARM/MIPS/RISC-V binary on x86.
    # Kali (trixie) and Ubuntu 26.04 merged qemu-user-static into qemu-user,
    # whose binaries are plain qemu-arm, qemu-mipsel... ; older releases still
    # split them. apt_install skips whichever names this release lacks.
    apt_install "qemu-user" qemu-user qemu-user-static qemu-user-binfmt binfmt-support \
        qemu-utils

    if have qemu-arm || have qemu-arm-static; then
        ok "qemu-user present — cross-arch binaries will run natively"
    fi

    # -- rr: record a run once, then replay it - forwards AND backwards - in
    #    gdb as often as you like. A crash you only hit once is caught for good.
    step "Core: rr (record and replay)"
    apt_install "rr" rr
    if have rr; then
        PARANOID="$(cat /proc/sys/kernel/perf_event_paranoid 2>/dev/null || echo 2)"
        if [[ "$PARANOID" -gt 1 ]]; then
            note "rr needs CPU performance counters: kernel.perf_event_paranoid is $PARANOID and must be 1 or lower. For this boot: sudo sysctl kernel.perf_event_paranoid=1. Permanently: echo 'kernel.perf_event_paranoid = 1' | sudo tee /etc/sysctl.d/60-rr.conf. In a VMware VM, also tick 'Virtualize CPU performance counters' under VM Settings > Processors, or rr refuses to record."
        fi
    fi

    # -- GEF -----------------------------------------------------------------
    step "Core: GEF"
    git_clone_or_pull "https://github.com/hugsy/gef.git" "$RE_ROOT/gef" "GEF" || true

    # -- pwndbg --------------------------------------------------------------
    step "Core: pwndbg"
    # The marker is written only when setup.sh succeeds, so a clone whose setup
    # failed is set up again on the next run instead of passing as installed.
    PWNDBG_OK="$RE_ROOT/pwndbg/.re-tools-setup-ok"
    if git_repo_have "$RE_ROOT/pwndbg" && [[ -f "$PWNDBG_OK" ]]; then
        skip "already present: pwndbg"
        ALREADY+=("pwndbg")
    else
        # pwndbg's setup.sh appends to ~/.gdbinit. Back it up first so the
        # wrapper-based setup below stays the source of truth.
        if [[ -f "$HOME/.gdbinit" && $DRY_RUN -eq 0 ]]; then
            cp -a "$HOME/.gdbinit" "$HOME/.gdbinit.bak.$(date +%Y%m%d-%H%M%S)"
            info "Backed up your existing ~/.gdbinit"
        fi
        if git_clone_or_pull "https://github.com/pwndbg/pwndbg.git" "$RE_ROOT/pwndbg" "pwndbg"; then
            if [[ $DRY_RUN -eq 0 ]]; then
                info "Running pwndbg setup.sh (this pulls its own dependencies)…"
                if (cd "$RE_ROOT/pwndbg" && ./setup.sh </dev/null) >/dev/null 2>&1; then
                    : >"$PWNDBG_OK"
                    ok "pwndbg set up"
                else
                    warn "pwndbg setup.sh failed. The wrapper may not work."
                    warn "Run it by hand to see why: cd $RE_ROOT/pwndbg && ./setup.sh"
                    FAILED+=("pwndbg-setup")
                fi
            fi
        fi
    fi

    # -- Wrappers ------------------------------------------------------------
    # Keeping GEF and pwndbg in separate wrappers is the whole point: one
    # ~/.gdbinit cannot load both without them fighting over the same hooks.
    step "Core: gdb wrappers"

    GDB_BIN="gdb"
    have gdb-multiarch && GDB_BIN="gdb-multiarch"

    # Ours already and identical: leave it. Ours but different: this script
    # has a newer version, so replace it (otherwise fixes never land).
    # Someone else's file of the same name: leave it alone.
    write_wrapper() {
        local path="$1" content="$2" label="$3" verb="installed"
        if [[ -f "$path" ]] && grep -q "re-tools-wrapper" "$path" 2>/dev/null; then
            if [[ "$(cat "$path")" == "$content" ]]; then
                skip "already present: $label"
                ALREADY+=("$label")
                return 0
            fi
            verb="updated"
        elif [[ -e "$path" ]]; then
            warn "$path exists and is not one of this script's wrappers - left alone"
            FAILED+=("$label")
            return 0
        fi
        if [[ $DRY_RUN -eq 1 ]]; then
            printf '    %s[dry]%s  write %s\n' "$C_YELLOW" "$C_RESET" "$path"
            return 0
        fi
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$content" > "$path"
        chmod +x "$path"
        ok "$label $verb -> $path"
        INSTALLED+=("$label")
    }

    # A wrapper is only written for a frontend that is really there: one
    # pointing at a clone that failed would pass the final check as installed.
    if [[ -f "$RE_ROOT/gef/gef.py" || $DRY_RUN -eq 1 ]]; then
        write_wrapper "$RE_BIN/gdb-gef" \
"#!/usr/bin/env bash
# re-tools-wrapper: gdb + GEF, isolated from ~/.gdbinit
exec ${GDB_BIN} -q -nx -ex 'source ${RE_ROOT}/gef/gef.py' \"\$@\"" \
            "gdb-gef"
    else
        warn "GEF is not in $RE_ROOT/gef (clone failed?) - no gdb-gef wrapper written. Re-run to retry."
        FAILED+=("gdb-gef")
    fi

    if [[ -f "$RE_ROOT/pwndbg/gdbinit.py" || $DRY_RUN -eq 1 ]]; then
        write_wrapper "$RE_BIN/gdb-pwndbg" \
"#!/usr/bin/env bash
# re-tools-wrapper: gdb + pwndbg, isolated from ~/.gdbinit
exec ${GDB_BIN} -q -nx -ex 'source ${RE_ROOT}/pwndbg/gdbinit.py' \"\$@\"" \
            "gdb-pwndbg"
    else
        warn "pwndbg is not in $RE_ROOT/pwndbg (clone failed?) - no gdb-pwndbg wrapper written. Re-run to retry."
        FAILED+=("gdb-pwndbg")
    fi

    # Convenience: attach to a QEMU user-mode gdbstub in one command.
    write_wrapper "$RE_BIN/re-attach" \
"#!/usr/bin/env bash
# re-tools-wrapper: attach GEF to a qemu-user gdbstub
#   usage: re-attach <binary> [port] [rootfs]   (default port 1234)
#   rootfs: the firmware's root filesystem, so gdb loads the firmware's own
#   shared libraries (and their symbols) rather than the host's.
#   re-emu -g PORT prints this command ready to paste.
set -euo pipefail
BIN=\"\${1:?usage: re-attach <binary> [port] [rootfs]}\"
PORT=\"\${2:-1234}\"
ARGS=()
[[ -n \"\${3:-}\" ]] && ARGS+=(-ex \"set sysroot \$3\")
exec ${RE_BIN}/gdb-gef \"\${ARGS[@]}\" \\
    -ex \"file \$BIN\" \\
    -ex \"target remote localhost:\$PORT\"" \
        "re-attach"

    # -- gdbserver-up: gdbserver onto a real device (SSH or serial) -----------
    # It builds a static gdbserver per CPU on first use (GNU's gdb source,
    # Bootlin's musl toolchain), which needs a host compiler, make and xz.
    step "Core: gdbserver-up (debug a program on a real device)"
    apt_install "gdbserver-up deps" build-essential xz-utils
    install_re_emu_helper gdbserver-up

    # -- Optional ~/.gdbinit default ----------------------------------------
    if [[ -n "$SET_DEFAULT_GDB" ]]; then
        if [[ -f "$HOME/.gdbinit" && $DRY_RUN -eq 0 ]]; then
            cp -a "$HOME/.gdbinit" "$HOME/.gdbinit.bak.$(date +%Y%m%d-%H%M%S)"
            info "Backed up ~/.gdbinit"
        fi

        case "$SET_DEFAULT_GDB" in
            gef)
                run bash -c "printf 'source %s/gef/gef.py\n' '$RE_ROOT' > '$HOME/.gdbinit'"
                ok "~/.gdbinit now loads GEF by default" ;;
            pwndbg)
                run bash -c "printf 'source %s/pwndbg/gdbinit.py\n' '$RE_ROOT' > '$HOME/.gdbinit'"
                ok "~/.gdbinit now loads pwndbg by default" ;;
            none)
                run rm -f "$HOME/.gdbinit"
                ok "~/.gdbinit removed — plain gdb is the default again" ;;
        esac
    else
        note "~/.gdbinit was left alone. Use 'gdb-gef' or 'gdb-pwndbg' to pick a frontend per session, or re-run with --set-default gef to make one the default."
    fi
fi

# ===========================================================================
#  GROUP: firmware — unpacking
# ===========================================================================
if want firmware; then
    step "Firmware: extraction and filesystem tools"

    # libmagic1 was renamed libmagic1t64 in the 64-bit time_t transition, so
    # ask for whichever this release actually has rather than warning about
    # a package that was only ever renamed.
    LIBMAGIC="libmagic1"
    pkg_available libmagic1t64 && LIBMAGIC="libmagic1t64"

    apt_install "firmware" binwalk squashfs-tools squashfs-tools-ng \
        mtd-utils u-boot-tools device-tree-compiler cpio cabextract clang lld 7zip \
        p7zip-full unar lzop zstd e2fsprogs \
        "$LIBMAGIC" android-sdk-libsparse-utils erofs-utils upx-ucl

    # unblob: better extraction correctness than binwalk on modern images.
    step "Firmware: unblob"
    pipx_install unblob unblob --include-deps

    # jefferson (JFFS2) and ubi_reader (UBIFS) — binwalk shells out to these.
    step "Firmware: JFFS2 / UBIFS extractors"
    pipx_install jefferson jefferson
    pipx_install ubi-reader ubi_reader

    # sasquatch: unsquashfs patched for vendor-mangled SquashFS headers.
    # Not packaged anywhere — built from source, and allowed to fail.
    step "Firmware: sasquatch"
    if have sasquatch; then
        skip "already present: sasquatch ($(command -v sasquatch))"
        ALREADY+=("sasquatch")
    else
        # Upstream publishes .deb builds now; the from-source build.sh patches
        # old squashfs-tools code that newer gcc refuses to compile.
        SQ_ARCH="$(dpkg --print-architecture)"
        SQ_JSON="$(curl -fsSL https://api.github.com/repos/onekey-sec/sasquatch/releases/latest 2>/dev/null || true)"
        SQ_URL="$(jq -r --arg a "$SQ_ARCH" '.assets[] | select(.name | test("^sasquatch_.*_" + $a + "\\.deb$")) | .browser_download_url' <<<"$SQ_JSON" 2>/dev/null | head -1 || true)"
        SQ_SHA="$(jq -r --arg a "$SQ_ARCH" '.assets[] | select(.name | test("^sasquatch_.*_" + $a + "\\.deb$")) | .digest // ""' <<<"$SQ_JSON" 2>/dev/null | head -1 || true)"
        SQ_SHA="${SQ_SHA#sha256:}"
        SQ_DEB="$(mktemp --suffix=.deb)"
        if [[ $DRY_RUN -eq 1 ]]; then
            printf '    %s[dry]%s  install sasquatch .deb from GitHub\n' "$C_YELLOW" "$C_RESET"
        elif [[ -n "$SQ_URL" ]] && curl -fsSL --retry 3 "$SQ_URL" -o "$SQ_DEB" \
             && sha_ok "$SQ_DEB" "$SQ_SHA" "sasquatch" \
             && $SUDO env "${APT_ENV[@]}" apt-get install -y "$SQ_DEB" >/dev/null 2>&1; then
            ok "sasquatch installed from the upstream .deb"
            INSTALLED+=("sasquatch")
        fi
        rm -f "$SQ_DEB"
    fi
    if ! have sasquatch && [[ $DRY_RUN -eq 0 ]]; then
        apt_install "sasquatch-deps" build-essential liblzma-dev liblzo2-dev \
            zlib1g-dev libzstd-dev
        if git_clone_or_pull "https://github.com/onekey-sec/sasquatch.git" \
                             "$STAGE/sasquatch" "sasquatch source"; then
            if [[ $DRY_RUN -eq 0 ]]; then
                info "Building sasquatch…"
                if (cd "$STAGE/sasquatch" && ./build.sh) >/dev/null 2>&1; then
                    ok "sasquatch built and installed"
                    INSTALLED+=("sasquatch")
                else
                    warn "sasquatch build failed — not fatal, binwalk still works"
                    warn "Retry by hand: cd $STAGE/sasquatch && ./build.sh"
                    FAILED+=("sasquatch")
                fi
            fi
        fi
    fi

    # re-emu: one firmware binary under qemu-user, contained in its rootfs,
    # with a preload library (NVRAM answers, loopback-only binds) built for
    # its CPU (clang + lld above). From the re-emu repository.
    step "Firmware: re-emu (run a firmware binary under QEMU)"
    install_re_emu_helper re-emu
    # Contained mode runs programs the firmware starts through the kernel's
    # QEMU handler; Ubuntu ships that separately from qemu-user.
    pkg_available qemu-user-binfmt && apt_install "re-emu deps" qemu-user-binfmt
fi

# ===========================================================================
#  GROUP: emulation
# ===========================================================================
if want emulation; then
    step "Emulation: QEMU system emulators"

    apt_install "qemu-system" qemu-system-arm qemu-system-mips \
        qemu-system-ppc qemu-system-misc qemu-system-x86 \
        bridge-utils iproute2

    step "Emulation: Qiling framework"
    # Qiling's python-fx dependency pins Pillow < 11, which has no wheel for
    # the newest Python (3.14 on Ubuntu 26.04 and Kali), so pip compiles it.
    # These are the headers that build needs.
    apt_install "qiling-deps" libjpeg-dev zlib1g-dev
    ensure_venv
    venv_pip qiling qiling

    step "Emulation: FirmAE"
    if [[ -d "$RE_ROOT/FirmAE" ]]; then
        skip "already present: FirmAE ($RE_ROOT/FirmAE)"
        ALREADY+=("FirmAE")
    else
        warn "FirmAE emulates whole router/IoT firmware images."
        warn "Its own ./download.sh pulls several GB and needs PostgreSQL."
        warn "This script clones it but does NOT run the installer for you."
        if ask "Clone FirmAE now?" "N"; then
            git_clone_or_pull "https://github.com/pr0v3rbs/FirmAE.git" \
                              "$RE_ROOT/FirmAE" "FirmAE" || true
            note "FirmAE is cloned but not set up. Finish it deliberately: cd $RE_ROOT/FirmAE && ./download.sh && ./install.sh — read both scripts first, they modify system services (PostgreSQL, network bridges)."
        else
            skip "FirmAE not cloned"
            DEFERRED+=("FirmAE — git clone https://github.com/pr0v3rbs/FirmAE.git")
        fi
    fi
fi

# ===========================================================================
#  GROUP: exploit
# ===========================================================================
if want exploit; then
    step "Exploitation: pwntools and gadget finders"

    # ROPgadget is packaged as "ropgadget" on some releases and
    # "python3-ropgadget" on others. libkeystone-dev is not in Kali at all —
    # the pip keystone-engine wheel covers it, so it is not requested here.
    ROPGADGET_PKG="ropgadget"
    pkg_available python3-ropgadget && ROPGADGET_PKG="python3-ropgadget"

    apt_install "exploit" python3-pwntools "$ROPGADGET_PKG" checksec \
        libcapstone-dev || true

    # Kali sometimes names it 'python3-pwntools', sometimes not packaged.
    if ! have pwn && ! python3 -c "import pwn" >/dev/null 2>&1; then
        warn "pwntools not available from apt — installing via pipx"
        pipx_install pwntools pwntools
    else
        ok "pwntools importable"
    fi

    step "Exploitation: ropper"
    # Kali packages ropper; its pip build needs keystone, which fails to
    # compile on Kali's newest Python. pipx is only the fallback.
    if have ropper; then
        skip "already present: ropper ($(command -v ropper))"; ALREADY+=("ropper")
    elif pkg_available ropper; then
        apt_install "ropper" ropper
    else
        pipx_install ropper ropper
    fi

    step "Exploitation: angr"
    ensure_venv
    venv_pip angr angr

    step "Exploitation: supporting libraries"
    venv_pip capstone capstone
    venv_pip unicorn unicorn
    venv_pip keystone keystone-engine
    venv_pip elftools pyelftools
    venv_pip pwn pwntools

    # one_gadget and seccomp-tools are Ruby gems. Kali always has Ruby
    # (Metasploit needs it); a fresh Ubuntu does not, so add it. ruby-dev
    # builds seccomp-tools' C extension. Gems install system-wide, hence $SUDO.
    have gem || apt_install "ruby" ruby ruby-dev
    if have gem; then
        if have one_gadget; then
            skip "already present: one_gadget"
            ALREADY+=("one_gadget")
        else
            info "Installing one_gadget (Ruby gem)"
            run $SUDO gem install one_gadget --no-document >/dev/null 2>&1 \
                && ok "one_gadget installed" || warn "one_gadget install failed (harmless)"
        fi
    else
        DEFERRED+=("one_gadget — needs Ruby: sudo apt install ruby && gem install one_gadget")
    fi

    # -- pwninit: points a pwn challenge at its own libc in one go - finds the
    #    matching loader, unstrips libc, patches the binary, writes solve.py.
    step "Exploitation: pwninit"
    if have pwninit; then
        skip "already present: pwninit"
        ALREADY+=("pwninit")
    elif [[ $DRY_RUN -eq 1 ]]; then
        printf '    %s[dry]%s  fetch pwninit -> %s\n' "$C_YELLOW" "$C_RESET" "$RE_BIN/pwninit"
    else
        PWNINIT_JSON="$(curl -fsSL https://api.github.com/repos/io12/pwninit/releases/latest 2>/dev/null || true)"
        PWNINIT_URL="$(jq -r '.assets[] | select(.name == "pwninit") | .browser_download_url' <<<"$PWNINIT_JSON" 2>/dev/null || true)"
        PWNINIT_SHA="$(jq -r '.assets[] | select(.name == "pwninit") | .digest // ""' <<<"$PWNINIT_JSON" 2>/dev/null || true)"
        PWNINIT_SHA="${PWNINIT_SHA#sha256:}"
        PWNINIT_TMP="$(mktemp)"
        if [[ -n "$PWNINIT_URL" ]] && curl -fsSL --retry 3 "$PWNINIT_URL" -o "$PWNINIT_TMP" \
           && sha_ok "$PWNINIT_TMP" "$PWNINIT_SHA" "pwninit"; then
            mkdir -p "$RE_BIN"
            install -m 755 "$PWNINIT_TMP" "$RE_BIN/pwninit"
            ok "pwninit -> $RE_BIN/pwninit"
            INSTALLED+=("pwninit")
        else
            warn "Could not fetch pwninit (or its checksum did not match)"
            FAILED+=("pwninit")
        fi
        rm -f "$PWNINIT_TMP"
    fi

    # -- seccomp-tools: dumps a binary's seccomp filter as readable rules, so
    #    you know which syscalls a sandboxed challenge still allows.
    step "Exploitation: seccomp-tools"
    if have seccomp-tools; then
        skip "already present: seccomp-tools"
        ALREADY+=("seccomp-tools")
    elif have gem; then
        info "Installing seccomp-tools (Ruby gem)"
        run $SUDO gem install seccomp-tools --no-document >/dev/null 2>&1 \
            && { ok "seccomp-tools installed"; INSTALLED+=("seccomp-tools"); } \
            || { warn "seccomp-tools install failed"; FAILED+=("seccomp-tools"); }
    else
        DEFERRED+=("seccomp-tools — needs Ruby: sudo apt install ruby && gem install seccomp-tools")
    fi
fi

# ===========================================================================
#  GROUP: ghidra
# ===========================================================================
if want ghidra; then
    step "Ghidra: locating your installation"

    GHIDRA_DIR=""
    # ~/.android-re/ghidra is where install-android-re.sh puts it (Ubuntu has
    # no Ghidra package), so running both scripts shares one Ghidra.
    for cand in "${GHIDRA_INSTALL_DIR:-}" /opt/ghidra /usr/share/ghidra \
                "$HOME/.android-re/ghidra" /opt/ghidra_* "$HOME/ghidra" "$HOME/ghidra_"*; do
        if [[ -n "$cand" && -d "$cand" && -f "$cand/ghidraRun" ]]; then
            GHIDRA_DIR="$cand"
            break
        fi
    done
    if [[ -z "$GHIDRA_DIR" ]] && have ghidraRun; then
        GHIDRA_DIR="$(dirname "$(readlink -f "$(command -v ghidraRun)")")"
    fi

    if [[ -n "$GHIDRA_DIR" ]]; then
        ok "Ghidra found: $GHIDRA_DIR"
        GHIDRA_VER="$(awk -F= '/^application.version=/{print $2}' \
            "$GHIDRA_DIR/Ghidra/application.properties" 2>/dev/null || true)"
        [[ -n "$GHIDRA_VER" ]] && info "Ghidra version: $GHIDRA_VER"
    else
        warn "Ghidra not found in the usual locations."
        if pkg_available ghidra; then
            GHIDRA_HOWTO="sudo apt install ghidra"
        else
            GHIDRA_HOWTO="android/install-android-re.sh --only native (downloads the official release)"
        fi
        warn "Install it ($GHIDRA_HOWTO), then re-run --only ghidra."
        note "Ghidra extensions were skipped because Ghidra was not found. Install it with: $GHIDRA_HOWTO. Then: ./install-re-tools.sh --only ghidra"
    fi

    # -- Script-based additions: these just drop into ~/ghidra_scripts, which
    #    Ghidra's Script Manager reads automatically. No version coupling, so
    #    they are safe to install whether or not Ghidra was located.
    step "Ghidra: scripts (~/ghidra_scripts)"

    git_clone_or_pull "https://github.com/leveldown-security/SVD-Loader-Ghidra.git" \
                      "$GHIDRA_SCRIPTS/SVD-Loader" "SVD-Loader" || true

    git_clone_or_pull "https://github.com/ghidraninja/ghidra_scripts.git" \
                      "$GHIDRA_SCRIPTS/ghidraninja" "ghidraninja scripts" || true

    # -- ret-sync: the Ghidra <-> GDB live sync. Needs building against your
    #    Ghidra version, so it is cloned and staged rather than force-installed.
    step "Ghidra: ret-sync"
    git_clone_or_pull "https://github.com/bootleg/ret-sync.git" \
                      "$RE_ROOT/ret-sync" "ret-sync" || true

    if [[ -d "$RE_ROOT/ret-sync" ]]; then
        note "ret-sync is cloned to $RE_ROOT/ret-sync. In Ghidra: File > Install Extensions > + > pick the built ret-sync zip (build it with gradle against your Ghidra, see its README). On the GDB side add 'source $RE_ROOT/ret-sync/ext_gdb/sync.py' to your session, then 'sync' once the process is running. This is the piece that makes Ghidra follow your debugger live."
    fi

    # -- Python 3 in Ghidra. Built in since Ghidra 11.3 as PyGhidra, which
    #    replaces Ghidrathon: that had to be rebuilt for every Ghidra and Jep
    #    version, and PyGhidra ships inside Ghidra itself, so it always matches.
    step "Ghidra: Python 3 (PyGhidra)"
    PYGHIDRA_RUN="${GHIDRA_DIR:+$GHIDRA_DIR/support/pyghidraRun}"
    if [[ -z "$GHIDRA_DIR" ]]; then
        skip "Ghidra not found - skipping PyGhidra"
    elif [[ -x "$PYGHIDRA_RUN" ]]; then
        # pyghidraRun builds its own Python environment on first launch.
        apt_install "pyghidra" python3-venv
        GHIDRA_PY="$(printf '#!/usr/bin/env bash\n# re-tools-wrapper: Ghidra with Python 3 (PyGhidra)\nexec %q "$@"' "$PYGHIDRA_RUN")"
        if [[ -f "$RE_BIN/ghidra-py" && "$(cat "$RE_BIN/ghidra-py")" == "$GHIDRA_PY" ]]; then
            skip "already present: ghidra-py"
            ALREADY+=("ghidra-py")
        elif [[ $DRY_RUN -eq 1 ]]; then
            printf '    %s[dry]%s  write %s\n' "$C_YELLOW" "$C_RESET" "$RE_BIN/ghidra-py"
        else
            mkdir -p "$RE_BIN"
            printf '%s\n' "$GHIDRA_PY" >"$RE_BIN/ghidra-py"
            chmod +x "$RE_BIN/ghidra-py"
            ok "ghidra-py -> $PYGHIDRA_RUN"
            INSTALLED+=("ghidra-py")
        fi
        note "Python 3 in Ghidra: start it with 'ghidra-py' (Ghidra's own support/pyghidraRun) instead of ghidraRun. The first launch sets up its Python environment; after that .py scripts in the Script Manager run as Python 3 and Window > Python is a Python 3 REPL."
    else
        warn "Ghidra ${GHIDRA_VER:-(unknown version)} has no PyGhidra - it arrived in 11.3."
        note "For built-in Python 3, upgrade Ghidra to 11.3 or newer (sudo apt install ghidra), then re-run: ./install-re-tools.sh --only ghidra"
    fi
    if [[ -n "$GHIDRA_DIR" ]]; then
        step "Ghidra: theme (base16 Atelier Dune)"
        install_ghidra_theme "$GHIDRA_DIR"
    fi

    if [[ -d "$STAGE/Ghidrathon" ]]; then
        note "An earlier run staged Ghidrathon in $STAGE/Ghidrathon. PyGhidra replaces it, so you can delete that folder. If you installed the extension, remove it in Ghidra under File > Install Extensions."
    fi

    step "Ghidra: BinDiff"
    if have bindiff || dpkg_have bindiff; then
        skip "already present: BinDiff"
        ALREADY+=("bindiff")
    else
        note "BinDiff is free but not in Kali's repos. Grab the .deb from https://github.com/google/bindiff/releases, install with 'sudo apt install ./bindiff_*.deb', then add its Ghidra exporter via File > Install Extensions. Worth it the first time you diff a patched firmware against the vulnerable build."
        DEFERRED+=("BinDiff — https://github.com/google/bindiff/releases")
    fi
fi

# ===========================================================================
#  GROUP: extras
# ===========================================================================
if want extras; then
    step "Extras: analysis and instrumentation"

    # Kali renamed Cutter's package to rizin-cutter; older releases call it cutter.
    apt_install "extras" rizin rz-ghidra rizin-cutter yara \
        radare2 afl++ hexedit ncat socat jq ripgrep fd-find upx-ucl

    step "Extras: Frida"
    pipx_install frida-tools frida-tools

    step "Extras: FLOSS"
    pipx_install flare-floss flare-floss

    step "Extras: LIEF"
    ensure_venv
    venv_pip lief lief

    # ImHex: a hex editor with a pattern language - describe a header once and
    # every file opens decoded. Detect It Easy: names the compiler, packer or
    # protector before you spend an hour in Ghidra finding out.
    step "Extras: ImHex and Detect It Easy"
    apt_install "triage" imhex detect-it-easy

    # Kali packages rizin, Cutter, ImHex and Detect It Easy; Ubuntu and Debian
    # do not. Where apt came up empty, use the upstream builds instead.
    if ! have rizin || ! have cutter || ! have imhex || ! have diec; then
        step "Extras: upstream builds of tools this release does not package"
    fi
    if ! have rizin; then
        if [[ $DRY_RUN -eq 1 ]]; then
            printf '    %s[dry]%s  fetch rizin static build -> %s\n' "$C_YELLOW" "$C_RESET" "$RE_ROOT/rizin"
        else
            RZ_TAR="$(mktemp --suffix=.tar.xz)"
            if [[ "$(uname -m)" == "x86_64" ]] \
               && fetch_asset rizinorg/rizin '^rizin-v[0-9.]+-static-x86_64\.tar\.xz$' "$RZ_TAR"; then
                rm -rf -- "$RE_ROOT/rizin"
                mkdir -p "$RE_ROOT/rizin" "$RE_BIN"
                tar -xJf "$RZ_TAR" -C "$RE_ROOT/rizin"
                for b in "$RE_ROOT/rizin/bin/"*; do ln -sfn "$b" "$RE_BIN/$(basename "$b")"; done
                ok "rizin (static build) -> $RE_ROOT/rizin"
                INSTALLED+=("rizin")
                note "rizin came from its static release build, so the rz-ghidra decompiler plugin (Kali-packaged) is not available. Ghidra itself is unaffected."
            else
                warn "Could not fetch rizin (or its checksum did not match)"; FAILED+=("rizin")
            fi
            rm -f "$RZ_TAR"
        fi
    fi
    have cutter || install_appimage rizinorg/cutter '^Cutter-v[0-9.]+-Linux-x86_64\.AppImage$' cutter
    have imhex  || install_appimage WerWolv/ImHex  '^imhex-[0-9.]+-x86_64\.AppImage$'          imhex
    if ! have diec; then
        # Detect It Easy publishes a .deb per distro release, CLI (diec) included.
        if   [[ "${ID:-}" == "ubuntu" ]]; then DIE_RE="^die_.*_Ubuntu_${VERSION_ID:-}_amd64\\.deb$"
        elif [[ "${ID:-}" == "debian" ]]; then DIE_VID="${VERSION_ID:-}"; DIE_RE="^die_.*_Debian_${DIE_VID%%.*}_amd64\\.deb$"
        else DIE_RE=""; fi
        if [[ $DRY_RUN -eq 1 ]]; then
            printf '    %s[dry]%s  fetch Detect It Easy .deb\n' "$C_YELLOW" "$C_RESET"
        elif [[ -n "$DIE_RE" && "$(uname -m)" == "x86_64" ]]; then
            DIE_DEB="$(mktemp --suffix=.deb)"
            if fetch_asset horsicq/DIE-engine "$DIE_RE" "$DIE_DEB" \
               && $SUDO env "${APT_ENV[@]}" apt-get install -y "$DIE_DEB" >/dev/null 2>&1; then
                ok "Detect It Easy installed from the upstream .deb"; INSTALLED+=("detect-it-easy")
            else
                warn "No usable Detect It Easy build for ${PRETTY_NAME:-this system}"; FAILED+=("detect-it-easy")
            fi
            rm -f "$DIE_DEB"
        else
            warn "No Detect It Easy build for ${PRETTY_NAME:-this system}; see https://github.com/horsicq/DIE-engine/releases"
            FAILED+=("detect-it-easy")
        fi
    fi
fi

# ===========================================================================
#  GROUP: hardware
# ===========================================================================
if want hardware; then
    step "Hardware: flash, JTAG, UART and logic analysis"

    apt_install "hardware" flashrom openocd minicom picocom screen \
        sigrok-cli pulseview python3-serial i2c-tools usbutils \
        stm32flash avrdude

    step "Hardware: esptool"
    pipx_install esptool esptool

    # uart-up: serial console at the right speed, logged. flash-dump: SPI
    # flash read twice and compared. From the re-emu repository.
    step "Hardware: uart-up and flash-dump"
    install_re_emu_helper uart-up
    install_re_emu_helper flash-dump

    # Serial access without sudo. Group name is 'dialout' on Debian/Kali.
    if id -nG "$USER" 2>/dev/null | tr ' ' '\n' | grep -qx dialout; then
        ok "$USER is already in the 'dialout' group"
    else
        if ask "Add $USER to the 'dialout' group (serial access without sudo)?" "Y"; then
            run $SUDO usermod -aG dialout "$USER"
            ok "Added to dialout"
            note "You were added to the 'dialout' group. Log out and back in (or run 'newgrp dialout') before /dev/ttyUSB0 is readable without sudo."
        fi
    fi
fi

# ===========================================================================
#  GROUP: emba
# ===========================================================================
if want emba; then
    step "EMBA: automated firmware analyser"

    if [[ -d "$RE_ROOT/emba" ]]; then
        skip "already present: EMBA ($RE_ROOT/emba)"
        ALREADY+=("EMBA")
    else
        warn "EMBA is a triage and reporting orchestrator, not an RE tool."
        warn "It is Docker-based and its installer pulls several GB."
        warn "Useful for 'here is a 40MB blob, where do I look first' — it"
        warn "will not find the bug for you."
        if ask "Clone EMBA now?" "N"; then
            # EMBA requires "docker compose" — the v2 CLI plugin — and refuses
            # to install without it. The old "docker-compose" package is the
            # deprecated v1 standalone script and does NOT provide that
            # subcommand, so installing it satisfies nothing.
            COMPOSE_PKG=""
            for c in docker-compose-v2 docker-compose-plugin; do
                pkg_available "$c" && { COMPOSE_PKG="$c"; break; }
            done

            if [[ -n "$COMPOSE_PKG" ]]; then
                apt_install "docker" docker.io "$COMPOSE_PKG"
            else
                apt_install "docker" docker.io
                warn "No docker compose v2 plugin package found in your repos."
                note "EMBA needs 'docker compose' (v2). Neither docker-compose-v2 nor docker-compose-plugin is available here, and the old 'docker-compose' package does not provide that subcommand. Install Docker's own packages from download.docker.com (docker-ce, docker-ce-cli, containerd.io, docker-buildx-plugin, docker-compose-plugin), removing docker.io first, or EMBA's installer will refuse to run."
            fi

            if [[ $DRY_RUN -eq 0 ]] && ! docker compose version >/dev/null 2>&1; then
                warn "'docker compose' still not working — EMBA's installer will stop."
                warn "Check:  docker compose version  &&  systemctl is-active docker"
            fi
            git_clone_or_pull "https://github.com/e-m-b-a/emba.git" \
                              "$RE_ROOT/emba" "EMBA" || true
            note "EMBA is cloned but not installed. Run its installer deliberately: cd $RE_ROOT/emba && sudo ./installer.sh -d — it is large and makes system-wide changes, so read it first. Then: sudo ./emba -f <firmware> -l ./logs -p ./scan-profiles/default-scan.emba"
        else
            skip "EMBA not cloned"
            DEFERRED+=("EMBA — git clone https://github.com/e-m-b-a/emba.git")
        fi
    fi
fi

# ===========================================================================
#  CONVENIENCE: a shell helper for the RE venv
# ===========================================================================
if [[ -d "$RE_VENV" || $DRY_RUN -eq 1 ]]; then
    step "Shell helper"

    if [[ -f "$RE_BIN/re-env" ]] && grep -q "re-tools-wrapper" "$RE_BIN/re-env" 2>/dev/null; then
        skip "already present: re-env"
    elif [[ $DRY_RUN -eq 0 ]]; then
        cat > "$RE_BIN/re-env" <<EOF
#!/usr/bin/env bash
# re-tools-wrapper: drop into the RE Python environment
#   re-env              -> interactive shell with the venv active
#   re-env python x.py  -> run one command inside the venv
if [ \$# -eq 0 ]; then
    exec "\$SHELL" -c "source '$RE_VENV/bin/activate'; exec \$SHELL"
else
    source "$RE_VENV/bin/activate"
    exec "\$@"
fi
EOF
        chmod +x "$RE_BIN/re-env"
        ok "re-env -> $RE_BIN/re-env"
        INSTALLED+=("re-env")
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
        printf '    %-16s %sok%s   %s\n' "$label" "$C_GREEN" "$C_RESET" "$(command -v "$bin")"
    else
        printf '    %-16s %sMISSING%s\n' "$label" "$C_RED" "$C_RESET"
        CHECK_FAIL=1
    fi
}

if want core; then
    check gdb-multiarch  "gdb-multiarch"
    check gdb-gef        "gdb-gef"
    check gdb-pwndbg     "gdb-pwndbg"
    check gdbserver-up   "gdbserver-up"
    # Current releases ship static qemu-arm in qemu-user; older ones split it
    # into qemu-user-static as qemu-arm-static. Either
    # works for the "-L rootfs" workflow — the static build only matters inside
    # a chroot, where the host's libraries are not reachable. Accept both.
    if have qemu-arm-static; then
        printf '    %-16s %sok%s   %s\n' "qemu-arm" "$C_GREEN" "$C_RESET" "$(command -v qemu-arm-static)"
    elif have qemu-arm; then
        printf '    %-16s %sok%s   %s %s(dynamic — use "qemu-arm", not "qemu-arm-static")%s\n' \
            "qemu-arm" "$C_GREEN" "$C_RESET" "$(command -v qemu-arm)" "$C_DIM" "$C_RESET"
    else
        printf '    %-16s %sMISSING%s\n' "qemu-arm" "$C_RED" "$C_RESET"
        CHECK_FAIL=1
    fi
fi
if want firmware; then
    check binwalk        "binwalk"
    check unblob         "unblob"
    check unsquashfs     "unsquashfs"
    check re-emu         "re-emu"
fi
if want exploit; then
    check ropper         "ropper"
    check ROPgadget      "ROPgadget"
    check checksec       "checksec"
fi
if want extras; then
    check rizin          "rizin"
    check frida          "frida"
fi
if want hardware; then
    check flashrom       "flashrom"
    check openocd        "openocd"
    check uart-up        "uart-up"
    check flash-dump     "flash-dump"
fi

if [[ -x "$RE_VENV/bin/python" ]]; then
    printf '\n'
    for m in angr qiling lief capstone unicorn; do
        if "$RE_VENV/bin/python" -c "import $m" >/dev/null 2>&1; then
            printf '    %-16s %sok%s   (RE venv)\n' "$m" "$C_GREEN" "$C_RESET"
        else
            printf '    %-16s %s--%s    (not in venv)\n' "$m" "$C_DIM" "$C_RESET"
        fi
    done
fi

# ===========================================================================
#                          SUMMARY
# ===========================================================================
if [[ ${#ALREADY[@]} -gt 0 ]]; then
    step "Already present (skipped)"
    printf '%s\n' "${ALREADY[@]}" | sort -u | sed 's/^/    /'
fi

if [[ ${#INSTALLED[@]} -gt 0 ]]; then
    step "Installed this run"
    printf '%s\n' "${INSTALLED[@]}" | sort -u | sed 's/^/    /'
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
    step "Failed"
    printf '%s\n' "${FAILED[@]}" | sort -u | sed 's/^/    /'
    cat <<'FAILEDHELP'

    These were skipped rather than failing the whole install. Re-run the
    script to retry — everything that succeeded will be detected and left
    alone. If one keeps failing, run its install command by hand to see
    the actual error.
FAILEDHELP
fi

if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    step "Packages not found in your repositories"
    printf '%s\n' "${MISSING_PKGS[@]}" | sort -u | sed 's/^/    /'
    cat <<'MISSINGHELP'

    Most likely causes:
      * Kali rolling had not synced them when you ran apt update.
        Try:  sudo apt update && ./install-re-tools.sh
      * The package is genuinely not in Debian/Kali (BinDiff, FirmAE and
        sasquatch are the usual examples). Those are handled separately.
MISSINGHELP
fi

if [[ ${#DEFERRED[@]} -gt 0 ]]; then
    step "Declined or deferred"
    printf '%s\n' "${DEFERRED[@]}" | sed 's/^/    /'
fi

# Groups that were never attempted. Without this, a tool simply not appearing
# anywhere in the output reads as a silent failure rather than a group that
# was not selected.
NOT_RUN=()
for g in "${ALL_GROUPS[@]}"; do
    want "$g" || NOT_RUN+=("$g")
done
if [[ ${#NOT_RUN[@]} -gt 0 ]]; then
    step "Groups NOT installed this run"
    printf '    %s\n' "${NOT_RUN[*]}"
    info "Nothing from these was attempted. To add one:"
    info "    ./install-re-tools.sh --only ${NOT_RUN[0]}"
fi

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

  ${C_BOLD}The core loop${C_RESET}

    Terminal 1:  qemu-arm -L ./squashfs-root -g 1234 ./usr/sbin/httpd
    Terminal 2:  re-attach ./usr/sbin/httpd
                 (or: gdb-gef, then target remote localhost:1234)

  ${C_BOLD}Commands added${C_RESET}

    gdb-gef        gdb-multiarch with GEF      (best multi-arch support)
    gdb-pwndbg     gdb-multiarch with pwndbg   (best for exploitation)
    re-attach      attach GEF to a qemu gdbstub in one step
    re-env         shell with angr/qiling/lief on the Python path

  Your ~/.gdbinit is untouched, so plain 'gdb' still behaves as before.

  ${C_BOLD}Re-running${C_RESET}

    ./install-re-tools.sh --check     see what is present
    ./install-re-tools.sh             top up anything missing
    ./install-re-tools.sh --all       add hardware and EMBA groups

FINAL

if [[ $CHECK_FAIL -eq 1 ]]; then
    warn "Some binaries above are missing. If they were just installed, open a"
    warn "new shell (or 'hash -r') so PATH and the shell's command cache refresh."
fi

exit 0
