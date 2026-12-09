package shiyin.famlife.top

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.media.AudioManager
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.LayoutInflater
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import kotlin.math.roundToInt

/**
 * 状态栏悬浮歌词（issue #45）：贴在屏幕顶部的一条歌词，类似 QQ 音乐的
 * 「状态栏歌词」。
 *
 * 与 [LyricsOverlayService]（桌面歌词）**完全独立**，可以同时开启：
 * - 不强制前台服务、不挂常驻通知：播放期间进程由 audio_service 的前台服务
 *   保活（暂停时它也保持前台，见 androidStopForegroundOnPause=false），
 *   本服务只是同进程里的一个窗口宿主，没有第二张通知。
 * - 窗口用 TYPE_APPLICATION_OVERLAY + FLAG_LAYOUT_IN_SCREEN 贴到状态栏
 *   区域；默认 FLAG_NOT_TOUCHABLE（纯展示，不挡下拉状态栏），只有开启
 *   「点击播放暂停」后才接收触摸。
 * - 设置全部由 Flutter 侧持有并随 intent 下发（这里没有可交互的设置 UI），
 *   原生不落盘，避免两套真相。
 */
class StatusBarLyricsService : Service() {
    companion object {
        private const val TAG = "StatusBarLyrics"

        const val ACTION_UPDATE = "shiyin.famlife.top.SB_UPDATE"
        const val ACTION_UPDATE_SETTINGS = "shiyin.famlife.top.SB_UPDATE_SETTINGS"
        const val ACTION_HIDE = "shiyin.famlife.top.SB_HIDE"

        const val EXTRA_TEXT = "text"
        const val EXTRA_TAP_TO_TOGGLE = "tap_to_toggle"
        const val EXTRA_ALIGNMENT = "alignment"
        const val EXTRA_OFFSET_X = "offset_x"
        const val EXTRA_OFFSET_Y = "offset_y"
        const val EXTRA_WIDTH = "width"
        const val EXTRA_TEXT_OPACITY = "text_opacity"
        const val EXTRA_FONT_SIZE = "font_size"
        const val EXTRA_TEXT_COLOR = "text_color"
    }

    private var windowManager: WindowManager? = null
    private var rootView: View? = null
    private var lyricView: TextView? = null
    private var layoutParams: WindowManager.LayoutParams? = null
    private var isShowing = false

