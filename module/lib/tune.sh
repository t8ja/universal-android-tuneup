#!/system/bin/sh
# droidtune - adaptive kernel, VM, ZRAM, LMK, I/O, CPU, scheduler & prop tuning
# Every write goes through want()/act():
#   * absent sysfs/proc nodes are skipped silently
#   * Power HAL owned nodes are never touched
#   * thermal/voltage/system paths are blocked by dt_path_forbidden()
#   * original values are journaled once per boot for instant live rollback
# SPDX-License-Identifier: GPL-3.0-or-later

# --------------------------------------------------------- early properties ---
# Runs in post-fs-data.sh (must be fast, non-blocking) or live via resetprop.
dt_props_postfs() {
  [ "${TUNE_PROPS:-1}" = 0 ] && return 0
  [ -n "${DT_RESETPROP:-}" ] || return 0

  # 1. low_ram flag on 1 GB devices (Android <= 10; Go/low_ram cuts SystemUI/launcher RAM dramatically)
  _want_lowram=""
  case "${LOW_RAM:-auto}" in
    true | 1) _want_lowram=true ;;
    false | 0) _want_lowram=false ;;
    auto)
      if [ "$DT_MEM_MB" -gt 0 ] && [ "$DT_MEM_MB" -le 1300 ] && [ "$DT_SDK" -gt 0 ] && [ "$DT_SDK" -le 29 ]; then
        _want_lowram=true
      fi
      ;;
  esac
  if [ -n "$_want_lowram" ] && [ "$(dt_prop ro.config.low_ram)" != "$_want_lowram" ]; then
    if act props "resetprop ro.config.low_ram $_want_lowram"; then
      "$DT_RESETPROP" ro.config.low_ram "$_want_lowram" 2>/dev/null || true
    fi
  fi

  # 2. Enable PSI-based LMKD if the kernel supports PSI and ROM left it disabled
  if [ "$DT_PSI" = 1 ] && [ "$DT_SDK" -ge 28 ] && [ "$(dt_prop ro.lmk.use_psi)" = false ]; then
    if act props "resetprop ro.lmk.use_psi true"; then
      "$DT_RESETPROP" ro.lmk.use_psi true 2>/dev/null || true
      setprop lmkd.reinit 1 2>/dev/null || true
    fi
  fi

  # 3. Trim persistent logd ring buffer on low-RAM devices (<=2 GB)
  _want_logd=""
  case "${LOGD_SIZE:-auto}" in
    off | 0) ;;
    auto) [ "$DT_RAM_GB" -le 2 ] && _want_logd=64K ;;
    *) _want_logd=$LOGD_SIZE ;;
  esac
  if [ -n "$_want_logd" ] && [ "$(dt_prop persist.logd.size)" != "$_want_logd" ]; then
    if act props "resetprop persist.logd.size $_want_logd"; then
      "$DT_RESETPROP" persist.logd.size "$_want_logd" 2>/dev/null || true
    fi
  fi

  unset _want_lowram _want_logd
}

