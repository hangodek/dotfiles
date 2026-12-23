#!/usr/bin/env bash
set -euo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TUNER="$DOTFILES/system/usr/local/bin/han-power-tuning"
CTL="$DOTFILES/system/usr/local/bin/han-power-ctl"
SUDOERS_CTL="$DOTFILES/system/etc/sudoers.d/99-han-power-ctl"
UNIT="$DOTFILES/system/etc/systemd/system/han-power-profile-watcher.service"
THERMALD_DROPIN="$DOTFILES/system/etc/systemd/system/thermald.service.d/20-panasonic-no-adaptive.conf"
ACPI_LOAD="$DOTFILES/system/etc/modules-load.d/acpi_call.conf"
PANAFAN_CONF="$DOTFILES/system/etc/panafanpwrd.conf"
MIRRORLIST="$DOTFILES/system/etc/pacman.d/mirrorlist"
KEYD_CONF="$DOTFILES/system/etc/keyd/default.conf"
LIBINPUT_QUIRKS="$DOTFILES/system/etc/libinput/local-overrides.quirks"
APPLY_SCRIPT="$DOTFILES/system/apply-system-tuning.sh"

assert_eq() {
  local got=$1 expected=$2 label=$3
  if [[ "$got" != "$expected" ]]; then
    echo "FAIL [$label]: expected '$expected', got '$got'" >&2
    exit 1
  fi
}

# 1. Verify bash/python/sudoers syntax across system scripts and this test.
while IFS= read -r script; do
  bash -n "$script"
done < <(grep -rl '^#!/.*bash' "$DOTFILES/system" "$DOTFILES/tests/test_system_tuning.sh" "$DOTFILES/bootstrap.sh" "$DOTFILES/local/bin/han-gaming-setup" "$DOTFILES/config/omarchy/hooks")
[[ -x "$CTL" ]]
python3 -B -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$CTL"
if command -v visudo >/dev/null 2>&1; then
  visudo -cf "$SUDOERS_CTL" >/dev/null
fi
if command -v keyd >/dev/null 2>&1; then
  keyd check "$KEYD_CONF" >/dev/null
fi

# 2. Verify static unit/config invariants.
grep -qx 'WantedBy=graphical\.target' "$UNIT"
! grep -q 'WantedBy=multi-user\.target' "$UNIT"
grep -qx 'ExecStart=' "$THERMALD_DROPIN"
grep -qx 'ExecStart=/usr/bin/thermald --systemd --dbus-enable' "$THERMALD_DROPIN"
grep -qx 'acpi_call' "$ACPI_LOAD"
grep -qx '# platform_id_override = CFSV1-2' "$PANAFAN_CONF"
grep -qx '\[platform\.CFSV1-2\.profile\.performance\]' "$PANAFAN_CONF"
grep -qx '\[platform\.CFSV1-2\.profile\.balanced\]' "$PANAFAN_CONF"
grep -qx '\[platform\.CFSV1-2\.profile\.power-saver\]' "$PANAFAN_CONF"
grep -qx 'fan_profile = cool' "$PANAFAN_CONF"
grep -qx 'fan_profile = quiet' "$PANAFAN_CONF"
python3 -B - "$PANAFAN_CONF" <<'PY'
import configparser, sys
cfg = configparser.ConfigParser(inline_comment_prefixes=("#",))
cfg.read(sys.argv[1], encoding="utf-8")
expected = {
    "performance": ("perf", "cool"),
    "balanced": ("eco", "quiet"),
    "power-saver": ("eco", "quiet"),
}
for prof, (pmode, fprof) in expected.items():
    sec = f"platform.CFSV1-2.profile.{prof}"
    assert cfg.get(sec, "power_mode") == pmode, sec
    assert cfg.get(sec, "fan_profile") == fprof, sec