    // 最近一次下发的设置（Flutter 是唯一真相源，这里只缓存用于窗口重建）。
    private var text = ""
    private var tapToToggle = false
    private var alignment = "center"
    private var offsetXDp = 0f
    private var offsetYDp = 40f
    private var widthDp = 320f
    private var textOpacity = 1f
    private var fontSizeSp = 16f
    private var textColor = 0xFFFFFFFF.toInt()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_UPDATE -> {
                readSettings(intent)
                text = intent.getStringExtra(EXTRA_TEXT) ?: ""
                ensureShown()
                apply()
            }
            ACTION_UPDATE_SETTINGS -> {
                readSettings(intent)
                apply()
            }
            ACTION_HIDE -> hide()
        }
        return START_NOT_STICKY
    }

    private fun readSettings(intent: Intent) {
        tapToToggle = intent.getBooleanExtra(EXTRA_TAP_TO_TOGGLE, tapToToggle)
        alignment = intent.getStringExtra(EXTRA_ALIGNMENT) ?: alignment
        offsetXDp = intent.getFloatExtra(EXTRA_OFFSET_X, offsetXDp)
        offsetYDp = intent.getFloatExtra(EXTRA_OFFSET_Y, offsetYDp)
        widthDp = intent.getFloatExtra(EXTRA_WIDTH, widthDp)
        textOpacity = intent.getFloatExtra(EXTRA_TEXT_OPACITY, textOpacity)
        fontSizeSp = intent.getFloatExtra(EXTRA_FONT_SIZE, fontSizeSp)
        val color = intent.getIntExtra(EXTRA_TEXT_COLOR, textColor)
        textColor = color
    }

    private fun ensureShown() {
        if (isShowing) return
        if (!Settings.canDrawOverlays(this)) {
            Log.w(TAG, "缺少悬浮窗权限，状态栏歌词不展示")
            return
        }
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        rootView = LayoutInflater.from(this)
            .inflate(R.layout.overlay_status_bar_lyrics, null)
        lyricView = rootView?.findViewById(R.id.sb_lyric)
        // 跑马灯需要 selected 态（无焦点窗口不会自动触发）。
        lyricView?.isSelected = true
        rootView?.setOnClickListener {
            // 直接派发媒体键：由 audio_service 的 MediaSession 回调在
            // Dart 侧执行播放/暂停，不依赖 MainActivity 是否存活
            // （后台播放时 Activity 可能已被系统回收）。
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            audioManager.dispatchMediaKeyEvent(
                KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            )
            audioManager.dispatchMediaKeyEvent(
                KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            )
        }
        layoutParams = WindowManager.LayoutParams(
            windowWidthPx(),
            WindowManager.LayoutParams.WRAP_CONTENT,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            },
            buildWindowFlags(),
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = windowX()
            y = dp(offsetYDp)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                // 允许伸进刘海/挖孔区，否则贴顶会被裁掉一截。
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        try {
            windowManager?.addView(rootView, layoutParams)
            isShowing = true
        } catch (e: Exception) {
            Log.w(TAG, "addView 失败: ${e.message}")
            rootView = null
            lyricView = null
            layoutParams = null
        }
    }

    private fun buildWindowFlags(): Int {
        var flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        flags = if (tapToToggle) {
            // 可点但不要模态：不阻挡窗口之外的任何事件。
            flags or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        } else {
            // 纯展示：整条穿透，绝不影响下拉状态栏。
            flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        }
        return flags
    }

    private fun apply() {
        val lp = layoutParams ?: return
        lp.width = windowWidthPx()
        lp.x = windowX()
        lp.y = dp(offsetYDp)
        lp.flags = buildWindowFlags()
        try {
            windowManager?.updateViewLayout(rootView, lp)
        } catch (_: Exception) {
        }
        lyricView?.apply {
            text = this@StatusBarLyricsService.text
            setTextSize(TypedValue.COMPLEX_UNIT_SP, fontSizeSp)
            setTextColor(withOpacity(textColor, textOpacity))
            gravity = if (alignment == "left") {
                Gravity.START or Gravity.CENTER_VERTICAL
            } else {
                Gravity.CENTER_HORIZONTAL or Gravity.CENTER_VERTICAL
            }
        }
    }

    private fun hide() {
        if (isShowing) {
            try {
                windowManager?.removeView(rootView)
            } catch (_: Exception) {
            }
        }
        rootView = null
        lyricView = null
        layoutParams = null
        isShowing = false
        stopSelf()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // 横竖屏切换后屏幕宽度变化：重新钳制窗口宽度与位置。
        if (isShowing) apply()
    }

    override fun onDestroy() {
        if (isShowing) {
            try {
                windowManager?.removeView(rootView)
            } catch (_: Exception) {
            }
        }
        isShowing = false
        super.onDestroy()
    }

    /** 窗口宽度：dp 换算后钳在屏幕内，避免宽度滑杆把歌词拉出屏幕。 */
    private fun windowWidthPx(): Int = dp(widthDp)
        .coerceIn(1, resources.displayMetrics.widthPixels)

    /**
     * 窗口横向位置：居中对齐时先把窗口在屏幕上居中，再用「左右」偏移微调；
     * 居左时才把偏移当作绝对左边距。否则默认 320dp 宽的窗口贴左，文字即使
     * 在窗口内居中，视觉上也偏左。
     */
    private fun windowX(): Int {
        val width = windowWidthPx()
        return if (alignment == "center") {
            ((resources.displayMetrics.widthPixels - width) / 2f + dp(offsetXDp))
                .roundToInt()
        } else {
            dp(offsetXDp)
        }
    }

    private fun dp(value: Float): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP,
        value,
        resources.displayMetrics,
    ).roundToInt()

    private fun withOpacity(color: Int, opacity: Float): Int {
        val alpha = (Color.alpha(color) * opacity.coerceIn(0f, 1f)).roundToInt()
        return Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))
    }
}