# ----------------------------------------------------------------------- VM ---
dt_tune_vm() {
  [ "${TUNE_VM:-1}" = 0 ] && return 0

  # Eliminate 8-page swap readahead stalls when swap/ZRAM is active
  if [ "$DT_ZRAM_ACTIVE" = 1 ] || [ "$DT_SWAP_TOTAL_KB" -gt 0 ] || [ "$DT_ZRAM" = 1 ]; then
    want vm /proc/sys/vm/page-cluster 0 "avoid 8-page swap readahead stalls"
  fi

  # Swappiness: prefer active ZRAM compression, never lower a higher ROM value (e.g. Exynos SSWAP 160)
  _cur_sw=$(cur /proc/sys/vm/swappiness)
  _want_sw=""
  case "${SWAPPINESS:-auto}" in
    off) ;;
    auto)
      if [ "$DT_ZRAM_ACTIVE" = 1 ] || [ "$DT_ZRAM" = 1 ]; then
        if isnum "$_cur_sw" && [ "$_cur_sw" -lt 100 ]; then
          _want_sw=100
        fi
      fi
      ;;
    *)
      isnum "$SWAPPINESS" && _want_sw=$SWAPPINESS
      ;;
  esac
  [ -n "$_want_sw" ] && want vm /proc/sys/vm/swappiness "$_want_sw" "balance ZRAM vs page cache"

  # VFS cache pressure (only override when explicitly configured)
  if [ "${VFS_CACHE_PRESSURE:-auto}" != auto ] && isnum "$VFS_CACHE_PRESSURE"; then
    want vm /proc/sys/vm/vfs_cache_pressure "$VFS_CACHE_PRESSURE" "configured vfs_cache_pressure"
  fi

  # Dirty writeback caps: prevent eMMC/dm-crypt flush freezes on <=2 GB RAM (lower-only in auto mode)
  _want_dbg=""
  _want_dr=""
  case "${DIRTY_BG_RATIO:-auto}" in
    off) ;;
    auto)
      if [ "$DT_RAM_GB" -le 2 ]; then
        _cur_dbg=$(cur /proc/sys/vm/dirty_background_ratio)
        if isnum "$_cur_dbg" && [ "$_cur_dbg" -gt 5 ]; then
          _want_dbg=5
        fi
      fi
      ;;
    *) isnum "$DIRTY_BG_RATIO" && _want_dbg=$DIRTY_BG_RATIO ;;
  esac
  case "${DIRTY_RATIO:-auto}" in
    off) ;;
    auto)
      if [ "$DT_RAM_GB" -le 2 ]; then
        _cur_dr=$(cur /proc/sys/vm/dirty_ratio)
        if isnum "$_cur_dr" && [ "$_cur_dr" -gt 10 ]; then
          _want_dr=10
        fi
      fi
      ;;
    *) isnum "$DIRTY_RATIO" && _want_dr=$DIRTY_RATIO ;;
  esac
  [ -n "$_want_dbg" ] && want vm /proc/sys/vm/dirty_background_ratio "$_want_dbg" "reduce flush stalls"
  [ -n "$_want_dr" ] && want vm /proc/sys/vm/dirty_ratio "$_want_dr" "cap dirty writeback spikes"

  # Multi-gen LRU (MGLRU) on modern kernels if present and disabled
  if [ "$PROFILE" != safe ] && ex /sys/kernel/mm/lru_gen/enabled; then
    _mglru=$(cur /sys/kernel/mm/lru_gen/enabled)
    case "$_mglru" in
      0 | 0x0000 | n | N)
        want vm /sys/kernel/mm/lru_gen/enabled y "enable MGLRU page reclaim"
        ;;
    esac
  fi

  unset _cur_sw _want_sw _want_dbg _want_dr _cur_dbg _cur_dr _mglru
}

