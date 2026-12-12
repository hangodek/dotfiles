#!/bin/bash

shopt -s nullglob

hwmon_root="${OMARCHY_SYSMON_HWMON_ROOT:-/sys/class/hwmon}"
drm_root="${OMARCHY_SYSMON_DRM_ROOT:-/sys/class/drm}"
block_root="${OMARCHY_SYSMON_BLOCK_ROOT:-/sys/class/block}"
cpufreq_root="${OMARCHY_SYSMON_CPUFREQ_ROOT:-/sys/devices/system/cpu/cpufreq}"
psy_root="${OMARCHY_SYSMON_PSY_ROOT:-/sys/class/power_supply}"
zram_root="${OMARCHY_SYSMON_ZRAM_ROOT:-/sys/block/zram0}"

trim_str() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

read_trimmed() {
  local path="$1"
  local raw=""
  [[ -r "$path" ]] || return 1
  IFS= read -r raw <"$path"
  trim_str "$raw"
}

# ---- CPU Package Temperature ----
cpu_temp_path=""
for hwmon in "$hwmon_root"/hwmon*; do
  name="$(read_trimmed "$hwmon/name" 2>/dev/null)" || continue
  [[ "$name" == "coretemp" || "$name" == "k10temp" || "$name" == "zenpower" ]] || continue

  selected=""
  for label_file in "$hwmon"/temp*_label; do
    label="$(read_trimmed "$label_file" 2>/dev/null || true)"
    if [[ "$label" == "Package id 0" || "$label" == "Tctl" || "$label" == "Tdie" ]]; then
      candidate="${label_file%_label}_input"
      [[ -r "$candidate" ]] && selected="$candidate"
      break
    fi
  done

  if [[ -z "$selected" ]]; then
    for candidate in "$hwmon"/temp*_input; do
      [[ -r "$candidate" ]] && selected="$candidate" && break
    done
  fi

  if [[ -n "$selected" ]]; then
    cpu_temp_path="$selected"
    printf 'cpu_temp\t%s\n' "$selected"
    break
  fi
done

# ---- Hardware / Platform Sensors ----
# Collect x86 thermal & power sensors (coretemp cores, NVMe, Wi-Fi, ACPI, BAT/SMC)
# without polling subprocesses. Primary rows stay curated by Model.js.
for hwmon in "$hwmon_root"/hwmon*; do
  name="$(read_trimmed "$hwmon/name" 2>/dev/null)" || continue
  case "$name" in
    coretemp|k10temp|zenpower)
      for input in "$hwmon"/temp*_input; do
        [[ -r "$input" && "$input" != "$cpu_temp_path" ]] || continue
        label="$(read_trimmed "${input%_input}_label" 2>/dev/null || true)"
        if [[ -z "$label" ]]; then
          idx="${input##*temp}"
          label="CPU ${idx%_input}"
        fi
        printf 'platform_sensor\t%s\ttemp\t%s\n' "$input" "$label"
      done
      ;;
    nvme)
      for input in "$hwmon"/temp*_input; do
        [[ -r "$input" ]] || continue
        label="$(read_trimmed "${input%_input}_label" 2>/dev/null || true)"
        if [[ -z "$label" ]]; then
          idx="${input##*temp}"
          label="Sensor ${idx%_input}"
        fi
        printf 'platform_sensor\t%s\ttemp\t%s\n' "$input" "NVMe ${label}"
      done
      ;;
    iwlwifi*)
      for input in "$hwmon"/temp*_input; do
        [[ -r "$input" ]] || continue
        printf 'platform_sensor\t%s\ttemp\tWi-Fi\n' "$input"
        break
      done
      ;;
    acpitz)
      for input in "$hwmon"/temp*_input; do
        [[ -r "$input" ]] || continue
        printf 'platform_sensor\t%s\ttemp\tACPI Zone\n' "$input"
        break
      done
      ;;
    amdgpu)
      # Handled in GPU discovery below unless secondary readings exist.
      ;;
    macsmc_hwmon)
      for input in "$hwmon"/temp*_input; do
        [[ -r "$input" ]] || continue
        label="$(read_trimmed "${input%_input}_label" 2>/dev/null || true)"
        [[ -z "$label" ]] && label="Temperature"
        printf 'platform_sensor\t%s\ttemp\t%s\n' "$input" "$label"
      done
      for input in "$hwmon"/power*_input; do
        [[ -r "$input" ]] || continue
        label="$(read_trimmed "${input%_input}_label" 2>/dev/null || true)"
        [[ -z "$label" ]] && label="Power"
        printf 'platform_sensor\t%s\tpower\t%s\n' "$input" "$label"
      done
      ;;
  esac

  for input in "$hwmon"/fan*_input; do
    [[ -r "$input" ]] || continue
    raw_rpm="$(read_trimmed "$input" 2>/dev/null || true)"
    [[ "$raw_rpm" =~ ^[0-9]+$ ]] || continue
    label="$(read_trimmed "${input%_input}_label" 2>/dev/null || true)"
    idx="${input##*fan}"
    idx="${idx%_input}"
    [[ -z "$label" ]] && label="Fan $idx"
    printf 'fan\t%s\t%s\t%s\n' "$input" "$idx" "$label"
  done
