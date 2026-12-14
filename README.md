# DroidTune — Universal Rooted Android Tune-Up

**Autonomous, hardware-aware, reversible performance optimization for ANY rooted Android device (Android 5.0–16 / API 21–36) — Magisk, KernelSU, and APatch.**

DroidTune pairs a **deterministic, hardware-probing programmatic engine** (`module/`) with an **intelligent Antigravity (`agy`) / Gemini adaptation layer** wrapped inside a **universal Android APK (`DroidTune.apk`)** and a **PC-side ADB orchestrator (`./droidtune`)**:

1. **Programmatic Sysopt Inspection** — Probes SoC, CPU policies & governors, EAS/`schedtune`/`uclamp`, MediaTek HPS / Qualcomm `core_ctl`, RAM, ZRAM (`comp_algorithm`, `backing_dev`), LMK/`lmkd`/PSI/MGLRU, storage type & I/O schedulers, ROM, root manager, thermal zones, and **Power HAL owned nodes** (`libperfmgr` `powerhint*.json`).
2. **Before vs. After Programmatic Benchmarks** — Captures structured baseline and post-tune snapshots (`MemAvailable`, Swap/ZRAM ratio, VM/I/O state, storage sync write latency, CPU compute latency, cold app launch latency via `am start -S -W`, package/process counts, peak thermal temp) and renders a clear delta report.
3. **Intelligent Adaptation & Retention (`agy` + Universal Gemini Fallback)** — Feeds the sysopt telemetry, Before snapshot, and your optimization goal into **Antigravity CLI (`agy`)** natively on-device (official Google `android_arm64` Bionic binary, downloaded & SHA-512 verified on demand) — or automatically falls back to a **<15 MB RAM built-in Gemini Function-Calling agent** on 32-bit / low-RAM devices, or **100% offline deterministic mode**. Whenever a device-specific quirk, write error, or drift arises, the agent adapts and **permanently retains** `/data/adb/droidtune/device_adaptation.conf` + `device_hook.sh` so future reboots replay cleanly with zero AI overhead.
4. **Hard Safety Invariants & Instant Rollback** — Never touches thermal limits, voltage/OC tables, Power HAL owned nodes, or `/system` partitions. Protects active launchers, keyboards (IMEs), WebView, telephony/SMS, and root managers (including hidden Magisk). Journals pre-tune values per `boot_id` for one-tap live rollback.

---

## Quick Start

### Option 1: Universal Android APK (Recommended — Zero PC Required)

