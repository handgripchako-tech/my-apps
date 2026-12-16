// ファミコン(.nsf) は NSFPlay、スーファミ(.spc) は game-music-emu で WAV にする。
// アプリでは1曲=1ファイル。曲が複数入った .nsf は、見出しの「開始曲番号」を変えた写しを曲ごとに作る。
#include "render.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>
#include "gme/gme.h"
#include "nsfplay/xgm/xgm.h"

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

// 音源への書き込みを、1フレーム分ずつまとめた値にする（RAMへの書き込みは数えない）
struct WriteTap : public xgm::IDevice {
    uint64_t h = 0;
    void Reset() {}
    bool Write(xgm::UINT32 adr, xgm::UINT32 val, xgm::UINT32 = 0) {
        // 2A03 と拡張音源。$5016 以降（バンク切り替えなど）は除く
        if ((adr >= 0x4000 && adr < 0x5016) || adr >= 0x8000)
            h = (h ^ (((uint64_t)adr << 8) | (val & 255))) * 1099511628211ULL;
        return false;
    }
    bool Read(xgm::UINT32, xgm::UINT32 &, xgm::UINT32 = 0) { return false; }
};

struct NsfSong {
    xgm::NSF nsf;
    xgm::NSFPlayerConfig config;
    xgm::NSFPlayer player;
    WriteTap tap;

    bool open(Bytes d, int rate) {
        if (!nsf.Load(d.data(), (xgm::UINT32)d.size())) return false;
        // Load() は長さの項目を埋めないので、ここで入れる。長さとフェードはこちらで決めるので切らせない
        nsf.time_in_ms = 3600 * 1000;
        nsf.loop_in_ms = 0;
        nsf.fade_in_ms = -1;
        nsf.loop_num = 0;
        nsf.playtime_unknown = false;
        nsf.playlist_mode = false;
        config["MASTER_VOLUME"] = 256;
        config["APU2_OPTION5"] = 0;  // ノイズと三角波の開始位置を毎回同じにする
        config["APU2_OPTION7"] = 0;
        config["AUTO_DETECT"] = 0;
        config["AUTO_STOP"] = 0;
        player.tap = &tap;
        player.SetConfig(&config);
        if (!player.Load(&nsf)) return false;
        player.SetPlayFreq(rate);
        player.SetChannels(2);
        player.SetSong(d[7] > 0 && d[7] <= d[6] ? d[7] - 1 : 0);
        player.Reset();
        return true;
    }
};

// 曲の長さ（秒）。loop > 0 は「頭 intro + loop の繰り返し」、0 は intro で鳴り終わる、-1 は不明
struct Length { double intro, loop; };

// h の先頭 n フレームから繰り返しを探す。last_chance=0 は途中経過で、
// 繰り返しが2周以上かつ90秒以上続いている（鳴り終わりは30秒以上静か）ときだけ決める
static bool find_loop(const std::vector<uint64_t> &h, int n, int need, int last_chance,
                      double frame, Length *len) {
    const int sure = need * 3;
    for (int p = 1; p <= n / 2; p++) {
        int f = n - 1;
        while (f >= p && h[f] == h[f - p]) f--;
        int run = n - 1 - f;
        int want = p > need ? p : need;
        if (!last_chance && p >= 60) want = 2 * p > sure ? 2 * p : sure;
        if (run < want) continue;
        if (p < 60) break;  // 同じ値が続くだけ＝鳴り終わった（か、伸ばしたまま）
        len->intro = (f - p + 1 > 0 ? f - p + 1 : 0) * frame;
        len->loop = p * frame;
        return true;
    }
    int last = n - 1;
    while (last > 0 && h[last] == h[n - 1]) last--;
    if (last < n - need) {  // 鳴り終わる曲
        len->intro = last * frame;
        len->loop = 0;
        return true;
    }
    if (!last_chance) return false;
    len->intro = 150;       // ループが分からない曲は150秒
    len->loop = -1;
    return true;
}

