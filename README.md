# Han's Dotfiles for Omarchy 4.6+ & Hyprland

Clean, portable user-space dotfiles layered on top of **Omarchy 4.6+**, plus an optional system-level performance tuning layer (`system/`) for Intel Tiger Lake + NVMe LUKS setups. Keeps stock Omarchy desktop integrations, audio stack, keyboard layout, and monitor scaling intact while applying personal Hyprland overrides, top-bar plugins, browser GPU flags, CLI utilities, and kernel/I/O tuning.

---

## What's Customized vs Omarchy 4.6 Defaults

### Kept from Omarchy 4.6 Defaults
- **Audio Stack**: Stock PipeWire / WirePlumber (`48kHz`, `quantum 1024`) layered with a user-space EasyEffects systemd service (`config/systemd/user/easyeffects.service` + `config/easyeffects/`) that auto-loads a calibrated `Panasonic CF-FV1 MaxxAudio` DSP chain exclusively for internal laptop `Speaker` routes and falls back to `Neutral` on headphones/external audio. Requires `easyeffects`, `lsp-plugins-lv2`, and `calf` on fresh installs (seeded automatically into `~/.config/easyeffects/db/easyeffectsrc` by `bootstrap.sh`).
- **Keyboard & Touchpad Gestures**: Preserves the system keyboard layout (`jp`) and Omarchy 4.6 default gestures.
- **Monitor Scaling & Shell Layout**: Uses Omarchy 4.6's monitor panel (`monitors.lua`), `shell.json` schema (`dock`, `centerBegin`/`centerEnd`, `cities`, plugins), and stock `JetBrainsMono Nerd Font`.
- **Window Focus & Tiling**: Uses Hyprland's native bindings (`Super + Arrows` focus, `Super + Shift + Arrows` swap, `Super + T` float, `Super + S` scratchpad).

