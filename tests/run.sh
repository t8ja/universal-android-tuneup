#!/usr/bin/env bash
# DroidTune automated test suite
# Runs across dash, mksh, and busybox sh over 5 realistic device fixtures,
# plus safety guard, adaptation retention, benchmark diff, UAD-ng, and mock-adb tests.
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOD_SH="$ROOT_DIR/module/droidtune.sh"
STUB_BIN="$ROOT_DIR/tests/bin"
FX_DIR="$ROOT_DIR/tests/fixtures"

PASS=0
FAIL=0

ok() {
  PASS=$((PASS + 1))
  printf '  [PASS] %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
  local label="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then
    ok "$label ($got)"
  else
    fail "$label: got='$got', want='$want'"
  fi
}

assert_contains() {
  local label="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -Fq "$needle"; then
    ok "$label"
  else
    fail "$label: missing '$needle'"
  fi
}

make_sandbox() {
  local fx="$1"
  local tmp
  tmp=$(mktemp -d)
  cp -r "$FX_DIR/$fx/." "$tmp/"
  printf '%s' "$tmp"
}

run_shell_cmd() {
  local sh_bin="$1" dt_root="$2"
  shift 2
  env DT_ROOT="$dt_root" DT_TEST=1 DT_STATE="$dt_root/data/adb/droidtune" \
    PATH="$STUB_BIN:$PATH" \
    "$sh_bin" "$MOD_SH" "$@"
}

# Detect available POSIX shells
SHELLS=()
for s in dash mksh "busybox sh"; do
  bin="${s%% *}"
  command -v "$bin" >/dev/null 2>&1 && SHELLS+=("$s")
