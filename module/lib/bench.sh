#!/system/bin/sh
# droidtune - programmatic diagnostic snapshots, micro-benchmarks & before/after diff
# Pure POSIX sh + awk (safe on Android 5.1-16 mksh 32-bit integers).
# SPDX-License-Identifier: GPL-3.0-or-later

# Read monotonic uptime in seconds (float string, e.g. "1234.56")
_uptime_s() {
  _u=$(rd1 /proc/uptime)
  printf '%s' "${_u%% *}"
  unset _u
}

# Elapsed milliseconds between two /proc/uptime float timestamps (via awk, no 32-bit overflow)
_elapsed_ms() {
  awk -v a="$1" -v b="$2" 'BEGIN { d = (b - a) * 1000; if (d < 0) d = 0; printf "%d", d + 0.5 }'
}

# Convert raw byte string to kB via awk (safe for >2 GB values on 32-bit mksh)
_bytes_to_kb() {
  awk -v v="${1:-0}" 'BEGIN { printf "%d", (v + 0) / 1024 }'
}

# Check if the screen is awake and unlocked so am start -S -W doesn't hang/fail
_screen_unlocked() {
  [ "$DT_TEST" = 1 ] && return 1
  _pw=$(dumpsys power 2>/dev/null | grep -E 'mWakefulness=|Display Power: state=' | head -n 4)
  case "$_pw" in
    *Awake* | *state=ON*) ;;
    *) return 1 ;;
  esac
  _wm=$(dumpsys window 2>/dev/null | grep -E 'mDreamingLockscreen=|isStatusBarKeyguard=|mShowingLockscreen=' | head -n 4)
  case "$_wm" in
    *mDreamingLockscreen=true* | *isStatusBarKeyguard=true* | *mShowingLockscreen=true*)
      return 1
      ;;
  esac
  return 0
}