// 音を作らずに先へ進め、書き込みが同じ並びで繰り返す長さを探す
static bool scan_loop(const Bytes &d, int rate, Length *len) {
    int us = d[0x6E] | d[0x6F] << 8;
    const double frame = (us ? us : 16639) / 1e6;
    const int total = (int)(360 / frame), need = (int)(30 / frame);
    NsfSong *s = new NsfSong();
    if (!s->open(d, rate)) { delete s; return false; }
    const int step = (int)(10 / frame);
    std::vector<uint64_t> h(total);
    double pos = rate * frame / 2;  // 区切りは呼び出しの中間に置く（境目で揺れないように）
    long done = (long)pos;
    s->player.Skip((xgm::UINT32)done);
    for (int f = 0; f < total; f++) {
        if (render_abort_flag) { delete s; return false; }
        s->tap.h = 1469598103934665603ULL;
        pos += rate * frame;
        s->player.Skip((xgm::UINT32)((long)pos - done));
        done = (long)pos;
        h[f] = s->tap.h;
        // 10秒ぶんごとに調べて、はっきり分かった時点で打ち切る（残りは空回ししない）
        if ((f + 1) % step == 0 && f + 1 < total && find_loop(h, f + 1, need, 0, frame, len)) {
            delete s;
            return true;
        }
    }
    delete s;
    find_loop(h, total, need, 1, frame, len);
    return true;
}

static Music_Emu *open_song(const Bytes &d, int rate, int *track) {
    Music_Emu *emu = NULL;
    if (gme_open_data(d.data(), (long)d.size(), &emu, rate)) return NULL;
    *track = 0;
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
    if (is_nsf(d)) {
        NsfSong *s = new NsfSong();
        bool ok = s->open(d, 44100);
        delete s;
        return ok;
    }
    Music_Emu *emu = open_song(d, 44100, &track);
    if (!emu) return 0;
    gme_delete(emu);
    return 1;
}

static void le(FILE *f, uint32_t v, int n) {
    for (int i = 0; i < n; i++) fputc((v >> (8 * i)) & 255, f);
}

static void wav_header(FILE *f, int rate, uint32_t bytes) {
    fwrite("RIFF", 1, 4, f);
    le(f, 36 + bytes, 4);
    fwrite("WAVEfmt ", 1, 8, f);
    le(f, 16, 4); le(f, 1, 2); le(f, 2, 2); le(f, rate, 4); le(f, rate * 4, 4); le(f, 4, 2); le(f, 16, 2);
    fwrite("data", 1, 4, f);
    le(f, bytes, 4);
}

static int save_wav(const char *wav, int rate, const std::vector<short> &pcm) {
    // 末尾の無音は切る
    size_t n = pcm.size();
    while (n >= 2 && pcm[n - 1] == 0 && pcm[n - 2] == 0) n -= 2;
    if (n < 2) return 1;

    FILE *f = fopen(wav, "wb");
    if (!f) return 2;
    wav_header(f, rate, (uint32_t)(n * 2));
    bool ok = fwrite(pcm.data(), 2, n, f) == n;
    if (fclose(f)) ok = false;
    return ok ? 0 : 2;
}

// 調べた長さは <曲>.len に覚えておき、次からは空回ししない（先頭は曲の大きさ。違えば調べ直す）
static bool cached_loop(const char *path, const Bytes &d, int rate, Length *len) {
    char cache[2100];
    snprintf(cache, sizeof cache, "%s.len", path);
    FILE *f = fopen(cache, "r");
    if (f) {
        unsigned long size;
        double intro, loop;
        bool ok = fscanf(f, "%lu %lf %lf", &size, &intro, &loop) == 3 && size == d.size() && intro >= 0;
        fclose(f);
        if (ok) { len->intro = intro; len->loop = loop; return true; }
    }
    if (!scan_loop(d, rate, len)) return false;
    f = fopen(cache, "w");
    if (f) {
        fprintf(f, "%lu %.17g %.17g\n", (unsigned long)d.size(), len->intro, len->loop);
        fclose(f);
    }
    return true;
}

