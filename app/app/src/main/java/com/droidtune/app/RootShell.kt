package com.droidtune.app

import android.os.Build
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

data class ShellResult(
    val exitCode: Int,
    val stdout: String,
    val stderr: String
) {
    val isSuccess: Boolean get() = exitCode == 0
}

/**
 * Reliable root command runner supporting Magisk, KernelSU, and APatch across Android 5.0-16 (API 21-36).
 * Uses API-21-safe process timeout/destroy helpers and base64-encoded file writes so arbitrary
 * shell/JSON payloads never suffer quoting corruption.
 */
object RootShell {

    private var cachedSuBinary: String? = null

    internal fun resolveSu(): String {
        cachedSuBinary?.let { return it }
        val candidates = listOf(
            "/system/bin/su",
            "/system/xbin/su",
            "/sbin/su",
            "/debug_ramdisk/su",
            "/data/adb/ksu/bin/su",
            "/data/adb/ap/bin/su",
            "su"
        )
        for (c in candidates) {
            if (c == "su" || java.io.File(c).canExecute()) {
                cachedSuBinary = c
                return c
            }
        }
        return "su"
    }

    /** API 21+ safe replacement for Process.destroyForcibly() (which requires API 26). */
    fun destroyCompat(proc: Process?) {
        if (proc == null) return
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                proc.destroyForcibly()
            } else {
                proc.destroy()
            }
        }
    }

    /** API 21+ safe replacement for Process.waitFor(long, TimeUnit) (which requires API 26). */
    fun waitForCompat(proc: Process, timeoutMs: Long): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return proc.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
        }
        val finished = AtomicBoolean(false)
        val waiter = Thread {
            try {
                proc.waitFor()
                finished.set(true)
            } catch (_: InterruptedException) {
                // Timed out
            }
        }
        waiter.isDaemon = true
        waiter.start()
        waiter.join(timeoutMs)
        if (!finished.get()) {
            waiter.interrupt()
            return false
        }
        return true
    }

    suspend fun isRootAvailable(): Boolean = withContext(Dispatchers.IO) {
        val r = exec("id -u", timeoutMs = 8_000)
        r.isSuccess && r.stdout.trim() == "0"
    }

    suspend fun exec(command: String, timeoutMs: Long = 60_000): ShellResult =
        withContext(Dispatchers.IO) {
            val su = resolveSu()
            val proc = try {
                ProcessBuilder(su).start()
            } catch (e: Exception) {
                return@withContext ShellResult(-1, "", "Failed to launch su: ${e.message}")
            }

            try {
                proc.outputStream.bufferedWriter().use { w ->
                    w.write(command)
                    w.write("\nexit\n")
                    w.flush()
                }

                val outBuf = StringBuilder()
                val errBuf = StringBuilder()

                val outThread = Thread {
                    BufferedReader(InputStreamReader(proc.inputStream)).use { br ->
                        var line: String?
                        while (br.readLine().also { line = it } != null) {
                            outBuf.append(line).append('\n')
                        }
                    }
                }
                val errThread = Thread {
                    BufferedReader(InputStreamReader(proc.errorStream)).use { br ->
                        var line: String?
                        while (br.readLine().also { line = it } != null) {
                            errBuf.append(line).append('\n')
                        }
                    }
                }
                outThread.start()
                errThread.start()

                val finished = waitForCompat(proc, timeoutMs)
                if (!finished) {
                    destroyCompat(proc)
                    return@withContext ShellResult(
                        124,
                        outBuf.toString(),
                        errBuf.append("\n[Command timed out after ${timeoutMs / 1000}s]").toString()
                    )
                }
                outThread.join(2_000)
                errThread.join(2_000)
                ShellResult(proc.exitValue(), outBuf.toString(), errBuf.toString())
            } catch (e: Exception) {
                destroyCompat(proc)
                ShellResult(-1, "", "Root exec error: ${e.message}")
            }
        }

    /**
     * Streams stdout and stderr line-by-line in real time (used for `agy --output-format stream-json`).
     * Passing a non-null [activeProcessRef] lets the UI cancel a running agent turn cleanly.
     */
    suspend fun execStreaming(
        command: String,
        activeProcessRef: AtomicReference<Process?>? = null,
        onStdoutLine: (String) -> Unit,
        onStderrLine: (String) -> Unit = {}
    ): Int = withContext(Dispatchers.IO) {
        val su = resolveSu()
        val proc = try {
            ProcessBuilder(su).start()
        } catch (e: Exception) {
            onStderrLine("Failed to start root shell: ${e.message}")
            return@withContext -1
        }
        activeProcessRef?.set(proc)
        try {
            proc.outputStream.bufferedWriter().use { w ->
                w.write(command)
                w.write("\nexit\n")
                w.flush()
            }

            val errThread = Thread {
                BufferedReader(InputStreamReader(proc.errorStream)).use { br ->
                    var line: String?
                    while (br.readLine().also { line = it } != null) {
                        onStderrLine(line!!)
                    }
                }
            }
            errThread.start()

            BufferedReader(InputStreamReader(proc.inputStream)).use { br ->
                var line: String?
                while (br.readLine().also { line = it } != null) {
                    onStdoutLine(line!!)
                }
            }
            val rc = proc.waitFor()
            errThread.join(2_000)
            rc
        } catch (e: Exception) {
            onStderrLine("Stream interrupted: ${e.message}")
            destroyCompat(proc)
            -1
        } finally {
            activeProcessRef?.compareAndSet(proc, null)
        }
    }

    suspend fun writeFileAsRoot(
        destPath: String,
        content: String,
        mode: String = "0644"
    ): ShellResult {
        val b64 = Base64.encodeToString(content.toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
        val parent = destPath.substringBeforeLast('/', "/data/adb/droidtune")
        val cmd = """
            mkdir -p '$parent'
            if command -v base64 >/dev/null 2>&1; then
              printf '%s' '$b64' | base64 -d > '$destPath.tmp'
            elif [ -x /data/adb/magisk/busybox ]; then
              printf '%s' '$b64' | /data/adb/magisk/busybox base64 -d > '$destPath.tmp'
            elif [ -x /data/adb/ksu/bin/busybox ]; then
              printf '%s' '$b64' | /data/adb/ksu/bin/busybox base64 -d > '$destPath.tmp'
            elif [ -x /data/adb/ap/bin/busybox ]; then
              printf '%s' '$b64' | /data/adb/ap/bin/busybox base64 -d > '$destPath.tmp'
            else
              exit 2
            fi
            mv '$destPath.tmp' '$destPath'
            chmod $mode '$destPath'
        """.trimIndent()
        return exec(cmd, timeoutMs = 20_000)
    }

    suspend fun readFileAsRoot(path: String): String? {
        val r = exec("if [ -r '$path' ]; then cat '$path'; else exit 1; fi", timeoutMs = 10_000)
        return if (r.isSuccess) r.stdout else null
    }
}
