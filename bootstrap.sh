#!/bin/bash
# Han's Omarchy 4.6+ & Hyprland Dotfiles Restorer
# Clean user-space restore without modifying /usr/share/omarchy or system audio/kernel packages.
# Usage: ./bootstrap.sh

set -euo pipefail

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
  ln -sf "$src" "$dest"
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
      rm -rf "$TARGET_HOME/.config/omarchy/plugins/$plugin_name"
      cp -a "$plugin_dir" "$TARGET_HOME/.config/omarchy/plugins/$plugin_name"
      echo "    installed plugin $plugin_name"
    fi
  done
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

echo "--> Reloading session components..."
if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
  if command -v hyprctl >/dev/null 2>&1; then
    hyprctl reload >/dev/null 2>&1 || true
    echo "    Hyprland config reloaded."
  fi
  if command -v omarchy-restart-shell >/dev/null 2>&1; then
    omarchy-restart-shell >/dev/null 2>&1 || true
    echo "    Omarchy shell reloaded."
  fi
fi

echo "===================================================="
echo "Dotfiles restore complete."
echo "===================================================="