PY
grep -qx '%wheel ALL=(root) NOPASSWD: /usr/local/bin/han-power-ctl' "$SUDOERS_CTL"
[[ "$(tail -c1 "$SUDOERS_CTL" | wc -l)" -eq 1 ]]
grep -q 'install_panasonic_fan_control' "$APPLY_SCRIPT"
grep -q 'han-power-ctl' "$APPLY_SCRIPT"
grep -q '99-han-power-ctl' "$APPLY_SCRIPT"
grep -q 'visudo -cf' "$APPLY_SCRIPT"
grep -q 'platform\\\.CFSV1-2\\\.profile\\\.balanced' "$APPLY_SCRIPT"
grep -q 'platform\\\.CFSV1-2\\\.profile\\\.performance' "$APPLY_SCRIPT"
grep -q 'multi-user\.target\.wants/han-power-profile-watcher\.service' "$APPLY_SCRIPT"
grep -q 'graphical\.target\.wants/panafanpwrd-ppd\.service' "$APPLY_SCRIPT"
grep -q 'systemctl restart panafanpwrd\.socket' "$APPLY_SCRIPT"
grep -q 'systemctl disable --now ananicy-cpp\.service' "$APPLY_SCRIPT"
! grep -q 'systemctl enable --now ananicy-cpp\.service' "$APPLY_SCRIPT"
grep -Fxq 'Server = https://mirror.omarchy.org/$repo/os/$arch' "$MIRRORLIST"
grep -Fxq 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch' "$MIRRORLIST"
! grep -q 'stable-mirror\.omarchy\.org' "$MIRRORLIST"
grep -q 'grep -Eq .*\\\[cachyos' "$APPLY_SCRIPT"
grep -q 'etc/pacman\.d/mirrorlist.*/etc/pacman\.d/mirrorlist' "$APPLY_SCRIPT"
grep -qx '0001:0001' "$KEYD_CONF"
grep -qx '0000:0006' "$KEYD_CONF"
grep -qx 'f1 = brightnessdown' "$KEYD_CONF"
grep -qx 'f1 = C-f1' "$KEYD_CONF"
grep -qx 'f4 = A-f4' "$KEYD_CONF"
grep -qx 'f1 = C-A-f1' "$KEYD_CONF"
grep -q 'install_panasonic_fn_lock' "$APPLY_SCRIPT"
grep -q 'etc/keyd/default\.conf.*/etc/keyd/default\.conf' "$APPLY_SCRIPT"
test -f "$LIBINPUT_QUIRKS"
grep -qxF 'MatchBus=i2c' "$LIBINPUT_QUIRKS"
grep -qxF 'MatchVendor=0x06CB' "$LIBINPUT_QUIRKS"
grep -qxF 'MatchProduct=0xCE53' "$LIBINPUT_QUIRKS"
grep -qxF 'MatchDMIModalias=dmi:*svnPanasonicCorporation*:pnCFFV1*' "$LIBINPUT_QUIRKS"
grep -qxF 'ModelCircularTouchpad=0' "$LIBINPUT_QUIRKS"
grep -q 'install_panasonic_libinput_quirks' "$APPLY_SCRIPT"
grep -q 'etc/libinput/local-overrides\.quirks.*/etc/libinput/local-overrides\.quirks' "$APPLY_SCRIPT"
grep -q 'ensure_valid_pacman_keyring' "$APPLY_SCRIPT"
grep -q 'install_cachyos_repo_and_packages' "$APPLY_SCRIPT"
grep -q 'linux-cachyos' "$APPLY_SCRIPT"
grep -q 'linux-cachyos-headers' "$APPLY_SCRIPT"
grep -q 'cpuidle\.governor=teo' "$DOTFILES/system/etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf"
grep -q 'xe\.enable_fbc=1' "$DOTFILES/system/etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf"
grep -q 'xe\.guc_log_level=0' "$DOTFILES/system/etc/limine-entry-tool.d/99-gpu-and-cpu-tuning.conf"
grep -q 'BOOT_ORDER="linux-cachyos,' "$DOTFILES/system/etc/limine-entry-tool.d/zz-cachyos-boot-order.conf"
grep -q 'clang' "$APPLY_SCRIPT"
grep -q 'lld' "$APPLY_SCRIPT"
grep -q 'llvm' "$APPLY_SCRIPT"
grep -q 'dkms autoinstall' "$APPLY_SCRIPT"
grep -q 'easyeffects' "$APPLY_SCRIPT"
grep -q 'lsp-plugins-lv2' "$APPLY_SCRIPT"
grep -q 'aria2' "$APPLY_SCRIPT"
grep -q 'apply-system-tuning\.sh' "$DOTFILES/bootstrap.sh"
grep -q 'HAN_SKIP_SYSTEM_TUNING' "$DOTFILES/bootstrap.sh"
grep -q 'han-gaming-setup' "$DOTFILES/bootstrap.sh"
grep -q 'HAN_SKIP_GAMING_SETUP' "$DOTFILES/bootstrap.sh"
grep -q 'install_gaming_and_compat_packages' "$APPLY_SCRIPT"
grep -q 'HAN_SKIP_GAMING_PACKAGES' "$APPLY_SCRIPT"
grep -q 'lib32-vulkan-intel' "$APPLY_SCRIPT"
grep -q 'wine-staging' "$APPLY_SCRIPT"
grep -q 'umu-launcher' "$APPLY_SCRIPT"
grep -q 'protonplus' "$APPLY_SCRIPT"
grep -q 'com\.usebottles\.bottles' "$APPLY_SCRIPT"
grep -q 'install_aur_package concat-bin' "$APPLY_SCRIPT"
grep -q 'sed -i .*#!/bin/python3.*/usr/bin/lutris' "$APPLY_SCRIPT"
grep -q 'tuxblox\.net/install\.sh' "$DOTFILES/local/bin/han-gaming-setup"
grep -q 'proton-ge-custom' "$DOTFILES/local/bin/han-gaming-setup"
grep -q 'han-gaming-setup --update' "$DOTFILES/config/omarchy/hooks/post-update.d/han-apps-update"
grep -q 'flatpak update' "$DOTFILES/config/omarchy/hooks/post-update.d/han-apps-update"

