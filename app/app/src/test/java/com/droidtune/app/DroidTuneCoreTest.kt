package com.droidtune.app

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.zip.GZIPOutputStream

class DroidTuneCoreTest {

    @Test
    fun parseTelemetry_s10eEvolutionX() {
        val json = """
        {
          "version": "1.0.0",
          "device": {
            "model": "SM-G970F",
            "codename": "beyond0lte",
            "brand": "samsung",
            "manufacturer": "samsung",
            "android_release": "16",
            "sdk": 36,
            "rom": "evolution",
            "rom_version": "11.11",
            "abi": "arm64-v8a",
            "kernel": "4.14.356-lineage",
            "selinux": "Enforcing",
            "crypto": "file"
          },
          "root": { "impl": "magisk", "version": "28.1 (28100)" },
          "soc": {
            "vendor": "exynos",
            "board": "exynos9820",
            "hardware": "exynos9820",
            "model": "",
            "ncpu": 8,
            "heterogeneous": 1,
            "eas": 1,
            "schedtune": 1,
            "uclamp": 0,
            "hps": 0,
            "core_ctl": "",
            "governors": "schedutil schedutil schedutil",
            "policies": [
              {"path":"/sys/devices/system/cpu/cpufreq/policy0","governor":"schedutil","min_khz":"442000","max_khz":"1950000","freqs":"442000 1950000"}
            ]
          },
          "power_hal": {
            "type": "libperfmgr",
            "opaque": 0,
            "owned_paths": "/dev/stune/top-app/schedtune.boost"
          },
          "memory": {
            "total_mb": 5632,
            "ram_class_gb": 6,
            "available_kb": 2400000,
            "low_ram_prop": "false",
            "lmk": "lmkd-legacy",
            "psi": 0,
            "mglru": "",
            "freezer": 1,
            "zram_present": 1,
            "zram_active": 1,
            "zram_algo": "lz4",
            "zram_algos": "lzo lz4",
            "zram_mb": 2560,
            "zram_backing": "none",
            "swap_total_kb": 2621440,
            "swap_used_kb": 512000,
            "swappiness": "160",
            "page_cluster": "3",
            "dirty_bg_ratio": "5",
            "dirty_ratio": "20",
            "minfree": ""
          },
          "storage": {
            "type": "ufs",
            "devices": [{"dev":"sda","scheduler":"[mq-deadline] kyber none","read_ahead_kb":"512"}]
          },
          "thermals": [{"type":"BIG","temp":"38000"}],
          "droidtune": {
            "profile": "balanced",
            "device_profile": "",
            "adapted": 1,
            "native_agy_capable": 1
          }
        }
        """.trimIndent()

        val t = DiagnosticsParser.parseTelemetry(json)
        assertEquals("SM-G970F", t.model)
        assertEquals("beyond0lte", t.codename)
        assertEquals("evolution", t.rom)
        assertEquals(36, t.sdk)
        assertTrue(t.eas)
        assertTrue(t.nativeAgyCapable)
        assertTrue(t.adapted)
        assertEquals("libperfmgr", t.perfHalType)
        assertEquals("160", t.swappiness)
        assertEquals(1, t.policies.size)
        assertEquals(1, t.storageDevices.size)
    }

    @Test
    fun compareBeforeAndAfter_computesDeltasAndMarkdown() {
        val beforeJson = """
        {
          "label":"before","timestamp":"2026-12-14T10:00:00","boot_id":"b1","uptime_s":"100.0",
          "model":"SM-G970F","rom":"evolution","profile":"balanced","adapted":0,
          "mem_total_kb":5767168,"mem_available_kb":2048000,"mem_free_kb":200000,"mem_cached_kb":1500000,
          "swap_total_kb":2621440,"swap_used_kb":614400,"zram_algo":"lzo","zram_mb":2560,
          "zram_orig_kb":500000,"zram_compr_kb":200000,"zram_mem_used_kb":210000,"zram_ratio":"2.50",
          "swappiness":"160","page_cluster":"3","dirty_bg_ratio":"5","dirty_ratio":"20",
          "minfree":"","low_ram":"false","psi_mem_some_avg10":"",
          "io_dev":"sda","io_scheduler":"cfq","read_ahead_kb":"512","max_temp_mc":39000,
          "enabled_pkgs":180,"disabled_pkgs":5,"running_procs":220,
          "anim_window":"1.0","anim_transition":"1.0","anim_animator":"1.0",
          "io_sync_ms":120,"cpu_loop_ms":95,"launch_median_ms":420,"launch_status":"ok",
          "applied_ok":0,"applied_same":0,"applied_fail":0,"applied_action":0
        }
        """.trimIndent()
        val afterJson = """
        {
          "label":"after","timestamp":"2026-12-14T10:05:00","boot_id":"b1","uptime_s":"400.0",
          "model":"SM-G970F","rom":"evolution","profile":"balanced","adapted":1,
          "mem_total_kb":5767168,"mem_available_kb":2355200,"mem_free_kb":400000,"mem_cached_kb":1600000,
          "swap_total_kb":2621440,"swap_used_kb":512000,"zram_algo":"lz4","zram_mb":2560,
          "zram_orig_kb":500000,"zram_compr_kb":190000,"zram_mem_used_kb":200000,"zram_ratio":"2.63",
          "swappiness":"160","page_cluster":"0","dirty_bg_ratio":"5","dirty_ratio":"20",
          "minfree":"","low_ram":"false","psi_mem_some_avg10":"",
          "io_dev":"sda","io_scheduler":"deadline","read_ahead_kb":"128","max_temp_mc":38500,
          "enabled_pkgs":172,"disabled_pkgs":13,"running_procs":198,
          "anim_window":"0.5","anim_transition":"0.5","anim_animator":"0.5",
          "io_sync_ms":88,"cpu_loop_ms":85,"launch_median_ms":340,"launch_status":"ok",
          "applied_ok":9,"applied_same":2,"applied_fail":0,"applied_action":1
        }
        """.trimIndent()

        val before = DiagnosticsParser.parseBenchSnapshot(beforeJson)
        val after = DiagnosticsParser.parseBenchSnapshot(afterJson)
        val cmp = DiagnosticsParser.compare(before, after)

        val ram = cmp.metrics.first { it.name == "Available RAM" }
        assertEquals(DeltaSentiment.IMPROVED, ram.sentiment)
        assertTrue(ram.delta.contains("+300.0 MB"))

        val launch = cmp.metrics.first { it.name == "Cold Launch (Settings)" }
        assertEquals(DeltaSentiment.IMPROVED, launch.sentiment)
        assertTrue(launch.delta.contains("-80 ms"))

        assertTrue(cmp.markdownReport.contains("# DroidTune Before vs. After Report"))
        assertTrue(cmp.markdownReport.contains("SM-G970F"))
    }