# Cold launch median of 3 runs via am start -S -W (returns "median_ms status")
_bench_app_launch() {
  _pkg=${1:-com.android.settings}
  _act=${2:-}
  if [ "$DT_TEST" = 1 ]; then
    printf '0 skipped_test'
    return 0
  fi
  if ! command -v am >/dev/null 2>&1; then
    printf '0 skipped_no_am'
    return 0
  fi
  if ! _screen_unlocked; then
    printf '0 skipped_locked'
    return 0
  fi
  if [ -z "$_act" ]; then
    _act=$(cmd package resolve-activity --brief "$_pkg" 2>/dev/null | tail -n 1 | tr -d '\r')
    case "$_act" in
      */*) ;;
      *) _act="com.android.settings/.Settings" ;;
    esac
  fi
  _vals=""
  _i=0
  while [ "$_i" -lt 3 ]; do
    am force-stop "$_pkg" 2>/dev/null || true
    sleep 1
    _out=$(am start -S -W -n "$_act" 2>/dev/null | tr -d '\r')
    _ms=$(printf '%s\n' "$_out" | awk '/TotalTime:/ { print $2; exit }')
    if isnum "$_ms" && [ "$_ms" -gt 0 ]; then
      _vals="$_vals $_ms"
    fi
    _i=$((_i + 1))
  done
  # Return to home screen politely
  am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
  if [ -z "$_vals" ]; then
    printf '0 failed'
    return 0
  fi
  # shellcheck disable=SC2086
  _med=$(printf '%s\n' $_vals | sort -n | awk '{a[NR]=$1} END { if (NR==0) print 0; else print a[int((NR+1)/2)] }')
  printf '%s ok' "$_med"
  unset _pkg _act _vals _i _out _ms _med
}

# Lightweight storage fsync micro-benchmark (writes 2 MB sync to /data/local/tmp)
_bench_io_sync_ms() {
  if [ "$DT_TEST" = 1 ]; then
    printf '0'
    return 0
  fi
  _tf="$DT_ROOT/data/local/tmp/.dt_iobench_$$"
  _t0=$(_uptime_s)
  dd if=/dev/zero of="$_tf" bs=4096 count=512 conv=fsync >/dev/null 2>&1 || true
  _t1=$(_uptime_s)
  rm -f "$_tf" 2>/dev/null || true
  _elapsed_ms "$_t0" "$_t1"
  unset _tf _t0 _t1
}

# Lightweight single-core awk compute micro-benchmark
_bench_cpu_ms() {
  if [ "$DT_TEST" = 1 ]; then
    printf '0'
    return 0
  fi
  _t0=$(_uptime_s)
  awk 'BEGIN { s=0; for (i=1; i<=150000; i++) s += (i % 7) * 3; if (s < 0) print s }' >/dev/null 2>&1
  _t1=$(_uptime_s)
  _elapsed_ms "$_t0" "$_t1"
  unset _t0 _t1
}

# Capture a full programmatic diagnostic & benchmark snapshot as JSON.
# Usage: dt_bench_capture <label> [output_json_path] [--fast]
dt_bench_capture() {
  _label=${1:-snapshot}
  _out=${2:-}
  _fast=0
  for _arg in "$@"; do
    [ "$_arg" = "--fast" ] && _fast=1
  done
  [ "$_out" = "--fast" ] && _out=""

  # Re-sample live memory & sysfs facts
  dt_detect_memory

  _ts=$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo unknown)
  _bid=$(rd1 /proc/sys/kernel/random/boot_id)
  _up=$(_uptime_s)

  _mem_tot=$(_meminfo MemTotal)
  _mem_free=$(_meminfo MemFree)
  _mem_avail=$(_meminfo MemAvailable)
  [ "$_mem_avail" = 0 ] && _mem_avail=$((_mem_free + $(_meminfo Cached)))
  _mem_cached=$(_meminfo Cached)

  # ZRAM compression stats (mm_stat on newer kernels, individual files on legacy)
  _zorig_kb=0
  _zcomp_kb=0
  _zmem_kb=0
  _zratio="0.00"
  if ex /sys/block/zram0/mm_stat; then
    _mm=$(rd1 /sys/block/zram0/mm_stat)
    _zorig_b=$(printf '%s' "$_mm" | awk '{print $1}')
    _zcomp_b=$(printf '%s' "$_mm" | awk '{print $2}')
    _zmem_b=$(printf '%s' "$_mm" | awk '{print $3}')
    _zorig_kb=$(_bytes_to_kb "$_zorig_b")
    _zcomp_kb=$(_bytes_to_kb "$_zcomp_b")
    _zmem_kb=$(_bytes_to_kb "$_zmem_b")
  elif ex /sys/block/zram0/orig_data_size; then
    _zorig_kb=$(_bytes_to_kb "$(rd1 /sys/block/zram0/orig_data_size)")
    _zcomp_kb=$(_bytes_to_kb "$(rd1 /sys/block/zram0/compr_data_size)")
    _zmem_kb=$(_bytes_to_kb "$(rd1 /sys/block/zram0/mem_used_total)")
  fi
  if [ "$_zcomp_kb" -gt 0 ]; then
    _zratio=$(awk -v o="$_zorig_kb" -v c="$_zcomp_kb" 'BEGIN { printf "%.2f", o / c }')
  fi

  # VM & LMK & PSI
  _swapp=$(rd1 /proc/sys/vm/swappiness)
  _pclus=$(rd1 /proc/sys/vm/page-cluster)
  _dbg=$(rd1 /proc/sys/vm/dirty_background_ratio)
  _dr=$(rd1 /proc/sys/vm/dirty_ratio)
  _mf=$(rd1 /sys/module/lowmemorykiller/parameters/minfree)
  _lowram=$(dt_prop ro.config.low_ram)
  _psi_avg10=""
  if ex /proc/pressure/memory; then
    _psi_avg10=$(grep '^some ' "$DT_ROOT/proc/pressure/memory" 2>/dev/null | sed -n 's/.*avg10=\([0-9.]*\).*/\1/p')
  fi

  # Storage primary device
  _blk1=${DT_BLK%% *}
  _sched=""
  _ra=""
  if [ -n "$_blk1" ]; then
    _sched=$(cur "/sys/block/$_blk1/queue/scheduler")
    _ra=$(rd1 "/sys/block/$_blk1/queue/read_ahead_kb")
  fi

  # Max thermal zone temp (normalized to millidegrees C when 2-digit C is returned)
  _max_temp=0
  for _tz in "$DT_ROOT"/sys/class/thermal/thermal_zone*; do
    [ -r "$_tz/temp" ] || continue
    _tv=$(rd1 "${_tz#"$DT_ROOT"}/temp")
    isnum "$_tv" || continue
    # Skip bogus negative/huge sensor readings
    [ "$_tv" -gt 200000 ] && continue
    [ "$_tv" -lt 200 ] && [ "$_tv" -gt 0 ] && _tv=$((_tv * 1000))
    [ "$_tv" -gt "$_max_temp" ] && _max_temp=$_tv
  done

  # Package & process counts
  _en_pkgs=0
  _dis_pkgs=0
  if command -v pm >/dev/null 2>&1; then
    _en_pkgs=$(pm list packages -e 2>/dev/null | wc -l | tr -d ' ')
    _dis_pkgs=$(pm list packages -d 2>/dev/null | wc -l | tr -d ' ')
  fi
  isnum "$_en_pkgs" || _en_pkgs=0
  isnum "$_dis_pkgs" || _dis_pkgs=0
  _procs=$(ps 2>/dev/null | wc -l | tr -d ' ')
  isnum "$_procs" || _procs=0

  # Animation scales
  _anim_w=""
  _anim_t=""
  _anim_a=""
  if command -v settings >/dev/null 2>&1; then
    _anim_w=$(settings get global window_animation_scale 2>/dev/null | tr -d '\r')
    _anim_t=$(settings get global transition_animation_scale 2>/dev/null | tr -d '\r')
    _anim_a=$(settings get global animator_duration_scale 2>/dev/null | tr -d '\r')
  fi

  # Applied journal counters
  _a_ok=0
  _a_same=0
  _a_fail=0
  _a_act=0
  if [ -r "$DT_STATE/applied.tsv" ]; then
    while IFS='	' read -r _ac _ap _av _ag _as; do
      case "$_as" in
        ok | written) _a_ok=$((_a_ok + 1)) ;;
        same) _a_same=$((_a_same + 1)) ;;
        failed) _a_fail=$((_a_fail + 1)) ;;
        action) _a_act=$((_a_act + 1)) ;;
      esac
    done <"$DT_STATE/applied.tsv"
  fi

  # Micro-benchmarks (skip if --fast)
  _io_ms=0
  _cpu_ms=0
  _launch_ms=0
  _launch_st="skipped_fast"
  if [ "$_fast" = 0 ]; then
    _io_ms=$(_bench_io_sync_ms)
    _cpu_ms=$(_bench_cpu_ms)
    _lr=$(_bench_app_launch "com.android.settings")
    _launch_ms=${_lr%% *}
    _launch_st=${_lr#* }
  fi

  _json=$(cat <<EOF
{
  "label": "$(json_esc "$_label")",
  "timestamp": "$(json_esc "$_ts")",
  "boot_id": "$(json_esc "$_bid")",
  "uptime_s": "$(json_esc "$_up")",
  "model": "$(json_esc "$DT_MODEL")",
  "rom": "$(json_esc "$DT_ROM")",
  "profile": "$(json_esc "${PROFILE:-balanced}")",
  "adapted": ${DT_ADAPTED:-0},
  "mem_total_kb": $_mem_tot,
  "mem_available_kb": $_mem_avail,
  "mem_free_kb": $_mem_free,
  "mem_cached_kb": $_mem_cached,
  "swap_total_kb": $DT_SWAP_TOTAL_KB,
  "swap_used_kb": $DT_SWAP_USED_KB,
  "zram_algo": "$(json_esc "$DT_ZRAM_ALGO")",
  "zram_mb": $DT_ZRAM_MB,
  "zram_orig_kb": $_zorig_kb,
  "zram_compr_kb": $_zcomp_kb,
  "zram_mem_used_kb": $_zmem_kb,
  "zram_ratio": "$_zratio",
  "swappiness": "$(json_esc "$_swapp")",
  "page_cluster": "$(json_esc "$_pclus")",
  "dirty_bg_ratio": "$(json_esc "$_dbg")",
  "dirty_ratio": "$(json_esc "$_dr")",
  "minfree": "$(json_esc "$_mf")",
  "low_ram": "$(json_esc "$_lowram")",
  "psi_mem_some_avg10": "$(json_esc "$_psi_avg10")",
  "io_dev": "$(json_esc "$_blk1")",
  "io_scheduler": "$(json_esc "$_sched")",
  "read_ahead_kb": "$(json_esc "$_ra")",
  "max_temp_mc": $_max_temp,
  "enabled_pkgs": $_en_pkgs,
  "disabled_pkgs": $_dis_pkgs,
  "running_procs": $_procs,
  "anim_window": "$(json_esc "$_anim_w")",
  "anim_transition": "$(json_esc "$_anim_t")",
  "anim_animator": "$(json_esc "$_anim_a")",
  "io_sync_ms": $_io_ms,
  "cpu_loop_ms": $_cpu_ms,
  "launch_median_ms": $_launch_ms,
  "launch_status": "$(json_esc "$_launch_st")",
  "applied_ok": $_a_ok,
  "applied_same": $_a_same,
  "applied_fail": $_a_fail,
  "applied_action": $_a_act
}
EOF
)
  if [ -n "$_out" ]; then
    mkdir -p "$(dirname "$_out")" 2>/dev/null || true
    printf '%s\n' "$_json" >"$_out"
  fi
  mkdir -p "$DT_STATE/bench" 2>/dev/null || true
  printf '%s\n' "$_json" >"$DT_STATE/bench/${_label}.json"
  printf '%s\n' "$_json"

  unset _label _out _fast _ts _bid _up _mem_tot _mem_free _mem_avail _mem_cached \
    _zorig_kb _zcomp_kb _zmem_kb _zratio _mm _zorig_b _zcomp_b _zmem_b \
    _swapp _pclus _dbg _dr _mf _lowram _psi_avg10 _blk1 _sched _ra _max_temp _tz _tv \
    _en_pkgs _dis_pkgs _procs _anim_w _anim_t _anim_a _a_ok _a_same _a_fail _a_act \
    _io_ms _cpu_ms _launch_ms _launch_st _lr _json
}