# 3. Verify han-power-tuning against mock sysfs fixtures without host D-Bus.
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

mkdir -p "$TMP_ROOT/bin"
cat > "$TMP_ROOT/bin/busctl" <<'EOF'
#!/usr/bin/env bash
printf 's "%s"\n' "${FAKE_PROFILE:-balanced}"
EOF
cat > "$TMP_ROOT/bin/timeout" <<'EOF'
#!/usr/bin/env bash
shift
exec "$@"
EOF
cat > "$TMP_ROOT/bin/iw" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$FAKE_IW_LOG"
EOF
chmod +x "$TMP_ROOT/bin/busctl" "$TMP_ROOT/bin/timeout" "$TMP_ROOT/bin/iw"

init_common_sysfs() {
  local root=$1
  mkdir -p \
    "$root/class/power_supply/AC" \
    "$root/devices/system/cpu/intel_pstate" \
    "$root/devices/system/cpu/cpufreq/policy0" \
    "$root/bus/pci/devices/0000:00:04.0/power" \
    "$root/bus/pci/devices/0000:00:08.0/power" \
    "$root/bus/pci/devices/0000:58:00.0/power" \
    "$root/class/net/wlan0/wireless" \
    "$root/block/nvme0n1/queue" \
    "$root/block/nvme0n1/device/power"
  printf 'Mains\n' > "$root/class/power_supply/AC/type"
  printf '0\n' > "$root/class/power_supply/AC/online"
  printf 'active\n' > "$root/devices/system/cpu/intel_pstate/status"
  printf '0\n' > "$root/devices/system/cpu/intel_pstate/no_turbo"
  printf '1\n' > "$root/devices/system/cpu/intel_pstate/hwp_dynamic_boost"
  printf 'powersave\n' > "$root/devices/system/cpu/cpufreq/policy0/scaling_governor"
  printf 'auto\n' > "$root/bus/pci/devices/0000:00:04.0/power/control"
  printf 'on\n' > "$root/bus/pci/devices/0000:00:08.0/power/control"
  printf 'on\n' > "$root/bus/pci/devices/0000:58:00.0/power/control"
  printf '[none] mq-deadline kyber adios bfq \n' > "$root/block/nvme0n1/queue/scheduler"
  printf '1\n' > "$root/block/nvme0n1/queue/iostats"
  printf '15000\n' > "$root/block/nvme0n1/device/power/pm_qos_latency_tolerance_us"
}

