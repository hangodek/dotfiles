#!/bin/bash
# Han's Omarchy 4.6+ & Hyprland Dotfiles Restorer
# Restores user-space configs and, unless --user-only or HAN_SKIP_SYSTEM_TUNING=1 is set,
# invokes system/apply-system-tuning.sh for CachyOS repo/kernel, audio/CLI packages, and hardware tuning.
# Usage: ./bootstrap.sh [--user-only]

set -euo pipefail

for arg in "$@"; do
  case "$arg" in
    --user-only)
      HAN_SKIP_SYSTEM_TUNING=1
      ;;
    -h|--help)
      echo "Usage: $0 [--user-only]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

echo "===================================================="
echo "Bootstrapping Han's Dotfiles for Omarchy 4.6+"
echo "Target User: $TARGET_USER ($TARGET_HOME)"
echo "===================================================="

link_with_backup() {
  local src="$1"
  local dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [[ -e "$dest" && ! -L "$dest" ]]; then
    mv "$dest" "${dest}.bak.$(date +%s)"
  fi
  ln -sfn "$src" "$dest"
}

echo "--> Linking Hyprland configs..."
for f in "$DOTFILES/config/hypr/"*.lua; do
  if [[ -f $f ]]; then
    base=$(basename "$f")
    link_with_backup "$f" "$TARGET_HOME/.config/hypr/$base"
    echo "    linked hypr/$base"
  fi
done

echo "--> Linking Omarchy shell and extensions..."
if [[ -f "$DOTFILES/config/omarchy/shell.json" ]]; then
  link_with_backup "$DOTFILES/config/omarchy/shell.json" "$TARGET_HOME/.config/omarchy/shell.json"
  echo "    linked omarchy/shell.json"
fi

if [[ -f "$DOTFILES/config/omarchy/shell.toml" ]]; then
  link_with_backup "$DOTFILES/config/omarchy/shell.toml" "$TARGET_HOME/.config/omarchy/shell.toml"
  echo "    linked omarchy/shell.toml"
fi

if [[ -f "$DOTFILES/config/omarchy/extensions/omarchy-menu.jsonc" ]]; then
  link_with_backup "$DOTFILES/config/omarchy/extensions/omarchy-menu.jsonc" "$TARGET_HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
  echo "    linked omarchy/extensions/omarchy-menu.jsonc"
fi

if [[ -d "$DOTFILES/config/omarchy/plugins" ]]; then
  echo "--> Installing Omarchy shell plugins..."
  mkdir -p "$TARGET_HOME/.config/omarchy/plugins"
  for plugin_dir in "$DOTFILES/config/omarchy/plugins/"*; do
    if [[ -d $plugin_dir ]]; then
      plugin_name=$(basename "$plugin_dir")
      plugin_dest="$TARGET_HOME/.config/omarchy/plugins/$plugin_name"
      # Plugins are copied, not linked: keep any installed version that differs from the repo.
      if [[ -d $plugin_dest ]] && ! diff -rq -x __pycache__ "$plugin_dir" "$plugin_dest" >/dev/null 2>&1; then
        plugin_backup="$TARGET_HOME/.local/state/han-dotfiles/plugin-backups/$plugin_name.$(date +%s)"
        mkdir -p "$(dirname "$plugin_backup")"
        cp -a "$plugin_dest" "$plugin_backup"
        echo "    installed $plugin_name differs from the repo; backed up to $plugin_backup"
      fi
      rm -rf "$plugin_dest"
      cp -a "$plugin_dir" "$TARGET_HOME/.config/omarchy/plugins/$plugin_name"
      echo "    installed plugin $plugin_name"
    fi
  done
fi

if [[ -d "$DOTFILES/config/omarchy/hooks" ]]; then
  echo "--> Linking Omarchy hooks..."
  for hook_dir in "$DOTFILES/config/omarchy/hooks/"*.d; do
    if [[ -d $hook_dir ]]; then
      hook_group=$(basename "$hook_dir")
      mkdir -p "$TARGET_HOME/.config/omarchy/hooks/$hook_group"
      for h in "$hook_dir/"*; do
        if [[ -f $h ]]; then
          base=$(basename "$h")
          chmod +x "$h"
          link_with_backup "$h" "$TARGET_HOME/.config/omarchy/hooks/$hook_group/$base"
          echo "    linked omarchy/hooks/$hook_group/$base"
        fi
      done
    fi
  done