    @Test
    fun agyStreamParser_parsesInitToolAndResultEvents() {
        val initEv = AgyStreamParser.parseStreamLine(
            """{"event":"init","conversation_id":"cid-1","init":{"cwd":"/data/adb/droidtune/workspace","model":"gemini-4-hydrogen-medium","tools":["run_command","view_file"]}}"""
        ) as AgentEvent.Init
        assertEquals("cid-1", initEv.conversationId)
        assertEquals("gemini-4-hydrogen-medium", initEv.model)

        val toolEv = AgyStreamParser.parseStreamLine(
            """{"event":"step_update","step_update":{"conversation_id":"cid-1","step_index":2,"state":"DONE","step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"droidtune verify"},"output":"ok=7 fail=0"}}}"""
        ) as AgentEvent.ToolStep
        assertEquals("run_command", toolEv.toolName)
        assertEquals("droidtune verify", toolEv.summary)

        val resEv = AgyStreamParser.parseStreamLine(
            """{"event":"result","result":{"conversation_id":"cid-1","status":"SUCCESS","response":"Done!","duration_seconds":4.2,"structured_output":{"rationale":"Exynos tuned","config_overrides":{"READ_AHEAD_KB":"128"},"hook_script":"","extra_debloat":[],"extra_protect":[]}}}"""
        ) as AgentEvent.Finished
        assertEquals("SUCCESS", resEv.status)
        assertNotNull(resEv.structuredOutputJson)

        val payload = AgyStreamParser.parseAdaptationPayload(resEv.structuredOutputJson!!)
        assertEquals("128", payload.configOverrides["READ_AHEAD_KB"])
        assertEquals("Exynos tuned", payload.rationale)
    }

    @Test
    fun safetyValidator_allowsSafeAdaptationAndBlocksUnsafeOnes() {
        val good = AdaptationPayload(
            configOverrides = mapOf("SWAPPINESS" to "80", "READ_AHEAD_KB" to "128"),
            hookScript = """want vm /proc/sys/vm/page-cluster 0 "avoid swap stalls"""",
            extraDebloat = listOf("com.android.egg"),
            extraProtect = listOf("com.android.launcher3"),
            rationale = "Safe tuning"
        )
        assertTrue(AdaptationSafetyValidator.validate(good).ok)

        val badThermal = AdaptationPayload(
            configOverrides = mapOf("SWAPPINESS" to "80"),
            hookScript = "echo 95000 > /sys/class/thermal/thermal_zone0/trip_point_0_temp",
            extraDebloat = emptyList(),
            extraProtect = emptyList(),
            rationale = "unsafe"
        )
        assertFalse(AdaptationSafetyValidator.validate(badThermal).ok)

        val badInjection = AdaptationPayload(
            configOverrides = mapOf("SWAPPINESS" to "80; rm -rf /"),
            hookScript = "",
            extraDebloat = emptyList(),
            extraProtect = emptyList(),
            rationale = "unsafe"
        )
        assertFalse(AdaptationSafetyValidator.validate(badInjection).ok)

        val badPkg = AdaptationPayload(
            configOverrides = emptyMap(),
            hookScript = "",
            extraDebloat = listOf("com.android.systemui"),
            extraProtect = emptyList(),
            rationale = "unsafe"
        )
        assertFalse(AdaptationSafetyValidator.validate(badPkg).ok)
    }

