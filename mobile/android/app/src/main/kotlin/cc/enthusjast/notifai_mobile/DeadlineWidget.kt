package cc.enthusjast.notifai_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import java.time.LocalDate

class DeadlineWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context, manager, ids)
    }

    companion object {
        private fun ids(context: Context) = AppWidgetManager.getInstance(context)
            .getAppWidgetIds(ComponentName(context, DeadlineWidget::class.java))

        fun installed(context: Context) = ids(context).isNotEmpty()

        fun publish(context: Context, date: String) {
            context.getSharedPreferences("desktop", Context.MODE_PRIVATE).edit()
                .putString("date", date).putString("day", LocalDate.now().toString()).apply()
            render(context, AppWidgetManager.getInstance(context), ids(context))
        }

        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
            val snapshot = context.getSharedPreferences("desktop", Context.MODE_PRIVATE)
            val today = LocalDate.now().toString()
            val date = snapshot.getString("date", "").orEmpty()
            val label = when {
                today != snapshot.getString("day", "") -> context.getString(R.string.widget_open)
                date.isEmpty() -> context.getString(R.string.widget_empty)
                date < today -> context.getString(R.string.widget_open)
                else -> date
            }
            val open = Intent(context, MainActivity::class.java).setAction(context.packageName + ".calendar")
            val views = RemoteViews(context.packageName, R.layout.deadline_widget)
            views.setTextViewText(R.id.widget_deadline, label)
            views.setOnClickPendingIntent(R.id.widget_calendar, PendingIntent.getActivity(
                context, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            manager.updateAppWidget(ids, views)
        }
    }
}
