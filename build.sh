#!/usr/bin/env bash
# Build DroidTune release artifacts:
#   1. dist/droidtune-module-v<ver>.zip  (Magisk / KernelSU / APatch flashable module)
#   2. dist/DroidTune-v<ver>.apk         (Universal Android APK wrapping engine + agy + Gemini fallback)
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="$ROOT_DIR/dist"
VER=$(sed -n 's/^version=v\?//p' "$ROOT_DIR/module/module.prop" | head -n 1)
VER=${VER:-1.0.0}

BUILD_MOD=1
BUILD_APK=1
PRINT_PATH=0

while [ $# -gt 0 ]; do
  case "$1" in
    --module-only) BUILD_APK=0 ;;
    --apk-only)    BUILD_MOD=0 ;;
    --print-path)  PRINT_PATH=1 ;;
    -h | --help)
      echo "Usage: ./build.sh [--module-only | --apk-only] [--print-path]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

mkdir -p "$DIST_DIR"

if [ "$BUILD_MOD" = 1 ]; then
  MOD_ZIP="$DIST_DIR/droidtune-module-v${VER}.zip"
  rm -f "$MOD_ZIP"
  if command -v zip >/dev/null 2>&1; then
    (cd "$ROOT_DIR/module" && zip -qr "$MOD_ZIP" .)
  else
    python3 - "$ROOT_DIR/module" "$MOD_ZIP" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
    for root, _, files in os.walk(src):
        for fn in sorted(files):
            full = os.path.join(root, fn)
            rel = os.path.relpath(full, src)
            zf.write(full, rel)
PY
  fi
  if [ "$PRINT_PATH" = 1 ]; then
    echo "$MOD_ZIP"
  else
    echo "Built module zip: $MOD_ZIP ($(du -h "$MOD_ZIP" | cut -f1))"
  fi
fi

if [ "$BUILD_APK" = 1 ]; then
  APK_OUT="$DIST_DIR/DroidTune-v${VER}.apk"
  GRADLE_BIN="gradle"
  [ -x "$ROOT_DIR/app/gradlew" ] && GRADLE_BIN="$ROOT_DIR/app/gradlew"
  (cd "$ROOT_DIR/app" && "$GRADLE_BIN" --no-daemon assembleRelease)
  BUILT_APK=$(find "$ROOT_DIR/app/app/build/outputs/apk/release" -maxdepth 1 -name '*.apk' -print 2>/dev/null | head -n 1 || true)
  [ -f "$BUILT_APK" ] || { echo "Error: release APK not found after Gradle build" >&2; exit 1; }
  cp "$BUILT_APK" "$APK_OUT"
  if [ "$PRINT_PATH" = 1 ]; then
    echo "$APK_OUT"
  else
    echo "Built Android APK: $APK_OUT ($(du -h "$APK_OUT" | cut -f1))"
  fi
fi
