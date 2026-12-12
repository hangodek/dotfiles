# Han's Dotfiles for Omarchy 4.6+ & Hyprland

Clean, portable user-space dotfiles layered on top of **Omarchy 4.6+**, plus an optional system-level performance tuning layer (`system/`) for Intel Tiger Lake + NVMe LUKS setups. Keeps stock Omarchy desktop integrations, audio stack, keyboard layout, and monitor scaling intact while applying personal Hyprland overrides, top-bar plugins, browser GPU flags, CLI utilities, and kernel/I/O tuning.

---

## What's Customized vs Omarchy 4.6 Defaults

### Kept from Omarchy 4.6 Defaults
- **Audio Stack**: Stock PipeWire / WirePlumber (`48kHz`, `quantum 1024`) with optional user-space EasyEffects (`~/.local/share/easyeffects/`).
- **Keyboard & Touchpad Gestures**: Preserves the system keyboard layout (`jp`) and Omarchy 4.6 default gestures.
- **Monitor Scaling & Shell Layout**: Uses Omarchy 4.6's monitor panel (`monitors.lua`), `shell.json` schema (`dock`, `centerBegin`/`centerEnd`, `cities`, plugins), and stock `JetBrainsMono Nerd Font`.
- **Window Focus & Tiling**: Uses Hyprland's native bindings (`Super + Arrows` focus, `Super + Shift + Arrows` swap, `Super + T` float, `Super + S` scratchpad).

### User-Space Overrides & Tools
- **Smooth Pointer & Touchpad (`config/hypr/input.lua`)**: `numlock_by_default = false`, `sensitivity = 0.60`, `accel_profile = "adaptive"` for touchpad, `accel_profile = "flat"` for external USB mouse, `natural_scroll = true`, `clickfinger_behavior = true`, `tap_button_map = "lrm"`, `tap_to_click = true`, `tap_and_drag = true`, `disable_while_typing = false`, `drag_3fg = 0`.
- **Look & Feel (`config/hypr/looknfeel.lua`)**: Custom Bezier curves (`overshoot`, `smoothOut`, `snappy`), smooth `slide` workspace animations, `popin 88%` window animations, `rounding = 8`, `dim_inactive = true`, amber 3px maximized/fullscreen border, `cursor.no_warps = true`, and `special:scratchpad` workspace rule.
- **Full-Width Indicator Plugin (`config/omarchy/plugins/han.fullwidth/`)**: Native Quickshell `BarWidget` plugin shown in `centerBegin` whenever a window is maximized/full-width (`Super + E`), clickable to toggle.
- **Keybindings (`config/hypr/bindings.lua` & `hyprland.lua`)**: Disables preinstalled webapp bindings (`omarchy_preinstalled_bindings = false`), binds `Super + E` for Maximize / Full Width, and tunes `Super + - / =` step resize (`±135` / `±90`).
- **Google Chrome GPU Flags (`config/chrome/chrome-flags.conf`)**: Enables Wayland Ozone, `--enable-gpu-rasterization`, `--enable-zero-copy`, `--ignore-gpu-blocklist`, and VA-API zero-copy decode/encode (`AcceleratedVideoDecodeLinuxGL`, `AcceleratedVideoDecodeLinuxZeroCopyGL`, `AcceleratedVideoEncoder`).
- **Foot Terminal (`config/foot/foot.ini`)**: Stock `JetBrainsMono Nerd Font:size=15` (calibrated for 2K display) with `resize-delay-ms=20` for fast tiling redraws.
- **CLI Utilities (`local/bin/` & `config/bash/aliases.sh`)**: `omarchy-download` (`aria2c` + `yt-dlp` turbo downloader with Omarchy menu entry), `agyd`, `oc`, `oca`, Starship prompt, and Git identity/settings.

