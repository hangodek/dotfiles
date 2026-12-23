#!/usr/bin/env bash
# Root-level performance tuning & package installer for Omarchy + CachyOS kernel (Tiger Lake / NVMe LUKS).
# Usage: sudo bash ~/dotfiles/system/apply-system-tuning.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
needs_limine_update=0
_aur_tmpdir=""
cleanup() {
  if [[ -n "$_aur_tmpdir" ]]; then
    rm -rf -- "$_aur_tmpdir"
  fi
}
trap cleanup EXIT

detect_cachyos_isa() {
  if [[ -n "${HAN_CACHYOS_ISA:-}" ]]; then
    printf '%s\n' "$HAN_CACHYOS_ISA"
    return 0
  fi
  local ld_help
  ld_help=$(/lib/ld-linux-x86-64.so.2 --help 2>/dev/null || true)
  if grep -q 'x86-64-v4 (supported, searched)' <<<"$ld_help"; then
    printf 'v4\n'
  elif grep -q 'x86-64-v3 (supported, searched)' <<<"$ld_help"; then
    printf 'v3\n'
  else
    printf 'base\n'
  fi
}

configure_cachyos_pacman_conf() {
  local pacman_conf=$1
  local isa=${2:-v4}
  if [[ ! -f "$pacman_conf" ]]; then
    echo "File [$pacman_conf] not found!" >&2
    return 1
  fi
  if grep -Eq '^[[:space:]]*\[cachyos' "$pacman_conf"; then
    return 0
  fi
  if [[ ! -f "${pacman_conf}.bak" ]]; then
    cp -a "$pacman_conf" "${pacman_conf}.bak"
  fi

  python3 -B - "$pacman_conf" "$isa" <<'PY'
import pathlib, re, sys

conf_path = pathlib.Path(sys.argv[1])
isa = sys.argv[2]
text = conf_path.read_text(encoding="utf-8")

if isa == "v4":
    block = (
        "[cachyos-v4]\n"
        "Include = /etc/pacman.d/cachyos-v4-mirrorlist\n\n"
        "[cachyos-core-v4]\n"
        "Include = /etc/pacman.d/cachyos-v4-mirrorlist\n\n"
        "[cachyos-extra-v4]\n"
        "Include = /etc/pacman.d/cachyos-v4-mirrorlist\n\n"
        "[cachyos]\n"
        "Include = /etc/pacman.d/cachyos-mirrorlist\n"
    )
elif isa == "v3":
    block = (
        "[cachyos-v3]\n"
        "Include = /etc/pacman.d/cachyos-v3-mirrorlist\n\n"
        "[cachyos-core-v3]\n"
        "Include = /etc/pacman.d/cachyos-v3-mirrorlist\n\n"
        "[cachyos-extra-v3]\n"
        "Include = /etc/pacman.d/cachyos-v3-mirrorlist\n\n"
        "[cachyos]\n"
        "Include = /etc/pacman.d/cachyos-mirrorlist\n"
    )
else:
    block = (
        "[cachyos]\n"
        "Include = /etc/pacman.d/cachyos-mirrorlist\n"
    )

text = re.sub(
    r"(?m)^Architecture\s*=\s*x86_64(?:\s+x86_64_v3)?(?:\s+x86_64_v4)?\s*$",
    "Architecture = auto",
    text,
)

core_match = re.search(r"(?m)^\[core\]\s*$", text)
if core_match:
    idx = core_match.start()
    updated = text[:idx] + block + "\n" + text[idx:]
else:
    sep = "" if text.endswith("\n") else "\n"
    updated = text + sep + "\n" + block

conf_path.write_text(updated, encoding="utf-8")
PY
}

ensure_valid_pacman_keyring() {
  local now_epoch master_ts
  now_epoch=$(date +%s)
  master_ts=$(gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys "pacman@localhost" 2>/dev/null \
    | awk -F: '$1=="pub" {print $6; exit}' || true)
  if [[ "$master_ts" =~ ^[0-9]+$ ]] && (( master_ts > now_epoch )); then
    echo "--> Repairing future-dated pacman keyring ($master_ts > $now_epoch)..."
    gpgconf --homedir /etc/pacman.d/gnupg --kill all >/dev/null 2>&1 || true
    mv /etc/pacman.d/gnupg "/etc/pacman.d/gnupg.bak.${now_epoch}"
    pacman-key --init
    pacman-key --populate
  fi
}

