package com.droidtune.app

import android.content.Context
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicReference

data class OptimizationRunResult(
    val telemetry: DeviceTelemetry,
    val before: BenchSnapshot,
    val after: BenchSnapshot,
    val comparison: BeforeAfterComparison,
    val agentSummary: String,
    val adapted: Boolean
)

/**
 * Coordinates the complete autonomous device optimization workflow:
 *   1. Extract & sync bundled `droidtune` programmatic engine + install boot module
 *   2. Programmatic sysopt-style device telemetry extraction (`droidtune detect --json`)
 *   3. Capture programmatic Before diagnostic & benchmark snapshot (`before.json`)
 *   4. Run intelligent agentic layer (`agy` stream-json / `agy` safe schema / Gemini lightweight)
 *      OR offline deterministic engine — adapting & retaining device-specific config on issues
 *   5. Validate retained adaptation, apply settings + optional debloat + storage trim, enforce
 *   6. Capture programmatic After diagnostic & benchmark snapshot (`after.json`)
 *   7. Generate Before vs. After comparison + Markdown report!
 */
object OptimizationOrchestrator {

    const val DEFAULT_GOAL =
        "Optimize this rooted Android device for maximum UI responsiveness, memory headroom, and I/O smoothness without ever compromising thermals, stability, or core system functionality. Detect any write failures, Power HAL conflicts, or drift, adapt and retain the programmatic config for this specific device, and verify measurable improvement."