# --------------------------------------------------------------------- ZRAM ---
dt_tune_zram() {
  [ "${TUNE_ZRAM:-1}" = 0 ] && return 0
  [ "$DT_ZRAM" = 1 ] || return 0
  [ "$PROFILE" = safe ] && return 0

  # Never reconfigure if a writeback backing_dev is attached (modern Pixel/Samsung/GKI)
  case "$DT_ZRAM_BACKING" in
    none | "") ;;
    *)
      [ "$DT_MODE" = plan ] && _plan_print skip zram /sys/block/zram0 "$DT_ZRAM_ALGO/${DT_ZRAM_MB}M" "-" "backing_dev=$DT_ZRAM_BACKING active"
      return 0
      ;;
  esac

  # Desired compression algorithm
  _want_algo=$DT_ZRAM_ALGO
  case "${ZRAM_ALGO:-auto}" in
    off) ;;
    auto)
      case "$DT_ZRAM_ALGO" in
        lzo | lzo-rle | "")
          inlist lz4 "$DT_ZRAM_ALGOS" && _want_algo=lz4
          ;;
      esac
      ;;
    *)
      inlist "$ZRAM_ALGO" "$DT_ZRAM_ALGOS" && _want_algo=$ZRAM_ALGO
      ;;
  esac

  # Desired ZRAM size in MB (safe 32-bit MB math)
  _want_mb=$DT_ZRAM_MB
  case "${ZRAM_SIZE_MB:-auto}" in
    off) ;;
    auto)
      if [ "$DT_ZRAM_ACTIVE" = 0 ] && [ "$DT_RAM_GB" -le 4 ] && [ "$DT_MEM_MB" -gt 0 ]; then
        _want_mb=$((DT_MEM_MB / 2))
      elif [ "$DT_ZRAM_ACTIVE" = 1 ] && [ "$DT_RAM_GB" -le 3 ] && [ "$DT_MEM_MB" -gt 0 ]; then
        _qtr=$((DT_MEM_MB / 4))
        [ "$DT_ZRAM_MB" -lt "$_qtr" ] && _want_mb=$((DT_MEM_MB / 2))
      fi
      ;;
    *)
      isnum "$ZRAM_SIZE_MB" && _want_mb=$ZRAM_SIZE_MB
      ;;
  esac
  # Clamp auto size to sensible bounds
  [ "$_want_mb" -gt 0 ] && [ "$_want_mb" -lt 256 ] && _want_mb=256

  _need=0
  [ -n "$_want_algo" ] && [ "$_want_algo" != "$DT_ZRAM_ALGO" ] && _need=1
  [ "$_want_mb" -gt 0 ] && [ "$_want_mb" != "$DT_ZRAM_MB" ] && _need=1
  [ "$DT_ZRAM_ACTIVE" = 0 ] && [ "$_want_mb" -gt 0 ] && _need=1

  [ "$_need" = 0 ] && {
    unset _want_algo _want_mb _qtr _need
    return 0
  }

  # Safety headroom check before swapoff: MemAvailable must exceed SwapUsed + 128 MB
  _need_kb=$((DT_ZRAM_USED_KB + 131072))
  if [ "$DT_ZRAM_ACTIVE" = 1 ] && [ "$DT_MEMAVAIL_KB" -lt "$_need_kb" ]; then
    dt_warn "zram: skipping live reconfigure (MemAvailable=${DT_MEMAVAIL_KB}kB < SwapUsed+128MB=${_need_kb}kB)"
    unset _want_algo _want_mb _qtr _need _need_kb
    return 0
  fi

  _zdev=/dev/block/zram0
  [ -e "$DT_ROOT$_zdev" ] || _zdev=/dev/zram0
  if act zram "reconfigure zram0: ${DT_ZRAM_ALGO:-none}/${DT_ZRAM_MB}M -> ${_want_algo:-default}/${_want_mb}M"; then
    if [ "$DT_ZRAM_ACTIVE" = 1 ]; then
      if ! swapoff "$_zdev" 2>/dev/null; then
        dt_warn "zram: swapoff $_zdev failed; keeping current zram config"
        unset _want_algo _want_mb _qtr _need _need_kb _zdev
        return 1
      fi
    fi
    printf '1\n' >"$DT_ROOT/sys/block/zram0/reset" 2>/dev/null || true
    if [ -n "$_want_algo" ] && ex /sys/block/zram0/comp_algorithm; then
      printf '%s\n' "$_want_algo" >"$DT_ROOT/sys/block/zram0/comp_algorithm" 2>/dev/null || true
    fi
    if [ "$_want_mb" -gt 0 ]; then
      # Write "${MB}M" to avoid 32-bit byte overflow in mksh
      printf '%sM\n' "$_want_mb" >"$DT_ROOT/sys/block/zram0/disksize" 2>/dev/null || {
        # Fallback for ancient kernels that only accept raw bytes (safe up to 2000 MB in 32-bit)
        if [ "$_want_mb" -le 2000 ]; then
          printf '%s\n' "$((_want_mb * 1024 * 1024))" >"$DT_ROOT/sys/block/zram0/disksize" 2>/dev/null || true
        fi
      }
    fi
    mkswap "$_zdev" >/dev/null 2>&1 || true
    swapon -p 32758 "$_zdev" 2>/dev/null || swapon "$_zdev" 2>/dev/null || dt_warn "zram: swapon $_zdev failed"
    DT_ZRAM_ACTIVE=1
    DT_ZRAM_ALGO=$_want_algo
    DT_ZRAM_MB=$_want_mb
  fi

  unset _want_algo _want_mb _qtr _need _need_kb _zdev
}

