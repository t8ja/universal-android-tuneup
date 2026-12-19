#!/system/bin/sh
# droidtune - common helpers
# POSIX sh. Must run on Android's mksh (32-bit integer arithmetic!), toybox,
# Magisk/KernelSU/APatch busybox ash, and dash/bash (for the test-suite).
#
# Conventions
#   * Every kernel path is written as its *logical* absolute path
#     (/proc/sys/vm/swappiness). It is resolved against $DT_ROOT, which is
#     empty on a device and points at a fake sysfs tree in the test-suite.
#   * Never do arithmetic on byte values (mksh overflows at 2^31). Use KB/MB.
# SPDX-License-Identifier: GPL-3.0-or-later

DT_VERSION="1.0.1"
DT_ROOT="${DT_ROOT:-}"
DT_STATE="${DT_STATE:-$DT_ROOT/data/adb/droidtune}"
DT_MODE="${DT_MODE:-apply}" # apply | plan
DT_TEST="${DT_TEST:-0}"

# ---------------------------------------------------------------- busybox ---
# Older Android (5.x/6.x) toolbox lacks grep -E, awk, sort, ... Route the
# common text tools through the root manager's busybox when one exists.
dt_find_busybox() {
  BB=""
  for _p in /data/adb/magisk/busybox /data/adb/ksu/bin/busybox \
    /data/adb/ap/bin/busybox /sbin/.magisk/busybox/busybox \
    /system/xbin/busybox /system/bin/busybox; do
    [ -x "$_p" ] && {
      BB="$_p"
      break
    }
  done
  [ -z "$BB" ] && BB=$(command -v busybox 2>/dev/null)
  [ -n "$BB" ] || return 0
  _applets=" $("$BB" --list 2>/dev/null | "$BB" tr '\n' ' ') "
  _tools="awk grep sed cut sort head tail tr wc find xargs uniq readlink timeout"
  # Swap tools are stubbed by the test-suite, never wrap them in test mode.
  [ "$DT_TEST" = 1 ] || _tools="$_tools mkswap swapon swapoff fstrim"
  for _a in $_tools; do
    case "$_applets" in
      *" $_a "*) eval "$_a() { \"\$BB\" $_a \"\$@\"; }" ;;
    esac
  done
  unset _p _a _applets _tools
}

# --------------------------------------------------------------- logging ---
dt_log() { printf '%s\n' "$*"; }
dt_warn() { printf 'WARN: %s\n' "$*"; }
dt_die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# ------------------------------------------------------------ primitives ---
# Logical-path helpers ($DT_ROOT aware)
ex() { [ -e "$DT_ROOT$1" ]; }
isdir() { [ -d "$DT_ROOT$1" ]; }
rd() { [ -r "$DT_ROOT$1" ] && cat "$DT_ROOT$1" 2>/dev/null; }
rd1() {
  # first line only, no trailing whitespace
  _l=""
  [ -r "$DT_ROOT$1" ] && read -r _l <"$DT_ROOT$1" 2>/dev/null
  printf '%s' "$_l"
}

# Collapse all runs of whitespace into single spaces, no globbing.
norm() {
  (
    set -f
    # shellcheck disable=SC2086
    set -- $1
    printf '%s' "$*"
  )
}

# Extract the [selected] token of multi-choice nodes (scheduler,
# comp_algorithm, ...); return the value unchanged otherwise.
sel() {
  case "$1" in
    *\[*\]*)
      _s=${1#*\[}
      printf '%s' "${_s%%]*}"
      ;;
    *) printf '%s' "$1" ;;
  esac
}

# Current normalized value of a node
cur() { sel "$(norm "$(rd "$1")")"; }

# Is $1 a non-negative integer?
isnum() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

