#!/system/bin/sh
# droidtune - hardware / kernel / ROM capability detection
# Everything is probed, nothing is assumed: each tweak later checks the
# DT_* facts gathered here plus the presence of the node it wants to touch.
# SPDX-License-Identifier: GPL-3.0-or-later

_meminfo() {
  # _meminfo Key -> value in kB
  while read -r _mk _mv _; do
    [ "$_mk" = "$1:" ] && {
      printf '%s' "$_mv"
      return 0
    }
  done <"$DT_ROOT/proc/meminfo"
  printf '0'
}

dt_detect_soc() {
  _hw=$(sed -n 's/^Hardware[[:space:]]*:[[:space:]]*//p' "$DT_ROOT/proc/cpuinfo" 2>/dev/null | head -n 1)
  _hay=" $(lc "$DT_BOARD $DT_HARDWARE $DT_SOC_MFR $DT_SOC_MODEL $(dt_prop ro.mediatek.platform) $(dt_prop ro.chipname) $_hw") "
  DT_SOC_VENDOR=unknown
  case "$_hay" in
    *" gs101 "* | *" gs201 "* | *" zuma"* | *" laguna "* | *" google "* | *tensor*) DT_SOC_VENDOR=tensor ;;
    *mt[0-9][0-9]* | *mediatek* | *" mtk"*) DT_SOC_VENDOR=mediatek ;;
    *exynos* | *" universal"* | *" s5e"* | *samsung*) DT_SOC_VENDOR=exynos ;;
    *msm* | *sdm* | *" sm"[0-9]* | *qcom* | *qualcomm* | *apq* | *" kona "* | *" lahaina "* | *" taro "* | *" kalama "* | *" pineapple "* | *" sun "* | *" lito "* | *" bengal "* | *" trinket "* | *" holi "* | *" atoll "* | *" crow "* | *" parrot "* | *" khaje "* | *" blair "*) DT_SOC_VENDOR=qualcomm ;;
    *ums[0-9]* | *" sp9"* | *" sc9"* | *unisoc* | *sprd* | *spreadtrum* | *" t6"[0-9][0-9]*) DT_SOC_VENDOR=unisoc ;;
    *kirin* | *" hi3"* | *" hi6"* | *hisilicon*) DT_SOC_VENDOR=hisilicon ;;
    *rk3* | *rockchip*) DT_SOC_VENDOR=rockchip ;;
    *amlogic* | *meson*) DT_SOC_VENDOR=amlogic ;;
    *tegra*) DT_SOC_VENDOR=nvidia ;;
    *ranchu* | *goldfish* | *cutf* | *vsoc*) DT_SOC_VENDOR=emulator ;;
  esac
  unset _hw _hay
}

