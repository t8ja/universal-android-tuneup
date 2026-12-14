# Technical Tuning Rationale & Safety Invariants

DroidTune follows one core engineering principle: **probe everything, assume nothing, never fight the Power HAL, and never compromise hardware safety.**

## Hard Safety Invariants (Enforced in Both Shell & Kotlin)

1. **Thermal limits are NEVER touched.** `dt_path_forbidden()` in `module/lib/common.sh` and `AdaptationSafetyValidator` in the Android APK explicitly block writes to `/sys/class/thermal/*`, `/sys/devices/virtual/thermal/*`, `/proc/mtktz/*`, `msm_thermal`, voltage tables (`UV_mV_table`), and overclock interfaces.
2. **`/system`, `/vendor`, `/product`, `/odm` are NEVER modified directly.** All boot persistence uses Magisk / KernelSU / APatch systemless modules (`/data/adb/modules/droidtune` and optional `.replace` whiteouts in `droidtune_debloat`).
3. **Power HAL conflict protection:**
   - When `libperfmgr` (`powerhint*.json`) is detected (e.g., Pixel, LineageOS, Evolution X on S10e), DroidTune parses every `"Path"` entry and refuses to write those nodes so the Power HAL never fights our values on every touch event.
   - When opaque vendor HALs (`qti-perf`, `mtkpower`) are detected on Android 9+ (API ≥ 28), CPU governor tuning is skipped automatically unless explicitly overridden (`TUNE_CPU=1`).
4. **Reversible per-boot journaling:** Every kernel node write captures its pre-tune value into `$DT_STATE/baseline.tsv` once per `boot_id`, allowing instant live rollback (`droidtune restore-kernel`).
5. **Dynamic package protection:** Before debloating, DroidTune queries the live OS for the active HOME launcher, active & enabled IMEs (keyboards), WebView provider, default SMS/dialer, accessibility services, device admins, and root manager apps (including hidden Magisk random package names) and refuses to touch them.

## Subsystem Rationale

### 1. Virtual Memory (`vm.*`)
- **`vm.page-cluster = 0`**: Linux defaults to `3` ($2^3 = 8$ pages = 32 KB swap readahead), designed for spinning disks. With in-RAM ZRAM, reading 7 unrelated compressed pages causes unnecessary decompression CPU stalls. Setting `0` makes ZRAM page faults single-page and immediate.
- **`vm.swappiness`**: When ZRAM is active and stock swappiness is `< 100`, raising to `100` lets the kernel compress cold anonymous pages earlier to preserve clean executable page cache. **Crucially**, if the ROM intentionally configures a higher value (such as Samsung/Exynos SSWAP `160`), DroidTune **never lowers it** in `auto` mode.
- **`vm.dirty_background_ratio = 5`, `vm.dirty_ratio = 10` (≤2 GB RAM, lower-only)**: Prevents eMMC + `dm-crypt` writeback stalls where tens of megabytes of dirty pages flush synchronously and freeze the UI.
- **MGLRU (`/sys/kernel/mm/lru_gen/enabled = y`)**: Enabled on modern GKI kernels (6.1+) if compiled in and left disabled; reduces page-reclaim thrashing under memory pressure.

### 2. ZRAM
- **Algorithm (`lzo` / `lzo-rle` → `lz4`)**: `lz4` delivers 3–4× faster decompression than `lzo` with negligible compression-ratio difference, directly cutting app-switch latency on low-end CPUs. Already-configured `lz4` or `zstd` is preserved.
- **Size & Writeback Guard**: Never reconfigures if `backing_dev` is attached (modern Pixel/Samsung writeback ZRAM). Before any live `swapoff`, verifies `MemAvailable > SwapUsed + 128 MB` so live reconfiguration can never trigger an OOM cascade. Uses `"${MB}M"` strings to avoid 32-bit `mksh` integer overflow above 2 GiB.

### 3. Low Memory Killer (`LMK` / `lmkd`)
- **Pre-Pie kernel LMK (SDK < 28, ≤1.3 GB RAM)**: Sets `minfree` to `6144,8192,12288,16384,24576,36864` (24/32/48/64/96/144 MB) and disables `enable_adaptive_lmk` to prevent premature foreground kills while keeping enough emergency headroom.
- **`ro.config.low_ram=true`**: Applied via `resetprop` in `post-fs-data.sh` **only** on ≤1.3 GB RAM devices running Android ≤ 10 (SDK ≤ 29). Never enabled on ≥2 GB RAM devices (breaks features like Picture-in-Picture and multi-user notifications needlessly).
- **`ro.lmk.use_psi=true`**: Applied only when Android ≥ 9 **and** `/proc/pressure/memory` actually exists.

### 4. Storage I/O
- **Scheduler**: Switches legacy single-queue `cfq` → `deadline` (reduces tail latency on eMMC flash). Leaves modern `blk-mq` schedulers (`mq-deadline`, `kyber`, `bfq`, `none`) untouched. Skips virtual/boot/RPMB devices (`loop*`, `ram*`, `zram*`, `dm-*`, `*rpmb`, `*bootN`).
- **`read_ahead_kb = 128`**: Trims bloated 512–2048 KB ROM defaults that waste flash bandwidth and evict useful page cache during random app reads.
- **`iostats = 0`, `add_random = 0`**: Eliminates unnecessary per-I/O statistics and rotational-entropy overhead on solid-state flash (skipped in `safe` profile).

### 5. CPU Governors & Hotplug
- **Never switches governors.** Changing `schedutil` to `interactive` or `performance` breaks Energy-Aware Scheduling (EAS).
- **`interactive`** (legacy kernels like MT8167D / MSM8909): Tunes `io_is_busy=1`, `go_hispeed_load`, `above_hispeed_delay`, `min_sample_time`, `timer_rate`, and derives `hispeed_freq` dynamically from the second-highest entry in `scaling_available_frequencies`.
- **`schedutil`**: In `balanced` mode on EAS kernels (Exynos 9820, modern GKI), leaves ROM rate limits untouched. On non-EAS `schedutil`, applies KTweak's balanced `4000`/`16000` µs. `performance` and `battery` profiles adjust `up_rate_limit_us` / `down_rate_limit_us` accordingly.
- **MediaTek HPS & Qualcomm `core_ctl`**: Prevents aggressive core offlining on 4-core legacy SoCs (`input_boost_cpu_num = DT_NCPU` on HPS; `min_cpus = max_cpus`, `offline_delay_ms = 2000` on homogeneous `core_ctl`).

### 6. Scheduler, Logd & Userspace
- Disables `sched_schedstats` accounting overhead and caps `perf_cpu_time_max_percent` (lower-only).
- Trims `logcat` ring buffer (`64K`) on ≤2 GB RAM devices.
- Sets animation scale (`0` on ≤2 GB RAM or `performance`, `0.5` on ≥3 GB balanced), disables always-on Wi-Fi/BLE background scanning and `mobile_data_always_on`, and enables `cached_apps_freezer` when kernel cgroup v2 freezer exists.
- Runs a post-boot **drift enforcement pass** (`ENFORCE_DELAY=60s`) to catch late vendor init scripts resetting sysfs values.