# Word list membership: inlist word "a b c"
inlist() {
  case " $2 " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Lower-case a string without relying on tr being present
lc() { printf '%s' "$1" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz'; }

# Escape a string for safe inclusion inside a JSON double-quoted value
json_esc() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n\r' '  '
}

dt_prop() { getprop "$1" 2>/dev/null; }

# ---------------------------------------------------------------- config ---
# Load order (later overrides earlier):
#   1. module defaults.conf
#   2. matching static device profile(s) in profiles/*.conf
#   3. retained device adaptation ($DT_STATE/device_adaptation.conf, written by agy/AI or user)
#   4. user overrides ($DT_STATE/config.conf)
dt_load_config() {
  _moddir=$1
  # shellcheck disable=SC1090,SC1091
  [ -r "$_moddir/defaults.conf" ] && . "$_moddir/defaults.conf"
  DT_DEVICE_PROFILE=""
  if [ "${DEVICE_PROFILES:-1}" != 0 ] && [ -d "$_moddir/profiles" ]; then
    _hay=" $(lc "$(dt_prop ro.product.model) $(dt_prop ro.product.device) $(dt_prop ro.product.name) $(dt_prop ro.product.vendor.device)") "
    for _pf in "$_moddir"/profiles/*.conf; do
      [ -r "$_pf" ] || continue
      _m=$(sed -n 's/^# *match: *//p' "$_pf" 2>/dev/null | head -n 1)
      [ -n "$_m" ] || continue
      for _w in $_m; do
        case "$_hay" in
          *" $(lc "$_w") "*)
            # shellcheck disable=SC1090
            . "$_pf"
            DT_DEVICE_PROFILE="$DT_DEVICE_PROFILE ${_pf##*/}"
            break
            ;;
        esac
      done
    done
  fi
  DT_ADAPTED=0
  if [ "${USE_ADAPTATION:-1}" != 0 ]; then
    if [ -r "$DT_STATE/device_adaptation.conf" ]; then
      # shellcheck disable=SC1090,SC1091
      . "$DT_STATE/device_adaptation.conf"
      DT_ADAPTED=1
    fi
    [ -r "$DT_STATE/device_hook.sh" ] && DT_ADAPTED=1
  fi
  # shellcheck disable=SC1090,SC1091
  [ -r "$DT_STATE/config.conf" ] && . "$DT_STATE/config.conf"
  DT_DEVICE_PROFILE=${DT_DEVICE_PROFILE# }
  PROFILE=${PROFILE:-balanced}
  case "$PROFILE" in
    balanced | performance | battery | safe) ;;
    *)
      dt_warn "unknown PROFILE '$PROFILE', using balanced"
      PROFILE=balanced
      ;;
  esac
  unset _moddir _hay _pf _m _w
}

# Set KEY=VALUE persistently in the user config (survives module updates)
dt_config_set() {
  _k=${1%%=*}
  _v=${1#*=}
  case "$_k" in
    '' | *[!A-Z0-9_]*) dt_die "invalid config key '$_k'" ;;
  esac
  mkdir -p "$DT_STATE"
  _cf="$DT_STATE/config.conf"
  touch "$_cf"
  grep -v "^$_k=" "$_cf" >"$_cf.tmp" 2>/dev/null
  printf "%s='%s'\n" "$_k" "$_v" >>"$_cf.tmp"
  mv "$_cf.tmp" "$_cf"
  chmod 600 "$_cf" 2>/dev/null
  dt_log "config: $_k=$_v"
}

# ------------------------------------------------- journaled node writes ---
# baseline.tsv : path<TAB>original value (captured once per boot)
# applied.tsv  : category<TAB>path<TAB>wanted<TAB>readback<TAB>status
dt_journal_init() {
  mkdir -p "$DT_STATE" 2>/dev/null
  _bid=$(rd1 /proc/sys/kernel/random/boot_id)
  [ -n "$_bid" ] || _bid=unknown
  if [ "$(cat "$DT_STATE/baseline.bootid" 2>/dev/null)" != "$_bid" ]; then
    : >"$DT_STATE/baseline.tsv"
    printf '%s' "$_bid" >"$DT_STATE/baseline.bootid"
  fi
  # Remember which paths already have a baseline for this boot
  _BASE_SEEN=" "
  while IFS='	' read -r _bp _bv; do
    [ -n "$_bp" ] && _BASE_SEEN="$_BASE_SEEN$_bp "
  done <"$DT_STATE/baseline.tsv"
  : >"$DT_STATE/applied.tsv"
  DT_N_OK=0
  DT_N_SAME=0
  DT_N_FAIL=0
  DT_N_SKIP=0
  unset _bid _bp _bv
}

_baseline_save() {
  case "$_BASE_SEEN" in
    *" $1 "*) return 0 ;;
  esac
  printf '%s\t%s\n' "$1" "$2" >>"$DT_STATE/baseline.tsv"
  _BASE_SEEN="$_BASE_SEEN$1 "
}

_record() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >>"$DT_STATE/applied.tsv"; }

# HAL-owned nodes (parsed from libperfmgr powerhint*.json) are never touched,
# the Power HAL would fight us on every interaction.
hal_owned() {
  [ -n "${DT_HAL_PATHS:-}" ] || return 1
  inlist "$1" "$DT_HAL_PATHS" && return 0
  _rl=$(readlink -f "$DT_ROOT$1" 2>/dev/null)
  [ -n "$_rl" ] && inlist "${_rl#"$DT_ROOT"}" "$DT_HAL_PATHS_REAL" && return 0
  return 1
}

_plan_print() {
  # status category path current -> wanted (reason)
  printf '  %-7s %-6s %-58s %s -> %s' "$1" "$2" "$3" "$4" "$5"
  [ -n "$6" ] && printf '  # %s' "$6"
  printf '\n'
}

