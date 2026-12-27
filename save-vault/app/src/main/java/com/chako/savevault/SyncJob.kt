package com.chako.savevault

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import kotlin.concurrent.thread

/** ネットがある時に1時間ごとを目安に送る。つながらなければ次回 */
class SyncJob : JobService() {
    override fun onStartJob(p: JobParameters): Boolean {
        thread {
            try { Vault.sync(this) } catch (_: Exception) {}
            jobFinished(p, false)
        }
        return true
    }

    override fun onStopJob(p: JobParameters) = false

    companion object {
        fun schedule(c: Context) {
            val js = c.getSystemService(JobScheduler::class.java)
            if (js.getPendingJob(1) != null) return
            js.schedule(
                JobInfo.Builder(1, ComponentName(c, SyncJob::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPeriodic(60 * 60 * 1000L)
                    .setPersisted(true)
                    .build()
            )
        }
    }
}
