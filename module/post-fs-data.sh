#!/system/bin/sh
# DroidTune early boot property setup (post-fs-data — must stay fast & non-blocking)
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

dt_load_config "$MODDIR"
dt_detect
DT_MODE=apply
dt_journal_init
dt_props_postfs >>"$DT_STATE/postfs.log" 2>&1
