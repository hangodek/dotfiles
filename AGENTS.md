# AGENTS.md — AI Agent Guidelines & Architecture Manual

> **Purpose**: This document provides operational rules, architectural explanations, and navigation guides for AI coding agents working on this dotfiles repository.

---

## 1. Critical Operational Rules (MANDATORY)

1. **GIT COMMIT & PUSH POLICY (STRICT)**:
   - **NEVER** run `git commit` or `git push` automatically.
   - **DO NOT** execute git commit/push as part of an implementation step or infer it from general approval.
   - You must **ONLY** run `git commit` and `git push` when the user **EXPLICITLY** gives the command (`"commit dan push"`, `"commit and push"`, or `"cp"`).
   - Always verify changes live with the user before waiting for their explicit commit command.
   - When committing, use the user's configured identity (`hangodek <icyfarhan@gmail.com>`).

2. **NO EMOJIS POLICY (STRICT)**:
   - **NEVER** output emojis in chat responses, git commit messages, script comments, or markdown documentation files.
   - Keep all responses clean, professional, direct, and emoji-free.

3. **EDIT REPOSITORY SOURCES, NOT SYMLINKS OR BACKUPS**:
   - Always edit files inside `~/dotfiles/` (e.g. `~/dotfiles/config/hypr/input.lua`), NOT `~/.config/...` directly and NEVER `.bak.*` files.
   - User configs in `~/.config/` and `~/.local/bin/` are symlinks managed by `bootstrap.sh`.
   - **Exception**: Omarchy plugins are COPIED to `~/.config/omarchy/plugins/`. After editing one in the repo, install it there and restart the shell; `tests/benchmark_suite.py` fails when the two differ.

4. **KEEP SYSTEM PACKAGES CLEAN**:
   - **DO NOT** modify `/usr/share/omarchy/` or replace Omarchy 4.6's stock PipeWire / `power-profiles-daemon`.
   - `linux-cachyos` is the default boot kernel (installed by `system/apply-system-tuning.sh`); keep `linux-omarchy` installed as the Limine fallback.
   - Keep all customizations cleanly inside `~/dotfiles/` (`~/.config/` and `~/.local/bin/`).

5. **VERIFY & RELOAD LIVE**:
   - Always reload and validate the relevant component after changing configs:
     - Hyprland: `hyprctl reload && hyprctl configerrors`
     - Omarchy Shell / Menus: `omarchy restart shell`

6. **SAFE TESTING & ZERO LIVE SESSION DISRUPTION (STRICT)**:
   - **NEVER** run arbitrary `kill`, `hyprctl dispatch focuswindow`, or window manipulations targeting the active user workspace or the agent's own terminal (`agy`).
   - Do not risk closing or hijacking the user's active windows or killing the running agent process during tests.

