package com.droidtune.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import com.droidtune.app.databinding.ActivityMainBinding
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicReference

class MainActivity : AppCompatActivity() {

    private lateinit var binding: ActivityMainBinding
    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val activeProcess = AtomicReference<Process?>(null)
    private var activeJob: Job? = null

    private var currentTelemetry: DeviceTelemetry? = null
    private var beforeSnap: BenchSnapshot? = null
    private var afterSnap: BenchSnapshot? = null
    private var latestComparison: BeforeAfterComparison? = null

    private val prefs by lazy {
        getSharedPreferences("droidtune_prefs", Context.MODE_PRIVATE)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)

        binding.etGoal.setText(prefs.getString("goal", OptimizationOrchestrator.DEFAULT_GOAL))
        binding.etApiKey.setText(prefs.getString("gemini_api_key", ""))
        binding.etModel.setText(prefs.getString("model_slug", ""))

        setupNavigation()
        setupListeners()
        bootstrapDevice()
    }

    override fun onDestroy() {
        super.onDestroy()
        RootShell.destroyCompat(activeProcess.get())
        uiScope.cancel()
    }

    private fun setupNavigation() {
        binding.bottomNav.setOnItemSelectedListener { item ->
            binding.paneOverview.visibility = if (item.itemId == R.id.tab_overview) View.VISIBLE else View.GONE
            binding.paneAgent.visibility = if (item.itemId == R.id.tab_agent) View.VISIBLE else View.GONE
            binding.paneCompare.visibility = if (item.itemId == R.id.tab_compare) View.VISIBLE else View.GONE
            binding.paneExtras.visibility = if (item.itemId == R.id.tab_extras) View.VISIBLE else View.GONE
            true
        }
    }

    private fun setupListeners() {
        // Overview tab
        binding.btnRefreshDetect.setOnClickListener { bootstrapDevice() }

        binding.btnInstallModule.setOnClickListener {
            runBusy("Installing Magisk/KSU/APatch boot module...") {
                val res = EngineInstaller.installBootModule(this)
                binding.tvOverviewLog.text = (res.stdout + "\n" + res.stderr).trim()
                toast(if (res.isSuccess) "Boot module installed" else "Module install failed")
            }
        }

        binding.btnQuickVerify.setOnClickListener {
            runBusy("Running live verification...") {
                val res = RootShell.exec("'${EngineInstaller.CLI_BIN}' verify", 25_000)
                binding.tvOverviewLog.text = (res.stdout + "\n" + res.stderr).trim()
            }
        }

        binding.btnQuickRollback.setOnClickListener { confirmFullRollback() }

        binding.rgProfile.setOnCheckedChangeListener { _, checkedId ->
            val prof = when (checkedId) {
                R.id.rbProfPerf -> "performance"
                R.id.rbProfBattery -> "battery"
                R.id.rbProfSafe -> "safe"
                else -> "balanced"
            }
            uiScope.launch {
                RootShell.exec("'${EngineInstaller.CLI_BIN}' profile '$prof'", 10_000)
            }
        }

        // AI Optimize tab
        binding.btnSaveCreds.setOnClickListener {
            val key = binding.etApiKey.text.toString().trim()
            val model = binding.etModel.text.toString().trim()
            prefs.edit()
                .putString("gemini_api_key", key)
                .putString("model_slug", model)
                .apply()
            toast("Saved credentials")
            refreshAgyStatus()
        }

        binding.btnDownloadAgy.setOnClickListener {
            runBusy("Downloading official Antigravity CLI...") {
                val res = AgyManager.downloadAndInstall(this) { msg ->
                    uiScope.launch { appendConsole("[download] $msg") }
                }
                res.onSuccess { ver ->
                    appendConsole("Antigravity CLI v$ver installed and SHA-512 verified!")
                    toast("Installed agy v$ver")
                }.onFailure { err ->
                    appendConsole("ERROR downloading agy: ${err.message}")
                    toast("Download failed")
                }
                refreshAgyStatus()
            }
        }

        binding.btnAgyLogin.setOnClickListener { startGoogleOAuthFlow() }

        binding.btnRunAuto.setOnClickListener { startAutonomousOptimization() }

        binding.btnStopAgent.setOnClickListener {
            RootShell.destroyCompat(activeProcess.get())
            activeJob?.cancel()
            appendConsole("\n[STOPPED by user]")
            setRunningState(false)
        }

        binding.btnViewAdapt.setOnClickListener {
            runBusy("Reading retained adaptation...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' adapt show", 10_000)
                showTextDialog("Retained Device Adaptation", r.stdout.ifBlank { "(none)" })
            }
        }

        binding.btnClearAdapt.setOnClickListener {
            AlertDialog.Builder(this)
                .setTitle("Clear Retained Adaptation?")
                .setMessage("Removes device_adaptation.conf and device_hook.sh so DroidTune returns to built-in defaults.")
                .setPositiveButton("Clear") { _, _ ->
                    runBusy("Clearing adaptation...") {
                        val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' adapt reset", 10_000)
                        appendConsole(r.stdout.trim())
                        bootstrapDevice()
                    }
                }
                .setNegativeButton("Cancel", null)
                .show()
        }

        // Compare tab
        binding.btnCaptureBefore.setOnClickListener {
            runBusy("Capturing BEFORE benchmark snapshot...") {
                val fast = if (binding.cbFastBench.isChecked) "--fast" else ""
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' bench before $fast", 60_000)
                if (r.isSuccess) {
                    beforeSnap = DiagnosticsParser.parseBenchSnapshot(r.stdout)
                    updateComparisonUi()
                    toast("Before snapshot saved")
                } else {
                    toast("Before capture failed: ${r.stderr}")
                }
            }
        }

        binding.btnCaptureAfter.setOnClickListener {
            runBusy("Capturing AFTER benchmark snapshot...") {
                val fast = if (binding.cbFastBench.isChecked) "--fast" else ""
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' bench after $fast", 60_000)
                if (r.isSuccess) {
                    afterSnap = DiagnosticsParser.parseBenchSnapshot(r.stdout)
                    updateComparisonUi()
                    toast("After snapshot saved")
                } else {
                    toast("After capture failed: ${r.stderr}")
                }
            }
        }

        binding.btnShareReport.setOnClickListener {
            val md = latestComparison?.markdownReport
            if (md.isNullOrBlank()) {
                toast("Capture Before and After snapshots first")
            } else {
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_SUBJECT, "DroidTune Before/After Report")
                    putExtra(Intent.EXTRA_TEXT, md)
                }
                startActivity(Intent.createChooser(intent, "Share Diagnostic Report"))
            }
        }

        // Extras tab
        binding.btnDryRunPlan.setOnClickListener {
            runBusy("Generating dry-run plan...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' plan", 20_000)
                binding.tvExtrasOutput.text = r.stdout.ifBlank { r.stderr }
            }
        }

        binding.btnOptimizeArt.setOnClickListener {
            runBusy("Running fstrim + ART compile (may take 1-3 min)...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' optimize", 360_000)
                binding.tvExtrasOutput.text = (r.stdout + "\n" + r.stderr).trim()
                toast("Storage TRIM & ART compile finished")
            }
        }

        binding.btnDebloatDry.setOnClickListener {
            runBusy("Previewing safe debloat...") {
                val keep = if (binding.cbKeepGoogle.isChecked) "--keep-google" else ""
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' debloat --dry-run $keep", 25_000)
                binding.tvExtrasOutput.text = r.stdout.ifBlank { r.stderr }
            }
        }

        binding.btnUndebloat.setOnClickListener {
            runBusy("Restoring disabled packages...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' undebloat", 30_000)
                binding.tvExtrasOutput.text = r.stdout.ifBlank { r.stderr }
            }
        }

        binding.btnInstallAdblock.setOnClickListener { installAdblockFromAdAway() }

        binding.btnRemoveAdblock.setOnClickListener {
            runBusy("Removing systemless hosts module...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' extras adblock-remove", 15_000)
                binding.tvExtrasOutput.text = r.stdout.ifBlank { r.stderr }
            }
        }

        binding.btnDegoogle.setOnClickListener {
            AlertDialog.Builder(this)
                .setTitle("Degoogle Device?")
                .setMessage("Disables Google Play Services, GSF, Play Store, and Gmail.\n\nWarning: Breaks Play-licensed/Pairip apps. Revoke Find My Device in Device Admin apps first if GMS fails to disable.")
                .setPositiveButton("Degoogle") { _, _ ->
                    runBusy("Disabling Google services...") {
                        val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' extras degoogle", 30_000)
                        binding.tvExtrasOutput.text = (r.stdout + "\n" + r.stderr).trim()
                    }
                }
                .setNegativeButton("Cancel", null)
                .show()
        }

        binding.btnRestoreGoogle.setOnClickListener {
            runBusy("Restoring Google services...") {
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' extras restore-google", 30_000)
                binding.tvExtrasOutput.text = (r.stdout + "\n" + r.stderr).trim()
            }
        }

        binding.btnFullRollback.setOnClickListener { confirmFullRollback() }

        binding.btnReboot.setOnClickListener {
            AlertDialog.Builder(this)
                .setTitle("Reboot Device?")
                .setMessage("Reboot now so Magisk/KernelSU/APatch boot-time tuning and post-fs-data props activate.")
                .setPositiveButton("Reboot") { _, _ ->
                    uiScope.launch { RootShell.exec("reboot", 5_000) }
                }
                .setNegativeButton("Cancel", null)
                .show()
        }
    }

    private fun bootstrapDevice() {
        runBusy("Probing root & hardware telemetry...") {
            val hasRoot = RootShell.isRootAvailable()
            if (!hasRoot) {
                binding.tvRootBadge.text = "NO ROOT"
                binding.tvRootBadge.setTextColor(ContextCompat.getColor(this, R.color.accent_rose))
                binding.tvSubtitle.text = "Root (Magisk / KernelSU / APatch) required"
                binding.tvOverviewSummary.text =
                    "Root shell (`su`) was denied or unavailable.\nGrant superuser permission to DroidTune in Magisk, KernelSU, or APatch, then tap Refresh."
                return@runBusy
            }

            EngineInstaller.ensureEngineExtracted(this)
            val det = RootShell.exec("'${EngineInstaller.CLI_BIN}' detect --json", 20_000)
            if (!det.isSuccess) {
                binding.tvOverviewSummary.text = "Detection failed:\n${det.stderr}"
                return@runBusy
            }

            val t = DiagnosticsParser.parseTelemetry(det.stdout)
            currentTelemetry = t
            val modInstalled = EngineInstaller.isBootModuleInstalled()

            binding.tvRootBadge.text = "${t.rootImpl.uppercase()} OK"
            binding.tvRootBadge.setTextColor(ContextCompat.getColor(this, R.color.accent_emerald))
            binding.tvSubtitle.text = "${t.model} (${t.codename}) • Android ${t.androidRelease} • ${t.rom}"

            binding.tvOverviewSummary.text = buildString {
                appendLine("Model      : ${t.model} (${t.codename}) [${t.abi}]")
                appendLine("OS / ROM   : Android ${t.androidRelease} (API ${t.sdk}) | ${t.rom} ${t.romVersion}")
                appendLine("Kernel     : ${t.kernel} | SELinux=${t.selinux}")
                appendLine("SoC / CPU  : ${t.socVendor} (${t.board}) | ${t.ncpu} cores | gov=${t.governors}")
                appendLine("Sched/Hotpl: EAS=${t.eas} stune=${t.schedtune} uclamp=${t.uclamp} HPS=${t.hps}")
                appendLine("Power HAL  : ${t.perfHalType} (opaque=${t.perfHalOpaque})")
                appendLine("Memory     : ${t.memTotalMb} MB (${t.ramClassGb} GB class) | Avail=${t.memAvailKb / 1024} MB")
                appendLine("ZRAM / VM  : ${t.zramAlgo}/${t.zramMb} MB (backing=${t.zramBacking}) | swap=${t.swappiness} cluster=${t.pageCluster}")
                appendLine("LMK / MM   : ${t.lmk} | PSI=${t.psi} | MGLRU=${t.mglru.ifBlank { "no" }} | Freezer=${t.freezer}")
                appendLine("Storage    : ${t.storageType} (${t.storageDevices.joinToString { "${it.dev}:${it.readAheadKb}KB" }})")
                appendLine("Boot Module: ${if (modInstalled) "INSTALLED" else "not installed yet"}")
                appendLine("Profile    : ${t.profile} | HW=${t.deviceProfile.ifBlank { "auto" }} | Adapted=${t.adapted}")
                append("Native agy : ${if (t.nativeAgyCapable) "SUPPORTED (arm64 Android 7+)" else "Use Built-in Gemini or Offline"}")
            }

            // Select optimal default mode for this hardware
            val apiKey = binding.etApiKey.text.toString().trim()
            if (t.nativeAgyCapable) {
                binding.rbModeAgyAgentic.isChecked = true
            } else if (apiKey.isNotBlank()) {
                binding.rbModeGemini.isChecked = true
            } else {
                binding.rbModeOffline.isChecked = true
            }

            // Load any saved before/after snapshots from previous runs (survives reboots!)
            RootShell.readFileAsRoot("${EngineInstaller.STATE_DIR}/bench/before.json")?.let {
                runCatching { beforeSnap = DiagnosticsParser.parseBenchSnapshot(it) }
            }
            RootShell.readFileAsRoot("${EngineInstaller.STATE_DIR}/bench/after.json")?.let {
                runCatching { afterSnap = DiagnosticsParser.parseBenchSnapshot(it) }
            }
            updateComparisonUi()
            refreshAgyStatus()
        }
    }

    private fun refreshAgyStatus() {
        uiScope.launch {
            val key = binding.etApiKey.text.toString().trim().ifBlank { null }
            val st = AgyManager.getStatus(key)
            binding.tvAgyStatus.text = if (st.installed) {
                "agy: ${st.version} (${st.binaryPath})\nAuth: ${st.authDescription}"
            } else {
                "agy: ${st.authDescription}"
            }
        }
    }

    private fun startGoogleOAuthFlow() {
        val codeInput = EditText(this).apply {
            hint = "Paste Google authorization code here"
        }
        var session: AgyLoginSession? = null

        val dialog = AlertDialog.Builder(this)
            .setTitle("Sign in to Antigravity (Google)")
            .setMessage("Opening Google Sign-In URL in your browser. After approving, copy the authorization code and paste it below.")
            .setView(codeInput)
            .setPositiveButton("Submit Code") { _, _ ->
                val code = codeInput.text.toString().trim()
                if (code.isNotEmpty()) {
                    uiScope.launch(Dispatchers.IO) {
                        session?.submitAuthCode(code)
                    }
                }
            }
            .setNegativeButton("Cancel") { _, _ ->
                session?.cancel()
            }
            .create()
        dialog.show()

        uiScope.launch {
            session = AgyManager.startNoBrowserLogin(
                onLine = { line -> uiScope.launch { appendConsole("[login] $line") } },
                onAuthUrl = { url ->
                    uiScope.launch {
                        appendConsole("Opening auth URL: $url")
                        runCatching {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                        }
                    }
                },
                onComplete = { ok, _ ->
                    uiScope.launch {
                        toast(if (ok) "Signed in to Antigravity!" else "Sign-in did not complete")
                        refreshAgyStatus()
                    }
                }
            )
        }
    }

    private fun startAutonomousOptimization() {
        val goal = binding.etGoal.text.toString().trim().ifBlank { OptimizationOrchestrator.DEFAULT_GOAL }
        prefs.edit().putString("goal", goal).apply()

        val mode = when (binding.rgMode.checkedRadioButtonId) {
            R.id.rbModeAgyAgentic -> OptimizationMode.NATIVE_AGY_AGENTIC
            R.id.rbModeAgySchema -> OptimizationMode.NATIVE_AGY_SCHEMA
            R.id.rbModeGemini -> OptimizationMode.GEMINI_LIGHTWEIGHT
            else -> OptimizationMode.OFFLINE_DETERMINISTIC
        }

        val apiKey = binding.etApiKey.text.toString().trim().ifBlank { null }
        val modelSlug = binding.etModel.text.toString().trim().ifBlank { null }

        binding.tvAgentConsole.text = ""
        setRunningState(true)

        activeJob = uiScope.launch {
            val result = OptimizationOrchestrator.runFullAutonomous(
                context = this@MainActivity,
                mode = mode,
                goal = goal,
                apiKey = apiKey,
                modelSlug = modelSlug,
                applyDebloat = binding.cbApplyDebloat.isChecked,
                keepGoogleApps = binding.cbKeepGoogle.isChecked,
                fastBench = binding.cbFastBench.isChecked,
                activeProcessRef = activeProcess,
                onLog = { line -> uiScope.launch { appendConsole(line) } },
                onEvent = { ev -> uiScope.launch { renderAgentEvent(ev) } }
            )

            setRunningState(false)
            result.onSuccess { r ->
                currentTelemetry = r.telemetry
                beforeSnap = r.before
                afterSnap = r.after
                latestComparison = r.comparison
                updateComparisonUi()
                toast("Optimization complete! Check Compare tab.")
            }.onFailure { err ->
                appendConsole("\nERROR: ${err.message}")
                toast("Optimization failed: ${err.message}")
            }
        }
    }

    private fun renderAgentEvent(ev: AgentEvent) {
        when (ev) {
            is AgentEvent.Info -> appendConsole(ev.message)
            is AgentEvent.Init -> appendConsole("[agent] Session ${ev.conversationId} (model=${ev.model})")
            is AgentEvent.TextDelta -> binding.tvAgentConsole.append(ev.text)
            is AgentEvent.ToolStep -> {
                if (ev.state == "DONE") {
                    appendConsole("[tool:${ev.toolName}] ${ev.summary}")
                }
            }
            is AgentEvent.Finished -> {
                appendConsole("\n[agent] Finished: status=${ev.status} (${String.format("%.1f", ev.durationSeconds)}s)")
                if (!ev.error.isNullOrBlank()) appendConsole("[agent:error] ${ev.error}")
            }
        }
    }

    private fun updateComparisonUi() {
        val b = beforeSnap
        val a = afterSnap
        binding.compareContainer.removeAllViews()

        if (b == null && a == null) {
            binding.tvCompareMeta.text = "No snapshots yet. Run Optimize or tap Cap Before / Cap After."
            return
        }
        if (b != null && a == null) {
            binding.tvCompareMeta.text = "Before snapshot captured at ${b.timestamp} (MemAvail=${b.memAvailableKb / 1024} MB). Run Optimize or tap Cap After."
            return
        }
        if (b == null && a != null) {
            binding.tvCompareMeta.text = "After snapshot captured at ${a.timestamp} (MemAvail=${a.memAvailableKb / 1024} MB). No Before baseline found."
            return
        }

        val cmp = DiagnosticsParser.compare(b!!, a!!)
        latestComparison = cmp
        binding.tvCompareMeta.text =
            "${a.model} (${a.rom}) • Profile=${a.profile} • Adapted=${a.adapted}\nBefore: ${b.timestamp}  →  After: ${a.timestamp}"

        for (m in cmp.metrics) {
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_card)
                setPadding(28, 22, 28, 22)
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = 16 }
            }
            val title = TextView(this).apply {
                text = m.name
                setTextColor(ContextCompat.getColor(this@MainActivity, R.color.accent_cyan))
                textSize = 12f
            }
            val values = TextView(this).apply {
                text = "Before: ${m.before}   →   After: ${m.after}"
                setTextColor(ContextCompat.getColor(this@MainActivity, R.color.text_primary))
                textSize = 13f
            }
            val deltaColor = when (m.sentiment) {
                DeltaSentiment.IMPROVED -> R.color.accent_emerald
                DeltaSentiment.REGRESSED -> R.color.accent_rose
                DeltaSentiment.NEUTRAL -> R.color.text_secondary
            }
            val delta = TextView(this).apply {
                text = "Delta: ${m.delta}"
                setTextColor(ContextCompat.getColor(this@MainActivity, deltaColor))
                textSize = 12f
            }
            card.addView(title)
            card.addView(values)
            card.addView(delta)
            binding.compareContainer.addView(card)
        }
    }

    private fun installAdblockFromAdAway() {
        runBusy("Downloading AdAway hosts list...") {
            try {
                val hostsText = withContext(Dispatchers.IO) {
                    val conn = (URL("https://adaway.org/hosts.txt").openConnection() as HttpURLConnection).apply {
                        connectTimeout = 15_000
                        readTimeout = 30_000
                    }
                    try {
                        val raw = conn.inputStream.bufferedReader().readText()
                        val cleaned = LinkedHashSet<String>()
                        raw.lineSequence().forEach { line ->
                            val t = line.trim()
                            if (t.startsWith("127.0.0.1 ") || t.startsWith("0.0.0.0 ")) {
                                val host = t.split(Regex("\\s+")).getOrNull(1)?.trim() ?: ""
                                if (host.isNotEmpty() && host != "localhost" && host != "localhost.localdomain" && !host.startsWith("#")) {
                                    cleaned.add("0.0.0.0 $host")
                                }
                            }
                        }
                        "127.0.0.1 localhost\n::1 localhost\n" + cleaned.joinToString("\n") + "\n"
                    } finally {
                        conn.disconnect()
                    }
                }
                val tmp = "${EngineInstaller.STATE_DIR}/tmp/hosts.clean"
                RootShell.writeFileAsRoot(tmp, hostsText)
                val r = RootShell.exec("'${EngineInstaller.CLI_BIN}' extras adblock-install '$tmp'", 20_000)
                binding.tvExtrasOutput.text = (r.stdout + "\n" + r.stderr).trim()
                toast("Systemless hosts installed (reboot to activate)")
            } catch (e: Exception) {
                binding.tvExtrasOutput.text = "Adblock install failed: ${e.message}"
            }
        }
    }

    private fun confirmFullRollback() {
        AlertDialog.Builder(this)
            .setTitle("Full Rollback?")
            .setMessage("Restores this boot's kernel baseline, Android settings, disabled packages, and removes the DroidTune boot module.")
            .setPositiveButton("Rollback") { _, _ ->
                runBusy("Rolling back all tweaks...") {
                    val r1 = RootShell.exec("'${EngineInstaller.CLI_BIN}' restore", 30_000)
                    val r2 = EngineInstaller.removeBootModule()
                    val msg = (r1.stdout + "\n" + r2.stdout + "\nRollback complete. Reboot to restore stock post-fs-data props.").trim()
                    binding.tvOverviewLog.text = msg
                    binding.tvExtrasOutput.text = msg
                    toast("Rollback complete")
                    bootstrapDevice()
                }
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun runBusy(status: String, block: suspend () -> Unit) {
        val prevSubtitle = binding.tvSubtitle.text
        binding.tvSubtitle.text = status
        binding.progressBar.visibility = View.VISIBLE
        uiScope.launch {
            try {
                block()
            } finally {
                if (binding.tvSubtitle.text == status) {
                    binding.tvSubtitle.text = prevSubtitle
                }
                binding.progressBar.visibility = View.GONE
            }
        }
    }

    private fun setRunningState(running: Boolean) {
        binding.progressBar.visibility = if (running) View.VISIBLE else View.GONE
        binding.btnRunAuto.isEnabled = !running
        binding.btnStopAgent.isEnabled = running
    }

    private fun appendConsole(line: String) {
        binding.tvAgentConsole.append("$line\n")
    }

    private fun showTextDialog(title: String, body: String) {
        AlertDialog.Builder(this)
            .setTitle(title)
            .setMessage(body)
            .setPositiveButton("OK", null)
            .show()
    }

    private fun toast(msg: String) {
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
    }
}
