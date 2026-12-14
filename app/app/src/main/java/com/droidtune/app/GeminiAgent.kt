package com.droidtune.app

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL

/**
 * Lightweight built-in Gemini Function-Calling Agent (<15 MB RAM, pure Kotlin).
 * Runs natively on ANY Android 5.0+ (API 21+) device — including 32-bit ARM and
 * 1 GB RAM tablets where the 259 MB `agy` arm64 binary cannot run.
 *
 * Implements the exact same adaptive closed loop:
 *   inspect device -> evaluate deterministic plan -> apply & detect failures/drift
 *   -> adapt & retain device_adaptation.conf / device_hook.sh -> verify!
 */
class GeminiAgent(
    private val apiKey: String,
    private val model: String = DEFAULT_MODEL,
    private val toolExecutor: ToolExecutor,
    private val postJson: suspend (url: String, body: String) -> String = ::defaultPostJson
) {

    interface ToolExecutor {
        suspend fun execute(name: String, args: JSONObject): String
    }

    companion object {
        const val DEFAULT_MODEL = "gemini-2.5-flash"

        private suspend fun defaultPostJson(urlStr: String, body: String): String =
            withContext(Dispatchers.IO) {
                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 20_000
                    readTimeout = 90_000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                }
                try {
                    OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(body) }
                    val stream = if (conn.responseCode in 200..299) conn.inputStream else conn.errorStream
                    val resp = stream?.bufferedReader()?.use { it.readText() } ?: ""
                    if (conn.responseCode !in 200..299) {
                        throw RuntimeException("Gemini API HTTP ${conn.responseCode}: ${resp.take(400)}")
                    }
                    resp
                } finally {
                    conn.disconnect()
                }
            }

        fun buildToolDeclarations(): JSONArray {
            fun decl(name: String, desc: String, props: Map<String, Pair<String, String>>, required: List<String> = emptyList()): JSONObject {
                val pObj = JSONObject()
                for ((k, v) in props) {
                    pObj.put(k, JSONObject().put("type", v.first).put("description", v.second))
                }
                val schema = JSONObject()
                    .put("type", "OBJECT")
                    .put("properties", pObj)
                if (required.isNotEmpty()) schema.put("required", JSONArray(required))
                return JSONObject()
                    .put("name", name)
                    .put("description", desc)
                    .put("parameters", schema)
            }

            return JSONArray().put(
                JSONObject().put(
                    "functionDeclarations",
                    JSONArray()
                        .put(decl("droidtune_audit", "Run full programmatic sysopt hardware/kernel/ROM audit.", emptyMap()))
                        .put(decl("droidtune_plan", "Preview deterministic engine plan without writing anything.", emptyMap()))
                        .put(
                            decl(
                                "read_sysfs",
                                "Read-only inspect a single /proc or /sys file path (e.g. /sys/devices/system/cpu/cpufreq/policy0/schedutil/freqvar_boost).",
                                mapOf("path" to ("STRING" to "Absolute path under /proc or /sys")),
                                listOf("path")
                            )
                        )
                        .put(
                            decl(
                                "list_packages",
                                "List enabled third-party/OEM packages matching an optional substring filter.",
                                mapOf("filter" to ("STRING" to "Optional case-insensitive filter (empty for summary)"))
                            )
                        )
                        .put(
                            decl(
                                "write_adaptation",
                                "Validate and persistently save a device-specific adaptation to /data/adb/droidtune/device_adaptation.conf and optional device_hook.sh (using want CATEGORY PATH VALUE REASON). Always retains adaptation across reboots.",
                                mapOf(
                                    "config_overrides_json" to ("STRING" to "JSON object of DroidTune config KEY->VALUE overrides"),
                                    "hook_script" to ("STRING" to "Optional POSIX sh snippet using want() calls; NEVER touch thermal/voltage/system paths"),
                                    "extra_debloat_csv" to ("STRING" to "Optional comma-separated verified bloat package names"),
                                    "extra_protect_csv" to ("STRING" to "Optional comma-separated package names to protect"),
                                    "rationale" to ("STRING" to "Short explanation of why this adaptation is retained for this device")
                                ),
                                listOf("config_overrides_json", "rationale")
                            )
                        )
                        .put(
                            decl(
                                "apply_and_verify",
                                "Run droidtune apply + enforce + verify and return exact node statuses (ok, same, drift, fail).",
                                emptyMap()
                            )
                        )
                        .put(
                            decl(
                                "restore_baseline",
                                "Immediately restore this boot's original kernel values if a tweak caused regression.",
                                emptyMap()
                            )
                        )
                )
            )
        }
    }

    suspend fun runOptimization(
        telemetry: DeviceTelemetry,
        beforeBench: BenchSnapshot,
        deterministicPlan: String,
        goal: String,
        maxTurns: Int = 10,
        onEvent: (AgentEvent) -> Unit
    ): AgentEvent.Finished {
        val systemInstruction = """
You are DroidTune's Autonomous Android Optimization Agent running directly on a rooted Android device.
Goal: $goal

Hard Safety Invariants (NEVER violate):
1. NEVER write to thermal zones, thermal limits, voltage/OC tables, or /system /vendor partitions.
2. NEVER fight Power HAL owned nodes listed in power_hal.owned_paths.
3. NEVER disable launchers, keyboards, WebView, telephony/SMS, or root managers.
4. Always persist device-specific adjustments via `write_adaptation` so future boots retain them without AI calls.

Recommended workflow:
1. Review the provided sysopt telemetry, before-benchmark, and deterministic plan.
2. Optionally inspect interesting device-specific sysfs nodes via `read_sysfs` (e.g. Exynos/QTI/MTK quirks) or call `apply_and_verify` to observe how the baseline behaves.
3. If any node failed, drifted, or a device-specific optimization will measurably help this hardware/ROM, call `write_adaptation` and then `apply_and_verify` again to verify zero failures and zero drift.
4. Finish with a concise summary of findings, retained adaptations, and verification status.
        """.trimIndent()

        val initialPrompt = """
## Programmatic Device Telemetry (sysopt JSON)
${telemetry.rawJson}

## Before Benchmark Snapshot
${beforeBench.rawJson}

## Current Deterministic Plan
$deterministicPlan

Optimize this device according to the goal and verify everything sticks cleanly.
        """.trimIndent()

        val contents = JSONArray().put(
            JSONObject()
                .put("role", "user")
                .put("parts", JSONArray().put(JSONObject().put("text", initialPrompt)))
        )

        val url = "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$apiKey"
        onEvent(AgentEvent.Init("gemini-local", model, listOf("droidtune_audit", "droidtune_plan", "read_sysfs", "list_packages", "write_adaptation", "apply_and_verify", "restore_baseline")))

        val startMs = System.currentTimeMillis()
        var lastText = ""

        for (turn in 1..maxTurns) {
            val req = JSONObject()
                .put("systemInstruction", JSONObject().put("parts", JSONArray().put(JSONObject().put("text", systemInstruction))))
                .put("contents", contents)
                .put("tools", buildToolDeclarations())
                .put("generationConfig", JSONObject().put("temperature", 0.2))

            val respText = try {
                postJson(url, req.toString())
            } catch (e: Exception) {
                val fail = AgentEvent.Finished("gemini-local", "ERROR", lastText, null, e.message, (System.currentTimeMillis() - startMs) / 1000.0)
                onEvent(fail)
                return fail
            }

            val respObj = JSONObject(respText)
            val candidates = respObj.optJSONArray("candidates")
            val content = candidates?.optJSONObject(0)?.optJSONObject("content")
            if (content == null) {
                val fail = AgentEvent.Finished("gemini-local", "ERROR", lastText, null, "Empty Gemini response: ${respText.take(300)}")
                onEvent(fail)
                return fail
            }
            contents.put(content)

            val parts = content.optJSONArray("parts") ?: JSONArray()
            val functionCalls = mutableListOf<Pair<String, JSONObject>>()
            for (i in 0 until parts.length()) {
                val p = parts.optJSONObject(i) ?: continue
                val txt = p.optString("text", "")
                if (txt.isNotBlank()) {
                    lastText = txt
                    onEvent(AgentEvent.TextDelta(txt + "\n"))
                }
                val fc = p.optJSONObject("functionCall")
                if (fc != null) {
                    val fn = fc.getString("name")
                    val args = fc.optJSONObject("args") ?: JSONObject()
                    functionCalls.add(fn to args)
                }
            }

            if (functionCalls.isEmpty()) {
                val done = AgentEvent.Finished(
                    conversationId = "gemini-local",
                    status = "SUCCESS",
                    response = lastText,
                    durationSeconds = (System.currentTimeMillis() - startMs) / 1000.0
                )
                onEvent(done)
                return done
            }

            val responseParts = JSONArray()
            for ((fn, args) in functionCalls) {
                onEvent(AgentEvent.ToolStep(fn, "ACTIVE", args.toString().take(120)))
                val resultStr = try {
                    toolExecutor.execute(fn, args)
                } catch (e: Exception) {
                    "ERROR: ${e.message}"
                }
                onEvent(AgentEvent.ToolStep(fn, "DONE", fn, resultStr.take(400)))
                responseParts.put(
                    JSONObject().put(
                        "functionResponse",
                        JSONObject()
                            .put("name", fn)
                            .put("response", JSONObject().put("result", resultStr.take(8000)))
                    )
                )
            }
            contents.put(JSONObject().put("role", "user").put("parts", responseParts))
        }

        val done = AgentEvent.Finished(
            conversationId = "gemini-local",
            status = "SUCCESS",
            response = lastText.ifBlank { "Reached maximum agent turns ($maxTurns)." },
            durationSeconds = (System.currentTimeMillis() - startMs) / 1000.0
        )
        onEvent(done)
        return done
    }
}