run_tuner() {
  local sys_root=$1 profile=$2 iw_log=$3
  HAN_SYSFS_ROOT="$sys_root" \
    FAKE_PROFILE="$profile" \
    FAKE_IW_LOG="$iw_log" \
    PATH="$TMP_ROOT/bin:$PATH" \
    bash "$TUNER"
}

# Case A: xe GPU + PCI runtime PM
SYS_XE="$TMP_ROOT/sys_xe"
init_common_sysfs "$SYS_XE"
mkdir -p "$SYS_XE/class/drm/card0/device/tile0/gt0/freq0"
printf 'base\n' > "$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/power_profile"
printf '300\n' > "$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/min_freq"
printf '300\n' > "$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/rpe_freq"
printf '100\n' > "$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/rpn_freq"

run_tuner "$SYS_XE" "power-saver" "$TMP_ROOT/iw_xe.log"
assert_eq "$(<"$SYS_XE/bus/pci/devices/0000:00:04.0/power/control")" "on" "xe power-saver proc_thermal"
assert_eq "$(<"$SYS_XE/bus/pci/devices/0000:00:08.0/power/control")" "auto" "xe power-saver 00:08.0"
assert_eq "$(<"$SYS_XE/bus/pci/devices/0000:58:00.0/power/control")" "auto" "xe power-saver 58:00.0"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/power_profile")" "power_saving" "xe power-saver power_profile"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/min_freq")" "100" "xe power-saver min_freq"
assert_eq "$(<"$SYS_XE/block/nvme0n1/queue/scheduler")" "adios" "xe power-saver nvme adios"
assert_eq "$(<"$TMP_ROOT/iw_xe.log")" "dev wlan0 set power_save on" "xe power-saver wifi"

run_tuner "$SYS_XE" "balanced" "$TMP_ROOT/iw_xe.log"
assert_eq "$(<"$SYS_XE/bus/pci/devices/0000:00:04.0/power/control")" "on" "xe balanced proc_thermal"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/power_profile")" "base" "xe balanced power_profile"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/min_freq")" "300" "xe balanced min_freq"
assert_eq "$(<"$SYS_XE/block/nvme0n1/queue/scheduler")" "adios" "xe balanced bat nvme adios"
assert_eq "$(<"$TMP_ROOT/iw_xe.log")" "dev wlan0 set power_save off" "xe balanced wifi"

printf '1\n' > "$SYS_XE/class/power_supply/AC/online"
run_tuner "$SYS_XE" "performance" "$TMP_ROOT/iw_xe.log"
assert_eq "$(<"$SYS_XE/block/nvme0n1/queue/scheduler")" "none" "xe performance ac nvme none"

# Case B: i915 GPU fallback + kyber NVMe fallback when adios is absent
SYS_I915="$TMP_ROOT/sys_i915"
init_common_sysfs "$SYS_I915"
printf '[none] mq-deadline kyber bfq \n' > "$SYS_I915/block/nvme0n1/queue/scheduler"
mkdir -p "$SYS_I915/class/drm/card1" "$SYS_I915/class/drm/card1-DP-1"
printf '300\n' > "$SYS_I915/class/drm/card1/gt_min_freq_mhz"
printf '100\n' > "$SYS_I915/class/drm/card1/gt_RPn_freq_mhz"
printf '350\n' > "$SYS_I915/class/drm/card1/gt_RP1_freq_mhz"

run_tuner "$SYS_I915" "power-saver" "$TMP_ROOT/iw_i915.log"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:04.0/power/control")" "on" "i915 power-saver proc_thermal"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:08.0/power/control")" "auto" "i915 power-saver 00:08.0"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:58:00.0/power/control")" "auto" "i915 power-saver 58:00.0"
assert_eq "$(<"$SYS_I915/class/drm/card1/gt_min_freq_mhz")" "100" "i915 power-saver gt_min_freq_mhz"
assert_eq "$(<"$SYS_I915/block/nvme0n1/queue/scheduler")" "kyber" "i915 fallback nvme kyber"