# ---------------------------------------------------------------------- LMK ---
dt_tune_lmk() {
  [ "${TUNE_LMK:-1}" = 0 ] && return 0

  # Kernel LMK tuning applies only to pre-Pie (SDK < 28) devices with kernel LMK
  if [ "$DT_KLMK" = 1 ] && [ "$DT_SDK" -lt 28 ]; then
    _want_mf=""
    case "${MINFREE:-auto}" in
      off) ;;
      auto)
        if [ "$DT_MEM_MB" -gt 0 ] && [ "$DT_MEM_MB" -le 1300 ]; then
          # 24, 32, 48, 64, 96, 144 MB (in 4 KB pages)
          _want_mf="6144,8192,12288,16384,24576,36864"
        fi
        ;;
      *) _want_mf=$MINFREE ;;
    esac
    [ -n "$_want_mf" ] && want lmk /sys/module/lowmemorykiller/parameters/minfree "$_want_mf" "1GB RAM LMK headroom"

    if [ "$PROFILE" != safe ]; then
      want lmk /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk 0 "avoid premature adaptive LMK kills"
    fi
    unset _want_mf
  fi
}

# ---------------------------------------------------------------------- I/O ---
dt_tune_io() {
  [ "${TUNE_IO:-1}" = 0 ] && return 0

  for _d in $DT_BLK; do
    _q="/sys/block/$_d/queue"
    isdir "$_q" || continue

    # Scheduler: only switch legacy single-queue cfq -> deadline; never touch blk-mq schedulers
    _raw_sched=$(norm "$(rd "$_q/scheduler")")
    _cur_sched=$(sel "$_raw_sched")
    _is_mq=0
    case " $_raw_sched " in
      *" mq-deadline "* | *" [mq-deadline] "* | *" kyber "* | *" [kyber] "* | *" bfq "* | *" [bfq] "* | *" none "* | *" [none] "*)
        _is_mq=1
        ;;
    esac
    _want_sched=""
    case "${IO_SCHED:-auto}" in
      off) ;;
      auto)
        if [ "$_is_mq" = 0 ] && [ "$_cur_sched" = cfq ]; then
          case " $_raw_sched " in
            *" deadline "*) _want_sched=deadline ;;
          esac
        fi
        ;;
      *)
        case " $_raw_sched " in
          *" $IO_SCHED "* | *" [$IO_SCHED] "*) _want_sched=$IO_SCHED ;;
        esac
        ;;
    esac
    [ -n "$_want_sched" ] && want io "$_q/scheduler" "$_want_sched" "lower flash I/O latency"

    # Read-ahead: cap bloated 512/1024/2048 KB defaults to 128 KB (reduces flash thrashing)
    _cur_ra=$(cur "$_q/read_ahead_kb")
    _want_ra=""
    case "${READ_AHEAD_KB:-auto}" in
      off) ;;
      auto)
        if isnum "$_cur_ra" && [ "$_cur_ra" -gt 256 ]; then
          _want_ra=128
        fi
        ;;
      *) isnum "$READ_AHEAD_KB" && _want_ra=$READ_AHEAD_KB ;;
    esac
    [ -n "$_want_ra" ] && want io "$_q/read_ahead_kb" "$_want_ra" "avoid oversized flash readahead"

    if [ "$PROFILE" != safe ]; then
      want io "$_q/iostats" 0 "drop block iostats overhead"
      want io "$_q/add_random" 0 "flash is non-rotational entropy"
    fi
  done

  unset _d _q _raw_sched _cur_sched _is_mq _want_sched _cur_ra _want_ra
}