fi

if [[ -d "$DOTFILES/config/easyeffects" ]]; then
  echo "--> Linking EasyEffects presets, IRS kernels, and autoload profiles..."
  mkdir -p "$TARGET_HOME/.local/share/easyeffects/output" "$TARGET_HOME/.local/share/easyeffects/irs" "$TARGET_HOME/.local/share/easyeffects/autoload/output"
  for f in "$DOTFILES/config/easyeffects/output/"*.json; do
    if [[ -f $f ]]; then
      base=$(basename "$f")
      link_with_backup "$f" "$TARGET_HOME/.local/share/easyeffects/output/$base"
      echo "    linked easyeffects/output/$base"
    fi
  done
  for f in "$DOTFILES/config/easyeffects/irs/"*.irs; do
    if [[ -f $f ]]; then
      base=$(basename "$f")
      link_with_backup "$f" "$TARGET_HOME/.local/share/easyeffects/irs/$base"
      echo "    linked easyeffects/irs/$base"
    fi
  done
  for f in "$DOTFILES/config/easyeffects/autoload/output/"*.json; do
    if [[ -f $f ]]; then
      base=$(basename "$f")
      link_with_backup "$f" "$TARGET_HOME/.local/share/easyeffects/autoload/output/$base"
      echo "    linked easyeffects/autoload/output/$base"
    fi
  done
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$TARGET_HOME/.config/easyeffects/db/easyeffectsrc" <<'PY'
import configparser, pathlib, sys
rc = pathlib.Path(sys.argv[1])
rc.parent.mkdir(parents=True, exist_ok=True)
cp = configparser.RawConfigParser()
cp.optionxform = str
if rc.exists():
    cp.read(rc)
for sec in ("Window", "EffectsPipelines", "Presets"):
    if not cp.has_section(sec):
        cp.add_section(sec)
cp.set("Window", "enableServiceMode", "true")
cp.set("Window", "noWindowAfterStarting", "true")
cp.set("Window", "outputAutoloadingUsesFallback", "true")
cp.set("Window", "outputAutoloadingFallbackPreset", "Laptop")
cp.set("Presets", "lastLoadedOutputPreset", "Laptop")
cp.set("EffectsPipelines", "ignoreSystemNotifications", "false")
with rc.open("w") as f:
    cp.write(f, space_around_delimiters=False)
PY
    echo "    configured easyeffectsrc service and autoload fallback"
  fi
fi

if [[ -d "$DOTFILES/config/systemd/user" ]]; then
  echo "--> Linking and enabling user systemd services..."
  mkdir -p "$TARGET_HOME/.config/systemd/user"
  for u in "$DOTFILES/config/systemd/user/"*.service; do
    if [[ -f $u ]]; then
      base=$(basename "$u")
      link_with_backup "$u" "$TARGET_HOME/.config/systemd/user/$base"
      echo "    linked systemd/user/$base"
      if command -v systemctl >/dev/null 2>&1; then
        systemctl --user daemon-reload >/dev/null 2>&1 || true
        if [[ "$base" == "easyeffects.service" ]] && command -v easyeffects >/dev/null 2>&1; then
          systemctl --user enable --now "$base" >/dev/null 2>&1 || true
        else
          systemctl --user enable "$base" >/dev/null 2>&1 || true
        fi
      fi
    fi
  done
fi

echo "--> Linking font rendering, GTK, Qt, and UWSM configs..."
if [[ -f "$DOTFILES/config/fontconfig/conf.d/99-macos-retina.conf" ]]; then
  link_with_backup "$DOTFILES/config/fontconfig/conf.d/99-macos-retina.conf" "$TARGET_HOME/.config/fontconfig/conf.d/99-macos-retina.conf"
  echo "    linked fontconfig/conf.d/99-macos-retina.conf"
