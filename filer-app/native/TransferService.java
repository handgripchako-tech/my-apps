package com.chako.filer_app;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;

/**
 * コピー・移動の間だけ動く常駐サービス。
 * 転送そのものはアプリ側が行い、ここは「止められないようにする」と「通知」の係
 */
public class TransferService extends Service {
    private static final String STOP = "stop";
    private static final String CANCEL = "cancel";
    private static final int ID = 2;
    private static final int DONE_ID = 3;

    private static volatile boolean running = false;
    private static volatile boolean cancel = false;
    private static String title = "転送中";
    private static String text = "";
    private static int percent = -1;

    private PowerManager.WakeLock wake;
    private WifiManager.WifiLock wifi;

    public static void start(Context c, String t) {
        title = t;
        text = "準備中…";
        percent = -1;
        cancel = false;
        running = true;
        Intent i = new Intent(c, TransferService.class);
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i);
        else c.startService(i);
    }

    /** 通知を書き換える。通知の「中止」が押されていたら true */
    public static boolean update(Context c, String t, String x, int p) {
        title = t;
        text = x;
        percent = p;
        if (running) manager(c).notify(ID, notification(c));
        return cancel;
    }

    /** more なら次の転送があるので動いたままにする。show なら結果の通知を残す */
    public static void end(Context c, String t, String x, boolean show, boolean more) {
        if (show) done(c, t, x);
        if (more || !running) return;
        running = false;
        c.startService(new Intent(c, TransferService.class).setAction(STOP));
    }

    /** アプリが閉じられて転送が続けられないとき */
    public static void abort(Context c) {
        if (!running) return;
        running = false;
        done(c, title + ": 中断しました", "アプリが閉じられました。残りを確認してください");
        c.stopService(new Intent(c, TransferService.class));
    }

    public static boolean isRunning() {
        return running;
    }

    private static NotificationManager manager(Context c) {
        NotificationManager m = c.getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 26) {
            m.createNotificationChannel(new NotificationChannel("xfer", "転送の進み具合", NotificationManager.IMPORTANCE_LOW));
            m.createNotificationChannel(new NotificationChannel("xfer_done", "転送の結果", NotificationManager.IMPORTANCE_DEFAULT));
        }
        return m;
    }

    @SuppressWarnings("deprecation")
    private static Notification.Builder builder(Context c, String channel) {
        Notification.Builder b = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(c, channel)
                : new Notification.Builder(c);
        Intent open = c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
        b.setContentIntent(PendingIntent.getActivity(c, 0, open, PendingIntent.FLAG_IMMUTABLE));
        return b;
    }

    @SuppressWarnings("deprecation")
    private static Notification notification(Context c) {
        PendingIntent stop = PendingIntent.getService(c, 1,
                new Intent(c, TransferService.class).setAction(CANCEL), PendingIntent.FLAG_IMMUTABLE);
        return builder(c, "xfer")
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(100, Math.max(percent, 0), percent < 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .addAction(new Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, "中止", stop).build())
                .build();
    }

    private static void done(Context c, String t, String x) {
        NotificationManager m = manager(c);
        m.notify(DONE_ID, builder(c, "xfer_done")
                .setSmallIcon(android.R.drawable.stat_sys_upload_done)
                .setContentTitle(t)
                .setContentText(x)
                .setAutoCancel(true)
                .build());
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        manager(this);
        // 起動のたびに、まず前面に出す（出さないまま止めると落ちる）
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(ID, notification(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        } else {
            startForeground(ID, notification(this));
        }
        String a = intent == null ? STOP : intent.getAction();
        if (CANCEL.equals(a)) cancel = true;
        // 止める指示の後に次の転送が始まっていたら、止めない
        if (!running) {
            stopForeground(true);
            stopSelf();
            return START_NOT_STICKY;
        }
        if (wake == null) {
            wake = ((PowerManager) getSystemService(POWER_SERVICE)).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "filer:xfer");
            wake.setReferenceCounted(false);
            wake.acquire(12 * 60 * 60 * 1000L);
            wifi = ((WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE))
                    .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "filer:xfer");
            wifi.setReferenceCounted(false);
            wifi.acquire();
        }
        return START_NOT_STICKY;
    }

    @Override
    public void onTaskRemoved(Intent rootIntent) {
        abort(this);
    }

    @Override
    public void onDestroy() {
        if (wake != null && wake.isHeld()) wake.release();
        if (wifi != null && wifi.isHeld()) wifi.release();
        wake = null;
        wifi = null;
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