# ---------------------------------------------------------- CPU & Hotplug ---
# Helper: find second-highest numeric frequency in a space-separated list
_second_highest_freq() {
  _f_max=0
  _f_2nd=0
  for _f in $1; do
    isnum "$_f" || continue
    if [ "$_f" -gt "$_f_max" ]; then
      _f_2nd=$_f_max
      _f_max=$_f
    elif [ "$_f" -lt "$_f_max" ] && [ "$_f" -gt "$_f_2nd" ]; then
      _f_2nd=$_f
    fi
  done
  if [ "$_f_2nd" -gt 0 ]; then
    printf '%s' "$_f_2nd"
  else
    printf '%s' "$_f_max"
  fi
  unset _f_max _f_2nd _f
}

dt_tune_cpu() {
  case "${TUNE_CPU:-auto}" in
    0 | off) return 0 ;;
    auto)
      [ "$PROFILE" = safe ] && return 0
      if [ "$DT_HAL_OPAQUE" = 1 ]; then
        [ "$DT_MODE" = plan ] && _plan_print skip cpu "cpufreq/*" "-" "-" "opaque Power HAL ($DT_PERF_HAL); set TUNE_CPU=1 to override"
        return 0
      fi
      ;;
  esac

  # Never switch the governor — only tune parameters of the active governor.
  for _p in $DT_POLICIES; do
    _gov=$(rd1 "$_p/scaling_governor")
    case "$_gov" in
      interactive)
        _gd=""
        isdir "$_p/interactive" && _gd="$_p/interactive"
        [ -z "$_gd" ] && isdir /sys/devices/system/cpu/cpufreq/interactive && _gd=/sys/devices/system/cpu/cpufreq/interactive
        [ -n "$_gd" ] || continue
        _freqs=$(norm "$(rd "$_p/scaling_available_frequencies")")
        _hisp=$(_second_highest_freq "$_freqs")
        case "$PROFILE" in
          performance)
            want cpu "$_gd/io_is_busy" 1 "boost on I/O wait"
            want cpu "$_gd/go_hispeed_load" 65 "faster ramp"
            want cpu "$_gd/above_hispeed_delay" 10000 "quick top-freq step"
            want cpu "$_gd/min_sample_time" 80000 "hold speed through bursts"
            want cpu "$_gd/timer_rate" 20000 "20ms governor tick"
            if isnum "$_hisp" && [ "$_hisp" -gt 0 ]; then
              want cpu "$_gd/hispeed_freq" "$_hisp" "second-highest freq"
              want cpu "$_gd/target_loads" "65 $_hisp:80" "responsive load targets"
            fi
            ;;
          battery)
            want cpu "$_gd/io_is_busy" 0 "avoid I/O ramp"
            want cpu "$_gd/go_hispeed_load" 90 "conservative ramp"
            want cpu "$_gd/above_hispeed_delay" 30000 "delay top freq"
            want cpu "$_gd/min_sample_time" 40000 "drop freq sooner"
            want cpu "$_gd/timer_rate" 30000 "30ms tick"
            if isnum "$_hisp" && [ "$_hisp" -gt 0 ]; then
              want cpu "$_gd/hispeed_freq" "$_hisp" "second-highest freq"
              want cpu "$_gd/target_loads" "80 $_hisp:90" "battery-friendly load targets"
            fi
            ;;
          *)
            # balanced (validated on TB-7304F / Pixi 3)
            want cpu "$_gd/io_is_busy" 1 "count I/O wait as busy"
            want cpu "$_gd/go_hispeed_load" 75 "responsive ramp"
            want cpu "$_gd/above_hispeed_delay" 15000 "smooth high-freq step"
            want cpu "$_gd/min_sample_time" 60000 "prevent frequency thrash"
            want cpu "$_gd/timer_rate" 20000 "20ms governor tick"
            if isnum "$_hisp" && [ "$_hisp" -gt 0 ]; then
              want cpu "$_gd/hispeed_freq" "$_hisp" "second-highest freq"
              want cpu "$_gd/target_loads" "70 $_hisp:85" "balanced load targets"
            fi
            ;;
        esac
        ;;

      schedutil)
        _gd=""
        isdir "$_p/schedutil" && _gd="$_p/schedutil"
        [ -z "$_gd" ] && isdir /sys/devices/system/cpu/cpufreq/schedutil && _gd=/sys/devices/system/cpu/cpufreq/schedutil
        [ -n "$_gd" ] || continue
        case "$PROFILE" in
          performance)
            want cpu "$_gd/up_rate_limit_us" 500 "instant frequency ramp"
            want cpu "$_gd/down_rate_limit_us" 20000 "hold boost longer"
            want cpu "$_gd/rate_limit_us" 2000 "fast unified rate limit"
            ;;
          battery)
            want cpu "$_gd/up_rate_limit_us" 8000 "smooth power-saving ramp"
            want cpu "$_gd/down_rate_limit_us" 2000 "drop freq rapidly"
            want cpu "$_gd/rate_limit_us" 10000 "relaxed unified rate limit"
            ;;
          *)
            # In balanced mode on EAS kernels (e.g. Exynos 9820 / modern GKI), respect ROM/EAS tuning
            if [ "$DT_EAS" = 0 ]; then
              want cpu "$_gd/up_rate_limit_us" 4000 "KTweak balanced up-rate"
              want cpu "$_gd/down_rate_limit_us" 16000 "KTweak balanced down-rate"
              want cpu "$_gd/rate_limit_us" 4000 "KTweak balanced rate"
            fi
            ;;
        esac
        ;;
    esac
  done

  # Qualcomm core_ctl: keep homogeneous cluster online under load (validated on CAT S31)
  if [ -n "$DT_CORECTL" ] && [ "$PROFILE" != battery ]; then
    for _cc in $DT_CORECTL; do
      if [ "$PROFILE" = performance ] || [ "$DT_HETERO" = 0 ]; then
        _maxc=$(cur "$_cc/max_cpus")
        if isnum "$_maxc" && [ "$_maxc" -gt 0 ]; then
          want cpu "$_cc/min_cpus" "$_maxc" "keep cluster cores online"
        fi
        want cpu "$_cc/offline_delay_ms" 2000 "avoid rapid core hotplug thrash"
      fi
    done
  fi

  # MediaTek HPS hotplug (validated on TB-7304F & Pixi 3)
  if [ "$DT_HPS" = 1 ] && [ "$PROFILE" != battery ]; then
    [ "$DT_NCPU" -gt 0 ] && want cpu /proc/hps/input_boost_cpu_num "$DT_NCPU" "wake all cores on touch"
    want cpu /proc/hps/up_threshold 55 "faster core online threshold"
    want cpu /proc/hps/up_times 1 "bring cores up without delay"
    want cpu /proc/hps/down_threshold 40 "avoid premature offline"
    want cpu /proc/hps/down_times 30 "smooth core offline hold"
    want cpu /proc/hps/rush_boost_threshold 75 "responsive burst boost"
  fi

  unset _p _gov _gd _freqs _hisp _cc _maxc
}