# Hard safety invariant: never allow kernel tuning writes to thermal limits,
# voltage/frequency-table overclock nodes, or /system /vendor partitions.
dt_path_forbidden() {
  case "$1" in
    /sys/class/thermal/* | /sys/devices/virtual/thermal/* | /proc/mtktz/* | \
      /sys/module/msm_thermal/* | /sys/kernel/msm_thermal/* | /sys/kernel/thermal/* | \
      /sys/devices/system/cpu/*/cpufreq/UV_mV_table | *voltage* | *overclock* | \
      /system/* | /vendor/* | /product/* | /odm/* | /dev/block/by-name/*)
      return 0
      ;;
  esac
  return 1
}

# want CATEGORY PATH VALUE [REASON]
#   Writes VALUE to PATH if the node exists. Absent nodes are skipped
#   silently - this is what makes one rule-set safe on every kernel.
want() {
  _wc=$1
  _wp=$2
  _wv=$3
  _wr=${4:-}
  if dt_path_forbidden "$_wp"; then
    [ "$DT_MODE" = plan ] && _plan_print deny "$_wc" "$_wp" "-" "$_wv" "blocked by safety guard"
    DT_N_SKIP=$((DT_N_SKIP + 1))
    dt_warn "safety guard blocked write to $_wp"
    return 1
  fi
  _wf="$DT_ROOT$_wp"
  [ -e "$_wf" ] || return 0
  if hal_owned "$_wp"; then
    [ "$DT_MODE" = plan ] && _plan_print skip "$_wc" "$_wp" "-" "$_wv" "owned by Power HAL"
    DT_N_SKIP=$((DT_N_SKIP + 1))
    return 0
  fi
  _wcur=$(cur "$_wp")
  if [ "$DT_MODE" = plan ]; then
    if [ "$_wcur" = "$_wv" ]; then
      _plan_print same "$_wc" "$_wp" "$_wcur" "$_wv" "$_wr"
    else
      _plan_print change "$_wc" "$_wp" "$_wcur" "$_wv" "$_wr"
    fi
    return 0
  fi
  _baseline_save "$_wp" "$_wcur"
  if [ "$_wcur" = "$_wv" ]; then
    _record "$_wc" "$_wp" "$_wv" "$_wcur" same
    DT_N_SAME=$((DT_N_SAME + 1))
    return 0
  fi
  if ! { printf '%s\n' "$_wv" >"$_wf"; } 2>/dev/null; then
    chmod u+w "$_wf" 2>/dev/null
    if ! { printf '%s\n' "$_wv" >"$_wf"; } 2>/dev/null; then
      _record "$_wc" "$_wp" "$_wv" "$_wcur" failed
      DT_N_FAIL=$((DT_N_FAIL + 1))
      dt_log "  fail   $_wp <- $_wv"
      return 1
    fi
  fi
  _wnew=$(cur "$_wp")
  if [ "$_wnew" = "$_wv" ]; then
    _record "$_wc" "$_wp" "$_wv" "$_wnew" ok
  else
    # Write accepted but the kernel normalizes/clamps the read-back
    _record "$_wc" "$_wp" "$_wv" "$_wnew" written
  fi
  DT_N_OK=$((DT_N_OK + 1))
  dt_log "  set    $_wp: $_wcur -> $_wv"
  return 0
}

# act CATEGORY DESCRIPTION -- returns 0 when the caller should perform the
# action now (apply mode), prints it and returns 1 in plan mode.
act() {
  if [ "$DT_MODE" = plan ]; then
    printf '  %-7s %-6s %s\n' action "$1" "$2"
    return 1
  fi
  dt_log "  action [$1] $2"
  _record "$1" "action" "$2" "-" action
  return 0
}

# Restore every node captured in this boot's baseline (live rollback).
dt_restore_baseline() {
  [ -s "$DT_STATE/baseline.tsv" ] || {
    dt_log "no baseline for this boot - nothing to restore (a reboot without the module restores stock)"
    return 0
  }
  _n=0
  while IFS='	' read -r _rp _rv; do
    [ -n "$_rp" ] || continue
    [ -e "$DT_ROOT$_rp" ] || continue
    if { printf '%s\n' "$_rv" >"$DT_ROOT$_rp"; } 2>/dev/null; then
      _n=$((_n + 1))
    else
      dt_warn "could not restore $_rp <- $_rv"
    fi
  done <"$DT_STATE/baseline.tsv"
  dt_log "restored $_n kernel values to their pre-droidtune state"
  : >"$DT_STATE/applied.tsv"
}

# Re-check what we applied; rewrite values that something else changed.
dt_enforce() {
  [ -s "$DT_STATE/applied.tsv" ] || return 0
  _drift=0
  _tmp="$DT_STATE/applied.tsv.new"
  : >"$_tmp"
  while IFS='	' read -r _ec _ep _ev _eg _es; do
    case "$_es" in
      ok | same)
        _now=$(cur "$_ep")
        if [ "$_now" != "$_ev" ]; then
          _drift=$((_drift + 1))
          if { printf '%s\n' "$_ev" >"$DT_ROOT$_ep"; } 2>/dev/null; then
            dt_log "  drift  $_ep was reset to '$_now' by the system -> re-applied $_ev"
            _es=ok
          else
            _es=failed
          fi
        fi
        ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$_ec" "$_ep" "$_ev" "$_eg" "$_es" >>"$_tmp"
  done <"$DT_STATE/applied.tsv"
  mv "$_tmp" "$DT_STATE/applied.tsv"
  dt_log "enforce pass: $_drift value(s) had drifted"
}