// .nsf: ループする曲は loops 周してフェードアウト、鳴り終わる曲はそこまで
static int nsf_render(const char *path, const Bytes &d, const char *wav, int rate, int loops, int fade_sec) {
    Length len;
    if (!cached_loop(path, d, rate, &len)) return render_abort_flag ? RENDER_ABORTED : 1;
    // 鳴り終わる曲は、最後の書き込みから余韻を最大8秒。無音が3秒続いたらそこで終わり
    double sec = len.loop > 0 ? len.intro + len.loop * loops : len.loop < 0 ? len.intro : len.intro + 8;
    int fade = len.loop == 0 ? 0 : fade_sec;
    long body = (long)(sec * rate), total = body + (long)fade * rate;

    NsfSong *s = new NsfSong();
    if (!s->open(d, rate)) { delete s; return 1; }
    std::vector<short> pcm;
    FILE *f = NULL;
    if (len.loop != 0) {  // 長さが先に分かる
        f = fopen(wav, "wb");
        if (!f) { delete s; return 2; }
        wav_header(f, rate, (uint32_t)total * 4);
    } else {
        pcm.reserve((size_t)total * 2);
    }
    const int frames = 2048;
    short buf[frames * 2];
    long done = 0, quiet = 0;
    while (done < total) {
        if (render_abort_flag) { if (f) fclose(f); delete s; return RENDER_ABORTED; }
        int n = total - done < frames ? (int)(total - done) : frames;
        s->player.Render(buf, n);
        for (int i = 0; i < n; i++) {
            long at = done + i;
            if (fade && at >= body) {
                double g = (double)(total - at) / ((double)fade * rate);
                buf[2 * i] = (short)(buf[2 * i] * g);
                buf[2 * i + 1] = (short)(buf[2 * i + 1] * g);
            }
            quiet = abs(buf[2 * i]) <= 8 && abs(buf[2 * i + 1]) <= 8 ? quiet + 1 : 0;
        }
        if (f) {
            if (fwrite(buf, 4, n, f) != (size_t)n || fflush(f)) { fclose(f); delete s; return 2; }
        } else {
            pcm.insert(pcm.end(), buf, buf + n * 2);
        }
        done += n;
        if (len.loop == 0 && quiet > (long)rate * 3 && done > rate) break;
    }
    delete s;
    if (f) return fclose(f) ? 2 : 0;
    // 末尾の、ほとんど無音の部分は切る
    size_t n = pcm.size();
    while (n >= 2 && abs(pcm[n - 1]) <= 8 && abs(pcm[n - 2]) <= 8) n -= 2;
    pcm.resize(n);
    return save_wav(wav, rate, pcm);
}

// 長さの情報がない曲は120秒。途中で鳴り終わる曲（ジングル）はそこで終わる
static int to_wav(const char *path, const char *wav, int rate, int loops, int fade_sec) {
    Bytes d;
    int track;
    if (!read_all(path, d)) return 1;
    if (is_nsf(d)) return nsf_render(path, d, wav, rate, loops > 0 ? loops : 2, fade_sec);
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
        if (render_abort_flag) { gme_delete(emu); return RENDER_ABORTED; }
        if (gme_play(emu, 4096, buf)) break;
        pcm.insert(pcm.end(), buf, buf + 4096);
    }
    gme_delete(emu);
    return save_wav(wav, rate, pcm);
}

// 読み込み $8000・初期化 $C000 の .nsf の見出しを作る
static void nsf_header(Bytes &nsf, int songs, int play) {
    nsf.assign(128, 0);
    memcpy(nsf.data(), "NESM\x1a", 5);
    nsf[5] = 1;
    nsf[6] = (uint8_t)songs;
    nsf[7] = 1;
    nsf[0x09] = 0x80;
    nsf[0x0B] = 0xC0;
    nsf[0x0C] = play & 255;
    nsf[0x0D] = play >> 8;
    nsf[0x6E] = 0xFF;
    nsf[0x6F] = 0x40;  // NTSC 16639us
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

    nsf_header(nsf, (int)songs.size(), 0x8003);
    nsf.insert(nsf.end(), bank, bank + 0x4000);
    // $C000: A=何曲目 → 初期化して、表で引いた曲番号を指定
    static const uint8_t stub[] = {0x48, 0x20, 0x00, 0x80, 0x68, 0xAA, 0xBD, 0x0C, 0xC0, 0x4C, 0x06, 0x80};
    nsf.insert(nsf.end(), stub, stub + sizeof stub);
    nsf.insert(nsf.end(), songs.begin(), songs.end());
    return true;
}