### Optional System-Level Performance Tuning (`system/`)
Applied opt-in via `sudo bash ~/dotfiles/system/apply-system-tuning.sh` (kept separate from `bootstrap.sh` so user-space restore needs no root):
- **Kernel & GPU (`limine-entry-tool.d/`, `mkinitcpio.conf.d/`)**: Prioritizes `linux-cachyos-bore-lto` (`x86-64-v4`, Clang ThinLTO, BORE, 1000Hz) alongside `linux-omarchy` fallback, loads `xe` DRM driver in initramfs for Tiger Lake Iris Xe (`i915.force_probe=!9a49 xe.force_probe=9a49 xe.enable_psr=0`), and applies `mitigations=off audit=0 nowatchdog`.
- **Storage & Network (`apply-system-tuning.sh`, `modprobe.d/99-bbr3.conf`, `sysctl.d/99-zz-bbr3.conf`)**: Adds `no-write-workqueue` alongside `no-read-workqueue` for LUKS NVMe encryption, loads `tcp_bbr3` via modprobe with fallback to `tcp_bbr`, and selects `net.ipv4.tcp_congestion_control = bbr3` on CachyOS kernels while keeping `bbr` on `linux-omarchy`.
- **AC vs Battery Udev Tuning (`udev/rules.d/99-ac-performance.rules`, `han-power-tuning`)**: Switches automatically on charger plug/unplug between max AC performance (`scaling_governor=performance`, NVMe `scheduler=none`, `iostats=0`, `pm_qos=0`, `pcie_aspm=performance`) and Omarchy battery defaults (`powersave`, `kyber`, `iostats=1`, `pm_qos=15000`, `pcie_aspm=default`).
- **Process Prioritization (`ananicy-cpp` + `cachyos-ananicy-rules`)**: Enabled automatically when installed to prioritize foreground compositor/browser/audio workloads over background tasks.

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
├── bootstrap.sh                                    # User-space symlink and plugin installer
├── AGENTS.md                                       # Operational manual for AI coding agents
├── README.md                                       # Documentation and keybindings
├── tests/
│   ├── run-all-tests.sh                            # Verification runner
│   └── benchmark_suite.py                          # Symlink, Hyprland, and plugin validator
├── config/
│   ├── hypr/
│   │   ├── hyprland.lua                            # Main entrypoint (disables preinstalled webapp bindings)
│   │   ├── input.lua                               # Pointer/touchpad tuning (preserves jp layout & 4.6 gestures)
│   │   ├── bindings.lua                            # Super+E maximize and step-resize overrides
│   │   ├── looknfeel.lua                           # Bezier curves, workspace/window animations, borders
│   │   ├── monitors.lua                            # Stock 4.6 monitor panel delegation
│   │   └── autostart.lua                           # Personal startup apps
│   ├── omarchy/
│   │   ├── shell.json                              # Omarchy 4.6 shell/bar/dock configuration
│   │   ├── extensions/
│   │   │   └── omarchy-menu.jsonc                  # Custom menu item (Turbo Downloader)
│   │   └── plugins/
│   │       └── han.fullwidth/                      # Native Quickshell bar widget for Super+E indicator
│   │           ├── manifest.json
│   │           ├── BarWidget.qml
│   │           └── i18n/en.json
│   ├── chrome/
│   │   └── chrome-flags.conf                       # Wayland, GPU rasterization, zero-copy, VA-API flags
│   ├── foot/
│   │   └── foot.ini                                # Stock JetBrainsMono font (size 15) with resize-delay-ms=20
│   ├── bash/
│   │   └── aliases.sh                              # Shell aliases (agyd, oc, oca)
│   ├── starship.toml                               # Cross-shell prompt configuration
│   └── git/
│       └── config                                  # Git user identity and aliases
├── local/
│   └── bin/
│       ├── agyd                                    # Auto-permission wrapper for Antigravity CLI
│       ├── oc                                      # OpenCode CLI runner
│       ├── oca                                     # OpenCode CLI runner with auto-approve permissions
│       └── omarchy-download                        # Turbo downloader (aria2c + yt-dlp)
└── system/
    ├── apply-system-tuning.sh                      # Opt-in root installer for kernel, LUKS, BBRv3, and AC udev tuning
    ├── etc/
    │   ├── limine-entry-tool.d/
    │   │   ├── 99-gpu-and-cpu-tuning.conf          # xe driver, xe.enable_psr=0, mitigations=off, audit=0, nowatchdog
    │   │   └── zz-cachyos-boot-order.conf          # Prioritize linux-cachyos-bore-lto in Limine
    │   ├── mkinitcpio.conf.d/
    │   │   └── 99-xe-module.conf                   # Include xe module in early initramfs/UKI
    │   ├── modprobe.d/
    │   │   └── 99-bbr3.conf                        # Load tcp_bbr3 when available, fallback to tcp_bbr
    │   ├── sysctl.d/
    │   │   └── 99-zz-bbr3.conf                     # Set net.ipv4.tcp_congestion_control = bbr3
    │   └── udev/rules.d/
    │       └── 99-ac-performance.rules             # Trigger AC/battery hardware tuning on Mains/NVMe events
    └── usr/local/bin/
        └── han-power-tuning                        # Switch CPU governor, NVMe queue/APST, and PCIe ASPM by AC state
```

---

## Installation & Verification

```bash
git clone https://github.com/hangodek/dotfiles.git ~/dotfiles
bash ~/dotfiles/bootstrap.sh

# Optional: apply system-level kernel, LUKS, BBRv3, and AC tuning
sudo bash ~/dotfiles/system/apply-system-tuning.sh

# Verify symlinks, Hyprland config, and bar plugin
bash ~/dotfiles/tests/run-all-tests.sh
```