install_cachyos_repo_and_packages() {
  local cachyos_repo_added=0
  if [[ -f /etc/pacman.conf ]] && ! grep -Eq '^[[:space:]]*\[cachyos' /etc/pacman.conf; then
    echo "--> Configuring CachyOS repositories..."
    ensure_valid_pacman_keyring
    if ! pacman-key --list-keys F3B607488DB35A47 >/dev/null 2>&1; then
      pacman-key --recv-keys F3B607488DB35A47 --keyserver keys.openpgp.org >/dev/null 2>&1 \
        || pacman-key --recv-keys F3B607488DB35A47 --keyserver keyserver.ubuntu.com
    fi
    pacman-key --lsign-key F3B607488DB35A47

    local base_url="https://mirror.cachyos.org/repo/x86_64/cachyos"
    local index
    index=$(curl -fsSL "$base_url/")
    local urls=()
    local pkg match
    for pkg in cachyos-keyring cachyos-mirrorlist cachyos-v3-mirrorlist cachyos-v4-mirrorlist pacman; do
      match=$(printf '%s\n' "$index" \
        | grep -oE "href=\"${pkg}-[0-9][^\"]*\.pkg\.tar\.zst\"" \
        | sed -E 's/^href="(.*)"$/\1/' \
        | sort -V | tail -n1)
      if [[ -z "$match" ]]; then
        echo "Failed to resolve $pkg package from $base_url/" >&2
        return 1
      fi
      urls+=("${base_url}/${match}")
    done

    pacman -U --needed --noconfirm "${urls[@]}"
    configure_cachyos_pacman_conf /etc/pacman.conf "$(detect_cachyos_isa)"
    cachyos_repo_added=1
  fi

  if [[ -f /etc/pacman.conf ]] && grep -Eq '^\[cachyos' /etc/pacman.conf; then
    install -Dm644 "$SCRIPT_DIR/etc/pacman.d/mirrorlist" /etc/pacman.d/mirrorlist
  fi

  local target_pkgs=(
    linux-cachyos
    linux-cachyos-headers
    clang
    lld
    llvm
    easyeffects
    lsp-plugins-lv2
    aria2
    yt-dlp
  )

  if ! pacman -Q linux-cachyos >/dev/null 2>&1; then
    needs_limine_update=1
  fi

  if (( cachyos_repo_added == 1 )) || ! pacman -Q "${target_pkgs[@]}" >/dev/null 2>&1; then
    echo "--> Installing CachyOS kernel and required dotfiles packages..."
    pacman -Sy --noconfirm

    local extra_pkgs=()
    if pacman -Q pinta >/dev/null 2>&1 \
      && ! pacman -Q dotnet-runtime-10.0 >/dev/null 2>&1 \
      && pacman -Si dotnet-runtime-10.0 >/dev/null 2>&1; then
      extra_pkgs+=(dotnet-runtime-10.0)
    fi

    local syu_args=(--needed --noconfirm)
    if python3 -B - <<'PY'
import re, subprocess, sys

def cmd_out(args):
    res = subprocess.run(args, capture_output=True, text=True)
    return res.stdout if res.returncode == 0 else ""

hl = cmd_out(["pacman", "-Si", "omarchy/hyprland"])
hg = cmd_out(["pacman", "-Si", "hyprgraphics"])
m_hl = re.search(r"libhyprgraphics\.so=(\d+-\d+)", hl)
m_hg = re.search(r"libhyprgraphics\.so=(\d+-\d+)", hg)
sys.exit(0 if (m_hl and m_hg and m_hl.group(1) != m_hg.group(1)) else 1)
PY
    then
      echo "--> Holding hyprgraphics/hyprtoolkit/hyprland-guiutils until omarchy/hyprland matches soname..."
      syu_args+=(--ignore hyprgraphics --ignore hyprtoolkit --ignore hyprland-guiutils)
    fi

    if ! pacman -Syu "${syu_args[@]}" "${target_pkgs[@]}" "${extra_pkgs[@]}"; then
      echo "--> Full upgrade hit an upstream conflict; installing target packages directly..."
      pacman -S --needed --noconfirm "${target_pkgs[@]}"
    fi
  fi
}

