#!/usr/bin/env bash
# ============================================================================
#  GhidraMCP 2.x: install the Ghidra extension and the MCP server
#  ---------------------------------------------------------------------------
#      ./build-ghidra-mcp.sh                  # detect Ghidra, install
#      ./build-ghidra-mcp.sh -g /opt/ghidra   # point at a specific install
#      ./build-ghidra-mcp.sh --build          # build from source even if a
#                                             # matching release exists
#      ./build-ghidra-mcp.sh --clean          # discard and re-clone the source
#
#  ---------------------------------------------------------------------------
#  WHAT CHANGED IN 2.0
#
#  GhidraMCP 2.0 (October 2026) moved from Maven to Ghidra's own Gradle build
#  under extension/, and replaced the bridge_mcp_ghidra.py script with a real
#  Python package, `ghidra-mcp`, which can also run headless (no Ghidra GUI).
#  The 1.x approach this script used to take - copying Ghidra JARs into lib/
#  and patching pom.xml - no longer applies.
#
#  HOW THIS PICKS A ROUTE
#
#  Ghidra refuses an extension built for a different Ghidra version. Each
#  GhidraMCP release ships one prebuilt extension, named after the Ghidra
#  version it was built for (2.0: ghidra_12.1.4_PUBLIC). So:
#
#    - your Ghidra matches the release   ->  install the prebuilt extension
#    - it does not                       ->  build that release from source
#      with the Gradle wrapper Ghidra ships in support/gradle. Ghidra's
#      buildExtension.gradle stamps your installed version into the
#      extension, which is what the old pom.xml patching did by hand.
#
#  Either way the release download is checked against the SHA-256 GitHub
#  publishes for it, the extension is unpacked into Ghidra's per-version
#  Extensions folder, and the matching `ghidra-mcp` server is installed with
#  pipx from the release's own wheel, so plugin and server always agree.
# ============================================================================

set -Eeuo pipefail

REPO="LaurieWired/GhidraMCP"
REPO_URL="https://github.com/${REPO}.git"
WORKDIR="$HOME/src/GhidraMCP"
GHIDRA_DIR=""
DO_CLEAN=0
FORCE_BUILD=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -g|--ghidra) [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; GHIDRA_DIR="$2"; shift ;;
        -d|--dir)    [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; }; WORKDIR="$2"; shift ;;
        --build)     FORCE_BUILD=1 ;;
        --clean)     DO_CLEAN=1 ;;
        -h|--help)   awk 'NR>1 && /^set -Eeuo/{exit} NR>1' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [[ -t 1 ]]; then
    R=$'\033[0m'; A=$'\033[38;5;79m'; G=$'\033[38;5;150m'
    Y=$'\033[38;5;180m'; D=$'\033[2m'; B=$'\033[1m'
else
    R=; A=; G=; Y=; D=; B=