dt_detect_cpu() {
  DT_NCPU=0
  for _c in "$DT_ROOT"/sys/devices/system/cpu/cpu[0-9]*; do
    [ -d "$_c" ] && DT_NCPU=$((DT_NCPU + 1))
  done
  # cpufreq policies (one per cluster). Legacy kernels only have cpuN/cpufreq.
  DT_POLICIES=""
  for _p in "$DT_ROOT"/sys/devices/system/cpu/cpufreq/policy[0-9]*; do
    [ -d "$_p" ] && DT_POLICIES="$DT_POLICIES ${_p#"$DT_ROOT"}"
  done
  if [ -z "$DT_POLICIES" ]; then
    _i=0
    while [ "$_i" -lt "$DT_NCPU" ]; do
      _p=/sys/devices/system/cpu/cpu$_i/cpufreq
      if isdir "$_p"; then
        _rel=$(rd1 "$_p/related_cpus")
        _first=${_rel%% *}
        { [ -z "$_first" ] || [ "$_first" = "$_i" ]; } && DT_POLICIES="$DT_POLICIES $_p"
      fi
      _i=$((_i + 1))
    done
  fi
  DT_POLICIES=${DT_POLICIES# }
  DT_GOVS=""
  _maxes=""
  for _p in $DT_POLICIES; do
    DT_GOVS="$DT_GOVS $(rd1 "$_p/scaling_governor")"
    _maxes="$_maxes $(rd1 "$_p/cpuinfo_max_freq")"
  done
  DT_GOVS=${DT_GOVS# }
  DT_HETERO=0
  _ref=""
  for _m in $_maxes; do
    [ -z "$_ref" ] && _ref=$_m
    [ "$_m" != "$_ref" ] && DT_HETERO=1
  done
  # Scheduler flavour
  DT_STUNE=0
  ex /dev/stune/top-app/schedtune.boost && DT_STUNE=1
  DT_UCLAMP=0
  { ex /dev/cpuctl/top-app/cpu.uclamp.min || ex /sys/fs/cgroup/top-app/cpu.uclamp.min; } && DT_UCLAMP=1
  DT_EAS=0
  case " $DT_GOVS " in
    *" schedutil "* | *" energy_step "* | *" sugov_ext "* | *" walt "*)
      { [ "$DT_STUNE" = 1 ] || [ "$DT_UCLAMP" = 1 ] || ex /proc/sys/kernel/sched_energy_aware || isdir /sys/kernel/ems; } && DT_EAS=1
      ;;
  esac
  # Vendor hotplug engines
  DT_HPS=0
  isdir /proc/hps && DT_HPS=1
  DT_CORECTL=""
  for _c in "$DT_ROOT"/sys/devices/system/cpu/cpu[0-9]*/core_ctl; do
    [ -d "$_c" ] && DT_CORECTL="$DT_CORECTL ${_c#"$DT_ROOT"}"
  done
  DT_CORECTL=${DT_CORECTL# }
  unset _c _p _i _rel _first _maxes _ref _m
}

dt_detect_memory() {
  DT_MEM_KB=$(_meminfo MemTotal)
  DT_MEM_MB=$((DT_MEM_KB / 1024))
  # Nominal marketing size (1GB devices report ~950MB usable, etc.)
  if [ "$DT_MEM_MB" -le 700 ]; then
    DT_RAM_GB=0
  elif [ "$DT_MEM_MB" -le 1300 ]; then
    DT_RAM_GB=1
  elif [ "$DT_MEM_MB" -le 2300 ]; then
    DT_RAM_GB=2
  elif [ "$DT_MEM_MB" -le 3300 ]; then
    DT_RAM_GB=3
  elif [ "$DT_MEM_MB" -le 4500 ]; then
    DT_RAM_GB=4
  elif [ "$DT_MEM_MB" -le 6500 ]; then
    DT_RAM_GB=6
  elif [ "$DT_MEM_MB" -le 8800 ]; then
    DT_RAM_GB=8
  elif [ "$DT_MEM_MB" -le 12800 ]; then
    DT_RAM_GB=12
  else
    DT_RAM_GB=16
  fi
  # swap devices (sizes in kB)
  DT_SWAP_TOTAL_KB=0
  DT_SWAP_USED_KB=0
  DT_ZRAM_USED_KB=0
  DT_ZRAM_ACTIVE=0
  DT_SWAP_FILE=0
  if [ -r "$DT_ROOT/proc/swaps" ]; then
    while read -r _sn _st _ss _su _; do
      isnum "$_ss" || continue
      DT_SWAP_TOTAL_KB=$((DT_SWAP_TOTAL_KB + _ss))
      DT_SWAP_USED_KB=$((DT_SWAP_USED_KB + _su))
      case "$_sn" in
        *zram0*)
          DT_ZRAM_ACTIVE=1
          DT_ZRAM_USED_KB=$_su
          ;;
        *zram*) ;;
        *) DT_SWAP_FILE=1 ;;
      esac
    done <"$DT_ROOT/proc/swaps"
  fi
  DT_ZRAM=0
  DT_ZRAM_ALGOS=""
  DT_ZRAM_ALGO=""
  DT_ZRAM_MB=0
  DT_ZRAM_BACKING=none
  if isdir /sys/block/zram0; then
    DT_ZRAM=1
    _raw=$(norm "$(rd /sys/block/zram0/comp_algorithm)")
    DT_ZRAM_ALGO=$(sel "$_raw")
    DT_ZRAM_ALGOS=$(printf '%s' "$_raw" | tr -d '[]')
    _ds=$(rd1 /sys/block/zram0/disksize)
    # bytes -> MB without 32-bit overflow: drop 6 digits (~MB/1.048)
    if isnum "$_ds" && [ ${#_ds} -gt 6 ]; then
      _mb6=${_ds%??????}
      DT_ZRAM_MB=$((_mb6 * 1000 / 1048))
    fi
    _bd=$(rd1 /sys/block/zram0/backing_dev)
    [ -n "$_bd" ] && DT_ZRAM_BACKING=$_bd
  fi
  DT_MEMAVAIL_KB=$(_meminfo MemAvailable)
  [ "$DT_MEMAVAIL_KB" = 0 ] && DT_MEMAVAIL_KB=$(($(_meminfo MemFree) + $(_meminfo Cached)))
  # Low memory killer flavour
  DT_PSI=0
  ex /proc/pressure/memory && DT_PSI=1
  DT_MGLRU=""
  ex /sys/kernel/mm/lru_gen/enabled && DT_MGLRU=$(rd1 /sys/kernel/mm/lru_gen/enabled)
  DT_KLMK=0
  ex /sys/module/lowmemorykiller/parameters/minfree && DT_KLMK=1
  if [ "$DT_SDK" -ge 28 ] && { ex /system/bin/lmkd || [ "$DT_SDK" -ge 29 ]; }; then
    if [ "$DT_PSI" = 1 ] && [ "$(dt_prop ro.lmk.use_psi)" != false ]; then
      DT_LMK=lmkd-psi
    else
      DT_LMK=lmkd-legacy
    fi
  elif [ "$DT_KLMK" = 1 ]; then
    DT_LMK=kernel
  else
    DT_LMK=unknown
  fi
  unset _sn _st _ss _su _raw _ds _mb6 _bd
}

dt_detect_storage() {
  DT_BLK=""
  DT_STORAGE=unknown
  for _q in "$DT_ROOT"/sys/block/*/queue; do
    [ -d "$_q" ] || continue
    _d=${_q%/queue}
    _d=${_d##*/}
    case "$_d" in
      loop* | ram* | zram* | dm-* | md* | mtd* | sr* | nbd* | *rpmb | *boot[0-9]) continue ;;
    esac
    DT_BLK="$DT_BLK $_d"
    case "$_d" in
      mmcblk0) [ "$DT_STORAGE" = unknown ] && DT_STORAGE=emmc ;;
      sda) DT_STORAGE=ufs ;;
      nvme*) DT_STORAGE=nvme ;;
      vd*) [ "$DT_STORAGE" = unknown ] && DT_STORAGE=virtio ;;
    esac
  done
  DT_BLK=${DT_BLK# }
  unset _q _d
}

