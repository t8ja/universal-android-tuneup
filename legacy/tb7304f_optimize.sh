#!/usr/bin/env bash
# Lenovo TB-7304F (MT8167D, Android 7.0, Magisk) Core Optimization Script
# Run from a Linux PC with `adb` installed and USB Debugging + MagiskSU enabled.

set -euo pipefail

MOD_DIR="/data/adb/modules/tb7304f_speedup"
KEEP_GOOGLE_APPS=0
SKIP_COMPILE=0
FORCE=0
MODE="apply"
ROLLBACK_FILE=""

usage() {
  cat << 'EOF'
Usage:
  ./tb7304f_optimize.sh [options]
  ./tb7304f_optimize.sh --verify
  ./tb7304f_optimize.sh --rollback <enabled_packages_backup.txt>

Options:
  --keep-google-apps   Disable only Lenovo/Huaqin/MTK/system bloat; keep Google apps (Maps, YouTube, Search, etc.)
  --skip-compile       Skip ART dexopt pre-compilation (saves 2-3 minutes)
  --force              Skip model/Android version confirmation prompt
  --verify             Check post-reboot logs, RAM headroom, ZRAM ratio, LMK, CPU scaling, and thermals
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
      [ -n "$ROLLBACK_FILE" ] || { echo "Error: --rollback requires a backup file path."; exit 1; }
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

preflight() {
  command -v adb >/dev/null 2>&1 || { echo "Error: adb not found. On Arch: sudo pacman -S android-tools android-udev"; exit 1; }

  local dev_count
  dev_count=$(adb devices | awk 'NR>1 && $2=="device" {c++} END {print c+0}')
  if [ "$dev_count" -ne 1 ]; then
    echo "Error: expected 1 authorized ADB device, found $dev_count."
    adb devices
    exit 1
  fi

  local uid
  uid=$(adb shell su -c "id -u" 2>/dev/null | tr -d '\r\n')
  if [ "$uid" != "0" ]; then
    echo "Error: Magisk root shell failed (got uid='$uid'). Approve the root prompt on the tablet."
    exit 1
  fi

  MODEL=$(adb shell getprop ro.product.model | tr -d '\r\n')
  ANDROID_VER=$(adb shell getprop ro.build.version.release | tr -d '\r\n')
  BUILD_ID=$(adb shell getprop ro.build.display.id | tr -d '\r\n')

  echo "Connected: $MODEL | Android $ANDROID_VER | $BUILD_ID"

  if [ "$MODE" = "apply" ] && [ "$FORCE" -eq 0 ]; then
    if [[ "$MODEL" != *"TB-7304"* ]] || [[ "$ANDROID_VER" != 7.* ]]; then
      echo "Warning: This script is calibrated for Lenovo TB-7304F on Android 7.x."
      read -r -p "Continue anyway? [y/N] " ans
      [[ "$ans" =~ ^[Yy]$ ]] || exit 1
    fi
  fi
}

do_verify() {
  echo "=== Running Post-Reboot Verification ==="
  adb shell su -c sh << 'EOF'
echo "--- Magisk Tune Log ---"
if [ -r /data/local/tmp/tb7304f_tune.log ]; then
  cat /data/local/tmp/tb7304f_tune.log
else
  echo "Log not found yet. Did you reboot after applying?"
fi
echo "--- Memory ---"
grep -E 'MemTotal|MemFree|MemAvailable|Cached|SwapCached' /proc/meminfo
echo "--- ZRAM ---"
for f in orig_data_size compr_data_size mem_used_total; do
  [ -r "/sys/block/zram0/$f" ] && echo "$f=$(cat "/sys/block/zram0/$f")"
done
echo "--- VM & LMK ---"
echo "low_ram=$(getprop ro.config.low_ram)"
for f in page-cluster swappiness vfs_cache_pressure dirty_background_ratio dirty_ratio; do
  echo "vm.$f=$(cat "/proc/sys/vm/$f" 2>/dev/null)"
done
echo "minfree=$(cat /sys/module/lowmemorykiller/parameters/minfree 2>/dev/null)"
echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null)"
echo "--- CPU Time in State & Max Freq ---"
cat /sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state 2>/dev/null
echo "scaling_max_freq=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null)"
echo "--- Thermals ---"
for z in /sys/class/thermal/thermal_zone*; do
  [ -r "$z/type" ] && echo "$(cat "$z/type"): $(cat "$z/temp" 2>/dev/null)"
done
EOF
}

