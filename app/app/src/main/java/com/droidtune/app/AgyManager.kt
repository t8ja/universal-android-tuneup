package com.droidtune.app

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.GZIPInputStream

data class AgyStatus(
    val installed: Boolean,
    val binaryPath: String?,
    val version: String?,
    val authReady: Boolean,
    val authDescription: String
)

/**
 * Interactive session handle for `agy login --no-browser` so the APK can
 * open Google's OAuth URL in Android's browser and submit the pasted auth code.
 */
class AgyLoginSession(
    private val process: Process,
    private val writer: BufferedWriter
) {
    fun submitAuthCode(code: String) {
        writer.write(code.trim())
        writer.newLine()
        writer.flush()
    }

    fun cancel() {
        RootShell.destroyCompat(process)
    }
}

/**
 * Wraps the official Google Antigravity CLI (`agy`) native Android Bionic arm64 binary:
 *   - Downloads & verifies SHA-512 against Google's official `android_arm64.json` manifest
 *   - Extracts the binary in pure Java/Kotlin (no toybox tar -z dependency)
 *   - Manages authentication (Google OAuth via `agy login --no-browser` OR `GEMINI_API_KEY`)
 *   - Stages `/data/adb/droidtune/workspace/` with programmatic sysopt telemetry & goal
 *   - Runs `agy` headlessly in either full agentic (`--output-format stream-json`) or
 *     read-only structured schema (`--output-format json --json-schema`) mode!
 */
object AgyManager {

    const val MANIFEST_URL =
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/android_arm64.json"
    const val AGY_BIN_PATH = "/data/adb/droidtune/bin/agy"
    const val AGY_HOME = "/data/adb/droidtune/agy_home"
    const val WORKSPACE_DIR = "/data/adb/droidtune/workspace"
    const val SCHEMA_PATH = "$WORKSPACE_DIR/adaptation_schema.json"

    val ADAPTATION_JSON_SCHEMA: String = """
{
  "type": "object",
  "properties": {
    "rationale": {
      "type": "string",
      "description": "Concise technical explanation of device-specific findings, any errors resolved, and why these settings were chosen."
    },
    "config_overrides": {
      "type": "object",
      "description": "Key-value overrides for /data/adb/droidtune/device_adaptation.conf (only valid DroidTune keys like PROFILE, SWAPPINESS, DIRTY_BG_RATIO, DIRTY_RATIO, ZRAM_ALGO, ZRAM_SIZE_MB, TUNE_CPU, TUNE_IO, READ_AHEAD_KB, ANIM_SCALE, LOGD_SIZE, LOW_RAM, MINFREE).",
      "additionalProperties": { "type": "string" }
    },
    "hook_script": {
      "type": "string",
      "description": "Optional POSIX sh snippet for /data/adb/droidtune/device_hook.sh using want CATEGORY PATH VALUE REASON calls for device-specific kernel nodes (e.g. Exynos freqvar_* or ROM quirks). Leave empty if no custom sysfs nodes are needed. NEVER write to thermal, voltage, or /system paths."
    },
    "extra_debloat": {
      "type": "array",
      "items": { "type": "string" },
      "description": "Optional verified non-essential OEM/telemetry package names installed on this device."
    },
    "extra_protect": {
      "type": "array",
      "items": { "type": "string" },
      "description": "Package names that must be protected from debloat on this device."
    }
  },
  "required": ["rationale", "config_overrides", "hook_script", "extra_debloat", "extra_protect"]
}
    """.trimIndent()

    suspend fun detectBinary(): String? {
        val candidates = listOf(
            AGY_BIN_PATH,
            "/data/data/com.termux/files/usr/bin/agy",
            "/data/local/tmp/agy"
        )
        for (c in candidates) {
            val r = RootShell.exec("[ -x '$c' ] && echo ok", 5_000)
            if (r.isSuccess && r.stdout.trim() == "ok") return c
        }
        return null
    }

