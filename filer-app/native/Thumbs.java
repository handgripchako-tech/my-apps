package com.chako.filer_app;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.MediaMetadataRetriever;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.util.Locale;

/** 画像・動画の小さな絵（JPEG）を作る。アプリの画面と、サブ機の共有の両方で使う */
public class Thumbs {
    private static final int SIZE = 400;

    public static synchronized byte[] make(File f) {
        String n = f.getName().toLowerCase(Locale.ROOT);
        try {
            Bitmap b = n.matches(".*\\.(jpg|jpeg|png|gif|webp|bmp|heic|heif)") ? image(f)
                    : n.matches(".*\\.(mp4|mkv|avi|mov|webm|3gp|ts|m4v|wmv|flv)") ? video(f) : null;
            if (b == null) return null;
            int w = b.getWidth(), h = b.getHeight(), big = Math.max(w, h);
            if (big > SIZE) b = Bitmap.createScaledBitmap(b, Math.max(1, w * SIZE / big), Math.max(1, h * SIZE / big), true);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            b.compress(Bitmap.CompressFormat.JPEG, 80, out);
            return out.toByteArray();
        } catch (Exception | OutOfMemoryError e) {
            return null;
        }
    }

    private static Bitmap image(File f) {
        BitmapFactory.Options o = new BitmapFactory.Options();
        o.inJustDecodeBounds = true;
        BitmapFactory.decodeFile(f.getPath(), o);
        int s = 1;
        while (Math.max(o.outWidth, o.outHeight) / (s * 2) >= SIZE) s *= 2;
        o = new BitmapFactory.Options();
        o.inSampleSize = s;
        return BitmapFactory.decodeFile(f.getPath(), o);
    }

    private static Bitmap video(File f) throws Exception {
        MediaMetadataRetriever m = new MediaMetadataRetriever();
        try {
            m.setDataSource(f.getPath());
            Bitmap b = m.getFrameAtTime(3000000);
            return b != null ? b : m.getFrameAtTime(0);
        } finally {
            m.release();
        }
    }
}
