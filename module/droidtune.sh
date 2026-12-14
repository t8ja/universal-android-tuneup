#!/system/bin/sh
# droidtune - universal on-device Android tune-up CLI
# Works on Android 5.0-16 (API 21-36), Magisk / KernelSU / APatch.
# SPDX-License-Identifier: GPL-3.0-or-later

# Resolve module directory
_SELF=$0
case "$_SELF" in
  /*) ;;
  *) _SELF="$PWD/$_SELF" ;;
esac
MODDIR=$(dirname "$_SELF")
if [ ! -r "$MODDIR/lib/common.sh" ]; then
  for _cand in /data/adb/modules/droidtune /data/adb/droidtune/module; do
    [ -r "$_cand/lib/common.sh" ] && {
      MODDIR=$_cand
      break
    }
  done
fi

# shellcheck disable=SC1091
. "$MODDIR/lib/common.sh"
dt_find_busybox
# shellcheck disable=SC1091
. "$MODDIR/lib/detect.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/adapt.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/tune.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/userspace.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/bench.sh"

usage() {
  cat <<'EOF'
DroidTune — Universal Rooted Android Tune-Up Engine
Usage: droidtune <command> [options]

Inspection & Diagnostics:
  detect [--json]                     Probe SoC, CPU, RAM, ZRAM, LMK, I/O, Power HAL, ROM
  audit                               Full sysopt-style hardware/kernel/package audit dump
  plan [--profile P]                  Dry-run every tuning & setting change without modifying state
  status | verify                     Show live applied journal, drift check, RAM, ZRAM & thermals

Tuning & Rollback:
  apply [--profile P] [--enforce]     Apply kernel/VM/ZRAM/LMK/IO/CPU/sched/logd & device hook
  props                               Apply resetprop properties (low_ram, lmk.use_psi, logd)
  enforce                             Re-check applied nodes and fix any drift
  restore                             Restore this boot's kernel baseline, settings & debloat
  restore-kernel                      Restore only kernel sysfs/proc baseline for this boot

Userspace & Maintenance:
  settings [apply|restore]            Apply or restore animation, scanning, freezer & appops
  debloat [--dry-run] [--keep-google] [--systemless] [--file F]
  undebloat                           Re-enable / restore all packages touched by droidtune
  optimize [--skip-compile]           Run fstrim cascade + ART speed-profile/launcher compile

Benchmarks & Before/After Comparison:
  bench [label] [out.json] [--fast]   Capture programmatic diagnostic & micro-benchmark snapshot
  diff <before.json> <after.json> [--json|--markdown]

Adaptive Device Layer (used by agy / AI agent & power users):
  adapt show                          Display retained device adaptation files
  adapt validate                      Validate device_adaptation.conf & device_hook.sh safety
  adapt reset                         Remove retained device adaptation files
  adapt export [out.txt]              Export retained adaptation bundle

Optional Extras:
  extras adblock-install <hosts_file> Install Magisk/KSU/APatch systemless hosts module
  extras adblock-remove               Remove systemless hosts module
  extras degoogle | restore-google    Disable or restore Google Play Services/GSF/Play Store
  extras swap-launcher <pkg>          Safely replace active HOME launcher (verified HOME intent)
  extras restore-launcher             Re-enable previous launcher
  extras swap-chrome                  WebView-guarded Chrome disable (Android 7+ safe)
  extras restore-chrome               Re-enable com.android.chrome

Configuration:
  config get [KEY]                    Show active configuration or specific key
  config set KEY=VALUE                Persistently save a user override
  profile [balanced|performance|battery|safe]
EOF
}

_override_profile() {
  if [ -n "${1:-}" ]; then
    PROFILE=$1
    case "$PROFILE" in
      balanced | performance | battery | safe) ;;
      *) dt_die "invalid profile '$PROFILE' (expected: balanced, performance, battery, safe)" ;;
    esac
  fi
}

cmd_verify() {
  echo "=== DroidTune Status & Verification (v$DT_VERSION) ==="
  echo "Device: $DT_MODEL ($DT_DEVICE) | Android $DT_RELEASE (API $DT_SDK) | ROM: $DT_ROM"
  echo "Profile: $PROFILE | Hardware profile: ${DT_DEVICE_PROFILE:-generic} | Adapted: ${DT_ADAPTED:-0}"
  echo "Power HAL: $DT_PERF_HAL (opaque=$DT_HAL_OPAQUE) | Root: $DT_ROOT_IMPL"
  echo ""
  if [ -s "$DT_STATE/applied.tsv" ]; then
    _ok=0
    _same=0
    _drift=0
    _fail=0
    echo "--- Applied Kernel Nodes ---"
    while IFS='	' read -r _c _p _v _g _s; do
      case "$_s" in
        ok | written | same)
          _now=$(cur "$_p")
          if [ "$_now" != "$_v" ] && [ "$_s" != written ]; then
            printf '  DRIFT   %-6s %-52s want=%s now=%s\n' "$_c" "$_p" "$_v" "$_now"
            _drift=$((_drift + 1))
          elif [ "$_s" = same ]; then
            _same=$((_same + 1))
          else
            printf '  OK      %-6s %-52s %s\n' "$_c" "$_p" "$_now"
            _ok=$((_ok + 1))
          fi
          ;;
        action)
          printf '  ACTION  %-6s %s\n' "$_c" "$_v"
          ;;
        failed)
          printf '  FAIL    %-6s %-52s want=%s cur=%s\n' "$_c" "$_p" "$_v" "$_g"
          _fail=$((_fail + 1))
          ;;
      esac
    done <"$DT_STATE/applied.tsv"
    echo "Summary: ok=$_ok same=$_same drift=$_drift fail=$_fail"
  else
    echo "(no applied.tsv yet — run 'droidtune apply' or reboot after installing module)"
  fi
  echo ""
  echo "--- Live Key Metrics ---"
  echo "MemAvailable: $((DT_MEMAVAIL_KB / 1024)) MB / ${DT_MEM_MB} MB | SwapUsed: $((DT_SWAP_USED_KB / 1024)) MB"
  echo "ZRAM: active=$DT_ZRAM_ACTIVE algo=$DT_ZRAM_ALGO size=${DT_ZRAM_MB}M backing=$DT_ZRAM_BACKING"
  echo "VM: swappiness=$(rd1 /proc/sys/vm/swappiness) page-cluster=$(rd1 /proc/sys/vm/page-cluster) dirty=$(rd1 /proc/sys/vm/dirty_background_ratio)/$(rd1 /proc/sys/vm/dirty_ratio)"
  echo "Props: low_ram=$(dt_prop ro.config.low_ram) lmk.use_psi=$(dt_prop ro.lmk.use_psi) logd=$(dt_prop persist.logd.size)"
  [ "$DT_KLMK" = 1 ] && echo "LMK minfree: $(rd1 /sys/module/lowmemorykiller/parameters/minfree)"
  for _d in $DT_BLK; do
    echo "I/O $_d: sched=$(cur "/sys/block/$_d/queue/scheduler") ra=$(rd1 "/sys/block/$_d/queue/read_ahead_kb")KB"
  done
  [ "$DT_HPS" = 1 ] && echo "HPS: boost=$(rd1 /proc/hps/input_boost_cpu_num) up=$(rd1 /proc/hps/up_threshold) down=$(rd1 /proc/hps/down_threshold)"
  if [ -r "$DT_STATE/tune.log" ]; then
    echo ""
    echo "--- Last Boot Log Tail ($DT_STATE/tune.log) ---"
    tail -n 15 "$DT_STATE/tune.log"
  fi
}

CMD=${1:-help}
[ $# -gt 0 ] && shift

dt_load_config "$MODDIR"
dt_detect

case "$CMD" in
  detect)
    if [ "${1:-}" = "--json" ]; then
      dt_print_json
    else
      dt_print_detect
    fi
    ;;

  audit)
    if [ "${1:-}" = "--json" ]; then
      dt_print_json
    else
      dt_audit
    fi
    ;;

  plan)
    while [ $# -gt 0 ]; do
      case "$1" in
        --profile)
          shift
          _override_profile "${1:-}"
          ;;
      esac
      shift
    done
    DT_MODE=plan
    echo "=== DroidTune Dry-Run Plan ==="
    echo "Device: $DT_MODEL ($DT_DEVICE) | Android $DT_RELEASE (SDK $DT_SDK) | SoC: $DT_SOC_VENDOR | RAM: ${DT_MEM_MB}MB (${DT_RAM_GB}GB)"
    echo "Profile: $PROFILE | Hardware profile: ${DT_DEVICE_PROFILE:-generic} | Adapted: ${DT_ADAPTED:-0} | Power HAL: $DT_PERF_HAL"
    echo ""
    dt_props_postfs
    dt_tune_all
    dt_settings_apply
    ;;

  props)
    DT_MODE=apply
    dt_journal_init
    dt_props_postfs
    ;;

  apply)
    _do_enforce=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --profile)
          shift
          _override_profile "${1:-}"
          ;;
        --enforce) _do_enforce=1 ;;
        --now) ;;
      esac
      shift
    done
    DT_MODE=apply
    dt_journal_init
    dt_log "=== DroidTune Apply v$DT_VERSION ($(date 2>/dev/null || echo now)) ==="
    dt_log "device=$DT_MODEL ($DT_DEVICE) sdk=$DT_SDK rom=$DT_ROM soc=$DT_SOC_VENDOR ram=${DT_MEM_MB}MB profile=$PROFILE adapted=${DT_ADAPTED:-0}"
    dt_tune_all
    dt_log "done: ok=$DT_N_OK same=$DT_N_SAME skip=$DT_N_SKIP fail=$DT_N_FAIL"
    if [ "$_do_enforce" = 1 ]; then
      dt_enforce
    fi
    ;;

  enforce)
    dt_enforce
    ;;

  status | verify)
    cmd_verify
    ;;

  restore-kernel)
    dt_restore_baseline
    ;;

  restore)
    dt_restore_baseline
    dt_settings_restore
    dt_debloat_restore
    ;;

  settings)
    case "${1:-apply}" in
      apply)
        DT_MODE=apply
        dt_settings_apply
        ;;
      plan)
        DT_MODE=plan
        dt_settings_apply
        ;;
      restore)
        dt_settings_restore
        ;;
      *) dt_die "usage: droidtune settings [apply|plan|restore]" ;;
    esac
    ;;

  debloat)
    DT_MODE=apply
    dt_debloat_apply "$MODDIR" "$@"
    ;;

  undebloat)
    dt_debloat_restore
    ;;

  optimize)
    DT_MODE=apply
    dt_journal_init
    dt_optimize "$@"
    ;;

  bench)
    dt_bench_capture "$@"
    ;;

  diff)
    [ $# -ge 2 ] || dt_die "usage: droidtune diff <before.json> <after.json> [--json|--markdown]"
    dt_bench_diff "$1" "$2" "${3:---markdown}"
    ;;

  adapt)
    _sub=${1:-show}
    [ $# -gt 0 ] && shift
    case "$_sub" in
      show) dt_adapt_show ;;
      validate) dt_adapt_validate_all && dt_log "adaptation valid" ;;
      reset) dt_adapt_reset ;;
      export) dt_adapt_export "${1:-}" ;;
      *) dt_die "usage: droidtune adapt [show|validate|reset|export]" ;;
    esac
    ;;

  extras)
    _sub=${1:-}
    [ $# -gt 0 ] && shift
    case "$_sub" in
      adblock-install) dt_extra_adblock_install "${1:-}" ;;
      adblock-remove) dt_extra_adblock_remove ;;
      degoogle) dt_extra_degoogle "$MODDIR" ;;
      restore-google) dt_extra_restore_google "$MODDIR" ;;
      swap-launcher) dt_extra_swap_launcher "${1:-}" ;;
      restore-launcher) dt_extra_restore_launcher ;;
      swap-chrome) dt_extra_swap_chrome ;;
      restore-chrome) dt_extra_restore_chrome ;;
      *) dt_die "unknown extras subcommand '$_sub'" ;;
    esac
    ;;

  config)
    _sub=${1:-get}
    [ $# -gt 0 ] && shift
    case "$_sub" in
      get)
        if [ -n "${1:-}" ]; then
          eval "printf '%s=%s\n' \"\$1\" \"\${$1:-}\""
        else
          for _k in PROFILE DEVICE_PROFILES USE_ADAPTATION TUNE_VM TUNE_ZRAM TUNE_LMK TUNE_IO TUNE_CPU TUNE_SCHED TUNE_NET TUNE_PROPS ENFORCE_DELAY BOOT_DELAY SWAPPINESS DIRTY_BG_RATIO DIRTY_RATIO ZRAM_ALGO ZRAM_SIZE_MB MINFREE LOW_RAM LOGD_SIZE IO_SCHED READ_AHEAD_KB ANIM_SCALE SCAN_ALWAYS MOBILE_DATA_ALWAYS_ON FREEZER DEBLOAT_LISTS EXTRA_DEBLOAT PROTECT APPOPS_BG_IGNORE UNINSTALL_RESTORE; do
            eval "printf '%s=%s\n' \"$_k\" \"\${$_k:-}\""
          done
        fi
        ;;
      set)
        [ -n "${1:-}" ] || dt_die "usage: droidtune config set KEY=VALUE"
        dt_config_set "$1"
        ;;
      *) dt_die "usage: droidtune config [get|set]" ;;
    esac
    ;;

  profile)
    if [ -n "${1:-}" ]; then
      _override_profile "$1"
      dt_config_set "PROFILE=$1"
    else
      printf '%s\n' "$PROFILE"
    fi
    ;;

  -h | --help | help)
    usage
    ;;

  *)
    dt_die "unknown command '$CMD' (run 'droidtune --help')"
    ;;
esac
