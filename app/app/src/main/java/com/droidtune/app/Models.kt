package com.droidtune.app

data class CpuPolicyInfo(
    val path: String,
    val governor: String,
    val minKhz: String,
    val maxKhz: String,
    val freqs: String
)

data class StorageDeviceInfo(
    val dev: String,
    val scheduler: String,
    val readAheadKb: String
)

data class ThermalZoneInfo(
    val type: String,
    val temp: String
)

data class DeviceTelemetry(
    val version: String,
    val model: String,
    val codename: String,
    val brand: String,
    val manufacturer: String,
    val androidRelease: String,
    val sdk: Int,
    val rom: String,
    val romVersion: String,
    val abi: String,
    val kernel: String,
    val selinux: String,
    val crypto: String,
    val rootImpl: String,
    val rootVersion: String,
    val socVendor: String,
    val board: String,
    val hardware: String,
    val socModel: String,
    val ncpu: Int,
    val heterogeneous: Boolean,
    val eas: Boolean,
    val schedtune: Boolean,
    val uclamp: Boolean,
    val hps: Boolean,
    val coreCtl: String,
    val governors: String,
    val policies: List<CpuPolicyInfo>,
    val perfHalType: String,
    val perfHalOpaque: Boolean,
    val perfHalOwnedPaths: String,
    val memTotalMb: Int,
    val ramClassGb: Int,
    val memAvailKb: Int,
    val lowRamProp: String,
    val lmk: String,
    val psi: Boolean,
    val mglru: String,
    val freezer: Boolean,
    val zramPresent: Boolean,
    val zramActive: Boolean,
    val zramAlgo: String,
    val zramAlgos: String,
    val zramMb: Int,
    val zramBacking: String,
    val swapTotalKb: Int,
    val swapUsedKb: Int,
    val swappiness: String,
    val pageCluster: String,
    val dirtyBgRatio: String,
    val dirtyRatio: String,
    val minfree: String,
    val storageType: String,
    val storageDevices: List<StorageDeviceInfo>,
    val thermals: List<ThermalZoneInfo>,
    val profile: String,
    val deviceProfile: String,
    val adapted: Boolean,
    val nativeAgyCapable: Boolean,
    val rawJson: String
)

data class BenchSnapshot(
    val label: String,
    val timestamp: String,
    val bootId: String,
    val uptimeS: String,
    val model: String,
    val rom: String,
    val profile: String,
    val adapted: Boolean,
    val memTotalKb: Long,
    val memAvailableKb: Long,
    val memFreeKb: Long,
    val memCachedKb: Long,
    val swapTotalKb: Long,
    val swapUsedKb: Long,
    val zramAlgo: String,
    val zramMb: Int,
    val zramOrigKb: Long,
    val zramComprKb: Long,
    val zramMemUsedKb: Long,
    val zramRatio: String,
    val swappiness: String,
    val pageCluster: String,
    val dirtyBgRatio: String,
    val dirtyRatio: String,
    val minfree: String,
    val lowRam: String,
    val psiMemSomeAvg10: String,
    val ioDev: String,
    val ioScheduler: String,
    val readAheadKb: String,
    val maxTempMc: Int,
    val enabledPkgs: Int,
    val disabledPkgs: Int,
    val runningProcs: Int,
    val animWindow: String,
    val animTransition: String,
    val animAnimator: String,
    val ioSyncMs: Int,
    val cpuLoopMs: Int,
    val launchMedianMs: Int,
    val launchStatus: String,
    val appliedOk: Int,
    val appliedSame: Int,
    val appliedFail: Int,
    val appliedAction: Int,
    val rawJson: String
)

enum class DeltaSentiment { IMPROVED, REGRESSED, NEUTRAL }

data class MetricDelta(
    val name: String,
    val before: String,
    val after: String,
    val delta: String,
    val sentiment: DeltaSentiment
)

data class BeforeAfterComparison(
    val before: BenchSnapshot,
    val after: BenchSnapshot,
    val metrics: List<MetricDelta>,
    val markdownReport: String
)

data class AdaptationPayload(
    val configOverrides: Map<String, String>,
    val hookScript: String,
    val extraDebloat: List<String>,
    val extraProtect: List<String>,
    val rationale: String
)

enum class OptimizationMode {
    NATIVE_AGY_AGENTIC,
    NATIVE_AGY_SCHEMA,
    GEMINI_LIGHTWEIGHT,
    OFFLINE_DETERMINISTIC
}

sealed class AgentEvent {
    data class Info(val message: String) : AgentEvent()
    data class Init(val conversationId: String, val model: String, val tools: List<String>) : AgentEvent()
    data class TextDelta(val text: String) : AgentEvent()
    data class ToolStep(val toolName: String, val state: String, val summary: String, val output: String = "") : AgentEvent()
    data class Finished(
        val conversationId: String,
        val status: String,
        val response: String,
        val structuredOutputJson: String? = null,
        val error: String? = null,
        val durationSeconds: Double = 0.0
    ) : AgentEvent()
}