fi

if [[ -f "$DOTFILES/config/uwsm/env.d/20-font-rendering" ]]; then
  link_with_backup "$DOTFILES/config/uwsm/env.d/20-font-rendering" "$TARGET_HOME/.config/uwsm/env.d/20-font-rendering"
  echo "    linked uwsm/env.d/20-font-rendering"
fi

for gtk_ver in gtk-3.0 gtk-4.0; do
  if [[ -f "$DOTFILES/config/$gtk_ver/settings.ini" ]]; then
    link_with_backup "$DOTFILES/config/$gtk_ver/settings.ini" "$TARGET_HOME/.config/$gtk_ver/settings.ini"
    echo "    linked $gtk_ver/settings.ini"
  fi
done

if [[ -f "$DOTFILES/config/qtengine/config.json" ]]; then
  link_with_backup "$DOTFILES/config/qtengine/config.json" "$TARGET_HOME/.config/qtengine/config.json"
  echo "    linked qtengine/config.json"
fi

if command -v fc-cache >/dev/null 2>&1; then
  fc-cache -f >/dev/null 2>&1 || true
fi

if command -v gsettings >/dev/null 2>&1 && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
  gsettings set org.gnome.desktop.interface font-name 'SF Pro Text 11' >/dev/null 2>&1 || true
  gsettings set org.gnome.desktop.interface document-font-name 'SF Pro Text 11' >/dev/null 2>&1 || true
  gsettings set org.gnome.desktop.interface monospace-font-name 'SF Mono 11' >/dev/null 2>&1 || true
  gsettings set org.gnome.desktop.interface font-antialiasing 'grayscale' >/dev/null 2>&1 || true
  gsettings set org.gnome.desktop.interface font-hinting 'none' >/dev/null 2>&1 || true
  gsettings set org.gnome.desktop.interface text-scaling-factor 1.6364 >/dev/null 2>&1 || true
fi

echo "--> Linking terminal, prompt, git, and bash configs..."
if [[ -f "$DOTFILES/config/foot/foot.ini" ]]; then
  link_with_backup "$DOTFILES/config/foot/foot.ini" "$TARGET_HOME/.config/foot/foot.ini"
  echo "    linked foot/foot.ini"
fi

if [[ -f "$DOTFILES/config/chrome/chrome-flags.conf" ]]; then
  link_with_backup "$DOTFILES/config/chrome/chrome-flags.conf" "$TARGET_HOME/.config/chrome-flags.conf"
  echo "    linked chrome-flags.conf"
fi

if [[ -f "$DOTFILES/config/gamemode/gamemode.ini" ]]; then
  link_with_backup "$DOTFILES/config/gamemode/gamemode.ini" "$TARGET_HOME/.config/gamemode.ini"
  echo "    linked gamemode.ini"
fi

if [[ -d "$DOTFILES/config/chrome/spotify-bridge" ]]; then
  link_with_backup "$DOTFILES/config/chrome/spotify-bridge" "$TARGET_HOME/.config/han-spotify-bridge"
  echo "    linked han-spotify-bridge Chrome extension"
fi

if [[ -f "$DOTFILES/config/starship.toml" ]]; then
  link_with_backup "$DOTFILES/config/starship.toml" "$TARGET_HOME/.config/starship.toml"
  echo "    linked starship.toml"
fi

if [[ -f "$DOTFILES/config/git/config" ]]; then
  link_with_backup "$DOTFILES/config/git/config" "$TARGET_HOME/.config/git/config"
  echo "    linked git/config"
fi

if [[ -f "$DOTFILES/config/bash/aliases.sh" ]]; then
  link_with_backup "$DOTFILES/config/bash/aliases.sh" "$TARGET_HOME/.bash_aliases"
  echo "    linked ~/.bash_aliases"
  if ! grep -q ".bash_aliases" "$TARGET_HOME/.bashrc" 2>/dev/null; then
    printf '\n[[ -f ~/.bash_aliases ]] && source ~/.bash_aliases\n' >> "$TARGET_HOME/.bashrc"
  fi
