package cc.enthusjast.notifai_mobile

import android.app.Activity
import android.app.SearchManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import android.provider.CalendarContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.time.LocalDate
import java.time.ZoneOffset

class ShortcutActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (intent.action in listOf("$packageName.search", "$packageName.calendar", "$packageName.favorites")) {
            startActivity(Intent(this, MainActivity::class.java).apply {
                action = this@ShortcutActivity.intent.action
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            })
        }
        finish()
    }
}

class DesktopBridge(private val activity: MainActivity) {
    private val pending = ArrayDeque<String>()
    private var channel: MethodChannel? = null

    fun receive(intent: Intent, deliver: Boolean): Boolean {
        val pkg = activity.packageName
        val entry = when (intent.action) {
            Intent.ACTION_SEND -> {
                val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
                if (intent.type == "text/plain" && !intent.hasExtra(Intent.EXTRA_STREAM) &&
                    text != null && text.length <= 16384) "share:$text" else "invalid"
            }
            Intent.ACTION_SEARCH -> "search:" + intent.getStringExtra(SearchManager.QUERY).orEmpty().take(101)
            "$pkg.search" -> "search"
            "$pkg.calendar" -> "calendar"
            "$pkg.favorites" -> "favorites"
            else -> return false
        }
        // Do not let app_links reinterpret an ACTION_SEND data URI as a deep link.
        if (deliver && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            if (pending.size == 8) pending.removeFirst()
            pending.addLast(entry)
            channel?.invokeMethod("available", null)
        }
        return true
    }

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "notifai/desktop").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "drain" -> {
                        result.success(pending.toList())
                        pending.clear()
                    }
                    "hasWidget" -> result.success(DeadlineWidget.installed(activity))
                    "deadline" -> {
                        DeadlineWidget.publish(activity, call.arguments<String>().orEmpty())
                        result.success(null)
                    }
                    "calendar" -> calendar(call, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun calendar(call: MethodCall, result: MethodChannel.Result) {
        // CalendarContract all-day boundaries are UTC midnights, not device midnights.
        fun midnight(key: String) = LocalDate.parse(call.argument<String>(key)!!)
            .atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        val draft = Intent(Intent.ACTION_INSERT, CalendarContract.Events.CONTENT_URI).apply {
            putExtra(CalendarContract.Events.TITLE, call.argument<String>("title"))
            putExtra(CalendarContract.Events.DESCRIPTION, call.argument<String>("link"))
            putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, true)
            putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, midnight("date"))
            putExtra(CalendarContract.EXTRA_EVENT_END_TIME, midnight("nextDate"))
        }
        try {
            activity.startActivity(draft)
            result.success(null)
        } catch (_: ActivityNotFoundException) {
            result.error("unavailable", null, null)
        } catch (_: SecurityException) {
            result.error("unavailable", null, null)
        }
    }
}
