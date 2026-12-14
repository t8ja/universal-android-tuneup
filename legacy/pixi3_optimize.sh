#!/usr/bin/env bash
# Alcatel Pixi 3 (10) 3G (9010X / MT8321 / Android 5.1 / Magisk v20.4+)
# Factory-reset-safe optimization, debloat, and optional userspace script.
# Uses adb push + BusyBox execution for full compatibility with legacy Android 5.1 adbd.

set -euo pipefail

MOD_DIR="/data/adb/modules/pixi3_speedup"
HOSTS_MOD="/data/adb/modules/hosts"
OLD_SCRIPT="/data/adb/service.d/99-fastbrowser.sh"
DEFAULT_HOSTS_URL="https://adaway.org/hosts.txt"

MODE="apply"
KEEP_GOOGLE=0
DO_ADBLOCK=0
REMOVE_ADBLOCK=0
HOSTS_URL="$DEFAULT_HOSTS_URL"
SWAP_LAUNCHER=""
RESTORE_LAUNCHER=0
FORCE=0
ROLLBACK_FILE=""

usage() {
  cat << 'EOF'
Usage:
  ./pixi3_optimize.sh [options]
  ./pixi3_optimize.sh --verify
  ./pixi3_optimize.sh --rollback <enabled_packages.txt>

Core Options:
  --keep-google             Skip disabling standard GApps (Play Services/Store/Chrome/etc.)
  --force                   Skip model/Android 5.1 confirmation prompt
  --verify                  Check post-reboot tune log, RAM/ZRAM, governor, HPS, and thermals
  --rollback <file>         Remove pixi3_speedup module, restore settings, and re-enable backed-up packages

Optional Userspace Speedups (can be combined with apply or run standalone with --extras-only):
  --extras-only             Run only the requested optional userspace flags below (skip core apply)
  --adblock                 Install lightweight Magisk systemless hosts (AdAway list)
  --adblock-url <url>       Install systemless hosts from a custom hosts URL
  --remove-adblock          Remove Magisk systemless hosts module
  --swap-launcher <pkg|apk> Install/verify a lighter HOME launcher before disabling com.android.launcher3
  --restore-launcher        Re-enable com.android.launcher3
  -h, --help                Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --keep-google)      KEEP_GOOGLE=1 ;;
    --force)            FORCE=1 ;;
    --verify)           MODE="verify" ;;
    --extras-only)      MODE="extras" ;;
    --adblock)          DO_ADBLOCK=1 ;;
    --adblock-url)
      DO_ADBLOCK=1
      shift
      HOSTS_URL="${1:-}"
      [ -n "$HOSTS_URL" ] || { echo "Error: --adblock-url requires a URL."; exit 1; }
      ;;
    --remove-adblock)   REMOVE_ADBLOCK=1 ;;
    --swap-launcher)
      shift
      SWAP_LAUNCHER="${1:-}"
      [ -n "$SWAP_LAUNCHER" ] || { echo "Error: --swap-launcher requires a package name or .apk path."; exit 1; }
      ;;
    --restore-launcher) RESTORE_LAUNCHER=1 ;;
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

