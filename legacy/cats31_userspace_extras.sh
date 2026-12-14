#!/usr/bin/env bash
# CAT S31 Optional Userspace Speedups (Android 8.1.0 / Magisk)
# Run AFTER cats31_optimize.sh. Each feature is modular and reversible.

set -euo pipefail

HOSTS_MOD="/data/adb/modules/hosts"
DEFAULT_HOSTS_URL="https://adaway.org/hosts.txt"

DO_ADBLOCK=0
HOSTS_URL="$DEFAULT_HOSTS_URL"
REMOVE_ADBLOCK=0
DO_DEGOOGLE=0
RESTORE_GOOGLE=0
SWAP_LAUNCHER=""
RESTORE_LAUNCHER=0
SWAP_CHROME_SET=0
SWAP_CHROME_APK=""
RESTORE_CHROME=0

usage() {
  cat << 'EOF'
Usage: ./cats31_userspace_extras.sh [options]

Systemless Ad Blocking (zero background RAM):
  --adblock                 Install lightweight systemless hosts (AdAway list)
  --adblock-url <url>       Install systemless hosts from a custom hosts URL
  --remove-adblock          Remove Magisk systemless hosts module

Go Google-Free (keeps built-in WebView, Clock, Calendar, and cellular intact):
  --degoogle                Disable Play Services, GSF, Play Store, GMS integration, and Gmail
  --restore-google          Re-enable Google Play Services, GSF, Play Store, and Gmail

Swap Launcher (safe guarded):
  --swap-launcher <pkg|apk> Install .apk (if file) or verify installed HOME launcher,
                            compile it, and disable com.android.launcher3
  --restore-launcher        Re-enable com.android.launcher3

Swap Chrome (uses built-in Android 8.1 com.google.android.webview):
  --swap-chrome [apk]       Enables built-in com.google.android.webview (or installs optional APK),
                            verifies via dumpsys webviewupdate, then disables com.android.chrome
  --restore-chrome          Re-enable com.android.chrome

  -h, --help                Show this help
EOF
}

[ $# -eq 0 ] && { usage; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --adblock) DO_ADBLOCK=1 ;;
    --adblock-url)
      DO_ADBLOCK=1
      shift
      HOSTS_URL="${1:-}"
      [ -n "$HOSTS_URL" ] || { echo "Error: --adblock-url requires a URL."; exit 1; }
      ;;
    --remove-adblock) REMOVE_ADBLOCK=1 ;;
    --degoogle)       DO_DEGOOGLE=1 ;;
    --restore-google) RESTORE_GOOGLE=1 ;;
    --swap-launcher)
      shift
      SWAP_LAUNCHER="${1:-}"
      [ -n "$SWAP_LAUNCHER" ] || { echo "Error: --swap-launcher requires a package name or .apk path."; exit 1; }
      ;;
    --restore-launcher) RESTORE_LAUNCHER=1 ;;
    --swap-chrome)
      SWAP_CHROME_SET=1
      if [ $# -gt 1 ] && [[ "$2" != --* ]]; then
        shift
        SWAP_CHROME_APK="$1"
      fi
      ;;
    --restore-chrome) RESTORE_CHROME=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

run_root_script() {
  local script_content="$1"
  local local_tmp remote_tmp
  local_tmp=$(mktemp)
  remote_tmp="/data/local/tmp/_cats31_ext_$$.sh"
  printf '%s\n' "$script_content" > "$local_tmp"
  adb push "$local_tmp" "$remote_tmp" >/dev/null
  rm -f "$local_tmp"
  adb shell "su -c 'sh $remote_tmp'" | tr -d '\r'
  adb shell "rm -f '$remote_tmp'" >/dev/null 2>&1 || true
}

