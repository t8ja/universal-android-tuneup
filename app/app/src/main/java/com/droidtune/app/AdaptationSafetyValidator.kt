package com.droidtune.app

/**
 * Pure-Kotlin hard safety validator enforcing DroidTune's non-negotiable invariants
 * BEFORE any AI-generated adaptation (from agy or Gemini) is written to disk:
 *   1. Never touch thermal limits, voltage/OC tables, or /system /vendor partitions.
 *   2. Reject shell injection / arbitrary command execution in device_adaptation.conf.
 *   3. Reject destructive primitives in device_hook.sh.
 *   4. Reject critical core Android packages from debloat lists.
 */
object AdaptationSafetyValidator {

    val ALLOWED_CONFIG_KEYS: Set<String> = setOf(
        "PROFILE", "DEVICE_PROFILES", "TUNE_VM", "TUNE_ZRAM", "TUNE_LMK",
        "TUNE_IO", "TUNE_CPU", "TUNE_SCHED", "TUNE_NET", "TUNE_PROPS",
        "ENFORCE_DELAY", "BOOT_DELAY", "SWAPPINESS", "VFS_CACHE_PRESSURE",
        "DIRTY_BG_RATIO", "DIRTY_RATIO", "ZRAM_ALGO", "ZRAM_SIZE_MB",
        "MINFREE", "LOW_RAM", "LOGD_SIZE", "IO_SCHED", "READ_AHEAD_KB",
        "ANIM_SCALE", "SCAN_ALWAYS", "MOBILE_DATA_ALWAYS_ON", "FREEZER",
        "DEBLOAT_LISTS", "EXTRA_DEBLOAT", "PROTECT", "APPOPS_BG_IGNORE",
        "UNINSTALL_RESTORE"
    )

    private val FORBIDDEN_VALUE_CHARS = listOf("$(", "`", ";", "|", "&", ">", "<", "\n", "\r")

    private val FORBIDDEN_HOOK_PATTERNS = listOf(
        Regex("""/sys/class/thermal"""),
        Regex("""/sys/devices/virtual/thermal"""),
        Regex("""/proc/mtktz"""),
        Regex("""msm_thermal"""),
        Regex("""UV_mV_table"""),
        Regex("""overclock""", RegexOption.IGNORE_CASE),
        Regex("""voltage""", RegexOption.IGNORE_CASE),
        Regex("""mount\s+.*remount"""),
        Regex("""\bmkfs\b"""),
        Regex("""\bdd\s+.*of=/dev/"""),
        Regex("""\brm\s+-[a-zA-Z]*r[a-zA-Z]*\s+/($|system|vendor|product|data/?$|boot)"""),
        Regex("""\b(flash_image|fastboot|reboot)\b"""),
        Regex("""/dev/block/by-name/"""),
        Regex("""/system/""")
    )

    private val CRITICAL_PACKAGES = setOf(
        "android",
        "com.android.systemui",
        "com.android.settings",
        "com.android.phone",
        "com.android.shell",
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
        "com.android.documentsui",
        "com.google.android.documentsui",
        "com.android.externalstorage",
        "com.android.ext.services",
        "com.android.ext.shared",
        "com.android.webview",
        "com.google.android.webview",
        "com.topjohnwu.magisk",
        "me.weishu.kernelsu",
        "me.bmax.apatch",
        "com.droidtune.app"
    )

    private val CRITICAL_PREFIXES = listOf(
        "com.android.providers.",
        "com.android.server.",
        "com.android.networkstack",
        "com.google.android.networkstack",
        "com.android.telephony",
        "com.android.ims"
    )

    data class ValidationResult(val ok: Boolean, val errors: List<String>)

    fun validate(payload: AdaptationPayload): ValidationResult {
        val errors = mutableListOf<String>()

        for ((key, value) in payload.configOverrides) {
            if (key !in ALLOWED_CONFIG_KEYS) {
                errors.add("Unknown config key: '$key'")
            }
            if (FORBIDDEN_VALUE_CHARS.any { value.contains(it) }) {
                errors.add("Forbidden shell metacharacter in $key='$value'")
            }
        }

        if (payload.hookScript.isNotBlank()) {
            for (pat in FORBIDDEN_HOOK_PATTERNS) {
                if (pat.containsMatchIn(payload.hookScript)) {
                    errors.add("Hook script blocked by safety rule matching '${pat.pattern}'")
                }
            }
        }

        for (pkg in payload.extraDebloat) {
            val p = pkg.trim()
            if (p.isEmpty()) continue
            if (!Regex("""^[a-zA-Z0-9._-]+$""").matches(p)) {
                errors.add("Invalid package name '$p'")
                continue
            }
            if (p in CRITICAL_PACKAGES || CRITICAL_PREFIXES.any { p.startsWith(it) }) {
                errors.add("Refused to debloat critical package '$p'")
            }
        }

        return ValidationResult(errors.isEmpty(), errors)
    }

    fun renderAdaptationConf(overrides: Map<String, String>, rationale: String): String = buildString {
        appendLine("# DroidTune Retained Device Adaptation (auto-generated & safety-validated)")
        if (rationale.isNotBlank()) {
            rationale.lines().take(5).forEach { line ->
                appendLine("# ${line.trim()}")
            }
        }
        for ((k, v) in overrides.toSortedMap()) {
            val safeV = v.replace("'", "")
            appendLine("$k='$safeV'")
        }
    }
}