do_rollback() {
  [ -f "$ROLLBACK_FILE" ] || { echo "Error: backup file not found: $ROLLBACK_FILE"; exit 1; }
  echo "=== Rolling Back Tweaks Using $ROLLBACK_FILE ==="

  adb shell su -c sh << EOF
rm -rf "$MOD_DIR" /data/local/tmp/tb7304f_tune.log
settings put global window_animation_scale 1
settings put global transition_animation_scale 1
settings put global animator_duration_scale 1
settings put global wifi_scan_always_enabled 1
settings put global ble_scan_always_enabled 1
cmd appops set com.android.vending RUN_IN_BACKGROUND allow 2>/dev/null || true
cmd appops set com.android.chrome RUN_IN_BACKGROUND allow 2>/dev/null || true
EOF

  {
    echo 'DISABLED=$(pm list packages -d)'
    while IFS= read -r line; do
      pkg="${line#package:}"
      pkg="${pkg//$'\r'/}"
      [ -n "$pkg" ] || continue
      printf 'printf "%%s\\n" "$DISABLED" | grep -qx "package:%s" && pm enable "%s"\n' "$pkg" "$pkg"
    done < "$ROLLBACK_FILE"
  } | adb shell su -c sh

  echo "Rollback complete. Reboot the tablet with: adb reboot"
}

