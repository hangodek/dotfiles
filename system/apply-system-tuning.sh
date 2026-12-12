#!/usr/bin/env bash
# Optional root-level performance tuning installer for Omarchy + CachyOS kernel (Tiger Lake / NVMe LUKS).
# Usage: sudo bash ~/dotfiles/system/apply-system-tuning.sh

set -euo pipefail

if (( EUID != 0 )); then
  echo "Please run as root: sudo bash $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

install -Dm644 "$SCRIPT_DIR/etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf" /etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf
install -Dm644 "$SCRIPT_DIR/etc/limine-entry-tool.d/zz-cachyos-boot-order.conf" /etc/limine-entry-tool.d/zz-cachyos-boot-order.conf
install -Dm644 "$SCRIPT_DIR/etc/mkinitcpio.conf.d/99-xe-module.conf" /etc/mkinitcpio.conf.d/99-xe-module.conf
install -Dm644 "$SCRIPT_DIR/etc/modprobe.d/99-bbr3.conf" /etc/modprobe.d/99-bbr3.conf
install -Dm644 "$SCRIPT_DIR/etc/sysctl.d/99-zz-bbr3.conf" /etc/sysctl.d/99-zz-bbr3.conf
install -Dm644 "$SCRIPT_DIR/etc/udev/rules.d/99-ac-performance.rules" /etc/udev/rules.d/99-ac-performance.rules
install -Dm755 "$SCRIPT_DIR/usr/local/bin/han-power-tuning" /usr/local/bin/han-power-tuning

if [[ -f /etc/default/limine ]] && grep -q 'no-read-workqueue' /etc/default/limine && ! grep -q 'no-write-workqueue' /etc/default/limine; then
  sed -i 's/no-read-workqueue/no-read-workqueue,no-write-workqueue/g' /etc/default/limine
fi

udevadm control --reload-rules
/usr/local/bin/han-power-tuning || true

if systemctl list-unit-files ananicy-cpp.service &>/dev/null; then
  systemctl enable --now ananicy-cpp.service
fi

if command -v limine-update &>/dev/null; then
  limine-update
fi

echo "System tuning applied."