# ---------------------------------------------------------------- Scheduler ---
dt_tune_sched() {
  [ "${TUNE_SCHED:-1}" = 0 ] && return 0
  [ "$PROFILE" = safe ] && return 0

  want sched /proc/sys/kernel/sched_schedstats 0 "disable schedstats accounting overhead"
  want sched /proc/sys/kernel/printk_devkmsg off "prevent kmsg flood stalls"
  want sched /proc/sys/kernel/sched_min_task_util_for_colocation 0 "reduce task colocation jitter"

  # Cap perf CPU overhead (lower-only)
  case "$PROFILE" in
    performance) _want_perf=3 ;;
    battery) _want_perf=2 ;;
    *) _want_perf=5 ;;
  esac
  _cur_perf=$(cur /proc/sys/kernel/perf_cpu_time_max_percent)
  if isnum "$_cur_perf" && [ "$_cur_perf" -gt "$_want_perf" ]; then
    want sched /proc/sys/kernel/perf_cpu_time_max_percent "$_want_perf" "cap perf profiler CPU share"
  fi

  # CFS granularity knobs only in performance (KTweak latency) and battery (KTweak budget)
  case "$PROFILE" in
    performance)
      want sched /proc/sys/kernel/sched_latency_ns 4000000 "KTweak latency schedule slice"
      want sched /proc/sys/kernel/sched_min_granularity_ns 500000 "KTweak min task granularity"
      want sched /proc/sys/kernel/sched_wakeup_granularity_ns 1000000 "KTweak faster wakeup preemption"
      want sched /proc/sys/kernel/sched_migration_cost_ns 500000 "KTweak migration cost"
      ;;
    battery)
      want sched /proc/sys/kernel/sched_latency_ns 10000000 "KTweak budget schedule slice"
      want sched /proc/sys/kernel/sched_min_granularity_ns 2250000 "KTweak budget min granularity"
      want sched /proc/sys/kernel/sched_wakeup_granularity_ns 3000000 "KTweak budget wakeup granularity"
      want sched /proc/sys/kernel/sched_migration_cost_ns 5000000 "KTweak budget migration cost"
      ;;
  esac

  unset _want_perf _cur_perf
}