### User-Space Overrides & Tools
- **Smooth Pointer & Touchpad (`config/hypr/input.lua`)**: `numlock_by_default = false`, `sensitivity = 0.60`, `accel_profile = "adaptive"` for touchpad, `accel_profile = "flat"` for external USB mouse (`yjx-chip-usb-receiver-mouse`), disables the Gojodq (`YJX-CHIP`) dongle's phantom HID keyboard interfaces (`yjx-chip-usb-receiver`, `yjx-chip-usb-receiver-keyboard`, `yjx-chip-usb-receiver-1`) to prevent `Shift+Brightness` spikes and stuck modifiers, `natural_scroll = true`, `clickfinger_behavior = true`, `tap_button_map = "lrm"`, `tap_to_click = true`, `tap_and_drag = true`, `disable_while_typing = false`, `drag_3fg = 0`.
- **Look & Feel (`config/hypr/looknfeel.lua` & `hyprland.lua`)**: Custom Bezier curves (`overshoot`, `smoothOut`, `snappy`), smooth `slide` workspace animations, `popin 88%` window animations, `rounding = 8`, `dim_inactive = true`, amber 3px maximized/fullscreen border, `cursor.no_warps = true`, `special:scratchpad` and `special:spotify` silent floating workspace rules, and Hyprland compositor blur layer rules (`han-adzan-overlay`, `han-break-overlay`).
- **Spotify Web Controller Plugin (`config/omarchy/plugins/han.spotify/`)**: Native Quickshell `BarWidget` + `KeyboardPanel` in `centerBegin` paired with a scoped MV3 Chrome extension (`config/chrome/spotify-bridge/` with `MAIN`-world `page_hook.js` direct Registry `LibraryAPI` / `PlaylistAPI` / `playerAPI` dispatch + Fiber fallback) and Native Messaging Unix socket host (`local/bin/han-spotify-bridge-host`). Validates live bridge socket liveness on startup (clearing stale state across restarts), auto-connects & syncs library/playlists even with collapsed Chrome sidebars, keeps `open.spotify.com` tucked cleanly in `special:spotify`, and offers bar marquee status, DOM/MPRIS seek bar, Chrome PipeWire stream volume slider, Like/Shuffle/Repeat controls, `Liked Songs` + playlists Library (up to 300 tracks), Search, Queue readout, `Show web` / `Hide web` window toggling, and `SmoothWheel.qml` inertia scrolling.
- **Full-Width Indicator Plugin (`config/omarchy/plugins/han.fullwidth/`)**: Native Quickshell `BarWidget` plugin shown in `centerBegin` via Wayland `Hyprland.activeToplevel` IPC (zero subprocess forks) whenever a window is maximized/full-width (`Super + E`), clickable to toggle.
- **Prayer Times & Pre-Adzan Lock Plugin (`config/omarchy/plugins/han.adzan/`)**: Low-overhead offline astronomical prayer schedule and live bar countdown (`Kemenag RI`, `MUIS`, `MWL`, `Umm al-Qura`, `Egyptian`, `ISNA`) in `centerEnd` with auto city detection (`geo.omarchy.org` + Open-Meteo city search), Hijri calendar, pre-adzan desktop notifications, public-domain Opus adzan playback (`pw-play`), queued atomic state writes, `logind` sleep/lid-closed audio & wake resync (`PrepareForSleep` / `LidClosed` + wall-clock stale-lock auto-expiry), and an optional fullscreen blurred pre-adzan lock (`T-5m` lock -> unlockable at `T+5m` post-adzan after audio completes via `I have completed my prayer (Wallahi)`, with verified Sahih Bukhari/Muslim Hadiths in Arabic + EN/ID, MPRIS auto-pause, and 1-click `Emergency Dismiss`).
- **Screen Break Plugin (`config/omarchy/plugins/han.break/`)**: Two-tier ergonomic rest reminder in `centerBegin` (`20m / 25s` 20-20-20 eye break + `50m / 10m` long recovery break) with persistent timers across shell reloads, multi-monitor blurred lock overlay, MPRIS media auto-pause, two-stage event-driven smart idle/sleep/lid-closed tracking (`30s` auto-pause via `ext-idle-notify-v1` + `2m` micro reset / `10m` long reset with clamshell external-monitor awareness via `logind`), prayer-window coordination with `han.adzan`, right-click quick pause/resume, and 1-click `Emergency Exit`.
- **Antigravity Account Switcher Plugin (`config/omarchy/plugins/han.agy-accounts/`)**: Native Quickshell `BarWidget` + `PopupCard` plugin in the `right` bar section (icon-only bar indicator by default with optional inline `Show name in bar` toggle and right-click cycle) for one-click Antigravity (`agy`) multi-account switching backed by GNOME Keyring, showing 5h/weekly quota bars, custom labels, interactive `agy login` add-account flow, and layout-preserving Hyprland restart/resume of open `agy` sessions (gated in-place window swap before closing the previous terminal so tiling, floating, maximized, and background-workspace layouts stay intact).
- **System Monitor Plugin (`config/omarchy/plugins/han.system-monitor/`)**: Native Quickshell `Panel` (`KeyboardPanel`) dashboard in the `right` bar section (inspired by `harshith.system-monitor`, MIT) with fixed-width bar modes (`Adaptive`, `CPU`, `Memory`, `GPU`, `Temp`, `Power`, `Both`, `Icon`), Intel `xe` GPU busy % (`idle_residency_ms`) and clock telemetry alongside `amdgpu`, 2-minute Canvas sparklines, per-core strip, top CPU/RAM processes with two-step `SIGTERM`, AC/battery & `omarchy-powerprofiles-set` controls, x86 `hwmon` (`coretemp`, `nvme`, `iwlwifi`) discovery, ZRAM compression ratio, mirrored network throughput, deferred disk/sensor sampling when collapsed, and clickable local mount capacity rows.
- **Keybindings (`config/hypr/bindings.lua` & `hyprland.lua`)**: Disables preinstalled webapp bindings (`omarchy_preinstalled_bindings = false`), binds `Super + E` for Maximize / Full Width, `Super + Shift + M` to toggle the Spotify Web window, and tunes `Super + - / =` step resize (`±135` / `±90`).
- **Google Chrome GPU Flags & Spotify Bridge (`config/chrome/` & `local/bin/han-spotify-bridge-install`)**: Enables Wayland Ozone, `--enable-gpu-rasterization`, `--enable-zero-copy`, `--ignore-gpu-blocklist`, VA-API zero-copy decode/encode (`AcceleratedVideoDecodeLinuxGL`, `AcceleratedVideoDecodeLinuxZeroCopyGL`, `AcceleratedVideoEncoder`), and automates clean-install packaging of the `han-spotify-bridge` MV3 extension (`~/.local/share/han-spotify-bridge/signing.pem` locally generated outside git -> signed CRX3 + `updates.xml` + `/etc/opt/chrome/policies/managed/han-spotify.json` via `ExtensionInstallForcelist`, plus `--load-extension` fallback for Chromium/Brave/Edge).
- **Foot Terminal (`config/foot/foot.ini`)**: Stock `JetBrainsMono Nerd Font:size=15` (calibrated for 2K display) with `resize-delay-ms=20` for fast tiling redraws.
- **CLI Utilities (`local/bin/` & `config/bash/aliases.sh`)**: `omarchy-download` (`aria2c` + `yt-dlp` turbo downloader with Omarchy menu entry), `han-spotify-bridge-host`, `han-spotify-bridge-install`, `agyd`, `oc`, `oca`, Starship prompt, and Git identity/settings.

