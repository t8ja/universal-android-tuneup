#!/system/bin/sh
# DroidTune Magisk / KernelSU / APatch installer hook
# SPDX-License-Identifier: GPL-3.0-or-later

SKIPUNZIP=0

API=$(getprop ro.build.version.sdk)
if [ -n "$API" ] && [ "$API" -lt 21 ]; then
  abort "! DroidTune requires Android 5.0 (API 21) or newer (found API $API)."
fi

ui_print "- Installing DroidTune Universal Android Tune-Up"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/droidtune.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/system/bin/droidtune" 0 0 0755

mkdir -p /data/adb/droidtune 2>/dev/null || true

# Print detected hardware summary during flash
if sh "$MODPATH/droidtune.sh" detect >/tmp/dt_install_detect.txt 2>/dev/null; then
  ui_print "- Detected hardware:"
  while IFS= read -r line; do
    case "$line" in
      DT_MODEL=* | DT_RELEASE=* | DT_ROM=* | DT_SOC_VENDOR=* | DT_MEM_MB=* | DT_PERF_HAL=* | DT_LMK=* | DT_ZRAM_ALGO=* | DT_DEVICE_PROFILE=*)
        ui_print "  $line"
        ;;
    esac
  done </tmp/dt_install_detect.txt
  rm -f /tmp/dt_install_detect.txt
fi

ui_print "- Reboot to activate boot-time tuning, or run 'su -c droidtune apply'"
