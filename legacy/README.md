# Legacy Per-Device Scripts

These standalone PC-over-ADB scripts are the original hardware-validated scripts for the three reference devices from the project's genesis. They are preserved here with verified fixes applied, while all active development and universal support live in the main **DroidTune** Android APK (`app/`), universal module (`module/`), and PC orchestrator (`./droidtune`).

| Script(s) | Target Device | Notes |
|---|---|---|
| `tb7304f_optimize.sh`<br>`tb7304f_userspace_extras.sh` | **Lenovo Tab 7 Essential (TB-7304F)** — MT8167D, Android 7.0, 1 GB RAM, Magisk | Includes the Android 7.0 WebView fallback fix in `swap_chrome()` (`dumpsys webviewupdate` is empty on Nougat; verifies `com.google.android.webview` / `com.android.webview` directly). For Android 7.0 `--swap-chrome`, supply an `arm64-v8a` Android System WebView APK ≤ v119. |
| `pixi3_optimize.sh` | **Alcatel Pixi 3 (10) 3G (9010X)** — MT8321, Android 5.1, kernel 3.10, 1 GB RAM, Magisk v20.4 | Uses push-file execution to work around Android 5.x `adbd` stdin drops. |
| `cats31_optimize.sh`<br>`cats31_userspace_extras.sh` | **CAT S31** — MSM8909, Android 8.1, 2 GB RAM, Magisk | Includes the Magisk `.replace` systemless whiteout for the persistent `se.appland.cat.v2` priv-app. Keeps `ro.config.low_ram` untouched on 2 GB RAM. |

## Usage Example (Lenovo TB-7304F)

```bash
./legacy/tb7304f_optimize.sh          # Apply core tweaks & Magisk module
adb reboot                            # Wait ~45s after unlock
./legacy/tb7304f_optimize.sh --verify # Confirm settings persisted
./legacy/tb7304f_userspace_extras.sh --adblock
```

> For any new device — or if you want autonomous AI adaptation via `agy`, a universal Android APK, and before/after diagnostic benchmarks — use **DroidTune** from the repository root instead.