dt_detect_hal() {
  # Which Power/Perf HAL drives CPU/sched nodes on this ROM?
  DT_PERF_HAL=none
  DT_HAL_OPAQUE=0
  DT_HAL_PATHS=""
  DT_HAL_PATHS_REAL=""
  _hints=""
  for _h in "$DT_ROOT"/vendor/etc/powerhint*.json "$DT_ROOT"/vendor/etc/perf/powerhint*.json "$DT_ROOT"/odm/etc/powerhint*.json; do
    [ -f "$_h" ] && _hints="$_hints $_h"
  done
  if [ -n "$_hints" ]; then
    DT_PERF_HAL=libperfmgr
    for _h in $_hints; do
      for _hp in $(grep -o '"Path"[[:space:]]*:[[:space:]]*"[^"]*"' "$_h" 2>/dev/null | sed 's/.*"\(\/[^"]*\)"$/\1/'); do
        case "$_hp" in
          /*)
            DT_HAL_PATHS="$DT_HAL_PATHS $_hp"
            _rl=$(readlink -f "$DT_ROOT$_hp" 2>/dev/null)
            [ -n "$_rl" ] && DT_HAL_PATHS_REAL="$DT_HAL_PATHS_REAL ${_rl#"$DT_ROOT"}"
            ;;
        esac
      done
    done
  elif ex /vendor/etc/perf/perfboostsconfig.xml || ex /vendor/etc/perf/commonresourceconfigs.xml; then
    DT_PERF_HAL=qti-perf
  elif ex /vendor/etc/power_app_cfg.xml || ex /vendor/etc/powercontable.xml || ex /vendor/etc/powerscntbl.xml; then
    DT_PERF_HAL=mtkpower
  fi
  # QTI/MTK HALs use opaque opcodes: we cannot tell which nodes they own, so
  # on Pie+ we leave the governor alone unless the user forces TUNE_CPU=1.
  case "$DT_PERF_HAL" in
    qti-perf | mtkpower) [ "$DT_SDK" -ge 28 ] && DT_HAL_OPAQUE=1 ;;
  esac
  DT_HAL_PATHS="${DT_HAL_PATHS# } "
  DT_HAL_PATHS=" $DT_HAL_PATHS"
  [ "$DT_HAL_PATHS" = "  " ] && DT_HAL_PATHS=""
  DT_HAL_PATHS_REAL=" ${DT_HAL_PATHS_REAL# } "
  unset _hints _h _hp _rl
}

dt_detect_root() {
  DT_ROOT_IMPL=unknown
  DT_ROOT_VER=""
  if isdir /data/adb/ksu; then
    DT_ROOT_IMPL=kernelsu
    [ "$DT_TEST" = 1 ] || DT_ROOT_VER=$(/data/adb/ksu/bin/ksud -V 2>/dev/null)
  elif isdir /data/adb/ap; then
    DT_ROOT_IMPL=apatch
    [ "$DT_TEST" = 1 ] || DT_ROOT_VER=$(/data/adb/ap/bin/apd -V 2>/dev/null)
  elif isdir /data/adb/magisk || command -v magisk >/dev/null 2>&1; then
    DT_ROOT_IMPL=magisk
    [ "$DT_TEST" = 1 ] || DT_ROOT_VER="$(magisk -v 2>/dev/null) ($(magisk -V 2>/dev/null))"
  fi
  DT_RESETPROP=""
  for _r in /data/adb/ksu/bin/resetprop /data/adb/ap/bin/resetprop; do
    [ -x "$_r" ] && DT_RESETPROP=$_r
  done
  [ -z "$DT_RESETPROP" ] && command -v resetprop >/dev/null 2>&1 && DT_RESETPROP=resetprop
  unset _r
}

dt_detect_rom() {
  DT_ROM=""
  DT_ROM_VER=""
  for _kv in \
    "evolution:ro.evolution.build.version" "evolution:ro.evolution.version" "evolution:org.evolution.version" \
    "crdroid:ro.crdroid.build.version" "pixelos:org.pixelexperience.version" "rising:ro.rising.version" \
    "axion:ro.axion.version" "matrixx:ro.matrixx.version" "derpfest:ro.derp.version" "aospa:ro.aospa.version" \
    "grapheneos:ro.grapheneos.version" "calyxos:ro.calyxos.version" "lineage:ro.lineage.version" \
    "oneui:ro.build.version.oneui" "hyperos:ro.mi.os.version.name" "miui:ro.miui.ui.version.name" \
    "coloros:ro.build.version.opporom" "oxygenos:ro.oxygen.version" "emui:ro.build.version.emui" \
    "funtouch:ro.vivo.os.version" "zui:ro.com.zui.version"; do
    _v=$(dt_prop "${_kv#*:}")
    if [ -n "$_v" ]; then
      DT_ROM=${_kv%%:*}
      DT_ROM_VER=$_v
      break
    fi
  done
  if [ -z "$DT_ROM" ]; then
    # Generic custom-ROM sniffing on the fingerprint / display id
    _fp=$(lc "$(dt_prop ro.build.display.id) $(dt_prop ro.build.flavor)")
    case "$_fp" in
      *evolution*) DT_ROM=evolution ;;
      *lineage*) DT_ROM=lineage ;;
      *) DT_ROM="stock-$(lc "${DT_BRAND:-unknown}")" ;;
    esac
    DT_ROM_VER=$(dt_prop ro.build.display.id)
  fi
  unset _kv _v _fp
}

# Main entry: populate all DT_* facts
dt_detect() {
  DT_SDK=$(dt_prop ro.build.version.sdk)
  isnum "$DT_SDK" || DT_SDK=0
  DT_RELEASE=$(dt_prop ro.build.version.release)
  DT_MODEL=$(dt_prop ro.product.model)
  DT_DEVICE=$(dt_prop ro.product.device)
  DT_BRAND=$(dt_prop ro.product.brand)
  DT_MANUFACTURER=$(dt_prop ro.product.manufacturer)
  DT_BOARD=$(dt_prop ro.board.platform)
  DT_HARDWARE=$(dt_prop ro.hardware)
  DT_SOC_MFR=$(dt_prop ro.soc.manufacturer)
  DT_SOC_MODEL=$(dt_prop ro.soc.model)
  DT_ABI=$(dt_prop ro.product.cpu.abi)
  DT_KERNEL=$(rd1 /proc/sys/kernel/osrelease)
  DT_KMAJ=${DT_KERNEL%%.*}
  _kr=${DT_KERNEL#*.}
  DT_KMIN=${_kr%%[!0-9]*}
  isnum "$DT_KMAJ" || DT_KMAJ=0
  isnum "$DT_KMIN" || DT_KMIN=0
  DT_LOW_RAM_PROP=$(dt_prop ro.config.low_ram)
  DT_SELINUX=$(getenforce 2>/dev/null)
  DT_CRYPTO=$(dt_prop ro.crypto.type)
  [ -n "$DT_CRYPTO" ] || DT_CRYPTO=$(dt_prop ro.crypto.state)
  DT_FREEZER=0
  if [ "$DT_SDK" -ge 30 ] && { ex /sys/fs/cgroup/uid_0/cgroup.freeze || ex /sys/fs/cgroup/freezer/cgroup.freeze; }; then
    DT_FREEZER=1
  fi
  dt_detect_soc
  dt_detect_cpu
  dt_detect_memory
  dt_detect_storage
  dt_detect_hal
  dt_detect_root
  dt_detect_rom
  unset _kr
}

dt_print_detect() {
  cat <<EOF
DT_VERSION=$DT_VERSION
DT_MODEL=$DT_MODEL
DT_DEVICE=$DT_DEVICE
DT_BRAND=$DT_BRAND
DT_MANUFACTURER=$DT_MANUFACTURER
DT_RELEASE=$DT_RELEASE
DT_SDK=$DT_SDK
DT_ROM=$DT_ROM
DT_ROM_VER=$DT_ROM_VER
DT_ABI=$DT_ABI
DT_KERNEL=$DT_KERNEL
DT_SOC_VENDOR=$DT_SOC_VENDOR
DT_BOARD=$DT_BOARD
DT_HARDWARE=$DT_HARDWARE
DT_SOC_MODEL=$DT_SOC_MODEL
DT_NCPU=$DT_NCPU
DT_POLICIES=$DT_POLICIES
DT_GOVS=$DT_GOVS
DT_HETERO=$DT_HETERO
DT_EAS=$DT_EAS
DT_STUNE=$DT_STUNE
DT_UCLAMP=$DT_UCLAMP
DT_HPS=$DT_HPS
DT_CORECTL=$DT_CORECTL
DT_PERF_HAL=$DT_PERF_HAL
DT_HAL_OPAQUE=$DT_HAL_OPAQUE
DT_HAL_PATHS=$(norm "$DT_HAL_PATHS")
DT_MEM_MB=$DT_MEM_MB
DT_RAM_GB=$DT_RAM_GB
DT_MEMAVAIL_KB=$DT_MEMAVAIL_KB
DT_LOW_RAM_PROP=$DT_LOW_RAM_PROP
DT_LMK=$DT_LMK
DT_KLMK=$DT_KLMK
DT_PSI=$DT_PSI
DT_MGLRU=$DT_MGLRU
DT_ZRAM=$DT_ZRAM
DT_ZRAM_ACTIVE=$DT_ZRAM_ACTIVE
DT_ZRAM_ALGO=$DT_ZRAM_ALGO
DT_ZRAM_ALGOS=$DT_ZRAM_ALGOS
DT_ZRAM_MB=$DT_ZRAM_MB
DT_ZRAM_BACKING=$DT_ZRAM_BACKING
DT_SWAP_TOTAL_KB=$DT_SWAP_TOTAL_KB
DT_SWAP_USED_KB=$DT_SWAP_USED_KB
DT_SWAP_FILE=$DT_SWAP_FILE
DT_STORAGE=$DT_STORAGE
DT_BLK=$DT_BLK
DT_FREEZER=$DT_FREEZER
DT_CRYPTO=$DT_CRYPTO
DT_SELINUX=$DT_SELINUX
DT_ROOT_IMPL=$DT_ROOT_IMPL
DT_ROOT_VER=$DT_ROOT_VER
DT_DEVICE_PROFILE=${DT_DEVICE_PROFILE:-}
DT_ADAPTED=${DT_ADAPTED:-0}
EOF
}

# Structured sysopt-style JSON telemetry for the Android APK and agy agent.
dt_print_json() {
  _j_pol=""
  for _p in $DT_POLICIES; do
    _pgov=$(rd1 "$_p/scaling_governor")
    _pmin=$(rd1 "$_p/cpuinfo_min_freq")
    _pmax=$(rd1 "$_p/cpuinfo_max_freq")
    _pavail=$(norm "$(rd "$_p/scaling_available_frequencies")")
    _pentry=$(printf '{"path":"%s","governor":"%s","min_khz":"%s","max_khz":"%s","freqs":"%s"}' \
      "$(json_esc "$_p")" "$(json_esc "$_pgov")" "$(json_esc "$_pmin")" "$(json_esc "$_pmax")" "$(json_esc "$_pavail")")
    [ -n "$_j_pol" ] && _j_pol="$_j_pol,"
    _j_pol="$_j_pol$_pentry"
  done

  _j_blk=""
  for _d in $DT_BLK; do
    _bsched=$(norm "$(rd "/sys/block/$_d/queue/scheduler")")
    _bra=$(rd1 "/sys/block/$_d/queue/read_ahead_kb")
    _bentry=$(printf '{"dev":"%s","scheduler":"%s","read_ahead_kb":"%s"}' \
      "$(json_esc "$_d")" "$(json_esc "$_bsched")" "$(json_esc "$_bra")")
    [ -n "$_j_blk" ] && _j_blk="$_j_blk,"
    _j_blk="$_j_blk$_bentry"
  done

  _j_thm=""
  for _z in "$DT_ROOT"/sys/class/thermal/thermal_zone*; do
    [ -r "$_z/type" ] || continue
    _zt=$(rd1 "${_z#"$DT_ROOT"}/type")
    _zv=$(rd1 "${_z#"$DT_ROOT"}/temp")
    [ -n "$_zv" ] || continue
    _zentry=$(printf '{"type":"%s","temp":"%s"}' "$(json_esc "$_zt")" "$(json_esc "$_zv")")
    [ -n "$_j_thm" ] && _j_thm="$_j_thm,"
    _j_thm="$_j_thm$_zentry"
  done

  _swapp=$(rd1 /proc/sys/vm/swappiness)
  _pclus=$(rd1 /proc/sys/vm/page-cluster)
  _dbg=$(rd1 /proc/sys/vm/dirty_background_ratio)
  _dr=$(rd1 /proc/sys/vm/dirty_ratio)
  _mf=$(rd1 /sys/module/lowmemorykiller/parameters/minfree)
  _agy_compat=0
  case "$DT_ABI" in
    arm64* | aarch64*)
      [ "$DT_SDK" -ge 24 ] && [ "$DT_MEM_MB" -ge 1800 ] && _agy_compat=1
      ;;
  esac

  cat <<EOF
{
  "version": "$(json_esc "$DT_VERSION")",
  "device": {
    "model": "$(json_esc "$DT_MODEL")",
    "codename": "$(json_esc "$DT_DEVICE")",
    "brand": "$(json_esc "$DT_BRAND")",
    "manufacturer": "$(json_esc "$DT_MANUFACTURER")",
    "android_release": "$(json_esc "$DT_RELEASE")",
    "sdk": $DT_SDK,
    "rom": "$(json_esc "$DT_ROM")",
    "rom_version": "$(json_esc "$DT_ROM_VER")",
    "abi": "$(json_esc "$DT_ABI")",
    "kernel": "$(json_esc "$DT_KERNEL")",
    "selinux": "$(json_esc "$DT_SELINUX")",
    "crypto": "$(json_esc "$DT_CRYPTO")"
  },
  "root": {
    "impl": "$(json_esc "$DT_ROOT_IMPL")",
    "version": "$(json_esc "$DT_ROOT_VER")"
  },
  "soc": {
    "vendor": "$(json_esc "$DT_SOC_VENDOR")",
    "board": "$(json_esc "$DT_BOARD")",
    "hardware": "$(json_esc "$DT_HARDWARE")",
    "model": "$(json_esc "$DT_SOC_MODEL")",
    "ncpu": $DT_NCPU,
    "heterogeneous": $DT_HETERO,
    "eas": $DT_EAS,
    "schedtune": $DT_STUNE,
    "uclamp": $DT_UCLAMP,
    "hps": $DT_HPS,
    "core_ctl": "$(json_esc "$DT_CORECTL")",
    "governors": "$(json_esc "$DT_GOVS")",
    "policies": [$_j_pol]
  },
  "power_hal": {
    "type": "$(json_esc "$DT_PERF_HAL")",
    "opaque": $DT_HAL_OPAQUE,
    "owned_paths": "$(json_esc "$(norm "$DT_HAL_PATHS")")"
  },
  "memory": {
    "total_mb": $DT_MEM_MB,
    "ram_class_gb": $DT_RAM_GB,
    "available_kb": $DT_MEMAVAIL_KB,
    "low_ram_prop": "$(json_esc "$DT_LOW_RAM_PROP")",
    "lmk": "$(json_esc "$DT_LMK")",
    "psi": $DT_PSI,
    "mglru": "$(json_esc "$DT_MGLRU")",
    "freezer": $DT_FREEZER,
    "zram_present": $DT_ZRAM,
    "zram_active": $DT_ZRAM_ACTIVE,
    "zram_algo": "$(json_esc "$DT_ZRAM_ALGO")",
    "zram_algos": "$(json_esc "$DT_ZRAM_ALGOS")",
    "zram_mb": $DT_ZRAM_MB,
    "zram_backing": "$(json_esc "$DT_ZRAM_BACKING")",
    "swap_total_kb": $DT_SWAP_TOTAL_KB,
    "swap_used_kb": $DT_SWAP_USED_KB,
    "swappiness": "$(json_esc "$_swapp")",
    "page_cluster": "$(json_esc "$_pclus")",
    "dirty_bg_ratio": "$(json_esc "$_dbg")",
    "dirty_ratio": "$(json_esc "$_dr")",
    "minfree": "$(json_esc "$_mf")"
  },
  "storage": {
    "type": "$(json_esc "$DT_STORAGE")",
    "devices": [$_j_blk]
  },
  "thermals": [$_j_thm],
  "droidtune": {
    "profile": "$(json_esc "${PROFILE:-balanced}")",
    "device_profile": "$(json_esc "${DT_DEVICE_PROFILE:-}")",
    "adapted": ${DT_ADAPTED:-0},
    "native_agy_capable": $_agy_compat
  }
}
EOF
  unset _j_pol _p _pgov _pmin _pmax _pavail _pentry _j_blk _d _bsched _bra _bentry _j_thm _z _zt _zv _zentry _swapp _pclus _dbg _dr _mf _agy_compat
}