run_tuner "$SYS_I915" "balanced" "$TMP_ROOT/iw_i915.log"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:04.0/power/control")" "on" "i915 balanced proc_thermal"
assert_eq "$(<"$SYS_I915/class/drm/card1/gt_min_freq_mhz")" "350" "i915 balanced gt_min_freq_mhz"

# Case C: RAPL restoration on balanced -> performance transition and stamp protection
SYS_RAPL_TUNE="$TMP_ROOT/sys_rapl_tune"
RUN_RAPL_TUNE="$TMP_ROOT/run_rapl_tune"
init_common_sysfs "$SYS_RAPL_TUNE"
mkdir -p \
  "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0" \
  "$SYS_RAPL_TUNE/class/powercap/intel-rapl:0" \
  "$SYS_RAPL_TUNE/bus/pci/devices/0000:00:04.0/power_limits"
printf '1\n' > "$SYS_RAPL_TUNE/class/power_supply/AC/online"
printf '1\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/enabled"
printf '15000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw"
printf '35000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw"
printf '0\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl:0/enabled"
printf '15000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl:0/constraint_0_power_limit_uw"
printf '35000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl:0/constraint_1_power_limit_uw"
printf '28000000\n' > "$SYS_RAPL_TUNE/bus/pci/devices/0000:00:04.0/power_limits/power_limit_0_max_uw"
printf '60000000\n' > "$SYS_RAPL_TUNE/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_max_uw"

HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "balanced" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "15000000" "balanced keeps rapl pl1"
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "performance" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "28000000" "transition restores mmio pl1"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "60000000" "transition restores mmio pl2"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl:0/constraint_0_power_limit_uw")" "15000000" "disabled rapl0 pl1 untouched"

# Already in performance: custom Studio 22W/45W is preserved across re-runs.
printf '22000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw"
printf '45000000\n' > "$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw"
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "performance" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "22000000" "steady performance keeps custom pl1"

# Leaving performance drops the preset limits, including on battery.
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "power-saver" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "10000000" "power-saver pl1"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "35000000" "power-saver pl2"
printf '0\n' > "$SYS_RAPL_TUNE/class/power_supply/AC/online"
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "performance" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "28000000" "battery performance pl1"
printf '1\n' > "$SYS_RAPL_TUNE/class/power_supply/AC/online"

# Fresh han-power-ctl stamp protects Studio preset across balanced -> performance transition.
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "balanced" "$TMP_ROOT/iw_rapl.log"
HAN_SYSFS_ROOT="$SYS_RAPL_TUNE" HAN_RUN_DIR="$RUN_RAPL_TUNE" "$CTL" set-tdp 22000000 45000000
HAN_RUN_DIR="$RUN_RAPL_TUNE" run_tuner "$SYS_RAPL_TUNE" "performance" "$TMP_ROOT/iw_rapl.log"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "22000000" "fresh ctl stamp preserves Studio pl1"
assert_eq "$(<"$SYS_RAPL_TUNE/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "45000000" "fresh ctl stamp preserves Studio pl2"

# 4. Verify han-power-ctl against mock sysfs fixtures.
assert_fail() {
  local label=$1
  shift
  if "$@" >/dev/null 2>&1; then
    echo "FAIL [$label]: expected non-zero exit" >&2
    exit 1
  fi
}

SYS_RAPL="$TMP_ROOT/sys_rapl"
mkdir -p \
  "$SYS_RAPL/class/powercap/intel-rapl-mmio:0" \
  "$SYS_RAPL/class/powercap/intel-rapl:0" \
  "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits"
printf '1\n' > "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/enabled"
printf '123456789\n' > "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/energy_uj"
printf '28000000\n' > "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw"
printf '60000000\n' > "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw"
printf '0\n' > "$SYS_RAPL/class/powercap/intel-rapl:0/enabled"
printf '987654321\n' > "$SYS_RAPL/class/powercap/intel-rapl:0/energy_uj"
printf '28000000\n' > "$SYS_RAPL/class/powercap/intel-rapl:0/constraint_0_power_limit_uw"
printf '60000000\n' > "$SYS_RAPL/class/powercap/intel-rapl:0/constraint_1_power_limit_uw"
printf '7000000\n' > "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits/power_limit_0_min_uw"
printf '28000000\n' > "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits/power_limit_0_max_uw"
printf '35000000\n' > "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_min_uw"
printf '60000000\n' > "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_max_uw"

