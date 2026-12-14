# Changelog

## v1.0.0 — Initial Universal Release

### Added
- **Universal Android APK (`app/` — `DroidTune.apk`, minSdk 21 / Android 5.0–16):**
  - Bundles the complete programmatic `droidtune` engine inside APK assets and installs/manages the persistent Magisk/KernelSU/APatch boot module.
  - Programmatic sysopt-style hardware, kernel, Power HAL, ZRAM, LMK, I/O, and thermal telemetry dashboard.
  - **Antigravity CLI (`agy`) Native Android Wrapper:** Downloads & SHA-512-verifies the official Google `android_arm64` Bionic CLI binary on arm64 Android 7.0+ devices, supports Google OAuth (`agy login --no-browser`) and `GEMINI_API_KEY` authentication, and runs headlessly in both full agentic (`--output-format stream-json`) and zero-shell safe schema (`--json-schema` + feedback retry) modes.
  - **Built-in Lightweight Gemini Function-Calling Agent:** Pure-Kotlin <15 MB RAM fallback for 32-bit ARM and 1–2 GB RAM devices where the 259 MB `agy` arm64 binary cannot run.
  - **100% Offline Deterministic Engine Mode:** Full programmatic optimization with zero network or API key required.
  - **Before vs. After Diagnostic Comparison Dashboard:** Programmatic memory, ZRAM, VM, I/O sync latency, CPU compute latency, cold app launch latency, package/process counts, thermal safety check, and shareable Markdown report.
- **Retained Device Adaptation Layer (`/data/adb/droidtune/device_adaptation.conf` & `device_hook.sh`):**
  - Allows `agy` / Gemini (or power users) to adapt the programmatic layer when device-specific problems or drift arise, permanently retaining the adaptation across reboots while enforcing hard safety validation (blocking thermal, voltage, and `/system` writes).
- **Universal Magisk / KernelSU / APatch Module (`module/`):**
  - Hardware-probing engine (`detect.sh`, `tune.sh`, `userspace.sh`, `bench.sh`, `adapt.sh`) tested across `dash`, `mksh`, and `busybox ash`.
  - Power HAL conflict avoidance (`libperfmgr` `powerhint*.json` node parser + opaque QTI/MTK HAL guard).
  - Validated hardware profiles for Lenovo TB-7304F, Alcatel Pixi 3 (10) 9010X, and CAT S31, plus full universal auto-mode support for modern ROMs including Samsung S10e (`beyond0lte`, Exynos 9820) on Evolution X 11.11 (Android 16).
  - Dynamic protected-package safety engine and UAD-ng Recommended curated `aosp-safe.txt`.
- **PC-Side ADB Orchestrator (`./droidtune`):**
  - Supports `auto`, `agy` (PC-hosted `agy` over ADB), `apk` installer, `debloat --uad`, `extras`, and full `rollback` using legacy-ADB-safe push-file execution.
- **Legacy Device Scripts (`legacy/`):**
  - Preserved standalone Lenovo TB-7304F, CAT S31, and Alcatel Pixi 3 scripts with the Android 7.0 WebView fallback and CAT S31 `.replace` fixes.