# Extract a flat JSON field value from a benchmark snapshot file (POSIX sh + sed)
_jget() {
  sed -n 's/^[[:space:]]*"'"$2"'"[[:space:]]*:[[:space:]]*"\?\([^",}]*\)"\?,\?[[:space:]]*$/\1/p' "$1" | head -n 1
}

# Compare two benchmark snapshots and print either a Markdown table or JSON diff.
# Usage: dt_bench_diff <before.json> <after.json> [--json|--markdown]
dt_bench_diff() {
  _bf=$1
  _af=$2
  _fmt=${3:---markdown}
  [ -r "$_bf" ] || dt_die "before snapshot not found: $_bf"
  [ -r "$_af" ] || dt_die "after snapshot not found: $_af"

  _b_avail=$(_jget "$_bf" mem_available_kb)
  _a_avail=$(_jget "$_af" mem_available_kb)
  _d_avail_mb=$(awk -v b="$_b_avail" -v a="$_a_avail" 'BEGIN { printf "%+.1f", (a - b) / 1024 }')
  _b_avail_mb=$(awk -v v="$_b_avail" 'BEGIN { printf "%.1f", v / 1024 }')
  _a_avail_mb=$(awk -v v="$_a_avail" 'BEGIN { printf "%.1f", v / 1024 }')

  _b_swap=$(_jget "$_bf" swap_used_kb)
  _a_swap=$(_jget "$_af" swap_used_kb)
  _b_swap_mb=$(awk -v v="$_b_swap" 'BEGIN { printf "%.1f", v / 1024 }')
  _a_swap_mb=$(awk -v v="$_a_swap" 'BEGIN { printf "%.1f", v / 1024 }')
  _d_swap_mb=$(awk -v b="$_b_swap" -v a="$_a_swap" 'BEGIN { printf "%+.1f", (a - b) / 1024 }')

  _b_zalgo=$(_jget "$_bf" zram_algo)
  _a_zalgo=$(_jget "$_af" zram_algo)
  _b_zmb=$(_jget "$_bf" zram_mb)
  _a_zmb=$(_jget "$_af" zram_mb)
  _b_zrat=$(_jget "$_bf" zram_ratio)
  _a_zrat=$(_jget "$_af" zram_ratio)

  _b_swp=$(_jget "$_bf" swappiness)
  _a_swp=$(_jget "$_af" swappiness)
  _b_pc=$(_jget "$_bf" page_cluster)
  _a_pc=$(_jget "$_af" page_cluster)
  _b_dbg=$(_jget "$_bf" dirty_bg_ratio)
  _a_dbg=$(_jget "$_af" dirty_bg_ratio)
  _b_dr=$(_jget "$_bf" dirty_ratio)
  _a_dr=$(_jget "$_af" dirty_ratio)
  _b_sched=$(_jget "$_bf" io_scheduler)
  _a_sched=$(_jget "$_af" io_scheduler)
  _b_ra=$(_jget "$_bf" read_ahead_kb)
  _a_ra=$(_jget "$_af" read_ahead_kb)
  _b_lr=$(_jget "$_bf" low_ram)
  _a_lr=$(_jget "$_af" low_ram)
  _b_aw=$(_jget "$_bf" anim_window)
  _a_aw=$(_jget "$_af" anim_window)

  _b_en=$(_jget "$_bf" enabled_pkgs)
  _a_en=$(_jget "$_af" enabled_pkgs)
  _d_en=$((_a_en - _b_en))

  _b_pr=$(_jget "$_bf" running_procs)
  _a_pr=$(_jget "$_af" running_procs)
  _d_pr=$((_a_pr - _b_pr))

  _b_io=$(_jget "$_bf" io_sync_ms)
  _a_io=$(_jget "$_af" io_sync_ms)
  _d_io=$((_a_io - _b_io))

  _b_cpu=$(_jget "$_bf" cpu_loop_ms)
  _a_cpu=$(_jget "$_af" cpu_loop_ms)
  _d_cpu=$((_a_cpu - _b_cpu))

  _b_lm=$(_jget "$_bf" launch_median_ms)
  _a_lm=$(_jget "$_af" launch_median_ms)
  _b_ls=$(_jget "$_bf" launch_status)
  _a_ls=$(_jget "$_af" launch_status)
  _d_lm=$((_a_lm - _b_lm))

  _b_tc=$(awk -v v="$(_jget "$_bf" max_temp_mc)" 'BEGIN { printf "%.1f", v / 1000 }')
  _a_tc=$(awk -v v="$(_jget "$_af" max_temp_mc)" 'BEGIN { printf "%.1f", v / 1000 }')

  _a_ok=$(_jget "$_af" applied_ok)
  _a_same=$(_jget "$_af" applied_same)
  _a_fail=$(_jget "$_af" applied_fail)
  _adapted=$(_jget "$_af" adapted)

  if [ "$_fmt" = "--json" ]; then
    cat <<EOF
{
  "model": "$(json_esc "$(_jget "$_af" model)")",
  "rom": "$(json_esc "$(_jget "$_af" rom)")",
  "profile": "$(json_esc "$(_jget "$_af" profile)")",
  "adapted": ${_adapted:-0},
  "before_timestamp": "$(json_esc "$(_jget "$_bf" timestamp)")",
  "after_timestamp": "$(json_esc "$(_jget "$_af" timestamp)")",
  "deltas": {
    "mem_available_mb": {"before": $_b_avail_mb, "after": $_a_avail_mb, "delta": "$_d_avail_mb"},
    "swap_used_mb": {"before": $_b_swap_mb, "after": $_a_swap_mb, "delta": "$_d_swap_mb"},
    "zram": {"before": "${_b_zalgo}/${_b_zmb}M", "after": "${_a_zalgo}/${_a_zmb}M"},
    "zram_ratio": {"before": "$_b_zrat", "after": "$_a_zrat"},
    "swappiness": {"before": "$_b_swp", "after": "$_a_swp"},
    "page_cluster": {"before": "$_b_pc", "after": "$_a_pc"},
    "dirty_ratios": {"before": "${_b_dbg}/${_b_dr}", "after": "${_a_dbg}/${_a_dr}"},
    "io_scheduler": {"before": "$_b_sched", "after": "$_a_sched"},
    "read_ahead_kb": {"before": "$_b_ra", "after": "$_a_ra"},
    "low_ram": {"before": "$_b_lr", "after": "$_a_lr"},
    "anim_scale": {"before": "$_b_aw", "after": "$_a_aw"},
    "enabled_pkgs": {"before": $_b_en, "after": $_a_en, "delta": $_d_en},
    "running_procs": {"before": $_b_pr, "after": $_a_pr, "delta": $_d_pr},
    "io_sync_ms": {"before": $_b_io, "after": $_a_io, "delta": $_d_io},
    "cpu_loop_ms": {"before": $_b_cpu, "after": $_a_cpu, "delta": $_d_cpu},
    "launch_median_ms": {"before": $_b_lm, "after": $_a_lm, "delta": $_d_lm, "before_status": "$_b_ls", "after_status": "$_a_ls"},
    "max_temp_c": {"before": $_b_tc, "after": $_a_tc}
  },
  "verification": {
    "applied_ok": ${_a_ok:-0},
    "applied_same": ${_a_same:-0},
    "applied_fail": ${_a_fail:-0}
  }
}
EOF
  else
    cat <<EOF
# DroidTune Before vs. After Diagnostic Report

- **Device:** $(_jget "$_af" model) (\`$(_jget "$_af" rom)\`)
- **Profile:** $(_jget "$_af" profile) | **Device Adaptation Active:** ${_adapted:-0}
- **Before:** $(_jget "$_bf" timestamp) -> **After:** $(_jget "$_af" timestamp)
- **Applied Nodes:** ok=${_a_ok:-0}, already-optimal=${_a_same:-0}, failed=${_a_fail:-0}

| Metric | Before | After | Delta |
|---|---:|---:|---:|
| MemAvailable (MB) | $_b_avail_mb | $_a_avail_mb | $_d_avail_mb MB |
| Swap Used (MB) | $_b_swap_mb | $_a_swap_mb | $_d_swap_mb MB |
| ZRAM Config | ${_b_zalgo}/${_b_zmb}M | ${_a_zalgo}/${_a_zmb}M | ratio ${_b_zrat}x -> ${_a_zrat}x |
| VM swappiness / page-cluster | ${_b_swp} / ${_b_pc} | ${_a_swp} / ${_a_pc} | - |
| VM dirty bg/ratio | ${_b_dbg}/${_b_dr} | ${_a_dbg}/${_a_dr} | - |
| I/O Scheduler / Read-ahead | ${_b_sched} / ${_b_ra} KB | ${_a_sched} / ${_a_ra} KB | - |
| Low-RAM Prop | ${_b_lr:-unset} | ${_a_lr:-unset} | - |
| Animation Scale | ${_b_aw:-unset} | ${_a_aw:-unset} | - |
| Enabled Packages | $_b_en | $_a_en | $_d_en |
| Running Processes | $_b_pr | $_a_pr | $_d_pr |
| Storage Sync Latency (ms) | $_b_io | $_a_io | $_d_io ms |
| CPU Compute Micro-bench (ms) | $_b_cpu | $_a_cpu | $_d_cpu ms |
| Settings Cold Launch (ms) | $_b_lm ($_b_ls) | $_a_lm ($_a_ls) | $_d_lm ms |
| Peak Thermal Zone (C) | $_b_tc C | $_a_tc C | safe (untouched) |
EOF
  fi
}
