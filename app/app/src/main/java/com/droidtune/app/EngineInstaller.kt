package com.droidtune.app

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Extracts the bundled programmatic `droidtune` engine from APK assets (`assets/droidtune/`)
 * into `/data/adb/droidtune/module/`, exposes `/data/adb/droidtune/bin/droidtune` on PATH
 * (so both the APK and `agy` can invoke `droidtune`), and optionally installs the persistent
 * Magisk / KernelSU / APatch boot module at `/data/adb/modules/droidtune/`.
 */
object EngineInstaller {

    const val STATE_DIR = "/data/adb/droidtune"
    const val ENGINE_DIR = "/data/adb/droidtune/module"
    const val BIN_DIR = "/data/adb/droidtune/bin"
    const val CLI_BIN = "/data/adb/droidtune/bin/droidtune"
    const val BOOT_MOD_DIR = "/data/adb/modules/droidtune"

    suspend fun ensureEngineExtracted(context: Context): ShellResult = withContext(Dispatchers.IO) {
        val stageDir = File(context.filesDir, "droidtune_stage")
        stageDir.deleteRecursively()
        stageDir.mkdirs()
        copyAssetTree(context, "droidtune", stageDir)

        val src = stageDir.absolutePath
        val cmd = """
            mkdir -p '$STATE_DIR' '$ENGINE_DIR' '$BIN_DIR' '$STATE_DIR/bench' '$STATE_DIR/tmp' '$STATE_DIR/workspace'
            rm -rf '$ENGINE_DIR'
            cp -r '$src' '$ENGINE_DIR'
            chmod -R 0644 '$ENGINE_DIR'
            find '$ENGINE_DIR' -type d -exec chmod 0755 {} \;
            chmod 0755 '$ENGINE_DIR/droidtune.sh' '$ENGINE_DIR/service.sh' '$ENGINE_DIR/post-fs-data.sh' \
                       '$ENGINE_DIR/customize.sh' '$ENGINE_DIR/uninstall.sh' '$ENGINE_DIR/action.sh' \
                       '$ENGINE_DIR/system/bin/droidtune'
            cat << 'WRAP' > '$CLI_BIN'
#!/system/bin/sh
exec sh '$ENGINE_DIR/droidtune.sh' "$@"
WRAP
            chmod 0755 '$CLI_BIN'
        """.trimIndent()
        RootShell.exec(cmd, timeoutMs = 30_000)
    }

    suspend fun installBootModule(context: Context): ShellResult {
        val ext = ensureEngineExtracted(context)
        if (!ext.isSuccess) return ext
        val cmd = """
            mkdir -p /data/adb/modules
            rm -rf '$BOOT_MOD_DIR'
            cp -r '$ENGINE_DIR' '$BOOT_MOD_DIR'
            chmod -R 0644 '$BOOT_MOD_DIR'
            find '$BOOT_MOD_DIR' -type d -exec chmod 0755 {} \;
            chmod 0755 '$BOOT_MOD_DIR/droidtune.sh' '$BOOT_MOD_DIR/service.sh' '$BOOT_MOD_DIR/post-fs-data.sh' \
                       '$BOOT_MOD_DIR/customize.sh' '$BOOT_MOD_DIR/uninstall.sh' '$BOOT_MOD_DIR/action.sh' \
                       '$BOOT_MOD_DIR/system/bin/droidtune'
            rm -f '$BOOT_MOD_DIR/disable' '$BOOT_MOD_DIR/remove'
            echo "Installed boot module to $BOOT_MOD_DIR (reboot to activate post-fs-data + boot service)"
        """.trimIndent()
        return RootShell.exec(cmd, timeoutMs = 30_000)
    }

    suspend fun isBootModuleInstalled(): Boolean {
        val r = RootShell.exec("[ -f '$BOOT_MOD_DIR/module.prop' ] && [ ! -f '$BOOT_MOD_DIR/remove' ]", 5_000)
        return r.isSuccess
    }

    suspend fun removeBootModule(): ShellResult {
        return RootShell.exec("rm -rf '$BOOT_MOD_DIR'", 15_000)
    }

    private fun copyAssetTree(context: Context, assetPath: String, destDir: File) {
        val children = context.assets.list(assetPath) ?: return
        if (children.isEmpty()) {
            destDir.parentFile?.mkdirs()
            context.assets.open(assetPath).use { inp ->
                destDir.outputStream().use { out -> inp.copyTo(out) }
            }
        } else {
            destDir.mkdirs()
            for (child in children) {
                copyAssetTree(context, "$assetPath/$child", File(destDir, child))
            }
        }
    }
}
