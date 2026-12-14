#!/usr/bin/env bash
# CAT S31 (MSM8909 / Android 8.1.0 / Magisk) Core Optimization Script
# Run from a Linux PC with `adb` installed and USB Debugging + MagiskSU enabled.

set -euo pipefail

MOD_DIR="/data/adb/modules/cats31_speedup"
KEEP_GOOGLE_APPS=0
SKIP_COMPILE=0
FORCE=0
MODE="apply"
ROLLBACK_FILE=""

usage() {
  cat << 'EOF'
Usage:
  ./cats31_optimize.sh [options]
  ./cats31_optimize.sh --verify
  ./cats31_optimize.sh --rollback <enabled_packages.txt>

Options:
  --keep-google-apps   Disable only CAT/Compal/logger/IME/system bloat; keep Google apps (Search, Maps, YouTube, etc.)
  --skip-compile       Skip ART dexopt pre-compilation (saves 2-3 minutes)
  --force              Skip model/Android 8.1 confirmation prompt
  --verify             Check post-reboot logs, LZ4 ZRAM, core_ctl, interactive governor, I/O, and thermals
  --rollback <file>    Remove the Magisk module, reset settings/appops, and re-enable packages from backup file
  -h, --help           Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --keep-google-apps) KEEP_GOOGLE_APPS=1 ;;
    --skip-compile)     SKIP_COMPILE=1 ;;
    --force)            FORCE=1 ;;
    --verify)           MODE="verify" ;;
    --rollback)
      MODE="rollback"
      shift
      ROLLBACK_FILE="${1:-}"
      [ -n "$ROLLBACK_FILE" ] || { echo "Error: --rollback requires an enabled_packages.txt backup file."; exit 1; }
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

run_root_script() {
  local script_content="$1"
  local local_tmp remote_tmp
  local_tmp=$(mktemp)
  remote_tmp="/data/local/tmp/_cats31_run_$$.sh"
  printf '%s\n' "$script_content" > "$local_tmp"
  adb push "$local_tmp" "$remote_tmp" >/dev/null
  rm -f "$local_tmp"
  adb shell "su -c 'sh $remote_tmp'" | tr -d '\r'
  adb shell "rm -f '$remote_tmp'" >/dev/null 2>&1 || true
}

preflight() {
  command -v adb >/dev/null 2>&1 || { echo "Error: adb not found. On Arch: sudo pacman -S android-tools android-udev"; exit 1; }

  local dev_count uid
  dev_count=$(adb devices | awk 'NR>1 && $2=="device" {c++} END {print c+0}')
  if [ "$dev_count" -ne 1 ]; then
    echo "Error: expected 1 authorized ADB device, found $dev_count."
    adb devices
    exit 1
  fi

  uid=$(adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r\n')
  if [ "$uid" != "0" ]; then
    echo "Error: Magisk root shell failed (got uid='$uid'). Approve the root prompt on the phone."
    exit 1
  fi

  MODEL=$(adb shell "getprop ro.product.model" | tr -d '\r\n')
  DEVICE=$(adb shell "getprop ro.product.device" | tr -d '\r\n')
  ANDROID_VER=$(adb shell "getprop ro.build.version.release" | tr -d '\r\n')
  BUILD_ID=$(adb shell "getprop ro.build.display.id" | tr -d '\r\n')
  echo "Connected: $MODEL ($DEVICE) | Android $ANDROID_VER | $BUILD_ID"

  if [ "$MODE" = "apply" ] && [ "$FORCE" -eq 0 ]; then
    if [[ "$DEVICE" != *"CatS31"* ]] && [[ "$MODEL" != "S31" ]]; then
      echo "Warning: This script is calibrated for CAT S31 (MSM8909 / Android 8.1)."
      read -r -p "Continue anyway? [y/N] " ans
      [[ "$ans" =~ ^[Yy]$ ]] || exit 1
    fi
  fi
}

do_verify() {
  echo "=== Running Post-Reboot Verification ==="
  run_root_script '
BB=""
for p in /data/adb/magisk/busybox /sbin/.magisk/busybox/busybox /system/xbin/busybox; do
  [ -x "$p" ] && { BB="$p"; break; }
done
bb() { cmd="$1"; shift; [ -n "$BB" ] && "$BB" "$cmd" "$@" || "$cmd" "$@"; }

echo "--- Magisk Tune Log ---"
if [ -r /data/local/tmp/cats31_tune.log ]; then
  cat /data/local/tmp/cats31_tune.log
else
  echo "Log not found yet. Reboot first and wait ~45s after unlock."
fi
echo "--- Memory & ZRAM ---"
bb grep -E "MemTotal|MemFree|MemAvailable|Cached|SwapTotal|SwapFree" /proc/meminfo
cat /proc/swaps 2>/dev/null
echo "zram.comp=$(cat /sys/block/zram0/comp_algorithm 2>/dev/null) disksize=$(cat /sys/block/zram0/disksize 2>/dev/null)"
echo "zram.mm_stat=$(cat /sys/block/zram0/mm_stat 2>/dev/null)"
echo "--- VM, LMK & IO ---"
for f in page-cluster swappiness vfs_cache_pressure dirty_background_ratio dirty_ratio; do
  echo "vm.$f=$(cat "/proc/sys/vm/$f" 2>/dev/null)"
done
echo "adaptive_lmk=$(cat /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk 2>/dev/null)"
echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null) iostats=$(cat /sys/block/mmcblk0/queue/iostats 2>/dev/null)"
echo "logd=$(getprop persist.logd.size) hosts_lines=$(bb wc -l < /system/etc/hosts 2>/dev/null)"
echo "--- CPU, core_ctl & Governor ---"
echo "online=$(cat /sys/devices/system/cpu/online 2>/dev/null)"
echo "core_ctl.min_cpus=$(cat /sys/devices/system/cpu/cpu0/core_ctl/min_cpus 2>/dev/null) offline_delay_ms=$(cat /sys/devices/system/cpu/cpu0/core_ctl/offline_delay_ms 2>/dev/null)"
echo "cpu0.gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null) max=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null)"
cat /sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state 2>/dev/null
echo "--- Thermals ---"
for z in /sys/class/thermal/thermal_zone*; do
  [ -r "$z/type" ] && echo "$(cat "$z/type"): $(cat "$z/temp" 2>/dev/null)"
done
echo "--- Top RAM Consumers ---"
dumpsys meminfo | bb head -n 28
'
}

