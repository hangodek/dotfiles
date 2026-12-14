#!/usr/bin/env bash
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_FIXTURE="$(mktemp -d)"
trap 'rm -rf "$TMP_FIXTURE"' EXIT

# Synthetic sysfs fixture: hwmon, thermal cooling_device, RAPL, DPTF, PSY
mkdir -p "$TMP_FIXTURE/hwmon/hwmon0" "$TMP_FIXTURE/hwmon/hwmon1"
echo "acpitz" > "$TMP_FIXTURE/hwmon/hwmon0/name"
echo "42000" > "$TMP_FIXTURE/hwmon/hwmon0/temp1_input"

echo "coretemp" > "$TMP_FIXTURE/hwmon/hwmon1/name"
echo "Package id 0" > "$TMP_FIXTURE/hwmon/hwmon1/temp1_label"
echo "54000" > "$TMP_FIXTURE/hwmon/hwmon1/temp1_input"

mkdir -p "$TMP_FIXTURE/thermal/cooling_device0" "$TMP_FIXTURE/thermal/cooling_device1"
echo "TFN1" > "$TMP_FIXTURE/thermal/cooling_device0/type"
echo "15" > "$TMP_FIXTURE/thermal/cooling_device0/cur_state"
echo "50" > "$TMP_FIXTURE/thermal/cooling_device0/max_state"

echo "Fan" > "$TMP_FIXTURE/thermal/cooling_device1/type"
echo "1" > "$TMP_FIXTURE/thermal/cooling_device1/cur_state"
echo "1" > "$TMP_FIXTURE/thermal/cooling_device1/max_state"

mkdir -p "$TMP_FIXTURE/rapl/intel-rapl:0"
echo "package-0" > "$TMP_FIXTURE/rapl/intel-rapl:0/name"
echo "long_term" > "$TMP_FIXTURE/rapl/intel-rapl:0/constraint_0_name"
echo "28000000" > "$TMP_FIXTURE/rapl/intel-rapl:0/constraint_0_power_limit_uw"
echo "short_term" > "$TMP_FIXTURE/rapl/intel-rapl:0/constraint_1_name"
echo "60000000" > "$TMP_FIXTURE/rapl/intel-rapl:0/constraint_1_power_limit_uw"

mkdir -p "$TMP_FIXTURE/dptf"
echo "7000000" > "$TMP_FIXTURE/dptf/power_limit_0_min_uw"
echo "28000000" > "$TMP_FIXTURE/dptf/power_limit_0_max_uw"
echo "35000000" > "$TMP_FIXTURE/dptf/power_limit_1_min_uw"
echo "60000000" > "$TMP_FIXTURE/dptf/power_limit_1_max_uw"

mkdir -p "$TMP_FIXTURE/psy/AC" "$TMP_FIXTURE/psy/BAT1"
echo "Mains" > "$TMP_FIXTURE/psy/AC/type"
echo "1" > "$TMP_FIXTURE/psy/AC/online"
echo "Battery" > "$TMP_FIXTURE/psy/BAT1/type"
echo "Full" > "$TMP_FIXTURE/psy/BAT1/status"

mkdir -p "$TMP_FIXTURE/bin"
cat <<'EOF' > "$TMP_FIXTURE/bin/panafanpwr"
#!/usr/bin/env bash
exit 0
EOF
cat <<'EOF' > "$TMP_FIXTURE/bin/han-power-ctl"
#!/usr/bin/env bash
if [[ "${1:-}" == "probe" ]]; then
  echo "ok"
  exit 0
fi
exit 1
EOF
cat <<'EOF' > "$TMP_FIXTURE/bin/sudo"
#!/usr/bin/env bash
[[ "${1:-}" == "-n" ]] && shift
exec "$@"
EOF
chmod +x "$TMP_FIXTURE/bin/panafanpwr" "$TMP_FIXTURE/bin/han-power-ctl" "$TMP_FIXTURE/bin/sudo"

OUT_OK="$(
  PATH="$TMP_FIXTURE/bin:$PATH" \
  HAN_PWR_HWMON_ROOT="$TMP_FIXTURE/hwmon" \
  HAN_PWR_THERMAL_ROOT="$TMP_FIXTURE/thermal" \
  HAN_PWR_RAPL_ROOT="$TMP_FIXTURE/rapl" \
  HAN_PWR_DPTF_LIMITS_ROOT="$TMP_FIXTURE/dptf" \
  HAN_PWR_PSY_ROOT="$TMP_FIXTURE/psy" \
  HAN_PWR_CTL_BIN="$TMP_FIXTURE/bin/han-power-ctl" \
  HAN_PWR_PANAFAN_BIN="$TMP_FIXTURE/bin/panafanpwr" \
  bash "$PLUGIN_DIR/discover-power.sh"
)"

