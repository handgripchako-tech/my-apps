/*
 * 音量を揃えて書き出す形式(.dew/.bfm/.agb)を、作りながら書くための部品。
 * 曲の長さ(total)が先に分かれば、見出しを先に書いて少しずつ追記する（アプリは途中から鳴らせる）。
 * 音量の倍率は曲全体の最大値で決まるので、前回の値が <曲>.gain にあればそれを使う（出力は一括と同じ）。
 * 無ければ最初の20秒から見積もる。total=0 のときは最後にまとめて書く（従来どおり）。
 */
#ifndef WAVSINK_H
#define WAVSINK_H
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "render.h"

typedef struct {
    FILE *f;
    long total, done, scanned;
    int sr, gba, started, estimated;
    double g, peak;
    char cache[2100];
    long srcsize;
} WavSink;

static void ws_header(FILE *f, int sr, long frames) {
    uint32_t data = (uint32_t)(frames * 4), v;
    uint16_t s;
#define WS4(x) v = (x); fwrite(&v, 4, 1, f)
#define WS2(x) s = (x); fwrite(&s, 2, 1, f)
    fwrite("RIFF", 1, 4, f); WS4(36 + data); fwrite("WAVEfmt ", 1, 8, f); WS4(16); WS2(1); WS2(2);
    WS4(sr); WS4(sr * 4); WS2(4); WS2(16); fwrite("data", 1, 4, f); WS4(data);
#undef WS4
#undef WS2
}

/* gba=1 は GBA の音量の決め方、0 は PS1(.dew/.bfm) の決め方 */
static double ws_gain_of(const WavSink *w, double peak) {
    if (w->gba) return 0.89 / peak;
    { float p = (float)peak; float g = 29000.f / p; if (g > 8) g = 8; return g; }
}

static int ws_open(WavSink *w, const char *src, const char *path, int sr, long total, int gba) {
    memset(w, 0, sizeof *w);
    w->sr = sr; w->total = total; w->gba = gba;
    w->peak = gba ? 1e-9 : 1;
    snprintf(w->cache, sizeof w->cache, "%s.gain", src);
    { FILE *s = fopen(src, "rb"); if (s) { fseek(s, 0, SEEK_END); w->srcsize = ftell(s); fclose(s); } }
    w->f = fopen(path, "wb");
    if (!w->f) return 2;
    if (total > 0) {
        FILE *c = fopen(w->cache, "r");
        if (c) {
            long size; double g;
            if (fscanf(c, "%ld %lf", &size, &g) == 2 && size == w->srcsize && g > 0) { w->g = g; w->started = 1; }
            fclose(c);
        }
        ws_header(w->f, sr, total);
        fflush(w->f);
    }
    return 0;
}

static void ws_write(WavSink *w, const float *b, long from, long to) {
    int16_t pcm[2048];
    long i = from;
    while (i < to) {
        int n = 0;
        for (; i < to && n < 1024; i++, n++) {
            int c;
            for (c = 0; c < 2; c++) {
                double x = w->gba ? b[2 * i + c] * w->g * 32767 : (float)(b[2 * i + c] * (float)w->g);
                if (w->estimated) { /* 見積もりより大きい音は、やわらかく抑える */
                    if (x > 28000) x = 28000 + 4700 * tanh((x - 28000) / 4700);
                    else if (x < -28000) x = -28000 - 4700 * tanh((-x - 28000) / 4700);
                }
                if (x > 32767) x = 32767;
                if (x < -32768) x = -32768;
                pcm[n * 2 + c] = w->gba ? (int16_t)lrint(x) : (int16_t)x;
            }
        }
        fwrite(pcm, 4, n, w->f);
    }
}

/* b は曲の頭からの全部。n フレームまでできた。final=1 で仕上げ */
static int ws_pump(WavSink *w, const float *b, long n, int final) {
    long i;
    if (w->total <= 0 && !final) return 0;
    for (i = 2 * w->scanned; i < 2 * n; i++)
        if (fabsf(b[i]) > w->peak) w->peak = fabsf(b[i]);
    w->scanned = n;
    if (w->total <= 0) { /* まとめて書く */
        w->g = ws_gain_of(w, w->peak);
        ws_header(w->f, w->sr, n);
        ws_write(w, b, 0, n);
        return 0;
    }
    if (!w->started) {
        if (n < (long)w->sr * 20 && !final) return 0;
        w->g = ws_gain_of(w, w->peak);
        if (!final) { w->g *= 0.95; w->estimated = 1; }
        w->started = 1;
    }
    if (n > w->total) n = w->total;
    ws_write(w, b, w->done, n);
    w->done = n;
    fflush(w->f);
    return 0;
}

/* ok=0 は打ち切り。成功したら 0 */
static int ws_close(WavSink *w, int ok) {
    int bad;
    if (ok && w->total > 0) {
        static const int16_t zero[2] = {0, 0};
        for (; w->done < w->total; w->done++) fwrite(zero, 4, 1, w->f);
    }
    bad = ferror(w->f);
    bad |= fclose(w->f);
    if (ok && !bad) { /* 次からは一括と同じ倍率で鳴らせるように覚える */
        FILE *c = fopen(w->cache, "w");
        if (c) { fprintf(c, "%ld %.17g\n", w->srcsize, ws_gain_of(w, w->peak)); fclose(c); }
    }
    return bad ? 2 : 0;
}
#endif
