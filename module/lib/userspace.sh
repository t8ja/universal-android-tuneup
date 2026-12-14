#!/system/bin/sh
# droidtune - userspace settings, safe debloat, storage/ART optimization, audit & extras
# Every destructive action backs up original state to $DT_STATE first and guards
# against removing active launchers, IMEs, WebView, root managers, or core telephony.
# SPDX-License-Identifier: GPL-3.0-or-later

# --------------------------------------------------------------- settings ---
_setting_save_and_put() {
  _ns=$1
  _key=$2
  _val=$3
  command -v settings >/dev/null 2>&1 || return 0
  mkdir -p "$DT_STATE" 2>/dev/null || true
  _bak="$DT_STATE/settings.bak"
  touch "$_bak"
  _cur=$(settings get "$_ns" "$_key" 2>/dev/null | tr -d '\r')
  if [ "$DT_MODE" = plan ]; then
    _plan_print change setting "${_ns}/${_key}" "${_cur:-null}" "$_val" ""
    return 0
  fi
  if ! grep -q "^${_ns}	${_key}	" "$_bak" 2>/dev/null; then
    printf '%s\t%s\t%s\n' "$_ns" "$_key" "${_cur:-null}" >>"$_bak"
  fi
  settings put "$_ns" "$_key" "$_val" 2>/dev/null || dt_warn "settings put $_ns $_key $_val failed"
  dt_log "  setting ${_ns}/${_key}: ${_cur:-null} -> $_val"
  unset _ns _key _val _bak _cur
}

dt_settings_apply() {
  # Animation scales: 0 on <=2 GB RAM or performance, 0.5 otherwise
  _anim=""
  case "${ANIM_SCALE:-auto}" in
    off | keep) ;;
    auto)
      if [ "$DT_RAM_GB" -le 2 ] || [ "$PROFILE" = performance ]; then
        _anim=0
      elif [ "$PROFILE" != safe ]; then
        _anim=0.5
      fi
      ;;
    *) _anim=$ANIM_SCALE ;;
  esac
  if [ -n "$_anim" ]; then
    _setting_save_and_put global window_animation_scale "$_anim"
    _setting_save_and_put global transition_animation_scale "$_anim"
    _setting_save_and_put global animator_duration_scale "$_anim"
  fi

  # Background Wi-Fi & BLE scanning
  case "${SCAN_ALWAYS:-auto}" in
    off | 0 | auto)
      if [ "$PROFILE" != safe ]; then
        _setting_save_and_put global wifi_scan_always_enabled 0
        _setting_save_and_put global ble_scan_always_enabled 0
      fi
      ;;
  esac

  # Keep cellular data off when on Wi-Fi
  case "${MOBILE_DATA_ALWAYS_ON:-auto}" in
    off | 0 | auto)
      [ "$PROFILE" != safe ] && _setting_save_and_put global mobile_data_always_on 0
      ;;
  esac

  # Android 11+ cached apps freezer (only if kernel cgroup freezer is present)
  case "${FREEZER:-auto}" in
    on | 1 | auto)
      if [ "$DT_FREEZER" = 1 ] && [ "$PROFILE" != safe ]; then
        _setting_save_and_put global cached_apps_freezer enabled
      fi
      ;;
  esac

  # Optional per-profile background appops restrictions (e.g. Play Store/Chrome on 1 GB tablet)
  if [ -n "${APPOPS_BG_IGNORE:-}" ] && command -v cmd >/dev/null 2>&1; then
    _en=$(pm list packages -e 2>/dev/null | tr -d '\r')
    for _pkg in $APPOPS_BG_IGNORE; do
      printf '%s\n' "$_en" | grep -qx "package:$_pkg" || continue
      if act appops "cmd appops set $_pkg RUN_IN_BACKGROUND ignore"; then
        cmd appops set "$_pkg" RUN_IN_BACKGROUND ignore 2>/dev/null || true
        printf '%s\n' "$_pkg" >>"$DT_STATE/appops.bak"
      fi
    done
  fi
  unset _anim _en _pkg
}

