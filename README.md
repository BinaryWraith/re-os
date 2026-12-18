<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/re-os-logo-dark.svg">
    <img alt="re-os" src="assets/re-os-logo.svg" width="260">
  </picture>
</h1>

These scripts turn a fresh Kali or Ubuntu install into a reverse-engineering
workstation a themed desktop, an embedded/firmware RE toolkit and an Android
app RE toolkit.

| Folder     | Script                             | What it does                                                                                                                                 |
| ---------- | ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `desktop/` | `install-hyprland-rice.sh`         | **Bare metal, Ubuntu 26.04.** Hyprland desktop. See [Bare metal](#bare-metal-hyprland-desktop-ubuntu-2604).                                  |
| `desktop/` | `install-ubuntu-xfce-rice.sh`      | **Virtual machine, Ubuntu 24.04.** XFCE desktop. See [Virtual machines](#virtual-machines-xfce-desktops-kali-and-ubuntu-2404).               |
| `desktop/` | `install-kali-rice.sh`             | **Virtual machine, Kali.** XFCE desktop. Runs as root. See [Virtual machines](#virtual-machines-xfce-desktops-kali-and-ubuntu-2404).         |
| `desktop/` | `install-nerd-font.sh`             | Optional: a different Nerd Font. The installers fetch the default themselves.                                                                |
| `re/`      | `install-re-tools.sh`              | Embedded/firmware RE toolkit. **Kali or Ubuntu 26.04.** See [Reverse-engineering toolkit](#reverse-engineering-toolkit-kali-or-ubuntu-2604). |
| `re/`      | `build-ghidra-mcp.sh`              | GhidraMCP extension and MCP server, matched to your Ghidra. See [GhidraMCP](#ghidramcp).                                                     |
| `android/` | `install-android-re.sh`            | Android app RE toolkit. **Ubuntu 24.04 / 26.04.** See [Android RE toolkit](#android-re-toolkit-ubuntu).                                      |
| `android/` | `add-jadx-theme.sh`, `jadx-theme/` | Catppuccin Mocha for jadx-gui. Run by the Android installer.                                                                                 |

Every installer is idempotent: re-running it is safe and is the normal way to
update. Each backs up what it replaces.

## Which desktop

There are three desktop installers. Pick by where the system runs:

| Your machine | Run | You get |
|---|---|---|
| **Bare metal** (a real laptop or PC with a GPU), Ubuntu 26.04 | `desktop/install-hyprland-rice.sh` | Hyprland, Catppuccin Mocha |
| **Virtual machine**, Ubuntu 24.04 | `desktop/install-ubuntu-xfce-rice.sh` | XFCE, Tokyo Night |
| **Virtual machine**, Kali | `desktop/install-kali-rice.sh` | XFCE, mint green |

The Hyprland desktop needs real GPU acceleration, so it is not for VMs. The
two XFCE desktops are built and tuned for VMware guests with no GPU.

---

## Getting it

```bash
git clone https://github.com/BinaryWraith/re-os.git
cd re-os
```

Every command below is run from the `re-os` folder.

---

## Bare metal: Hyprland desktop (Ubuntu 26.04)

For Ubuntu 26.04 installed directly on a laptop or PC. Not for virtual
machines: use the XFCE desktops below for those. GNOME stays installed and
selectable.

![Representative illustration of the Hyprland desktop](assets/illustrations/hyprland.svg)

*Representative illustration, not a screenshot: the layout and colours of the
Hyprland desktop with a terminal, a decompiler and a file manager tiled.*

**Install Ubuntu with passphrase (LUKS) encryption, not "hardware-backed"
(TPM) encryption.**

```bash
desktop/install-hyprland-rice.sh
```

Then log out, click the gear on the login screen, and pick **Hyprland**.

|             |                                                                                                                                                                                                                                                                                      |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Compositor  | Hyprland 0.53, with animated gradient borders, frosted-glass blur, shadows and bezier animations                                                                                                                                                                                     |
| Palette     | Catppuccin Mocha, mauve accent                                                                                                                                                                                                                                                       |
| Bar         | Waybar: workspaces, active window, clock, CPU, volume, IP address, Bluetooth, battery, tray. Every module is clickable                                                                                                                                                               |
| Dock        | Bottom of the screen: Files, VS Code, Terminal and Obsidian, then your open windows                                                                                                                                                                                                  |
| Apps        | VS Code and Obsidian, installed from their vendors and checksum-verified. VS Code updates through Microsoft's apt repository where apt can verify it; Ubuntu 26.04's apt rejects its signing key, so there the repository is removed and re-running the script updates VS Code       |
| Terminal    | Kitty + Zsh + Starship                                                                                                                                                                                                                                                               |
| Panels      | SwayNC notification centre (quick toggles, media, volume), wlogout power menu, Rofi                                                                                                                                                                                                  |
| Lock / idle | hyprlock over your blurred desktop; dim at 4 min, lock at 5, laptop screen off at 6, suspend at 30 (on battery only). External monitors stay on, showing the lock screen: a monitor that loses its signal disconnects and reconnects as a new screen, which can crash the apps on it |
| Monitors    | kanshi re-applies your layout for each desk as you dock and undock                                                                                                                                                                                                                   |
| Wallpaper   | hyprpaper, rotating through `~/Pictures/Wallpapers` every 15 minutes                                                                                                                                                                                                                 |

### Using it with the mouse

| Mouse | Does |
|---|---|
| Drag a window's title bar | Move it (title bars come from the hyprbars plugin) |
| Double-click a title bar | Maximise / restore |
| Title-bar buttons | Close, maximise, float/tile |
| Drag any window edge | Resize. No modifier key needed |
| Ubuntu logo in the bar | App launcher. Single click opens an app |
| Dock: app icon | Launch Files, VS Code, the terminal or Obsidian |
| Dock: open window | Left: focus. Middle: close. Right: fullscreen |
| CPU in the bar | Opens btop |
| IP address in the bar | Left: network settings. Right: copy the IP |
| Scroll over workspaces | Switch workspace |
| Bell | Notification centre. Right-click: do not disturb |
| Coffee cup | Keep the screen awake |
| Clipboard icon | Clipboard history. Right-click: clear |
| Power icon | Power menu. Right-click: lock |
| Three-finger swipe | Switch workspace; four fingers up opens the launcher |
| Screen icon in the bell panel | **nwg-displays**: drag monitors into place, set resolution and scale |


### Terminal tools

Zsh comes set up with these shortcuts:

| Type | What it does |
|---|---|
| `ls` / `ll` | `eza` listing, folders first with icons; `ll` adds hidden files, sizes and Git status |
| `lt` / `ltd` | Tree two levels deep; `ltd` shows folders only |
| `cat` / `bat` | Syntax-coloured file viewing (`bat` adds line numbers and paging) |
| `fd` | Simple, fast `find` |
| `rg` | ripgrep: search file contents, skipping `.gitignore`d files |
| `z foo` / `zi` | zoxide: jump to the most-used folder matching "foo" (`zi` picks from a list) |
| `Ctrl+R` / `Ctrl+T` / `Alt+C` | fzf: search history, paste a file path, `cd` into a folder |
| `reload` | Restart the shell after editing its config |
| `hypr-edit` | Open `~/.config/hypr/user.conf` |
| `btop`, `dust`, `fastfetch` | System monitor, disk usage tree, system info |

And these tools:

| Command | What it does |
|---|---|
| `tldr tar` | tealdeer: short worked examples for a command instead of the whole man page. The installer downloads the pages; `tldr --update` refreshes them |
| `glow README.md` | Renders Markdown nicely in the terminal |
| `hexyl file.bin` | Coloured hex dump: printable, null and control bytes each get their own colour |
| `xh GET example.com/api` | A friendlier `curl` for poking at HTTP APIs, with readable JSON |


---

## Virtual machines: XFCE desktops (Kali and Ubuntu 24.04)

For Kali or Ubuntu 24.04 running as a VMware guest. XFCE/Xfwm
stays the window manager, with Polybar, Rofi, Picom and Dunst layered on top,
and every keyboard shortcut has a clickable equivalent. Everything in this
section applies to these two desktops only.

![Representative illustration of the Kali XFCE desktop](assets/illustrations/kali-xfce.svg)

*Representative illustration, not a screenshot: the Kali desktop.*

![Representative illustration of the Ubuntu XFCE desktop](assets/illustrations/ubuntu-xfce.svg)

*Representative illustration, not a screenshot: the Ubuntu 24.04 desktop.*

### Install

#### Step 1 — run the installer

**Ubuntu** (as your normal user, *not* with sudo):

```bash
desktop/install-ubuntu-xfce-rice.sh
```

**Kali** (root is fine here):

```bash
desktop/install-kali-rice.sh
```

Takes a while. It asks before anything irreversible, but **not** about the
font — every icon in the bar, prompt, launcher and notifications depends on it,
so declining would produce a rice that looks broken. Pass `--no-font-download`
if you want to supply your own.

`install-nerd-font.sh` still exists if you want a *different* font later:

```bash
desktop/install-nerd-font.sh FiraCode
```

Then re-run the rice installer so the new name is written into the configs.

#### Step 2 — reboot

```bash
sudo reboot
```

A reboot rather than a logout: it picks up guest tools, your new login shell,
the session change and the notification daemon in one go.

At the login screen check the session says **Xfce Session**. If not, click the
gear/cog icon next to the password box and pick it.

### Installer options

Both installers:

| Flag | Effect |
|---|---|
| *(none)* | Interactive. Asks before anything significant. |
| `-y` | Assume yes to everything. |
| `--upgrade` | Also run `apt full-upgrade` first. |
| `--no-font-download` | Never fetch a font from GitHub. |
| `-h` | Help. |

Ubuntu only:

| Flag | Effect |
|---|---|
| `--keep-gnome-default` | Install XFCE but leave GNOME as the default session. |
| `--purge-gnome` | Remove GNOME. Destructive. Always confirms, even with `-y`. |

Kali only:

| Flag | Effect |
|---|---|
| `--allow-root` | Skip the "you are root" prompt. |

**Both installers are idempotent.** Re-running is safe — it backs up anything
it replaces and skips files that already match.

---

### Day to day

#### Restart a component

```bash
~/.config/polybar/launch.sh
```

```bash
~/.config/picom/launch.sh
```

```bash
pkill dunst && setsid dunst &
```

#### Wallpaper

Drop images in `~/Pictures/Wallpapers`, then:

```bash
~/.config/rice/bin/set-wallpaper.sh
```

Random from that folder, or pass a path for a specific one.

#### Mouse and keyboard

| Action | Mouse | Keyboard |
|---|---|---|
| App launcher | click the Tux icon, far left of Polybar | `Super + Space` |
| Command runner | — | `Super + R` |
| Window switcher | — | `Super + W` |
| New terminal | — | `Super + Return` |
| Power menu | click the power icon, far right of Polybar | `Super + X` |
| Clipboard history | click the clipman icon in Polybar's tray | `Super + V` |
| Applications menu | **right-click the desktop** | — |
| Whisker menu | right-click the Tux icon | — |
| Volume | right-click the volume icon → pavucontrol | — |

The XFCE Whisker menu lives on `panel-1`, which the installer hides so it does
not overlap Polybar. Right-click the desktop is the quickest way to a full
applications menu.

#### Adding an app to the bottom dock

1. Right-click an empty part of the dock → *Panel* → *Add New Items…*
2. Choose **Launcher** → *Add* → *Close*
3. Right-click the new empty launcher → *Properties*
4. Click **+**, search for the app, *Add* → *Close*
5. Right-click → *Move* to reposition

#### Hide the bottom dock

```bash
xfconf-query -c xfce4-panel -p /panels/panel-2/autohide-behavior -s 2 && xfce4-panel -r
```

Bring it back with `-s 0`.

---

### Terminal cheat sheet

| Command | What it does |
|---|---|
| `ll` | eza — long, hidden, git status |
| `la` / `lt` / `lta` | all / tree view / deeper tree with hidden files |
| `ltd` | tree, directories only |
| `ltg` | tree, skipping anything `.gitignore` excludes |
| `br` | broot — fuzzy-search a tree, `Alt+Enter` to cd there |
| `dust` | disk usage as a sorted tree with bars |
| `cat` | bat, with syntax highlighting (`\cat` for the real one) |
| `z <partial>` | zoxide — jump to a frecent directory |
| `Ctrl+R` | fzf history search |
| `Ctrl+T` | fzf file picker |
| `Alt+C` | fzf directory jump |
| `rg <text>` | ripgrep |
| `fd <name>` | find files |
| `btop` | system monitor |
| `cava` | audio visualiser |
| `fastfetch` | system info |
| `mkcd <dir>` | make a directory and enter it |
| `extract <file>` | unpack any archive type |
| `fcd` | fuzzy-jump to a subdirectory |
| `rice-edit` | edit the shell config |
| `reload` | restart zsh in place |

Copy/paste in Kitty is **Ctrl+Shift+C** / **Ctrl+Shift+V** — plain `Ctrl+C`
sends SIGINT. Clipman keeps a history, so a copy survives the app you copied
from closing. To make mouse selection copy automatically:

```bash
echo 'copy_on_select clipboard' >> ~/.config/kitty/kitty.conf
```

---

### Undoing things

Every run backs up what it touches, timestamped:

```bash
ls ~/.rice-backups/
```

Restore one file:

```bash
cp ~/.rice-backups/<timestamp>/.zshrc ~/.zshrc
```

Restore everything:

```bash
~/.config/rice/bin/undo-rice.sh
```

That puts back every file the installer replaced, removes the ones it added, and
restores your login shell. It uses the first run's backup; pass another
backup folder as an argument to restore from that one instead.

GNOME/GTK settings (Ubuntu) are snapshotted separately in dconf format:

```bash
dconf load /org/gnome/ < ~/.rice-backups/<timestamp>/gnome-dconf.ini
```

**Go back to GNOME** (Ubuntu): click the gear icon at the login screen and
choose *Ubuntu*. GNOME is still installed unless you passed `--purge-gnome`.
To make it the default again, edit `/var/lib/AccountsService/users/<you>` 
the installer left a backup beside it.

---

### Config locations

| Path | What |
|---|---|
| `~/.config/zsh/rice.zsh` | Shell config — aliases, functions, tool setup |
| `~/.config/starship.toml` | Prompt |
| `~/.config/kitty/kitty.conf` | Terminal |
| `~/.config/polybar/config.ini` | Bar |
| `~/.config/rofi/` | Launcher + theme |
| `~/.config/picom/picom.conf` | Compositor |
| `~/.config/dunst/dunstrc` | Notifications |
| `~/.config/tmux/tmux.conf` | tmux |
| `~/.config/fastfetch/config.jsonc` | System info |
| `~/.config/btop/` | Monitor + theme |
| `~/.config/cava/config` | Visualiser |
| `~/.config/rice/bin/` | Helper scripts (wallpaper, power menu) |
| `~/.rice-backups/` | Timestamped backups |

`~/.zshrc` is **not** replaced. The installer appends a single guarded block
that sources `~/.config/zsh/rice.zsh`. Delete that block to opt out.

---

## Reverse-engineering toolkit (Kali or Ubuntu 26.04)

`install-re-tools.sh` builds out an embedded/firmware RE workstation on top of
whatever is already installed. It is additive and idempotent everything
present is detected and skipped, so re-running it is the normal way to top up
after a Kali upgrade.

See what you already have, changing nothing:

```bash
re/install-re-tools.sh --check
```

### Both RE toolkits on one Ubuntu 26.04 machine

The embedded and Android toolkits are designed to share a machine. Run the
Android one first, because it downloads Ghidra and the embedded one then finds and extends that same install:

```bash
android/install-android-re.sh
re/install-re-tools.sh            # answer yes to "Continue anyway?" on Ubuntu
```

Install the default groups (core, firmware, emulation, exploit, ghidra):

```bash
re/install-re-tools.sh
```

| Group | Contents |
|---|---|
| `core` | `gdb-multiarch`, GEF, pwndbg, rr, binutils-multiarch, QEMU user-mode |
| `firmware` | binwalk, unblob, sasquatch, jefferson, ubi_reader, squashfs, mtd, clang + lld |
| `emulation` | QEMU system emulators, Qiling, FirmAE (cloned, not auto-run) |
| `exploit` | pwntools, ropper, ROPgadget, checksec, angr, one_gadget, pwninit, seccomp-tools |
| `ghidra` | ret-sync, SVD-Loader, ghidraninja scripts, `ghidra-py` (PyGhidra launcher), Atelier Dune theme |
| `extras` | frida-tools, FLOSS, rizin, Cutter, afl++, LIEF, yara, ImHex, Detect It Easy, UPX |
| `hardware` | flashrom, openocd, minicom, picocom, sigrok, esptool |
| `emba` | EMBA firmware analyser (Docker, several GB) — opt-in |

Pick groups explicitly with `--only core,ghidra` or `--skip hardware`, or take
everything with `--all`.

### Commands it adds

| Command        | What it does                                                                                                                                                                                                                                                                                                                                                  |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `gdb-gef`      | `gdb-multiarch` with GEF. Best multi-arch support.                                                                                                                                                                                                                                                                                                            |
| `gdb-pwndbg`   | `gdb-multiarch` with pwndbg. Best for exploitation.                                                                                                                                                                                                                                                                                                           |
| `re-emu`       | Runs one firmware binary under QEMU: picks the emulator for its CPU and contains it in the extracted filesystem, so programs it starts are the firmware's, not yours. Its services listen on 127.0.0.1 only, and router binaries get NVRAM answers from the firmware's own factory defaults, read from its files. `-g PORT` waits for a debugger on loopback. |
| `re-attach`    | Attaches GEF to a QEMU gdbstub in one step. Give it the rootfs as a third argument and it loads the firmware's own libraries.                                                                                                                                                                                                                                 |
| `gdbserver-up` | The embedded `frida-server-up`: puts a static gdbserver (built for the device's CPU on first use) on a device over SSH or a serial console, starts it on a program or attaches to one, and prints the gdb command. `--stop` too.                                                                                                                              |
| `uart-up`      | Opens a device's serial console: finds the speed from its boot messages, then runs picocom with the session logged to `~/uart-logs/`. (hardware group)                                                                                                                                                                                                        |
| `flash-dump`   | Dumps a SPI flash chip with flashrom: finds the programmer, reads the chip twice and keeps the dump only if both reads match. (hardware group)                                                                                                                                                                                                                |
| `re-env`       | Shell with angr / qiling / lief on the Python path.                                                                                                                                                                                                                                                                                                           |
| `ghidra-py`    | Ghidra with Python 3 (PyGhidra).                                                                                                                                                                                                                                                                                                                              |
| `pwninit`      | Points a pwn challenge at its own libc and writes `solve.py`.                                                                                                                                                                                                                                                                                                 |

`re-emu`, `gdbserver-up`, `uart-up` and `flash-dump` come from their own
repository, [BinaryWraith/re-emu](https://github.com/BinaryWraith/re-emu).


### Where things land

Everything non-apt goes under one directory, so the whole toolkit can be
removed with a single `rm -rf ~/.re-tools`:

| Path | Contents |
|---|---|
| `~/.re-tools/` | GEF, pwndbg, ret-sync, FirmAE, EMBA |
| `~/.re-tools/venv/` | angr, qiling, lief, capstone, unicorn |
| `~/.re-tools/staged/` | Things needing a manual install step (sasquatch source) |
| `~/ghidra_scripts/` | Ghidra picks this up automatically |
| `~/.local/bin/` | The wrapper commands above, plus `ghidra-py` |

---

## Android RE toolkit (Ubuntu)

```bash
android/install-android-re.sh --check   # what's there, change nothing
android/install-android-re.sh           # default groups
```

Two helpers:

| Command | Does |
|---|---|
| `frida-server-up` | Downloads the `frida-server` matching your Frida version and the device's CPU, pushes it, starts it as root, and checks it answers. `--stop` and `--status` too |
| `android-install-ca <cert>` | Makes your proxy CA trusted system-wide, including on Android 14+, where the trust store moved into an APEX module. Lasts until reboot; `--persist` makes it permanent on Android 13 and older |


| App built with | Tool | Start with |
|---|---|---|
| Flutter | `blutter` | `blutter <apk>/lib/arm64-v8a out/` |
| React Native | `hermes-dec` | `hbc-decompiler index.android.bundle out.js` |
| Unity (IL2CPP) | `cpp2il` | `cpp2il --game-path app.apk --output-as dummydll` |

### Ghidra theme

Both RE installers give Ghidra the **base16 Atelier Dune** theme from
[lr-m/Ghidra-Themes](https://github.com/lr-m/Ghidra-Themes)

---

## GhidraMCP

`build-ghidra-mcp.sh` connects Ghidra to MCP clients such as Claude Code, so
an assistant can list functions, read decompilation, and rename or comment
as you work.

```bash
re/build-ghidra-mcp.sh             # or -g /path/to/ghidra
```

Then, once: open a binary in Ghidra's CodeBrowser, **File → Configure →
Developer → GhidraMCPPlugin**. Connect Claude Code:

```bash
claude mcp add ghidra -- ghidra-mcp --ghidra-server http://127.0.0.1:8080/
```

Re-run the script after upgrading Ghidra or when a new GhidraMCP release
comes out.

---
