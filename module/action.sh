#!/system/bin/sh
# DroidTune Magisk / KernelSU / APatch Action button handler
# Runs live verification and fixes any drifted nodes.
# SPDX-License-Identifier: GPL-3.0-or-later

MODDIR=${0%/*}
sh "$MODDIR/droidtune.sh" enforce
sh "$MODDIR/droidtune.sh" verify
