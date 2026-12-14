package com.droidtune.app

import org.json.JSONObject
import java.util.Locale

object DiagnosticsParser {

    fun parseTelemetry(jsonText: String): DeviceTelemetry {
        val cleaned = extractJsonObject(jsonText)
        val root = JSONObject(cleaned)
        val dev = root.optJSONObject("device") ?: JSONObject()
        val rt = root.optJSONObject("root") ?: JSONObject()
        val soc = root.optJSONObject("soc") ?: JSONObject()
        val hal = root.optJSONObject("power_hal") ?: JSONObject()
        val mem = root.optJSONObject("memory") ?: JSONObject()
        val stor = root.optJSONObject("storage") ?: JSONObject()
        val dt = root.optJSONObject("droidtune") ?: JSONObject()

        val policies = mutableListOf<CpuPolicyInfo>()
        val polArr = soc.optJSONArray("policies")
        if (polArr != null) {
            for (i in 0 until polArr.length()) {
                val p = polArr.optJSONObject(i) ?: continue
                policies.add(
                    CpuPolicyInfo(
                        path = p.optString("path"),
                        governor = p.optString("governor"),
                        minKhz = p.optString("min_khz"),
                        maxKhz = p.optString("max_khz"),
                        freqs = p.optString("freqs")
                    )
                )
            }
        }

        val storageDevs = mutableListOf<StorageDeviceInfo>()
        val devArr = stor.optJSONArray("devices")
        if (devArr != null) {
            for (i in 0 until devArr.length()) {
                val d = devArr.optJSONObject(i) ?: continue
                storageDevs.add(
                    StorageDeviceInfo(
                        dev = d.optString("dev"),
                        scheduler = d.optString("scheduler"),
                        readAheadKb = d.optString("read_ahead_kb")
                    )
                )
            }
        }

        val thermals = mutableListOf<ThermalZoneInfo>()
        val thmArr = root.optJSONArray("thermals")
        if (thmArr != null) {
            for (i in 0 until thmArr.length()) {
                val t = thmArr.optJSONObject(i) ?: continue
                thermals.add(ThermalZoneInfo(t.optString("type"), t.optString("temp")))
            }
        }

        return DeviceTelemetry(
            version = root.optString("version", "1.0.0"),
            model = dev.optString("model", "Unknown"),
            codename = dev.optString("codename", "unknown"),
            brand = dev.optString("brand", ""),
            manufacturer = dev.optString("manufacturer", ""),
            androidRelease = dev.optString("android_release", "?"),
            sdk = dev.optInt("sdk", 0),
            rom = dev.optString("rom", "unknown"),
            romVersion = dev.optString("rom_version", ""),
            abi = dev.optString("abi", ""),
            kernel = dev.optString("kernel", ""),
            selinux = dev.optString("selinux", ""),
            crypto = dev.optString("crypto", ""),
            rootImpl = rt.optString("impl", "unknown"),
            rootVersion = rt.optString("version", ""),
            socVendor = soc.optString("vendor", "unknown"),
            board = soc.optString("board", ""),
            hardware = soc.optString("hardware", ""),
            socModel = soc.optString("model", ""),
            ncpu = soc.optInt("ncpu", 0),
            heterogeneous = soc.optInt("heterogeneous", 0) == 1,
            eas = soc.optInt("eas", 0) == 1,
            schedtune = soc.optInt("schedtune", 0) == 1,
            uclamp = soc.optInt("uclamp", 0) == 1,
            hps = soc.optInt("hps", 0) == 1,
            coreCtl = soc.optString("core_ctl", ""),
            governors = soc.optString("governors", ""),
            policies = policies,
            perfHalType = hal.optString("type", "none"),
            perfHalOpaque = hal.optInt("opaque", 0) == 1,
            perfHalOwnedPaths = hal.optString("owned_paths", ""),
            memTotalMb = mem.optInt("total_mb", 0),
            ramClassGb = mem.optInt("ram_class_gb", 0),
            memAvailKb = mem.optInt("available_kb", 0),
            lowRamProp = mem.optString("low_ram_prop", ""),
            lmk = mem.optString("lmk", "unknown"),
            psi = mem.optInt("psi", 0) == 1,
            mglru = mem.optString("mglru", ""),
            freezer = mem.optInt("freezer", 0) == 1,
            zramPresent = mem.optInt("zram_present", 0) == 1,
            zramActive = mem.optInt("zram_active", 0) == 1,
            zramAlgo = mem.optString("zram_algo", ""),
            zramAlgos = mem.optString("zram_algos", ""),
            zramMb = mem.optInt("zram_mb", 0),
            zramBacking = mem.optString("zram_backing", "none"),
            swapTotalKb = mem.optInt("swap_total_kb", 0),
            swapUsedKb = mem.optInt("swap_used_kb", 0),
            swappiness = mem.optString("swappiness", ""),
            pageCluster = mem.optString("page_cluster", ""),
            dirtyBgRatio = mem.optString("dirty_bg_ratio", ""),
            dirtyRatio = mem.optString("dirty_ratio", ""),
            minfree = mem.optString("minfree", ""),
            storageType = stor.optString("type", "unknown"),
            storageDevices = storageDevs,
            thermals = thermals,
            profile = dt.optString("profile", "balanced"),
            deviceProfile = dt.optString("device_profile", ""),
            adapted = dt.optInt("adapted", 0) == 1,
            nativeAgyCapable = dt.optInt("native_agy_capable", 0) == 1,
            rawJson = cleaned
        )
    }

