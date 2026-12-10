package shiyin.famlife.top

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.util.Log

/**
 * 「在文件管理器中显示下载目录」的原生实现（Android 专用）。
 *
 * ## 为什么不能用 file:// 直接拉起
 *
 * Android 7（API 24）起，StrictMode 的 `detectFileUriExposure` 对 targetSdk
 * ≥ 24 的应用默认开启：`ACTION_VIEW` 带上 `file://` 的 data 一离开本进程，
 * `Intent.prepareToLeaveProcess()` 就会抛 `FileUriExposedException`。这个异常
 * 发生在系统解析接收方**之前**，所以既不会弹应用选择器、也不会有任何应用
 * 被拉起来——旧实现（Dart 侧 `Uri.file()` + url_launcher）正是死在这里。
 * 即使绕过这一层，目录也没有扩展名可供推断 MIME，绝大多数文件管理器只声明
 * 了具体 mimeType（如 audio/mpeg、image/png），不带 type 的目录 URI 一样
 * 匹配不到。
 *
 * ## 唯一可行的官方口径
 *
 * 系统文档浏览器（DocumentsUI）的 `FilesActivity` 在 Manifest 里声明了
 * `ACTION_VIEW` + `vnd.android.document/directory` 的 filter，因此可以这样
 * 直接定位到目录：
 *
 * ```
 * ACTION_VIEW
 *   data = content://com.android.externalstorage.documents/document/primary:Download%2F音乐
 *   type = vnd.android.document/directory   // DocumentsContract.Document.MIME_TYPE_DIR
 * ```
 *
 * 路径 → document URI 的映射只能在原生做（Dart 侧拿不到存储卷 ID 与真实
 * 挂载点），所以本类通过 `shiyin_music/folder` 通道对外提供服务。
 *
 * ## 已知限制（是 Android 的现状，不是本类的缺陷）
 *
 * - 应用专属目录（`Android/data/<包名>/…`，未自定义下载位置时的默认落点）
 *   在 Android 11+ 对包括 DocumentsUI 在内的其他应用完全不可见 → 直接返回
 *   [RESULT_APP_PRIVATE]，由 Dart 侧解释原因，而不是打开了却空空如也；
 * - 部分深度定制 ROM / 车机没有 DocumentsUI，或把文件管理器换成了不注册该
 *   filter 的自研应用 → 依次尝试目录 VIEW、SAF 目录选择器，仍失败则返回
 *   [RESULT_UNAVAILABLE]，由 Dart 侧给出路径与复制入口。
 */
object FolderLauncher {
    private const val TAG = "FolderLauncher"

    /** ExternalStorageProvider 的 authority（AOSP 固定值）。 */
    private const val EXTERNAL_STORAGE_AUTHORITY = "com.android.externalstorage.documents"

    /** 可移动存储（SD 卡）的 root id 就是卷 UUID，形如 `1A2B-3C4D`。 */
    private val VOLUME_ID_PATTERN = Regex("^[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}$")

    // 结果码：与 Dart 侧 FolderOpenOutcome 一一对应，改动需两边同步。
    const val RESULT_OPENED = "opened"
    const val RESULT_PICKER = "picker"
    const val RESULT_APP_PRIVATE = "appPrivate"
    const val RESULT_UNSUPPORTED = "unsupported"
    const val RESULT_UNAVAILABLE = "unavailable"

