#!/system/bin/sh
# DroidTune uninstall cleanup
# Re-enables packages and restores Android settings after boot when UNINSTALL_RESTORE=1.
# SPDX-License-Identifier: GPL-3.0-or-later

DT_STATE="/data/adb/droidtune"
UNINSTALL_RESTORE=1
# shellcheck disable=SC1091
[ -r "$DT_STATE/config.conf" ] && . "$DT_STATE/config.conf"

if [ "${UNINSTALL_RESTORE:-1}" = 1 ]; then
  (
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
      sleep 3
    done
    sleep 10
    if [ -s "$DT_STATE/settings.bak" ]; then
      while IFS='	' read -r ns key orig; do
        [ -n "$ns" ] && [ -n "$key" ] || continue
        if [ "$orig" = null ] || [ -z "$orig" ]; then
          settings delete "$ns" "$key" 2>/dev/null || true
        else
          settings put "$ns" "$key" "$orig" 2>/dev/null || true
        fi
      done <"$DT_STATE/settings.bak"
      rm -f "$DT_STATE/settings.bak"
    fi
    if [ -s "$DT_STATE/appops.bak" ]; then
      while IFS= read -r pkg; do
        [ -n "$pkg" ] && cmd appops set "$pkg" RUN_IN_BACKGROUND allow 2>/dev/null || true
      done <"$DT_STATE/appops.bak"
      rm -f "$DT_STATE/appops.bak"
    fi
    if [ -s "$DT_STATE/debloat.tsv" ]; then
      while IFS='	' read -r pkg how extra; do
        [ -n "$pkg" ] || continue
        case "$how" in
          disable) pm enable "$pkg" 2>/dev/null || true ;;
          uninstall) cmd package install-existing "$pkg" 2>/dev/null || true ;;
          systemless) [ -n "$extra" ] && rm -rf "/data/adb/modules/droidtune_debloat/$extra" 2>/dev/null || true ;;
        esac
      done <"$DT_STATE/debloat.tsv"
      rm -f "$DT_STATE/debloat.tsv"
    fi
  ) &
fi
