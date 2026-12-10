package shiyin.famlife.top

import android.content.Context
import android.os.SystemClock
import android.util.Log
import java.io.File

/**
 * 启动前一次性清理 SharedPreferences 里的可重建缓存。
 *
 * 背景：音乐 App 把首页/歌单/专辑等 JSON 缓存也放在 prefs 里。Android 的
 * SharedPreferences 每次冷启动都要把整份 XML 读进内存；车机实测 777 个 key、
 * 约 21MB 字符串时，仅 `getInstance()` 就要 3 秒以上，是冷启动最大的单点。
 *
 * 为什么放在 Application.onCreate：
 * - 必须早于 Flutter 引擎/Dart 首次访问 prefs，否则 Dart 会把旧的大 map
 *   缓存在内存里，之后再删文件也会被下一次写盘覆盖；
 * - 在原生侧一次性 `getAll` + 一个 Editor 批量 remove，只写一次文件；
 *   如果走 Dart 的 `prefs.remove` 逐条删，每条都可能重写整份 21MB XML，
 *   实测会卡十几秒甚至 ANR。
 *
 * 只删 `flutter.cache_*` 与 `flutter.shiyin_cached_playlists*`：
 * 登录态、收藏、设置、播放历史等一律不动。`cache_home`/`cache_radio` 若体积
 * 很小则保留，保证首屏仍能秒显缓存。
 */
object PrefsCacheTrim {
    private const val TAG = "PrefsCacheTrim"

    /** shared_preferences_android 的默认文件名（见其 SharedPreferencesPlugin）。 */
    private const val PREFS_NAME = "FlutterSharedPreferences"

    /** 低于该文件大小不处理，避免每次启动都多读一遍。 */
    private const val MAX_FILE_BYTES = 2L * 1024 * 1024

    /** 小缓存保留阈值：首页/电台缓存通常 100~240KB。 */
    private const val KEEP_SMALL_ENTRY_CHARS = 256 * 1024

    private val CACHE_PREFIXES = listOf(
        "flutter.cache_",
        "flutter.shiyin_cached_playlists",
    )

    private val KEEP_IF_SMALL = setOf(
        "flutter.cache_home",
        "flutter.cache_radio",
    )

    fun runIfNeeded(context: Context) {
        val prefsFile = File(
            File(context.dataDir, "shared_prefs"),
            "$PREFS_NAME.xml",
        )
        val fileBytes = if (prefsFile.exists()) prefsFile.length() else 0L
        if (fileBytes <= MAX_FILE_BYTES) return

        val started = SystemClock.elapsedRealtime()
        try {
            val prefs = context.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE,
            )
            val editor = prefs.edit()
            var removedKeys = 0
            var removedChars = 0L
            var keptHomeOrRadio = 0

            for ((key, value) in prefs.all) {
                if (CACHE_PREFIXES.none { key.startsWith(it) }) continue
                if (value !is String) continue
                if (key in KEEP_IF_SMALL &&
                    value.length <= KEEP_SMALL_ENTRY_CHARS
                ) {
                    keptHomeOrRadio++
                    continue
                }
                editor.remove(key)
                removedKeys++
                removedChars += value.length
            }

            if (removedKeys == 0) {
                Log.i(TAG, "无需清理：file=${fileBytes}B kept=$keptHomeOrRadio")
                return
            }

            // 必须同步 commit：Dart 可能马上要读 prefs，不能等异步 apply。
            val committed = editor.commit()
            val afterBytes = prefsFile.length()
            Log.i(
                TAG,
                "缓存清理完成：removed=$removedKeys " +
                    "chars=$removedChars file=${fileBytes}B→${afterBytes}B " +
                    "keptHomeOrRadio=$keptHomeOrRadio " +
                    "commit=$committed " +
                    "elapsed=${SystemClock.elapsedRealtime() - started}ms",
            )
        } catch (error: Throwable) {
            // 清理失败不能阻断启动：最坏情况退回旧行为（启动慢）。
            Log.w(TAG, "缓存清理失败（忽略）", error)
        }
    }
}
