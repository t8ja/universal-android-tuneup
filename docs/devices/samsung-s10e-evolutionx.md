# Samsung Galaxy S10e (`beyond0lte`) on Evolution X 11.11 (Android 16, Magisk)

The Samsung Galaxy S10e (`SM-G970F`, Exynos 9820, 6 GB RAM, UFS 2.1, arm64-v8a) running **Evolution X 11.11 (Android 16)** with **Magisk** is a first-class target for DroidTune — both in **on-device native `agy` APK mode** and in **PC ADB / deterministic auto mode**.

## Hardware & ROM Characteristics Probed Automatically

Evolution X for `beyond0lte` builds on the LineageOS `exynos9820-common` device tree (kernel 4.14):

| Subsystem | Detected on S10e Evolution X 11.11 | How DroidTune Handles It |
|---|---|---|
| **CPU & Scheduler** | 8-core tri-cluster heterogeneous Exynos 9820 (`policy0` / `policy4` / `policy6`), `schedutil` with Exynos `freqvar_*` tunables, `schedtune` EAS | Leaves `schedutil` governor & EAS rate limits untouched in `balanced` mode so Exynos EAS + `freqvar_*` stay smooth and thermally clean. (`performance` / `battery` adjust `up`/`down_rate_limit_us` cleanly if explicitly selected.) |
| **Power HAL** | `libperfmgr` (`/vendor/etc/powerhint.json`) owning `/dev/stune/top-app/schedtune.boost`, GPU min clock, DMA latency, and LCD/touch nodes | Parses `powerhint*.json` at runtime and **refuses to touch HAL-owned paths**, preventing touch-boost fighting and stutter. |
| **Memory & ZRAM** | 6 GB RAM (~5.6 GB usable), ~2.5 GB ZRAM (typically `lz4`), Samsung SSWAP `vm.swappiness=160` | **Preserves `swappiness=160`** (never lowers a ROM-chosen higher swappiness in `auto` mode), sets `vm.page-cluster=0` to eliminate 8-page ZRAM readahead stalls, leaves 2.5 GB ZRAM intact, and does NOT set `ro.config.low_ram`. |
| **LMK & Kernel MM** | Kernel 4.14 (`lmkd` userspace; typically no MGLRU, PSI checked dynamically) | Only enables `ro.lmk.use_psi=true` if `/proc/pressure/memory` actually exists; never touches legacy kernel LMK. |
| **Storage (UFS 2.1)** | `/sys/block/sda` with `blk-mq` scheduler (e.g., `mq-deadline`) | Keeps `blk-mq` scheduler untouched, trims oversized `read_ahead_kb` (e.g., 512 KB → 128 KB), disables `iostats` & `add_random`, runs `sm idle-maint run` / `fstrim` + `cmd package bg-dexopt-job`. |
| **Userspace & GApps** | Evolution X ships Pixel/GApps + Android 16 AdServices/Privacy Sandbox | Sets animation scale to `0.5` (balanced) or `0` (performance), disables always-on Wi-Fi/BLE scanning & `mobile_data_always_on`, enables `cached_apps_freezer` if cgroup freezer exists. Debloat only removes UAD-ng `Recommended` bloat (AdServices/FederatedCompute/Traceur/Easter Egg) while protecting Pixel Launcher, QuickSearchBox (when Pixel Launcher is HOME), Gboard, WebView, and Magisk. |
| **Native `agy` Capability** | `arm64-v8a`, Android 16 (API 36), 6 GB RAM → **`native_agy_capable = 1`** | Runs the official Google `android_arm64` Antigravity CLI directly on-device inside `DroidTune.apk`! |

## Recommended Workflow on Your S10e

### Option A: Universal Android APK with On-Device `agy` (Zero PC Needed)
1. Install `DroidTune-v1.0.0.apk` from Releases (or `./droidtune apk` over ADB) and grant Magisk root.
2. Open the **AI Optimize** tab → tap **Download agy** (downloads & SHA-512-verifies the official `android_arm64` Bionic binary).
3. Tap **Google Sign-In** (uses `agy login --no-browser`) or enter a `GEMINI_API_KEY`.
4. Tap **Optimize (Before → Adapt → After)**.
   - DroidTune captures your programmatic **Before** benchmark (`MemAvailable`, ZRAM ratio, UFS sync latency, CPU compute latency, Settings cold-launch latency, thermal peak).
   - `agy` inspects your exact Evolution X 11.11 sysfs tree (including Exynos `freqvar_*` nodes and any ROM-specific quirks), runs `droidtune apply` + `verify`, resolves any write failure or drift, and retains any S10e-specific adaptation in `/data/adb/droidtune/device_adaptation.conf` + `device_hook.sh`.
   - DroidTune installs the persistent Magisk boot module and captures your **After** snapshot on the **Compare** tab!
5. Reboot once and tap **Cap After** on the **Compare** tab to see your clean post-reboot Before vs. After report.

### Option B: Autonomous PC-Over-ADB Flow
```bash
./droidtune auto --keep-google-apps
# Or run agy from your Linux PC against the S10e over ADB:
./droidtune agy "Optimize this Exynos 9820 S10e on Evolution X 11.11 for snappy UI and battery balance"
```

## Rollback & Rescue
- **In-app:** Tap **Rollback** (Overview or Extras tab) to immediately restore kernel baseline, settings, packages, and remove the boot module.
- **Magisk Safe Mode:** Booting into Magisk Safe Mode disables `/data/adb/modules/droidtune` immediately without touching `/system` or `/data`.