fi
say()  { printf '\n%s==>%s %s%s%s\n' "$A" "$R" "$B" "$*" "$R"; }
ok()   { printf '    %s[ok]%s %s\n' "$G" "$R" "$*"; }
info() { printf '    %s[..]%s %s\n' "$D" "$R" "$*"; }
warn() { printf '    %s[!!]%s %s\n' "$Y" "$R" "$*"; }
err()  { printf '    %s[xx]%s %s\n' "$Y" "$R" "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }

if [[ ${EUID} -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ============================================================================
#  FIND GHIDRA
# ============================================================================
say "Locating Ghidra"

if [[ -z "$GHIDRA_DIR" ]]; then
    for cand in "${GHIDRA_INSTALL_DIR:-}" \
                /opt/ghidra /usr/share/ghidra /usr/lib/ghidra \
                "$HOME/.android-re/ghidra" "$HOME/ghidra" "$HOME/tools/ghidra"; do
        [[ -n "$cand" && -f "$cand/Ghidra/application.properties" ]] && { GHIDRA_DIR="$cand"; break; }
    done
fi
if [[ -z "$GHIDRA_DIR" ]] && have ghidraRun; then
    cand="$(dirname "$(readlink -f "$(command -v ghidraRun)")")"
    [[ -f "$cand/Ghidra/application.properties" ]] && GHIDRA_DIR="$cand"
fi
if [[ -z "$GHIDRA_DIR" ]]; then
    info "Searching /opt /usr/share /usr/lib and your home for a Ghidra install..."
    cand="$(find /opt /usr/share /usr/lib "$HOME" -maxdepth 4 -name application.properties \
            -path '*/Ghidra/*' 2>/dev/null | head -1 || true)"
    [[ -n "$cand" ]] && GHIDRA_DIR="$(dirname "$(dirname "$cand")")"
fi
if [[ -z "$GHIDRA_DIR" || ! -f "$GHIDRA_DIR/Ghidra/application.properties" ]]; then
    err "Could not find a Ghidra installation."
    err "Point at it explicitly:   $0 -g /path/to/ghidra_12.1.4_PUBLIC"
    exit 1
fi
GHIDRA_DIR="$(readlink -f "$GHIDRA_DIR")"

PROPS="$GHIDRA_DIR/Ghidra/application.properties"
GHIDRA_VER="$(awk -F= '/^application.version=/{print $2; exit}' "$PROPS" | tr -d ' \r')"
GHIDRA_REL="$(awk -F= '/^application.release.name=/{print $2; exit}' "$PROPS" | tr -d ' \r')"
GHIDRA_REL="${GHIDRA_REL:-PUBLIC}"
[[ -z "$GHIDRA_VER" ]] && { err "Could not read application.version"; exit 1; }
ok "$GHIDRA_DIR"
ok "Ghidra version: ${GHIDRA_VER} (${GHIDRA_REL})"

# Ghidra's per-version settings folder; its Extensions/ subfolder is where
# File > Install Extensions unpacks things.
CFG="${XDG_CONFIG_HOME:-$HOME/.config}"
if [[ "$CFG" == "$HOME"/* ]]; then SETTINGS="$CFG/ghidra"; else SETTINGS="$CFG/$(id -un)-ghidra"; fi
SETTINGS="$SETTINGS/ghidra_${GHIDRA_VER}_${GHIDRA_REL}"
EXT_DIR="$SETTINGS/Extensions"

# ============================================================================
#  RELEASE
# ============================================================================
say "GhidraMCP release"

have curl || { err "curl is required:  $SUDO apt install curl"; exit 1; }
have jq   || { err "jq is required:  $SUDO apt install jq"; exit 1; }

REL_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")" \
    || { err "Could not reach the GitHub API."; exit 1; }
TAG="$(jq -r '.tag_name' <<<"$REL_JSON")"
ASSET_URL="$(jq -r '.assets[] | select(.name | endswith(".zip")) | .browser_download_url' <<<"$REL_JSON" | head -1)"
ASSET_SHA="$(jq -r '.assets[] | select(.name | endswith(".zip")) | .digest // ""' <<<"$REL_JSON" | head -1)"
ASSET_SHA="${ASSET_SHA#sha256:}"
[[ -n "$ASSET_URL" ]] || { err "Release ${TAG} has no zip asset."; exit 1; }
ok "Latest release: ${TAG}"

curl -fsSL --retry 3 -o "$TMP/release.zip" "$ASSET_URL" || { err "Download failed: $ASSET_URL"; exit 1; }
if [[ -n "$ASSET_SHA" ]]; then
    [[ "$(sha256sum "$TMP/release.zip" | cut -d' ' -f1)" == "$ASSET_SHA" ]] \
        || { err "Checksum mismatch on the release download - stopping."; exit 1; }
    ok "SHA-256 matches GitHub's published digest"
else
    warn "GitHub published no digest for this asset; it could not be verified."
fi
unzip -q "$TMP/release.zip" -d "$TMP/release"

PREBUILT="$(find "$TMP/release" -name "ghidra_${GHIDRA_VER}_${GHIDRA_REL}_*_GhidraMCP.zip" | head -1 || true)"
WHEEL="$(find "$TMP/release" -name 'ghidra_mcp-*.whl' | head -1 || true)"
BUILT_FOR="$(find "$TMP/release" -name 'ghidra_*_GhidraMCP.zip' -printf '%f\n' | head -1 | cut -d_ -f2 || true)"

# ============================================================================
#  EXTENSION: PREBUILT OR BUILT
# ============================================================================
if [[ -n "$PREBUILT" && $FORCE_BUILD -eq 0 ]]; then
    say "Extension"
    ok "The ${TAG} release was built for Ghidra ${GHIDRA_VER} - using it as-is"
    EXT_ZIP="$PREBUILT"
else
    say "Building the extension for Ghidra ${GHIDRA_VER}"
    if [[ $FORCE_BUILD -eq 0 ]]; then
        info "The ${TAG} release targets Ghidra ${BUILT_FOR:-?}, not ${GHIDRA_VER}, so it has to be built."
    fi

    have git   || { err "git is required:  $SUDO apt install git"; exit 1; }
    have javac || { err "A JDK is required:  $SUDO apt install openjdk-21-jdk"; exit 1; }
    JAVA_VER="$(javac -version 2>&1 | grep -oE '[0-9]+' | head -1 || true)"
    info "JDK: ${JAVA_VER:-unknown}"
    if [[ -n "$JAVA_VER" && "$JAVA_VER" -lt 21 ]]; then
        err "Ghidra 12 extensions need JDK 21 or newer:"
        err "    $SUDO apt install openjdk-21-jdk && $SUDO update-alternatives --config javac"
        exit 1
    fi

    GRADLEW="$GHIDRA_DIR/support/gradle/gradlew"
    if [[ ! -x "$GRADLEW" || ! -f "$GHIDRA_DIR/support/buildExtension.gradle" ]]; then
        err "This Ghidra has no support/gradle/gradlew or support/buildExtension.gradle."
        err "Distro-repacked Ghidras sometimes strip them. Either use the official"
        err "zip from https://github.com/NationalSecurityAgency/ghidra/releases, or"
        err "install Ghidra ${BUILT_FOR:-the version this release targets} to use the prebuilt extension."
        exit 1
    fi

    if [[ $DO_CLEAN -eq 1 && -e "$WORKDIR" ]]; then
        # --clean deletes the directory, so it must be a clone of this
        # repository: "-d ~/src --clean" must never wipe ~/src.
        CLEAN_ORIGIN="$(git -C "$WORKDIR" config --get remote.origin.url 2>/dev/null || true)"
        if [[ ! -d "$WORKDIR/.git" || "${CLEAN_ORIGIN,,}" != *"${REPO,,}"* ]]; then
            err "--clean refused: $WORKDIR is not a clone of ${REPO}."
            err "Delete it yourself if that is really what you want, or pick another -d."
            exit 1
        fi
        warn "Removing $WORKDIR (--clean)"
        rm -rf -- "$WORKDIR"
    fi
    # Build the release tag, not main, so the extension matches the server
    # installed from the same release below.
    if [[ -d "$WORKDIR/.git" ]]; then
        info "Updating existing clone to ${TAG}"
        git -C "$WORKDIR" fetch --quiet --depth 1 origin "refs/tags/${TAG}:refs/tags/${TAG}" \
            || warn "fetch failed, using what is there"
        git -C "$WORKDIR" -c advice.detachedHead=false checkout --quiet --force "${TAG}" \
            || { err "Could not check out ${TAG} in $WORKDIR. Try --clean."; exit 1; }
    else
        mkdir -p "$(dirname "$WORKDIR")"
        git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$REPO_URL" "$WORKDIR" \
            || { err "Clone failed"; exit 1; }
    fi
    ok "Source at ${TAG}: $WORKDIR"
    [[ -f "$WORKDIR/extension/build.gradle" ]] \
        || { err "No extension/build.gradle in ${TAG} - the layout changed again."; exit 1; }

    rm -rf -- "$WORKDIR/extension/dist"
    info "Running Ghidra's Gradle build (the first run downloads Gradle itself)..."
    if ! GHIDRA_INSTALL_DIR="$GHIDRA_DIR" "$GRADLEW" -q -p "$WORKDIR/extension" buildExtension; then
        err "Build failed. See the full output with:"
        err "    cd '$WORKDIR/extension' && GHIDRA_INSTALL_DIR='$GHIDRA_DIR' '$GRADLEW' buildExtension"
        err "If it fails on an API error, ${TAG} may not support Ghidra ${GHIDRA_VER} yet;"
        err "check https://github.com/${REPO}/issues for your version."
        exit 1
    fi
    EXT_ZIP="$(find "$WORKDIR/extension/dist" -name '*.zip' | head -1 || true)"
    [[ -n "$EXT_ZIP" ]] || { err "Build succeeded but produced no zip in extension/dist/"; exit 1; }
    ok "Built: $EXT_ZIP"
fi

# ============================================================================
#  INSTALL THE EXTENSION
# ============================================================================
say "Installing the extension"

unzip -q "$EXT_ZIP" -d "$TMP/ext"
EXT_NAME="$(find "$TMP/ext" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | head -1 || true)"
[[ -n "$EXT_NAME" && -f "$TMP/ext/$EXT_NAME/extension.properties" ]] \
    || { err "The extension zip has an unexpected layout."; exit 1; }

mkdir -p "$EXT_DIR"
if [[ -d "$EXT_DIR/$EXT_NAME" ]]; then
    # Moved out of Extensions/ entirely: Ghidra loads every folder in there,
    # and two copies of one plugin would clash.
    OLD="$SETTINGS/replaced-extensions/${EXT_NAME}-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$(dirname "$OLD")"
    mv "$EXT_DIR/$EXT_NAME" "$OLD"
    info "Previous ${EXT_NAME} moved to ${OLD/#$HOME/\~}"
fi
cp -a "$TMP/ext/$EXT_NAME" "$EXT_DIR/"
ok "${EXT_NAME} -> ${EXT_DIR/#$HOME/\~}/${EXT_NAME}"
grep -E '^version=' "$EXT_DIR/$EXT_NAME/extension.properties" | sed 's/^/        /'

if pgrep -f 'ghidra\.GhidraRun' >/dev/null 2>&1; then
    warn "Ghidra is running - restart it to load the extension."
fi

# ============================================================================
#  INSTALL THE MCP SERVER
# ============================================================================
say "MCP server (ghidra-mcp)"

# Headless mode needs PyGhidra, which supports Python 3.10-3.13. Kali's
# default python3 is already newer, so look for a supported one explicitly.
PY=""
for p in python3.13 python3.12 python3.11 python3.10; do
    have "$p" && { PY="$(command -v "$p")"; break; }
done

if ! have pipx; then
    warn "pipx is missing; installing it"
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y pipx >/dev/null
fi

if [[ -z "$WHEEL" ]]; then
    warn "The release has no wheel; installing ghidra-mcp from the ${TAG} tag instead"
    SPEC="ghidra-mcp @ git+${REPO_URL}@${TAG}"
else
    # pipx remembers where a package came from and reads it again on
    # "pipx reinstall-all" (after a Python upgrade). $TMP is deleted on exit,
    # so keep the wheel somewhere that lasts.
    WHEEL_KEEP="${XDG_DATA_HOME:-$HOME/.local/share}/ghidra-mcp/wheels"
    mkdir -p "$WHEEL_KEEP"
    rm -f "$WHEEL_KEEP"/ghidra_mcp-*.whl
    cp "$WHEEL" "$WHEEL_KEEP/"
    SPEC="$WHEEL_KEEP/$(basename "$WHEEL")"
fi

HEADLESS=0
if [[ -n "$PY" ]] && pipx install --force --python "$PY" "${SPEC}[headless]" >/dev/null 2>&1; then
    HEADLESS=1
    ok "ghidra-mcp ${TAG} installed with headless support ($(basename "$PY"))"
elif pipx install --force "$SPEC" >/dev/null 2>&1; then
    ok "ghidra-mcp ${TAG} installed"
    warn "Headless mode needs Python 3.10-3.13 and was not set up."
    [[ -z "$PY" ]] && warn "Install one (e.g. $SUDO apt install python3.13) and re-run to add it."
else
    err "pipx could not install ghidra-mcp. See why with:"
    err "    pipx install --force '$SPEC'"
    exit 1
fi
MCP_BIN="$(command -v ghidra-mcp || echo "$HOME/.local/bin/ghidra-mcp")"

# ============================================================================
#  NEXT STEPS
# ============================================================================
cat <<FINAL

${A}============================================================${R}
  ${B}GhidraMCP ${TAG} for Ghidra ${GHIDRA_VER}${R}
${A}============================================================${R}

  Extension:  ${EXT_DIR/#$HOME/\~}/${EXT_NAME}
  Server:     ${MCP_BIN}

${A}------------------------------------------------------------${R}
  ${B}1. Enable the plugin (once)${R}
${A}------------------------------------------------------------${R}

  Start Ghidra, open a binary in the CodeBrowser, then:

    File > Configure > Developer > tick GhidraMCPPlugin

  Ghidra may also offer to configure the new extension on startup; say yes.
  Port, if 8080 clashes with something:
    Edit > Tool Options > GhidraMCP HTTP Server

${A}------------------------------------------------------------${R}
  ${B}2. Connect an MCP client${R}
${A}------------------------------------------------------------${R}

  Claude Code, on the machine running Ghidra:

    claude mcp add ghidra -- ghidra-mcp --ghidra-server http://127.0.0.1:8080/

  Clients that want a URL instead of a command:

    ghidra-mcp --transport streamable-http --mcp-port 8081 \\
               --ghidra-server http://127.0.0.1:8080/
    # then add http://127.0.0.1:8081/mcp as a remote server

  Ghidra in this VM and the client on the host? 127.0.0.1 does not cross
  the VM boundary. Run the client inside the VM, or bind the plugin to the
  VM's address - and treat that as an unauthenticated debug port on your LAN.

FINAL

if [[ $HEADLESS -eq 1 ]]; then
cat <<HEADLESS
${A}------------------------------------------------------------${R}
  ${B}3. Headless: no Ghidra window at all${R}
${A}------------------------------------------------------------${R}

  ghidra-mcp imports and analyses the binary itself:

    claude mcp add ghidra-headless -- \\
        ghidra-mcp --headless --ghidra-install-dir ${GHIDRA_DIR} \\
                   --binary /path/to/target --project ~/ghidra-mcp-projects

  --project keeps the analysis (and your renames) between runs.

HEADLESS
fi

cat <<UPGRADE
${A}------------------------------------------------------------${R}
  ${B}After upgrading Ghidra or GhidraMCP${R}
${A}------------------------------------------------------------${R}

  Re-run this script. It installs the prebuilt extension when the release
  matches your Ghidra, and builds it against your Ghidra when it does not.

UPGRADE
