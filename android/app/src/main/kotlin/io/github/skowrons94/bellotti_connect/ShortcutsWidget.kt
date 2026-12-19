package io.github.skowrons94.bellotti_connect

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONArray

/** Home screen widget: the DAQs read last, and up to six buttons (pages
 *  such as WebDAQ, and Files), written by the app (lib/shortcuts.dart). A
 *  tap opens the app and runs it. */
class ShortcutsWidget : HomeWidgetProvider() {
    private val buttons = intArrayOf(R.id.b0, R.id.b1, R.id.b2, R.id.b3, R.id.b4, R.id.b5)

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val items = try {
            JSONArray(widgetData.getString("items", "[]") ?: "[]")
        } catch (e: Exception) {
            JSONArray()
        }
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.shortcuts_widget)
            views.setOnClickPendingIntent(R.id.title, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            views.setViewVisibility(R.id.empty, if (items.length() == 0) View.VISIBLE else View.GONE)
            // The DAQs read last (lib/shortcuts.dart); a tap opens the app.
            val state = widgetData.getString("state", "") ?: ""
            views.setTextViewText(R.id.state, state)
            views.setViewVisibility(R.id.state, if (state.isEmpty()) View.GONE else View.VISIBLE)
            views.setOnClickPendingIntent(R.id.state, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            for (i in buttons.indices) {
                val b = buttons[i]
                if (i < items.length()) {
                    val item = items.getJSONObject(i)
                    views.setTextViewText(b, item.optString("t"))
                    views.setViewVisibility(b, View.VISIBLE)
                    val uri = Uri.parse("bellotticonnect://run").buildUpon().appendQueryParameter("a", item.optString("a")).build()
                    views.setOnClickPendingIntent(b, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, uri))
                } else {
                    views.setViewVisibility(b, View.GONE)
                }
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
