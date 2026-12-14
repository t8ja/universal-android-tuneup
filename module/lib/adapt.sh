#!/system/bin/sh
# droidtune - device adaptation retention & safety validator
# Allows agy / AI agents (or advanced users) to adapt the programmatic layer
# when device-specific problems arise, while enforcing hard safety invariants
# and persisting the retained adaptation across reboots in $DT_STATE.
# SPDX-License-Identifier: GPL-3.0-or-later

# Allowed configuration keys in device_adaptation.conf
DT_ADAPT_ALLOWED_KEYS="PROFILE DEVICE_PROFILES TUNE_VM TUNE_ZRAM TUNE_LMK TUNE_IO TUNE_CPU TUNE_SCHED TUNE_NET TUNE_PROPS ENFORCE_DELAY BOOT_DELAY SWAPPINESS VFS_CACHE_PRESSURE DIRTY_BG_RATIO DIRTY_RATIO ZRAM_ALGO ZRAM_SIZE_MB MINFREE LOW_RAM LOGD_SIZE IO_SCHED READ_AHEAD_KB ANIM_SCALE SCAN_ALWAYS MOBILE_DATA_ALWAYS_ON FREEZER DEBLOAT_LISTS EXTRA_DEBLOAT PROTECT APPOPS_BG_IGNORE UNINSTALL_RESTORE"

# Validate a device_adaptation.conf file (strict KEY=VALUE, no command substitution)
dt_adapt_validate_conf() {
  _cf=$1
  [ -r "$_cf" ] || return 0
  _lineno=0
  _err=0
  while IFS= read -r _line || [ -n "$_line" ]; do
    _lineno=$((_lineno + 1))
    case "$_line" in
      '' | \#*) continue ;;
    esac
    # Reject shell metacharacters that could execute arbitrary commands on source
    # shellcheck disable=SC2016
    case "$_line" in
      *'$('* | *'`'* | *';'* | *'|'* | *'&'* | *'>'* | *'<'*)
        dt_warn "adaptation conf line $_lineno: forbidden shell metacharacter"
        _err=1
        continue
        ;;
    esac
    case "$_line" in
      *=*)
        _k=${_line%%=*}
        if ! inlist "$_k" "$DT_ADAPT_ALLOWED_KEYS"; then
          dt_warn "adaptation conf line $_lineno: unknown config key '$_k'"
          _err=1
        fi
        ;;
      *)
        dt_warn "adaptation conf line $_lineno: expected KEY=VALUE"
        _err=1
        ;;
    esac
  done <"$_cf"
  unset _cf _lineno _line _k
  [ "$_err" = 0 ]
}

# Validate a device_hook.sh file (syntax + hard safety denylist)
dt_adapt_validate_hook() {
  _hf=$1
  [ -r "$_hf" ] || return 0
  if ! sh -n "$_hf" 2>/dev/null; then
    dt_warn "adaptation hook failed POSIX sh syntax check: $_hf"
    return 1
  fi
  # Static safety guard: reject forbidden paths & destructive primitives
  _bad=$(grep -nE '(/sys/class/thermal|/sys/devices/virtual/thermal|/proc/mtktz|msm_thermal|UV_mV_table|overclock|mount[[:space:]].*remount|mkfs|dd[[:space:]]+.*of=/dev/|rm[[:space:]]+-[a-zA-Z]*r[a-zA-Z]*[[:space:]]+/($|system|vendor|data/?$|boot)|reboot[[:space:]]|flash_image|fastboot)' "$_hf" 2>/dev/null || true)
  if [ -n "$_bad" ]; then
    dt_warn "adaptation hook blocked by hard safety policy:"
    printf '%s\n' "$_bad" >&2
    unset _hf _bad
    return 1
  fi
  unset _hf _bad
  return 0
}

dt_adapt_validate_all() {
  _rc=0
  if [ -r "$DT_STATE/device_adaptation.conf" ]; then
    dt_adapt_validate_conf "$DT_STATE/device_adaptation.conf" || _rc=1
  fi
  if [ -r "$DT_STATE/device_hook.sh" ]; then
    dt_adapt_validate_hook "$DT_STATE/device_hook.sh" || _rc=1
  fi
  return "$_rc"
}

dt_adapt_show() {
  echo "=== Retained Device Adaptation ($DT_STATE) ==="
  _any=0
  for _f in device_adaptation.conf device_hook.sh device_debloat.txt device_protect.txt adaptation_notes.md; do
    if [ -s "$DT_STATE/$_f" ]; then
      _any=1
      echo "--- $_f ---"
      cat "$DT_STATE/$_f"
      echo ""
    fi
  done
  if [ "$_any" = 0 ]; then
    echo "(none — using built-in defaults and hardware profile)"
  fi
  unset _any _f
}

dt_adapt_reset() {
  rm -f "$DT_STATE/device_adaptation.conf" \
    "$DT_STATE/device_hook.sh" \
    "$DT_STATE/device_debloat.txt" \
    "$DT_STATE/device_protect.txt" \
    "$DT_STATE/adaptation_notes.md"
  dt_log "cleared retained device adaptation in $DT_STATE"
}

dt_adapt_export() {
  _out=${1:-"$DT_STATE/device_adaptation_bundle.txt"}
  {
    echo "# DroidTune Retained Device Adaptation Bundle"
    echo "# Device: ${DT_MODEL:-unknown} (${DT_DEVICE:-unknown}) | Android ${DT_RELEASE:-?} | Kernel ${DT_KERNEL:-?}"
    echo "# Exported: $(date 2>/dev/null || echo unknown)"
    for _f in device_adaptation.conf device_hook.sh device_debloat.txt device_protect.txt adaptation_notes.md; do
      echo "=== BEGIN $_f ==="
      [ -r "$DT_STATE/$_f" ] && cat "$DT_STATE/$_f"
      echo "=== END $_f ==="
    done
  } >"$_out"
  dt_log "exported device adaptation bundle to $_out"
  unset _out _f
}