# ------------------------------------------------------------------ Network ---
dt_tune_net() {
  [ "${TUNE_NET:-0}" = 1 ] || return 0
  want net /proc/sys/net/ipv4/tcp_fastopen 3 "enable client+server TCP Fast Open"
  want net /proc/sys/net/ipv4/tcp_ecn 1 "enable Explicit Congestion Notification"
}

# --------------------------------------------------------------------- Logd ---
dt_tune_logd() {
  _want_logd=""
  case "${LOGD_SIZE:-auto}" in
    off | 0) return 0 ;;
    auto) [ "$DT_RAM_GB" -le 2 ] && _want_logd=64K ;;
    *) _want_logd=$LOGD_SIZE ;;
  esac
  if [ -n "$_want_logd" ]; then
    if act logd "logcat -G $_want_logd"; then
      logcat -G "$_want_logd" 2>/dev/null || true
    fi
  fi
  unset _want_logd
}

# ---------------------------------------------- Retained Device Hook Runner ---
dt_tune_device_hook() {
  [ "${USE_ADAPTATION:-1}" = 0 ] && return 0
  [ -r "$DT_STATE/device_hook.sh" ] || return 0
  if dt_adapt_validate_hook "$DT_STATE/device_hook.sh"; then
    dt_log "running retained device adaptation hook ($DT_STATE/device_hook.sh)"
    # shellcheck disable=SC1090,SC1091
    . "$DT_STATE/device_hook.sh"
  else
    dt_warn "skipping invalid device_hook.sh"
  fi
}

# --------------------------------------------------------------- Main Entry ---
dt_tune_all() {
  dt_tune_vm
  dt_tune_zram
  dt_tune_lmk
  dt_tune_io
  dt_tune_cpu
  dt_tune_sched
  dt_tune_net
  dt_tune_logd
  dt_tune_device_hook
}