done

# ---- Physical Block Disks ----
for block_path in "$block_root"/*; do
  device="${block_path##*/}"
  [[ -e "$block_path/partition" ]] && continue
  [[ -e "$block_path/device" ]] || continue
  case "$device" in
    loop*|ram*|zram*|fd*|sr*) continue ;;
  esac
  printf 'disk\t%s\n' "$device"
done

# ---- ZRAM ----
if [[ -r "$zram_root/mm_stat" ]]; then
  printf 'zram_mm_stat\t%s\n' "$zram_root/mm_stat"
  [[ -r "$zram_root/disksize" ]] && printf 'zram_disksize\t%s\n' "$zram_root/disksize"
  [[ -r "$zram_root/comp_algorithm" ]] && printf 'zram_algo\t%s\n' "$zram_root/comp_algorithm"
fi

# ---- CPU Frequency & Governor ----
for policy in "$cpufreq_root"/policy*; do
  [[ -d "$policy" ]] || continue
  if [[ -r "$policy/scaling_cur_freq" ]]; then
    printf 'cpufreq_cur\t%s\n' "$policy/scaling_cur_freq"
  fi
done
if [[ -r "$cpufreq_root/policy0/scaling_max_freq" ]]; then
  printf 'cpufreq_max\t%s\n' "$cpufreq_root/policy0/scaling_max_freq"
fi
if [[ -r "$cpufreq_root/policy0/scaling_governor" ]]; then
  printf 'cpufreq_gov\t%s\n' "$cpufreq_root/policy0/scaling_governor"
fi
if [[ -r "$cpufreq_root/policy0/energy_performance_preference" ]]; then
  printf 'cpufreq_epp\t%s\n' "$cpufreq_root/policy0/energy_performance_preference"
fi