### Optional System-Level Performance Tuning (`system/`)
Applied opt-in via `sudo bash ~/dotfiles/system/apply-system-tuning.sh` (kept separate from `bootstrap.sh` so user-space restore needs no root):
- **Kernel & GPU (`limine-entry-tool.d/`, `mkinitcpio.conf.d/`)**: Prioritizes `linux-cachyos-bore-lto` (`x86-64-v4`, Clang ThinLTO, BORE, 1000Hz) alongside `linux-omarchy` fallback, loads `xe` DRM driver in initramfs for Tiger Lake Iris Xe (`i915.force_probe=!9a49 xe.force_probe=9a49 xe.enable_psr=0`), and applies `mitigations=off audit=0 nowatchdog`.
- **Storage & Network (`apply-system-tuning.sh`, `modprobe.d/99-bbr3.conf`, `sysctl.d/99-zz-bbr3.conf`)**: Adds `no-write-workqueue` alongside `no-read-workqueue` for LUKS NVMe encryption, loads `tcp_bbr3` via modprobe with fallback to `tcp_bbr`, and selects `net.ipv4.tcp_congestion_control = bbr3` on CachyOS kernels while keeping `bbr` on `linux-omarchy`.
- **AC/Battery & Power-Saver Hardware Tuning (`udev/rules.d/99-ac-performance.rules`, `systemd/system/han-power-profile-watcher.service`, `NetworkManager/dispatcher.d/99-han-power-tuning`, `han-power-tuning`, `han-power-profile-watcher`)**: Watches `power-profiles-daemon` under `graphical.target` (avoiding the `multi-user.target` ordering cycle), `logind` wake events, AC/battery udev events, and NetworkManager link-up events. Keeps `xe.enable_psr=0`, Hyprland animations/blur, and Intel DPTF `0000:00:04.0` (`proc_thermal`, forced `on`) untouched, deauthorizes and auto-suspends the unused internal Sierra Wireless EM7430 LTE modem (`1199:9071`) plus idle PCI endpoints (SD reader, unplugged Ethernet, GNA/ISH/telemetry/CSME) across all modes, provides an `i915` `gt_min_freq_mhz` fallback when `xe` is inactive, and switches between:
  - **Super `power-saver`** (active whenever `power-saver` is selected): CPU `powersave` (`EPP=power`, `EPB=15`) + `no_turbo=1` + `hwp_dynamic_boost=0`, `xe` GPU `power_profile=power_saving` + `min_freq=rpn_freq` (100 MHz, or `gt_RPn_freq_mhz` on `i915`), NVMe `kyber` + `pm_qos=100000` (PS4 APST), `pcie_aspm=powersupersave`, Wi-Fi `power_save on`, and `snd_hda_intel` `power_save=1`.
  - **`balanced`** (battery & AC): keeps full Turbo (`no_turbo=0`, `hwp_dynamic_boost=1`), `xe` `power_profile=base` / 600 MHz `rpe_freq` (`gt_RP1_freq_mhz` on `i915`), `pcie_aspm=default`, `pm_qos=15000` (allows NVMe PS3, blocks PS4 stalls), Wi-Fi `power_save off`, `snd_hda_intel` `power_save=10`, and `kyber` on battery / `none` (`iostats=0`) on AC.
  - **`performance`**: `powersave` (active HWP, or `performance` on non-active drivers), Turbo enabled, `xe` `base` / 600 MHz `rpe_freq` (`gt_RP1_freq_mhz` on `i915`), Wi-Fi `power_save off`, and `kyber` / `pm_qos=15000` / `aspm=default` on battery or `none` / `iostats=0` / `pm_qos=0` / `pcie_aspm=performance` on AC.