    @Test
    fun tarGzExtractor_extractsTargetEntryCleanly() {
        val content = "ELF-mock-antigravity-binary-payload-12345".toByteArray()
        val tmpTarGz = File.createTempFile("agy_test_", ".tar.gz")
        val tmpOut = File.createTempFile("agy_out_", ".bin")
        try {
            val tarBytes = buildMinimalTar("antigravity", content)
            GZIPOutputStream(FileOutputStream(tmpTarGz)).use { it.write(tarBytes) }

            AgyManager.extractTarGzEntry(tmpTarGz, "antigravity", tmpOut)
            assertEquals(String(content), tmpOut.readText())
        } finally {
            tmpTarGz.delete()
            tmpOut.delete()
        }
    }

    @Test
    fun geminiAgent_executesFunctionCallLoopAndReturnsSummary() = runBlocking {
        var callCount = 0
        val executedTools = mutableListOf<String>()

        val mockPost: suspend (String, String) -> String = { _, _ ->
            callCount++
            if (callCount == 1) {
                JSONObject().put(
                    "candidates",
                    JSONArray().put(
                        JSONObject().put(
                            "content",
                            JSONObject()
                                .put("role", "model")
                                .put(
                                    "parts",
                                    JSONArray().put(
                                        JSONObject().put(
                                            "functionCall",
                                            JSONObject()
                                                .put("name", "write_adaptation")
                                                .put(
                                                    "args",
                                                    JSONObject()
                                                        .put("config_overrides_json", """{"READ_AHEAD_KB":"128"}""")
                                                        .put("rationale", "Trim UFS readahead")
                                                )
                                        )
                                    )
                                )
                        )
                    )
                ).toString()
            } else {
                JSONObject().put(
                    "candidates",
                    JSONArray().put(
                        JSONObject().put(
                            "content",
                            JSONObject()
                                .put("role", "model")
                                .put(
                                    "parts",
                                    JSONArray().put(JSONObject().put("text", "Optimization retained and verified."))
                                )
                        )
                    )
                ).toString()
            }
        }

        val executor = object : GeminiAgent.ToolExecutor {
            override suspend fun execute(name: String, args: JSONObject): String {
                executedTools.add(name)
                return "SAVED AND VALIDATED"
            }
        }

        val dummyTelemetry = DiagnosticsParser.parseTelemetry(
            """{"version":"1.0.0","device":{"model":"Test","codename":"test","sdk":34},"soc":{"ncpu":4},"memory":{"total_mb":4096,"ram_class_gb":4},"storage":{"type":"ufs"},"droidtune":{"profile":"balanced"}}"""
        )
        val dummyBench = DiagnosticsParser.parseBenchSnapshot(
            """{"label":"before","timestamp":"now","model":"Test","mem_available_kb":1024000}"""
        )

        val agent = GeminiAgent("fake-key", "gemini-2.5-flash", executor, mockPost)
        val finished = agent.runOptimization(dummyTelemetry, dummyBench, "plan", "optimize") {}

        assertEquals("SUCCESS", finished.status)
        assertEquals(listOf("write_adaptation"), executedTools)
        assertTrue(finished.response.contains("Optimization retained"))
    }

    @Test
    fun rootShellCompat_handlesFastExitAndTimeoutOnPreOreoPath() {
        // On JVM unit tests Build.VERSION.SDK_INT == 0 (< 26), exercising the API 21-25 fallback!
        val fastProc = ProcessBuilder("sh", "-c", "echo ok").start()
        assertTrue(RootShell.waitForCompat(fastProc, 5_000))
        assertEquals(0, fastProc.exitValue())

        val slowProc = ProcessBuilder("sh", "-c", "sleep 5").start()
        assertFalse(RootShell.waitForCompat(slowProc, 150))
        RootShell.destroyCompat(slowProc)
    }

    private fun buildMinimalTar(name: String, data: ByteArray): ByteArray {
        val header = ByteArray(512)
        val nameBytes = name.toByteArray(Charsets.US_ASCII)
        System.arraycopy(nameBytes, 0, header, 0, nameBytes.size)
        val mode = "0000755\u0000".toByteArray(Charsets.US_ASCII)
        System.arraycopy(mode, 0, header, 100, mode.size)
        val sizeStr = String.format("%011o\u0000", data.size).toByteArray(Charsets.US_ASCII)
        System.arraycopy(sizeStr, 0, header, 124, sizeStr.size)
        header[156] = '0'.code.toByte()
        for (i in 148 until 156) header[i] = ' '.code.toByte()
        var sum = 0
        for (b in header) sum += (b.toInt() and 0xff)
        val cksum = String.format("%06o\u0000 ", sum).toByteArray(Charsets.US_ASCII)
        System.arraycopy(cksum, 0, header, 148, cksum.size)

        val out = ByteArrayOutputStream()
        out.write(header)
        out.write(data)
        val pad = (512 - (data.size % 512)) % 512
        if (pad > 0) out.write(ByteArray(pad))
        out.write(ByteArray(1024)) // EOF blocks
        return out.toByteArray()
    }
}
