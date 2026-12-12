#!/bin/bash
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_FIXTURE="$(mktemp -d)"
trap 'rm -rf "$TMP_FIXTURE"' EXIT

# Build synthetic sysfs fixture covering x86 hwmon, empty acpi_fan, xe GPU, battery, zram, cpufreq
mkdir -p "$TMP_FIXTURE/hwmon/hwmon0" "$TMP_FIXTURE/hwmon/hwmon1" "$TMP_FIXTURE/hwmon/hwmon2"
echo "coretemp" > "$TMP_FIXTURE/hwmon/hwmon0/name"
echo "Package id 0" > "$TMP_FIXTURE/hwmon/hwmon0/temp1_label"
echo "47000" > "$TMP_FIXTURE/hwmon/hwmon0/temp1_input"
echo "Core 0" > "$TMP_FIXTURE/hwmon/hwmon0/temp2_label"
echo "45000" > "$TMP_FIXTURE/hwmon/hwmon0/temp2_input"

echo "acpi_fan" > "$TMP_FIXTURE/hwmon/hwmon1/name"
: > "$TMP_FIXTURE/hwmon/hwmon1/fan1_input" # empty stub should be ignored

echo "nvme" > "$TMP_FIXTURE/hwmon/hwmon2/name"
echo "Composite" > "$TMP_FIXTURE/hwmon/hwmon2/temp1_label"
echo "42850" > "$TMP_FIXTURE/hwmon/hwmon2/temp1_input"

# Synthetic Intel xe card0 + driver symlink
mkdir -p "$TMP_FIXTURE/drivers/xe"
mkdir -p "$TMP_FIXTURE/drm/card0/device/tile0/gt0/gtidle"
mkdir -p "$TMP_FIXTURE/drm/card0/device/tile0/gt0/freq0"
ln -s "$TMP_FIXTURE/drivers/xe" "$TMP_FIXTURE/drm/card0/device/driver"
echo "123456" > "$TMP_FIXTURE/drm/card0/device/tile0/gt0/gtidle/idle_residency_ms"
echo "300" > "$TMP_FIXTURE/drm/card0/device/tile0/gt0/freq0/act_freq"
echo "1300" > "$TMP_FIXTURE/drm/card0/device/tile0/gt0/freq0/rp0_freq"

# Synthetic Battery / AC
mkdir -p "$TMP_FIXTURE/psy/BAT1" "$TMP_FIXTURE/psy/AC"
echo "Battery" > "$TMP_FIXTURE/psy/BAT1/type"
echo "Discharging" > "$TMP_FIXTURE/psy/BAT1/status"
echo "84" > "$TMP_FIXTURE/psy/BAT1/capacity"
echo "7500000" > "$TMP_FIXTURE/psy/BAT1/power_now"
echo "Mains" > "$TMP_FIXTURE/psy/AC/type"
echo "0" > "$TMP_FIXTURE/psy/AC/online"

# Synthetic zram & cpufreq
mkdir -p "$TMP_FIXTURE/zram" "$TMP_FIXTURE/cpufreq/policy0" "$TMP_FIXTURE/block/nvme0n1/device" "$TMP_FIXTURE/block/zram0/device"
echo "4096 80 12288 0 12288 0 0 0 0" > "$TMP_FIXTURE/zram/mm_stat"
echo "8194621440" > "$TMP_FIXTURE/zram/disksize"
echo "2600000" > "$TMP_FIXTURE/cpufreq/policy0/scaling_cur_freq"
echo "4400000" > "$TMP_FIXTURE/cpufreq/policy0/scaling_max_freq"
echo "powersave" > "$TMP_FIXTURE/cpufreq/policy0/scaling_governor"
echo "performance" > "$TMP_FIXTURE/cpufreq/policy0/energy_performance_preference"

OUT="$(
  OMARCHY_SYSMON_HWMON_ROOT="$TMP_FIXTURE/hwmon" \
  OMARCHY_SYSMON_DRM_ROOT="$TMP_FIXTURE/drm" \
  OMARCHY_SYSMON_PSY_ROOT="$TMP_FIXTURE/psy" \
  OMARCHY_SYSMON_ZRAM_ROOT="$TMP_FIXTURE/zram" \
  OMARCHY_SYSMON_CPUFREQ_ROOT="$TMP_FIXTURE/cpufreq" \
  OMARCHY_SYSMON_BLOCK_ROOT="$TMP_FIXTURE/block" \
  bash "$PLUGIN_DIR/discover-sensors.sh"
)"

grep -q '^cpu_temp	.*/hwmon0/temp1_input$' <<<"$OUT"
grep -q '^platform_sensor	.*/hwmon0/temp2_input	temp	Core 0$' <<<"$OUT"
grep -q '^platform_sensor	.*/hwmon2/temp1_input	temp	NVMe Composite$' <<<"$OUT"
! grep -q '^fan	' <<<"$OUT"
grep -q '^gpu_driver	xe$' <<<"$OUT"
grep -q '^gpu_idle_ms	.*/idle_residency_ms$' <<<"$OUT"
grep -q '^gpu_freq_act	.*/act_freq$' <<<"$OUT"
grep -q '^gpu_freq_max	.*/rp0_freq$' <<<"$OUT"
grep -q '^bat_power	.*/BAT1/power_now$' <<<"$OUT"
grep -q '^ac_online	.*/AC/online$' <<<"$OUT"
grep -q '^zram_mm_stat	.*/mm_stat$' <<<"$OUT"
grep -q '^cpufreq_cur	.*/policy0/scaling_cur_freq$' <<<"$OUT"
grep -q '^disk	nvme0n1$' <<<"$OUT"
! grep -q '^disk	zram0$' <<<"$OUT"

# Check top-procs.sh emits up to 3 valid TSV rows without PID <= 1
PROCS="$(bash "$PLUGIN_DIR/top-procs.sh" cpu 3)"
[[ -n "$PROCS" ]]
while IFS=$'\t' read -r pid cpu mem rss comm; do
  [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 ))
  [[ -n "$comm" ]]
done <<<"$PROCS"

echo "han.system-monitor discovery & proc tests passed!"