    fun buildEnvExport(apiKey: String? = null): String {
        val safeKey = (apiKey ?: "").replace("'", "")
        val keyExport = if (safeKey.isNotBlank()) "export GEMINI_API_KEY='$safeKey'\n" else ""
        return """
            mkdir -p '$AGY_HOME' '$AGY_HOME/.gemini/antigravity-cli' '${EngineInstaller.STATE_DIR}/tmp' '$WORKSPACE_DIR'
            export HOME='$AGY_HOME'
            export XDG_CONFIG_HOME='$AGY_HOME/.config'
            export XDG_CACHE_HOME='$AGY_HOME/.cache'
            export TMPDIR='${EngineInstaller.STATE_DIR}/tmp'
            export AGY_CLI_DISABLE_AUTO_UPDATE=true
            if [ -x /data/data/com.termux/files/usr/bin/bash ]; then
              export SHELL=/data/data/com.termux/files/usr/bin/bash
            else
              export SHELL=/system/bin/sh
            fi
            export PATH='${EngineInstaller.BIN_DIR}:/data/adb/magisk:/data/adb/ksu/bin:/data/adb/ap/bin:/system/bin:/vendor/bin'
            if [ -d /apex/com.android.conscrypt/cacerts ]; then
              export SSL_CERT_DIR=/apex/com.android.conscrypt/cacerts
            else
              export SSL_CERT_DIR=/system/etc/security/cacerts
            fi
            $keyExport
        """.trimIndent()
    }

    suspend fun getStatus(apiKey: String?): AgyStatus {
        val bin = detectBinary()
        if (bin == null) {
            return AgyStatus(
                installed = false,
                binaryPath = null,
                version = null,
                authReady = !apiKey.isNullOrBlank(),
                authDescription = "Not installed (tap Download agy for arm64 Android 7+)"
            )
        }
        val env = buildEnvExport(apiKey)
        val verRes = RootShell.exec("$env\n'$bin' --version 2>/dev/null | head -n 1", 15_000)
        val ver = verRes.stdout.trim().ifBlank { "installed" }

        if (!apiKey.isNullOrBlank()) {
            return AgyStatus(true, bin, ver, true, "Authenticated via Gemini API Key")
        }

        val authRes = RootShell.exec("$env\n'$bin' login --status 2>&1", 15_000)
        val authOk = authRes.isSuccess
        val desc = if (authOk) {
            authRes.stdout.trim().ifBlank { "Signed in to Google Antigravity" }
        } else {
            "Not signed in (sign in with Google or set Gemini API Key)"
        }
        return AgyStatus(true, bin, ver, authOk, desc)
    }