do_apply() {
  local ts backup_dir
  ts=$(date +%Y%m%d_%H%M%S)
  backup_dir="tb7304f_backup_${ts}"
  mkdir -p "$backup_dir"

  echo "[1/6] Capturing ground-truth telemetry and enabled package backup in ./$backup_dir ..."
  adb shell pm list packages -e | tr -d '\r' | sort > "$backup_dir/enabled_packages.txt"
  adb shell su -c sh << 'EOF' > "$backup_dir/ground_truth.txt"
getprop ro.product.model
getprop ro.build.version.release
getprop ro.build.display.id
getprop ro.config.low_ram
uname -a
cat /proc/meminfo
cat /proc/swaps
cat /sys/module/lowmemorykiller/parameters/minfree 2>/dev/null
cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null
df -h /system /data /cache
dumpsys meminfo | head -n 45
EOF

  echo "[2/6] Disabling verified bloat packages (skipping any not installed)..."
  local tier1_oem=(
    com.lenovo.ue.device
    com.lenovo.lsf
    com.lenovo.lsf.device
    com.lenovo.lewea
    com.lenovo.weather.theme.dreamlandPad
    com.lenovo.ota
    com.lenovo.tab7e
    com.huaqin.factoryservice
    com.huaqin.factory
    com.huaqin.lenovoprivacy
    com.android.wantjoin.childmode.ctrl
    com.android.wantjoin.settings
    com.mediatek.mtklogger
    com.mediatek.engineermode
    com.mediatek.bluetooth.dtt
    com.mediatek.sensorhub.ui
    com.mediatek.ygps
    com.mediatek.schpwronoff
    com.mediatek.providers.drm
    com.motorola.demo
    com.baidu.map.location
    com.focaltech.ft_terminal_test
    com.goodix.rawdata
    com.android.printspooler
    com.google.android.printservice.recommendation
    com.android.dreams.basic
    com.android.wallpaper.livepicker
    com.android.partnerbrowsercustomizations.tmobile
    com.android.providers.partnerbookmarks
    com.android.egg
    com.android.backupconfirm
    com.android.sharedstoragebackup
    com.android.calllogbackup
    com.android.wallpaperbackup
    com.google.android.backuptransport
    com.google.android.syncadapters.contacts
    com.google.android.feedback
    com.google.android.marvin.talkback
  )

  local tier2_google=(
    com.google.android.googlequicksearchbox
    com.google.android.apps.docs
    com.google.android.apps.maps
    com.google.android.apps.photos
    com.google.android.videos
    com.google.android.music
    com.google.android.youtube
    com.google.android.talk
    com.google.android.calendar
    com.android.calendar
    com.android.providers.calendar
    com.google.android.partnersetup
    com.google.android.onetimeinitializer
    com.google.android.setupwizard
  )

  local targets=("${tier1_oem[@]}")
  if [ "$KEEP_GOOGLE_APPS" -eq 0 ]; then
    targets+=("${tier2_google[@]}")
  fi

  {
    echo 'ENABLED=$(pm list packages -e)'
    for pkg in "${targets[@]}"; do
      printf 'printf "%%s\\n" "$ENABLED" | grep -qx "package:%s" && pm disable-user --user 0 "%s"\n' "$pkg" "$pkg"
    done
  } | adb shell su -c sh

  echo "[3/6] Applying UI animation, radio scan, appops, and logd settings..."
  adb shell su -c sh << 'EOF'
settings put global window_animation_scale 0
settings put global transition_animation_scale 0
settings put global animator_duration_scale 0
settings put global wifi_scan_always_enabled 0
settings put global ble_scan_always_enabled 0
logcat -G 64K 2>/dev/null || true

ENABLED=$(pm list packages -e)
for pkg in com.android.vending com.android.chrome; do
  printf '%s\n' "$ENABLED" | grep -qx "package:$pkg" && \
    cmd appops set "$pkg" RUN_IN_BACKGROUND ignore 2>/dev/null || true
done
EOF

  echo "[4/6] Installing reversible Magisk module ($MOD_DIR)..."
  adb shell su -c sh << 'REMOTE_EOF'
MOD=/data/adb/modules/tb7304f_speedup
mkdir -p "$MOD"

cat << 'PROP' > "$MOD/module.prop"
id=tb7304f_speedup
name=TB-7304F MT8167D Performance Tuning
version=1.1
versionCode=2
author=community
description=Low-RAM profile, ZRAM/VM/dirty-writeback, 1GB LMK, deadline I/O, interactive governor, and MTK HPS tuning
PROP

cat << 'SYSPROP' > "$MOD/system.prop"
ro.config.low_ram=true
persist.logd.size=64K
SYSPROP

cat << 'SVC' > "$MOD/service.sh"
#!/system/bin/sh
LOG=/data/local/tmp/tb7304f_tune.log

while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done
sleep 15

{
  echo "=== TB-7304F Tune Start: $(date) ==="

  # 1. VM, ZRAM & dirty-page writeback caps (eliminates 8-page LZO swap stalls & dm-crypt flush freezes)
  [ -w /proc/sys/vm/page-cluster ] && echo 0 > /proc/sys/vm/page-cluster
  [ -w /proc/sys/vm/swappiness ] && echo 80 > /proc/sys/vm/swappiness
  [ -w /proc/sys/vm/vfs_cache_pressure ] && echo 100 > /proc/sys/vm/vfs_cache_pressure
  [ -w /proc/sys/vm/dirty_background_ratio ] && echo 5 > /proc/sys/vm/dirty_background_ratio
  [ -w /proc/sys/vm/dirty_ratio ] && echo 10 > /proc/sys/vm/dirty_ratio

  # 2. LMK minfree tuned for 1GB devices only (24, 32, 48, 64, 96, 144 MB)
  TOTAL_KB=""
  while read -r key val _; do
    [ "$key" = "MemTotal:" ] && { TOTAL_KB="$val"; break; }
  done < /proc/meminfo
  if [ -n "$TOTAL_KB" ] && [ "$TOTAL_KB" -lt 1572864 ] && [ -w /sys/module/lowmemorykiller/parameters/minfree ]; then
    echo "6144,8192,12288,16384,24576,36864" > /sys/module/lowmemorykiller/parameters/minfree
  fi

  # 3. eMMC I/O scheduler (deadline if supported, keep 128KB read_ahead)
  if [ -d /sys/block/mmcblk0/queue ]; then
    grep -q deadline /sys/block/mmcblk0/queue/scheduler 2>/dev/null && echo deadline > /sys/block/mmcblk0/queue/scheduler
    [ -w /sys/block/mmcblk0/queue/read_ahead_kb ] && echo 128 > /sys/block/mmcblk0/queue/read_ahead_kb
    [ -w /sys/block/mmcblk0/queue/iostats ] && echo 0 > /sys/block/mmcblk0/queue/iostats 2>/dev/null
    [ -w /sys/block/mmcblk0/queue/add_random ] && echo 0 > /sys/block/mmcblk0/queue/add_random 2>/dev/null
  fi

  # 4. Interactive governor tuning (verified against available frequencies)
  GOV=""
  [ -d /sys/devices/system/cpu/cpufreq/interactive ] && GOV=/sys/devices/system/cpu/cpufreq/interactive
  [ -z "$GOV" ] && [ -d /sys/devices/system/cpu/cpu0/cpufreq/interactive ] && GOV=/sys/devices/system/cpu/cpu0/cpufreq/interactive
  FREQS=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null)
  if [ -n "$GOV" ]; then
    [ -w "$GOV/io_is_busy" ] && echo 1 > "$GOV/io_is_busy"
    [ -w "$GOV/go_hispeed_load" ] && echo 75 > "$GOV/go_hispeed_load"
    [ -w "$GOV/above_hispeed_delay" ] && echo 15000 > "$GOV/above_hispeed_delay"
    [ -w "$GOV/min_sample_time" ] && echo 60000 > "$GOV/min_sample_time"
    [ -w "$GOV/timer_rate" ] && echo 20000 > "$GOV/timer_rate"
    if echo "$FREQS" | grep -q "1040000" && echo "$FREQS" | grep -q "1196000"; then
      [ -w "$GOV/hispeed_freq" ] && echo 1040000 > "$GOV/hispeed_freq"
      [ -w "$GOV/target_loads" ] && echo "70 1040000:80 1196000:85" > "$GOV/target_loads"
    fi
  fi

  # 5. MediaTek HPS hotplug (wake all 4 cores on touch while keeping thermal & suspend limits intact)
  if [ -d /proc/hps ]; then
    [ -w /proc/hps/input_boost_cpu_num ] && echo 4 > /proc/hps/input_boost_cpu_num
    [ -w /proc/hps/up_threshold ] && echo 55 > /proc/hps/up_threshold
    [ -w /proc/hps/up_times ] && echo 1 > /proc/hps/up_times
    [ -w /proc/hps/down_threshold ] && echo 40 > /proc/hps/down_threshold
    [ -w /proc/hps/down_times ] && echo 30 > /proc/hps/down_times
    [ -w /proc/hps/rush_boost_threshold ] && echo 75 > /proc/hps/rush_boost_threshold
  fi

  echo "=== Applied State ==="
  echo "low_ram=$(getprop ro.config.low_ram)"
  echo "page-cluster=$(cat /proc/sys/vm/page-cluster 2>/dev/null) swappiness=$(cat /proc/sys/vm/swappiness 2>/dev/null)"
  echo "dirty_bg=$(cat /proc/sys/vm/dirty_background_ratio 2>/dev/null) dirty=$(cat /proc/sys/vm/dirty_ratio 2>/dev/null)"
  echo "minfree=$(cat /sys/module/lowmemorykiller/parameters/minfree 2>/dev/null)"
  echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null)"
  [ -n "$GOV" ] && echo "io_is_busy=$(cat "$GOV/io_is_busy" 2>/dev/null) go_hispeed_load=$(cat "$GOV/go_hispeed_load" 2>/dev/null) target_loads=$(cat "$GOV/target_loads" 2>/dev/null)"
  [ -d /proc/hps ] && echo "hps_boost=$(cat /proc/hps/input_boost_cpu_num 2>/dev/null) up=$(cat /proc/hps/up_threshold 2>/dev/null) down=$(cat /proc/hps/down_threshold 2>/dev/null)"
} > "$LOG" 2>&1
SVC

