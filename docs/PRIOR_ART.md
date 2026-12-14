# Prior Art Evaluation & Attribution

Before designing DroidTune, we inspected and evaluated the major open-source Android kernel and userspace tuning projects to understand what works reliably across Android 5.0–16, what breaks on modern Power HALs/GKI kernels, and which proven ideas to reuse (with full GPL-3.0-or-later compatibility and credit).

## Comparison of Existing Tools

| Project | License | Architecture | Strengths | Limitations Addressed by DroidTune |
|---|---|---|---|---|
| **[tytydraco/KTweak](https://github.com/tytydraco/KTweak)** | BSD-2-Clause | Shell Magisk module (separate branches: `balance`, `latency`, `budget`, `throughput`) | Clean, conservative POSIX shell style; well-researched `schedutil` rate limits (`4000`/`16000` µs) and CFS latency/budget granularity presets; zero-bloat write helpers. | Separate git branches instead of runtime profile selection; does not parse `libperfmgr` `powerhint.json` to avoid Power HAL fights; no ZRAM/LMK/debloat/userspace/rollback journaling; no before/after benchmarks. |
| **[NotZeetaa/YAKT](https://github.com/NotZeetaa/YAKT)** | MIT | Shell Magisk module | Broad node coverage across Android kernels (MGLRU, UFS/eMMC I/O, VM ratios, `sched_schedstats`). | Aggressive static writes across heterogeneous SoCs without checking Power HAL ownership; no per-boot baseline restore or drift enforcement; no AI adaptation or userspace safety guards. |
| **[iodn/android-kernel-tweaker (AKTune)](https://github.com/iodn/android-kernel-tweaker)** | GPL-3.0 | Adaptive daemon + baseline restore | Excellent concept of capturing pre-tune baselines and restoring cleanly; adaptive profile switching. | Runs a persistent background daemon (costs RAM/CPU on 1 GB devices); does not provide PC ADB orchestration, debloat safety, or on-device `agy` adaptation. |
| **[yc9559/uperf](https://github.com/yc9559/uperf)** | Apache-2.0 | Archived native C++ power-hint daemon | Deep per-SoC tuning tables and touch/app-launch awareness. | Archived; ships opaque precompiled binaries tied to specific SoC power tables that conflict with modern `libperfmgr` / custom ROM Power HALs (e.g., LineageOS / Evolution X). |
| **[RiProG-id/Better-Kernel-Tweaks](https://github.com/RiProG-id/Better-Kernel-Tweaks)** | MIT | C binary Magisk module | Fast native execution. | Hard-coded sysfs assumptions; harder for users or AI agents to inspect, audit, and adapt per-device without recompiling. |
| **[lululoid/LMKD-PSI-Activator](https://github.com/lululoid/LMKD-PSI-Activator)** | — | Prop-only Magisk module | Clean insight: activating `ro.lmk.use_psi=true` when kernel PSI is present improves modern `lmkd` responsiveness. | Single-purpose; does not verify `/proc/pressure/memory` presence across older kernels (e.g., Exynos 9820 4.14 without PSI) before toggling. |
| **[Universal Android Debloater Next Generation (UAD-ng)](https://github.com/Universal-Debloater-Alliance/universal-android-debloater-next-generation)** | GPL-3.0 | Desktop Rust GUI + 5,399-package community JSON database | Gold-standard community-audited package classifications (`Recommended`, `Advanced`, `Expert`, `Unsafe`). | Desktop-only; does not perform kernel/VM/ZRAM tuning or Magisk `.replace` whiteouts for persistent priv-apps. |

## What DroidTune Reuses & Credits

- **From KTweak (BSD-2):** Non-EAS `schedutil` balanced rate limits (`up_rate_limit_us=4000`, `down_rate_limit_us=16000`), and opt-in `performance` (latency) / `battery` (budget) CFS scheduler granularity constants.
- **From AKTune (GPL-3):** Per-boot baseline snapshotting (`baseline.tsv` keyed by `/proc/sys/kernel/random/boot_id`) for instant live kernel rollback without requiring a reboot.
- **From LMKD-PSI-Activator:** Probing `/proc/pressure/memory` before enabling `ro.lmk.use_psi=true` via `resetprop` + `lmkd.reinit=1`.
- **From UAD-ng (GPL-3):** Curated `aosp-safe.txt` verified 100% against UAD-ng `"Recommended"` ratings, plus live `--uad recommended` integration in `./droidtune debloat`.
- **From LineageOS `android_device_samsung_exynos9820-common`:** Real-world verification of `libperfmgr` `powerhint.json` owned paths, Exynos 9820 `schedutil`, SSWAP `swappiness=160`, and kernel 4.14 characteristics on Samsung Galaxy S10e (`beyond0lte`).

## License

DroidTune is licensed under **GNU General Public License v3.0 or later (GPL-3.0-or-later)** to remain fully compatible with GPL-3 prior art (AKTune, UAD-ng) and open community contributions.
