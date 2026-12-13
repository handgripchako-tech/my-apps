// ファミコン(.nsf) と スーファミ(.spc) の曲を game-music-emu で WAV にする。
// アプリでは1曲=1ファイル。曲が複数入った .nsf は、見出しの「開始曲番号」を変えた写しを曲ごとに作る。
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>
#include "gme/gme.h"

#define API extern "C" __attribute__((visibility("default")))

typedef std::vector<uint8_t> Bytes;

static bool read_all(const char *path, Bytes &out) {
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    bool ok = n > 0 && n < 16 * 1024 * 1024;
    if (ok) {
        out.resize(n);
        ok = fread(out.data(), 1, n, f) == (size_t)n;
    }
    fclose(f);
    return ok;
}

static bool is_nsf(const Bytes &d) { return d.size() > 128 && !memcmp(d.data(), "NESM\x1a", 5); }

static Music_Emu *open_song(const Bytes &d, int rate, int *track) {
    Music_Emu *emu = NULL;
    if (gme_open_data(d.data(), (long)d.size(), &emu, rate)) return NULL;
    int n = gme_track_count(emu);
    *track = is_nsf(d) ? d[7] - 1 : 0;
    if (*track < 0 || *track >= n) *track = 0;
    if (gme_start_track(emu, *track)) {
        gme_delete(emu);
        return NULL;
    }
    return emu;
}

static int probe(const char *path, char *title, char *compo) {
    if (title) title[0] = 0;
    if (compo) compo[0] = 0;
    Bytes d;
    int track;
    if (!read_all(path, d)) return 0;
    Music_Emu *emu = open_song(d, 44100, &track);
    if (!emu) return 0;
    gme_delete(emu);
    return 1;
}

static void le(FILE *f, uint32_t v, int n) {
    for (int i = 0; i < n; i++) fputc((v >> (8 * i)) & 255, f);
}

// 長さの情報がない曲は120秒。途中で鳴り終わる曲（ジングル）はそこで終わる
static int to_wav(const char *path, const char *wav, int rate, int fade_sec) {
    Bytes d;
    int track;
    if (!read_all(path, d)) return 1;
    Music_Emu *emu = open_song(d, rate, &track);
    if (!emu) return 1;
    int ms = 120000;
    gme_info_t *info = NULL;
    if (!gme_track_info(emu, &info, track) && info) {
        if (info->length > 0) ms = info->length;
        else if (info->intro_length + info->loop_length > 0) ms = info->intro_length + info->loop_length * 2;
        gme_free_info(info);
    }
    if (ms > 600000) ms = 600000;
    gme_set_fade_msecs(emu, ms, fade_sec * 1000);

    std::vector<short> pcm;
    size_t max = (size_t)((ms + fade_sec * 1000) / 1000.0 * rate) * 2;
    short buf[4096];
    while (pcm.size() < max && !gme_track_ended(emu)) {
        if (gme_play(emu, 4096, buf)) break;
        pcm.insert(pcm.end(), buf, buf + 4096);
    }
    gme_delete(emu);
    // 末尾の無音は切る
    size_t n = pcm.size();
    while (n >= 2 && pcm[n - 1] == 0 && pcm[n - 2] == 0) n -= 2;
    if (n < 2) return 1;

    FILE *f = fopen(wav, "wb");
    if (!f) return 2;
    uint32_t bytes = (uint32_t)(n * 2);
    fwrite("RIFF", 1, 4, f);
    le(f, 36 + bytes, 4);
    fwrite("WAVEfmt ", 1, 8, f);
    le(f, 16, 4); le(f, 1, 2); le(f, 2, 2); le(f, rate, 4); le(f, rate * 4, 4); le(f, 4, 2); le(f, 16, 2);
    fwrite("data", 1, 4, f);
    le(f, bytes, 4);
    bool ok = fwrite(pcm.data(), 2, n, f) == n;
    if (fclose(f)) ok = false;
    return ok ? 0 : 2;
}

