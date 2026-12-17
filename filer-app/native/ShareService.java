package com.chako.filer_app;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Environment;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;

import java.net.InetAddress;
import java.net.NetworkInterface;
import java.security.SecureRandom;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/**
 * 共有中だけ動く常駐サービス。
 * 通信がない間は端末を眠らせ、通信中と終わってから少しの間だけ起こしておく
 */
public class ShareService extends Service {
    public static final int PORT = 5077;
    private static volatile boolean running = false;
    private static volatile String error = "";
    private FmServer server;
    private PowerManager.WakeLock wake;
    private WifiManager.WifiLock wifi;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable wifiOff = () -> {
        if (wifi != null && wifi.isHeld()) wifi.release();
    };
    /** 続けて操作できるように、通信の後もこの時間は起きている */
    private static final long LINGER_MS = 60000;

    private final FmServer.Power power = new FmServer.Power() {
        @Override
        public void busy() {
            handler.removeCallbacks(wifiOff);
            wake.acquire();
            if (!wifi.isHeld()) wifi.acquire();
        }

        @Override
        public void idle() {
            wake.acquire(LINGER_MS); // 時間が来たら自動で離す
            handler.postDelayed(wifiOff, LINGER_MS - 5000);
        }
    };

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("share", Context.MODE_PRIVATE);
    }

    /** 合言葉（最初の1回だけ作る。まぎらわしい文字は使わない） */
    private static synchronized String key(Context c) {
        String k = prefs(c).getString("key", "");
        if (k.isEmpty()) {
            String chars = "abcdefghjkmnpqrstuvwxyz23456789";
            SecureRandom r = new SecureRandom();
            StringBuilder b = new StringBuilder();
            for (int i = 0; i < 10; i++) b.append(chars.charAt(r.nextInt(chars.length())));
            k = b.toString();
            prefs(c).edit().putString("key", k).apply();
        }
        return k;
    }

    private static String tailscaleIp() {
        try {
            for (NetworkInterface n : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                for (InetAddress a : Collections.list(n.getInetAddresses())) {
                    if (FmServer.isTailscale(a)) return a.getHostAddress();
                }
            }
        } catch (Exception ignored) {
        }
        return "";
    }

    public static Map<String, Object> info(Context c) {
        Map<String, Object> m = new HashMap<>();
        m.put("running", running);
        m.put("key", key(c));
        m.put("ip", tailscaleIp());
        m.put("error", error);
        return m;
    }

    public static void start(Context c) {
        error = "";
        Intent i = new Intent(c, ShareService.class);
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i);
        else c.startService(i);
    }

    public static void stop(Context c) {
        c.stopService(new Intent(c, ShareService.class));
        running = false;
    }

    private Notification notification() {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE);
        Notification.Builder b;
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager.class).createNotificationChannel(
                    new NotificationChannel("share", "ストレージの共有", NotificationManager.IMPORTANCE_LOW));
            b = new Notification.Builder(this, "share");
        } else {
            b = new Notification.Builder(this);
        }
        return b.setContentTitle("ストレージを共有中")
                .setContentText("止めるには、アプリの設定で共有をオフにします")
                .setSmallIcon(android.R.drawable.stat_sys_upload_done)
                .setContentIntent(open)
                .setOngoing(true)
                .build();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(1, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            } else {
                startForeground(1, notification());
            }
            if (server == null) {
                FmServer s = new FmServer(Environment.getExternalStorageDirectory(), key(this), false);
                wake = ((PowerManager) getSystemService(POWER_SERVICE)).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "filer:share");
                wake.setReferenceCounted(false);
                wifi = ((WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE))
                        .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "filer:share");
                wifi.setReferenceCounted(false);
                s.setPower(power);
                s.setThumbs(new FmServer.Thumbs() {
                    @Override
                    public byte[] make(java.io.File f) {
                        return Thumbs.make(f);
                    }
                });
                s.start(PORT);
                server = s;
            }
            running = true;
        } catch (Exception e) {
            error = String.valueOf(e.getMessage());
            stopSelf();
            return START_NOT_STICKY;
        }
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        if (server != null) server.stop();
        server = null;
        handler.removeCallbacks(wifiOff);
        if (wake != null && wake.isHeld()) wake.release();
        if (wifi != null && wifi.isHeld()) wifi.release();
        running = false;
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
