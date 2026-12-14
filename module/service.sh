#!/system/bin/sh
# DroidTune late-start boot service
# Waits for sys.boot_completed + BOOT_DELAY, applies kernel/VM/ZRAM/LMK/IO/CPU/sched
# + retained device adaptation, then runs an enforcement pass after ENFORCE_DELAY.
# SPDX-License-Identifier: GPL-3.0-or-later

MODDIR=${0%/*}
# shellcheck disable=SC1091
. "$MODDIR/lib/common.sh"
dt_find_busybox
# shellcheck disable=SC1091
. "$MODDIR/lib/detect.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/adapt.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/tune.sh"

while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
  sleep 2
done

dt_load_config "$MODDIR"
_delay=${BOOT_DELAY:-15}
isnum "$_delay" && [ "$_delay" -gt 0 ] && sleep "$_delay"

dt_detect
mkdir -p "$DT_STATE" 2>/dev/null || true
LOG="$DT_STATE/tune.log"
DT_MODE=apply
dt_journal_init

{
  dt_log "=== DroidTune Boot Service v$DT_VERSION ($(date 2>/dev/null || echo boot)) ==="
  dt_log "device=$DT_MODEL ($DT_DEVICE) sdk=$DT_SDK rom=$DT_ROM soc=$DT_SOC_VENDOR ram=${DT_MEM_MB}MB profile=$PROFILE adapted=${DT_ADAPTED:-0}"
  dt_tune_all
  dt_log "boot apply done: ok=$DT_N_OK same=$DT_N_SAME skip=$DT_N_SKIP fail=$DT_N_FAIL"
} >"$LOG" 2>&1

# Post-boot drift enforcement pass (catches ROM late init scripts resetting sysfs)
_edelay=${ENFORCE_DELAY:-60}
if isnum "$_edelay" && [ "$_edelay" -gt 0 ]; then
  (
    sleep "$_edelay"
    dt_enforce >>"$LOG" 2>&1
  ) &
fi