chmod 755 "$MOD/service.sh"
REMOTE_EOF

  echo "[5/6] Running eMMC TRIM on /cache and /data..."
  adb shell su -c sh << 'EOF'
vdc fstrim dotrim 2>/dev/null || true
if [ -x /data/adb/magisk/busybox ]; then
  /data/adb/magisk/busybox fstrim -v /cache 2>/dev/null || true
  /data/adb/magisk/busybox fstrim -v /data 2>/dev/null || true
fi
EOF

  if [ "$SKIP_COMPILE" -eq 0 ]; then
    echo "[6/6] Pre-compiling ART profiles (takes 1-3 minutes)..."
    adb shell su -c sh << 'EOF'
ENABLED=$(pm list packages -e)
printf '%s\n' "$ENABLED" | grep -qx "package:com.lenovo.launcher" && \
  cmd package compile -m speed -f com.lenovo.launcher 2>/dev/null || true
cmd package compile -m speed-profile -a 2>/dev/null || true
EOF
  else
    echo "[6/6] Skipping ART compilation (--skip-compile)."
  fi

  echo
  echo "Done! Backup saved to ./$backup_dir/enabled_packages.txt"
  echo "Next: reboot with 'adb reboot', wait ~45s after home screen loads, then run:"
  echo "  ./tb7304f_optimize.sh --verify"
}

preflight
case "$MODE" in
  apply)    do_apply ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
esac