    /**
     * 把 [rawPath] 目录交给系统文件管理器；返回上列结果码之一，从不抛异常。
     *
     * 调用方需持有前台 Activity：[activity] 用于 startActivity（从
     * Application context 拉起隐式 intent 必须加 NEW_TASK，这里不需要）。
     */
    fun openDirectory(activity: Activity, rawPath: String): String {
        val path = normalizePath(rawPath) ?: return RESULT_UNSUPPORTED
        // 应用专属目录优先判定：它同样能映射成 document URI，但 Android 11+
        // 下 DocumentsUI 进不去 /Android/data，表现为"打开了却是空的"。
        if (isAppPrivate(activity, path)) {
            Log.d(TAG, "目标目录属于应用专属空间，交由 Dart 侧提示: $path")
            return RESULT_APP_PRIVATE
        }
        val documentUri = toDocumentUri(path)
        if (documentUri == null) {
            Log.d(TAG, "路径不在共享存储，无法映射为 document URI: $path")
            return RESULT_UNSUPPORTED
        }
        // 1) 系统文档浏览器直达目录（首选口径）。
        //    不加 FLAG_GRANT_*_URI_PERMISSION：这个 document URI 属于系统
        //    ExternalStorageProvider，本应用既没有它的授权、也无权转授，
        //    带了只会被 AMS 记一条 "Cannot grant uri"，反而增加不确定性；
        //    DocumentsUI 自带 MANAGE_DOCUMENTS，可以直接访问该 provider。
        val direct = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(documentUri, DocumentsContract.Document.MIME_TYPE_DIR)
        }
        if (startQuietly(activity, direct)) {
            Log.d(TAG, "已用系统文档浏览器定位到目录: $documentUri")
            return RESULT_OPENED
        }
        // 2) 兜底：SAF 目录选择器。它由系统文档浏览器提供，几乎总存在；
        //    EXTRA_INITIAL_URI（API 26+，本项目 minSdk 26）让它直接落在目标
        //    目录上，用户可当场浏览到文件。
        val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            putExtra(DocumentsContract.EXTRA_INITIAL_URI, documentUri)
        }
        if (startQuietly(activity, picker)) {
            Log.d(TAG, "已退化为系统目录选择器: $documentUri")
            return RESULT_PICKER
        }
        Log.w(TAG, "没有可承接的应用（车机/裁剪 ROM 常见）: $path")
        return RESULT_UNAVAILABLE
    }

    /**
     * 拉起 intent：没有接收方（ActivityNotFoundException）、权限或 URI 异常
     * 都只记日志，不向上抛——Dart 侧按结果码提示即可，不能让一次"打开目录"
     * 变成未捕获异常。
     */
    private fun startQuietly(activity: Activity, intent: Intent): Boolean =
        runCatching { activity.startActivity(intent) }
            .onFailure { Log.w(TAG, "拉起失败: ${intent.action}", it) }
            .isSuccess

    /** 去掉首尾空白与末尾分隔符；空路径返回 null。 */
    private fun normalizePath(raw: String): String? {
        var path = raw.trim()
        if (path.isEmpty()) return null
        while (path.length > 1 && path.endsWith('/')) path = path.dropLast(1)
        return path
    }

    /**
     * 路径 → ExternalStorageProvider 的 document URI；无法可靠映射时返回 null。
     *
     * 只认两种情况，避免"卷 ID 猜错 → 打开了错误目录"：
     * 1. 主存储（[Environment.getExternalStorageDirectory]，通常
     *    `/storage/emulated/0`）→ root id `primary`；
     * 2. 可移动存储 `/storage/<卷 UUID>/…` → root id 为该 UUID（大写）。
     *
     * 其余（`/mnt/...`、`/data/...`、厂商自定义挂载点）一律不猜，交给
     * Dart 侧走"复制路径"的收尾。
     */
    private fun toDocumentUri(path: String): Uri? {
        val primary = primaryStorageRoot()
        if (primary != null && path.startsWith("$primary/")) {
            return buildDocumentUri("primary", path.removePrefix("$primary/"))
        }
        val segments = path.trim('/').split('/')
        if (segments.size >= 3 &&
            segments[0] == "storage" &&
            VOLUME_ID_PATTERN.matches(segments[1])
        ) {
            return buildDocumentUri(
                segments[1].uppercase(),
                segments.drop(2).joinToString("/"),
            )
        }
        return null
    }

    /**
     * 拼 document URI：`DocumentsContract.buildDocumentUri` 会按路径段编码
     * docId，中文、空格、`/` 都不会破坏 URI（手拼字符串的旧实现就崩在
     * `primary:Download/音乐` 的斜杠上：`getDocumentId()` 只能取到
     * `primary:Download`）。
     */
    private fun buildDocumentUri(rootId: String, relativePath: String): Uri =
        DocumentsContract.buildDocumentUri(
            EXTERNAL_STORAGE_AUTHORITY,
            "$rootId:$relativePath",
        )

    @Suppress("DEPRECATION")
    private fun primaryStorageRoot(): String? =
        runCatching {
            Environment.getExternalStorageDirectory()?.absolutePath?.trimEnd('/')
        }.getOrNull()?.takeIf { it.isNotEmpty() }

    /**
     * 是否落在本应用的专属空间（`/data/data/<包名>`、
     * `/storage/<卷>/Android/data/<包名>` 等）。
     *
     * 这些路径其他应用（含 DocumentsUI）无权浏览；同目录下的其他应用数据
     * （`/Android/data/其他包名`、`/Android/obb/…`）在 Android 11+ 同样不可见，
     * 一并按"应用专属"处理。
     */
    private fun isAppPrivate(context: Context, path: String): Boolean {
        val normalized = "$path/"
        val ownDirs = listOfNotNull(
            context.filesDir?.absolutePath,
            context.cacheDir?.absolutePath,
            context.getExternalFilesDir(null)?.absolutePath,
            context.getExternalCacheDir()?.absolutePath,
        )
        if (ownDirs.any { normalized.startsWith(it.trimEnd('/') + "/") }) return true
        return normalized.contains("/Android/data/") || normalized.contains("/Android/obb/")
    }
}