grep -q "^cpu_temp	$TMP_FIXTURE/hwmon/hwmon1/temp1_input$" <<<"$OUT_OK"
grep -q "^cooling_cur	$TMP_FIXTURE/thermal/cooling_device0/cur_state$" <<<"$OUT_OK"
grep -q "^cooling_max	$TMP_FIXTURE/thermal/cooling_device0/max_state$" <<<"$OUT_OK"
grep -q "^rapl_pl1	$TMP_FIXTURE/rapl/intel-rapl:0/constraint_0_power_limit_uw$" <<<"$OUT_OK"
grep -q "^rapl_pl2	$TMP_FIXTURE/rapl/intel-rapl:0/constraint_1_power_limit_uw$" <<<"$OUT_OK"
grep -q "^dptf_pl1_min	$TMP_FIXTURE/dptf/power_limit_0_min_uw$" <<<"$OUT_OK"
grep -q "^dptf_pl1_max	$TMP_FIXTURE/dptf/power_limit_0_max_uw$" <<<"$OUT_OK"
grep -q "^dptf_pl2_min	$TMP_FIXTURE/dptf/power_limit_1_min_uw$" <<<"$OUT_OK"
grep -q "^dptf_pl2_max	$TMP_FIXTURE/dptf/power_limit_1_max_uw$" <<<"$OUT_OK"
grep -q "^ac_online	$TMP_FIXTURE/psy/AC/online$" <<<"$OUT_OK"
grep -q "^bat_status	$TMP_FIXTURE/psy/BAT1/status$" <<<"$OUT_OK"
grep -q "^has_panafan	1$" <<<"$OUT_OK"
grep -q "^has_root_helper	1$" <<<"$OUT_OK"

# Negative case: missing panafanpwr and missing/unprivileged ctl
OUT_MISS="$(
  HAN_PWR_HWMON_ROOT="$TMP_FIXTURE/hwmon" \
  HAN_PWR_THERMAL_ROOT="$TMP_FIXTURE/thermal" \
  HAN_PWR_RAPL_ROOT="$TMP_FIXTURE/rapl" \
  HAN_PWR_DPTF_LIMITS_ROOT="$TMP_FIXTURE/dptf" \
  HAN_PWR_PSY_ROOT="$TMP_FIXTURE/psy" \
  HAN_PWR_CTL_BIN="$TMP_FIXTURE/bin/missing-ctl" \
  HAN_PWR_PANAFAN_BIN="$TMP_FIXTURE/bin/missing-panafan" \
  bash "$PLUGIN_DIR/discover-power.sh"
)"

grep -q "^has_panafan	0$" <<<"$OUT_MISS"
grep -q "^has_root_helper	0$" <<<"$OUT_MISS"

# Prefer enabled intel-rapl-mmio:0 over disabled intel-rapl:0 (CF-FV1 layout)
echo "0" > "$TMP_FIXTURE/rapl/intel-rapl:0/enabled"
mkdir -p "$TMP_FIXTURE/rapl/intel-rapl-mmio:0"
echo "package-0" > "$TMP_FIXTURE/rapl/intel-rapl-mmio:0/name"
echo "1" > "$TMP_FIXTURE/rapl/intel-rapl-mmio:0/enabled"
echo "15000000" > "$TMP_FIXTURE/rapl/intel-rapl-mmio:0/constraint_0_power_limit_uw"
echo "35000000" > "$TMP_FIXTURE/rapl/intel-rapl-mmio:0/constraint_1_power_limit_uw"
OUT_MMIO="$(
  PATH="$TMP_FIXTURE/bin:$PATH" \
  HAN_PWR_HWMON_ROOT="$TMP_FIXTURE/hwmon" \
  HAN_PWR_THERMAL_ROOT="$TMP_FIXTURE/thermal" \
  HAN_PWR_RAPL_ROOT="$TMP_FIXTURE/rapl" \
  HAN_PWR_DPTF_LIMITS_ROOT="$TMP_FIXTURE/dptf" \
  HAN_PWR_PSY_ROOT="$TMP_FIXTURE/psy" \
  HAN_PWR_CTL_BIN="$TMP_FIXTURE/bin/han-power-ctl" \
  HAN_PWR_PANAFAN_BIN="$TMP_FIXTURE/bin/panafanpwr" \
  bash "$PLUGIN_DIR/discover-power.sh"
)"
grep -q "^rapl_pl1	$TMP_FIXTURE/rapl/intel-rapl-mmio:0/constraint_0_power_limit_uw$" <<<"$OUT_MMIO"
grep -q "^rapl_pl2	$TMP_FIXTURE/rapl/intel-rapl-mmio:0/constraint_1_power_limit_uw$" <<<"$OUT_MMIO"

echo "PASS test_discovery.sh"
