package com.yutan123.skytide

import android.content.Context

/** Persist Dart's next eligible summary wake using the existing alarm/worker pair. */
object TideMemoryReviewTasks {
    @Synchronized
    fun schedule(context: Context, botId: String, at: Long?, handledAt: Long? = null): Boolean {
        val id = "chat_memory:$botId"
        val previous = TideStore.open(context).use { db ->
            TideStore.rows(db, "SELECT trigger_time FROM background_tasks WHERE task_id=? AND enabled=1", id)
                .firstOrNull()?.optLong("trigger_time")
        }
        if (handledAt != null && previous != handledAt) return true
        if (at == null) {
            // Foreground scans can race a newer delivery. Only the worker for the
            // actual deadline retires it, after checking current conditions.
            if (handledAt != null) {
                TideStore.open(context).use { db ->
                    db.execSQL("UPDATE background_tasks SET enabled=0 WHERE task_id=? AND trigger_time=?", arrayOf(id, handledAt))
                }
                // Do not cancel work by tag: that includes the running worker.
                TideAlarmScheduler.cancel(context, id)
            }
            return true
        }
        val deadline = maxOf(System.currentTimeMillis() + 1000, at)
        if (handledAt == null && previous != null && previous <= deadline) return true
        return TideMasterScheduler.registerTask(context, id, "MEMORY_REVIEW", botId, deadline, false)
    }
}
