#!/usr/bin/env bash
set -euo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TUNER="$DOTFILES/system/usr/local/bin/han-power-tuning"
UNIT="$DOTFILES/system/etc/systemd/system/han-power-profile-watcher.service"
THERMALD_DROPIN="$DOTFILES/system/etc/systemd/system/thermald.service.d/20-panasonic-no-adaptive.conf"
ACPI_LOAD="$DOTFILES/system/etc/modules-load.d/acpi_call.conf"
PANAFAN_CONF="$DOTFILES/system/etc/panafanpwrd.conf"
APPLY_SCRIPT="$DOTFILES/system/apply-system-tuning.sh"

assert_eq() {
  local got=$1 expected=$2 label=$3
  if [[ "$got" != "$expected" ]]; then
    echo "FAIL [$label]: expected '$expected', got '$got'" >&2
    exit 1
  fi
}

# 1. Verify bash syntax across all system scripts and this test.
while IFS= read -r script; do
  bash -n "$script"
done < <(grep -rl '^#!/.*bash' "$DOTFILES/system" "$DOTFILES/tests/test_system_tuning.sh")

# 2. Verify static unit/config invariants.
grep -qx 'WantedBy=graphical\.target' "$UNIT"
! grep -q 'WantedBy=multi-user\.target' "$UNIT"
grep -qx 'ExecStart=' "$THERMALD_DROPIN"
grep -qx 'ExecStart=/usr/bin/thermald --systemd --dbus-enable' "$THERMALD_DROPIN"
grep -qx 'acpi_call' "$ACPI_LOAD"
grep -qx '# platform_id_override = CFSV1-2' "$PANAFAN_CONF"
grep -q 'install_panasonic_fan_control' "$APPLY_SCRIPT"
grep -q 'multi-user\.target\.wants/han-power-profile-watcher\.service' "$APPLY_SCRIPT"
grep -q 'graphical\.target\.wants/panafanpwrd-ppd\.service' "$APPLY_SCRIPT"
grep -q 'systemctl restart panafanpwrd\.socket' "$APPLY_SCRIPT"
grep -q 'systemctl disable --now ananicy-cpp\.service' "$APPLY_SCRIPT"
! grep -q 'systemctl enable --now ananicy-cpp\.service' "$APPLY_SCRIPT"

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
    "$root/class/net/wlan0/wireless"
  printf 'Mains\n' > "$root/class/power_supply/AC/type"
  printf '0\n' > "$root/class/power_supply/AC/online"
  printf 'active\n' > "$root/devices/system/cpu/intel_pstate/status"
  printf '0\n' > "$root/devices/system/cpu/intel_pstate/no_turbo"
  printf '1\n' > "$root/devices/system/cpu/intel_pstate/hwp_dynamic_boost"
  printf 'powersave\n' > "$root/devices/system/cpu/cpufreq/policy0/scaling_governor"
  printf 'auto\n' > "$root/bus/pci/devices/0000:00:04.0/power/control"
  printf 'on\n' > "$root/bus/pci/devices/0000:00:08.0/power/control"
  printf 'on\n' > "$root/bus/pci/devices/0000:58:00.0/power/control"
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
assert_eq "$(<"$TMP_ROOT/iw_xe.log")" "dev wlan0 set power_save on" "xe power-saver wifi"

run_tuner "$SYS_XE" "balanced" "$TMP_ROOT/iw_xe.log"
assert_eq "$(<"$SYS_XE/bus/pci/devices/0000:00:04.0/power/control")" "on" "xe balanced proc_thermal"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/power_profile")" "base" "xe balanced power_profile"
assert_eq "$(<"$SYS_XE/class/drm/card0/device/tile0/gt0/freq0/min_freq")" "300" "xe balanced min_freq"
assert_eq "$(<"$TMP_ROOT/iw_xe.log")" "dev wlan0 set power_save off" "xe balanced wifi"

# Case B: i915 GPU fallback
SYS_I915="$TMP_ROOT/sys_i915"
init_common_sysfs "$SYS_I915"
mkdir -p "$SYS_I915/class/drm/card1" "$SYS_I915/class/drm/card1-DP-1"
printf '300\n' > "$SYS_I915/class/drm/card1/gt_min_freq_mhz"
printf '100\n' > "$SYS_I915/class/drm/card1/gt_RPn_freq_mhz"
printf '350\n' > "$SYS_I915/class/drm/card1/gt_RP1_freq_mhz"

run_tuner "$SYS_I915" "power-saver" "$TMP_ROOT/iw_i915.log"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:04.0/power/control")" "on" "i915 power-saver proc_thermal"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:08.0/power/control")" "auto" "i915 power-saver 00:08.0"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:58:00.0/power/control")" "auto" "i915 power-saver 58:00.0"
assert_eq "$(<"$SYS_I915/class/drm/card1/gt_min_freq_mhz")" "100" "i915 power-saver gt_min_freq_mhz"

run_tuner "$SYS_I915" "balanced" "$TMP_ROOT/iw_i915.log"
assert_eq "$(<"$SYS_I915/bus/pci/devices/0000:00:04.0/power/control")" "on" "i915 balanced proc_thermal"
assert_eq "$(<"$SYS_I915/class/drm/card1/gt_min_freq_mhz")" "350" "i915 balanced gt_min_freq_mhz"

echo "System tuning tests passed!"