# Helper: execute a root script safely on Android 5.1 legacy adbd via adb push
run_root_script() {
  local script_content="$1"
  local local_tmp remote_tmp
  local_tmp=$(mktemp)
  remote_tmp="/data/local/tmp/_pixi3_run_$$.sh"
  printf '%s\n' "$script_content" > "$local_tmp"
  adb push "$local_tmp" "$remote_tmp" >/dev/null
  rm -f "$local_tmp"
  adb shell "su -c 'sh $remote_tmp'" | tr -d '\r'
  adb shell "rm -f '$remote_tmp'" >/dev/null 2>&1 || true
}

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
  uid=$(adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r\n')
  if [ "$uid" != "0" ]; then
    echo "Error: Magisk root shell failed (got uid='$uid'). Approve the root prompt on the tablet."
    exit 1
  fi

  MODEL=$(adb shell "getprop ro.product.model" | tr -d '\r\n')
  DEVICE=$(adb shell "getprop ro.product.device" | tr -d '\r\n')
  ANDROID_VER=$(adb shell "getprop ro.build.version.release" | tr -d '\r\n')
  echo "Connected: $MODEL ($DEVICE) | Android $ANDROID_VER"

  if [ "$MODE" = "apply" ] && [ "$FORCE" -eq 0 ]; then
    if [[ "$MODEL" != *"9010"* ]] && [[ "$DEVICE" != *"Pixi3"* ]]; then
      echo "Warning: This script is calibrated for Alcatel Pixi 3 (10) 3G (9010X / MT8321 / Android 5.1)."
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
if [ -r /data/local/tmp/pixi3_tune.log ]; then
  cat /data/local/tmp/pixi3_tune.log
else
  echo "Log not found yet. Reboot first and wait ~35s after unlock."
fi
echo "--- Memory & Low-RAM Tuning ---"
echo "ro.config.low_ram=$(getprop ro.config.low_ram)"
echo "persist.logd.size=$(getprop persist.logd.size)"
bb grep -E "MemTotal|MemFree|Buffers|Cached|SwapTotal|SwapFree" /proc/meminfo
dumpsys meminfo | bb grep -E "com\.android\.systemui|com\.android\.launcher3|surfaceflinger|Total RAM:|Free RAM:|Used RAM:|ZRAM:|Tuning:"
echo "--- VM & IO ---"
for f in page-cluster swappiness vfs_cache_pressure dirty_background_ratio dirty_ratio; do
  echo "vm.$f=$(cat "/proc/sys/vm/$f" 2>/dev/null)"
done
echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null) iostats=$(cat /sys/block/mmcblk0/queue/iostats 2>/dev/null) add_random=$(cat /sys/block/mmcblk0/queue/add_random 2>/dev/null)"
echo "hosts_lines=$(bb wc -l < /system/etc/hosts 2>/dev/null)"
echo "--- CPU Time in State & Max Freq ---"
cat /sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state 2>/dev/null
echo "scaling_max_freq=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null)"
echo "--- Thermals ---"
for z in /sys/class/thermal/thermal_zone*; do
  [ -r "$z/type" ] && echo "$(cat "$z/type"): $(cat "$z/temp" 2>/dev/null)"
done
'
}