do_rollback() {
  [ -f "$ROLLBACK_FILE" ] || { echo "Error: backup file not found: $ROLLBACK_FILE"; exit 1; }
  echo "=== Rolling Back Core Tweaks Using $ROLLBACK_FILE ==="

  local body
  body=$(cat << EOF
rm -rf "$MOD_DIR" /data/local/tmp/cats31_tune.log
settings put global window_animation_scale 1
settings put global transition_animation_scale 1
settings put global animator_duration_scale 1
cmd appops set com.android.vending RUN_IN_BACKGROUND allow 2>/dev/null || true
cmd appops set com.android.chrome RUN_IN_BACKGROUND allow 2>/dev/null || true
DISABLED=\$(pm list packages -d)
EOF
)
  while IFS= read -r line; do
    local pkg="${line#package:}"
    pkg="${pkg//$'\r'/}"
    [ -n "$pkg" ] || continue
    body+=$'\n'"printf '%s\n' \"\$DISABLED\" | grep -qx 'package:$pkg' && pm enable '$pkg'"
  done < "$ROLLBACK_FILE"

  run_root_script "$body"
  echo "Rollback complete. Reboot the phone with: adb reboot"
}

do_apply() {
  local ts backup_dir
  ts=$(date +%Y%m%d_%H%M%S)
  backup_dir="cats31_backup_${ts}"
  mkdir -p "$backup_dir"

  echo "[1/6] Capturing ground-truth backup in ./$backup_dir ..."
  adb shell "pm list packages -e" | tr -d '\r' | sort > "$backup_dir/enabled_packages.txt"
  adb shell "pm list packages -d" | tr -d '\r' | sort > "$backup_dir/disabled_packages_before.txt"

  echo "[2/6] Disabling verified CAT/Compal/logger/IME/bloat packages..."
  # Protects cellular/IMS, rugged key listener (com.cci.listenerservice), Clock, Calendar, Camera, and Gboard
  local tier1_oem=(
    se.appland.cat.v2
    cei.appinstaller
    cei.appinstaller_simchange
    android.autoinstalls.config.cat.cats31
    com.catphones.register
    com.catphones.support
    com.cei.logger
    com.cei.DiagNumActivity
    oobe.cci.com.setupwizard
    com.example.erbview
    com.qualcomm.qti.qcom_accesslogkit
    com.dsi.ant.server
    com.android.dreams.basic
    com.android.dreams.phototable
    com.android.egg
    com.android.protips
    com.android.printspooler
    com.google.android.printservice.recommendation
    com.android.wallpaper.livepicker
    com.android.partnerbrowsercustomizations
    com.android.providers.partnerbookmarks
    com.android.backupconfirm
    com.android.sharedstoragebackup
    com.android.calllogbackup
    com.android.wallpaperbackup
    com.google.android.backuptransport
    com.google.android.feedback
    com.google.android.marvin.talkback
    com.google.android.partnersetup
    com.google.android.onetimeinitializer
    com.google.android.setupwizard
    com.google.android.apps.inputmethod.zhuyin
    com.google.android.inputmethod.japanese
    com.google.android.inputmethod.korean
    com.google.android.inputmethod.pinyin
  )

  # Heavy optional Google apps (keeps Play Store, Play Services, Gboard, DeskClock, Calendar, Gmail)
  local tier2_google=(
    com.google.android.googlequicksearchbox
    com.google.android.apps.docs
    com.google.android.apps.maps
    com.google.android.apps.photos
    com.google.android.apps.tachyon
    com.google.android.videos
    com.google.android.music
    com.google.android.youtube
    com.google.android.keep
  )

  local targets=("${tier1_oem[@]}")
  [ "$KEEP_GOOGLE_APPS" -eq 0 ] && targets+=("${tier2_google[@]}")

  local debloat_script='
BB=""
for p in /data/adb/magisk/busybox /sbin/.magisk/busybox/busybox; do
  [ -x "$p" ] && { BB="$p"; break; }
done
bb() { cmd="$1"; shift; [ -n "$BB" ] && "$BB" "$cmd" "$@" || "$cmd" "$@"; }
ENABLED=$(pm list packages -e)
'
  for pkg in "${targets[@]}"; do
    debloat_script+=$'\n'"if printf '%s\n' \"\$ENABLED\" | bb grep -qx 'package:$pkg'; then pm disable-user --user 0 '$pkg'; am force-stop '$pkg' 2>/dev/null || true; fi"
  done
  run_root_script "$debloat_script"

  echo "[3/6] Applying UI animations, radio scan, appops, and logd settings..."
  run_root_script '
settings put global window_animation_scale 0
settings put global transition_animation_scale 0
settings put global animator_duration_scale 0
settings put global wifi_scan_always_enabled 0
settings put global ble_scan_always_enabled 0
logcat -G 64K 2>/dev/null || true

ENABLED=$(pm list packages -e)
for pkg in com.android.vending com.android.chrome; do
  printf "%s\n" "$ENABLED" | grep -qx "package:$pkg" && \
    cmd appops set "$pkg" RUN_IN_BACKGROUND ignore 2>/dev/null || true
done
'

  echo "[4/6] Installing reversible Magisk module ($MOD_DIR)..."
  run_root_script '
MOD=/data/adb/modules/cats31_speedup
mkdir -p "$MOD"

cat << "PROP" > "$MOD/module.prop"
id=cats31_speedup
name=CAT S31 MSM8909 Performance Tuning
version=1.0
versionCode=1
author=community
description=LZ4 ZRAM, VM/dirty-writeback, adaptive-LMK off, deadline I/O, core_ctl anti-stutter, and interactive governor tuning
PROP

# Note: ro.config.low_ram is intentionally omitted (2GB RAM on Android 8.1 does not need Go mode)
cat << "SYSPROP" > "$MOD/system.prop"
persist.logd.size=64K
SYSPROP

cat << "SVC" > "$MOD/service.sh"
#!/system/bin/sh
LOG=/data/local/tmp/cats31_tune.log

BB=""
for p in /data/adb/magisk/busybox /sbin/.magisk/busybox/busybox /system/xbin/busybox; do
  [ -x "$p" ] && { BB="$p"; break; }
done
bb() {
  cmd="$1"; shift
  if [ -n "$BB" ]; then "$BB" "$cmd" "$@"; else "$cmd" "$@"; fi
}

while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done
sleep 15

{
  echo "=== CAT S31 Tune Start: $(date) ==="

  # 1. Switch 512MB ZRAM from LZO to LZ4 safely (only if MemAvailable has >=128MB headroom)
  if [ -b /dev/block/zram0 ] && bb grep -q "lz4" /sys/block/zram0/comp_algorithm 2>/dev/null; then
    if ! bb grep -q "\[lz4\]" /sys/block/zram0/comp_algorithm 2>/dev/null; then
      AVAIL_KB=$(bb awk "/^MemAvailable:/ {print \$2}" /proc/meminfo 2>/dev/null)
      SWAP_USED_KB=$(bb awk "\$1==\"/dev/block/zram0\" {print \$4}" /proc/swaps 2>/dev/null)
      [ -z "$SWAP_USED_KB" ] && SWAP_USED_KB=0
      if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -gt $((SWAP_USED_KB + 131072)) ]; then
        if bb swapoff /dev/block/zram0 2>/dev/null; then
          echo 1 > /sys/block/zram0/reset 2>/dev/null
          echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null
          echo 536870912 > /sys/block/zram0/disksize 2>/dev/null
          bb mkswap /dev/block/zram0 2>/dev/null
          bb swapon -p 32758 /dev/block/zram0 2>/dev/null || bb swapon /dev/block/zram0 2>/dev/null
        fi
      fi
    fi
  fi

  # 2. VM & LMK tuning for 2GB RAM + encrypted /data
  [ -w /proc/sys/vm/page-cluster ] && echo 0 > /proc/sys/vm/page-cluster
  [ -w /proc/sys/vm/swappiness ] && echo 60 > /proc/sys/vm/swappiness
  [ -w /proc/sys/vm/vfs_cache_pressure ] && echo 100 > /proc/sys/vm/vfs_cache_pressure
  [ -w /proc/sys/vm/dirty_background_ratio ] && echo 5 > /proc/sys/vm/dirty_background_ratio
  [ -w /proc/sys/vm/dirty_ratio ] && echo 10 > /proc/sys/vm/dirty_ratio
  [ -w /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk ] && \
    echo 0 > /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk

  # 3. eMMC I/O scheduler (deadline removes CFQ latency on encrypted eMMC)
  if [ -d /sys/block/mmcblk0/queue ]; then
    bb grep -q deadline /sys/block/mmcblk0/queue/scheduler 2>/dev/null && echo deadline > /sys/block/mmcblk0/queue/scheduler
    [ -w /sys/block/mmcblk0/queue/read_ahead_kb ] && echo 128 > /sys/block/mmcblk0/queue/read_ahead_kb
    [ -w /sys/block/mmcblk0/queue/iostats ] && echo 0 > /sys/block/mmcblk0/queue/iostats 2>/dev/null
    [ -w /sys/block/mmcblk0/queue/add_random ] && echo 0 > /sys/block/mmcblk0/queue/add_random 2>/dev/null
  fi

  # 4. Qualcomm core_ctl: stop 100ms hotplug thrashing on 4x Cortex-A7 (keeps thermal-engine control intact)
  if [ -d /sys/devices/system/cpu/cpu0/core_ctl ]; then
    [ -w /sys/devices/system/cpu/cpu0/core_ctl/min_cpus ] && echo 4 > /sys/devices/system/cpu/cpu0/core_ctl/min_cpus 2>/dev/null
    [ -w /sys/devices/system/cpu/cpu0/core_ctl/offline_delay_ms ] && echo 2000 > /sys/devices/system/cpu/cpu0/core_ctl/offline_delay_ms 2>/dev/null
    [ -w /sys/devices/system/cpu/cpu0/core_ctl/busy_up_thres ] && echo "40 40 35 30" > /sys/devices/system/cpu/cpu0/core_ctl/busy_up_thres 2>/dev/null
    sleep 1
  fi

  # 5. Dynamic interactive governor tuning (adapts to actual MSM8909 frequency bin once cores are online)
  GOV=""
  [ -d /sys/devices/system/cpu/cpufreq/interactive ] && GOV=/sys/devices/system/cpu/cpufreq/interactive
  [ -z "$GOV" ] && [ -d /sys/devices/system/cpu/cpu0/cpufreq/interactive ] && GOV=/sys/devices/system/cpu/cpu0/cpufreq/interactive
  FREQS=""
  for c in 0 1 2 3; do
    if [ -r "/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_available_frequencies" ]; then
      FREQS=$(cat "/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_available_frequencies" 2>/dev/null)
      [ -n "$FREQS" ] && break
    fi
  done
  if [ -n "$GOV" ]; then
    [ -w "$GOV/io_is_busy" ] && echo 1 > "$GOV/io_is_busy" 2>/dev/null
    [ -w "$GOV/go_hispeed_load" ] && echo 75 > "$GOV/go_hispeed_load" 2>/dev/null
    [ -w "$GOV/above_hispeed_delay" ] && echo 15000 > "$GOV/above_hispeed_delay" 2>/dev/null
    [ -w "$GOV/min_sample_time" ] && echo 60000 > "$GOV/min_sample_time" 2>/dev/null
    [ -w "$GOV/timer_rate" ] && echo 20000 > "$GOV/timer_rate" 2>/dev/null
    if [ -n "$FREQS" ]; then
      HISPEED=$(echo "$FREQS" | bb tr " " "\n" | bb grep -E "^[0-9]+$" | bb sort -nu | bb tail -n 2 | bb head -n 1)
      if [ -n "$HISPEED" ]; then
        [ -w "$GOV/hispeed_freq" ] && echo "$HISPEED" > "$GOV/hispeed_freq" 2>/dev/null
        [ -w "$GOV/target_loads" ] && echo "70 ${HISPEED}:85" > "$GOV/target_loads" 2>/dev/null
      fi
    fi
  fi

  echo "=== Applied State ==="
  echo "online=$(cat /sys/devices/system/cpu/online 2>/dev/null)"
  echo "avail_freqs=$FREQS"
  echo "zram=$(cat /sys/block/zram0/comp_algorithm 2>/dev/null) size=$(cat /sys/block/zram0/disksize 2>/dev/null)"
  echo "page-cluster=$(cat /proc/sys/vm/page-cluster 2>/dev/null) swappiness=$(cat /proc/sys/vm/swappiness 2>/dev/null) dirty_ratio=$(cat /proc/sys/vm/dirty_ratio 2>/dev/null)"
  echo "adaptive_lmk=$(cat /sys/module/lowmemorykiller/parameters/enable_adaptive_lmk 2>/dev/null)"
  echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null)"
  [ -n "$GOV" ] && echo "io_is_busy=$(cat "$GOV/io_is_busy" 2>/dev/null) go_hispeed_load=$(cat "$GOV/go_hispeed_load" 2>/dev/null) hispeed_freq=$(cat "$GOV/hispeed_freq" 2>/dev/null) target_loads=$(cat "$GOV/target_loads" 2>/dev/null)"
  [ -d /sys/devices/system/cpu/cpu0/core_ctl ] && echo "core_ctl min_cpus=$(cat /sys/devices/system/cpu/cpu0/core_ctl/min_cpus 2>/dev/null) delay=$(cat /sys/devices/system/cpu/cpu0/core_ctl/offline_delay_ms 2>/dev/null)"
} > "$LOG" 2>&1
SVC