dt_settings_restore() {
  if [ -s "$DT_STATE/settings.bak" ] && command -v settings >/dev/null 2>&1; then
    _n=0
    while IFS='	' read -r _ns _key _orig; do
      [ -n "$_ns" ] && [ -n "$_key" ] || continue
      if [ "$_orig" = null ] || [ -z "$_orig" ]; then
        settings delete "$_ns" "$_key" 2>/dev/null || true
      else
        settings put "$_ns" "$_key" "$_orig" 2>/dev/null || true
      fi
      _n=$((_n + 1))
    done <"$DT_STATE/settings.bak"
    dt_log "restored $_n Android settings"
    rm -f "$DT_STATE/settings.bak"
  fi
  if [ -s "$DT_STATE/appops.bak" ] && command -v cmd >/dev/null 2>&1; then
    while IFS= read -r _pkg; do
      [ -n "$_pkg" ] || continue
      cmd appops set "$_pkg" RUN_IN_BACKGROUND allow 2>/dev/null || true
    done <"$DT_STATE/appops.bak"
    rm -f "$DT_STATE/appops.bak"
  fi
  unset _n _ns _key _orig _pkg
}

# ------------------------------------------------------- protected packages ---
# Builds a dynamic, device-specific protected package list so debloat can NEVER
# disable the active launcher, IME, WebView, SMS, dialer, accessibility service,
# device admin, root manager (including hidden Magisk), or core system packages.
dt_build_protected() {
  _degoogle=${1:-0}
  DT_PROTECTED=""
  _add_prot() {
    [ -n "$1" ] || return 0
    case " $DT_PROTECTED " in
      *" $1 "*) return 0 ;;
    esac
    DT_PROTECTED="$DT_PROTECTED $1"
  }

  # 1. Active HOME launcher(s)
  if command -v cmd >/dev/null 2>&1; then
    _home=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1 | tr -d '\r')
    _home=${_home%%/*}
    _add_prot "$_home"
    # Pixel/Nexus Launcher depends on Google Quick Search Box for Recents/overview
    case "$_home" in
      *nexuslauncher* | *pixel*) _add_prot com.google.android.googlequicksearchbox ;;
    esac
  fi

  # 2. Active & enabled IMEs (keyboards)
  if command -v settings >/dev/null 2>&1; then
    _imes="$(settings get secure default_input_method 2>/dev/null) $(settings get secure enabled_input_methods 2>/dev/null)"
    for _tok in $(printf '%s' "$_imes" | tr ':;' '  '); do
      _p=${_tok%%/*}
      case "$_p" in *.*) _add_prot "$_p" ;; esac
    done
    # Active accessibility services
    _acc=$(settings get secure enabled_accessibility_services 2>/dev/null)
    for _tok in $(printf '%s' "$_acc" | tr ':;' '  '); do
      _p=${_tok%%/*}
      case "$_p" in *.*) _add_prot "$_p" ;; esac
    done
    # Default SMS & dialer
    _add_prot "$(settings get secure sms_default_application 2>/dev/null | tr -d '\r')"
    _add_prot "$(settings get secure dialer_default_application 2>/dev/null | tr -d '\r')"
    # WebView provider
    _add_prot "$(settings get global webview_provider 2>/dev/null | tr -d '\r')"
  fi

  # 3. Current WebView package from dumpsys
  if command -v dumpsys >/dev/null 2>&1; then
    _wv=$(dumpsys webviewupdate 2>/dev/null | tr -d '\r' | sed -n 's/.*Current WebView package.*: *\([a-zA-Z0-9._]*\).*/\1/p' | head -n 1)
    _add_prot "$_wv"
    # Active device administrators
    for _da in $(dumpsys device_policy 2>/dev/null | tr -d '\r' | sed -n 's/.*ComponentInfo{\([a-zA-Z0-9._]*\)\/.*/\1/p'); do
      _add_prot "$_da"
    done
  fi

  # 4. Root manager apps (including hidden Magisk random package name!)
  for _rm in com.topjohnwu.magisk me.weishu.kernelsu me.bmax.apatch io.github.vvb2060.magisk com.droidtune.app; do
    _add_prot "$_rm"
  done
  if [ -r "$DT_ROOT/data/adb/magisk.db" ] && command -v magisk >/dev/null 2>&1; then
    _hpkg=$(magisk --sqlite "SELECT value FROM strings WHERE key='requester';" 2>/dev/null | sed 's/^value=//')
    _add_prot "$_hpkg"
  fi

  # 5. Core Google services protected unless explicitly degoogling
  if [ "$_degoogle" != 1 ]; then
    for _gp in com.google.android.gms com.google.android.gsf com.google.android.gsf.login com.android.vending com.google.android.webview; do
      _add_prot "$_gp"
    done
  fi

  # 6. User & adaptation PROTECT entries
  for _up in ${PROTECT:-}; do
    _add_prot "$_up"
  done
  if [ -r "$DT_STATE/device_protect.txt" ]; then
    while IFS= read -r _line; do
      _line=${_line%%#*}
      _line=$(norm "$_line")
      [ -n "$_line" ] && _add_prot "$_line"
    done <"$DT_STATE/device_protect.txt"
  fi

  DT_PROTECTED=${DT_PROTECTED# }
  unset _degoogle _home _imes _tok _p _acc _wv _da _rm _hpkg _gp _up _line
}

# Hard pattern protection for mission-critical Android packages
dt_is_protected() {
  _pkg=$1
  inlist "$_pkg" "$DT_PROTECTED" && return 0
  case "$_pkg" in
    android | com.android.systemui | com.android.settings | com.android.phone | \
      com.android.shell | com.android.providers.* | com.android.server.* | \
      com.android.inputmethod.* | com.android.permissioncontroller | \
      com.google.android.permissioncontroller | com.android.packageinstaller | \
      com.google.android.packageinstaller | com.android.documentsui | \
      com.google.android.documentsui | com.android.externalstorage | \
      com.android.networkstack* | com.google.android.networkstack* | \
      com.android.bluetooth* | com.android.nfc | com.android.stk | \
      com.android.cellbroadcast* | com.android.emergency | \
      com.android.carrierconfig | com.android.ims* | com.android.telephony* | \
      com.google.android.ext.services | com.google.android.ext.shared | \
      com.android.webview | com.google.android.webview)
      return 0
      ;;
  esac
  return 1
}

# ------------------------------------------------------------------ debloat ---
_read_list_file() {
  [ -r "$1" ] || return 0
  while IFS= read -r _ln || [ -n "$_ln" ]; do
    _ln=${_ln%%#*}
    _ln=$(norm "$_ln")
    [ -n "$_ln" ] && printf '%s\n' "$_ln"
  done <"$1"
  unset _ln
}

# Collect target packages from curated lists, OEM-matched lists, EXTRA_DEBLOAT, and device_debloat.txt
dt_debloat_collect() {
  _moddir=$1
  _keep_google=${2:-0}
  _extra_file=${3:-}

  _lists=${DEBLOAT_LISTS:-auto}
  if [ "$_lists" = auto ]; then
    _read_list_file "$_moddir/lists/aosp-safe.txt"
    if [ "$_keep_google" != 1 ] && [ "$DT_RAM_GB" -le 2 ]; then
      _read_list_file "$_moddir/lists/google-optional.txt"
    fi
    # Auto-match OEM lists using `# match:` header
    _hay=" $(lc "$DT_BRAND $DT_MANUFACTURER $DT_MODEL $DT_DEVICE $DT_SOC_VENDOR $DT_ROM") "
    for _of in "$_moddir"/lists/oem/*.txt; do
      [ -r "$_of" ] || continue
      _m=$(sed -n 's/^# *match: *//p' "$_of" 2>/dev/null | head -n 1)
      [ -n "$_m" ] || continue
      for _w in $_m; do
        case "$_hay" in
          *" $(lc "$_w") "*)
            _read_list_file "$_of"
            break
            ;;
        esac
      done
    done
  elif [ "$_lists" != none ]; then
    for _ln in $_lists; do
      if [ -r "$_ln" ]; then
        _read_list_file "$_ln"
      elif [ -r "$_moddir/lists/$_ln" ]; then
        _read_list_file "$_moddir/lists/$_ln"
      elif [ -r "$_moddir/lists/${_ln}.txt" ]; then
        _read_list_file "$_moddir/lists/${_ln}.txt"
      fi
    done
  fi

  for _p in ${EXTRA_DEBLOAT:-}; do
    printf '%s\n' "$_p"
  done
  [ -r "$DT_STATE/device_debloat.txt" ] && _read_list_file "$DT_STATE/device_debloat.txt"
  [ -n "$_extra_file" ] && [ -r "$_extra_file" ] && _read_list_file "$_extra_file"
  unset _moddir _keep_google _extra_file _lists _hay _of _m _w _ln _p
}

# Apply debloat. Usage: dt_debloat_apply <moddir> [--dry-run] [--keep-google] [--systemless] [--file path]
dt_debloat_apply() {
  _moddir=$1
  shift
  _dry=0
  _keep_g=0
  _sysless=0
  _file=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) _dry=1 ;;
      --keep-google | --keep-google-apps) _keep_g=1 ;;
      --systemless) _sysless=1 ;;
      --file)
        shift
        _file=${1:-}
        ;;
    esac
    shift
  done

  dt_build_protected 0
  mkdir -p "$DT_STATE" 2>/dev/null || true
  _enabled=$(pm list packages -e 2>/dev/null | tr -d '\r')
  _targets=$(dt_debloat_collect "$_moddir" "$_keep_g" "$_file" | sort -u)
  _count=0

  for _pkg in $_targets; do
    printf '%s\n' "$_enabled" | grep -qx "package:$_pkg" || continue
    if dt_is_protected "$_pkg"; then
      dt_log "  protect $_pkg (skipped by safety guard)"
      continue
    fi
    if [ "$_dry" = 1 ] || [ "$DT_MODE" = plan ]; then
      printf '  %-7s %-8s %s\n' disable debloat "$_pkg"
      _count=$((_count + 1))
      continue
    fi
    if [ "$_sysless" = 1 ]; then
      dt_debloat_systemless_pkg "$_pkg" && _count=$((_count + 1))
    else
      if pm disable-user --user 0 "$_pkg" >/dev/null 2>&1; then
        printf '%s\tdisable\n' "$_pkg" >>"$DT_STATE/debloat.tsv"
        dt_log "  disabled $_pkg"
        _count=$((_count + 1))
      elif [ "$DT_SDK" -ge 26 ] && pm uninstall -k --user 0 "$_pkg" >/dev/null 2>&1; then
        printf '%s\tuninstall\n' "$_pkg" >>"$DT_STATE/debloat.tsv"
        dt_log "  uninstalled(user0) $_pkg"
        _count=$((_count + 1))
      else
        dt_warn "could not disable $_pkg (try --systemless for persistent priv-apps)"
      fi
    fi
  done
  dt_log "debloat: $_count package(s) processed"
  unset _moddir _dry _keep_g _sysless _file _enabled _targets _count _pkg
}

