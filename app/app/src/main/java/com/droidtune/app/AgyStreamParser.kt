package com.droidtune.app

import org.json.JSONObject

/**
 * Parses NDJSON events emitted by `agy --output-format stream-json` and
 * single JSON envelopes emitted by `agy --output-format json --json-schema ...`.
 * Pure Kotlin (JVM-testable with zero Android dependencies).
 */
object AgyStreamParser {

    fun parseStreamLine(line: String): AgentEvent? {
        val trimmed = line.trim()
        if (!trimmed.startsWith("{")) return null
        val obj = try {
            JSONObject(trimmed)
        } catch (_: Exception) {
            return null
        }

        return when (obj.optString("event")) {
            "init" -> {
                val init = obj.optJSONObject("init") ?: JSONObject()
                val tools = mutableListOf<String>()
                val arr = init.optJSONArray("tools")
                if (arr != null) {
                    for (i in 0 until arr.length()) tools.add(arr.optString(i))
                }
                AgentEvent.Init(
                    conversationId = obj.optString("conversation_id", ""),
                    model = init.optString("model", "default"),
                    tools = tools
                )
            }

            "step_update" -> {
                val su = obj.optJSONObject("step_update") ?: return null
                val stepType = su.optString("step_type", "")
                val state = su.optString("state", "")
                when (stepType) {
                    "agent_response" -> {
                        val delta = su.optString("text_delta", "")
                        if (delta.isNotEmpty()) AgentEvent.TextDelta(delta) else null
                    }
                    "tool" -> {
                        val tInfo = su.optJSONObject("tool_info") ?: JSONObject()
                        val tName = su.optString("tool_name", tInfo.optString("name", "tool"))
                        val params = tInfo.optJSONObject("parameters")
                        val cmdSummary = params?.optString("CommandLine", "")
                            ?.ifBlank { params.optString("TargetFile", "") }
                            ?.ifBlank { params.optString("AbsolutePath", "") }
                            ?: ""
                        val output = tInfo.optString("output", "")
                        val err = tInfo.optJSONObject("error")?.optString("message", "") ?: ""
                        val summary = buildString {
                            append(cmdSummary.ifBlank { tName })
                            if (err.isNotBlank()) append(" [ERROR: $err]")
                        }
                        AgentEvent.ToolStep(
                            toolName = tName,
                            state = state,
                            summary = summary,
                            output = output
                        )
                    }
                    else -> null
                }
            }

            "result" -> {
                val res = obj.optJSONObject("result") ?: JSONObject()
                parseResultObject(res)
            }

            else -> {
                // Single-shot `--output-format json` envelope (no outer "event" key)
                if (obj.has("status") && (obj.has("response") || obj.has("error"))) {
                    parseResultObject(obj)
                } else {
                    null
                }
            }
        }
    }

    fun parseResultObject(res: JSONObject): AgentEvent.Finished {
        val structured = res.optJSONObject("structured_output")?.toString()
        return AgentEvent.Finished(
            conversationId = res.optString("conversation_id", ""),
            status = res.optString("status", "UNKNOWN"),
            response = res.optString("response", ""),
            structuredOutputJson = structured,
            error = res.optString("error", "").ifBlank { null },
            durationSeconds = res.optDouble("duration_seconds", 0.0)
        )
    }

    fun parseAdaptationPayload(jsonText: String): AdaptationPayload {
        val o = JSONObject(DiagnosticsParser.extractJsonObject(jsonText))
        val overrides = linkedMapOf<String, String>()
        val cfgObj = o.optJSONObject("config_overrides")
        if (cfgObj != null) {
            val keys = cfgObj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val v = cfgObj.opt(k)?.toString()?.trim() ?: continue
                if (v.isNotEmpty() && v != "null") overrides[k] = v
            }
        }

        val extraDebloat = mutableListOf<String>()
        val debArr = o.optJSONArray("extra_debloat")
        if (debArr != null) {
            for (i in 0 until debArr.length()) {
                val p = debArr.optString(i).trim()
                if (p.isNotEmpty()) extraDebloat.add(p)
            }
        }

        val extraProtect = mutableListOf<String>()
        val protArr = o.optJSONArray("extra_protect")
        if (protArr != null) {
            for (i in 0 until protArr.length()) {
                val p = protArr.optString(i).trim()
                if (p.isNotEmpty()) extraProtect.add(p)
            }
        }

        return AdaptationPayload(
            configOverrides = overrides,
            hookScript = o.optString("hook_script", "").trim(),
            extraDebloat = extraDebloat,
            extraProtect = extraProtect,
            rationale = o.optString("rationale", "").trim()
        )
    }
}