// 魔神英雄伝ワタル外伝(FC)の ROM から .nsf を組み立てる。
// 音の処理と曲データはバンク13($8000 初期化 / $8003 毎フレーム / $8006 曲指定)、曲テーブルは $89E4。
static bool nsf_from_rom(const Bytes &rom, Bytes &nsf) {
    static const uint8_t sig[] = {0x4C, 0x68, 0x81, 0x4C, 0xB8, 0x81, 0xC9, 0x80};
    const size_t at = 16 + 13 * 0x4000;
    if (rom.size() < 16 + 16 * 0x4000 || memcmp(rom.data(), "NES\x1a", 4)) return false;
    const uint8_t *bank = rom.data() + at;
    if (memcmp(bank, sig, sizeof sig)) return false;

    Bytes songs;
    for (int i = 0; i < (0x8A62 - 0x89E4) / 2; i++) {
        int p = bank[0x9E4 + 2 * i] | bank[0x9E5 + 2 * i] << 8;
        if (p >= 0x8A00 && p < 0xBFF0 && (bank[p - 0x8000 + 1] & 0x80)) songs.push_back(i);  // bit7 = BGM
    }
    if (songs.empty()) return false;

    nsf.assign(128, 0);
    memcpy(nsf.data(), "NESM\x1a", 5);
    nsf[5] = 1;
    nsf[6] = (uint8_t)songs.size();
    nsf[7] = 1;
    nsf[0x09] = 0x80;  // 読み込み $8000
    nsf[0x0B] = 0xC0;  // 初期化 $C000
    nsf[0x0C] = 0x03;
    nsf[0x0D] = 0x80;  // 再生 $8003
    nsf[0x6E] = 0xFF;
    nsf[0x6F] = 0x40;  // NTSC 16639us
    nsf.insert(nsf.end(), bank, bank + 0x4000);
    // $C000: A=何曲目 → 初期化して、表で引いた曲番号を指定
    static const uint8_t stub[] = {0x48, 0x20, 0x00, 0x80, 0x68, 0xAA, 0xBD, 0x0C, 0xC0, 0x4C, 0x06, 0x80};
    nsf.insert(nsf.end(), stub, stub + sizeof stub);
    nsf.insert(nsf.end(), songs.begin(), songs.end());
    return true;
}

// .nsf か対応している .nes を、1曲ずつの .nsf にして outdir に書く。返り値は曲数、-1 は未対応
API int nsf_scan(const char *path, const char *outdir, int min_sec) {
    Bytes d, nsf;
    if (!read_all(path, d)) return -1;
    if (is_nsf(d)) nsf = d;
    else if (!nsf_from_rom(d, nsf)) return -1;
    int count = nsf[6], out = 0;
    for (int i = 0; i < count; i++) {
        nsf[7] = (uint8_t)(i + 1);
        char p[1024];
        snprintf(p, sizeof p, "%s/%03d.nsf", outdir, i + 1);
        FILE *f = fopen(p, "wb");
        if (!f) continue;
        bool ok = fwrite(nsf.data(), 1, nsf.size(), f) == nsf.size();
        if (fclose(f)) ok = false;
        if (ok) out++;
    }
    return out;
}

API int nsf_probe(const char *path, const char *lib, char *title, char *compo) { return probe(path, title, compo); }
API int spc_probe(const char *path, const char *lib, char *title, char *compo) { return probe(path, title, compo); }
API int nsf_to_wav(const char *path, const char *lib, const char *wav, int sr, int loops, int fade_sec, char *title, char *compo) {
    if (title) title[0] = 0;
    if (compo) compo[0] = 0;
    return to_wav(path, wav, sr, fade_sec);
}
API int spc_to_wav(const char *path, const char *lib, const char *wav, int sr, int loops, int fade_sec, char *title, char *compo) {
    if (title) title[0] = 0;
    if (compo) compo[0] = 0;
    return to_wav(path, wav, sr, fade_sec);
}