- **Panasonic Let's Note EC Fan & `thermald` Integration (`apply-system-tuning.sh`, `panafanpwrd.conf`, `modules-load.d/acpi_call.conf`, `thermald.service.d/20-panasonic-no-adaptive.conf`)**: Automatically detected on `Panasonic Corporation` DMI hardware during `apply-system-tuning.sh`. Installs matching kernel headers, `dkms`, `acpi_call-dkms`, `python-jeepney`, persists `acpi_call` via `/etc/modules-load.d/acpi_call.conf`, builds/installs `panafanpwr` from the AUR if missing, deploys `/etc/panafanpwrd.conf` (auto-enabling `platform_id_override = CFSV1-2` on `CFFV1*` models), drops `--adaptive` from `thermald` so missing PSVT sensors do not fail-restart on boot, and links `panafanpwrd-ppd.service` under `graphical.target.wants/` alongside `panafanpwrd.socket` and `panafanpwrd-resume.service`.
- **Process Prioritization (`ananicy-cpp` + `cachyos-ananicy-rules`)**: Enabled automatically when installed to prioritize foreground compositor/browser/audio workloads over background tasks.
- **Lid-Close Suspend on AC (`systemd/logind.conf.d/99-lid-suspend-override.conf`)**: Overrides Omarchy's `30-lid-external-power.conf` (`HandleLidSwitchExternalPower=ignore`) with `HandleLidSwitchExternalPower=suspend` so closing the lid on AC power suspends when undocked (`HandleLidSwitchDocked=ignore` remains active for external displays).

---

## Custom Keybindings

| Keybinding | Action | Description |
| :--- | :--- | :--- |
| `Super + E` | Maximize / Full width | Toggle maximized window with glowing amber border and top-bar indicator (replaces `Super + Alt + F`) |
| `Super + Shift + M` | Toggle Spotify Web window | Move Spotify Web between silent `special:spotify` background and active workspace |
| `Super + -` / `Super + =` | Horizontal resize | Step-resize active window horizontally (`±135`) |
| `Super + Shift + -` / `Super + Shift + =` | Vertical resize | Step-resize active window vertically (`±90`) |

---

## Plugin IPC Commands

Useful shell IPC commands exposed by the custom plugins (`omarchy-shell -q <plugin> <method>`):

| Command | Action |
| :--- | :--- |
| `omarchy-shell -q han.adzan testLock` | Preview the blurred prayer lock overlay (unlocks after 5s; `Emergency Dismiss` works anytime) |
| `omarchy-shell -q han.adzan testAudio` / `stopAudio` | Play or stop adzan audio |
| `omarchy-shell -q han.break previewMicro` / `previewLong` | Preview the 20-20-20 or long-break overlay |
| `omarchy-shell -q han.break breakMicro` / `breakLong` | Start an immediate eye break or long recovery break |
| `omarchy-shell -q han.break pause30` / `resume` / `reset` | Pause breaks for 30 minutes, resume, or reset timers |
| `omarchy-shell -q han.agy-accounts next` / `refresh` | Cycle to next Antigravity account or refresh quota |
| `omarchy-shell -q han.system-monitor cycleMode` | Cycle system monitor bar display mode |

