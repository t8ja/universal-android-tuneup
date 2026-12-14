#!/usr/bin/env bash
# Lenovo TB-7304F Optional Userspace Speedups
# Run AFTER tb7304f_optimize.sh. Each feature is modular and reversible.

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
SWAP_CHROME=""
SWAP_CHROME_SET=0
RESTORE_CHROME=0

usage() {
  cat << 'EOF'
Usage: ./tb7304f_userspace_extras.sh [options]

Systemless Ad Blocking (zero background RAM):
  --adblock                 Install lightweight systemless hosts (AdAway list)
  --adblock-url <url>       Install systemless hosts from a custom hosts URL
  --remove-adblock          Remove the Magisk systemless hosts module

Go Google-Free:
  --degoogle                Disable Play Services, GSF, Play Store, and Gmail
  --restore-google          Re-enable Google Play Services, GSF, Play Store, and Gmail

Swap Launcher (safe guarded):
  --swap-launcher <pkg|apk> Install .apk (if file) or verify installed package, compile it,
                            and disable com.lenovo.launcher
  --restore-launcher        Re-enable com.lenovo.launcher

Swap Chrome (WebView-safe guarded):
  --swap-chrome [webview.apk]
                            Optional: install standalone WebView APK first. Verifies Android 7.0
                            accepts a non-Chrome WebView via dumpsys before disabling Chrome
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
        SWAP_CHROME="$1"
      fi
      ;;
    --restore-chrome) RESTORE_CHROME=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

preflight() {
  command -v adb >/dev/null 2>&1 || { echo "Error: adb not found."; exit 1; }
  local dev_count uid
  dev_count=$(adb devices | awk 'NR>1 && $2=="device" {c++} END {print c+0}')
  [ "$dev_count" -eq 1 ] || { echo "Error: expected 1 authorized ADB device, found $dev_count."; exit 1; }
  uid=$(adb shell su -c "id -u" 2>/dev/null | tr -d '\r\n')
  [ "$uid" = "0" ] || { echo "Error: Magisk root shell required."; exit 1; }
}

install_adblock() {
  command -v curl >/dev/null 2>&1 || { echo "Error: curl is required on your PC for --adblock."; exit 1; }
  local tmp_raw tmp_clean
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

  local entry_count
  entry_count=$(wc -l < "$tmp_clean")
  [ "$entry_count" -gt 10 ] || { echo "Error: downloaded hosts file looks empty ($entry_count lines). Aborting."; exit 1; }
  echo "Prepared $entry_count entries. Pushing to Magisk systemless hosts module..."

  adb push "$tmp_clean" /data/local/tmp/hosts.tmp >/dev/null

  adb shell su -c sh << 'EOF'
MOD=/data/adb/modules/hosts
mkdir -p "$MOD/system/etc"

cat << 'PROP' > "$MOD/module.prop"
id=hosts
name=Systemless Hosts
version=1.0
versionCode=1
author=community
description=Magisk systemless hosts ad and tracker blocker
PROP

mv /data/local/tmp/hosts.tmp "$MOD/system/etc/hosts"
chmod 644 "$MOD/system/etc/hosts"
chown 0:0 "$MOD/system/etc/hosts"
chcon u:object_r:system_file:s0 "$MOD/system/etc/hosts" 2>/dev/null || true
EOF

  echo "Systemless hosts installed ($entry_count lines). Reboot required for Magisk mount to take effect."
}

remove_adblock() {
  echo "=== [Adblock] Removing $HOSTS_MOD ==="
  adb shell su -c "rm -rf '$HOSTS_MOD'"
  echo "Removed. Reboot to restore stock /system/etc/hosts."
}

degoogle() {
  echo "=== [Degoogle] Disabling Google Play Services, GSF, Play Store, and Gmail ==="
  local google_core=(
    com.android.vending
    com.google.android.gms
    com.google.android.gsf
    com.google.android.gsf.login
    com.google.android.configupdater
    com.google.android.gm
  )
  {
    echo 'ENABLED=$(pm list packages -e)'
    for pkg in "${google_core[@]}"; do
      printf 'printf "%%s\\n" "$ENABLED" | grep -qx "package:%s" && pm disable-user --user 0 "%s"\n' "$pkg" "$pkg"
    done
  } | adb shell su -c sh
  echo "Google core services disabled. (Tip: use F-Droid or Aurora Store for apps.)"
}

restore_google() {
  echo "=== [Degoogle] Re-enabling Google Play Services, GSF, Play Store, and Gmail ==="
  adb shell su -c sh << 'EOF'
for pkg in com.google.android.gsf com.google.android.gsf.login com.google.android.gms com.android.vending com.google.android.configupdater com.google.android.gm; do
  pm enable "$pkg" 2>/dev/null || true
done
EOF
}