assert_eq "$(HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" probe)" "ok" "han-power-ctl probe"
assert_fail "probe extra arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" probe extra
assert_fail "no args" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL"
assert_fail "unknown subcommand" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" bogus

READ_JSON=$(HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" read)
python3 -B - "$READ_JSON" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
expected = {
    "ok": True,
    "energyUj": 123456789,
    "pl1Uw": 28000000,
    "pl2Uw": 60000000,
    "minPl1Uw": 7000000,
    "maxPl1Uw": 28000000,
    "minPl2Uw": 35000000,
    "maxPl2Uw": 60000000,
}
assert data == expected, f"unexpected read JSON: {data}"
PY

# Fallback to intel-rapl:0 and default bounds when mmio/power_limits are absent.
SYS_RAPL_FB="$TMP_ROOT/sys_rapl_fb"
mkdir -p "$SYS_RAPL_FB/class/powercap/intel-rapl:0"
printf '1\n' > "$SYS_RAPL_FB/class/powercap/intel-rapl:0/enabled"
printf '987654321\n' > "$SYS_RAPL_FB/class/powercap/intel-rapl:0/energy_uj"
printf '15000000\n' > "$SYS_RAPL_FB/class/powercap/intel-rapl:0/constraint_0_power_limit_uw"
printf '40000000\n' > "$SYS_RAPL_FB/class/powercap/intel-rapl:0/constraint_1_power_limit_uw"
FB_JSON=$(HAN_SYSFS_ROOT="$SYS_RAPL_FB" "$CTL" read)
python3 -B - "$FB_JSON" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["energyUj"] == 987654321
assert data["pl1Uw"] == 15000000 and data["pl2Uw"] == 40000000
assert data["minPl1Uw"] == 7000000 and data["maxPl1Uw"] == 28000000
assert data["minPl2Uw"] == 28000000 and data["maxPl2Uw"] == 60000000
PY
assert_fail "read missing zones" env HAN_SYSFS_ROOT="$TMP_ROOT/empty_sysfs" "$CTL" read

# Valid set-tdp with intel-rapl:0 disabled leaves intel-rapl:0 untouched.
HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000 45000000
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "15000000" "set-tdp mmio pl1"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "45000000" "set-tdp mmio pl2"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl:0/constraint_0_power_limit_uw")" "28000000" "set-tdp disabled rapl0 pl1 unchanged"

# When intel-rapl:0 is enabled, both zones are updated.
printf '1\n' > "$SYS_RAPL/class/powercap/intel-rapl:0/enabled"
HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 20000000 50000000
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "20000000" "set-tdp dual mmio pl1"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "50000000" "set-tdp dual mmio pl2"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl:0/constraint_0_power_limit_uw")" "20000000" "set-tdp dual rapl0 pl1"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl:0/constraint_1_power_limit_uw")" "50000000" "set-tdp dual rapl0 pl2"

# Out-of-range and malformed/injection args must fail without mutating sysfs.
assert_fail "pl1 below min" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 6999999 50000000
assert_fail "pl1 above max" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 28000001 50000000
assert_fail "pl2 below min" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 20000000 34999999
assert_fail "pl2 above max" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 20000000 60000001
assert_fail "injection semicolon" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp '15000000;id' 45000000
assert_fail "negative integer" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp -15000000 45000000
assert_fail "plus sign" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp +15000000 45000000
assert_fail "float arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000.5 45000000
assert_fail "scientific notation" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15e6 45000000
assert_fail "hex arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 0x100000 45000000
assert_fail "whitespace arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp ' 15000000' 45000000
assert_fail "empty arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp '' 45000000
assert_fail "unicode digits" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp '١٥٠٠٠٠٠٠' 45000000
assert_fail "missing arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000
assert_fail "extra arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000 45000000 1
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw")" "20000000" "failed calls kept pl1"
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "50000000" "failed calls kept pl2"

# Independent pl2 < pl1 check (with lowered pl2_min) and unwritable sysfs check.
printf '7000000\n' > "$SYS_RAPL/bus/pci/devices/0000:00:04.0/power_limits/power_limit_1_min_uw"
assert_fail "pl2 below pl1" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 20000000 15000000
HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 20000000 20000000
assert_eq "$(<"$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw")" "20000000" "set-tdp pl2 equal pl1"

if (( EUID != 0 )); then
  chmod 0444 "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw"
  assert_fail "unwritable sysfs" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000 40000000
  chmod 0644 "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw"
fi
rm -f "$SYS_RAPL/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw"
assert_fail "missing sysfs constraint" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-tdp 15000000 40000000

# Verify set-aux-fan against single-fan, non-TFN, and dual-fan (TFN1 + TFN2) fixtures.
HAN_SYSFS_ROOT="$TMP_ROOT/empty_sysfs" "$CTL" set-aux-fan 50
mkdir -p \
  "$SYS_RAPL/class/thermal/cooling_device0" \
  "$SYS_RAPL/class/thermal/cooling_device2"
printf 'TFN1\n' > "$SYS_RAPL/class/thermal/cooling_device0/type"
printf '12\n' > "$SYS_RAPL/class/thermal/cooling_device0/cur_state"
printf '50\n' > "$SYS_RAPL/class/thermal/cooling_device0/max_state"
printf 'Fan\n' > "$SYS_RAPL/class/thermal/cooling_device2/type"
printf '0\n' > "$SYS_RAPL/class/thermal/cooling_device2/cur_state"
printf '1\n' > "$SYS_RAPL/class/thermal/cooling_device2/max_state"

HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 80
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device0/cur_state")" "12" "set-aux-fan single-fan TFN1 untouched"
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device2/cur_state")" "0" "set-aux-fan non-TFN untouched"

DISCOVER_SH="$DOTFILES/config/omarchy/plugins/han.power-control/discover-power.sh"
DISC_SINGLE=$(HAN_PWR_THERMAL_ROOT="$SYS_RAPL/class/thermal" HAN_PWR_HWMON_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_RAPL_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_DPTF_LIMITS_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_PSY_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_CTL_BIN="" HAN_PWR_PANAFAN_BIN="" bash "$DISCOVER_SH")
grep -qx $'cooling_cur\t'"$SYS_RAPL/class/thermal/cooling_device0/cur_state" <<< "$DISC_SINGLE"
! grep -q $'^cooling_aux_cur\t' <<< "$DISC_SINGLE"

mkdir -p "$SYS_RAPL/class/thermal/cooling_device1"
printf 'TFN2\n' > "$SYS_RAPL/class/thermal/cooling_device1/type"
printf '0\n' > "$SYS_RAPL/class/thermal/cooling_device1/cur_state"
printf '50\n' > "$SYS_RAPL/class/thermal/cooling_device1/max_state"

HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 100
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device1/cur_state")" "50" "set-aux-fan 100 sets TFN2=50"
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device0/cur_state")" "12" "set-aux-fan dual keeps TFN1"
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device2/cur_state")" "0" "set-aux-fan dual keeps Fan"

HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 50
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device1/cur_state")" "25" "set-aux-fan 50 sets TFN2=25"

assert_fail "aux fan above 100" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 101
assert_fail "aux fan negative" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan -1
assert_fail "aux fan float" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 50.5
assert_fail "aux fan hex" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 0x32
assert_fail "aux fan empty" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan ''
assert_fail "aux fan missing arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan
assert_fail "aux fan extra arg" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 50 1
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device1/cur_state")" "25" "failed aux calls kept TFN2"

HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 0
assert_eq "$(<"$SYS_RAPL/class/thermal/cooling_device1/cur_state")" "0" "set-aux-fan 0 sets TFN2=0"

DISC_DUAL=$(HAN_PWR_THERMAL_ROOT="$SYS_RAPL/class/thermal" HAN_PWR_HWMON_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_RAPL_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_DPTF_LIMITS_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_PSY_ROOT="$TMP_ROOT/empty_sysfs" HAN_PWR_CTL_BIN="" HAN_PWR_PANAFAN_BIN="" bash "$DISCOVER_SH")
grep -qx $'cooling_aux_cur\t'"$SYS_RAPL/class/thermal/cooling_device1/cur_state" <<< "$DISC_DUAL"
grep -qx $'cooling_aux_max\t'"$SYS_RAPL/class/thermal/cooling_device1/max_state" <<< "$DISC_DUAL"

if (( EUID != 0 )); then
  chmod 0444 "$SYS_RAPL/class/thermal/cooling_device1/cur_state"
  assert_fail "unwritable aux fan sysfs" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 50
  chmod 0644 "$SYS_RAPL/class/thermal/cooling_device1/cur_state"
fi
rm -f "$SYS_RAPL/class/thermal/cooling_device1/cur_state"
assert_fail "missing aux fan cur_state" env HAN_SYSFS_ROOT="$SYS_RAPL" "$CTL" set-aux-fan 50

# 5. Verify configure_cachyos_pacman_conf against mock pacman.conf fixtures.
PACMAN_CONF_V4="$TMP_ROOT/pacman_v4.conf"
cat > "$PACMAN_CONF_V4" <<'EOF'
[options]
Architecture = x86_64

[omarchy]
Server = https://pkgs.omarchy.org/stable/$arch

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist
EOF

(
  HAN_APPLY_LIB_ONLY=1
  # shellcheck disable=SC1090
  source "$APPLY_SCRIPT"
  configure_cachyos_pacman_conf "$PACMAN_CONF_V4" "v4"
  # Re-running must be a no-op.
  configure_cachyos_pacman_conf "$PACMAN_CONF_V4" "v4"
)

python3 -B - "$PACMAN_CONF_V4" <<'PY'
import pathlib, sys
text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
assert "Architecture = auto\n" in text
assert text.count("[cachyos-v4]") == 1
assert text.count("[cachyos]") == 1
assert text.index("[omarchy]") < text.index("[cachyos-v4]") < text.index("[core]")
assert "Include = /etc/pacman.d/cachyos-v4-mirrorlist" in text
assert pathlib.Path(sys.argv[1] + ".bak").is_file()
PY

PACMAN_CONF_V3="$TMP_ROOT/pacman_v3.conf"
cp "$TMP_ROOT/pacman_v4.conf.bak" "$PACMAN_CONF_V3"
(
  HAN_APPLY_LIB_ONLY=1
  # shellcheck disable=SC1090
  source "$APPLY_SCRIPT"
  configure_cachyos_pacman_conf "$PACMAN_CONF_V3" "v3"
)
grep -qx '\[cachyos-v3\]' "$PACMAN_CONF_V3"
grep -qx 'Include = /etc/pacman.d/cachyos-v3-mirrorlist' "$PACMAN_CONF_V3"

# 6. Verify GameMode user config invariants.
GAMEMODE_INI="$DOTFILES/config/gamemode/gamemode.ini"
[[ -f "$GAMEMODE_INI" ]]
grep -qx 'desiredgov=powersave' "$GAMEMODE_INI"
grep -qx 'igpu_desiredgov=powersave' "$GAMEMODE_INI"
grep -qx 'igpu_power_threshold=-1' "$GAMEMODE_INI"
grep -qx 'disable_splitlock=0' "$GAMEMODE_INI"
grep -qx 'softrealtime=off' "$GAMEMODE_INI"
grep -qx 'renice=10' "$GAMEMODE_INI"
grep -qx 'ioprio=0' "$GAMEMODE_INI"
grep -qx 'inhibit_screensaver=1' "$GAMEMODE_INI"

# 7. Verify pre-refresh-pacman hook preserves CachyOS repos.
PRE_REFRESH_HOOK="$DOTFILES/config/omarchy/hooks/pre-refresh-pacman.d/10-cachyos-repos"
[[ -x "$PRE_REFRESH_HOOK" ]]
grep -q 'configure_cachyos_pacman_conf' "$PRE_REFRESH_HOOK"
grep -q 'HAN_APPLY_LIB_ONLY=1' "$PRE_REFRESH_HOOK"

echo "System tuning tests passed!"