// からくり剣豪伝ムサシロード(FC)。MMC3 の8KBバンク8・9 に音の処理と曲データがある。
// $98F1 初期化 / $9A78 毎フレーム / $9946 曲指定。曲テーブルは $9F55、トラックの表は $9E23
static bool nsf_musashi(const Bytes &rom, Bytes &nsf) {
    static const uint8_t sig[] = {0xA9, 0xC0, 0x8D, 0x17, 0x40};
    if (rom.size() < 16 + 16 * 0x2000 || memcmp(rom.data(), "NES\x1a", 4)) return false;
    const uint8_t *code = rom.data() + 16 + 8 * 0x2000;
    if (memcmp(code + 0x1A78, sig, sizeof sig)) return false;

    Bytes songs;
    for (int i = 0; i < 100 && code[0x1F55 + 2 * i] != 0xFF; i++) {
        int first = code[0x1F55 + 2 * i], count = code[0x1F56 + 2 * i];
        if (first < 0x20 || count < 2) continue;  // 前半は効果音
        if (i == 24 || i == 26 || i == 34) continue;  // 数秒のジングル
        bool empty = true, broken = false;
        for (int t = first; t < first + count; t++) {
            int p = code[0x1E24 + 3 * t] | code[0x1E25 + 3 * t] << 8;
            // 指し先がバンク8・9の外（プログラム部分）のものは曲ではない
            if (p < 0x8000 || p >= 0xC000) broken = true;
            else if (code[p - 0x8000] != 0xFF) empty = false;
        }
        if (!empty && !broken) songs.push_back(i);
    }
    if (songs.empty()) return false;

    // $C000: A=何曲目 → 初期化して、表で引いた曲番号を指定
    static const uint8_t stub[] = {0x48, 0xA9, 0x0F, 0x8D, 0x15, 0x40, 0x20, 0xF1, 0x98,
                                   0xA9, 0x23, 0x85, 0x28, 0xA9, 0x9E, 0x85, 0x29,
                                   0x68, 0xAA, 0xBD, 0x19, 0xC0, 0x4C, 0x46, 0x99};
    nsf_header(nsf, (int)songs.size(), 0x9A78);
    nsf.insert(nsf.end(), code, code + 0x4000);
    nsf.insert(nsf.end(), stub, stub + sizeof stub);
    nsf.insert(nsf.end(), songs.begin(), songs.end());
    return true;
}

// 天地を喰らうII 諸葛孔明伝(FC)。MMC3 の8KBバンク$16・$17が音の処理、$18に曲データの続き。
// $8000 毎フレーム / $8003 曲指定($F0 で停止)。$C000以降の曲データは $A000 をバンク$18に替えて読むので、
// その切り替えを .nsf のバンク切り替え($5FFA,$5FFB)に書き換える（同じ長さ）。
static bool nsf_tenchi2(const Bytes &rom, Bytes &nsf) {
    static const uint8_t sig[] = {0x4C, 0x6C, 0x80, 0x4C, 0xFE, 0x80};
    static const uint8_t from[2][10] = {{0xA9, 0x07, 0x8D, 0x00, 0x80, 0xA9, 0x18, 0x8D, 0x01, 0x80},
                                        {0xA9, 0x07, 0x8D, 0x00, 0x80, 0xA9, 0x17, 0x8D, 0x01, 0x80}};
    static const uint8_t to[2][10] = {{0xA9, 0x04, 0x8D, 0xFA, 0x5F, 0xA9, 0x05, 0x8D, 0xFB, 0x5F},
                                      {0xA9, 0x02, 0x8D, 0xFA, 0x5F, 0xA9, 0x03, 0x8D, 0xFB, 0x5F}};
    if (rom.size() < 16 + 64 * 0x2000 || memcmp(rom.data(), "NES\x1a", 4)) return false;
    const uint8_t *src = rom.data() + 16 + 0x16 * 0x2000;
    if (memcmp(src, sig, sizeof sig)) return false;
    Bytes code(src, src + 3 * 0x2000);
    for (int k = 0; k < 2; k++) {
        size_t i = 0;
        while (i + 10 <= 0x4000 && memcmp(&code[i], from[k], 10)) i++;
        if (i + 10 > 0x4000) return false;
        memcpy(&code[i], to[k], 10);
    }

    // BGM は曲番号 $00-$14（$0C はジングル）と $19
    Bytes songs;
    for (int i = 0; i <= 0x14; i++)
        if (i != 0x0C) songs.push_back(i);
    songs.push_back(0x19);

    // $C000: A=何曲目 → 全部止めてから、表で引いた曲番号を指定
    static const uint8_t stub[] = {0x48, 0xA9, 0x0F, 0x8D, 0x15, 0x40, 0xA9, 0xF0, 0x20, 0x03, 0x80,
                                   0x68, 0xAA, 0xBD, 0x13, 0xC0, 0x4C, 0x03, 0x80};
    nsf_header(nsf, (int)songs.size(), 0x8000);
    // 4KBバンクの初期割り当て（6 が下の stub）
    static const uint8_t banks[8] = {0, 1, 2, 3, 6, 6, 6, 6};
    memcpy(&nsf[0x70], banks, sizeof banks);
    nsf.insert(nsf.end(), code.begin(), code.end());
    nsf.insert(nsf.end(), stub, stub + sizeof stub);
    nsf.insert(nsf.end(), songs.begin(), songs.end());
    return true;
}