# Systemless Magisk/KSU/APatch whiteout (.replace) for persistent priv-apps (e.g. se.appland.cat.v2)
dt_debloat_systemless_pkg() {
  _pkg=$1
  _apk=$(pm path "$_pkg" 2>/dev/null | head -n 1 | sed 's/^package://' | tr -d '\r')
  [ -n "$_apk" ] || return 1
  _dir=$(dirname "$_apk")
  _dmod="$DT_ROOT/data/adb/modules/droidtune_debloat"
  case "$_dir" in
    /system/*) _rel=${_dir#/} ;;
    /vendor/* | /product/* | /system_ext/*) _rel="system/${_dir#/}" ;;
    *)
      dt_warn "systemless whiteout only applies to system/vendor/product APKs ($_apk)"
      return 1
      ;;
  esac
  mkdir -p "$_dmod/$_rel"
  if [ ! -f "$_dmod/module.prop" ]; then
    cat >"$_dmod/module.prop" <<EOF
id=droidtune_debloat
name=DroidTune Systemless Debloat
version=v$DT_VERSION
versionCode=100
author=droidtune
description=Reversible systemless .replace whiteouts for persistent OEM packages
EOF
  fi
  : >"$_dmod/$_rel/.replace"
  printf '%s\tsystemless\t%s\n' "$_pkg" "$_rel" >>"$DT_STATE/debloat.tsv"
  dt_log "  systemless-whiteout $_pkg ($_rel/.replace; reboot required)"
  unset _pkg _apk _dir _dmod _rel
  return 0
}

dt_debloat_restore() {
  if [ ! -s "$DT_STATE/debloat.tsv" ]; then
    dt_log "no debloat journal found ($DT_STATE/debloat.tsv)"
    return 0
  fi
  _n=0
  while IFS='	' read -r _pkg _how _extra; do
    [ -n "$_pkg" ] || continue
    case "$_how" in
      disable)
        pm enable "$_pkg" >/dev/null 2>&1 && _n=$((_n + 1))
        ;;
      uninstall)
        cmd package install-existing "$_pkg" >/dev/null 2>&1 && _n=$((_n + 1))
        ;;
      systemless)
        if [ -n "$_extra" ]; then
          rm -rf "$DT_ROOT/data/adb/modules/droidtune_debloat/$_extra" 2>/dev/null || true
          _n=$((_n + 1))
        fi
        ;;
    esac
  done <"$DT_STATE/debloat.tsv"
  rm -f "$DT_STATE/debloat.tsv"
  dt_log "restored $_n package(s)"
  unset _n _pkg _how _extra
}

# ------------------------------------------------------- storage & ART opt ---
dt_optimize() {
  _skip_compile=0
  for _a in "$@"; do
    [ "$_a" = "--skip-compile" ] && _skip_compile=1
  done

  # 1. Storage TRIM cascade (handles Android 5.1 through Android 16)
  if act trim "storage fstrim (/data, /cache)"; then
    if [ "$DT_SDK" -ge 28 ] && command -v sm >/dev/null 2>&1; then
      sm idle-maint run >/dev/null 2>&1 || sm fstrim >/dev/null 2>&1 || true
    elif command -v sm >/dev/null 2>&1; then
      sm fstrim >/dev/null 2>&1 || true
    fi
    command -v vdc >/dev/null 2>&1 && vdc fstrim dotrim >/dev/null 2>&1 || true
    if command -v fstrim >/dev/null 2>&1; then
      fstrim -v /cache 2>/dev/null || true
      fstrim -v /data 2>/dev/null || true
    fi
  fi

  [ "$_skip_compile" = 1 ] && {
    dt_log "skipping ART dexopt (--skip-compile)"
    return 0
  }

  # 2. ART compilation (Android 7.0+ cmd package compile; skip on Android 5/6)
  if [ "$DT_SDK" -ge 24 ] && command -v cmd >/dev/null 2>&1; then
    if act art "ART speed compile for active launcher & SystemUI"; then
      _home=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1 | tr -d '\r')
      _home=${_home%%/*}
      [ -n "$_home" ] && timeout 120 cmd package compile -m speed -f "$_home" >/dev/null 2>&1 || true
      timeout 120 cmd package compile -m speed-profile com.android.systemui >/dev/null 2>&1 || true
    fi
    if act art "ART background dexopt / speed-profile compilation"; then
      if [ "$DT_SDK" -ge 29 ]; then
        timeout 300 cmd package bg-dexopt-job >/dev/null 2>&1 || \
          timeout 300 cmd package compile -m speed-profile -a >/dev/null 2>&1 || true
      else
        timeout 300 cmd package compile -m speed-profile -a >/dev/null 2>&1 || true
      fi
    fi
  fi
  unset _skip_compile _a _home
}

# ----------------------------------------------------------- sysopt audit ---
dt_audit() {
  echo "=== DroidTune Device Audit ($(date 2>/dev/null || echo unknown)) ==="
  dt_print_detect
  echo ""
  echo "--- /proc/meminfo ---"
  rd /proc/meminfo | head -n 20
  echo ""
  echo "--- /proc/swaps ---"
  rd /proc/swaps
  echo ""
  echo "--- VM & LMK ---"
  for _f in swappiness page-cluster vfs_cache_pressure dirty_background_ratio dirty_ratio; do
    ex "/proc/sys/vm/$_f" && echo "vm.$_f=$(rd1 "/proc/sys/vm/$_f")"
  done
  ex /sys/module/lowmemorykiller/parameters/minfree && echo "lmk.minfree=$(rd1 /sys/module/lowmemorykiller/parameters/minfree)"
  ex /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk && echo "lmk.adaptive=$(rd1 /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk)"
  ex /proc/pressure/memory && echo "psi.memory=$(rd /proc/pressure/memory | tr '\n' '; ')"
  echo ""
  echo "--- Storage Queues ---"
  for _d in $DT_BLK; do
    echo "$_d: sched=$(norm "$(rd "/sys/block/$_d/queue/scheduler")") ra=$(rd1 "/sys/block/$_d/queue/read_ahead_kb") iostats=$(rd1 "/sys/block/$_d/queue/iostats")"
  done
  echo ""
  echo "--- CPU Policies ---"
  for _p in $DT_POLICIES; do
    echo "$_p: gov=$(rd1 "$_p/scaling_governor") min=$(rd1 "$_p/cpuinfo_min_freq") max=$(rd1 "$_p/cpuinfo_max_freq")"
  done
  echo ""
  echo "--- Thermals ---"
  for _z in "$DT_ROOT"/sys/class/thermal/thermal_zone*; do
    [ -r "$_z/type" ] && echo "$(rd1 "${_z#"$DT_ROOT"}/type"): $(rd1 "${_z#"$DT_ROOT"}/temp")"
  done
  echo ""
  echo "--- Disk Usage ---"
  df -h /system /data /cache 2>/dev/null || df /data 2>/dev/null || true
  echo ""
  echo "--- Top RAM Processes ---"
  if command -v dumpsys >/dev/null 2>&1; then
    dumpsys meminfo 2>/dev/null | head -n 45
  fi
  echo ""
  echo "--- Protected Packages ---"
  dt_build_protected 0
  printf '%s\n' "$DT_PROTECTED"
  unset _f _d _p _z
}

# --------------------------------------------------------- optional extras ---
dt_extra_adblock_install() {
  _src=$1
  [ -r "$_src" ] || dt_die "hosts file not found: $_src"
  _hmod="$DT_ROOT/data/adb/modules/hosts"
  mkdir -p "$_hmod/system/etc"
  cat >"$_hmod/module.prop" <<'EOF'
id=hosts
name=Systemless Hosts (DroidTune)
version=1.0
versionCode=1
author=droidtune
description=Magisk/KernelSU/APatch systemless hosts ad and tracker blocker
EOF
  cp "$_src" "$_hmod/system/etc/hosts"
  chmod 644 "$_hmod/system/etc/hosts"
  chown 0:0 "$_hmod/system/etc/hosts" 2>/dev/null || true
  chcon u:object_r:system_file:s0 "$_hmod/system/etc/hosts" 2>/dev/null || true
  dt_log "installed systemless hosts ($(wc -l <"$_hmod/system/etc/hosts" | tr -d ' ') lines) -> $_hmod (reboot required)"
  unset _src _hmod
}

dt_extra_adblock_remove() {
  rm -rf "$DT_ROOT/data/adb/modules/hosts"
  dt_log "removed systemless hosts module (reboot to restore stock /system/etc/hosts)"
}

dt_extra_degoogle() {
  _moddir=$1
  dt_warn "Note: degoogling breaks Play-licensed / Pairip apps and Find My Device (revoke Device Admin first if disabling GMS fails)."
  _en=$(pm list packages -e 2>/dev/null | tr -d '\r')
  for _pkg in $(_read_list_file "$_moddir/lists/degoogle.txt"); do
    printf '%s\n' "$_en" | grep -qx "package:$_pkg" || continue
    if pm disable-user --user 0 "$_pkg" >/dev/null 2>&1; then
      printf '%s\tdisable\n' "$_pkg" >>"$DT_STATE/degoogle.tsv"
      dt_log "  disabled $_pkg"
    else
      dt_warn "could not disable $_pkg (check Device Admin apps in Settings -> Security)"
    fi
  done
  unset _moddir _en _pkg
}

dt_extra_restore_google() {
  _moddir=$1
  for _pkg in $(_read_list_file "$_moddir/lists/degoogle.txt"); do
    pm enable "$_pkg" >/dev/null 2>&1 && dt_log "  enabled $_pkg" || true
  done
  rm -f "$DT_STATE/degoogle.tsv"
  unset _moddir _pkg
}

dt_extra_swap_launcher() {
  _new=$1
  [ -n "$_new" ] || dt_die "usage: swap-launcher <replacement_package>"
  if ! pm list packages -e 2>/dev/null | tr -d '\r' | grep -qx "package:$_new"; then
    dt_die "replacement launcher '$_new' is not installed/enabled"
  fi
  _hc=$(dumpsys package "$_new" 2>/dev/null | tr -d '\r' | grep -c "android.intent.category.HOME" || true)
  [ "$_hc" -gt 0 ] || dt_die "'$_new' does not declare a HOME launcher activity; aborting"

  _cur=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1 | tr -d '\r')
  _cur=${_cur%%/*}
  [ "$DT_SDK" -ge 24 ] && cmd package compile -m speed -f "$_new" >/dev/null 2>&1 || true
  if [ -n "$_cur" ] && [ "$_cur" != "$_new" ]; then
    pm disable-user --user 0 "$_cur" >/dev/null 2>&1 || dt_warn "could not disable previous launcher $_cur"
    printf '%s\n' "$_cur" >"$DT_STATE/prev_launcher.txt"
    dt_log "swapped launcher: $_cur -> $_new"
  else
    dt_log "verified & compiled launcher $_new"
  fi
  unset _new _hc _cur
}

dt_extra_restore_launcher() {
  if [ -s "$DT_STATE/prev_launcher.txt" ]; then
    _old=$(cat "$DT_STATE/prev_launcher.txt")
    pm enable "$_old" >/dev/null 2>&1 && dt_log "re-enabled launcher $_old"
    rm -f "$DT_STATE/prev_launcher.txt"
  else
    dt_log "no previous launcher recorded"
  fi
  unset _old
}

# Guarded Chrome disable with WebView safety check (includes Android 7.0 fallback when dumpsys webviewupdate is empty!)
dt_extra_swap_chrome() {
  _wv_ok=0
  _wv_dump=$(dumpsys webviewupdate 2>/dev/null | tr -d '\r')
  _alt=$(printf '%s\n' "$_wv_dump" | awk '/Valid package/ && $0 !~ /com\.android\.chrome/ { print; f=1 } END { exit !f }' 2>/dev/null || true)
  if [ -n "$_alt" ]; then
    _wv_ok=1
    dt_log "verified standalone WebView via dumpsys: $_alt"
  else
    # Android 7.0 fallback (dumpsys webviewupdate can be empty on Nougat)
    _pkgs=$(pm list packages -e 2>/dev/null | tr -d '\r')
    for _cand in com.google.android.webview com.android.webview org.bromite.webview app.vanadium.webview; do
      if printf '%s\n' "$_pkgs" | grep -qx "package:$_cand"; then
        _wv_ok=1
        dt_log "verified standalone WebView package: $_cand"
        break
      fi
    done
  fi
  [ "$_wv_ok" = 1 ] || dt_die "ABORTED: no valid non-Chrome standalone WebView provider found! Install Android System WebView first (v119 or earlier for Android 7.0)."

  pm disable-user --user 0 com.android.chrome >/dev/null 2>&1 || dt_die "failed to disable com.android.chrome"
  sleep 2
  # Post-disable check: restore Chrome immediately if WebView provider collapsed to null
  _after=$(dumpsys webviewupdate 2>/dev/null | tr -d '\r' | grep 'Current WebView package' || true)
  case "$_after" in
    *null*)
      dt_warn "WebView became null after disabling Chrome! Restoring com.android.chrome immediately."
      pm enable com.android.chrome >/dev/null 2>&1 || true
      return 1
      ;;
  esac
  dt_log "disabled com.android.chrome safely ($_after)"
  unset _wv_ok _wv_dump _alt _pkgs _cand _after
}

dt_extra_restore_chrome() {
  pm enable com.android.chrome >/dev/null 2>&1 && dt_log "re-enabled com.android.chrome"
}