# ---- Battery / AC Supply ----
for psy in "$psy_root"/*; do
  [[ -r "$psy/type" ]] || continue
  ptype="$(read_trimmed "$psy/type" 2>/dev/null || true)"
  if [[ "$ptype" == "Battery" && -r "$psy/status" ]]; then
    printf 'bat_status\t%s\n' "$psy/status"
    [[ -r "$psy/capacity" ]] && printf 'bat_capacity\t%s\n' "$psy/capacity"
    [[ -r "$psy/power_now" ]] && printf 'bat_power\t%s\n' "$psy/power_now"
    [[ -r "$psy/voltage_now" ]] && printf 'bat_voltage\t%s\n' "$psy/voltage_now"
    [[ -r "$psy/current_now" ]] && printf 'bat_current\t%s\n' "$psy/current_now"
    break
  fi
done
for psy in "$psy_root"/*; do
  [[ -r "$psy/type" ]] || continue
  ptype="$(read_trimmed "$psy/type" 2>/dev/null || true)"
  if [[ "$ptype" == "Mains" && -r "$psy/online" ]]; then
    printf 'ac_online\t%s\n' "$psy/online"
    break
  fi
done

# ---- GPU Discovery (amdgpu, Intel xe, Intel i915, nouveau) ----
best_rank=-1
best_vram=-1
gpu_driver=""
gpu_busy=""
gpu_idle_ms=""
gpu_freq_act=""
gpu_freq_max=""
gpu_temp=""
gpu_vram_used=""
gpu_vram_total=""

for card in "$drm_root"/card*; do
  name="${card##*/}"
  [[ "$name" =~ ^card[0-9]+$ ]] || continue
  device="$card/device"
  [[ -d "$device" ]] || continue

  drv=""
  if [[ -L "$device/driver" ]]; then
    drv_target="$(readlink "$device/driver" 2>/dev/null || true)"
    drv="${drv_target##*/}"
  fi

  busy=""
  [[ -r "$device/gpu_busy_percent" ]] && busy="$device/gpu_busy_percent"

  idle_ms=""
  for cand_idle in \
    "$device/tile0/gt0/gtidle/idle_residency_ms" \
    "$card/gt/gt0/gtidle/idle_residency_ms"; do
    if [[ -r "$cand_idle" ]]; then
      idle_ms="$cand_idle"
      break
    fi
  done

  freq_act=""
  freq_max=""
  for cand_act in \
    "$device/tile0/gt0/freq0/act_freq" \
    "$device/tile0/gt0/freq0/cur_freq" \
    "$card/gt_act_freq_mhz" \
    "$card/gt_cur_freq_mhz"; do
    if [[ -r "$cand_act" ]]; then
      freq_act="$cand_act"
      break
    fi
  done
  for cand_max in \
    "$device/tile0/gt0/freq0/rp0_freq" \
    "$device/tile0/gt0/freq0/max_freq" \
    "$card/gt_RP0_freq_mhz" \
    "$card/gt_max_freq_mhz"; do
    if [[ -r "$cand_max" ]]; then
      freq_max="$cand_max"
      break
    fi
  done

  temp=""
  for hwmon in "$device"/hwmon/hwmon*; do
    if [[ -r "$hwmon/temp1_input" ]]; then
      temp="$hwmon/temp1_input"
    elif [[ -r "$hwmon/temp2_input" ]]; then
      temp="$hwmon/temp2_input"
    else
      continue
    fi
    break
  done

  [[ -n "$busy" || -n "$idle_ms" || -n "$freq_act" || -n "$temp" ]] || continue

  vram=0
  [[ -r "$device/mem_info_vram_total" ]] && IFS= read -r vram <"$device/mem_info_vram_total"
  [[ "$vram" =~ ^[0-9]+$ ]] || vram=0

  if [[ -n "$busy" ]]; then
    rank=4
  elif [[ -n "$idle_ms" ]]; then
    rank=3
  elif [[ -n "$freq_act" ]]; then
    rank=2
  else
    rank=1
  fi

  if (( rank > best_rank )) || { (( rank == best_rank )) && (( vram > best_vram )); }; then
    best_rank=$rank
    best_vram=$vram
    gpu_driver="$drv"
    gpu_busy="$busy"
    gpu_idle_ms="$idle_ms"
    gpu_freq_act="$freq_act"
    gpu_freq_max="$freq_max"
    gpu_temp="$temp"
    gpu_vram_used=""
    gpu_vram_total=""
    [[ -r "$device/mem_info_vram_used" ]] && gpu_vram_used="$device/mem_info_vram_used"
    [[ -r "$device/mem_info_vram_total" ]] && gpu_vram_total="$device/mem_info_vram_total"
  fi
done

[[ -n "$gpu_driver" ]] && printf 'gpu_driver\t%s\n' "$gpu_driver"
[[ -n "$gpu_busy" ]] && printf 'gpu_busy\t%s\n' "$gpu_busy"
[[ -n "$gpu_idle_ms" ]] && printf 'gpu_idle_ms\t%s\n' "$gpu_idle_ms"
[[ -n "$gpu_freq_act" ]] && printf 'gpu_freq_act\t%s\n' "$gpu_freq_act"
[[ -n "$gpu_freq_max" ]] && printf 'gpu_freq_max\t%s\n' "$gpu_freq_max"
[[ -n "$gpu_temp" ]] && printf 'gpu_temp\t%s\n' "$gpu_temp"
[[ -n "$gpu_vram_used" ]] && printf 'gpu_vram_used\t%s\n' "$gpu_vram_used"
[[ -n "$gpu_vram_total" ]] && printf 'gpu_vram_total\t%s\n' "$gpu_vram_total"
exit 0
