package com.example.hatchi

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.BitmapFactory
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Home-screen widget: live snapshot of the on-chain pet. */
class HatchiWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { widgetId ->
            val views = RemoteViews(context.packageName, R.layout.hatchi_widget).apply {
                widgetData.getString("petImage", null)?.let { path ->
                    BitmapFactory.decodeFile(path)?.let { bmp ->
                        setImageViewBitmap(R.id.widget_pet, bmp)
                    }
                }
                setTextViewText(R.id.widget_name, widgetData.getString("petName", "Hatchi"))
                setTextViewText(R.id.widget_stage, widgetData.getString("petStage", "on-chain pet"))
                setProgressBar(R.id.widget_hunger, 100, widgetData.getInt("hunger", 0), false)
                setProgressBar(R.id.widget_happiness, 100, widgetData.getInt("happiness", 0), false)
                setProgressBar(R.id.widget_energy, 100, widgetData.getInt("energy", 0), false)

                context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                    val pending = PendingIntent.getActivity(
                        context, 0, it,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    )
                    setOnClickPendingIntent(R.id.widget_root, pending)
                }
            }
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }
}