Download `DroidTune-v1.0.0.apk` from [Releases](https://github.com/t8ja/universal-android-tuneup/releases) (or install via ADB with `./droidtune apk`):

1. Install **`DroidTune.apk`** (`minSdk 21`, Android 5.0–16, ~4 MB) and grant root in Magisk / KernelSU / APatch.
2. Check the **Overview** tab to review your device's probed hardware, Power HAL, ZRAM, LMK, and storage telemetry.
3. Open the **AI Optimize** tab and choose your mode (auto-selected for your hardware):
   - **Antigravity CLI (`agy`) — Autonomous** *(arm64 Android 7+, ≥2 GB RAM, e.g. Samsung S10e Evolution X 11.11)*: tap **Download agy** (SHA-512 verified) → **Google Sign-In** (`agy login --no-browser`) or enter a `GEMINI_API_KEY`.
   - **Antigravity CLI (`agy`) — Safe Schema Plan**: zero shell access given to `agy`; returns schema-validated adaptation JSON with automatic error/drift retry loop.
   - **Built-in Gemini Agent** *(universal 32-bit & 64-bit, API 21+, <15 MB RAM — works on CAT S31, TB-7304F, Pixi 3)*.
   - **Offline Deterministic Engine** *(100% offline, zero API key or sign-in)*.
4. Tap **Optimize (Before → Adapt → After)**.
5. Inspect the **Compare** tab (and tap **Cap After** again after rebooting to verify post-reboot persistence!).

### Option 2: Autonomous Linux PC CLI over ADB

Works on any rooted device from Android 5.1 through Android 16 (uses legacy-ADB-safe push-file execution):

```bash
git clone https://github.com/t8ja/universal-android-tuneup.git
cd universal-android-tuneup

# Full autonomous run: backup -> before bench -> plan -> install module -> apply -> optimize -> reboot -> verify -> after report
./droidtune auto

# Run Antigravity CLI (agy) on your PC to optimize & adapt ANY connected phone/tablet over ADB
./droidtune agy

# Install & launch the universal Android APK
./droidtune apk

# Modular commands
./droidtune detect --json
./droidtune plan --profile performance
./droidtune debloat --dry-run --uad recommended
./droidtune extras adblock
./droidtune rollback runs/<device>_<timestamp>
```

### Option 3: Standalone Flashable Module Zip

Flash `dist/droidtune-module-v1.0.0.zip` (built via `./build.sh --module-only` or downloaded from Releases) directly in **Magisk**, **KernelSU**, or **APatch**, then reboot. Run `su -c droidtune verify` in any terminal or tap the module's **Action** button.

---

## Featured Device Example: Samsung Galaxy S10e (`beyond0lte`) on Evolution X 11.11 (Android 16)

See [docs/devices/samsung-s10e-evolutionx.md](docs/devices/samsung-s10e-evolutionx.md) for the complete breakdown. In brief:
- Parses `/vendor/etc/powerhint.json` (`libperfmgr`) and skips HAL-owned `/dev/stune/top-app/schedtune.boost` and Mali GPU nodes.
- Preserves Samsung SSWAP `vm.swappiness=160` and 2.5 GB `lz4` ZRAM while eliminating swap stalls (`vm.page-cluster=0`).
- Leaves Exynos 9820 EAS `schedutil` (`freqvar_*`) and `blk-mq` scheduler untouched in `balanced` mode while trimming UFS `read_ahead_kb` to `128 KB` and disabling `iostats`/`add_random`.
- Supports **native on-device `agy`** inside `DroidTune.apk` (`native_agy_capable=1`).

---

## Validated Reference Devices & Legacy Scripts

| Device | SoC / OS / RAM | Support in DroidTune |
|---|---|---|
| **Samsung Galaxy S10e (`beyond0lte`)** | Exynos 9820, Evolution X 11.11 (Android 16), 6 GB, Magisk | Universal auto mode + on-device native `agy` APK ([guide](docs/devices/samsung-s10e-evolutionx.md)) |
| **Lenovo Tab 7 Essential (`TB-7304F`)** | MT8167D, Android 7.0, 1 GB, Magisk | Built-in profile [`lenovo-tb7304f.conf`](module/profiles/lenovo-tb7304f.conf) + built-in Gemini / offline / PC `agy` + [`legacy/tb7304f_*.sh`](legacy/) |
| **CAT S31** | MSM8909, Android 8.1, 2 GB (32-bit), Magisk | Built-in profile [`cat-s31.conf`](module/profiles/cat-s31.conf) + built-in Gemini / offline / PC `agy` + [`legacy/cats31_*.sh`](legacy/) |
| **Alcatel Pixi 3 (10) 3G (`9010X`)** | MT8321, Android 5.1, 1 GB (32-bit), Magisk v20.4 | Built-in profile [`alcatel-9010x.conf`](module/profiles/alcatel-9010x.conf) + built-in Gemini / offline / PC `agy` + [`legacy/pixi3_optimize.sh`](legacy/) |
| **Any other rooted Android 5.0–16 device** | Qualcomm, MediaTek, Exynos, Tensor, Unisoc, Rockchip, GKI 5.x/6.x | Universal hardware probing + optional `agy` / Gemini adaptation retention |

---

## Prior Art Comparison

See [docs/PRIOR_ART.md](docs/PRIOR_ART.md) for detailed evaluation and credits.

| Feature | DroidTune | KTweak | YAKT | AKTune | uperf | UAD-ng |
|---|:---:|:---:|:---:|:---:|:---:|:---:|
| Android 5.0–16 universal shell engine | ✅ | Partial | Partial | Partial | ❌ | N/A |
| `libperfmgr` Power HAL conflict avoidance | ✅ | ❌ | ❌ | ❌ | ❌ | N/A |
| Per-boot baseline & live rollback | ✅ | ❌ | ❌ | ✅ | ❌ | N/A |
| Universal Android APK (`minSdk 21`) | ✅ | ❌ | ❌ | ❌ | ❌ | Desktop |
| On-device `agy` + Gemini adaptation retention | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Before/After diagnostic benchmarks | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Safe protected debloat + `.replace` whiteouts | ✅ | ❌ | ❌ | ❌ | ❌ | Partial |

---

## Safety, Rollback & Recovery Notes

- **Instant Rollback:** Tap **Rollback** in the APK, run `su -c droidtune restore`, or run `./droidtune rollback runs/<backup_dir>` over ADB. Uninstalling the module in Magisk/KernelSU/APatch also restores settings and disabled packages automatically on next boot (`UNINSTALL_RESTORE=1`).
- **Magisk Safe Mode Rescue:** If any boot module ever causes an issue, booting into Magisk Safe Mode (or deleting `/data/adb/modules/droidtune` in TWRP/ADB) reverts all kernel and `resetprop` changes immediately without touching `/system`.
- **Factory Reset Workflow:** Wiping `/data` clears Magisk modules, user apps, and `pm disable-user` states (Magisk itself survives in the patched `boot` image). After initial setup and opening the Magisk app once to finish environment setup, install `DroidTune.apk` or run `./droidtune auto`.
- **Android 7.0 WebView Note (`extras swap-chrome`):** Chromium dropped Android 7.0 support after version 119. Before disabling Chrome on Android 7.0 (e.g., Lenovo TB-7304F), supply an `arm64-v8a` standalone Android System WebView APK at **v119 or earlier** (`com.google.android.webview`).
- **Degoogle Warning:** Disabling Google Play Services (`extras degoogle`) breaks Play-licensed / Pairip apps. If GMS refuses to disable, revoke **Find My Device** under *Settings → Security → Device Admin apps* first.

---

## Building & Testing

```bash
# Run multi-shell test suite (dash, mksh, busybox sh across 5 device fixtures + mock-ADB + UAD check)
./tests/run.sh

# Run Android JVM unit tests
(cd app && gradle --no-daemon testDebugUnitTest)

# Build BOTH release artifacts into dist/ (module zip + signed installable APK)
./build.sh
```

## Documentation

- [docs/AGY_ARCHITECTURE.md](docs/AGY_ARCHITECTURE.md) — How on-device `agy` wrapping, SHA-512 install, adaptation retention, and Gemini fallback work
- [docs/TUNING.md](docs/TUNING.md) — Technical rationale & safety invariants per tweak
- [docs/PRIOR_ART.md](docs/PRIOR_ART.md) — Evaluation and credits for KTweak, YAKT, AKTune, uperf, LMKD-PSI, and UAD-ng
- [docs/devices/samsung-s10e-evolutionx.md](docs/devices/samsung-s10e-evolutionx.md) — Samsung S10e Evolution X 11.11 guide
- [legacy/README.md](legacy/README.md) — Preserved per-device scripts for TB-7304F, CAT S31, and Pixi 3

## License

Licensed under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)).