install_gaming_and_compat_packages() {
  if [[ "${HAN_SKIP_GAMING_PACKAGES:-0}" == "1" ]]; then
    return 0
  fi

  echo "--> Installing Steam, Lutris, Wine-Staging, ProtonPlus, gaming tools, and Bottles..."

  # Install lib32 Vulkan drivers first so pacman --noconfirm does not satisfy
  # Steam/umu-launcher's virtual lib32-vulkan-driver dependency with lib32-nvidia-utils.
  local gpu_pkgs=()
  if lspci | grep -qiE "(VGA|Display).*Intel"; then
    gpu_pkgs+=(vulkan-intel lib32-vulkan-intel)
  fi
  if lspci | grep -qiE "(VGA|Display).*AMD"; then
    gpu_pkgs+=(vulkan-radeon lib32-vulkan-radeon)
  fi
  if pacman -Q nvidia-580xx-utils >/dev/null 2>&1; then
    gpu_pkgs+=(lib32-nvidia-580xx-utils nvidia-prime)
  elif pacman -Q nvidia-utils >/dev/null 2>&1; then
    gpu_pkgs+=(lib32-nvidia-utils nvidia-prime)
  fi
  if (( ${#gpu_pkgs[@]} > 0 )) && ! pacman -Q "${gpu_pkgs[@]}" >/dev/null 2>&1; then
    pacman -S --needed --noconfirm "${gpu_pkgs[@]}"
  fi

  local gaming_pkgs=(
    steam
    steam-devices
    lutris
    umu-launcher
    python-protobuf
    wine-staging
    wine-mono
    wine-gecko
    winetricks
    protonplus
    mangohud
    lib32-mangohud
    gamemode
    lib32-gamemode
    gamescope
    flatpak
  )
  if ! pacman -Q "${gaming_pkgs[@]}" >/dev/null 2>&1; then
    pacman -S --needed --noconfirm "${gaming_pkgs[@]}"
  fi

  # Lutris ships with `#!/usr/bin/env python3`, which resolves to mise's Python and
  # fails to import the lutris module. Pin the shebang to the system Python.
  if [[ -f /usr/bin/lutris ]]; then
    sed -i '/env python3/ c\#!/bin/python3' /usr/bin/lutris
  fi

  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]] && id "$SUDO_USER" >/dev/null 2>&1; then
    if getent group gamemode >/dev/null 2>&1 && ! id -nG "$SUDO_USER" | grep -qw gamemode; then
      usermod -aG gamemode "$SUDO_USER"
    fi
  fi

  if command -v flatpak >/dev/null 2>&1; then
    flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo >/dev/null 2>&1 || true
    if ! flatpak info com.usebottles.bottles >/dev/null 2>&1; then
      flatpak install -y --noninteractive flathub com.usebottles.bottles || \
        echo "    Warning: Failed to install Bottles Flatpak (run: flatpak install flathub com.usebottles.bottles)."
    fi
  fi

  if ! command -v concat >/dev/null 2>&1 && ! pacman -Q concat-bin >/dev/null 2>&1 && ! pacman -Q concat >/dev/null 2>&1; then
    install_aur_package concat-bin
  fi
}

if [[ "${HAN_APPLY_LIB_ONLY:-0}" == "1" ]]; then
  return 0 2>/dev/null || exit 0
fi

if (( EUID != 0 )); then
  echo "Please run as root: sudo bash $0" >&2
  exit 1
fi

install_aur_package() {
  local pkg=$1
  local build_user="${SUDO_USER:-}"
  if [[ -z "$build_user" || "$build_user" == "root" ]]; then
    echo "Run via sudo from a non-root user to build $pkg from AUR." >&2
    exit 1
  fi
  _aur_tmpdir=$(mktemp -d)
  chown "$build_user:" "$_aur_tmpdir"
  sudo -u "$build_user" git clone --depth 1 "https://aur.archlinux.org/${pkg}.git" "$_aur_tmpdir/$pkg"
  (cd "$_aur_tmpdir/$pkg" && sudo -u "$build_user" makepkg -s --noconfirm)
  pacman -U --needed --noconfirm "$_aur_tmpdir/$pkg"/*.pkg.tar*
  rm -rf -- "$_aur_tmpdir"
  _aur_tmpdir=""
}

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
  if command -v dkms >/dev/null 2>&1; then
    local kver_dir kver
    for kver_dir in /usr/lib/modules/*/build; do
      [[ -d "$kver_dir" ]] || continue
      kver=$(basename "$(dirname "$kver_dir")")
      if ! dkms status -m acpi_call -k "$kver" 2>/dev/null | grep -qE 'installed$'; then
        dkms autoinstall -k "$kver" || true
        needs_limine_update=1
      fi
    done
  fi
  modprobe acpi_call

  if ! command -v panafanpwrd >/dev/null 2>&1; then
    install_aur_package panafanpwr
  fi

  if [[ ! -f /etc/panafanpwrd.conf ]] \
    || ! grep -Eq '^[[:space:]]*\[platform\.CFSV1-2\.profile\.balanced\]' /etc/panafanpwrd.conf \
    || ! grep -Eq '^[[:space:]]*\[platform\.CFSV1-2\.profile\.performance\]' /etc/panafanpwrd.conf \
    || awk '/^[[:space:]]*\[platform\.CFSV1-2\.profile\.(balanced|power-saver)\][[:space:]]*$/ { in_sec=1; next } /^[[:space:]]*\[/ { in_sec=0 } in_sec && /^[[:space:]]*fan_profile[[:space:]]*=[[:space:]]*cool([[:space:]]|$|#)/ { found=1 } END { exit !found }' /etc/panafanpwrd.conf; then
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
if [[ -f /etc/default/limine ]] && grep -q 'no-read-workqueue' /etc/default/limine && ! grep -q 'no-write-workqueue' /etc/default/limine; then
  sed -i 's/no-read-workqueue/no-read-workqueue,no-write-workqueue/g' /etc/default/limine
  needs_limine_update=1
fi

install_cachyos_repo_and_packages
install_gaming_and_compat_packages

if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]] && command -v easyeffects >/dev/null 2>&1; then
  su_uid=$(id -u "$SUDO_USER" 2>/dev/null || true)
  if [[ -n "$su_uid" && -S "/run/user/${su_uid}/bus" ]]; then
    sudo -u "$SUDO_USER" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${su_uid}/bus" \
      systemctl --user enable --now easyeffects.service >/dev/null 2>&1 || true
  fi
