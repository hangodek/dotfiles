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
_aur_tmpdir=""
cleanup() {
  if [[ -n "$_aur_tmpdir" ]]; then
    rm -rf -- "$_aur_tmpdir"
  fi
}
trap cleanup EXIT

install_boot_file() {
  local mode=$1 src=$2 dst=$3
  if [[ ! -f "$dst" ]] || ! cmp -s "$src" "$dst"; then
    needs_limine_update=1
  fi
  install -D -m "$mode" "$src" "$dst"
}

install_panasonic_fan_control() {
  install -Dm644 "$SCRIPT_DIR/etc/systemd/system/thermald.service.d/20-panasonic-no-adaptive.conf" \
    /etc/systemd/system/thermald.service.d/20-panasonic-no-adaptive.conf

  local pkgs=(dkms acpi_call-dkms python-jeepney)
  local kernel
  while IFS= read -r kernel; do
    [[ -n "$kernel" && "$kernel" != *-headers ]] || continue
    if pacman -Si "${kernel}-headers" &>/dev/null; then
      pkgs+=("${kernel}-headers")
    fi
  done < <(pacman -Qq | grep -E '^linux(-omarchy|-cachyos.*|-lts|-zen)?$' || true)
  if ! pacman -Q "${pkgs[@]}" &>/dev/null; then
    pacman -S --needed --noconfirm "${pkgs[@]}"
  fi

  install -Dm644 "$SCRIPT_DIR/etc/modules-load.d/acpi_call.conf" /etc/modules-load.d/acpi_call.conf
  modprobe acpi_call

  if ! command -v panafanpwrd >/dev/null 2>&1; then
    local build_user="${SUDO_USER:-}"
    if [[ -z "$build_user" || "$build_user" == "root" ]]; then
      echo "Run via sudo from a non-root user to build panafanpwr from AUR." >&2
      exit 1
    fi
    _aur_tmpdir=$(mktemp -d)
    chown "$build_user:" "$_aur_tmpdir"
    sudo -u "$build_user" git clone --depth 1 https://aur.archlinux.org/panafanpwr.git "$_aur_tmpdir/panafanpwr"
    (cd "$_aur_tmpdir/panafanpwr" && sudo -u "$build_user" makepkg -s --noconfirm)
    pacman -U --needed --noconfirm "$_aur_tmpdir"/panafanpwr/*.pkg.tar*
    rm -rf -- "$_aur_tmpdir"
    _aur_tmpdir=""
  fi

  if [[ ! -f /etc/panafanpwrd.conf ]] || ! grep -Eq '^[[:space:]]*\[platform\.CFSV1-2\.profile\.balanced\]' /etc/panafanpwrd.conf; then
    install -Dm644 "$SCRIPT_DIR/etc/panafanpwrd.conf" /etc/panafanpwrd.conf
  fi
  local product_name=""
  [[ -r /sys/class/dmi/id/product_name ]] && product_name=$(</sys/class/dmi/id/product_name)
  if [[ "$product_name" == CFFV1* ]]; then
    sed -i 's/^#[[:space:]]*platform_id_override[[:space:]]*=.*$/platform_id_override = CFSV1-2/' /etc/panafanpwrd.conf
  fi

  # Move panafanpwrd-ppd.service off multi-user.target to break the cycle with power-profiles-daemon.service.
  rm -f /etc/systemd/system/multi-user.target.wants/panafanpwrd-ppd.service
  mkdir -p /etc/systemd/system/graphical.target.wants
  ln -sfn /usr/lib/systemd/system/panafanpwrd-ppd.service /etc/systemd/system/graphical.target.wants/panafanpwrd-ppd.service
  systemctl enable panafanpwrd.socket panafanpwrd-resume.service
  systemctl daemon-reload
  if systemctl is-enabled --quiet thermald.service 2>/dev/null || systemctl is-active --quiet thermald.service 2>/dev/null; then
    systemctl restart thermald.service
  fi
  # Stop daemon before restarting the socket so Python's asyncio server unlinking
  # /run/panafanpwr.sock on exit is immediately followed by a fresh socket bind.
  systemctl stop panafanpwrd-ppd.service || true
  systemctl restart panafanpwrd.socket
  systemctl start panafanpwrd-ppd.service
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
install -Dm755 "$SCRIPT_DIR/usr/local/bin/han-power-ctl" /usr/local/bin/han-power-ctl
if command -v visudo >/dev/null 2>&1; then
  visudo -cf "$SCRIPT_DIR/etc/sudoers.d/99-han-power-ctl"
fi
install -Dm440 "$SCRIPT_DIR/etc/sudoers.d/99-han-power-ctl" /etc/sudoers.d/99-han-power-ctl
if [[ -f /etc/pacman.conf ]] && grep -Eq '^\[cachyos' /etc/pacman.conf; then
  install -Dm644 "$SCRIPT_DIR/etc/pacman.d/mirrorlist" /etc/pacman.d/mirrorlist
fi

if [[ -f /etc/default/limine ]] && grep -q 'no-read-workqueue' /etc/default/limine && ! grep -q 'no-write-workqueue' /etc/default/limine; then
  sed -i 's/no-read-workqueue/no-read-workqueue,no-write-workqueue/g' /etc/default/limine
  needs_limine_update=1
fi

udevadm control --reload-rules
systemctl daemon-reload
systemctl reload systemd-logind.service || true
rm -f /etc/systemd/system/multi-user.target.wants/han-power-profile-watcher.service
systemctl enable han-power-profile-watcher.service
systemctl restart han-power-profile-watcher.service
/usr/local/bin/han-power-tuning || true

# BORE handles burst responsiveness in-kernel; ananicy-cpp adds spawn overhead and throttles daemons to SCHED_IDLE.
if systemctl is-enabled --quiet ananicy-cpp.service 2>/dev/null || systemctl is-active --quiet ananicy-cpp.service 2>/dev/null; then
  systemctl disable --now ananicy-cpp.service
fi

install_panasonic_fn_lock() {
  if ! command -v keyd >/dev/null 2>&1; then
    pacman -S --needed --noconfirm keyd
  fi
  install -Dm644 "$SCRIPT_DIR/etc/keyd/default.conf" /etc/keyd/default.conf
  systemctl enable keyd.service
  systemctl restart keyd.service
}

sys_vendor=""
[[ -r /sys/class/dmi/id/sys_vendor ]] && sys_vendor=$(</sys/class/dmi/id/sys_vendor)
if [[ "$sys_vendor" == "Panasonic Corporation" ]]; then
  install_panasonic_fan_control
  install_panasonic_fn_lock
fi

if (( needs_limine_update == 1 )) && command -v limine-update &>/dev/null; then
  limine-update
fi

echo "System tuning applied."