    suspend fun runFullAutonomous(
        context: Context,
        mode: OptimizationMode,
        goal: String,
        apiKey: String?,
        modelSlug: String?,
        applyDebloat: Boolean,
        keepGoogleApps: Boolean,
        fastBench: Boolean,
        activeProcessRef: AtomicReference<Process?>,
        onLog: (String) -> Unit,
        onEvent: (AgentEvent) -> Unit
    ): Result<OptimizationRunResult> {
        return try {
            onLog("[1/7] Syncing programmatic DroidTune engine & boot module...")
            val sync = EngineInstaller.installBootModule(context)
            if (!sync.isSuccess) {
                return Result.failure(RuntimeException("Engine install failed: ${sync.stderr}"))
            }

            onLog("[2/7] Extracting programmatic sysopt device telemetry...")
            val detRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' detect --json", 20_000)
            if (!detRes.isSuccess) {
                return Result.failure(RuntimeException("Detect failed: ${detRes.stderr}"))
            }
            val telemetry = DiagnosticsParser.parseTelemetry(detRes.stdout)
            val planRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' plan", 20_000)
            val deterministicPlan = planRes.stdout
            onLog("Device: ${telemetry.model} (${telemetry.codename}) | Android ${telemetry.androidRelease} | ${telemetry.rom} | ${telemetry.memTotalMb} MB RAM | HAL=${telemetry.perfHalType}")

            onLog("[3/7] Capturing BEFORE diagnostic & benchmark baseline...")
            val fastFlag = if (fastBench) "--fast" else ""
            val beforeRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' bench before $fastFlag", 60_000)
            if (!beforeRes.isSuccess) {
                return Result.failure(RuntimeException("Before benchmark failed: ${beforeRes.stderr}"))
            }
            val beforeSnap = DiagnosticsParser.parseBenchSnapshot(beforeRes.stdout)
            onLog("Before: MemAvail=${beforeSnap.memAvailableKb / 1024} MB, ZRAM=${beforeSnap.zramAlgo}/${beforeSnap.zramMb}M, I/O=${beforeSnap.ioScheduler}, sync=${beforeSnap.ioSyncMs}ms, cpu=${beforeSnap.cpuLoopMs}ms")

            onLog("[4/7] Running optimization engine ($mode)...")
            var agentSummary = ""
            when (mode) {
                OptimizationMode.NATIVE_AGY_AGENTIC -> {
                    AgyManager.stageWorkspace(telemetry, beforeSnap, deterministicPlan, goal)
                    val res = AgyManager.runAgenticOptimization(
                        goal = goal,
                        apiKey = apiKey,
                        modelSlug = modelSlug,
                        activeProcessRef = activeProcessRef,
                        onEvent = onEvent
                    )
                    agentSummary = res?.response?.ifBlank { res.error ?: "" } ?: ""
                    if (res?.status == "ERROR") {
                        onLog("WARN: agy returned error (${res.error}); falling back to deterministic baseline apply.")
                    }
                }

                OptimizationMode.NATIVE_AGY_SCHEMA -> {
                    AgyManager.stageWorkspace(telemetry, beforeSnap, deterministicPlan, goal)
                    agentSummary = runAgySchemaFeedbackLoop(
                        telemetry = telemetry,
                        beforeSnap = beforeSnap,
                        deterministicPlan = deterministicPlan,
                        goal = goal,
                        apiKey = apiKey,
                        modelSlug = modelSlug,
                        activeProcessRef = activeProcessRef,
                        onLog = onLog,
                        onEvent = onEvent
                    )
                }

                OptimizationMode.GEMINI_LIGHTWEIGHT -> {
                    if (apiKey.isNullOrBlank()) {
                        return Result.failure(IllegalStateException("Gemini API key is required for Built-in Gemini Agent mode."))
                    }
                    val executor = DeviceRootToolExecutor(onLog)
                    val agent = GeminiAgent(
                        apiKey = apiKey,
                        model = modelSlug?.ifBlank { GeminiAgent.DEFAULT_MODEL } ?: GeminiAgent.DEFAULT_MODEL,
                        toolExecutor = executor
                    )
                    val res = agent.runOptimization(
                        telemetry = telemetry,
                        beforeBench = beforeSnap,
                        deterministicPlan = deterministicPlan,
                        goal = goal,
                        onEvent = onEvent
                    )
                    agentSummary = res.response.ifBlank { res.error ?: "" }
                }

                OptimizationMode.OFFLINE_DETERMINISTIC -> {
                    onLog("Running 100% offline deterministic engine...")
                    agentSummary = "Applied deterministic hardware-aware profile (${telemetry.profile})."
                }
            }

            onLog("[5/7] Validating retained adaptation & applying kernel/userspace tweaks...")
            val valRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' adapt validate", 15_000)
            if (!valRes.isSuccess) {
                onLog("WARN: Adaptation failed safety validation — clearing unsafe adaptation to protect device.")
                RootShell.exec("'${EngineInstaller.CLI_BIN}' adapt reset", 10_000)
            }

            val applyRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' apply --enforce", 40_000)
            onLog(applyRes.stdout.trim())
            val setRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' settings apply", 20_000)
            onLog(setRes.stdout.trim())

            if (applyDebloat) {
                val keepFlag = if (keepGoogleApps) "--keep-google" else ""
                val debRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' debloat $keepFlag", 45_000)
                onLog(debRes.stdout.trim())
            }

            onLog("[6/7] Running storage TRIM (fast optimize)...")
            RootShell.exec("'${EngineInstaller.CLI_BIN}' optimize --skip-compile", 45_000)

            onLog("[7/7] Capturing AFTER diagnostic & benchmark comparison...")
            val afterRes = RootShell.exec("'${EngineInstaller.CLI_BIN}' bench after $fastFlag", 60_000)
            if (!afterRes.isSuccess) {
                return Result.failure(RuntimeException("After benchmark failed: ${afterRes.stderr}"))
            }
            val afterSnap = DiagnosticsParser.parseBenchSnapshot(afterRes.stdout)
            val comparison = DiagnosticsParser.compare(beforeSnap, afterSnap)

            RootShell.writeFileAsRoot(
                "${EngineInstaller.STATE_DIR}/bench/latest_report.md",
                comparison.markdownReport + "\n\n## Agent Summary\n\n$agentSummary\n"
            )

            // Re-read telemetry to reflect updated adaptation flag
            val postDet = RootShell.exec("'${EngineInstaller.CLI_BIN}' detect --json", 20_000)
            val updatedTelemetry = runCatching { DiagnosticsParser.parseTelemetry(postDet.stdout) }.getOrDefault(telemetry)

            onLog("Optimization complete! MemAvailable: ${beforeSnap.memAvailableKb / 1024} MB -> ${afterSnap.memAvailableKb / 1024} MB | Applied OK=${afterSnap.appliedOk}, Fail=${afterSnap.appliedFail}")

            Result.success(
                OptimizationRunResult(
                    telemetry = updatedTelemetry,
                    before = beforeSnap,
                    after = afterSnap,
                    comparison = comparison,
                    agentSummary = agentSummary,
                    adapted = updatedTelemetry.adapted
                )
            )
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    /**
     * Closed feedback loop for Safe Schema `agy --json-schema` mode:
     *   Turn 1: Feed sysopt JSON + before bench + plan -> agy returns structured AdaptationPayload
     *   Apply & verify programmatically -> if any write failed or drifted, feed exact error/drift
     *   back to Turn 2 (`agy --conversation <id>`) so agy adapts & retains a clean device profile!
     */
    private suspend fun runAgySchemaFeedbackLoop(
        telemetry: DeviceTelemetry,
        beforeSnap: BenchSnapshot,
        deterministicPlan: String,
        goal: String,
        apiKey: String?,
        modelSlug: String?,
        activeProcessRef: AtomicReference<Process?>,
        onLog: (String) -> Unit,
        onEvent: (AgentEvent) -> Unit
    ): String {
        val turn1Prompt = """
Analyze this rooted Android device and produce the optimal DroidTune adaptation JSON.
Goal: $goal

Device Telemetry (sysopt JSON):
${telemetry.rawJson}

Before Benchmark:
${beforeSnap.rawJson}

Current Deterministic Plan:
$deterministicPlan

Return JSON matching the required schema. NEVER include thermal, voltage, or /system paths.
        """.trimIndent()

        onLog("[agy-schema] Turn 1: requesting structured adaptation plan...")
        val (res1, payload1) = AgyManager.runSchemaPlanTurn(
            prompt = turn1Prompt,
            apiKey = apiKey,
            modelSlug = modelSlug,
            activeProcessRef = activeProcessRef
        )
        onEvent(res1)

        if (payload1 == null) {
            onLog("[agy-schema] Turn 1 did not yield a valid schema payload: ${res1.error}")
            return res1.error ?: res1.response
        }

        val saveErr1 = validateAndPersistAdaptation(payload1, onLog)
        val applyOut1 = RootShell.exec("'${EngineInstaller.CLI_BIN}' apply && '${EngineInstaller.CLI_BIN}' verify", 40_000)

        val needsAdaptationRetry = saveErr1 != null ||
            applyOut1.stdout.contains("FAIL") ||
            applyOut1.stdout.contains("DRIFT")

        if (!needsAdaptationRetry || res1.conversationId.isBlank()) {
            return payload1.rationale
        }

        onLog("[agy-schema] Detected issue/drift on device — feeding back to agy Turn 2 to adapt...")
        val turn2Prompt = """
Problems arose when applying your previous adaptation on this device:
Validation error: ${saveErr1 ?: "none"}
Live apply & verify output:
${applyOut1.stdout.take(3500)}

Adapt config_overrides and hook_script to eliminate every failure/drift while achieving the goal.
        """.trimIndent()

        val (res2, payload2) = AgyManager.runSchemaPlanTurn(
            prompt = turn2Prompt,
            apiKey = apiKey,
            modelSlug = modelSlug,
            continueConversationId = res1.conversationId,
            activeProcessRef = activeProcessRef
        )
        onEvent(res2)

        if (payload2 != null) {
            validateAndPersistAdaptation(payload2, onLog)
            return payload2.rationale
        }
        return payload1.rationale
    }

    suspend fun validateAndPersistAdaptation(
        payload: AdaptationPayload,
        onLog: (String) -> Unit
    ): String? {
        val v = AdaptationSafetyValidator.validate(payload)
        if (!v.ok) {
            val msg = "Safety validator rejected adaptation: ${v.errors.joinToString("; ")}"
            onLog("BLOCKED: $msg")
            return msg
        }

        if (payload.configOverrides.isNotEmpty()) {
            val conf = AdaptationSafetyValidator.renderAdaptationConf(
                payload.configOverrides,
                payload.rationale
            )
            RootShell.writeFileAsRoot("${EngineInstaller.STATE_DIR}/device_adaptation.conf", conf)
            onLog("Retained ${payload.configOverrides.size} config override(s) in device_adaptation.conf")
        }
        if (payload.hookScript.isNotBlank()) {
            val header = "#!/system/bin/sh\n# DroidTune retained device adaptation hook\n"
            val script = if (payload.hookScript.startsWith("#!")) payload.hookScript else header + payload.hookScript + "\n"
            RootShell.writeFileAsRoot("${EngineInstaller.STATE_DIR}/device_hook.sh", script, "0755")
            onLog("Retained custom device_hook.sh")
        }
        if (payload.extraDebloat.isNotEmpty()) {
            RootShell.writeFileAsRoot(
                "${EngineInstaller.STATE_DIR}/device_debloat.txt",
                payload.extraDebloat.joinToString("\n") + "\n"
            )
        }
        if (payload.extraProtect.isNotEmpty()) {
            RootShell.writeFileAsRoot(
                "${EngineInstaller.STATE_DIR}/device_protect.txt",
                payload.extraProtect.joinToString("\n") + "\n"
            )
        }
        if (payload.rationale.isNotBlank()) {
            RootShell.writeFileAsRoot(
                "${EngineInstaller.STATE_DIR}/adaptation_notes.md",
                "# Retained Device Adaptation Notes\n\n${payload.rationale}\n"
            )
        }
        return null
    }

    private class DeviceRootToolExecutor(
        private val onLog: (String) -> Unit
    ) : GeminiAgent.ToolExecutor {

        override suspend fun execute(name: String, args: JSONObject): String {
            return when (name) {
                "droidtune_audit" -> {
                    RootShell.exec("'${EngineInstaller.CLI_BIN}' audit", 25_000).stdout.take(7000)
                }

                "droidtune_plan" -> {
                    RootShell.exec("'${EngineInstaller.CLI_BIN}' plan", 20_000).stdout.take(6000)
                }

                "read_sysfs" -> {
                    val p = args.optString("path", "").trim()
                    if (!p.startsWith("/proc/") && !p.startsWith("/sys/")) {
                        return "DENIED: read_sysfs only allows /proc/* or /sys/* paths."
                    }
                    val safeP = p.replace("'", "")
                    val r = RootShell.exec(
                        "if [ -d '$safeP' ]; then ls -la '$safeP' | head -n 40; elif [ -r '$safeP' ]; then head -c 4096 '$safeP'; else echo '(not found or unreadable)'; fi",
                        10_000
                    )
                    r.stdout.ifBlank { r.stderr }
                }

                "list_packages" -> {
                    val f = args.optString("filter", "").trim().replace("'", "")
                    val cmd = if (f.isBlank()) {
                        "pm list packages -e | sed 's/^package://' | sort | head -n 120"
                    } else {
                        "pm list packages -e | sed 's/^package://' | grep -i '$f' | sort | head -n 100"
                    }
                    RootShell.exec(cmd, 15_000).stdout
                }

                "write_adaptation" -> {
                    val cfgJson = args.optString("config_overrides_json", "{}")
                    val cfgObj = runCatching { JSONObject(cfgJson) }.getOrDefault(JSONObject())
                    val overrides = linkedMapOf<String, String>()
                    val keys = cfgObj.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        overrides[k] = cfgObj.opt(k)?.toString() ?: ""
                    }
                    val payload = AdaptationPayload(
                        configOverrides = overrides,
                        hookScript = args.optString("hook_script", ""),
                        extraDebloat = args.optString("extra_debloat_csv", "")
                            .split(",").map { it.trim() }.filter { it.isNotEmpty() },
                        extraProtect = args.optString("extra_protect_csv", "")
                            .split(",").map { it.trim() }.filter { it.isNotEmpty() },
                        rationale = args.optString("rationale", "")
                    )
                    val err = validateAndPersistAdaptation(payload, onLog)
                    if (err != null) {
                        "REJECTED: $err"
                    } else {
                        val shCheck = RootShell.exec("'${EngineInstaller.CLI_BIN}' adapt validate", 10_000)
                        if (shCheck.isSuccess) "SAVED AND VALIDATED" else "SHELL VALIDATION FAILED: ${shCheck.stdout} ${shCheck.stderr}"
                    }
                }

                "apply_and_verify" -> {
                    val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' apply --enforce && '${EngineInstaller.CLI_BIN}' verify", 35_000)
                    (r.stdout + "\n" + r.stderr).take(6000)
                }

                "restore_baseline" -> {
                    RootShell.exec("'${EngineInstaller.CLI_BIN}' restore-kernel", 20_000).stdout
                }

                else -> "Unknown tool: $name"
            }
        }
    }
}
