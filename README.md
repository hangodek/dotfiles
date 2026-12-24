# Han's Dotfiles for Omarchy 4.6+ & Hyprland

Portable user-space dotfiles layered on top of **Omarchy 4.6+**, plus an opt-in system tuning layer (`system/`) for Intel Tiger Lake laptops (calibrated on Panasonic CF-FV1 with NVMe LUKS). Keeps stock Omarchy desktop integrations, PipeWire/WirePlumber, `jp` keyboard layout, and monitor scaling intact.

---

## Quick Start

```bash
git clone https://github.com/hangodek/dotfiles.git ~/dotfiles
bash ~/dotfiles/bootstrap.sh

# User-space only (skip root system tuning, CachyOS repo/kernel, and packages)
bash ~/dotfiles/bootstrap.sh --user-only

# Or run system tuning standalone (CachyOS repo/kernel, LUKS, BBRv3, power-saver, Panasonic fan/keyd, gaming & Concat)
sudo bash ~/dotfiles/system/apply-system-tuning.sh

# Check or update user-space TuxBlox & GE-Proton manually
han-gaming-setup --check
han-gaming-setup --update

# Verify symlinks, Hyprland config, plugins, and system tuning tests
bash ~/dotfiles/tests/run-all-tests.sh
```

---

## What's Included

### Omarchy Shell & Plugins (`config/omarchy/`)