// Arkanoid II(FC)。16KBバンク1($8000)の $A000 初期化 / $A003 毎フレーム / $A006 曲指定。
// バンク3($C000)は DPCM。BGM は番号 $20-$2A。呼び出し用の stub は、曲で読まれない $8000 の 4KB に置く。
static bool nsf_ark2(const Bytes &rom, Bytes &nsf) {
    static const uint8_t sig[] = {0x4C, 0x09, 0xA0, 0x4C, 0xAD, 0xA0, 0x4C, 0x30, 0xA0};
    if (rom.size() < 16 + 4 * 0x4000 || memcmp(rom.data(), "NES\x1a", 4) || rom[4] != 4) return false;
    if (memcmp(rom.data() + 16 + 0x6000, sig, sizeof sig)) return false;

    // A=何曲目 → 初期化して、曲番号 $20+A を指定
    static const uint8_t stub[] = {0x48, 0x20, 0x00, 0xA0, 0x68, 0x18, 0x69, 0x20,
                                   0xA2, 0x00, 0xA0, 0x00, 0x4C, 0x06, 0xA0};
    nsf_header(nsf, 11, 0xA003);
    nsf[0x0B] = 0x80;  // 初期化は stub($8000)
    static const uint8_t banks[8] = {8, 1, 2, 3, 4, 5, 6, 7};
    memcpy(&nsf[0x70], banks, sizeof banks);
    nsf.insert(nsf.end(), rom.begin() + 16 + 0x4000, rom.begin() + 16 + 0x8000);
    nsf.insert(nsf.end(), rom.begin() + 16 + 0xC000, rom.begin() + 16 + 0x10000);
    nsf.insert(nsf.end(), stub, stub + sizeof stub);
    nsf.resize(128 + 9 * 0x1000, 0);
    return true;
}

// .nsf か対応している .nes を、1曲ずつの .nsf にして outdir に書く。返り値は曲数、-1 は未対応
API int nsf_scan(const char *path, const char *outdir, int min_sec) {
    Bytes d, nsf;
    if (!read_all(path, d)) return -1;
    if (is_nsf(d)) nsf = d;
    else if (!nsf_from_rom(d, nsf) && !nsf_musashi(d, nsf) && !nsf_tenchi2(d, nsf) &&
             !nsf_ark2(d, nsf)) return -1;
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

// 再生の前に長さだけ調べておく
API int nsf_prepare(const char *path) {
    Bytes d;
    Length len;
    if (!read_all(path, d) || !is_nsf(d)) return 1;
    if (!cached_loop(path, d, 44100, &len)) return render_abort_flag ? RENDER_ABORTED : 1;
    return 0;
}

API int nsf_probe(const char *path, const char *lib, char *title, char *compo) { return probe(path, title, compo); }
API int spc_probe(const char *path, const char *lib, char *title, char *compo) { return probe(path, title, compo); }
API int nsf_to_wav(const char *path, const char *lib, const char *wav, int sr, int loops, int fade_sec, char *title, char *compo) {
    if (title) title[0] = 0;
    if (compo) compo[0] = 0;
    return to_wav(path, wav, sr, loops, fade_sec);
}
API int spc_to_wav(const char *path, const char *lib, const char *wav, int sr, int loops, int fade_sec, char *title, char *compo) {
    if (title) title[0] = 0;
    if (compo) compo[0] = 0;
    return to_wav(path, wav, sr, loops, fade_sec);
}
