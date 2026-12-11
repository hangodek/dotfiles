# Han's Dotfiles for Omarchy 4.6+ & Hyprland

Clean, portable user-space dotfiles layered on top of **Omarchy 4.6+**. Keeps system packages, kernel, audio stack, keyboard layout, and monitor scaling clean while applying personal Hyprland overrides, top-bar plugins, and CLI utilities.

---

## What's Customized vs Omarchy 4.6 Defaults

### Kept from Omarchy 4.6 Defaults
- **Kernel & Performance Stack**: Stock `linux-omarchy` (ships BORE CPU scheduler, `-O3`, `PREEMPT`, `1000Hz`, ADIOS I/O, ZRAM, TCP BBR, `split_lock_mitigate=0`, `nmi_watchdog=0`).
- **Audio**: Stock PipeWire / WirePlumber configuration.
- **Keyboard & Touchpad Gestures**: Preserves the system keyboard layout (e.g. `jp`) and Omarchy 4.6 default gestures.
- **Monitor Scaling & Shell Layout**: Uses Omarchy 4.6's monitor panel (`monitors.lua`), `shell.json` schema (`dock`, `centerBegin`/`centerEnd`, `cities`, plugins), and stock `JetBrainsMono Nerd Font`.
- **Window Focus & Tiling**: Uses Hyprland's native bindings (`Super + Arrows` focus, `Super + Shift + Arrows` swap, `Super + T` float, `Super + S` scratchpad).

### Personal Overrides & Tools
- **Smooth Pointer & Touchpad (`config/hypr/input.lua`)**: `numlock_by_default = false`, `sensitivity = 0.35`, `accel_profile = "adaptive"` for touchpad, `accel_profile = "flat"` for external USB mouse, `natural_scroll = true`, `clickfinger_behavior = true`, `tap_button_map = "lrm"`, `tap_to_click = true`, `tap_and_drag = true`, `disable_while_typing = false`, `drag_3fg = 0`.
- **Look & Feel (`config/hypr/looknfeel.lua`)**: Custom Bezier curves (`overshoot`, `smoothOut`, `snappy`), smooth `slide` workspace animations, `popin 88%` window animations, `rounding = 8`, `dim_inactive = true`, amber 3px maximized/fullscreen border, and `cursor.no_warps = true`.
- **Full-Width Indicator Plugin (`config/omarchy/plugins/han.fullwidth/`)**: Native Quickshell `BarWidget` plugin shown in `centerBegin` whenever a window is maximized/full-width (`Super + E`), clickable to toggle.
- **Keybindings (`config/hypr/bindings.lua` & `hyprland.lua`)**: Disables preinstalled webapp bindings (`omarchy_preinstalled_bindings = false`), binds `Super + E` for Maximize / Full Width, and tunes `Super + - / =` step resize (`±135` / `±90`).
- **Foot Terminal (`config/foot/foot.ini`)**: Stock `JetBrainsMono Nerd Font:size=15` (calibrated for 2K display) with `resize-delay-ms=20` for fast tiling redraws.
- **CLI Utilities (`local/bin/` & `config/bash/aliases.sh`)**: `omarchy-download` (`aria2c` + `yt-dlp` turbo downloader with Omarchy menu entry), `agyd`, `oc`, `oca`, Starship prompt, and Git identity/settings.

---

## Custom Keybindings

| Keybinding | Action | Description |
| :--- | :--- | :--- |
| `Super + E` | Maximize / Full width | Toggle maximized window with glowing amber border and top-bar indicator (replaces `Super + Alt + F`) |
| `Super + -` / `Super + =` | Horizontal resize | Step-resize active window horizontally (`±135`) |
| `Super + Shift + -` / `Super + Shift + =` | Vertical resize | Step-resize active window vertically (`±90`) |

---

## Repository Structure

```
~/dotfiles/
├── bootstrap.sh                         # Clean user-space symlink and plugin installer
├── AGENTS.md                            # Operational manual for AI coding agents
├── README.md                            # Documentation and keybindings
├── tests/
│   ├── run-all-tests.sh                 # Verification runner
│   └── benchmark_suite.py               # Symlink, Hyprland, and plugin validator
├── config/
│   ├── hypr/
│   │   ├── hyprland.lua                 # Main entrypoint (disables preinstalled webapp bindings)
│   │   ├── input.lua                    # Pointer/touchpad tuning (preserves system layout & 4.6 gestures)
│   │   ├── bindings.lua                 # Super+E maximize and step-resize overrides
│   │   ├── looknfeel.lua                # Bezier curves, workspace/window animations, borders
│   │   ├── monitors.lua                 # Stock 4.6 monitor panel delegation
│   │   └── autostart.lua                # Personal startup apps
│   ├── omarchy/
│   │   ├── shell.json                   # Omarchy 4.6 shell/bar/dock configuration
│   │   ├── extensions/
│   │   │   └── omarchy-menu.jsonc       # Custom menu item (Turbo Downloader)
│   │   └── plugins/
│   │       └── han.fullwidth/           # Native Quickshell bar widget for Super+E indicator
│   │           ├── manifest.json
│   │           ├── BarWidget.qml
│   │           └── i18n/en.json
│   ├── foot/
│   │   └── foot.ini                     # Stock JetBrainsMono font (size 15) with resize-delay-ms=20
│   ├── bash/
│   │   └── aliases.sh                   # Shell aliases (agyd, oc, oca)
│   ├── starship.toml                    # Cross-shell prompt configuration
│   └── git/
│       └── config                       # Git user identity and aliases
└── local/
    └── bin/
        ├── agyd                         # Auto-permission wrapper for Antigravity CLI
        ├── oc                           # OpenCode CLI runner
        ├── oca                          # OpenCode CLI runner with auto-approve permissions
        └── omarchy-download             # Turbo downloader (aria2c + yt-dlp)
```

---

## Installation & Verification

```bash
git clone https://github.com/hangodek/dotfiles.git ~/dotfiles
bash ~/dotfiles/bootstrap.sh

# Verify symlinks, Hyprland config, and bar plugin
bash ~/dotfiles/tests/run-all-tests.sh
```