---

## Repository Structure

```
~/dotfiles/
├── .gitignore                                      # Ignores Python caches, backups, and temp artifacts
├── bootstrap.sh                                    # User-space symlink, preset, systemd, and plugin installer
├── AGENTS.md                                       # Operational manual for AI coding agents
├── README.md                                       # Documentation and keybindings
├── tests/
│   ├── run-all-tests.sh                            # Verification runner
│   ├── benchmark_suite.py                          # Symlink, Hyprland, and plugin validator
│   └── test_system_tuning.sh                       # System tuning script, unit, and mock-sysfs tests
├── config/
│   ├── hypr/
│   │   ├── hyprland.lua                            # Main entrypoint (disables preinstalled webapp bindings)
│   │   ├── input.lua                               # Pointer/touchpad tuning and phantom mouse-keyboard suppression (preserves jp layout & 4.6 gestures)
│   │   ├── bindings.lua                            # Super+E maximize and step-resize overrides
│   │   ├── looknfeel.lua                           # Bezier curves, workspace/window animations, borders
│   │   ├── monitors.lua                            # Stock 4.6 monitor panel delegation
│   │   └── autostart.lua                           # Personal startup apps
│   ├── omarchy/
│   │   ├── shell.json                              # Omarchy 4.6 shell/bar/dock configuration
│   │   ├── extensions/
│   │   │   └── omarchy-menu.jsonc                  # Custom menu item (Turbo Downloader)
│   │   └── plugins/
│   │       ├── han.adzan/                          # Prayer countdown, adzan audio, and blurred pre-adzan lock overlay
│   │       │   ├── manifest.json
│   │       │   ├── BarWidget.qml
│   │       │   ├── LockOverlay.qml
│   │       │   ├── SmoothWheel.qml
│   │       │   ├── PrayerMath.js
│   │       │   ├── Hadiths.js
│   │       │   ├── assets/
│   │       │   ├── i18n/
│   │       │   └── tests/
│   │       ├── han.agy-accounts/                   # Antigravity (agy) multi-account switcher & auto-resume plugin
│   │       │   ├── manifest.json
│   │       │   ├── BarWidget.qml
│   │       │   ├── SmoothWheel.qml
│   │       │   ├── Model.js
│   │       │   ├── agy_accounts.py
│   │       │   ├── assets/
│   │       │   ├── i18n/en.json
│   │       │   └── tests/
│   │       ├── han.break/                          # Two-tier eye/long break overlay with Wayland IdleMonitor reset
│   │       │   ├── manifest.json
│   │       │   ├── BarWidget.qml
│   │       │   ├── BreakOverlay.qml
│   │       │   ├── SmoothWheel.qml
│   │       │   ├── BreakLogic.js
│   │       │   ├── i18n/
│   │       │   └── tests/
│   │       ├── han.fullwidth/                      # Native Quickshell bar widget for Super+E indicator
│   │       │   ├── manifest.json
│   │       │   ├── BarWidget.qml
│   │       │   └── i18n/en.json
│   │       ├── han.spotify/                        # Background Spotify Web controller, library/search/queue panel
│   │       │   ├── manifest.json
│   │       │   ├── SpotifyWidget.qml
│   │       │   ├── SmoothWheel.qml
│   │       │   ├── Model.js
│   │       │   ├── spotify_ctl.py
│   │       │   ├── i18n/
│   │       │   └── tests/
│   │       └── han.system-monitor/                 # x86/Intel xe system monitor dashboard & bar widget
│   │           ├── LICENSE
│   │           ├── manifest.json
│   │           ├── Panel.qml
│   │           ├── Metrics.qml
│   │           ├── SmoothWheel.qml
│   │           ├── Model.js
│   │           ├── Sparkline.qml
│   │           ├── discover-sensors.sh
│   │           ├── top-procs.sh
│   │           ├── i18n/en.json
│   │           └── tests/
│   ├── chrome/
│   │   ├── chrome-flags.conf                       # Wayland, GPU rasterization, zero-copy, VA-API flags & extension loader
│   │   └── spotify-bridge/                         # MV3 Chrome extension (`page_hook.js`, `content.js`, `background.js`) scoped to open.spotify.com
│   ├── easyeffects/
│   │   ├── autoload/output/                        # Speaker-only autoload mapping (`HiFi__Speaker__sink:Speaker.json`)
│   │   └── output/                                 # `Panasonic CF-FV1 MaxxAudio.json` and `Neutral.json` fallback presets
│   ├── systemd/user/
│   │   └── easyeffects.service                     # Graphical-session EasyEffects background service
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
│       ├── han-spotify-bridge-host                 # Chrome Native Messaging host & Unix RPC socket bridge
│       ├── han-spotify-bridge-install              # CRX3 packager & Chrome Managed Policy installer for spotify-bridge
│       ├── oc                                      # OpenCode CLI runner
│       ├── oca                                     # OpenCode CLI runner with auto-approve permissions
│       └── omarchy-download                        # Turbo downloader (aria2c + yt-dlp)
└── system/
    ├── apply-system-tuning.sh                      # Opt-in root installer for kernel, LUKS, BBRv3, AC tuning, and Panasonic fan control
    ├── etc/
    │   ├── NetworkManager/dispatcher.d/
    │   │   └── 99-han-power-tuning                 # Re-apply Wi-Fi power_save and tuning on link up
    │   ├── limine-entry-tool.d/
    │   │   ├── 99-gpu-and-cpu-tuning.conf          # xe driver, xe.enable_psr=0, mitigations=off, audit=0, nowatchdog
    │   │   └── zz-cachyos-boot-order.conf          # Prioritize linux-cachyos-bore-lto in Limine
    │   ├── mkinitcpio.conf.d/
    │   │   └── 99-xe-module.conf                   # Include xe module in early initramfs/UKI
    │   ├── modprobe.d/
    │   │   └── 99-bbr3.conf                        # Load tcp_bbr3 when available, fallback to tcp_bbr
    │   ├── modules-load.d/
    │   │   └── acpi_call.conf                      # Load acpi_call on Panasonic hardware for panafanpwr
    │   ├── panafanpwrd.conf                        # Default panafanpwrd config (CFSV1-2 override applied on CFFV1*)
    │   ├── sysctl.d/
    │   │   └── 99-zz-bbr3.conf                     # Set net.ipv4.tcp_congestion_control = bbr3
    │   ├── systemd/
    │   │   ├── logind.conf.d/
    │   │   │   └── 99-lid-suspend-override.conf    # Suspend on lid close even on AC power
    │   │   └── system/
    │   │       ├── han-power-profile-watcher.service # Watch power-profiles-daemon & wake events under graphical.target
    │   │       └── thermald.service.d/
    │   │           └── 20-panasonic-no-adaptive.conf # Skip failing PSVT --adaptive mode on Panasonic firmware
    │   └── udev/rules.d/
    │       └── 99-ac-performance.rules             # Trigger power tuning on Mains/NVMe and disable LTE modem
    └── usr/local/bin/
        ├── han-power-profile-watcher               # D-Bus monitor daemon for power profile & wake changes
        └── han-power-tuning                        # Switch CPU, Xe/i915 GPU, NVMe, ASPM, PCI, USB, Wi-Fi, and audio tuning
```

---

## Installation & Verification

```bash
git clone https://github.com/hangodek/dotfiles.git ~/dotfiles
bash ~/dotfiles/bootstrap.sh

# Optional: apply system-level kernel, LUKS, BBRv3, and AC tuning
sudo bash ~/dotfiles/system/apply-system-tuning.sh

# Verify symlinks, Hyprland config, and plugins
bash ~/dotfiles/tests/run-all-tests.sh
```