fi

echo "--> Installing personal CLI scripts..."
mkdir -p "$TARGET_HOME/.local/bin"
for s in "$DOTFILES/local/bin/"*; do
  if [[ -f $s ]]; then
    base=$(basename "$s")
    chmod +x "$s"
    link_with_backup "$s" "$TARGET_HOME/.local/bin/$base"
    echo "    linked ~/.local/bin/$base"
  fi
done

if [[ -x "$TARGET_HOME/.local/bin/han-spotify-bridge-install" && -d "$DOTFILES/config/chrome/spotify-bridge" ]]; then
  echo "--> Configuring Chrome Spotify Bridge (CRX + Managed Policy + Native Messaging)..."
  bridge_args=(--target-home "$TARGET_HOME" --src "$TARGET_HOME/.config/han-spotify-bridge")
  if [[ ${HAN_SKIP_CHROME_POLICY:-0} == "1" ]]; then
    bridge_args+=(--no-sudo)
  fi
  "$TARGET_HOME/.local/bin/han-spotify-bridge-install" "${bridge_args[@]}"
fi

if [[ ${HAN_SKIP_GAMING_SETUP:-0} != "1" && -x "$TARGET_HOME/.local/bin/han-gaming-setup" ]]; then
  echo "--> Setting up user-space gaming & Roblox Studio tools (TuxBlox, GE-Proton)..."
  if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    sudo -u "$SUDO_USER" HOME="$TARGET_HOME" "$TARGET_HOME/.local/bin/han-gaming-setup" || \
      echo "    Warning: han-gaming-setup failed (run 'han-gaming-setup' manually once online)."
  else
    HOME="$TARGET_HOME" "$TARGET_HOME/.local/bin/han-gaming-setup" || \
      echo "    Warning: han-gaming-setup failed (run 'han-gaming-setup' manually once online)."
  fi
fi

if [[ ${HAN_SKIP_SYSTEM_TUNING:-0} != "1" && -f "$DOTFILES/system/apply-system-tuning.sh" ]]; then
  echo "--> Applying system-level tuning (CachyOS repo/kernel, packages, hardware tuning)..."
  if (( EUID == 0 )); then
    bash "$DOTFILES/system/apply-system-tuning.sh"
  elif [[ -t 0 ]] || sudo -n true >/dev/null 2>&1; then
    sudo bash "$DOTFILES/system/apply-system-tuning.sh"
  else
    echo "    Skipped system tuning (non-interactive shell without passwordless sudo)."
    echo "    Run manually: sudo bash \"$DOTFILES/system/apply-system-tuning.sh\""
  fi
fi

if command -v systemctl >/dev/null 2>&1 && command -v easyeffects >/dev/null 2>&1 && [[ -f "$TARGET_HOME/.config/systemd/user/easyeffects.service" ]]; then
  if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    su_uid=$(id -u "$SUDO_USER" 2>/dev/null || true)
    if [[ -n "$su_uid" && -S "/run/user/${su_uid}/bus" ]]; then
      sudo -u "$SUDO_USER" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${su_uid}/bus" \
        systemctl --user enable --now easyeffects.service >/dev/null 2>&1 || true
    fi
  else
    systemctl --user enable --now easyeffects.service >/dev/null 2>&1 || true
  fi
fi

echo "--> Reloading session components..."
if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
  if command -v hyprctl >/dev/null 2>&1; then
    hyprctl reload >/dev/null 2>&1 || true
    echo "    Hyprland config reloaded."
  fi
  if command -v omarchy-restart-shell >/dev/null 2>&1; then
    if omarchy-restart-shell >/dev/null 2>&1; then
      echo "    Omarchy shell reloaded."
    else
      echo "    Omarchy shell restart skipped (session locked — run 'omarchy-restart-shell' after unlocking)."
    fi
  fi
fi

echo "===================================================="
echo "Dotfiles restore complete."
echo "===================================================="