do_rollback() {
  [ -f "$ROLLBACK_FILE" ] || { echo "Error: backup file not found: $ROLLBACK_FILE"; exit 1; }
  echo "=== Rolling Back Core Tweaks Using $ROLLBACK_FILE ==="

  local body
  body=$(cat << EOF
rm -rf "$MOD_DIR" /data/local/tmp/pixi3_tune.log
settings put global window_animation_scale 1
settings put global transition_animation_scale 1
settings put global animator_duration_scale 1
settings put global wifi_scan_always_enabled 1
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
  echo "Rollback complete. Reboot the tablet with: adb reboot"
}

install_adblock() {
  command -v curl >/dev/null 2>&1 || { echo "Error: curl is required on your PC for --adblock."; exit 1; }
  local tmp_raw tmp_clean entry_count
  tmp_raw=$(mktemp)
  tmp_clean=$(mktemp)
  trap 'rm -f "$tmp_raw" "$tmp_clean"' RETURN

  echo "=== [Adblock] Downloading hosts list from $HOSTS_URL ==="
  curl -fsSL "$HOSTS_URL" -o "$tmp_raw"
  {
    printf "127.0.0.1 localhost\n::1 localhost\n"
    tr -d '\r' < "$tmp_raw" | awk '
      /^[[:space:]]*(0\.0\.0\.0|127\.0\.0\.1)[[:space:]]+/ {
        host = $2
        if (host != "" && host != "localhost" && host != "localhost.localdomain" && host != "0.0.0.0" && host !~ /^#/) {
          print "0.0.0.0 " host
        }
      }
    ' | sort -u
  } > "$tmp_clean"

  entry_count=$(wc -l < "$tmp_clean")
  [ "$entry_count" -gt 10 ] || { echo "Error: hosts list looks empty ($entry_count lines). Aborting."; exit 1; }

  adb push "$tmp_clean" /data/local/tmp/pixi3_hosts.tmp >/dev/null
  run_root_script '
MOD=/data/adb/modules/hosts
mkdir -p "$MOD/system/etc"
cat << "PROP" > "$MOD/module.prop"
id=hosts
name=Systemless Hosts
version=1.0
versionCode=1
author=community
description=Magisk systemless hosts ad and tracker blocker
PROP
mv /data/local/tmp/pixi3_hosts.tmp "$MOD/system/etc/hosts"
chmod 644 "$MOD/system/etc/hosts"
chown 0:0 "$MOD/system/etc/hosts"
chcon u:object_r:system_file:s0 "$MOD/system/etc/hosts" 2>/dev/null || true
'
  echo "Systemless hosts installed ($entry_count lines). Reboot required for Magisk mount to activate."
}

remove_adblock() {
  echo "=== [Adblock] Removing $HOSTS_MOD ==="
  run_root_script "rm -rf '$HOSTS_MOD'"
  echo "Removed. Reboot to restore stock /system/etc/hosts."
}

swap_launcher() {
  local target="$1"
  local pkg=""

  echo "=== [Launcher Swap] Target: $target ==="
  if [ -f "$target" ]; then
    echo "Installing APK $target..."
    adb install -r "$target"
    if command -v aapt2 >/dev/null 2>&1; then
      pkg=$(aapt2 dump packagename "$target" 2>/dev/null || true)
    elif command -v aapt >/dev/null 2>&1; then
      pkg=$(aapt dump badging "$target" 2>/dev/null | awk -F"'" '/package: name=/{print $2; exit}')
    fi
    if [ -z "$pkg" ]; then
      echo "Installed third-party packages:"
      adb shell "pm list packages -3" | tr -d '\r' | sort
      read -r -p "Enter the installed launcher package name (e.g., fr.neamar.kiss): " pkg
    fi
  else
    pkg="$target"
  fi

  [ -n "$pkg" ] || { echo "Error: no launcher package specified."; exit 1; }
  [ "$pkg" != "com.android.launcher3" ] || { echo "Error: replacement cannot be com.android.launcher3."; exit 1; }

  if ! adb shell "pm list packages -e" | tr -d '\r' | grep -qx "package:$pkg"; then
    echo "Error: package '$pkg' is not installed/enabled. Aborting."
    exit 1
  fi

  local home_check
  home_check=$(adb shell "dumpsys package '$pkg'" | tr -d '\r' | grep -c "android.intent.category.HOME" || true)
  if [ "$home_check" -eq 0 ]; then
    echo "Error: '$pkg' does not declare a HOME launcher activity. Refusing to disable Launcher3."
    exit 1
  fi

  echo "Verified HOME launcher '$pkg'. Disabling stock Launcher3..."
  run_root_script "
pm disable-user --user 0 com.android.launcher3 2>/dev/null || true
pm disable-user --user 0 com.android.launcher3.overlay 2>/dev/null || true
am force-stop com.android.launcher3 2>/dev/null || true
"
  echo "Done. Press Home on the tablet to load '$pkg'."
}

restore_launcher() {
  echo "=== [Launcher] Re-enabling stock Launcher3 ==="
  run_root_script "
pm enable com.android.launcher3.overlay 2>/dev/null || true
pm enable com.android.launcher3 2>/dev/null || true
"
}

do_apply() {
  local ts backup_dir
  ts=$(date +%Y%m%d_%H%M%S)
  backup_dir="pixi3_backup_${ts}"
  mkdir -p "$backup_dir"

  echo "[1/5] Backing up enabled packages and existing boot scripts to ./$backup_dir ..."
  adb shell "pm list packages -e" | tr -d '\r' | sort > "$backup_dir/enabled_packages.txt"
  adb shell "pm list packages -d" | tr -d '\r' | sort > "$backup_dir/disabled_packages_before.txt"
  adb shell "su -c 'cat $OLD_SCRIPT'" 2>/dev/null | tr -d '\r' > "$backup_dir/99-fastbrowser.sh.bak" || true
  [ -s "$backup_dir/99-fastbrowser.sh.bak" ] || rm -f "$backup_dir/99-fastbrowser.sh.bak"

  echo "[2/5] Applying verified debloat list (protects com.google.android.webview & telephony)..."
  # Exact 78 packages already verified disabled on this 9010X + 12 unused Alcatel URL overlays
  local verified_bloat=(
    com.android.JrdSetupWizard2.overlay
    com.android.backupconfirm
    com.android.browser.overlay
    com.android.browser.provider
    com.android.calculator2
    com.android.calculator2.overlay
    com.android.calendar.overlay
    com.android.camera2.overlay
    com.android.contacts
    com.android.contacts.overlay
    com.android.deskclock
    com.android.dialer
    com.android.dialer.overlay
    com.android.email.overlay
    com.android.fmradio
    com.android.fmradio.overlay
    com.android.gallery3d
    com.android.gallery3d.overlay
    com.android.managedprovisioning
    com.android.mmi
    com.android.mms
    com.android.mms.overlay
    com.android.mms.service
    com.android.music.overlay
    com.android.musicfx
    com.android.musicvis
    com.android.onetimeinitializer
    com.android.partnerbrowsercustomizations
    com.android.partnerbrowsercustomizations.overlay
    com.android.providers.calendar
    com.android.providers.contacts
    com.android.providers.contacts.overlay
    com.android.providers.partnerbookmarks
    com.android.providers.partnerbookmarks.overlay
    com.android.providers.userdictionary
    com.android.quicksearchbox.overlay
    com.android.sharedstoragebackup
    com.android.soundrecorder
    com.android.soundrecorder.overlay
    com.android.stk
    com.android.stk.overlay
    com.android.wallpaper
    com.android.wallpapercropper
    com.goodix.rawdata
    com.google.android.GoogleCamera
    com.google.android.GoogleCamera.overlay
    com.google.android.androidforwork
    com.google.android.configupdater
    com.google.android.onetimeinitializer
    com.google.android.setupwizard
    com.jrdcom
    com.jrdcom.Elabel
    com.jrdcom.Elabel.overlay
    com.jrdcom.container1.overlay
    com.jrdcom.container2.overlay
    com.jrdcom.o2ideas.overlay
    com.jrdcom.setupwizard2
    com.jrdcom.urlreservedapp1.overlay
    com.jrdcom.urlreservedapp2.overlay
    com.jrdcom.urlreservedapp3.overlay
    com.jrdcom.urlreservedapp4.overlay
    com.jrdcom.urlreservedapp5.overlay
    com.jrdcom.urlreservedapp6.overlay
    com.jrdcom.urlreservedapp7.overlay
    com.jrdcom.urlreservedapp8.overlay
    com.jrdcom.urlreservedapp9.overlay
    com.jrdcom.urlreservedapp10.overlay
    com.jrdcom.urlreservedapp11.overlay
    com.jrdcom.urlreservedapp12.overlay
    com.mediatek.apst.target
    com.mediatek.atci.service
    com.mediatek.batterywarning
    com.mediatek.calendarimporter
    com.mediatek.dataprotection
    com.mediatek.engineermode
    com.mediatek.lbs.em2.ui
    com.mediatek.miravision.ui
    com.mediatek.nlpservice
    com.mediatek.omacp
    com.mediatek.providers.drm
    com.mediatek.schpwronoff
    com.mediatek.ygps
    com.tcl.fota.overlay
    com.tct.videoplayer
    com.tct.videoplayer.overlay
    com.tct.weather.overlay
    org.simalliance.openmobileapi.eseterminal
    org.simalliance.openmobileapi.service
    org.simalliance.openmobileapi.uicc1terminal
    org.simalliance.openmobileapi.uicc2terminal
  )

  # Standard Android 5.1 GApps caught automatically if they return after a factory reset
  # (NEVER includes com.google.android.webview)
  local gapps_on_reset=(
    com.android.vending
    com.android.chrome
    com.google.android.gms
    com.google.android.gsf
    com.google.android.gsf.login
    com.google.android.googlequicksearchbox
    com.google.android.gm
    com.google.android.youtube
    com.google.android.apps.maps
    com.google.android.apps.docs
    com.google.android.apps.photos
    com.google.android.apps.books
    com.google.android.apps.magazines
    com.google.android.apps.plus
    com.google.android.videos
    com.google.android.music
    com.google.android.talk
    com.google.android.play.games
    com.google.android.calendar
    com.google.android.tts
    com.google.android.feedback
    com.google.android.partnersetup
    com.google.android.backuptransport
    com.google.android.syncadapters.contacts
    com.google.android.syncadapters.calendar
    com.google.android.marvin.talkback
  )

  local targets=("${verified_bloat[@]}")
  [ "$KEEP_GOOGLE" -eq 0 ] && targets+=("${gapps_on_reset[@]}")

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
  # Also stop com.mediatek.nlpservice if it was still lingering in RAM
  debloat_script+=$'\n'"am force-stop com.mediatek.nlpservice 2>/dev/null || true"

  run_root_script "$debloat_script"

  echo "[3/5] Applying UI animation and Wi-Fi scan settings..."
  run_root_script '
settings put global window_animation_scale 0
settings put global transition_animation_scale 0
settings put global animator_duration_scale 0
settings put global wifi_scan_always_enabled 0
'

  echo "[4/5] Installing Magisk module ($MOD_DIR) and retiring old 99-fastbrowser.sh..."
  run_root_script '
MOD=/data/adb/modules/pixi3_speedup
mkdir -p "$MOD"

# Remove standalone 99-fastbrowser.sh so it does not race with module service.sh
rm -f /data/adb/service.d/99-fastbrowser.sh

cat << "PROP" > "$MOD/module.prop"
id=pixi3_speedup
name=Alcatel Pixi 3 (10) 3G MT8321 Performance Tuning
version=1.0
versionCode=1
author=community
description=Low-RAM profile, 512MB ZRAM, VM writeback, deadline I/O, interactive governor, and MTK HPS tuning
PROP

cat << "SYSPROP" > "$MOD/system.prop"
ro.config.low_ram=true
persist.logd.size=64K
SYSPROP

cat << "SVC" > "$MOD/service.sh"
#!/system/bin/sh
LOG=/data/local/tmp/pixi3_tune.log

BB=""
for p in /data/adb/magisk/busybox /sbin/.magisk/busybox/busybox /system/xbin/busybox; do
  [ -x "$p" ] && { BB="$p"; break; }
done
bb() {
  cmd="$1"; shift
  if [ -n "$BB" ]; then
    "$BB" "$cmd" "$@"
  else
    "$cmd" "$@"
  fi
}

while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done
sleep 12

{
  echo "=== Pixi 3 (10) 3G Tune Start: $(date) ==="

  # 1. Configure 512MB ZRAM if not already active at 512MB
  if [ -b /dev/block/zram0 ]; then
    CUR_SIZE=$(cat /sys/block/zram0/disksize 2>/dev/null)
    if ! bb grep -q "/dev/block/zram0" /proc/swaps 2>/dev/null || [ "$CUR_SIZE" != "536870912" ]; then
      bb swapoff /dev/block/zram0 2>/dev/null
      [ -w /sys/block/zram0/reset ] && echo 1 > /sys/block/zram0/reset 2>/dev/null
      [ -w /sys/block/zram0/disksize ] && echo 536870912 > /sys/block/zram0/disksize
      bb mkswap /dev/block/zram0 2>/dev/null
      bb swapon /dev/block/zram0 2>/dev/null
    fi
  fi

  # 2. VM & dirty writeback tuning
  [ -w /proc/sys/vm/page-cluster ] && echo 0 > /proc/sys/vm/page-cluster
  [ -w /proc/sys/vm/swappiness ] && echo 80 > /proc/sys/vm/swappiness
  [ -w /proc/sys/vm/vfs_cache_pressure ] && echo 100 > /proc/sys/vm/vfs_cache_pressure
  [ -w /proc/sys/vm/dirty_background_ratio ] && echo 5 > /proc/sys/vm/dirty_background_ratio
  [ -w /proc/sys/vm/dirty_ratio ] && echo 10 > /proc/sys/vm/dirty_ratio

  # 3. eMMC I/O scheduler (deadline avoids CFQ spinning-disk latency)
  if [ -d /sys/block/mmcblk0/queue ]; then
    bb grep -q deadline /sys/block/mmcblk0/queue/scheduler 2>/dev/null && echo deadline > /sys/block/mmcblk0/queue/scheduler
    [ -w /sys/block/mmcblk0/queue/read_ahead_kb ] && echo 128 > /sys/block/mmcblk0/queue/read_ahead_kb
    [ -w /sys/block/mmcblk0/queue/iostats ] && echo 0 > /sys/block/mmcblk0/queue/iostats 2>/dev/null
    [ -w /sys/block/mmcblk0/queue/add_random ] && echo 0 > /sys/block/mmcblk0/queue/add_random 2>/dev/null
  fi

  # 4. Interactive CPU governor (calibrated for MT8321/MT6580 604.5-1300MHz table)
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
    if echo "$FREQS" | bb grep -q "1001000" && echo "$FREQS" | bb grep -q "1209000"; then
      [ -w "$GOV/hispeed_freq" ] && echo 1001000 > "$GOV/hispeed_freq"
      [ -w "$GOV/target_loads" ] && echo "70 1001000:80 1209000:85" > "$GOV/target_loads"
    fi
  fi

  # 5. MediaTek HPS hotplug (wake all 4 cores on touch, faster ramp, preserve thermal/suspend)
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
  cat /proc/swaps 2>/dev/null
  echo "page-cluster=$(cat /proc/sys/vm/page-cluster 2>/dev/null) swappiness=$(cat /proc/sys/vm/swappiness 2>/dev/null) dirty_ratio=$(cat /proc/sys/vm/dirty_ratio 2>/dev/null)"
  echo "scheduler=$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null)"
  [ -n "$GOV" ] && echo "io_is_busy=$(cat "$GOV/io_is_busy" 2>/dev/null) go_hispeed_load=$(cat "$GOV/go_hispeed_load" 2>/dev/null) target_loads=$(cat "$GOV/target_loads" 2>/dev/null)"
  [ -d /proc/hps ] && echo "hps_boost=$(cat /proc/hps/input_boost_cpu_num 2>/dev/null) up=$(cat /proc/hps/up_threshold 2>/dev/null) down=$(cat /proc/hps/down_threshold 2>/dev/null)"
} > "$LOG" 2>&1
SVC

chmod 755 "$MOD/service.sh"
'

  echo "[5/5] Running one-shot fstrim on /cache and /data..."
  run_root_script '
if [ -x /data/adb/magisk/busybox ]; then
  /data/adb/magisk/busybox fstrim -v /cache 2>/dev/null || true
  /data/adb/magisk/busybox fstrim -v /data 2>/dev/null || true
fi
'
}

preflight
case "$MODE" in
  apply)
    do_apply
    [ "$DO_ADBLOCK" -eq 1 ]      && install_adblock
    [ "$REMOVE_ADBLOCK" -eq 1 ]  && remove_adblock
    [ -n "$SWAP_LAUNCHER" ]      && swap_launcher "$SWAP_LAUNCHER"
    [ "$RESTORE_LAUNCHER" -eq 1 ] && restore_launcher
    echo
    echo "Done! Reboot the tablet with 'adb reboot', wait ~35s after unlock, then run:"
    echo "  ./pixi3_optimize.sh --verify"
    ;;
  extras)
    [ "$DO_ADBLOCK" -eq 1 ]      && install_adblock
    [ "$REMOVE_ADBLOCK" -eq 1 ]  && remove_adblock
    [ -n "$SWAP_LAUNCHER" ]      && swap_launcher "$SWAP_LAUNCHER"
    [ "$RESTORE_LAUNCHER" -eq 1 ] && restore_launcher
    ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
esac