    /**
     * Downloads the official Google Antigravity `android_arm64` CLI tarball,
     * verifies its SHA-512 checksum, extracts the `antigravity` ELF binary in pure Kotlin,
     * and installs it to `/data/adb/droidtune/bin/agy`.
     */
    suspend fun downloadAndInstall(
        context: Context,
        onProgress: (String) -> Unit
    ): Result<String> = withContext(Dispatchers.IO) {
        try {
            onProgress("Querying official Antigravity android_arm64 manifest...")
            val manifestText = httpGetString(MANIFEST_URL)
            val manifest = JSONObject(manifestText)
            val version = manifest.getString("version")
            val downloadUrl = manifest.getString("url")
            val expectedSha512 = manifest.getString("sha512").lowercase()

            onProgress("Downloading Antigravity CLI v$version (~75 MB)...")
            val tgzFile = File(context.cacheDir, "cli_android_arm64.tar.gz")
            val actualSha512 = downloadWithSha512(downloadUrl, tgzFile) { pct ->
                onProgress("Downloading agy v$version... $pct%")
            }

            if (actualSha512.lowercase() != expectedSha512) {
                tgzFile.delete()
                return@withContext Result.failure(
                    SecurityException("SHA-512 mismatch! Expected $expectedSha512, got $actualSha512")
                )
            }
            onProgress("SHA-512 verified. Extracting antigravity Bionic binary...")

            val extracted = File(context.cacheDir, "agy_extracted")
            extractTarGzEntry(tgzFile, "antigravity", extracted)
            tgzFile.delete()

            onProgress("Installing to $AGY_BIN_PATH with root permissions...")
            val installRes = RootShell.exec(
                """
                mkdir -p '${EngineInstaller.BIN_DIR}'
                cp '${extracted.absolutePath}' '$AGY_BIN_PATH.tmp'
                chown 0:0 '$AGY_BIN_PATH.tmp' 2>/dev/null || true
                chmod 0755 '$AGY_BIN_PATH.tmp'
                mv '$AGY_BIN_PATH.tmp' '$AGY_BIN_PATH'
                """.trimIndent(),
                timeoutMs = 30_000
            )
            extracted.delete()

            if (!installRes.isSuccess) {
                return@withContext Result.failure(
                    RuntimeException("Install failed: ${installRes.stderr}")
                )
            }

            val verRes = RootShell.exec(
                "${buildEnvExport()}\n'$AGY_BIN_PATH' --version 2>&1",
                timeoutMs = 15_000
            )
            onProgress("Installed agy v$version: ${verRes.stdout.trim()}")
            Result.success(version)
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    suspend fun writeAgySettings(useApiKey: Boolean, allowShellTools: Boolean): ShellResult {
        val obj = JSONObject()
        obj.put("enableTerminalSandbox", false)
        obj.put("showTips", false)
        obj.put("showFeedbackSurvey", false)
        obj.put("toolPermission", if (allowShellTools) "always-proceed" else "request-review")
        if (useApiKey) {
            obj.put("modelProvider", "gemini")
        }
        return RootShell.writeFileAsRoot(
            "$AGY_HOME/.gemini/antigravity-cli/settings.json",
            obj.toString(2),
            "0600"
        )
    }

    /**
     * Launches `agy login --no-browser` so the user can sign in with their Google Account
     * on Android without needing a desktop terminal.
     */
    suspend fun startNoBrowserLogin(
        onLine: (String) -> Unit,
        onAuthUrl: (String) -> Unit,
        onComplete: (Boolean, String) -> Unit
    ): AgyLoginSession? = withContext(Dispatchers.IO) {
        val bin = detectBinary() ?: run {
            onComplete(false, "agy binary not installed")
            return@withContext null
        }
        // Clear modelProvider so OAuth login works cleanly
        writeAgySettings(useApiKey = false, allowShellTools = true)

        val proc = try {
            ProcessBuilder(RootShell.resolveSu()).redirectErrorStream(true).start()
        } catch (e: Exception) {
            onComplete(false, "Could not start root shell: ${e.message}")
            return@withContext null
        }

        val writer = BufferedWriter(OutputStreamWriter(proc.outputStream))
        writer.write(buildEnvExport(null))
        writer.write("\nexec '$bin' login --no-browser\n")
        writer.flush()

        val urlRegex = Regex("""https://[^\s"'<>]+""")
        Thread {
            val allOut = StringBuilder()
            var urlDispatched = false
            BufferedReader(InputStreamReader(proc.inputStream)).use { br ->
                var line: String?
                while (br.readLine().also { line = it } != null) {
                    val l = line!!
                    allOut.append(l).append('\n')
                    onLine(l)
                    if (!urlDispatched) {
                        val m = urlRegex.find(l)
                        if (m != null && m.value.contains("accounts.google.com")) {
                            urlDispatched = true
                            onAuthUrl(m.value)
                        }
                    }
                }
            }
            val rc = proc.waitFor()
            onComplete(rc == 0, allOut.toString())
        }.start()

        AgyLoginSession(proc, writer)
    }

    /**
     * Stages the programmatic sysopt telemetry, before-benchmark, deterministic plan,
     * and hard safety contract (`AGENTS.md`) inside `/data/adb/droidtune/workspace/`.
     */
    suspend fun stageWorkspace(
        telemetry: DeviceTelemetry,
        beforeBench: BenchSnapshot,
        deterministicPlan: String,
        goal: String
    ) {
        val agentsMd = """
# DroidTune Device Optimization Agent Contract

You are running directly on a rooted Android device via DroidTune to optimize THIS specific device.

## Goal
$goal

## Workspace Files
- `device_profile.json` — Complete programmatic sysopt-style hardware, SoC, CPU, RAM, ZRAM, LMK, I/O, Power HAL, and ROM telemetry.
- `before_benchmark.json` — Programmatic diagnostic & benchmark baseline captured BEFORE optimization.
- `deterministic_plan.txt` — Dry-run plan proposed by the built-in DroidTune engine.

## Available Device Tooling
`droidtune` is on PATH (`/data/adb/droidtune/bin/droidtune`):
- `droidtune detect [--json]`
- `droidtune audit`
- `droidtune plan`
- `droidtune apply [--enforce]`
- `droidtune verify`
- `droidtune settings apply`
- `droidtune debloat --dry-run` / `droidtune debloat`
- `droidtune optimize --skip-compile`
- `droidtune bench <label> --fast`
- `droidtune adapt validate` / `droidtune adapt show`

## How to Retain Device-Specific Adaptations
Whenever you discover a device-specific optimization opportunity OR a problem (node write rejected, Power HAL conflict, drift on verify, Exynos/Qualcomm/MTK quirk, ROM-specific bloat):
1. Write persistent config overrides to `/data/adb/droidtune/device_adaptation.conf` (strict `KEY='VALUE'` format, only allowed keys).
2. Write optional device-specific sysfs writes to `/data/adb/droidtune/device_hook.sh` using `want CATEGORY PATH VALUE "reason"` so they are automatically baseline-journaled, Power-HAL-checked, drift-enforced, and reversible!
3. Write a concise explanation to `/data/adb/droidtune/adaptation_notes.md`.
4. Always run `droidtune adapt validate`, then `droidtune apply`, then `droidtune verify` to confirm zero failures and zero drift!

## HARD SAFETY RULES (NEVER VIOLATE)
- NEVER write to thermal zones, trip points, or thermal engine limits (`/sys/class/thermal/*`, `msm_thermal`, `/proc/mtktz/*`).
- NEVER touch CPU voltage or overclock tables.
- NEVER remount or modify `/system`, `/vendor`, `/product`, or `/odm` directly.
- NEVER write to paths owned by the Power HAL (`power_hal.owned_paths` in `device_profile.json`).
- NEVER disable active launchers, keyboards (IMEs), WebView, telephony/SMS, root managers, or `com.droidtune.app`.
        """.trimIndent()

        RootShell.writeFileAsRoot("$WORKSPACE_DIR/AGENTS.md", agentsMd)
        RootShell.writeFileAsRoot("$WORKSPACE_DIR/device_profile.json", telemetry.rawJson)
        RootShell.writeFileAsRoot("$WORKSPACE_DIR/before_benchmark.json", beforeBench.rawJson)
        RootShell.writeFileAsRoot("$WORKSPACE_DIR/deterministic_plan.txt", deterministicPlan)
        RootShell.writeFileAsRoot(SCHEMA_PATH, ADAPTATION_JSON_SCHEMA)
    }

    /**
     * Full Agentic `agy` mode: spawns `agy -p ... --output-format stream-json --dangerously-skip-permissions`
     * in `/data/adb/droidtune/workspace/` and streams live reasoning & tool calls back to the APK.
     */
    suspend fun runAgenticOptimization(
        goal: String,
        apiKey: String?,
        modelSlug: String?,
        activeProcessRef: AtomicReference<Process?>,
        onEvent: (AgentEvent) -> Unit
    ): AgentEvent.Finished? {
        val bin = detectBinary() ?: return AgentEvent.Finished("", "ERROR", "", null, "agy binary not found")
        writeAgySettings(useApiKey = !apiKey.isNullOrBlank(), allowShellTools = true)

        val prompt = """
Read AGENTS.md, device_profile.json, before_benchmark.json, and deterministic_plan.txt in the current workspace.
Goal: $goal

Execute this workflow autonomously:
1. Analyze this exact device's hardware, ROM, Power HAL, memory/ZRAM, LMK, I/O, and CPU topology.
2. Run `droidtune apply` and `droidtune verify` to see how the deterministic baseline behaves on this device.
3. Inspect any failures, drift, Power HAL interactions, or missed device-specific opportunities (e.g. Exynos/QTI/MTK quirks, ZRAM, VM, I/O, ROM settings, or verified bloat packages).
4. If any adaptation improves this device or resolves a problem, persist it in `/data/adb/droidtune/device_adaptation.conf` and/or `/data/adb/droidtune/device_hook.sh` (using `want`), document why in `/data/adb/droidtune/adaptation_notes.md`, run `droidtune adapt validate`, and re-run `droidtune apply` + `droidtune verify`.
5. Keep all hard safety rules intact. Conclude with a concise summary of what was applied, adapted, and verified.
        """.trimIndent()

        RootShell.writeFileAsRoot("$WORKSPACE_DIR/.prompt.txt", prompt, "0600")
        val modelFlag = if (!modelSlug.isNullOrBlank()) "--model '${modelSlug.replace("'", "")}'" else ""
        val cmd = """
            ${buildEnvExport(apiKey)}
            cd '$WORKSPACE_DIR'
            PROMPT_TEXT=$(cat '$WORKSPACE_DIR/.prompt.txt')
            '$bin' -p "${'$'}PROMPT_TEXT" \
              --output-format stream-json \
              --dangerously-skip-permissions \
              --print-timeout 15m \
              $modelFlag
        """.trimIndent()

        var terminal: AgentEvent.Finished? = null
        val rc = RootShell.execStreaming(
            command = cmd,
            activeProcessRef = activeProcessRef,
            onStdoutLine = { line ->
                val ev = AgyStreamParser.parseStreamLine(line)
                if (ev != null) {
                    if (ev is AgentEvent.Finished) terminal = ev
                    onEvent(ev)
                } else if (line.isNotBlank()) {
                    onEvent(AgentEvent.Info(line))
                }
            },
            onStderrLine = { errLine ->
                if (errLine.isNotBlank()) onEvent(AgentEvent.Info("[agy] $errLine"))
            }
        )

        if (terminal == null) {
            terminal = AgentEvent.Finished(
                conversationId = "",
                status = if (rc == 0) "SUCCESS" else "ERROR",
                response = "",
                error = if (rc == 0) null else "agy exited with code $rc"
            )
            onEvent(terminal!!)
        }
        return terminal
    }

    /**
     * Safe Schema Plan mode (`--json-schema`): `agy` gets ZERO shell execution.
     * It receives the programmatic sysopt JSON + before benchmark (or a retry error/drift report)
     * and returns a strictly validated AdaptationPayload JSON object.
     */
    suspend fun runSchemaPlanTurn(
        prompt: String,
        apiKey: String?,
        modelSlug: String?,
        continueConversationId: String? = null,
        activeProcessRef: AtomicReference<Process?>
    ): Pair<AgentEvent.Finished, AdaptationPayload?> {
        val bin = detectBinary()
            ?: return AgentEvent.Finished("", "ERROR", "", null, "agy binary not found") to null
        writeAgySettings(useApiKey = !apiKey.isNullOrBlank(), allowShellTools = false)
        RootShell.writeFileAsRoot("$WORKSPACE_DIR/.schema_prompt.txt", prompt, "0600")

        val modelFlag = if (!modelSlug.isNullOrBlank()) "--model '${modelSlug.replace("'", "")}'" else ""
        val resumeFlag = if (!continueConversationId.isNullOrBlank()) {
            "--conversation '${continueConversationId.replace("'", "")}'"
        } else ""

        val cmd = """
            ${buildEnvExport(apiKey)}
            cd '$WORKSPACE_DIR'
            PROMPT_TEXT=$(cat '$WORKSPACE_DIR/.schema_prompt.txt')
            '$bin' -p "${'$'}PROMPT_TEXT" \
              --output-format json \
              --json-schema '$SCHEMA_PATH' \
              --print-timeout 10m \
              $resumeFlag \
              $modelFlag
        """.trimIndent()

        val outBuf = StringBuilder()
        val errBuf = StringBuilder()
        val rc = RootShell.execStreaming(
            command = cmd,
            activeProcessRef = activeProcessRef,
            onStdoutLine = { outBuf.append(it).append('\n') },
            onStderrLine = { errBuf.append(it).append('\n') }
        )

        val rawOut = outBuf.toString().trim()
        val parsed = runCatching {
            val ev = AgyStreamParser.parseStreamLine(rawOut)
            ev as? AgentEvent.Finished
        }.getOrNull()

        if (parsed == null) {
            return AgentEvent.Finished(
                conversationId = continueConversationId ?: "",
                status = "ERROR",
                response = rawOut,
                error = "Failed to parse agy JSON envelope (exit=$rc): ${errBuf.toString().take(400)}"
            ) to null
        }

        val payloadJson = parsed.structuredOutputJson ?: parsed.response
        val adaptation = if (parsed.status == "SUCCESS" && payloadJson.isNotBlank()) {
            runCatching { AgyStreamParser.parseAdaptationPayload(payloadJson) }.getOrNull()
        } else null

        return parsed to adaptation
    }

    // --------------------------------------------------- HTTP & tar.gz helpers ---

    private fun httpGetString(urlStr: String): String {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 30_000
            requestMethod = "GET"
        }
        try {
            if (conn.responseCode !in 200..299) {
                throw RuntimeException("HTTP ${conn.responseCode} fetching $urlStr")
            }
            return conn.inputStream.bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadWithSha512(
        urlStr: String,
        dest: File,
        onPercent: (Int) -> Unit
    ): String {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            connectTimeout = 20_000
            readTimeout = 120_000
            requestMethod = "GET"
        }
        try {
            if (conn.responseCode !in 200..299) {
                throw RuntimeException("HTTP ${conn.responseCode} downloading $urlStr")
            }
            val total = conn.getHeaderField("Content-Length")?.toLongOrNull()
                ?: conn.contentLength.toLong()
            val digest = MessageDigest.getInstance("SHA-512")
            var downloaded = 0L
            var lastPct = -1
            val buf = ByteArray(64 * 1024)

            BufferedInputStream(conn.inputStream).use { inp ->
                FileOutputStream(dest).use { out ->
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        downloaded += n
                        if (total > 0) {
                            val pct = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                            if (pct >= lastPct + 5 || pct == 100) {
                                lastPct = pct
                                onPercent(pct)
                            }
                        }
                    }
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        } finally {
            conn.disconnect()
        }
    }

    /**
     * Pure-JVM POSIX ustar `.tar.gz` single-entry extractor (avoids toybox `tar -z` incompatibility).
     */
    internal fun extractTarGzEntry(tgzFile: File, targetEntryName: String, outFile: File) {
        GZIPInputStream(BufferedInputStream(FileInputStream(tgzFile))).use { gz ->
            val header = ByteArray(512)
            while (true) {
                val read = readFully(gz, header)
                if (read < 512 || header.all { it == 0.toByte() }) break

                val name = extractTarString(header, 0, 100).removePrefix("./")
                val sizeOctal = extractTarString(header, 124, 12).trim()
                val size = if (sizeOctal.isEmpty()) 0L else sizeOctal.toLong(8)

                if (name == targetEntryName || name.endsWith("/$targetEntryName")) {
                    FileOutputStream(outFile).use { out ->
                        var remaining = size
                        val buf = ByteArray(64 * 1024)
                        while (remaining > 0) {
                            val chunk = minOf(remaining, buf.size.toLong()).toInt()
                            val n = gz.read(buf, 0, chunk)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            remaining -= n
                        }
                    }
                    return
                } else {
                    val skipBytes = ((size + 511L) / 512L) * 512L
                    skipFully(gz, skipBytes)
                }
            }
        }
        throw IllegalStateException("Entry '$targetEntryName' not found in ${tgzFile.name}")
    }

    private fun extractTarString(buf: ByteArray, offset: Int, len: Int): String {
        var end = offset
        val limit = offset + len
        while (end < limit && buf[end] != 0.toByte()) end++
        return String(buf, offset, end - offset, Charsets.US_ASCII)
    }

    private fun readFully(inp: java.io.InputStream, buf: ByteArray): Int {
        var total = 0
        while (total < buf.size) {
            val n = inp.read(buf, total, buf.size - total)
            if (n <= 0) break
            total += n
        }
        return total
    }

    private fun skipFully(inp: java.io.InputStream, bytes: Long) {
        var rem = bytes
        val sink = ByteArray(8192)
        while (rem > 0) {
            val n = inp.read(sink, 0, minOf(rem, sink.size.toLong()).toInt())
            if (n <= 0) break
            rem -= n
        }
    }
}