swap_launcher() {
  local target="$1"
  local pkg=""

  echo "=== [Launcher Swap] Target: $target ==="
  if [ -f "$target" ]; then
    echo "Installing APK $target..."
    adb install -r "$target"
    # Detect newly installed package name using aapt/aapt2 if available, otherwise ask/inspect
    if command -v aapt2 >/dev/null 2>&1; then
      pkg=$(aapt2 dump packagename "$target" 2>/dev/null || true)
    elif command -v aapt >/dev/null 2>&1; then
      pkg=$(aapt dump badging "$target" 2>/dev/null | awk -F"'" '/package: name=/{print $2; exit}')
    fi
    if [ -z "$pkg" ]; then
      echo "APK installed. Listing third-party packages so you can pass the exact package name:"
      adb shell pm list packages -3 | tr -d '\r' | sort
      read -r -p "Enter the installed launcher package name (e.g., fr.neamar.kiss): " pkg
    fi
  else
    pkg="$target"
  fi

  [ -n "$pkg" ] || { echo "Error: no launcher package name specified."; exit 1; }
  if [ "$pkg" = "com.lenovo.launcher" ]; then
    echo "Error: replacement package cannot be com.lenovo.launcher."
    exit 1
  fi

  if ! adb shell pm list packages -e | tr -d '\r' | grep -qx "package:$pkg"; then
    echo "Error: package '$pkg' is not installed/enabled on the tablet. Aborting to prevent losing your home screen."
    exit 1
  fi

  # Verify the target package actually declares a HOME launcher activity
  local home_check
  home_check=$(adb shell "dumpsys package '$pkg'" | tr -d '\r' | grep -c "android.intent.category.HOME" || true)
  if [ "$home_check" -eq 0 ]; then
    echo "Error: '$pkg' does not advertise a HOME launcher activity. Refusing to disable Lenovo Launcher."
    exit 1
  fi

  echo "Verified valid HOME launcher '$pkg'. Compiling and disabling Lenovo Launcher..."
  adb shell su -c sh << EOF
cmd package compile -m speed -f "$pkg" 2>/dev/null || true
pm disable-user --user 0 com.lenovo.launcher 2>/dev/null || true
pm disable-user --user 0 com.lenovo.launcher.provider 2>/dev/null || true
EOF
  echo "Done. Press the Home button on the tablet; '$pkg' will load automatically."
}

restore_launcher() {
  echo "=== [Launcher] Re-enabling Lenovo Launcher ==="
  adb shell su -c sh << 'EOF'
pm enable com.lenovo.launcher.provider 2>/dev/null || true
pm enable com.lenovo.launcher 2>/dev/null || true
EOF
}

swap_chrome() {
  local wv_apk="$1"
  echo "=== [Chrome Swap] Checking WebView Safety ==="

  if [ -n "$wv_apk" ]; then
    [ -f "$wv_apk" ] || { echo "Error: WebView APK not found: $wv_apk"; exit 1; }
    echo "Installing standalone WebView APK ($wv_apk)..."
    adb install -r "$wv_apk"
    sleep 2
  fi

  local wv_dump alt_wv wv_pkg=""
  wv_dump=$(adb shell dumpsys webviewupdate 2>/dev/null | tr -d '')

  if [ -n "$wv_dump" ]; then
    # Android 8.0+ path: dumpsys webviewupdate lists valid providers directly
    alt_wv=$(printf '%s
' "$wv_dump" | awk '
      /Valid package/ && $0 !~ /com\.android\.chrome/ { print; found=1 }
      END { if (!found) exit 1 }
    ' || true)
    if [ -z "$alt_wv" ]; then
      echo "ABORTED: No valid non-Chrome WebView provider registered in dumpsys webviewupdate."
      printf '%s
' "$wv_dump"
      exit 1
    fi
    echo "Verified valid standalone WebView provider:"
    printf '%s
' "$alt_wv"
    adb shell su -c "pm disable-user --user 0 com.android.chrome"
    sleep 2
    adb shell dumpsys webviewupdate | tr -d '' | grep -E "Current WebView package|Valid package"
    return
  fi

  # Android 7.0 path: dumpsys webviewupdate is empty; check installed standalone packages directly
  echo "Note: dumpsys webviewupdate is empty (normal on Android 7.0). Checking installed WebView packages..."
  local all_pkgs
  all_pkgs=$(adb shell pm list packages -u | tr -d '')
  for candidate in com.google.android.webview com.android.webview; do
    if printf '%s
' "$all_pkgs" | grep -qx "package:$candidate"; then
      wv_pkg="$candidate"
      break
    fi
  done

  if [ -z "$wv_pkg" ]; then
    echo "ABORTED: Neither com.google.android.webview nor com.android.webview is installed."
    echo "Supply an Android 7.0 arm64 WebView APK (e.g., v119) and re-run:"
    echo "  ./tb7304f_userspace_extras.sh --swap-chrome /path/to/webview.apk"
    exit 1
  fi

  echo "Found standalone WebView package: $wv_pkg"
  echo "Enabling $wv_pkg and disabling com.android.chrome..."
  adb shell su -c sh << EOF
pm enable "$wv_pkg" 2>/dev/null || true
pm disable-user --user 0 com.android.chrome
EOF
  sleep 2

  if ! adb shell pm list packages -e | tr -d '' | grep -qx "package:$wv_pkg"; then
    echo "WARNING: $wv_pkg did not stay enabled after disabling Chrome. Re-enabling Chrome for safety..."
    adb shell su -c "pm enable com.android.chrome"
    exit 1
  fi

  echo "Chrome disabled and $wv_pkg is active."
  echo "Global webview_provider=$(adb shell settings get global webview_provider | tr -d '')"
  echo "Confirm in Settings - Developer options - WebView implementation that Android System WebView is selected."
}

restore_chrome() {
  echo "=== [Chrome] Re-enabling com.android.chrome ==="
  adb shell su -c "pm enable com.android.chrome"
}

preflight
[ "$DO_ADBLOCK" -eq 1 ]      && install_adblock
[ "$REMOVE_ADBLOCK" -eq 1 ]  && remove_adblock
[ "$DO_DEGOOGLE" -eq 1 ]     && degoogle
[ "$RESTORE_GOOGLE" -eq 1 ]  && restore_google
[ -n "$SWAP_LAUNCHER" ]      && swap_launcher "$SWAP_LAUNCHER"
[ "$RESTORE_LAUNCHER" -eq 1 ] && restore_launcher
[ "$SWAP_CHROME_SET" -eq 1 ] && swap_chrome "$SWAP_CHROME"
[ "$RESTORE_CHROME" -eq 1 ]  && restore_chrome