- **`han.adzan`**: Offline prayer countdown (`Kemenag RI`, `MUIS`, `MWL`, etc.) in `centerEnd`, Opus adzan playback (`pw-play`), pre-adzan desktop notifications, optional blurred pre-adzan lock (`T-5m` to `T+5m`), and MPRIS smart-snapshot pause/auto-resume coordinated with `han.break` via `~/.local/state/han.media/paused.json` (`resumeMediaAfterLock`).
- **`han.agy-accounts`**: Antigravity (`agy`) multi-account switcher in `right` backed by GNOME Keyring, per-account quota bars with age/expiry, layout-preserving terminal restart/resume, opt-in `autoSwitch` at `0%` quota (periodic quota polling plus incremental `agy` session log exhaustion detection with cooldown/backoff and `auto-switch.json` state), and `syncRemoteControl` (preserves `--remote-control` on resumed `/remote-control` sessions and restarts an active `antigravity-cli-daemon.service`).
- **`han.bettercap`**: Bettercap LAN device manager, live event/log viewer, and module controller in `right` with kinetic `SmoothWheel` scrolling, scroll-anchor preservation across polls, expandable per-device target actions (`Sniff IP`, `ARP Spoof`, `Filter Log`, `Deep Probe`, persistent MAC `Alias`, inline `$IP`/`$MAC` command runner), configurable `ModuleCard` panels (`net.sniff`, `arp.spoof` (explicit target required), `http.proxy`, `dns.proxy`, `dns.spoof`), on-demand log fetching (`n=80` rolling buffer), `Eco` mode (`ecoMode: true`, filters `zeroconf.browsing` spam, throttles `net.probe.throttle` to `100ms`, disables idle `zerogod.discovery`, and auto-pauses active probing 5s after popup close when `net.sniff`/`arp.spoof` are idle), `Rescan` (`net.clear`) with dimmed/sorted `idle` badges, on-demand multi-protocol `probe_device.py` (`mDNS`/`SSDP`/`WSD`/`NBNS`/`PTR`/`Cast`/`HTTP`/`HTTPS`/`RTSP`) plus passive event hints (`User-Agent`/`DHCP`/`DNS`), offline Apple model DB (`DeviceDb.js`, 987 IDs from `appledb.dev`), offline IEEE OUI fallback (`oui.tsv`, 40,734 prefixes, 0 KB idle RAM), and sudo-less background daemon launch (configured automatically by `system/apply-system-tuning.sh` and preserved across upgrades by `99-bettercap-setcap.hook`).
- **`han.break`**: Two-tier eye/recovery break timer (`20m/25s` and `50m/10m`) in `centerBegin` with Wayland `IdleMonitor` pause/reset and pre-idle time rewind, MPRIS smart-snapshot pause/auto-resume (`resumeMediaAfterBreak`) coordinated with `han.adzan` via `~/.local/state/han.media/paused.json`, and prayer coordination.
- **`han.fullwidth`**: Top-bar indicator in `centerBegin` shown whenever the active window is maximized (`Super + E`).
- **`han.idle-suspend`**: Headless `service` plugin that runs `systemctl suspend` after 20 minutes idle on battery (`batteryTimeoutSeconds: 1200`, off on AC via `acTimeoutSeconds: 0` in `shell.json`) while respecting `stay-awake`, `suspend-off`, and Wayland/`ScreenSaver` idle inhibitors.
- **`han.power-control`**: Aligned navbar fan & TDP controller in `right` displaying live fan speed (`0%`..`100%` in custom/manual modes, `Auto` in EC auto) with 4 custom-curve presets (`Silent`/`Cool`/`Studio`/`Max`, re-applied after login when the system profile still matches, switched via `busctl set-property` so Omarchy's remembered `ac`/`battery` default is preserved), manual `Cool`/`Quiet`/`Manual`/`Custom` modes (`55°->0%, 56°->30%, 68°->60%, 75°->100%` curve with smoothed temperature; a running fan only stops `5°` below the off point after at least 60 s, so it does not cycle on and off, sending `fan-speed 0` then `fan-profile quiet` so `0%` stops the fan), automatic release of `custom`/`manual` overrides back to EC auto (`quiet` on `power-saver`/`balanced`, `cool` on `performance`) on `power-profiles-daemon` changes and post-sleep profile changes without wake replay conflicts, synchronized dual-fan control (`TFN1` via `panafanpwr` and secondary `TFN2` via `han-power-ctl set-aux-fan`), `power-profiles-daemon` (`System Profile` with matching RAPL limits applied on every switch: `10W/35W`, `15W/35W`, `28W/60W`), Panasonic EC (`eco`/`perf`), and Intel RAPL `PL1`/`PL2` Watt sliders (requires `panafanpwr` and `sudo bash ~/dotfiles/system/apply-system-tuning.sh` for passwordless `han-power-ctl` fan/Watt writes).
- **`han.spotify`**: Chrome Spotify Web controller in `centerBegin` + MV3 extension (`config/chrome/spotify-bridge/`) + Native Messaging host (`han-spotify-bridge-host`) keeping `open.spotify.com` in `special:spotify`, with synced bar lyrics via LRCLIB (`showLyricsInBar`, `lyricsOffsetMs`).
- **`han.system-monitor`**: Collapsible CPU, RAM, Intel `xe`/AMD GPU, temperature, battery wattage, ZRAM, network, and disk monitor panel in `right` (power profile switching lives solely in `han.power-control`).

### Desktop, Browser, Audio & CLI (`config/` & `local/bin/`)

- **Hyprland (`config/hypr/`)**: Custom pointer/touchpad acceleration (`scroll_factor = 0.7`), phantom Gojodq (`YJX-CHIP`) keyboard suppression, animations/borders, blur rules, Roblox Studio XWayland focus/blur rules, and `Super + E` / resize bindings.
- **Audio (`config/easyeffects/` & `config/systemd/user/`)**: Stock PipeWire (`48kHz`, `quantum 1024`) with user-service EasyEffects applying the `Laptop` output preset (gate, compressor, 4-band multiband compressor, 10-band EQ, `Dolby ATMOS ((128K MP3)) 1.Default` `zita-convolver` IR, and limiter) across speakers and output fallbacks (`easyeffects` and `lsp-plugins-lv2` are installed automatically by `system/apply-system-tuning.sh`).
- **Google Chrome (`config/chrome/`)**: Wayland Ozone, GPU rasterization, zero-copy VA-API flags, and automated CRX3 managed policy install for `han-spotify-bridge`.
- **Terminal & Shell (`config/foot/`, `config/bash/`, `local/bin/`)**: `foot` (`monospace:size=15` resolving to `SF Mono` with `JetBrainsMono Nerd Font` icon fallback, `gamma-correct-blending=yes`, and `[tweak] surface-bit-depth=8-bit`), Starship prompt, Git config, `omarchy-download` (`aria2c` + `yt-dlp`), `han-gaming-setup` (TuxBlox + latest GE-Proton), `studio-mcp-lazy` (lazy stdio proxy for TuxBlox `StudioMCP.exe`), `agyd`, `oc`, and `oca`.
- **Retina-Style Global Typography (`config/fontconfig/`, `config/uwsm/`, `config/gtk-3.0/`, `config/gtk-4.0/`, `config/qtengine/`, `config/omarchy/shell.toml`)**: Grayscale AA (`rgba=none`, `lcdfilter=lcdnone`), `hintnone` with native Adobe CFF stem darkening (`FREETYPE_PROPERTIES` `cff:no-stem-darkening=0` + `darkening-parameters=500,450,1000,350,1667,350,2500,0`), optical size switching (`SF Pro Text` `<20pt` / `SF Pro Display` `>=20pt`, `New York Small/Medium/Large`, and `SF Mono` with `JetBrainsMono Nerd Font` icon fallback), global aliases for common web/UI families (`Arial`, `Helvetica`, `Helvetica Neue`, `Roboto`, `Open Sans`, `Segoe UI`, `Verdana`, `Tahoma`, `Times New Roman`, `Georgia`, `Courier New`, `Consolas`, `Menlo`, etc.), matching GTK3/GTK4/Qt settings, and `base-size = 20` in `shell.toml` with GTK `text-scaling-factor = 1.6364` (calibrated for stock `scale: 1` on `2160x1440`; adjust with `omarchy display text size <9-20>` on other displays). Proprietary Apple `.otf` binaries are not committed to this repository; install them locally under `~/.local/share/fonts/macfonts/` (otherwise fontconfig falls back to `inter-font` / `Noto Serif` / `JetBrainsMono Nerd Font`). Compatibility & overhead notes: grayscale AA and `surface-bit-depth=8-bit` in `foot` keep rendering overhead negligible; `Arial` / `Times New Roman` / `Courier New` substitution may slightly shift line wraps or page breaks in exact-layout PDF/Office documents; `Font Awesome`, Nerd Font icons, Arabic (`lang=ar`), CJK JP, color emoji, and Wine/Proton apps are unaffected; and websites loading custom `@font-face` webfonts retain their glyphs while receiving `hintnone` + grayscale FreeType rendering.
- **Gaming, Roblox Studio, Concat & Windows Compatibility (`config/gamemode/gamemode.ini`, `local/bin/han-gaming-setup`, `local/bin/studio-mcp-lazy`, `hooks/post-update.d/`, `system/apply-system-tuning.sh`)**:
  - **User-space (`bootstrap.sh`)**: Symlinks `~/.config/gamemode.ini` (`desiredgov=powersave`, `igpu_power_threshold=-1`, `disable_splitlock=0`, `renice=10`, `ioprio=0`, `inhibit_screensaver=1`, and `powerprofilesctl set performance` / `omarchy-powerprofiles-set autodetect` hooks compatible with `intel_pstate` active HWP + PPD), restores **TuxBlox** (`~/.tuxblox`, Roblox Studio + Player) and latest **GE-Proton** (`~/.local/share/Steam/compatibilitytools.d/`), links `studio-mcp-lazy` (serves cached `initialize` / `tools/list` schemas for `agy` and `claude` and spawns `~/.tuxblox/studio-mcp` / Wine only on the first `tools/call`; run `studio-mcp-lazy --refresh-cache` after Studio MCP updates), and links the `omarchy update` post-update hook (`han-apps-update`). Skip via `HAN_SKIP_GAMING_SETUP=1`.
  - **System packages (`apply-system-tuning.sh`)**: Installs Intel/AMD/NVIDIA `lib32` Vulkan drivers before **Steam** (`steam`, `steam-devices`), **Lutris** (`lutris`, `umu-launcher`, `python-protobuf`, with shebang pinned to `#!/bin/python3`), **`wine-staging`** (`wine-mono`, `wine-gecko`, `winetricks`), **ProtonPlus**, **MangoHud** (`mangohud`, `lib32-mangohud`), **GameMode** (`gamemode`, `lib32-gamemode` + `gamemode` group), **Gamescope**, **Bottles** (`com.usebottles.bottles` via Flatpak/Flathub for sandboxed Windows apps), and **Concat** (`concat-bin` from AUR, Rust-powered local-first CapCut alternative video editor). Skip via `HAN_SKIP_GAMING_PACKAGES=1`.
  - **Unified updates (`omarchy update`)**: Upgrades pacman and AUR packages (`concat-bin`, `steam`, `lutris`, `wine-staging`, etc.) and invokes `han-apps-update` to update TuxBlox, GE-Proton, Flatpak apps (Bottles), and preserve Lutris's `#!/bin/python3` shebang.

### System Power, Kernel & Hardware Tuning (`system/`)

Applied automatically by `bootstrap.sh` (or standalone via `sudo bash ~/dotfiles/system/apply-system-tuning.sh`):

- **CachyOS Repo, Kernel, GPU & Storage**: Automatically configures CachyOS (`x86-64-v4`/`v3`) repositories in `/etc/pacman.conf` (right above `[core]`), syncs `/etc/pacman.d/mirrorlist`, installs `linux-cachyos` (EEVDF + ThinLTO + AutoFDO, `x86-64-v4`, + headers and `clang`/`lld`/`llvm` for LTO DKMS builds) along with `easyeffects`, `lsp-plugins-lv2`, `aria2`, and `yt-dlp`, prioritizes `linux-cachyos` in Limine with `linux-omarchy` fallback, loads Intel `xe` in initramfs (`i915.force_probe=!9a49 xe.force_probe=9a49 xe.enable_psr=0 xe.enable_fbc=1 xe.guc_log_level=0`), uses `cpuidle.governor=teo` with `audit=0 nowatchdog` (CPU security mitigations stay on), adds `no-write-workqueue` on LUKS NVMe, and enables `tcp_bbr3` (`bbr` fallback).
- **Dynamic Hardware Power Profiles (`han-power-tuning`)**: Triggered by `power-profiles-daemon` (`graphical.target`), `logind` wake, udev AC/battery/NVMe events, and NetworkManager link-up; also disables the unused internal LTE modem (`1199:9071`) and suspends idle PCI endpoints while keeping Intel DPTF (`0000:00:04.0`) active.

| Profile | CPU (`intel_pstate`) | GPU (`xe` / `i915` fallback) | NVMe, PCIe ASPM & RAPL | Wi-Fi & Audio |
| :--- | :--- | :--- | :--- | :--- |
| **`power-saver`** | `powersave`, `no_turbo=1`, `hwp_dynamic_boost=0` | `power_saving`, `min_freq=rpn_freq` (`gt_RPn_freq_mhz`) | `adios` (`kyber` fallback), `pm_qos=100000`, `powersupersave`, RAPL `10W/35W` | `power_save on`, `power_save=1` |
| **`balanced`** | `powersave`, Turbo on | `base`, `rpe_freq` (`gt_RP1_freq_mhz`) | `adios`/`kyber` (bat) / `none` (AC), `pm_qos=15000`, `default`, RAPL `15W/35W` | `power_save off`, `power_save=10` |
| **`performance`** | `powersave` (HWP active), Turbo on | `base`, `rpe_freq` (`gt_RP1_freq_mhz`) | `none` + `pm_qos=0` + `performance` (AC), RAPL `28W/60W` | `power_save off`, `power_save=10` |

- **Panasonic CF-FV1 Fan & Thermals**: Installs `acpi_call-dkms` + `panafanpwr` (AUR) with `panafanpwrd.conf` defaults of `fan_profile = quiet` (`eco`) for `balanced`/`power-saver` and `fan_profile = cool` (`perf`) for `performance`, drops `--adaptive` on `thermald` (`20-panasonic-no-adaptive.conf`), moves `panafanpwrd-ppd.service` to `graphical.target`, restarts `panafanpwrd.socket` cleanly, and installs `han-power-ctl` + `99-han-power-ctl` (`%wheel` NOPASSWD) for custom RAPL PL1/PL2 Watt control and secondary `TFN*` fan (`TFN2`) synchronization alongside `panafanpwrd`'s `TFN1`.
- **Panasonic CF-FV1 Software Fn Lock (`keyd`)**: Installs `keyd` and `/etc/keyd/default.conf` scoped to the internal keyboard (`0001:0001`) and `Video Bus` (`0000:0006`) so `F1`/`F2` (`brightnessdown`/`brightnessup`) and `F4`/`F5`/`F6` (`mute`/`volumedown`/`volumeup`) work without pressing `Fn`, while `Fn + F1..F6` sends `F1`–`F6`, modifier combos (`Alt+F4`, `Ctrl+F5`, `Shift+F*`, `Super+F*`, `Ctrl+Alt+F*`) stay intact, and external USB keyboards are left untouched.
- **Panasonic CF-FV1 Touchpad Two-Finger Scroll (`libinput`)**: Installs `/etc/libinput/local-overrides.quirks` setting `ModelCircularTouchpad=0` for the CF-FV1 touchpad (`0x06CB:0xCE53`), restoring two-finger (`2fg`) vertical/horizontal scrolling after `libinput 1.33+` enabled circular scrolling by default via `50-system-panasonic.quirks`.
- **Lid Suspend & Scheduler Hygiene**: Disables `ananicy-cpp` (avoids priority conflicts and `SCHED_IDLE` daemon throttling on desktop tasks) and overrides `HandleLidSwitchExternalPower=suspend` when undocked (`99-lid-suspend-override.conf`).
- **Pacman Mirror & Channel Switch Sync**: When CachyOS repositories are configured in `/etc/pacman.conf`, installs `/etc/pacman.d/mirrorlist` pointing to `mirror.omarchy.org` (with `geo.mirror.pkgbuild.com` fallback) so `core`, `extra`, and `multilib` stay synchronized with rolling CachyOS libraries, and links `~/.config/omarchy/hooks/pre-refresh-pacman.d/10-cachyos-repos` so `omarchy channel set` preserves `[cachyos-*]` before running `-Syyuu`.

---

## Custom Keybindings

| Keybinding | Action |
| :--- | :--- |
| `Super + E` | Toggle maximize / full width with amber border and bar indicator |
| `Super + Shift + M` | Show/hide Spotify Web window (`special:spotify`) |
| `Super + -` / `Super + =` | Horizontal step resize (`±135`) |
| `Super + Shift + -` / `Super + Shift + =` | Vertical step resize (`±90`) |

---

## Plugin IPC Commands

| Command | Action |
| :--- | :--- |
| `omarchy-shell -q han.adzan testLock` | Preview prayer lock overlay |
| `omarchy-shell -q han.adzan testAudio` / `stopAudio` | Play or stop adzan audio |
| `omarchy-shell -q han.break previewMicro` / `previewLong` | Preview eye or long break overlay |
| `omarchy-shell -q han.break breakMicro` / `breakLong` | Trigger break immediately |
| `omarchy-shell -q han.break pause30` / `resume` / `reset` | Pause 30m, resume, or reset break timers |
| `omarchy-shell -q han.agy-accounts next` / `refresh` | Switch Antigravity account or refresh quota |
| `omarchy-shell -q han.system-monitor cycleMode` | Cycle system monitor bar display mode |
| `omarchy-shell -q han.power-control toggle` | Open or close the fan & TDP control panel |
| `omarchy-shell -q han.power-control setPreset <silent\|cool\|studio\|max>` | Apply a combined preset (profile, EC, TDP, custom curve) |
| `omarchy-shell -q han.power-control setFanMode <cool\|quiet\|manual\|custom>` | Switch EC auto or custom/manual fan mode |
| `omarchy-shell -q han.power-control setFanSpeed <0..100>` | Pin manual fan speed (`0` releases to Auto) |
| `omarchy-shell han.idle-suspend status` | Show battery/AC idle auto-suspend state |

---

## Repository Structure

```
~/dotfiles/
├── .gitignore
├── bootstrap.sh
├── AGENTS.md
├── README.md
├── tests/
│   ├── run-all-tests.sh
│   ├── benchmark_suite.py
│   └── test_system_tuning.sh
├── config/
│   ├── hypr/                # hyprland.lua, input.lua, bindings.lua, looknfeel.lua, monitors.lua, autostart.lua
│   ├── omarchy/
│   │   ├── shell.json
│   │   ├── shell.toml
│   │   ├── extensions/omarchy-menu.jsonc
│   │   ├── hooks/
│   │   │   ├── post-update.d/han-apps-update
│   │   │   └── pre-refresh-pacman.d/10-cachyos-repos
│   │   └── plugins/
│   │       ├── han.adzan/
│   │       ├── han.agy-accounts/
│   │       ├── han.bettercap/
│   │       ├── han.break/
│   │       ├── han.fullwidth/
│   │       ├── han.idle-suspend/
│   │       ├── han.power-control/
│   │       ├── han.spotify/
│   │       └── han.system-monitor/
│   ├── chrome/              # chrome-flags.conf + spotify-bridge/
│   ├── gamemode/            # gamemode.ini (PPD/intel_pstate-safe GameMode tuning)
│   ├── easyeffects/         # Laptop output preset, Dolby Atmos .irs convolver, and speaker autoload
│   ├── fontconfig/          # conf.d/99-macos-retina.conf global HiDPI typography & aliases
│   ├── uwsm/env.d/          # 20-font-rendering (FreeType CFF/autofitter stem darkening)
│   ├── gtk-3.0/             # settings.ini (SF Pro Text, grayscale AA, hintnone)
│   ├── gtk-4.0/             # settings.ini (SF Pro Text, grayscale AA, hintnone)
│   ├── qtengine/            # config.json (SF Pro Text UI font, monospace fixed font)
│   ├── systemd/user/        # easyeffects.service
│   ├── foot/foot.ini
│   ├── bash/aliases.sh
│   ├── starship.toml
│   └── git/config
├── local/bin/               # agyd, han-gaming-setup, oc, oca, omarchy-download, studio-mcp-lazy, han-spotify-bridge-{host,install}
└── system/
    ├── apply-system-tuning.sh
    ├── etc/                 # limine, mkinitcpio, modprobe, sysctl, sudoers.d, udev, NetworkManager, systemd, pacman.d, keyd, libinput, panafanpwrd.conf
    └── usr/local/bin/       # han-power-ctl, han-power-tuning, han-power-profile-watcher
```