7. **ALWAYS UPDATE README.MD BEFORE COMMIT & PUSH (STRICT)**:
   - Before executing any `git commit` and `git push`, you **MUST** audit and update [`README.md`](file:///home/han/dotfiles/README.md).
   - Keep the feature list, repository structure tree, and setup scripts in exact synchronization with the changes being committed.

---

## 2. Repository Architecture & Layout

```
~/dotfiles/
├── bootstrap.sh                 # Master restore script for user-space symlinks
├── AGENTS.md                    # Instructions and rules for AI agents (this file)
├── README.md                    # Human-readable documentation
├── tests/
│   ├── run-all-tests.sh         # Verification runner
│   └── benchmark_suite.py       # Symlink and Hyprland config validator
├── config/
│   ├── hypr/
│   │   ├── hyprland.lua         # Main entrypoint (disables preinstalled webapp bindings)
│   │   ├── input.lua            # Pointer/touchpad tuning (preserves jp layout & 4.6 gestures)
│   │   ├── bindings.lua         # Super+E maximize and step-resize bindings
│   │   ├── looknfeel.lua        # Bezier curves, workspace/window animations, borders
│   │   ├── monitors.lua         # Stock 4.6 monitor panel delegation
│   │   └── autostart.lua        # Personal startup apps
│   ├── omarchy/
│   │   ├── shell.json           # Omarchy 4.6 shell/bar/dock configuration
│   │   ├── shell.toml           # Omarchy shell font base-size override (20)
│   │   ├── extensions/
│   │   │   └── omarchy-menu.jsonc # Custom menu items (Turbo Downloader)
│   │   ├── hooks/
│   │   │   ├── pre-refresh-pacman.d/
│   │   │   │   └── 10-cachyos-repos # Keeps CachyOS repos when switching Omarchy channels
│   │   │   └── post-update.d/
│   │   │       └── han-apps-update # Keeps TuxBlox, GE-Proton, Flatpak, and Lutris shebang updated on `omarchy update`
│   │   └── plugins/
│   │       ├── han.adzan/       # Prayer countdown, adzan audio, and blurred pre-adzan lock
│   │       ├── han.agy-accounts/ # Antigravity (agy) account switcher & auto-resume plugin
│   │       ├── han.bettercap/   # Bettercap LAN device list, log viewer, module cards, and bg launcher
│   │       ├── han.break/       # Two-tier eye/long break overlay with Wayland IdleMonitor reset
│   │       ├── han.fullwidth/   # Native Quickshell bar widget for Super+E indicator
│   │       ├── han.idle-suspend/ # Battery idle auto-suspend service respecting stay-awake & inhibitors
│   │       ├── han.power-control/ # Fan & power widget (presets, Cool/Quiet/Manual/4-pt Curve, PPD/EC, RAPL PL1/PL2)
│   │       ├── han.spotify/     # Seamless Chrome Spotify Web controller with library, search, seek, and queue
│   │       └── han.system-monitor/ # x86/Intel xe system monitor dashboard & bar widget
│   ├── chrome/
│   │   ├── chrome-flags.conf    # Wayland GPU flags & spotify-bridge extension loader
│   │   └── spotify-bridge/      # MV3 Chrome extension scoped to open.spotify.com
│   ├── easyeffects/
│   │   ├── irs/                 # Dolby ATMOS ((128K MP3)) 1.Default.irs convolver impulse response
│   │   ├── autoload/output/     # Speaker autoload mapping to Laptop preset
│   │   └── output/              # Laptop output preset (fallback + speaker default)
│   ├── systemd/user/
│   │   └── easyeffects.service  # Graphical-session EasyEffects background service
│   ├── fontconfig/
│   │   └── conf.d/
│   │       └── 99-macos-retina.conf # Global HiDPI grayscale/hintnone & SF Pro/New York/SF Mono aliases
│   ├── uwsm/
│   │   └── env.d/
│   │       └── 20-font-rendering # FreeType CFF/autofitter stem darkening properties
│   ├── gtk-3.0/
│   │   └── settings.ini         # GTK3 SF Pro Text, grayscale AA, hintnone
│   ├── gtk-4.0/
│   │   └── settings.ini         # GTK4 SF Pro Text, grayscale AA, hintnone
│   ├── qtengine/
│   │   └── config.json          # Qt SF Pro Text UI font and monospace fixed font
│   ├── foot/
│   │   └── foot.ini             # monospace:size=15 (SF Mono + Nerd fallback), gamma-correct-blending=yes, 8-bit tweak
│   ├── gamemode/
│   │   └── gamemode.ini         # GameMode settings and power profile hooks
│   ├── bash/
│   │   └── aliases.sh           # Shell aliases (agyd, oc, oca)
│   ├── starship.toml            # Cross-shell prompt configuration
│   └── git/
│       └── config               # Git user identity and aliases
└── local/
    └── bin/
        ├── agyd                 # Auto-permission wrapper for Antigravity CLI
        ├── han-gaming-setup     # User-space TuxBlox & latest GE-Proton installer/updater
        ├── han-spotify-bridge-host # Chrome Native Messaging host & Unix RPC socket bridge
        ├── han-spotify-bridge-install # CRX3 packager & Chrome Managed Policy installer
        ├── oc                   # OpenCode CLI runner
        ├── oca                  # OpenCode CLI runner with auto-approve permissions
        ├── omarchy-download     # Turbo downloader (aria2c + yt-dlp)
        └── studio-mcp-lazy      # Lazy stdio proxy for TuxBlox studio-mcp (spawns Wine on first tools/call)
```

---

## 3. Clean Install & Restore Procedure

```bash
git clone https://github.com/hangodek/dotfiles.git ~/dotfiles
bash ~/dotfiles/bootstrap.sh
```