    fun parseBenchSnapshot(jsonText: String): BenchSnapshot {
        val cleaned = extractJsonObject(jsonText)
        val o = JSONObject(cleaned)
        return BenchSnapshot(
            label = o.optString("label", "snapshot"),
            timestamp = o.optString("timestamp", ""),
            bootId = o.optString("boot_id", ""),
            uptimeS = o.optString("uptime_s", ""),
            model = o.optString("model", ""),
            rom = o.optString("rom", ""),
            profile = o.optString("profile", "balanced"),
            adapted = o.optInt("adapted", 0) == 1,
            memTotalKb = o.optLong("mem_total_kb", 0),
            memAvailableKb = o.optLong("mem_available_kb", 0),
            memFreeKb = o.optLong("mem_free_kb", 0),
            memCachedKb = o.optLong("mem_cached_kb", 0),
            swapTotalKb = o.optLong("swap_total_kb", 0),
            swapUsedKb = o.optLong("swap_used_kb", 0),
            zramAlgo = o.optString("zram_algo", ""),
            zramMb = o.optInt("zram_mb", 0),
            zramOrigKb = o.optLong("zram_orig_kb", 0),
            zramComprKb = o.optLong("zram_compr_kb", 0),
            zramMemUsedKb = o.optLong("zram_mem_used_kb", 0),
            zramRatio = o.optString("zram_ratio", "0.00"),
            swappiness = o.optString("swappiness", ""),
            pageCluster = o.optString("page_cluster", ""),
            dirtyBgRatio = o.optString("dirty_bg_ratio", ""),
            dirtyRatio = o.optString("dirty_ratio", ""),
            minfree = o.optString("minfree", ""),
            lowRam = o.optString("low_ram", ""),
            psiMemSomeAvg10 = o.optString("psi_mem_some_avg10", ""),
            ioDev = o.optString("io_dev", ""),
            ioScheduler = o.optString("io_scheduler", ""),
            readAheadKb = o.optString("read_ahead_kb", ""),
            maxTempMc = o.optInt("max_temp_mc", 0),
            enabledPkgs = o.optInt("enabled_pkgs", 0),
            disabledPkgs = o.optInt("disabled_pkgs", 0),
            runningProcs = o.optInt("running_procs", 0),
            animWindow = o.optString("anim_window", ""),
            animTransition = o.optString("anim_transition", ""),
            animAnimator = o.optString("anim_animator", ""),
            ioSyncMs = o.optInt("io_sync_ms", 0),
            cpuLoopMs = o.optInt("cpu_loop_ms", 0),
            launchMedianMs = o.optInt("launch_median_ms", 0),
            launchStatus = o.optString("launch_status", ""),
            appliedOk = o.optInt("applied_ok", 0),
            appliedSame = o.optInt("applied_same", 0),
            appliedFail = o.optInt("applied_fail", 0),
            appliedAction = o.optInt("applied_action", 0),
            rawJson = cleaned
        )
    }

