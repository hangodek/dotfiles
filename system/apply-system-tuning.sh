#!/usr/bin/env bash
# Optional root-level performance tuning installer for Omarchy + CachyOS kernel (Tiger Lake / NVMe LUKS).
# Usage: sudo bash ~/dotfiles/system/apply-system-tuning.sh

set -euo pipefail

if (( EUID != 0 )); then
  echo "Please run as root: sudo bash $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
needs_limine_update=0

install_boot_file() {
  local mode=$1 src=$2 dst=$3
  if [[ ! -f "$dst" ]] || ! cmp -s "$src" "$dst"; then
    needs_limine_update=1
  fi
  install -D -m "$mode" "$src" "$dst"
}

install_boot_file 644 "$SCRIPT_DIR/etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf" /etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf
install_boot_file 644 "$SCRIPT_DIR/etc/limine-entry-tool.d/zz-cachyos-boot-order.conf" /etc/limine-entry-tool.d/zz-cachyos-boot-order.conf
install_boot_file 644 "$SCRIPT_DIR/etc/mkinitcpio.conf.d/99-xe-module.conf" /etc/mkinitcpio.conf.d/99-xe-module.conf
install -Dm644 "$SCRIPT_DIR/etc/modprobe.d/99-bbr3.conf" /etc/modprobe.d/99-bbr3.conf
install -Dm644 "$SCRIPT_DIR/etc/sysctl.d/99-zz-bbr3.conf" /etc/sysctl.d/99-zz-bbr3.conf
install -Dm644 "$SCRIPT_DIR/etc/udev/rules.d/99-ac-performance.rules" /etc/udev/rules.d/99-ac-performance.rules
install -Dm644 "$SCRIPT_DIR/etc/systemd/logind.conf.d/99-lid-suspend-override.conf" /etc/systemd/logind.conf.d/99-lid-suspend-override.conf
install -Dm644 "$SCRIPT_DIR/etc/systemd/system/han-power-profile-watcher.service" /etc/systemd/system/han-power-profile-watcher.service
install -Dm755 "$SCRIPT_DIR/etc/NetworkManager/dispatcher.d/99-han-power-tuning" /etc/NetworkManager/dispatcher.d/99-han-power-tuning
install -Dm755 "$SCRIPT_DIR/usr/local/bin/han-power-tuning" /usr/local/bin/han-power-tuning
install -Dm755 "$SCRIPT_DIR/usr/local/bin/han-power-profile-watcher" /usr/local/bin/han-power-profile-watcher

if [[ -f /etc/default/limine ]] && grep -q 'no-read-workqueue' /etc/default/limine && ! grep -q 'no-write-workqueue' /etc/default/limine; then
  sed -i 's/no-read-workqueue/no-read-workqueue,no-write-workqueue/g' /etc/default/limine
  needs_limine_update=1
fi

udevadm control --reload-rules
systemctl daemon-reload
systemctl reload systemd-logind.service || true
systemctl enable han-power-profile-watcher.service
systemctl restart han-power-profile-watcher.service
/usr/local/bin/han-power-tuning || true

if systemctl list-unit-files ananicy-cpp.service &>/dev/null; then
  systemctl enable --now ananicy-cpp.service
fi

if (( needs_limine_update == 1 )) && command -v limine-update &>/dev/null; then
  limine-update
fi

echo "System tuning applied."