done
[ ${#SHELLS[@]} -gt 0 ] || SHELLS=("sh")

echo "=== 1. Multi-Shell Syntax Check ==="
for f in "$ROOT_DIR"/module/lib/*.sh "$ROOT_DIR"/module/droidtune.sh "$ROOT_DIR"/module/service.sh \
         "$ROOT_DIR"/module/post-fs-data.sh "$ROOT_DIR"/module/uninstall.sh "$ROOT_DIR"/module/action.sh \
         "$ROOT_DIR"/module/system/bin/droidtune; do
  for sh_cmd in "${SHELLS[@]}"; do
    # shellcheck disable=SC2086
    if $sh_cmd -n "$f" 2>/dev/null; then
      :
    else
      fail "syntax error in $f under $sh_cmd"
    fi
  done
done
bash -n "$ROOT_DIR/droidtune" "$ROOT_DIR/build.sh" "$ROOT_DIR"/legacy/*.sh
ok "all shell scripts pass syntax checks under: ${SHELLS[*]} + bash"

echo "=== 2. Device Fixture Tests (across ${SHELLS[*]}) ==="
for sh_cmd in "${SHELLS[@]}"; do
  sh_exec() {
    local dt_root="$1"; shift
    # shellcheck disable=SC2086
    env DT_ROOT="$dt_root" DT_TEST=1 DT_STATE="$dt_root/data/adb/droidtune" \
      PATH="$STUB_BIN:$PATH" $sh_cmd "$MOD_SH" "$@"
  }

  echo "--- Shell: $sh_cmd ---"

  # ---- Fixture A: Lenovo TB-7304F ----
  sb=$(make_sandbox tb7304f)
  det=$(sh_exec "$sb" detect)
  assert_contains "tb7304f ($sh_cmd): vendor=mediatek" "$det" "DT_SOC_VENDOR=mediatek"
  assert_contains "tb7304f ($sh_cmd): ram_gb=1" "$det" "DT_RAM_GB=1"
  assert_contains "tb7304f ($sh_cmd): profile matched" "$det" "DT_DEVICE_PROFILE=lenovo-tb7304f.conf"

  det_json=$(sh_exec "$sb" detect --json)
  python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); assert d["soc"]["vendor"]=="mediatek" and d["memory"]["ram_class_gb"]==1' <<<"$det_json" \
    && ok "tb7304f ($sh_cmd): detect --json valid" || fail "tb7304f ($sh_cmd): detect --json invalid"

  sh_exec "$sb" props >/dev/null
  sh_exec "$sb" apply >/dev/null
  assert_eq "tb7304f ($sh_cmd): page-cluster=0" "$(tr -d '\n' <"$sb/proc/sys/vm/page-cluster")" "0"
  assert_eq "tb7304f ($sh_cmd): swappiness=80" "$(tr -d '\n' <"$sb/proc/sys/vm/swappiness")" "80"
  assert_eq "tb7304f ($sh_cmd): dirty_bg=5" "$(tr -d '\n' <"$sb/proc/sys/vm/dirty_background_ratio")" "5"
  assert_eq "tb7304f ($sh_cmd): dirty_ratio=10" "$(tr -d '\n' <"$sb/proc/sys/vm/dirty_ratio")" "10"
  assert_eq "tb7304f ($sh_cmd): minfree 1GB" "$(tr -d '\n' <"$sb/sys/module/lowmemorykiller/parameters/minfree")" "6144,8192,12288,16384,24576,36864"
  assert_eq "tb7304f ($sh_cmd): scheduler=deadline" "$(tr -d '\n' <"$sb/sys/block/mmcblk0/queue/scheduler")" "deadline"
  assert_eq "tb7304f ($sh_cmd): read_ahead=128" "$(tr -d '\n' <"$sb/sys/block/mmcblk0/queue/read_ahead_kb")" "128"
  assert_eq "tb7304f ($sh_cmd): interactive hispeed=1040000" "$(tr -d '\n' <"$sb/sys/devices/system/cpu/cpufreq/interactive/hispeed_freq")" "1040000"
  assert_eq "tb7304f ($sh_cmd): HPS boost=4" "$(tr -d '\n' <"$sb/proc/hps/input_boost_cpu_num")" "4"
  assert_contains "tb7304f ($sh_cmd): low_ram=true" "$(cat "$sb/props")" "ro.config.low_ram=true"

  # Drift & enforce test
  printf '3\n' >"$sb/proc/sys/vm/page-cluster"
  sh_exec "$sb" enforce >/dev/null
  assert_eq "tb7304f ($sh_cmd): enforce fixes drifted page-cluster" "$(tr -d '\n' <"$sb/proc/sys/vm/page-cluster")" "0"

  # Live rollback test
  sh_exec "$sb" restore-kernel >/dev/null
  assert_eq "tb7304f ($sh_cmd): restore restores page-cluster=3" "$(tr -d '\n' <"$sb/proc/sys/vm/page-cluster")" "3"
  assert_eq "tb7304f ($sh_cmd): restore restores swappiness=60" "$(tr -d '\n' <"$sb/proc/sys/vm/swappiness")" "60"
  rm -rf "$sb"

  # ---- Fixture B: Samsung S10e (Exynos 9820, Evolution X 11.11 / Android 16) ----
  sb=$(make_sandbox s10e_evox)
  det=$(sh_exec "$sb" detect)
  assert_contains "s10e ($sh_cmd): rom=evolution" "$det" "DT_ROM=evolution"
  assert_contains "s10e ($sh_cmd): soc=exynos" "$det" "DT_SOC_VENDOR=exynos"
  assert_contains "s10e ($sh_cmd): eas=1" "$det" "DT_EAS=1"
  assert_contains "s10e ($sh_cmd): perf_hal=libperfmgr" "$det" "DT_PERF_HAL=libperfmgr"

  det_json=$(sh_exec "$sb" detect --json)
  python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); assert d["droidtune"]["native_agy_capable"]==1 and d["power_hal"]["type"]=="libperfmgr"' <<<"$det_json" \
    && ok "s10e ($sh_cmd): native_agy_capable=1 & HAL parsed in JSON" || fail "s10e ($sh_cmd): JSON check failed"

  # Also verify HAL-owned path is skipped even if a custom device_hook.sh attempts to write it!
  mkdir -p "$sb/data/adb/droidtune"
  cat >"$sb/data/adb/droidtune/device_hook.sh" <<'HOOK'
#!/system/bin/sh
want sched /dev/stune/top-app/schedtune.boost 25 "should be skipped because HAL owns it"
HOOK
  sh_exec "$sb" apply >/dev/null
  assert_eq "s10e ($sh_cmd): swappiness stays 160 (SSWAP preserved)" "$(tr -d '\n' <"$sb/proc/sys/vm/swappiness")" "160"
  assert_eq "s10e ($sh_cmd): page-cluster=0" "$(tr -d '\n' <"$sb/proc/sys/vm/page-cluster")" "0"
  assert_eq "s10e ($sh_cmd): mq-deadline untouched" "$(tr -d '\n' <"$sb/sys/block/sda/queue/scheduler")" "[mq-deadline] kyber none"
  assert_eq "s10e ($sh_cmd): UFS read_ahead 512->128" "$(tr -d '\n' <"$sb/sys/block/sda/queue/read_ahead_kb")" "128"
  assert_eq "s10e ($sh_cmd): EAS schedutil untouched in balanced" "$(tr -d '\n' <"$sb/sys/devices/system/cpu/cpufreq/policy0/schedutil/up_rate_limit_us")" "2000"
  assert_eq "s10e ($sh_cmd): Power HAL owned schedtune.boost skipped" "$(tr -d '\n' <"$sb/dev/stune/top-app/schedtune.boost")" "10"
  rm -rf "$sb"

  # ---- Fixture C: CAT S31 (MSM8909, Android 8.1, 2GB, 32-bit, lzo->lz4) ----
  sb=$(make_sandbox cats31)
  sh_exec "$sb" props >/dev/null
  sh_exec "$sb" apply >/dev/null
  assert_eq "cats31 ($sh_cmd): ZRAM switched to lz4" "$(tr -d '\n' <"$sb/sys/block/zram0/comp_algorithm")" "lz4"
  assert_eq "cats31 ($sh_cmd): ZRAM resized to 512M" "$(tr -d '\n' <"$sb/sys/block/zram0/disksize")" "512M"
  assert_eq "cats31 ($sh_cmd): swappiness=60" "$(tr -d '\n' <"$sb/proc/sys/vm/swappiness")" "60"
  assert_eq "cats31 ($sh_cmd): core_ctl min_cpus=4" "$(tr -d '\n' <"$sb/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")" "4"
  assert_eq "cats31 ($sh_cmd): core_ctl offline_delay=2000" "$(tr -d '\n' <"$sb/sys/devices/system/cpu/cpu0/core_ctl/offline_delay_ms")" "2000"
  ! grep -q '^ro.config.low_ram=true$' "$sb/props" && ok "cats31 ($sh_cmd): low_ram NOT forced on 2GB" || fail "cats31 ($sh_cmd): low_ram wrongly set"
  rm -rf "$sb"

  # ---- Fixture D: Alcatel Pixi 3 9010X (Android 5.1, 1GB, inactive zram) ----
  sb=$(make_sandbox pixi3)
  sh_exec "$sb" props >/dev/null
  sh_exec "$sb" apply >/dev/null
  assert_eq "pixi3 ($sh_cmd): ZRAM activated at 512M" "$(tr -d '\n' <"$sb/sys/block/zram0/disksize")" "512M"
  assert_eq "pixi3 ($sh_cmd): HPS boost=4" "$(tr -d '\n' <"$sb/proc/hps/input_boost_cpu_num")" "4"
  assert_contains "pixi3 ($sh_cmd): low_ram=true" "$(cat "$sb/props")" "ro.config.low_ram=true"
  rm -rf "$sb"

  # ---- Fixture E: Modern GKI 6.1 Android 15 (MGLRU + PSI + backing_dev) ----
  sb=$(make_sandbox gki_modern)
  sh_exec "$sb" props >/dev/null
  sh_exec "$sb" apply >/dev/null
  assert_eq "gki ($sh_cmd): MGLRU enabled" "$(tr -d '\n' <"$sb/sys/kernel/mm/lru_gen/enabled")" "y"
  assert_contains "gki ($sh_cmd): ro.lmk.use_psi=true" "$(cat "$sb/props")" "ro.lmk.use_psi=true"
  assert_eq "gki ($sh_cmd): ZRAM with backing_dev untouched" "$(tr -d '\n' <"$sb/sys/block/zram0/comp_algorithm")" "[lzo-rle] lz4 zstd"
  rm -rf "$sb"
done

echo "=== 3. Hard Safety Guard, Adaptation Retention & Benchmark Diff ==="
sb=$(make_sandbox s10e_evox)
mkdir -p "$sb/data/adb/droidtune"

# Malicious thermal hook must be blocked!
cat >"$sb/data/adb/droidtune/device_hook.sh" <<'HOOK'
#!/system/bin/sh
want thermal /sys/class/thermal/thermal_zone0/trip_point_0_temp 99000 "evil"
HOOK
if env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" adapt validate >/dev/null 2>&1; then
  fail "safety guard failed to block thermal hook"
else
  ok "adapt validate rejected thermal write hook"
fi
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" apply >/dev/null 2>&1
assert_eq "thermal trip point completely untouched" "$(tr -d '\n' <"$sb/sys/class/thermal/thermal_zone0/trip_point_0_temp")" "85000"

# Valid retained adaptation persists & applies
rm -f "$sb/data/adb/droidtune/device_hook.sh"
cat >"$sb/data/adb/droidtune/device_adaptation.conf" <<'CONF'
READ_AHEAD_KB='256'
TUNE_NET='1'
CONF
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" adapt validate >/dev/null
ok "valid device_adaptation.conf accepted"

# Before/After benchmark & diff test
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" bench before "$sb/before.json" --fast >/dev/null
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" apply >/dev/null
assert_eq "retained adaptation READ_AHEAD_KB=256 applied" "$(tr -d '\n' <"$sb/sys/block/sda/queue/read_ahead_kb")" "256"
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" bench after "$sb/after.json" --fast >/dev/null
diff_json=$(env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" diff "$sb/before.json" "$sb/after.json" --json)
python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); assert d["deltas"]["page_cluster"]["after"]=="0" and d["deltas"]["read_ahead_kb"]["after"]=="256"' <<<"$diff_json" \
  && ok "before/after bench & diff --json valid" || fail "bench diff JSON invalid"
rm -rf "$sb"

echo "=== 4. Dynamic Protected Package Safety Test ==="
sb=$(make_sandbox tb7304f)
cat >"$sb/.stub_pkgs_en" <<'PKGS'
com.android.systemui
com.android.launcher3
com.topjohnwu.magisk
com.droidtune.app
com.google.android.webview
com.android.egg
com.lenovo.ue.device
PKGS
mkdir -p "$sb/data/adb/droidtune"
printf "EXTRA_DEBLOAT='com.android.systemui com.android.launcher3 com.topjohnwu.magisk com.droidtune.app'\n" >"$sb/data/adb/droidtune/config.conf"
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" debloat >/dev/null
assert_contains "systemui protected" "$(cat "$sb/.stub_pkgs_en")" "com.android.systemui"
assert_contains "active launcher protected" "$(cat "$sb/.stub_pkgs_en")" "com.android.launcher3"
assert_contains "magisk protected" "$(cat "$sb/.stub_pkgs_en")" "com.topjohnwu.magisk"
assert_contains "droidtune apk protected" "$(cat "$sb/.stub_pkgs_en")" "com.droidtune.app"
assert_contains "bloat com.android.egg disabled" "$(cat "$sb/.stub_pkgs_dis")" "com.android.egg"
assert_contains "OEM bloat com.lenovo.ue.device disabled" "$(cat "$sb/.stub_pkgs_dis")" "com.lenovo.ue.device"
env DT_ROOT="$sb" DT_TEST=1 DT_STATE="$sb/data/adb/droidtune" PATH="$STUB_BIN:$PATH" sh "$MOD_SH" undebloat >/dev/null
assert_contains "undebloat re-enabled com.android.egg" "$(cat "$sb/.stub_pkgs_en")" "com.android.egg"
rm -rf "$sb"

echo "=== 5. UAD-ng Recommended Verification for aosp-safe.txt ==="
UAD_FILE="$HOME/research/uad_lists.json"
if [ -r "$UAD_FILE" ]; then
  python3 - "$ROOT_DIR/module/lists/aosp-safe.txt" "$UAD_FILE" <<'PY' && ok "every entry in aosp-safe.txt is UAD-ng Recommended" || fail "aosp-safe.txt has non-Recommended entry"
import json, sys
uad = json.load(open(sys.argv[2]))
bad = []
for ln in open(sys.argv[1]):
    p = ln.split("#", 1)[0].strip()
    if not p: continue
    info = uad.get(p)
    if not info or info.get("removal") != "Recommended":
        bad.append((p, info.get("removal") if info else "MISSING"))
if bad:
    print("Non-Recommended entries:", bad, file=sys.stderr)
    sys.exit(1)
PY
else
  echo "  [SKIP] UAD-ng local cache not present (optional in CI)"
fi

echo "=== 6. Mock-ADB Integration Test for PC-side ./droidtune CLI ==="
sb=$(make_sandbox tb7304f)
mkdir -p "$sb/data/local/tmp" "$sb/mockbin"
cat >"$sb/mockbin/adb" <<MOCKADB
#!/usr/bin/env bash
SB="$sb"
export DT_ROOT="\$SB"
export DT_TEST=1
export DT_STATE="\$SB/data/adb/droidtune"
export PATH="$STUB_BIN:\$PATH"
case "\$1" in
  devices)
    echo "List of devices attached"
    echo "MOCK1234	device"
    ;;
  push)
    src="\$2"; dst="\$3"
    mkdir -p "\$(dirname "\$SB\$dst")"
    case "\$dst" in
      *.sh) sed "s|#!/system/bin/sh|#!/bin/sh|g; s|/data/local/tmp|\$SB/data/local/tmp|g; s|/data/adb|\$SB/data/adb|g" "\$src" >"\$SB\$dst" ;;
      *) cp "\$src" "\$SB\$dst" ;;
    esac
    ;;
  shell)
    shift
    cmd="\$*"
    if [ "\$cmd" = "id -u" ]; then
      echo 0
    elif [[ "\$cmd" == getprop* ]]; then
      \$cmd
    else
      rewritten="\${cmd//\/data\/local\/tmp/\$SB\/data\/local\/tmp}"
      rewritten="\${rewritten//\/data\/adb/\$SB\/data\/adb}"
      sh -c "\$rewritten"
    fi
    ;;
esac
MOCKADB
chmod +x "$sb/mockbin/adb"
det_adb=$(PATH="$sb/mockbin:$PATH" "$ROOT_DIR/droidtune" detect)
assert_contains "mock-adb PC CLI detect works" "$det_adb" "DT_MODEL=Lenovo TB-7304F"
plan_adb=$(PATH="$sb/mockbin:$PATH" "$ROOT_DIR/droidtune" plan)
assert_contains "mock-adb PC CLI plan works" "$plan_adb" "/proc/sys/vm/page-cluster"
apply_adb=$(PATH="$sb/mockbin:$PATH" "$ROOT_DIR/droidtune" apply)
assert_contains "mock-adb PC CLI apply works" "$apply_adb" "done: ok="
verify_adb=$(PATH="$sb/mockbin:$PATH" "$ROOT_DIR/droidtune" verify)
assert_contains "mock-adb PC CLI verify works" "$verify_adb" "Summary: ok="
rm -rf "$sb"

echo ""
echo "========================================"
echo "Test Results: $PASS passed, $FAIL failed"
echo "========================================"
[ "$FAIL" -eq 0 ]