fi

udevadm control --reload-rules
systemctl daemon-reload
systemctl reload systemd-logind.service || true
rm -f /etc/systemd/system/multi-user.target.wants/han-power-profile-watcher.service
systemctl enable han-power-profile-watcher.service
systemctl restart han-power-profile-watcher.service
/usr/local/bin/han-power-tuning || true

# The kernel scheduler already handles burst responsiveness; ananicy-cpp adds spawn overhead and throttles daemons to SCHED_IDLE.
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

install_panasonic_libinput_quirks() {
  install -Dm644 "$SCRIPT_DIR/etc/libinput/local-overrides.quirks" /etc/libinput/local-overrides.quirks
}

configure_bettercap_caps() {
  if [[ -f "$SCRIPT_DIR/etc/pacman.d/hooks/99-bettercap-setcap.hook" ]]; then
    install -Dm644 "$SCRIPT_DIR/etc/pacman.d/hooks/99-bettercap-setcap.hook" \
      /etc/pacman.d/hooks/99-bettercap-setcap.hook
  fi
  if [[ -x /usr/bin/bettercap ]] && command -v setcap >/dev/null 2>&1; then
    local caps=""
    caps=$(getcap /usr/bin/bettercap 2>/dev/null || true)
    if [[ "$caps" != *cap_net_raw* || "$caps" != *cap_net_admin* || "$caps" != *cap_net_bind_service* ]]; then
      setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip /usr/bin/bettercap
    fi
  fi
}

configure_bettercap_caps

sys_vendor=""
[[ -r /sys/class/dmi/id/sys_vendor ]] && sys_vendor=$(</sys/class/dmi/id/sys_vendor)
if [[ "$sys_vendor" == "Panasonic Corporation" ]]; then
  install_panasonic_fan_control
  install_panasonic_fn_lock
  install_panasonic_libinput_quirks
fi

if (( needs_limine_update == 1 )) && command -v limine-update &>/dev/null; then
  limine-update
fi

echo "System tuning applied."
if [[ "$(uname -r)" != *cachyos* ]] || [[ "$(uname -r)" == *bore* ]] || (( needs_limine_update == 1 )); then
  echo "Reboot required to boot into linux-cachyos (AutoFDO + ThinLTO) and activate updated boot/GPU/CPU parameters."
fi
