#!/usr/bin/env bash
set -u

shopt -s nullglob

hwmon_root="${HAN_PWR_HWMON_ROOT-/sys/class/hwmon}"
thermal_root="${HAN_PWR_THERMAL_ROOT-/sys/class/thermal}"
rapl_root="${HAN_PWR_RAPL_ROOT-/sys/class/powercap}"
dptf_limits_root="${HAN_PWR_DPTF_LIMITS_ROOT-/sys/bus/pci/devices/0000:00:04.0/power_limits}"
psy_root="${HAN_PWR_PSY_ROOT-/sys/class/power_supply}"
ctl_bin="${HAN_PWR_CTL_BIN-/usr/local/bin/han-power-ctl}"
panafan_bin="${HAN_PWR_PANAFAN_BIN-panafanpwr}"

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

emit_kv() {
  local key="$1" val="$2"
  [[ -n "$val" ]] || return 0
  val="${val//$'\n'/ }"
  val="${val//$'\r'/ }"
  val="${val//$'\t'/ }"
  printf '%s\t%s\n' "$key" "$val"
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
    break
  fi
done

if [[ -z "$cpu_temp_path" ]]; then
  for zone in "$thermal_root"/thermal_zone*; do
    ztype="$(read_trimmed "$zone/type" 2>/dev/null || true)"
    if [[ "$ztype" == "x86_pkg_temp" || "$ztype" == "TCPU" || "$ztype" == "acpitz" ]] && [[ -r "$zone/temp" ]]; then
      cpu_temp_path="$zone/temp"
      break
    fi
  done
fi
emit_kv "cpu_temp" "$cpu_temp_path"

# ---- Cooling Device (prefer Panasonic TFN1 / multi-step fan device) ----
cooling_dir=""
for cd in "$thermal_root"/cooling_device*; do
  ctype="$(read_trimmed "$cd/type" 2>/dev/null || true)"
  if [[ "$ctype" == "TFN1" ]] && [[ -r "$cd/cur_state" ]]; then
    cooling_dir="$cd"
    break
  fi
done
if [[ -z "$cooling_dir" ]]; then
  for cd in "$thermal_root"/cooling_device*; do
    ctype="$(read_trimmed "$cd/type" 2>/dev/null || true)"
    if [[ "$ctype" == TFN* ]] && [[ -r "$cd/cur_state" ]]; then
      cooling_dir="$cd"
      break
    fi
  done
fi
if [[ -z "$cooling_dir" && -r "$thermal_root/cooling_device0/cur_state" ]]; then
  cooling_dir="$thermal_root/cooling_device0"
fi
if [[ -n "$cooling_dir" ]]; then
  [[ -r "$cooling_dir/cur_state" ]] && emit_kv "cooling_cur" "$cooling_dir/cur_state"
  [[ -r "$cooling_dir/max_state" ]] && emit_kv "cooling_max" "$cooling_dir/max_state"
fi

# ---- Secondary Panasonic Cooling Device (e.g. TFN2 on dual-fan units) ----
cooling_aux_dir=""
for cd in "$thermal_root"/cooling_device*; do
  [[ "$cd" == "$cooling_dir" ]] && continue
  ctype="$(read_trimmed "$cd/type" 2>/dev/null || true)"
  if [[ "$ctype" == TFN* && "$ctype" != "TFN1" ]] && [[ -r "$cd/cur_state" ]]; then
    cooling_aux_dir="$cd"
    break
  fi
done
if [[ -n "$cooling_aux_dir" ]]; then
  [[ -r "$cooling_aux_dir/cur_state" ]] && emit_kv "cooling_aux_cur" "$cooling_aux_dir/cur_state"
  [[ -r "$cooling_aux_dir/max_state" ]] && emit_kv "cooling_aux_max" "$cooling_aux_dir/max_state"
fi

# ---- RAPL Package Power Limits ----
rapl_pkg=""
for cand in "$rapl_root"/intel-rapl-mmio:0 "$rapl_root"/intel-rapl:0 "$rapl_root"/intel-rapl*; do
  [[ -d "$cand" ]] || continue
  pname="$(read_trimmed "$cand/name" 2>/dev/null || true)"
  penabled="$(read_trimmed "$cand/enabled" 2>/dev/null || true)"
  if [[ "$pname" == "package-0" && "$penabled" == "1" ]]; then
    rapl_pkg="$cand"
    break
  fi
done
if [[ -z "$rapl_pkg" ]]; then
  for cand in "$rapl_root"/intel-rapl-mmio:0 "$rapl_root"/intel-rapl:0 "$rapl_root"/intel-rapl*; do
    [[ -d "$cand" ]] || continue
    pname="$(read_trimmed "$cand/name" 2>/dev/null || true)"
    if [[ "$pname" == "package-0" ]]; then
      rapl_pkg="$cand"
      break
    fi
  done
fi

if [[ -n "$rapl_pkg" ]]; then
  pl1_path=""
  pl2_path=""
  for cname_file in "$rapl_pkg"/constraint_*_name; do
    cname="$(read_trimmed "$cname_file" 2>/dev/null || true)"
    cbase="${cname_file%_name}"
    if [[ "$cname" == "long_term" && -r "${cbase}_power_limit_uw" ]]; then
      pl1_path="${cbase}_power_limit_uw"
    elif [[ "$cname" == "short_term" && -r "${cbase}_power_limit_uw" ]]; then
      pl2_path="${cbase}_power_limit_uw"
    fi
  done
  [[ -z "$pl1_path" && -r "$rapl_pkg/constraint_0_power_limit_uw" ]] && pl1_path="$rapl_pkg/constraint_0_power_limit_uw"
  [[ -z "$pl2_path" && -r "$rapl_pkg/constraint_1_power_limit_uw" ]] && pl2_path="$rapl_pkg/constraint_1_power_limit_uw"
  emit_kv "rapl_pl1" "$pl1_path"
  emit_kv "rapl_pl2" "$pl2_path"
fi

# ---- DPTF / PCI 0000:00:04.0 Power Limit Bounds ----
[[ -r "$dptf_limits_root/power_limit_0_min_uw" ]] && emit_kv "dptf_pl1_min" "$dptf_limits_root/power_limit_0_min_uw"
[[ -r "$dptf_limits_root/power_limit_0_max_uw" ]] && emit_kv "dptf_pl1_max" "$dptf_limits_root/power_limit_0_max_uw"
[[ -r "$dptf_limits_root/power_limit_1_min_uw" ]] && emit_kv "dptf_pl2_min" "$dptf_limits_root/power_limit_1_min_uw"
[[ -r "$dptf_limits_root/power_limit_1_max_uw" ]] && emit_kv "dptf_pl2_max" "$dptf_limits_root/power_limit_1_max_uw"

# ---- Power Supply ----
for psy in "$psy_root"/*; do
  ptype="$(read_trimmed "$psy/type" 2>/dev/null || true)"
  if [[ "$ptype" == "Mains" && -r "$psy/online" ]]; then
    emit_kv "ac_online" "$psy/online"
    break
  fi
done
for psy in "$psy_root"/*; do
  ptype="$(read_trimmed "$psy/type" 2>/dev/null || true)"
  if [[ "$ptype" == "Battery" && -r "$psy/status" ]]; then
    emit_kv "bat_status" "$psy/status"
    break
  fi
done

# ---- CLI Capabilities ----
has_panafan=0
if [[ -n "$panafan_bin" ]]; then
  if [[ "$panafan_bin" == */* ]]; then
    [[ -x "$panafan_bin" ]] && has_panafan=1
  elif command -v "$panafan_bin" >/dev/null 2>&1; then
    has_panafan=1
  fi
fi
emit_kv "has_panafan" "$has_panafan"

has_root_helper=0
if [[ -n "$ctl_bin" && -x "$ctl_bin" ]] && sudo -n "$ctl_bin" probe >/dev/null 2>&1; then
  has_root_helper=1
fi
emit_kv "has_root_helper" "$has_root_helper"

exit 0
