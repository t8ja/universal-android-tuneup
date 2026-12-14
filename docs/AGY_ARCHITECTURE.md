# DroidTune + Antigravity (`agy`) Adaptive Architecture

DroidTune combines a **deterministic, hardware-probing programmatic engine** (`module/`) with an **intelligent agentic optimization layer** wrapped inside a single universal Android APK (`DroidTune.apk`, minSdk 21) and PC CLI (`./droidtune agy`).

## Why Hybrid (Programmatic Sysopt + Agentic Adaptation)?

Purely static scripts inevitably run into device-specific edge cases across hundreds of kernels, SoCs, and custom ROMs (e.g., Exynos 9820 `freqvar_*` schedutil nodes on Evolution X 11.11, vendor init scripts causing sysfs drift, weird ZRAM backing devices, or unfamiliar OEM bloat packages).
Conversely, letting an LLM blindly run raw shell commands without structure is slow, non-repeatable, and lacks objective measurement.

DroidTune solves both halves:

```mermaid
flowchart TD
    A["1. Programmatic Sysopt Probe (droidtune detect --json)"] --> B["2. Programmatic BEFORE Snapshot (before.json)"]
    B --> C{"3. Select Intelligence Backend"}
    C -->|"arm64, Android 7+, >=2GB RAM (e.g. S10e)"| D["Native On-Device agy CLI (android_arm64 Bionic)"]
    C -->|"32-bit or 1-2GB RAM (e.g. TB-7304F, S31, Pixi 3)"| E["Built-in Lightweight Gemini Agent (<15 MB RAM)"]
    C -->|"No Network / No Key"| F["Offline Deterministic Engine"]
    D --> G["4. Apply, Detect Errors/Drift & Adapt"]
    E --> G
    F --> H
    G --> I["Hard Safety Validator (Kotlin + POSIX sh)"]
    I --> J["Retain Adaptation: device_adaptation.conf + device_hook.sh"]
    J --> H["5. Programmatic Apply + Enforce + Settings + TRIM"]
    H --> K["6. Programmatic AFTER Snapshot (after.json)"]
    K --> L["7. Before vs. After Diagnostic Comparison & Report"]
```

## How Official `agy` Runs Natively Inside the Android APK

Google ships an official native Android Bionic AArch64 build of Antigravity CLI (`cli_android_arm64.tar.gz`, NDK r29, API 24+, linking **only** `liblog.so`, `libc.so`, `libm.so`, `libdl.so` — zero Termux dependencies).

1. **On-Demand Download & SHA-512 Verification:** Rather than bloating the APK with a 259 MB binary, `AgyManager` queries Google's official manifest (`.../manifests/android_arm64.json`), streams the tarball, verifies its exact **SHA-512** checksum, extracts `antigravity` in pure Kotlin (`GZIPInputStream` + POSIX ustar reader), and installs it to `/data/adb/droidtune/bin/agy` (`0755`, owned by `root`). Running under `su` cleanly bypasses Android 10+ app-data W^X (`app_data_file:execute_no_trans`) restrictions.
2. **Environment Conditioning:** `AgyManager` configures `HOME=/data/adb/droidtune/agy_home`, `TMPDIR=/data/adb/droidtune/tmp`, `SHELL` (Termux bash if installed, else `/system/bin/sh`), `SSL_CERT_DIR` (`/apex/com.android.conscrypt/cacerts` on Android 14+, else `/system/etc/security/cacerts`), `AGY_CLI_DISABLE_AUTO_UPDATE=true`, and `enableTerminalSandbox: false`.
3. **Dual Authentication:**
   - **Google Account OAuth:** `agy login --no-browser` prints the Google OAuth URL, which the APK opens in Android's browser; the user pastes the authorization code back into the dialog.
   - **Gemini API Key:** Sets `modelProvider: "gemini"` in `settings.json` and exports `GEMINI_API_KEY`.
4. **Two Execution Sub-Modes:**
   - **Autonomous Agentic (`--output-format stream-json`):** `agy` works directly inside `/data/adb/droidtune/workspace/` (with `AGENTS.md`, `device_profile.json`, `before_benchmark.json`, `deterministic_plan.txt`) and streams live NDJSON `init`, `step_update`, `tool`, and `result` events into the APK console.
   - **Safe Schema Plan + Retry Loop (`--output-format json --json-schema`):** `agy` gets **zero shell execution**; it returns a schema-validated JSON `AdaptationPayload`. DroidTune validates and applies it programmatically, checks `droidtune verify` for failures or drift, and if any problem arises, resumes the conversation (`--conversation <id>`) with the exact error/drift output so `agy` adapts the programmatic layer until clean.

## Persistent Device Adaptation Retention

Every adaptation produced by `agy` or the built-in Gemini agent is stored outside the module code in `/data/adb/droidtune/`:

- `device_adaptation.conf` — strict `KEY='VALUE'` overrides loaded automatically on every boot (`defaults.conf` → `profiles/*.conf` → **`device_adaptation.conf`** → `config.conf`).
- `device_hook.sh` — optional POSIX sh snippet executed inside `tune.sh` using `want CATEGORY PATH VALUE REASON` so custom device tweaks automatically inherit baseline journaling, Power HAL skipping, thermal safety blocking, drift enforcement, and one-tap rollback.
- `device_debloat.txt` / `device_protect.txt` — retained per-device package additions/protections.
- `adaptation_notes.md` — human-readable explanation of what problem arose and why the adaptation was retained.

On every subsequent boot, the Magisk/KernelSU/APatch `service.sh` replays the retained adaptation deterministically in <2 seconds with **zero AI calls and zero network access**.

## Universal Fallback for 32-Bit & Low-RAM Devices

Devices like the **CAT S31** (32-bit `armeabi-v7a`), **Alcatel Pixi 3 9010X** (32-bit, API 22, 1 GB RAM), and **Lenovo TB-7304F** (1 GB RAM) cannot run a 259 MB 64-bit `agy` binary directly on-device. DroidTune automatically detects `native_agy_capable: 0` and offers three seamless paths:
1. **Built-in Lightweight Gemini Function-Calling Agent** right inside `DroidTune.apk` (<15 MB RAM, pure Kotlin HTTPS, API 21+, exact same tools & retained adaptation layer!).
2. **PC-Hosted `agy` over ADB** (`./droidtune agy` on your Linux PC optimizes any connected rooted device via ADB and pushes the retained adaptation onto the device).
3. **100% Offline Deterministic Mode** inside the APK or flashable module zip.