chmod 755 "$MOD/service.sh"

# Hide persistent priv-app se.appland.cat.v2 systemlessly via Magisk .replace
SYS_APK=$(find /system /vendor /oem \( -iname "*appland*" -o -iname "*CatToolbox*" \) 2>/dev/null | grep "\.apk$" | head -n 1)
if pm path se.appland.cat.v2 2>/dev/null | grep -q "/data/app/"; then
  pm uninstall se.appland.cat.v2 2>/dev/null || true
fi
APK="${SYS_APK:-$(pm path se.appland.cat.v2 2>/dev/null | head -n 1 | sed "s/^package://")}"
if [ -n "$APK" ]; then
  DIR=$(dirname "$APK")
  case "$DIR" in
    /system/*) mkdir -p "$MOD${DIR}" && touch "$MOD${DIR}/.replace" ;;
    /vendor/*) mkdir -p "$MOD/system${DIR}" && touch "$MOD/system${DIR}/.replace" ;;
  esac
fi
am force-stop se.appland.cat.v2 2>/dev/null || true
'

  echo "[5/6] Running eMMC TRIM on /cache and /data..."
  run_root_script '
sm fstrim 2>/dev/null || true
if [ -x /data/adb/magisk/busybox ]; then
  /data/adb/magisk/busybox fstrim -v /cache 2>/dev/null || true
  /data/adb/magisk/busybox fstrim -v /data 2>/dev/null || true
fi
'

  if [ "$SKIP_COMPILE" -eq 0 ]; then
    echo "[6/6] Pre-compiling ART profiles (takes 1-3 minutes)..."
    run_root_script '
ENABLED=$(pm list packages -e)
printf "%s\n" "$ENABLED" | grep -qx "package:com.android.launcher3" && \
  cmd package compile -m speed -f com.android.launcher3 2>/dev/null || true
cmd package compile -m speed-profile -a 2>/dev/null || true
'
  else
    echo "[6/6] Skipping ART compilation (--skip-compile)."
  fi

  echo
  echo "Done! Backup saved to ./$backup_dir/enabled_packages.txt"
  echo "Next: reboot with 'adb reboot', wait ~45s after unlock, then run:"
  echo "  ./cats31_optimize.sh --verify"
}

preflight
case "$MODE" in
  apply)    do_apply ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
esac