preflight() {
  command -v adb >/dev/null 2>&1 || { echo "Error: adb not found."; exit 1; }
  local dev_count uid
  dev_count=$(adb devices | awk 'NR>1 && $2=="device" {c++} END {print c+0}')
  [ "$dev_count" -eq 1 ] || { echo "Error: expected 1 authorized ADB device, found $dev_count."; exit 1; }
  uid=$(adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r\n')
  [ "$uid" = "0" ] || { echo "Error: Magisk root shell required."; exit 1; }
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
  [ "$entry_count" -gt 10 ] || { echo "Error: downloaded hosts file looks empty ($entry_count lines). Aborting."; exit 1; }

  adb push "$tmp_clean" /data/local/tmp/cats31_hosts.tmp >/dev/null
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
mv /data/local/tmp/cats31_hosts.tmp "$MOD/system/etc/hosts"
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

degoogle() {
  echo "=== [Degoogle] Disabling Play Services, GSF, Play Store, GMS integration, and Gmail ==="
  local google_core=(
    com.android.vending
    com.google.android.gms
    com.google.android.gmsintegration
    com.google.android.gsf
    com.google.android.configupdater
    com.google.android.syncadapters.contacts
    com.google.android.gm
  )
  local body='ENABLED=$(pm list packages -e)'
  for pkg in "${google_core[@]}"; do
    body+=$'\n'"if printf '%s\n' \"\$ENABLED\" | grep -qx 'package:$pkg'; then pm disable-user --user 0 '$pkg'; am force-stop '$pkg' 2>/dev/null || true; fi"
  done
  run_root_script "$body"
  echo "Google core services disabled (com.google.android.webview, DeskClock, and Calendar preserved)."
}

restore_google() {
  echo "=== [Degoogle] Re-enabling Google Play Services, GSF, Play Store, and Gmail ==="
  run_root_script '
for pkg in com.google.android.gsf com.google.android.gms com.google.android.gmsintegration com.android.vending com.google.android.configupdater com.google.android.syncadapters.contacts com.google.android.gm; do
  pm enable "$pkg" 2>/dev/null || true
done
'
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

  echo "Verified HOME launcher '$pkg'. Compiling and disabling stock Launcher3..."
  run_root_script "
cmd package compile -m speed -f '$pkg' 2>/dev/null || true
pm disable-user --user 0 com.android.launcher3 2>/dev/null || true
am force-stop com.android.launcher3 2>/dev/null || true
"
  echo "Done. Press Home on the phone to load '$pkg'."
}

restore_launcher() {
  echo "=== [Launcher] Re-enabling stock Launcher3 ==="
  run_root_script "pm enable com.android.launcher3 2>/dev/null || true"
}

swap_chrome() {
  local wv_apk="$1"
  echo "=== [Chrome Swap] Switching to Standalone Android System WebView ==="

  if [ -n "$wv_apk" ]; then
    [ -f "$wv_apk" ] || { echo "Error: WebView APK not found: $wv_apk"; exit 1; }
    echo "Installing WebView APK ($wv_apk)..."
    adb install -r "$wv_apk"
    sleep 2
  fi

  # Enable built-in com.google.android.webview first (preinstalled on CAT S31 Android 8.1)
  run_root_script 'pm enable com.google.android.webview 2>/dev/null || true'
  sleep 1

  local wv_dump alt_wv
  wv_dump=$(adb shell dumpsys webviewupdate 2>/dev/null | tr -d '\r')
  alt_wv=$(printf '%s\n' "$wv_dump" | awk '
    /Valid package/ && $0 !~ /com\.android\.chrome/ { print; found=1 }
    END { if (!found) exit 1 }
  ' || true)

  if [ -z "$alt_wv" ]; then
    echo "ABORTED: No valid non-Chrome WebView provider reported by dumpsys webviewupdate."
    printf '%s\n' "$wv_dump"
    exit 1
  fi

  echo "Verified standalone WebView provider:"
  printf '%s\n' "$alt_wv"
  echo "Disabling com.android.chrome..."
  run_root_script '
pm disable-user --user 0 com.android.chrome
am force-stop com.android.chrome 2>/dev/null || true
'
  sleep 2

  local current_wv
  current_wv=$(adb shell dumpsys webviewupdate 2>/dev/null | tr -d '\r')
  printf '%s\n' "$current_wv" | grep -E "Current WebView package|Valid package"

  if printf '%s\n' "$current_wv" | grep -q "Current WebView package.*null"; then
    echo "WARNING: Current WebView package is null! Re-enabling Chrome for safety..."
    run_root_script 'pm enable com.android.chrome'
    exit 1
  fi
}

restore_chrome() {
  echo "=== [Chrome] Re-enabling com.android.chrome ==="
  run_root_script "pm enable com.android.chrome"
}

preflight
[ "$DO_ADBLOCK" -eq 1 ]      && install_adblock
[ "$REMOVE_ADBLOCK" -eq 1 ]  && remove_adblock
[ "$DO_DEGOOGLE" -eq 1 ]     && degoogle
[ "$RESTORE_GOOGLE" -eq 1 ]  && restore_google
[ -n "$SWAP_LAUNCHER" ]      && swap_launcher "$SWAP_LAUNCHER"
[ "$RESTORE_LAUNCHER" -eq 1 ] && restore_launcher
[ "$SWAP_CHROME_SET" -eq 1 ] && swap_chrome "$SWAP_CHROME_APK"
[ "$RESTORE_CHROME" -eq 1 ]  && restore_chrome