    fun compare(before: BenchSnapshot, after: BenchSnapshot): BeforeAfterComparison {
        val metrics = mutableListOf<MetricDelta>()

        val bAvailMb = before.memAvailableKb / 1024.0
        val aAvailMb = after.memAvailableKb / 1024.0
        val dAvailMb = aAvailMb - bAvailMb
        metrics.add(
            MetricDelta(
                name = "Available RAM",
                before = String.format(Locale.US, "%.1f MB", bAvailMb),
                after = String.format(Locale.US, "%.1f MB", aAvailMb),
                delta = String.format(Locale.US, "%+.1f MB", dAvailMb),
                sentiment = when {
                    dAvailMb > 5.0 -> DeltaSentiment.IMPROVED
                    dAvailMb < -25.0 -> DeltaSentiment.REGRESSED
                    else -> DeltaSentiment.NEUTRAL
                }
            )
        )

        val bSwapMb = before.swapUsedKb / 1024.0
        val aSwapMb = after.swapUsedKb / 1024.0
        metrics.add(
            MetricDelta(
                name = "Swap Used",
                before = String.format(Locale.US, "%.1f MB", bSwapMb),
                after = String.format(Locale.US, "%.1f MB", aSwapMb),
                delta = String.format(Locale.US, "%+.1f MB", aSwapMb - bSwapMb),
                sentiment = DeltaSentiment.NEUTRAL
            )
        )

        metrics.add(
            MetricDelta(
                name = "ZRAM Config",
                before = "${before.zramAlgo.ifBlank { "none" }} / ${before.zramMb} MB (${before.zramRatio}x)",
                after = "${after.zramAlgo.ifBlank { "none" }} / ${after.zramMb} MB (${after.zramRatio}x)",
                delta = if (before.zramAlgo != after.zramAlgo || before.zramMb != after.zramMb) "optimized" else "unchanged",
                sentiment = if (before.zramAlgo == "lzo" && after.zramAlgo == "lz4") DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        metrics.add(
            MetricDelta(
                name = "VM (swap / cluster / dirty)",
                before = "${before.swappiness} / ${before.pageCluster} / ${before.dirtyBgRatio}:${before.dirtyRatio}",
                after = "${after.swappiness} / ${after.pageCluster} / ${after.dirtyBgRatio}:${after.dirtyRatio}",
                delta = if (before.pageCluster != "0" && after.pageCluster == "0") "page-cluster=0" else "tuned",
                sentiment = if (before.pageCluster != "0" && after.pageCluster == "0") DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        metrics.add(
            MetricDelta(
                name = "Storage I/O Queue",
                before = "${before.ioScheduler.ifBlank { "-" }} / ${before.readAheadKb} KB",
                after = "${after.ioScheduler.ifBlank { "-" }} / ${after.readAheadKb} KB",
                delta = if (before.ioScheduler != after.ioScheduler || before.readAheadKb != after.readAheadKb) "tuned" else "kept",
                sentiment = if (before.ioScheduler == "cfq" && after.ioScheduler == "deadline") DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        if (before.ioSyncMs > 0 && after.ioSyncMs > 0) {
            val diff = after.ioSyncMs - before.ioSyncMs
            val pct = (diff * 100.0) / before.ioSyncMs
            metrics.add(
                MetricDelta(
                    name = "Storage Sync Latency",
                    before = "${before.ioSyncMs} ms",
                    after = "${after.ioSyncMs} ms",
                    delta = String.format(Locale.US, "%+d ms (%.0f%%)", diff, pct),
                    sentiment = when {
                        diff < -3 -> DeltaSentiment.IMPROVED
                        diff > 15 -> DeltaSentiment.REGRESSED
                        else -> DeltaSentiment.NEUTRAL
                    }
                )
            )
        }

        if (before.cpuLoopMs > 0 && after.cpuLoopMs > 0) {
            val diff = after.cpuLoopMs - before.cpuLoopMs
            val pct = (diff * 100.0) / before.cpuLoopMs
            metrics.add(
                MetricDelta(
                    name = "CPU Compute Latency",
                    before = "${before.cpuLoopMs} ms",
                    after = "${after.cpuLoopMs} ms",
                    delta = String.format(Locale.US, "%+d ms (%.0f%%)", diff, pct),
                    sentiment = when {
                        diff < -5 -> DeltaSentiment.IMPROVED
                        diff > 20 -> DeltaSentiment.REGRESSED
                        else -> DeltaSentiment.NEUTRAL
                    }
                )
            )
        }

        if (before.launchMedianMs > 0 && after.launchMedianMs > 0) {
            val diff = after.launchMedianMs - before.launchMedianMs
            val pct = (diff * 100.0) / before.launchMedianMs
            metrics.add(
                MetricDelta(
                    name = "Cold Launch (Settings)",
                    before = "${before.launchMedianMs} ms",
                    after = "${after.launchMedianMs} ms",
                    delta = String.format(Locale.US, "%+d ms (%.0f%%)", diff, pct),
                    sentiment = when {
                        diff < -10 -> DeltaSentiment.IMPROVED
                        diff > 30 -> DeltaSentiment.REGRESSED
                        else -> DeltaSentiment.NEUTRAL
                    }
                )
            )
        }

        val pkgDiff = after.enabledPkgs - before.enabledPkgs
        metrics.add(
            MetricDelta(
                name = "Enabled Packages",
                before = "${before.enabledPkgs}",
                after = "${after.enabledPkgs}",
                delta = String.format(Locale.US, "%+d", pkgDiff),
                sentiment = if (pkgDiff < 0) DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        val procDiff = after.runningProcs - before.runningProcs
        metrics.add(
            MetricDelta(
                name = "Running Processes",
                before = "${before.runningProcs}",
                after = "${after.runningProcs}",
                delta = String.format(Locale.US, "%+d", procDiff),
                sentiment = if (procDiff < 0) DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        metrics.add(
            MetricDelta(
                name = "UI Animation Scale",
                before = before.animWindow.ifBlank { "default" },
                after = after.animWindow.ifBlank { "default" },
                delta = if (before.animWindow != after.animWindow) "snappier" else "unchanged",
                sentiment = if (after.animWindow == "0" || after.animWindow == "0.5") DeltaSentiment.IMPROVED else DeltaSentiment.NEUTRAL
            )
        )

        val bTemp = before.maxTempMc / 1000.0
        val aTemp = after.maxTempMc / 1000.0
        metrics.add(
            MetricDelta(
                name = "Peak Thermal Sensor",
                before = String.format(Locale.US, "%.1f °C", bTemp),
                after = String.format(Locale.US, "%.1f °C", aTemp),
                delta = String.format(Locale.US, "%+.1f °C (limits untouched)", aTemp - bTemp),
                sentiment = DeltaSentiment.NEUTRAL
            )
        )

        metrics.add(
            MetricDelta(
                name = "Applied Journal",
                before = "-",
                after = "ok=${after.appliedOk}, same=${after.appliedSame}, fail=${after.appliedFail}",
                delta = if (after.appliedFail == 0) "clean" else "${after.appliedFail} failed",
                sentiment = if (after.appliedFail == 0) DeltaSentiment.IMPROVED else DeltaSentiment.REGRESSED
            )
        )

        val md = buildString {
            appendLine("# DroidTune Before vs. After Report")
            appendLine()
            appendLine("- **Device:** ${after.model} (`${after.rom}`)")
            appendLine("- **Profile:** `${after.profile}` | **Device Adaptation Retained:** `${after.adapted}`")
            appendLine("- **Before:** ${before.timestamp} -> **After:** ${after.timestamp}")
            appendLine()
            appendLine("| Metric | Before | After | Delta |")
            appendLine("|---|---|---|---|")
            for (m in metrics) {
                appendLine("| ${m.name} | ${m.before} | ${m.after} | ${m.delta} |")
            }
        }

        return BeforeAfterComparison(before, after, metrics, md)
    }

    fun extractJsonObject(raw: String): String {
        val start = raw.indexOf('{')
        val end = raw.lastIndexOf('}')
        if (start < 0 || end <= start) {
            throw IllegalArgumentException("No JSON object found in output: ${raw.take(200)}")
        }
        return raw.substring(start, end + 1)
    }
}
